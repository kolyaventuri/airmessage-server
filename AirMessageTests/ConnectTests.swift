import XCTest
@testable import AirMessage

final class ConnectTests: XCTestCase {
	func testEndpointRequiresAValidSecureRelay() {
		for value in [nil, "", "  ", "wss://", "ws://relay.test", "https://relay.test",
					  "wss://account@relay.test", "wss://relay.test:65536", "wss://relay.test/#part"] {
			XCTAssertNil(ConnectConstants.parseEndpoint(value))
		}
		XCTAssertEqual(ConnectConstants.parseEndpoint(" wss://relay.test:8443/path ")?.absoluteString,
					   "wss://relay.test:8443/path")
	}

	func testRegistrationSendsOnlyTokenAndRelayParameters() throws {
		let endpoint = try XCTUnwrap(ConnectConstants.parseEndpoint("wss://relay.test:8443/connect"))
		let request = try XCTUnwrap(ConnectConstants.request(to: endpoint, installationID: "ABC",
															userID: "user", idToken: "a&b+c="))
		XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "app")
		let url = try XCTUnwrap(request.url)
		XCTAssertEqual(url.host, "relay.test")
		XCTAssertEqual(url.port, 8443)
		XCTAssertEqual(url.path, "/connect")
		XCTAssertTrue(url.absoluteString.contains("%2B"))
		let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
		XCTAssertEqual(components.queryItems, [
			URLQueryItem(name: "communications", value: "1"),
			URLQueryItem(name: "is_server", value: "true"),
			URLQueryItem(name: "installation_id", value: "ABC"),
			URLQueryItem(name: "id_token", value: "a&b+c=")
		])
	}

	func testReconnectSendsUserIDInsteadOfToken() throws {
		let endpoint = try XCTUnwrap(ConnectConstants.parseEndpoint("wss://relay.test"))
		let request = try XCTUnwrap(ConnectConstants.request(to: endpoint, installationID: "XYZ",
															userID: "known-user", idToken: nil))
		let url = try XCTUnwrap(request.url)
		let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
		XCTAssertTrue(items.contains(URLQueryItem(name: "user_id", value: "known-user")))
		XCTAssertFalse(items.contains { $0.name == "id_token" })
	}

	func testProxyFramesKeepBigEndianHeadersAndEncryptionFlags() {
		let payload = Data([0x00, 0x37, 0xFF])
		let clientFrame = ConnectPayloadProtection.encrypted.frame(payload: payload, to: 0x01020304)
		XCTAssertEqual(clientFrame, Data([0, 0, 0, 210, 1, 2, 3, 4, 0x9C]) + payload)
		let broadcast = ConnectPayloadProtection.plaintext.frame(payload: payload, to: nil)
		XCTAssertEqual(broadcast, Data([0, 0, 0, 211, 0x9B]) + payload)
		let noPassword = ConnectPayloadProtection.encryptionDisabled.frame(payload: payload, to: nil)
		XCTAssertEqual(noPassword, Data([0, 0, 0, 211, 0x9A]) + payload)
	}

	func testRelayFlagMustMatchServerEncryptionPolicy() {
		XCTAssertTrue(ConnectPayloadProtection.encrypted.allowsSensitiveMessages(passwordConfigured: true))
		XCTAssertTrue(ConnectPayloadProtection.encryptionDisabled.allowsSensitiveMessages(passwordConfigured: false))
		XCTAssertFalse(ConnectPayloadProtection.encryptionDisabled.allowsSensitiveMessages(passwordConfigured: true))
		XCTAssertFalse(ConnectPayloadProtection.plaintext.allowsSensitiveMessages(passwordConfigured: true))
		XCTAssertFalse(ConnectPayloadProtection.plaintext.allowsSensitiveMessages(passwordConfigured: false))
	}

	func testWebSocketAndRelayCloseCodes() {
		for code in [0, 1000, 1011, 1012, 1013, 1014, 1015] {
			XCTAssertEqual(ConnectCloseCode.serverState(for: code), .errorInternet)
		}
		XCTAssertEqual(ConnectCloseCode.serverState(for: 1002), .errorConnBadRequest)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 1008), .errorConnBadRequest)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4000), .errorConnOutdated)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4001), .errorExternal)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4002), .errorExternal)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4003), .errorConnValidation)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4004), .errorConnToken)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4005), .errorConnActivation)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4006), .errorConnAccountConflict)
		XCTAssertEqual(ConnectCloseCode.serverState(for: 4099), .errorExternal)
	}
}
