//
//  DataProxyConnect.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-11-23.
//

import AppKit
import Foundation
import Sentry

final class DataProxyConnect: DataProxy {
	weak var delegate: DataProxyDelegate?

	let name = "Connect"
	let requiresPersistence = false
	let supportsPushNotifications = true
	private var connectionsMap: [Int32: ClientConnection] = [:]
	var connections: [ClientConnection] { Array(connectionsMap.values) }
	let connectionsLock = ReadWriteLock()

	// Serialize lifecycle changes, incoming frames and writes. Never block the main
	// thread waiting for this queue, as the message handlers can call back to it.
	private let processingQueue = DispatchQueue(label: "AirMessage.proxy.connect.processing", qos: .utility)
	private let processingKey = DispatchSpecificKey<Bool>()
	private let userID: String
	private var idToken: String?
	private let session: URLSession
	private var webSocket: URLSessionWebSocketTask?
	private var isReady = false
	private var handshakeTimer: DispatchSourceTimer?
	private var pingTimer: DispatchSourceTimer?
	private var pingResponseTimer: DispatchSourceTimer?
	private var connectionRecoveryTimer: DispatchSourceTimer?
	private var connectionRecoveryCount = 0

	init(userID: String, idToken: String? = nil) {
		self.userID = userID
		self.idToken = idToken
		let socketDelegate = SocketDelegate()
		session = URLSession(configuration: .ephemeral, delegate: socketDelegate, delegateQueue: nil)
		socketDelegate.proxy = self
		processingQueue.setSpecific(key: processingKey, value: true)
	}

	deinit {
		closeSocket()
		connectionRecoveryTimer?.cancel()
		session.invalidateAndCancel()
	}

	func startServer() {
		assertDispatchQueue(.main)
		processingQueue.async { [weak self] in
			self?.connect()
		}
	}

	private func connect() {
		guard webSocket == nil else { return }
		connectionRecoveryTimer?.cancel()
		connectionRecoveryTimer = nil

		guard let endpoint = ConnectConstants.endpoint,
			  let request = ConnectConstants.request(to: endpoint, installationID: PreferencesManager.shared.installationID,
													 userID: userID, idToken: idToken) else {
			delegate?.dataProxy(self, didStopWithState: .errorConnBadRequest, isRecoverable: false)
			return
		}

		let socket = session.webSocketTask(with: request)
		socket.maximumMessageSize = 100 * 1024 * 1024
		webSocket = socket
		socket.resume()
	}

	func stopServer() {
		assertDispatchQueue(.main)
		processingQueue.async {
			guard self.webSocket != nil || self.connectionRecoveryTimer != nil else { return }
			self.connectionRecoveryTimer?.cancel()
			self.connectionRecoveryTimer = nil
			self.connectionRecoveryCount = 0
			self.closeSocket()
			self.delegate?.dataProxy(self, didStopWithState: .stopped, isRecoverable: false)
		}
	}

	func setRegistered() {
		processingQueue.async { [weak self] in
			self?.idToken = nil
		}
	}

	// URLSession retains its delegate until invalidated. Only the proxy owns the session.
	private final class SocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
		weak var proxy: DataProxyConnect?

		func urlSession(_ session: URLSession, webSocketTask socket: URLSessionWebSocketTask, didOpenWithProtocol protocolName: String?) {
			proxy?.process(socket) { $0.opened(socket) }
		}

		func urlSession(_ session: URLSession, webSocketTask socket: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
			proxy?.process(socket) { $0.disconnected(code: code.rawValue) }
		}

