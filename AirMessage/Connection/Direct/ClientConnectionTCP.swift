//
// Created by Cole Feuer on 2021-11-13.
//

import Foundation

class ClientConnectionTCP: ClientConnection {
	//Constants
	private static let headerLen = MemoryLayout<Int32>.size + 1

	/// The flag is one wire byte. Only 0 and 1 are valid encryption states.
	static func parseHeader(_ data: Data) throws -> (length: Int, isEncrypted: Bool) {
		guard data.count == headerLen else { throw PackingError.rangeError }
		var header = BytePacker(from: data)
		let length = Int(try header.unpackInt())
		guard length > 0 else { throw PackingError.rangeError }
		guard length < CommConst.maxPacketAllocation else { throw PackingError.allocationError }
		let flag = try header.unpackByte()
		guard flag == 0 || flag == 1 else { throw PackingError.encodingError }
		return (length, flag == 1)
	}
	
	//Parameters
	private let handle: FileHandle
	private let address: String
	private weak var delegate: ClientConnectionTCPDelegate?
	
	override var readableID: String { address }
	
	//State
	private var isRunning = AtomicBool(initialValue: false)
	
	init(id: Int32, handle: FileHandle, address: String, delegate: ClientConnectionTCPDelegate? = nil) {
		self.handle = handle
		self.delegate = delegate
		self.address = address
		super.init(id: id)
	}
	
	func start(on queue: DispatchQueue) {
		//Return if we're already running
		guard !isRunning.with({ value in
			//If we're not running, change the property to running
			let originalValue = value
			if !originalValue {
				value = true
			}
			return originalValue
		}) else { return }
		
		//Start reader task
		queue.async { [weak self] in
			do {
				while self?.isRunning.value ?? false {
					guard let self = self else { break }
					
					//Read packet header
					let packetHeader = try ClientConnectionTCP.read(handle: self.handle, exactCount: ClientConnectionTCP.headerLen)
					let (contentLen, isEncrypted) = try ClientConnectionTCP.parseHeader(packetHeader)
					
					//Read the content
					let packetContent = try ClientConnectionTCP.read(handle: self.handle, exactCount: contentLen)
					self.delegate?.clientConnectionTCP(self, didReceive: packetContent, isEncrypted: isEncrypted)
				}
			} catch {
				// Local shutdown also wakes a pending read.
				guard self?.isRunning.value == true else { return }
				LogManager.log("An error occurred while reading client data: \(error)", level: .notice)
				self?.stop()
			}
		}
	}
	
	func stop() {
		//Return if we're not running
		guard isRunning.with({ value in
			//If we're running, change the property to not running
			let originalValue = value
			if originalValue {
				value = false
			}
			return originalValue
		}) else { return }
		
		//Update the connected property
		isConnected.value = false
		
		// Wake blocked reads and writes before releasing the socket. FileHandle
		// owns the descriptor (closeOnDealloc) until in-flight I/O finishes.
		_ = shutdown(handle.fileDescriptor, SHUT_RDWR)

		//Cancel timers
		cancelAllTimers()
		
		//Log a message
		LogManager.log("Client disconnected from \(address)", level: .info)
		
		//Call the delegate
		delegate?.clientConnectionTCPDidInvalidate(self)
	}
	
	func reset() {
		//Remove registration
		registration = nil
		
		//Cancel timers
		cancelAllTimers()
	}
	
	/**
	 Writes the provided data to the client
	 - Parameters:
	   - data: The data to write
	   - isEncrypted: Whether to mark the data as encrypted
	 */
	@discardableResult
	func write(data: Data, isEncrypted: Bool) -> Bool {
		//Make sure this client is still running
		guard isRunning.value else { return false }
		
		//Create the packet structure
		guard !data.isEmpty, let length = Int32(exactly: data.count) else { return false }
		var output = BytePacker(capacity: Self.headerLen + data.count)
		output.pack(int: length)
		output.pack(bool: isEncrypted)
		output.pack(data: data)
		
		//Write the packet
		do {
			try handle.writeCompat(contentsOf: output.data)
		} catch {
			LogManager.log("An error occurred while writing client data to \(address): \(error.localizedDescription)", level: .notice)
			return false
		}
		
		return true
	}
	
	deinit {
		//Ensure this connection isn't running when we go out of scope
		assert(!isRunning.value, "ClientConnectionTCP was deinitialized while active")
	}
	
	enum ReadError: Error {
		case eof
		case readError
	}
	
	/**
	 Reads from a `FileHandle`
	 - Parameters:
	   - handle: The handle to read from
	   - count: The maximum amount of bytes to read
	 - Returns: The read data
	 - Throws: A read error if the file handle could not be read
	 */
	private static func read(handle: FileHandle, upToCount count: Int) throws -> Data {
		let data: Data
		do {
			data = try handle.readCompat(upToCount: count)
		} catch {
			throw ReadError.readError
		}
		
		if data.isEmpty {
			throw ReadError.eof
		}
		
		return data
	}
	
	/**
	 Reads an exact amount of bytes from a `FileHandle`
	 - Parameters:
	   - handle: The handle to read from
	   - count: The amount of bytes to read
	 - Returns: The read data
	 - Throws: A read error if the file handle could not be read
	 */
	private static func read(handle: FileHandle, exactCount count: Int) throws -> Data {
		var exactData = Data(capacity: count)
		
		repeat {
			let data = try read(handle: handle, upToCount: count - exactData.count)
			exactData.append(data)
		} while exactData.count < count
		
		return exactData
	}
}

protocol ClientConnectionTCPDelegate: AnyObject {
	/**
	 Tells the delegate that this connection received an incoming message
	 - Parameters:
	   - client: The client calling this method
	   - data: The data received from the client
	   - isEncrypted: Whether the received data is encrypted
	 */
	func clientConnectionTCP(_ client: ClientConnectionTCP, didReceive data: Data, isEncrypted: Bool)
	
	/**
	 Tells the delegate that this connection encountered an error, and must be closed
	 - Parameters:
	   - client: The client calling this method
	 */
	func clientConnectionTCPDidInvalidate(_ client: ClientConnectionTCP)
}
