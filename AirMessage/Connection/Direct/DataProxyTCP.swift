//
//  DataProxyTCP.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-11-12.
//

import Foundation
import Sentry

class DataProxyTCP: DataProxy {
	weak var delegate: DataProxyDelegate?
	
	let name = "Direct"
	let requiresPersistence = true
	let supportsPushNotifications = false
	private var connectionsMap: [Int32: ClientConnectionTCP] = [:]
	var connections: [ClientConnection] { Array(connectionsMap.values) }
	let connectionsLock = ReadWriteLock()
	
	private let serverPort: Int
	private let bindAddress: in_addr
	
	private let connectionQueue = DispatchQueue(label: Bundle.main.bundleIdentifier! + ".proxy.tcp.connection", qos: .utility, attributes: .concurrent) //Long-running operations for connections
	private let writeQueue = DispatchQueue(label: Bundle.main.bundleIdentifier! + ".proxy.tcp.write", qos: .utility) //Write requests
	
	// Only the main queue owns the listener and accepts new connections.
	// The source retains its descriptor until cancellation completes.
	private var listener: DispatchSourceRead?
	private var restartRequested = false
	
	init(port: Int, bindAddress: in_addr = in_addr(s_addr: INADDR_ANY)) {
		serverPort = port
		self.bindAddress = bindAddress
	}

	/// Includes the port selected by the OS when the requested port is zero.
	var boundPort: UInt16? {
		assertDispatchQueue(.main)
		guard let listener = listener, !listener.isCancelled else { return nil }
		var address = sockaddr_in()
		var size = socklen_t(MemoryLayout<sockaddr_in>.size)
		let result = withUnsafeMutablePointer(to: &address) { pointer in
			pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				getsockname(Int32(listener.handle), $0, &size)
			}
		}
		return result == 0 ? UInt16(bigEndian: address.sin_port) : nil
	}
	
	func startServer() {
		assertDispatchQueue(DispatchQueue.main)
		
		if let listener = listener {
			// Wait for the old port to be released before a same-port restart.
			if listener.isCancelled { restartRequested = true }
			return
		}
		guard let port = UInt16(exactly: serverPort) else {
			delegate?.dataProxy(self, didStopWithState: .errorTCPPort, isRecoverable: false)
			return
		}
		
		//Create the socket
		let socketHandle: FileHandle
		do {
			let socketFD = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
			guard socketFD != -1 else {
				LogManager.log("Failed to create socket: \(errno)", level: .error)
				
				delegate?.dataProxy(self, didStopWithState: .errorTCPPort, isRecoverable: false)
				return
			}
			socketHandle = FileHandle(fileDescriptor: socketFD, closeOnDealloc: true)
		}
		
		//Configure the socket
		var opt: Int32 = 1
		let setOptResult = setsockopt(socketHandle.fileDescriptor, SOL_SOCKET, SO_REUSEADDR, &opt, socklen_t(MemoryLayout.size(ofValue: opt)))
		guard setOptResult == 0 else {
			LogManager.log("Failed to set socket opt: \(errno)", level: .error)
			
			delegate?.dataProxy(self, didStopWithState: .errorTCPPort, isRecoverable: false)
			return
		}
		
		// Accept must never block the main queue, even if the peer goes away
		// between a readiness notification and the accept call.
		let flags = fcntl(socketHandle.fileDescriptor, F_GETFL)
		guard flags != -1, fcntl(socketHandle.fileDescriptor, F_SETFL, flags | O_NONBLOCK) != -1 else {
			LogManager.log("Failed to configure listener: \(errno)", level: .error)
			delegate?.dataProxy(self, didStopWithState: .errorTCPPort, isRecoverable: false)
			return
		}

		//Bind the socket
		var address = sockaddr_in()
		address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
		address.sin_family = sa_family_t(AF_INET)
		address.sin_addr = bindAddress
		address.sin_port = port.bigEndian
		let bindResult = withUnsafePointer(to: &address) { ptr in
			ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
				bind(socketHandle.fileDescriptor, ptr, socklen_t(MemoryLayout<sockaddr_in>.size))
			}
		}
		guard bindResult == 0 else {
			LogManager.log("Failed to bind socket: \(errno) on port \(serverPort)", level: .error)
			
			delegate?.dataProxy(self, didStopWithState: .errorTCPPort, isRecoverable: false)
			return
		}
		
		//Set the socket to passive mode
		let listenResult = listen(socketHandle.fileDescriptor, 8)
		guard listenResult == 0 else {
			LogManager.log("Failed to listen socket: \(errno)", level: .error)
			
			delegate?.dataProxy(self, didStopWithState: .errorTCPPort, isRecoverable: false)
			return
		}
		
		let source = DispatchSource.makeReadSource(fileDescriptor: socketHandle.fileDescriptor, queue: .main)
		listener = source
		source.setEventHandler { [weak self] in
			guard let self = self, self.listener?.isCancelled == false else { return }
			self.acceptClient(on: socketHandle.fileDescriptor)
		}
		source.setCancelHandler { [weak self] in
			// libdispatch must finish using this descriptor before it can be reused.
			try? socketHandle.close()
			guard let self = self else { return }
			self.listener = nil
			if self.restartRequested {
				self.restartRequested = false
				self.startServer()
			}
		}
		source.resume()
		delegate?.dataProxyDidStart(self)
	}

	private func acceptClient(on socket: Int32) {
		var address = sockaddr_in()
		var addressSize = socklen_t(MemoryLayout<sockaddr_in>.size)
		let descriptor = withUnsafeMutablePointer(to: &address) { pointer in
			pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				accept(socket, $0, &addressSize)
			}
		}
		guard descriptor != -1 else {
			let error = errno
			if error == EAGAIN || error == EWOULDBLOCK || error == EINTR || error == ECONNABORTED { return }
			LogManager.log("Failed to accept new client: \(error)", level: .notice)
			stopServer(state: .errorTCPInternal)
			return
		}

		// Take ownership immediately so any setup failure closes just this client.
		let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
		var opt: Int32 = 1
		let flags = fcntl(descriptor, F_GETFL)
		guard flags != -1, fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) != -1,
			  setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &opt, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
			LogManager.log("Failed to configure client socket: \(errno)", level: .error)
			return
		}

		var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
		guard address.sin_family == sa_family_t(AF_INET),
			  inet_ntop(AF_INET, &address.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
			LogManager.log("Failed to read IPv4 client address", level: .error)
			return
		}
		let clientAddress = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
		let client = ClientConnectionTCP(id: descriptor, handle: handle, address: clientAddress, delegate: self)
		let count = connectionsLock.withWriteLock {
			// A reused descriptor represents a new peer with fresh registration.
			connectionsMap[descriptor] = client
			return connectionsMap.count
		}
		LogManager.log("Client connected from \(clientAddress)", level: .info)
		// Enable writes for the greeting, but don't let the reader race setup
		// of the client's handshake state and timeout in the delegate.
		let reader = DispatchQueue(label: "AirMessage.direct.reader", attributes: .initiallyInactive, target: connectionQueue)
		client.start(on: reader)
		delegate?.dataProxy(self, didConnectClient: client, totalCount: count)
		reader.activate()
	}

	func stopServer() {
		stopServer(state: .stopped)
	}

	private func stopServer(state: ServerState) {
		assertDispatchQueue(.main)
		restartRequested = false
		guard let listener = listener, !listener.isCancelled else { return }
		listener.cancel()

		// stop() invalidates the client and can call back into this proxy.
		let clients = connectionsLock.withReadLock { Array(connectionsMap.values) }
		for client in clients {
			client.stop()
		}
		NotificationNames.postUpdateConnectionCount(0)
		delegate?.dataProxy(self, didStopWithState: state, isRecoverable: false)
	}

	deinit {
		listener?.cancel()
		for client in connectionsMap.values {
			client.stop()
		}
	}

	func send(message data: Data, to client: ClientConnection?, encrypt: Bool, onSent: (() -> ())?) {
		writeQueue.async { [weak self] in
			//Encrypting the data
			let preparedData: Data
			if encrypt {
				do {
					preparedData = try networkEncrypt(data: data)
				} catch {
					LogManager.log("Failed to encrypt network message: \(error)", level: .error)
					SentrySDK.capture(error: error)
					return
				}
			} else {
				preparedData = data
			}
			
			if let client = client {
				//Sending the data to the client
				(client as! ClientConnectionTCP).write(data: preparedData, isEncrypted: encrypt)
			} else {
				guard let self = self else { return }
				
				//Copy the connections set
				let connections = self.connectionsLock.withReadLock { self.connectionsMap.values }
				
				//Send the data to all clients
				for client in connections {
					//If this data is encrypted, don't send it to unregistered clients
					if encrypt && client.registration == nil {
						continue
					}
					
					client.write(data: preparedData, isEncrypted: encrypt)
				}
			}
			
			//Invoke the sent callback
			onSent?()
		}
	}
	
	func send(pushNotification data: Data, version: Int) {
		//Not supported
	}
	
	func disconnect(client: ClientConnection) {
		(client as! ClientConnectionTCP).stop()
	}
}