		func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
			guard let socket = task as? URLSessionWebSocketTask else { return }
			// A failed HTTP upgrade or lost network may never deliver a close frame.
			// URL errors can contain the ID token, so report only the close code.
			proxy?.process(socket) { $0.disconnected(code: socket.closeCode.rawValue) }
		}

		func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
						newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
			// The handshake URL contains credentials intended only for the configured relay.
			completionHandler(nil)
		}
	}

	// Ignore late callbacks from stopped or superseded tasks, including duplicate
	// close notifications from the receive handler and the session delegate.
	private func process(_ socket: URLSessionWebSocketTask, _ action: @escaping (DataProxyConnect) -> Void) {
		processingQueue.async { [weak self] in
			guard let self = self, self.webSocket === socket else { return }
			action(self)
		}
	}

	private func opened(_ socket: URLSessionWebSocketTask) {
		LogManager.log("Connection to Connect relay opened", level: .info)
		handshakeTimer = timer(after: ConnectConstants.handshakeTimeout) { proxy in
			proxy.disconnected(code: 0)
		}
		pingTimer = timer(after: 300, repeating: .seconds(300)) { proxy in
			proxy.ping(socket)
		}
		receive(from: socket)
	}

	private func receive(from socket: URLSessionWebSocketTask) {
		socket.receive { [weak self] result in
			self?.process(socket) { proxy in
				switch result {
					case .success(let message):
						if case .data(let data) = message {
							proxy.onWSReceive(data: data)
						}
						proxy.receive(from: socket)
					case .failure:
						proxy.disconnected(code: socket.closeCode.rawValue)
				}
			}
		}
	}

	private func ping(_ socket: URLSessionWebSocketTask) {
		pingResponseTimer = timer(after: 60) { proxy in
			proxy.disconnected(code: 0)
		}
		socket.sendPing { [weak self] error in
			self?.process(socket) { proxy in
				proxy.pingResponseTimer?.cancel()
				proxy.pingResponseTimer = nil
				if error != nil {
					proxy.disconnected(code: socket.closeCode.rawValue)
				}
			}
		}
	}

	private func timer(after delay: TimeInterval, repeating interval: DispatchTimeInterval = .never,
					   action: @escaping (DataProxyConnect) -> Void) -> DispatchSourceTimer {
		let timer = DispatchSource.makeTimerSource(queue: processingQueue)
		timer.schedule(deadline: .now() + delay, repeating: interval)
		timer.setEventHandler { [weak self] in
			guard let self = self else { return }
			action(self)
		}
		timer.resume()
		return timer
	}

	private func closeSocket() {
		let socket = webSocket
		webSocket = nil
		isReady = false
		socket?.cancel(with: .normalClosure, reason: nil)
		handshakeTimer?.cancel()
		handshakeTimer = nil
		pingTimer?.cancel()
		pingTimer = nil
		pingResponseTimer?.cancel()
		pingResponseTimer = nil
		let clients = connectionsLock.withWriteLock {
			let clients = connections
			connectionsMap.removeAll()
			return clients
		}
		for client in clients {
			client.isConnected.value = false
			client.cancelAllTimers()
		}
	}

	private func disconnected(code: Int) {
		LogManager.log("Connection to Connect relay lost (code \(code))", level: .info)
		closeSocket()
		let state = ConnectCloseCode.serverState(for: code)
		let canRetry = state == .errorInternet || state == .errorExternal
		let shouldRetry = canRetry && DispatchQueue.main.sync {
			(NSApplication.shared.delegate as? AppDelegate)?.isSetupMode == false
		}
		if shouldRetry {
			let delay = pow(2.0, Double(connectionRecoveryCount)) + Double.random(in: 0..<1)
			connectionRecoveryCount = min(8, connectionRecoveryCount + 1)
			connectionRecoveryTimer = timer(after: delay) { $0.connect() }
		}
		delegate?.dataProxy(self, didStopWithState: state, isRecoverable: shouldRetry)
	}

	// MARK: - Outgoing frames

	private func sendFrame(_ data: Data, onSent: (() -> Void)? = nil) {
		guard isReady, let socket = webSocket else { return }
		socket.send(.data(data)) { [weak self] error in
			self?.process(socket) { proxy in
				if error != nil {
					proxy.disconnected(code: socket.closeCode.rawValue)
				} else {
					onSent?()
				}
			}
		}
	}

	func send(message data: Data, to client: ClientConnection?, encrypt: Bool, onSent: (() -> Void)?) {
		// A single message handler can stream many attachment chunks. Submit each
		// one directly when already on the queue, instead of buffering the whole file.
		runOnQueueAsync(queue: processingQueue, key: processingKey) { [weak self] in
			guard let self = self, self.isReady else { return }
			if let client = client, self.connectionsMap[client.id] !== client { return }
			self.sendMessage(data, to: client, encrypt: encrypt, onSent: onSent)
		}
	}

	private func sendMessage(_ data: Data, to client: ClientConnection?, encrypt: Bool, onSent: (() -> Void)?) {
		//Encrypting the content if requested and a password is set
		let secureData: Data
		let supportsEncryption = !PreferencesManager.shared.password.isEmpty
		let isEncrypted = encrypt && supportsEncryption
		if isEncrypted {
			do {
				secureData = try networkEncrypt(data: data)
			} catch {
				LogManager.log("Failed to encrypt data for Connect proxy: \(error)", level: .error)
				SentrySDK.capture(error: error)
				return
			}
		} else {
			secureData = data
		}

		let protection: ConnectPayloadProtection = isEncrypted ? .encrypted :
			(supportsEncryption ? .plaintext : .encryptionDisabled)
		sendFrame(protection.frame(payload: secureData, to: client?.id), onSent: onSent)
	}

	func send(pushNotification data: Data, version: Int) {
		processingQueue.async { [weak self] in
			guard let self = self, self.isReady else { return }
			var packer = BytePacker(capacity: MemoryLayout<Int32>.size * 6 + data.count)
			packer.pack(int: ConnectNHT.serverNotifyPush.rawValue)
			packer.pack(int: Int32(version))
			packer.pack(int: 2)
			packer.pack(int: CommConst.version)
			packer.pack(int: CommConst.subVersion)
			packer.pack(data: data)
			self.sendFrame(packer.data)
		}
	}

	func disconnect(client: ClientConnection) {
		processingQueue.async { [weak self] in
			guard let self = self, self.connectionsMap[client.id] === client else { return }
			self.disconnect(clientID: client.id)
		}
	}

	private func disconnect(clientID: Int32) {
		var packer = BytePacker(capacity: MemoryLayout<Int32>.size * 2)
		packer.pack(int: ConnectNHT.serverClose.rawValue)
		packer.pack(int: clientID)
		sendFrame(packer.data)
		removeClient(clientID: clientID)
	}

	// MARK: - Incoming frames

	private func onWSReceive(data: Data) {
		do {
			var messagePacker = BytePacker(from: data)

			//Unpack the message type
			let messageTypeRaw = try messagePacker.unpackInt()
			guard let messageType = ConnectNHT(rawValue: messageTypeRaw) else {
				LogManager.log("Received unknown NHT \(messageTypeRaw) from Connect relay", level: .error)
				return
			}

			guard isReady || messageType == .connectionOK else { return }
			switch messageType {
				case .connectionOK:
					completeHandshake()

				case .serverOpen:
					let clientID = try messagePacker.unpackInt()
					addClient(clientID: clientID)

				case .serverClose:
					let clientID = try messagePacker.unpackInt()
					removeClient(clientID: clientID)

				case .serverProxy:
					let clientID = try messagePacker.unpackInt()

					let encryptionValue = try messagePacker.unpackByte()
					guard let protection = ConnectPayloadProtection(rawValue: encryptionValue) else {
						LogManager.log("Received unknown encryption value: \(encryptionValue)", level: .notice)
						break
					}

					var payload = try messagePacker.unpackData()

					//Decrypt the data
					if protection == .encrypted {
						do {
							payload = try networkDecrypt(data: payload)
						} catch {
							LogManager.log("Failed to decrypt payload from Connect proxy: \(error)", level: .notice)
							break
						}
					}

					//Get the client
					let client = connectionsLock.withReadLock {
						connectionsMap[clientID]
					}

					//If the client couldn't be found, disconnect them
					guard let client = client else {
						LogManager.log("Received message from unknown client \(clientID) from Connect proxy", level: .notice)

						disconnect(clientID: clientID)
						break
					}

					let isSecure = protection.allowsSensitiveMessages(passwordConfigured: !PreferencesManager.shared.password.isEmpty)
					delegate?.dataProxy(self, didReceive: payload, from: client, wasEncrypted: isSecure)

				default: break
			}
		} catch {
			LogManager.log("Failed to unpack message from Connect relay: \(error)", level: .error)
		}
	}

	private func completeHandshake() {
		guard !isReady else { return }
		isReady = true
		handshakeTimer?.cancel()
		handshakeTimer = nil
		connectionRecoveryCount = 0
		delegate?.dataProxyDidStart(self)
	}

	private func addClient(clientID: Int32) {
		guard connectionsMap[clientID] == nil else { return }
		//Create the client
		let client = ClientConnection(id: clientID)

		//Add the client
		let connectionCount = connectionsLock.withWriteLock { () -> Int in
			connectionsMap[clientID] = client
			return connectionsMap.count
		}

		//Log the event
		LogManager.log("Client connected from Connect proxy (\(clientID))", level: .info)

		//Notify the delegate
		delegate?.dataProxy(self, didConnectClient: client, totalCount: connectionCount)
	}

	private func removeClient(clientID: Int32) {
		//Remove the client
		let (client, connectionCount) = connectionsLock.withWriteLock { () -> (ClientConnection?, Int) in
			let client = connectionsMap[clientID]
			connectionsMap[clientID] = nil
			return (client, connectionsMap.count)
		}

		//Make sure the client existed
		guard let client = client else {
			LogManager.log("Tried to deregister unknown client \(clientID) via Connect proxy", level: .info)
			return
		}

		//Log the event
		LogManager.log("Client disconnected from Connect proxy (\(clientID))", level: .info)

		client.isConnected.value = false
		client.cancelAllTimers()
		delegate?.dataProxy(self, didDisconnectClient: client, totalCount: connectionCount)
	}
}
