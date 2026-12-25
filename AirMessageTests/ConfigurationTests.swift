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
	func testSetupOffersOneDefaultAction() throws {
		let storyboard = NSStoryboard(name: "Main", bundle: .main)
		let controller = try XCTUnwrap(storyboard.instantiateController(withIdentifier: "Onboarding") as? NSWindowController)
		let onboarding = try XCTUnwrap(controller.contentViewController as? OnboardingViewController)
		let buttons = onboarding.view.subviews.compactMap { $0 as? NSButton }
		XCTAssertEqual(buttons.count, 1)
		XCTAssertEqual(buttons.first?.keyEquivalent, "\r")
	}

	@MainActor
	func testPortIsAvailableInPreferences() throws {
		let storyboard = NSStoryboard(name: "Main", bundle: .main)
		let controller = try XCTUnwrap(storyboard.instantiateController(withIdentifier: "Preferences") as? NSWindowController)
		let preferences = try XCTUnwrap(controller.contentViewController as? PreferencesViewController)
		_ = preferences.view
		let port = try XCTUnwrap(preferences.inputPort)
		XCTAssertTrue(port.isDescendant(of: preferences.view))
		XCTAssertFalse(port.isHiddenOrHasHiddenAncestor)
		XCTAssertEqual(port.stringValue, String(PreferencesManager.shared.serverPort))
	}

	func testOnlyExistingDirectSetupsAreRestored() throws {
		for oldMode: Int? in [nil, -1, 0, 1] {
			let suite = UUID().uuidString
			let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
			defer { defaults.removePersistentDomain(forName: suite) }
			if let oldMode {
				defaults.set(oldMode, forKey: "accountType")
				defaults.set(6789, forKey: "serverPort")
			}
			let preferences = PreferencesManager(defaults: defaults)
			preferences.registerPreferences()
			XCTAssertEqual(preferences.isConfigured, oldMode == 0)
			XCTAssertEqual(preferences.serverPort, oldMode == nil ? 1359 : 6789)
			XCTAssertFalse(preferences.faceTimeIntegration)

			preferences.isConfigured = true
			let reloaded = PreferencesManager(defaults: defaults)
			reloaded.registerPreferences()
			XCTAssertTrue(reloaded.isConfigured)
		}
	}
}
