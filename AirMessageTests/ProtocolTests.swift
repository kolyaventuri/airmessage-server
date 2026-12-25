import Darwin
import Network
import XCTest
@testable import AirMessage

private final class DirectSocketObserver: ClientConnectionTCPDelegate {
	let received = XCTestExpectation(description: "Received the complete direct frame")
	let disconnected = XCTestExpectation(description: "Disconnected on EOF")

	func clientConnectionTCP(_ client: ClientConnectionTCP, didReceive data: Data, isEncrypted: Bool) {
		XCTAssertEqual(data, Data([0xab, 0x00, 0xcd]))
		XCTAssertTrue(isEncrypted)
		received.fulfill()
	}

	func clientConnectionTCPDidInvalidate(_ client: ClientConnectionTCP) {
		XCTAssertFalse(client.isConnected.value)
		disconnected.fulfill()
	}
}

private final class LoopbackObserver: DataProxyDelegate {
	let started = XCTestExpectation(description: "Listener started")
	let accepted = XCTestExpectation(description: "Accepted loopback client")
	let received = XCTestExpectation(description: "Read loopback frame")
	let disconnected = XCTestExpectation(description: "Removed loopback client")
	var stopped = false

	func dataProxyDidStart(_ dataProxy: DataProxy) {
		started.fulfill()
	}

	func dataProxy(_ dataProxy: DataProxy, didStopWithState state: ServerState) {
		XCTAssertEqual(state, .stopped)
		stopped = true
	}

	func dataProxy(_ dataProxy: DataProxy, didConnectClient client: ClientConnection, totalCount: Int) {
		XCTAssertEqual(client.readableID, "127.0.0.1")
		XCTAssertEqual(totalCount, 1)
		accepted.fulfill()
	}

	func dataProxy(_ dataProxy: DataProxy, didReceive data: Data, from client: ClientConnection, wasEncrypted: Bool) {
		XCTAssertFalse(wasEncrypted)
		XCTAssertEqual(data, Data([0xab, 0xcd]))
		received.fulfill()
	}

	func dataProxy(_ dataProxy: DataProxy, didDisconnectClient client: ClientConnection, totalCount: Int) {
		XCTAssertEqual(totalCount, 0)
		XCTAssertFalse(client.isConnected.value)
		disconnected.fulfill()
	}
}

