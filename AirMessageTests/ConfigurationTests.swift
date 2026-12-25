import XCTest
import AppKit
@testable import AirMessage

final class ConfigurationTests: XCTestCase {
	func testHostSkipsServerStartup() {
		XCTAssertTrue(isTestHost)
		XCTAssertNil(ConnectionManager.shared.connections)
		XCTAssertFalse(FaceTimeHelper.isRunning)
	}

	@MainActor
	func testOnboardingMatchesBuildConfiguration() throws {
		let storyboard = NSStoryboard(name: "Main", bundle: .main)
		let controller = try XCTUnwrap(storyboard.instantiateController(withIdentifier: "Onboarding") as? NSWindowController)
		let onboarding = try XCTUnwrap(controller.contentViewController as? OnboardingViewController)
		let buttons = onboarding.view.subviews.compactMap { $0 as? NSButton }
		let configured = ConnectConfiguration.current != nil
		XCTAssertEqual(buttons.count, configured ? 2 : 1)
		XCTAssertEqual(buttons.filter { $0.keyEquivalent == "\r" }.count, 1)
		XCTAssertEqual(onboarding.shouldPerformSegue(withIdentifier: "AccountConnect", sender: nil), configured)
	}

	@MainActor
	func testUpdateSettingsMatchBuildConfiguration() throws {
		let storyboard = NSStoryboard(name: "Main", bundle: .main)
		let controller = try XCTUnwrap(storyboard.instantiateController(withIdentifier: "Preferences") as? NSWindowController)
		let preferences = try XCTUnwrap(controller.contentViewController as? PreferencesViewController)
		_ = preferences.view
		XCTAssertEqual(preferences.groupUpdates.isHidden, !UpdateHelper.isConfigured)
	}

	func testConnectRequiresCompleteConfiguration() throws {
		let configured = [
			"CONNECT_ENDPOINT": "wss://relay.example.org",
			"FIREBASE_API_KEY": "test-key",
			"GOOGLE_OAUTH_CLIENT_ID": "test-id",
			"GOOGLE_OAUTH_CLIENT_SECRET": "test-secret"
		]
		let config = try XCTUnwrap(ConnectConfiguration(info: configured))
		let request = try config.signInRequest(idToken: "test+token&", callbackURL: "http://127.0.0.1:9090/")
		XCTAssertEqual(request.url?.absoluteString, "https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=test-key")
		let data = try XCTUnwrap(request.httpBody)
		let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
		XCTAssertEqual(body["postBody"] as? String, "id_token=test%2Btoken%26&providerId=google.com")
		XCTAssertEqual(body["returnSecureToken"] as? Bool, true)
		XCTAssertNil(ConnectConfiguration(info: [:]))
		for key in configured.keys {
			var incomplete = configured
			incomplete[key] = " "
			XCTAssertNil(ConnectConfiguration(info: incomplete))
		}
	}

	func testOnlyHTTPSUpdateURLsAreAccepted() {
		XCTAssertNotNil(UpdateHelper.httpsURL("https://example.org/releases"))
		for url in ["", "https:", "http://example.org", "https://user@example.org", "file:///path", "custom:action"] {
			XCTAssertNil(UpdateHelper.httpsURL(url))
		}
	}
}
