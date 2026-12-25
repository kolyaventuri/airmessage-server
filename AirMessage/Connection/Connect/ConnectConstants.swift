//
//  ConnectConstants.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-11-23.
//

import Foundation

enum ConnectConstants {
	static var endpoint: URL? {
		parseEndpoint(Bundle.main.object(forInfoDictionaryKey: "CONNECT_ENDPOINT") as? String)
	}

	static func parseEndpoint(_ value: String?) -> URL? {
		guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
			  let components = URLComponents(string: value),
			  components.scheme?.lowercased() == "wss",
			  let host = components.host, !host.isEmpty,
			  components.user == nil, components.password == nil, components.fragment == nil,
			  (1...65535).contains(components.port ?? 443) else { return nil }
		return components.url
	}

	static func request(to endpoint: URL, installationID: String, userID: String, idToken: String?) -> URLRequest? {
		guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
		components.queryItems = [
			URLQueryItem(name: "communications", value: String(commVer)),
			URLQueryItem(name: "is_server", value: "true"),
			URLQueryItem(name: "installation_id", value: installationID),
			idToken.map { URLQueryItem(name: "id_token", value: $0) } ?? URLQueryItem(name: "user_id", value: userID)
		]
		// Form-style query parsers would otherwise decode a literal plus as a space.
		components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
		guard let url = components.url else { return nil }
		var request = URLRequest(url: url)
		request.setValue("app", forHTTPHeaderField: "Origin")
		return request
	}

	//AirMessage Connect communications version
	static let commVer = 1
	
	//Timeout for handshake from server
	static let handshakeTimeout: TimeInterval = 15
}

enum ConnectNHT: Int32 {
	//Shared Net header types
	/*
	 * The connected device has been connected successfully
	 */
	case connectionOK = 0
	
	//Client-only net header types
	
	/*
	 * Proxy the message to the server (client -> connect)
	 *
	 * payload - data
	 */
	case clientProxy = 100
	
	/*
	 * Add an item to the list of FCM tokens (client -> connect)
	 *
	 * string - registration token
	 */
	case clientAddFCMToken = 110
	
	/*
	 * Remove an item from the list of FCM tokens (client -> connect)
	 *
	 * string - registration token
	 */
	case clientRemoveFCMToken = 111
	
	//Server-only net header types
	
	/*
	 * Notify a new client connection (connect -> server)
	 *
	 * int - connection ID
	 */
	case serverOpen = 200
	
	/*
	 * Close a connected client (server -> connect)
	 * Notify a closed connection (connect -> server)
	 *
	 * int - connection ID
	 */
	case serverClose = 201
	
	/*
	 * Proxy the message to the client (server -> connect)
	 * Receive data from a connected client (connect -> server)
	 *
	 * int - connection ID
	 * payload - data
	 */
	case serverProxy = 210
	
	/*
	 * Proxy the message to all connected clients (server -> connect)
	 *
	 * payload - data
	 */
	case serverProxyBroadcast = 211
	
	/*
	 * Notify offline clients of a new message
	 */
	case serverNotifyPush = 212
}

enum ConnectPayloadProtection: Int8 {
	case encrypted = -100
	case plaintext = -101
	case encryptionDisabled = -102

	// Call only after successful decryption for .encrypted frames. Accounts
	// without a password rely on transport security for .encryptionDisabled.
	func allowsSensitiveMessages(passwordConfigured: Bool) -> Bool {
		self == .encrypted || (self == .encryptionDisabled && !passwordConfigured)
	}

	func frame(payload: Data, to clientID: Int32?) -> Data {
		var packer = BytePacker(capacity: payload.count + 9)
		if let clientID = clientID {
			packer.pack(int: ConnectNHT.serverProxy.rawValue)
			packer.pack(int: clientID)
		} else {
			packer.pack(int: ConnectNHT.serverProxyBroadcast.rawValue)
		}
		packer.pack(byte: rawValue)
		packer.pack(data: payload)
		return packer.data
	}
}

enum ConnectCloseCode: Int {
	case incompatibleProtocol = 4000 //No protocol version matching the one requested
	case noGroup = 4001 //There is no active group with a matching ID
	case noCapacity = 4002 //The client's group is at capacity
	case accountValidation = 4003 //This account couldn't be validated
	case serverTokenRefresh = 4004 //The server's provided installation ID is out of date; log in again to re-link this device
	case noActivation = 4005 //This user's account is not activated
	case otherLocation = 4006 //Logged in from another location

	static func serverState(for code: Int) -> ServerState {
		switch code {
			case 0, 1000, 1011...1015: return .errorInternet
			case 1002, 1008: return .errorConnBadRequest
			case incompatibleProtocol.rawValue: return .errorConnOutdated
			case accountValidation.rawValue: return .errorConnValidation
			case serverTokenRefresh.rawValue: return .errorConnToken
			case noActivation.rawValue: return .errorConnActivation
			case otherLocation.rawValue: return .errorConnAccountConflict
			default: return .errorExternal
		}
	}
}
