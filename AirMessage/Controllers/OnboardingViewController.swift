//
//  ViewControllerOnboarding.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-01-03.
//

import Foundation
import AppKit

class OnboardingViewController: NSViewController {
	private static var onboardingWindowController: NSWindowController?

	static func open() {
		if let window = onboardingWindowController?.window, window.isVisible {
			window.makeKeyAndOrderFront(self)
		} else {
			let storyboard = NSStoryboard(name: "Main", bundle: nil)
			let controller = storyboard.instantiateController(withIdentifier: "Onboarding") as! NSWindowController
			onboardingWindowController = controller
			controller.showWindow(nil)
		}
		NSApp.activate(ignoringOtherApps: true)
	}

	override func viewWillAppear() {
		super.viewWillAppear()
		guard let window = view.window else { return }
		window.isMovableByWindowBackground = true
		window.titlebarAppearsTransparent = true
		window.titleVisibility = .hidden
	}

	override func shouldPerformSegue(withIdentifier identifier: NSStoryboardSegue.Identifier, sender: Any?) -> Bool {
		guard identifier == "PasswordEntry", let window = view.window else { return false }
		return PasswordEntryViewController.canOpen(in: window)
	}

	override func prepare(for segue: NSStoryboardSegue, sender: Any?) {
		guard let passwordEntry = segue.destinationController as? PasswordEntryViewController else { return }
		passwordEntry.onSubmit = { [weak self] in
			PreferencesManager.shared.serverPort = defaultServerPort
			PreferencesManager.shared.isConfigured = true
			ConnectionManager.shared.setProxy(DataProxyTCP(port: defaultServerPort))
			NotificationNames.postUpdateSetupMode(false)
			launchServer()
			self?.view.window?.close()
		}
	}
}