extension DataProxyTCP: ClientConnectionTCPDelegate {
	func clientConnectionTCP(_ client: ClientConnectionTCP, didReceive data: Data, isEncrypted: Bool) {
		guard let delegate = delegate else { return }
		
		//Decrypt the data if it's encrypted
		let decryptedData: Data
		if isEncrypted {
			do {
				decryptedData = try networkDecrypt(data: data)
			} catch {
				LogManager.log("Failed to decrypt network message: \(error)", level: .error)
				return
			}
		} else {
			decryptedData = data
		}
		
		guard client.isConnected.value, connectionsLock.withReadLock({ connectionsMap[client.id] === client }) else { return }
		delegate.dataProxy(self, didReceive: decryptedData, from: client, wasEncrypted: isEncrypted)
	}
	
	func clientConnectionTCPDidInvalidate(_ client: ClientConnectionTCP) {
		// Closing an old peer can race with a new accept on the same descriptor.
		// Serialize delegate notifications with accepts and ignore stale callbacks.
		runOnMainAsync { [weak self] in
			guard let self = self else { return }
			let count = self.connectionsLock.withWriteLock { () -> Int? in
				guard self.connectionsMap[client.id] === client else { return nil }
				self.connectionsMap[client.id] = nil
				return self.connectionsMap.count
			}
			if let count = count {
				self.delegate?.dataProxy(self, didDisconnectClient: client, totalCount: count)
			}
		}
	}
}