final class ProtocolTests: XCTestCase {
	@MainActor
	func testDirectLoopbackListenerRestart() async throws {
		let proxy = DataProxyTCP(port: 0, bindAddress: in_addr(s_addr: INADDR_LOOPBACK.bigEndian))
		defer { proxy.stopServer() }
		for _ in 0..<2 {
			let observer = LoopbackObserver()
			proxy.delegate = observer
			proxy.startServer()
			await fulfillment(of: [observer.started], timeout: 3)
			let port = try XCTUnwrap(proxy.boundPort)
			XCTAssertNotEqual(port, 0)
			let peer = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)), using: .tcp)
			let sent = XCTestExpectation(description: "Sent loopback frame")
			peer.start(queue: .global(qos: .utility))
			peer.send(content: Data([0, 0, 0, 2, 0, 0xab, 0xcd]), completion: .contentProcessed { error in
				XCTAssertNil(error)
				sent.fulfill()
			})
			await fulfillment(of: [sent, observer.accepted, observer.received], timeout: 3)
			peer.cancel()
			await fulfillment(of: [observer.disconnected], timeout: 3)
			XCTAssertTrue(proxy.connectionsLock.withReadLock { proxy.connections.isEmpty })

			// Restart synchronously so the previous dispatch source is still cancelling.
			proxy.stopServer()
			XCTAssertTrue(observer.stopped)
			XCTAssertNil(proxy.boundPort)
		}
	}

	func testUnalignedPrimitivesAndPayloadFromSlice() throws {
		let packet = Data([
			0xff, // Prefix outside the slice
			1, 0xfe,
			0x12, 0x34,
			0x01, 0x02, 0x03, 0x04,
			0x80, 0, 0, 0, 0, 0, 0, 0,
			0, 0, 0, 2, 0xab, 0xcd
		])
		var packer = AirPacker(from: packet.dropFirst())
		XCTAssertTrue(try packer.unpackBool())
		XCTAssertEqual(try packer.unpackByte(), -2)
		XCTAssertEqual(try packer.unpackShort(), 0x1234)
		XCTAssertEqual(try packer.unpackInt(), 0x01020304)
		XCTAssertEqual(try packer.unpackLong(), Int64.min)
		XCTAssertEqual(try packer.unpackPayload(), Data([0xab, 0xcd]))
		XCTAssertThrowsError(try packer.unpackByte())
	}

	func testBytePackerChecksRangesAndResetsCursor() throws {
		var packer = BytePacker(from: Data([0, 1, 2, 3]).dropFirst())
		for length in [Int.min, -1, 4, Int.max] {
			XCTAssertThrowsError(try packer.unpackData(length: length))
		}
		XCTAssertThrowsError(try packer.backtrack(size: Int32.self))
		XCTAssertThrowsError(try packer.unpackLong())
		XCTAssertEqual(packer.remaining, 3)
		XCTAssertEqual(try packer.unpackData(length: 0), Data())
		XCTAssertEqual(try packer.unpackData(), Data([1, 2, 3]))
		packer.reset(capacity: 1)
		packer.pack(byte: 7)
		XCTAssertEqual(try packer.unpackByte(), 7)
	}

	func testEmptyAndOptionalValuesAndReset() throws {
		var packer = AirPacker()
		packer.pack(optionalString: nil)
		packer.pack(optionalString: "")
		packer.pack(stringArray: ["", "Résumé", "🧪"])
		XCTAssertNil(try packer.unpackOptionalString())
		XCTAssertEqual(try packer.unpackOptionalString(), "")
		XCTAssertEqual(try packer.unpackStringArray(), ["", "Résumé", "🧪"])
		packer.reset()
		packer.pack(stringArray: [])
		packer.pack(payload: Data())
		XCTAssertEqual(try packer.unpackStringArray(), [])
		XCTAssertEqual(try packer.unpackPayload(), Data())
	}

	func testRejectsInvalidPayloadLengthsAndArrayCounts() {
		for length: Int32 in [.min, -1, 1, Int32(CommConst.maxPacketAllocation), .max] {
			var packer = AirPacker()
			packer.pack(int: length)
			var array = packer
			XCTAssertThrowsError(try packer.unpackPayload())
			XCTAssertThrowsError(try array.unpackStringArray())
		}
	}

	func testDirectHeaderEncoding() throws {
		let plain = try ClientConnectionTCP.parseHeader(Data([0, 0, 0, 4, 0]))
		XCTAssertEqual(plain.length, 4)
		XCTAssertFalse(plain.isEncrypted)
		let encrypted = try ClientConnectionTCP.parseHeader(Data([255, 0, 1, 2, 3, 1]).dropFirst())
		XCTAssertEqual(encrypted.length, 0x010203)
		XCTAssertTrue(encrypted.isEncrypted)
	}

	func testDirectSocketFramingAndDisconnect() throws {
		var sockets: [Int32] = [-1, -1]
		guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
			return XCTFail("Could not create a local socket pair (errno \(errno))")
		}
		let local = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
		let peer = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
		for socket in sockets {
			var enabled: Int32 = 1
			var timeout = timeval(tv_sec: 2, tv_usec: 0)
			let size = socklen_t(MemoryLayout<timeval>.size)
			guard setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
				  setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
				  setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0 else {
				return XCTFail("Could not configure local socket (errno \(errno))")
			}
		}

		let observer = DirectSocketObserver()
		observer.received.assertForOverFulfill = true
		let client = ClientConnectionTCP(id: sockets[0], handle: local, address: "socketpair", delegate: observer)
		defer {
			try? peer.close()
			client.stop()
		}

		// Split the header and payload across writes, with traffic in the other
		// direction while the reader is waiting for the rest of the header.
		try peer.write(contentsOf: Data([0, 0]))
		client.start(on: DispatchQueue(label: "AirMessageTests.direct-reader"))
		XCTAssertTrue(client.write(data: Data([0x12, 0x34]), isEncrypted: false))
		var frame = [UInt8](repeating: 0, count: 7)
		let count = frame.withUnsafeMutableBytes {
			recv(peer.fileDescriptor, $0.baseAddress, $0.count, MSG_WAITALL)
		}
		XCTAssertEqual(count, frame.count)
		XCTAssertEqual(frame, [0, 0, 0, 2, 0, 0x12, 0x34])

		try peer.write(contentsOf: Data([0, 3, 1, 0xab]))
		try peer.write(contentsOf: Data([0x00, 0xcd]))
		// A partial second payload must never reach the delegate.
		try peer.write(contentsOf: Data([0, 0, 0, 2, 0, 0x01]))
		XCTAssertEqual(shutdown(peer.fileDescriptor, SHUT_WR), 0)
		withExtendedLifetime(observer) {
			wait(for: [observer.received, observer.disconnected], timeout: 3, enforceOrder: true)
		}
		XCTAssertFalse(client.isConnected.value)
		XCTAssertFalse(client.write(data: Data([0x01]), isEncrypted: false))
	}

	func testServerDisconnectReleasesReaderAndSignalsEOF() throws {
		var sockets: [Int32] = [-1, -1]
		guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
			return XCTFail("Could not create a local socket pair")
		}
		let handle = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
		let peer = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
		defer { try? peer.close() }
		let observer = DirectSocketObserver()
		observer.disconnected.assertForOverFulfill = true
		let client = ClientConnectionTCP(id: sockets[0], handle: handle, address: "socketpair", delegate: observer)
		let reader = DispatchQueue(label: "AirMessageTests.server-disconnect")
		client.start(on: reader)
		defer { client.stop() }
		try peer.write(contentsOf: Data([0, 0, 0, 3, 1, 0xab, 0x00, 0xcd]))
		wait(for: [observer.received], timeout: 3)

		// Reject a connection while the peer is waiting for our response.
		XCTAssertTrue(client.write(data: Data([0x01]), isEncrypted: false))
		client.stop()
		let finished = expectation(description: "Socket reader returned")
		reader.async { finished.fulfill() }
		wait(for: [observer.disconnected, finished], timeout: 3)
		var bytes = [UInt8](repeating: 0, count: 6)
		XCTAssertEqual(recv(peer.fileDescriptor, &bytes, 6, MSG_DONTWAIT), 6)
		XCTAssertEqual(bytes, [0, 0, 0, 1, 0, 1])
		XCTAssertEqual(recv(peer.fileDescriptor, &bytes, 1, MSG_DONTWAIT), 0)
	}

	func testRejectsInvalidDirectHeaders() {
		for length: Int32 in [.min, -1, 0, Int32(CommConst.maxPacketAllocation), .max] {
			var header = BytePacker()
			header.pack(int: length)
			header.pack(bool: false)
			XCTAssertThrowsError(try ClientConnectionTCP.parseHeader(header.data))
		}
		for header in [Data([0, 0, 0, 4]), Data([0, 0, 0, 4, 1, 0]), Data([0, 0, 0, 4, 2]), Data([0, 0, 0, 4, 255])] {
			XCTAssertThrowsError(try ClientConnectionTCP.parseHeader(header))
		}
	}

	func testCompressSmallAndIncompressibleData() throws {
		for original in [Data(), Data([0x42]), Data(UInt8.min...UInt8.max)] {
			var source = original
			var compressed = try XCTUnwrap(compressData(&source))
			let inflater = try CompressionPipeInflate(chunkSize: 16)
			XCTAssertEqual(try inflater.pipe(data: &compressed), original)
			XCTAssertTrue(inflater.isFinished)
		}
	}

	func testRejectsInvalidCompressionChunkSizes() {
		for size in [-1, 0, CommConst.maxPacketAllocation, Int.max] {
			XCTAssertThrowsError(try CompressionPipeDeflate(chunkSize: size))
			XCTAssertThrowsError(try CompressionPipeInflate(chunkSize: size))
		}
	}
}

private final class HandshakeRecorder: DataProxy {
	weak var delegate: DataProxyDelegate?
	let connections: [ClientConnection] = []
	let connectionsLock = ReadWriteLock()
	var messages: [Data] = []
	var disconnected: ClientConnection?

	func startServer() { XCTFail("The handshake test must not start a listener") }
	func stopServer() {}
	func disconnect(client: ClientConnection) { disconnected = client }

	func send(message data: Data, to client: ClientConnection?, encrypt: Bool, onSent: (() -> Void)?) {
		XCTAssertFalse(encrypt)
		messages.append(data)
		onSent?()
	}
}

extension ProtocolTests {
	@MainActor
	func testDirectHandshakeRequiresPasswordProof() throws {
		let recorder = HandshakeRecorder()
		let client = ClientConnection(id: 1)
		defer { client.cancelAllTimers() }
		let manager = ConnectionManager()
		manager.dataProxy(recorder, didConnectClient: client, totalCount: 1)

		var intro = AirPacker(from: try XCTUnwrap(recorder.messages.first))
		XCTAssertEqual(try intro.unpackInt(), 100)
		XCTAssertEqual(try intro.unpackInt(), 5)
		XCTAssertEqual(try intro.unpackInt(), 5)
		XCTAssertTrue(try intro.unpackBool())
		let challenge = try intro.unpackPayload()
		XCTAssertEqual(challenge.count, 32)
		XCTAssertEqual(challenge, client.transmissionCheck)

		var plain = AirPacker()
		plain.pack(int: NHT.authentication.rawValue)
		plain.pack(string: "installation")
		plain.pack(string: "test device")
		plain.pack(string: "web")
		manager.dataProxy(recorder, didReceive: plain.data, from: client, wasEncrypted: false)
		XCTAssertNil(client.registration)
		XCTAssertTrue(recorder.disconnected === client)
		XCTAssertEqual(recorder.messages.count, 2)
		var rejection = AirPacker(from: try XCTUnwrap(recorder.messages.last))
		XCTAssertEqual(try rejection.unpackInt(), NHT.authentication.rawValue)
		XCTAssertEqual(try rejection.unpackInt(), NSTAuth.unauthorized.rawValue)
	}
}
