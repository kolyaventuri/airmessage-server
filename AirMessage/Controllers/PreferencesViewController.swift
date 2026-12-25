//
//  ViewControllerPreferences.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-07-03.
//

import Foundation
import AppKit

class PreferencesViewController: NSViewController {
	private static var preferencesWindowController: NSWindowController?

	@IBOutlet weak var inputPort: NSTextField!
	@IBOutlet weak var groupFaceTime: NSStackView!
	@IBOutlet weak var checkboxFaceTime: NSButton!

	static func open() {
		//If we're already showing the window, just focus it
		if let window = preferencesWindowController?.window, window.isVisible {
			window.makeKeyAndOrderFront(self)
			NSApp.activate(ignoringOtherApps: true)
			return
		}

		let storyboard = NSStoryboard(name: "Main", bundle: nil)
		let windowController = storyboard.instantiateController(withIdentifier: "Preferences") as! NSWindowController
		windowController.showWindow(nil)
		preferencesWindowController = windowController
		NSApp.activate(ignoringOtherApps: true)
	}

	override func viewWillAppear() {
		super.viewWillAppear()
		preferredContentSize = view.fittingSize
	}

	override func viewDidLoad() {
		super.viewDidLoad()

		inputPort.stringValue = String(PreferencesManager.shared.serverPort)
		inputPort.formatter = PortFormatter()
		groupFaceTime.isHidden = !FaceTimeHelper.isSupported
		checkboxFaceTime.state = PreferencesManager.shared.faceTimeIntegration ? .on : .off
	}

	override func viewDidAppear() {
		super.viewDidAppear()

		//Set the window title
		view.window!.title = NSLocalizedString("label.preferences", comment: "")

		//Focus app
		NSApp.activate(ignoringOtherApps: true)
	}

	@IBAction func onClickClose(_ sender: NSButton) {
		view.window?.close()
	}

	@IBAction func onClickOK(_ sender: NSButton) {
		guard let port = Int(inputPort.stringValue), (1024...65535).contains(port) else {
			let alert = NSAlert()
			alert.alertStyle = .critical
			if inputPort.stringValue.isEmpty {
				alert.messageText = NSLocalizedString("message.enter_server_port", comment: "")
			} else {
				alert.messageText = String(format: NSLocalizedString("message.invalid_server_port", comment: ""), inputPort.stringValue)
			}
			alert.beginSheetModal(for: view.window!)
			return
		}

		let preferences = PreferencesManager.shared
		if port != preferences.serverPort {
			preferences.serverPort = port
			// Retry must use the new port even if the old listener failed to bind.
			let running = (NSApp.delegate as? AppDelegate)?.currentServerState == .running
			let manager = ConnectionManager.shared
			if running { manager.stop() }
			manager.setProxy(DataProxyTCP(port: port))
			if running { manager.start() }
		}

		let enableFaceTime = checkboxFaceTime.state == .on
		if FaceTimeHelper.isSupported && preferences.faceTimeIntegration != enableFaceTime {
			preferences.faceTimeIntegration = enableFaceTime
			updateFaceTimeIntegration()
		}
		view.window?.close()
	}

	override func shouldPerformSegue(withIdentifier identifier: NSStoryboardSegue.Identifier, sender: Any?) -> Bool {
		guard identifier == "PasswordEntry", let window = view.window else { return false }
		return PasswordEntryViewController.canOpen(in: window)
	}
}

private final class PortFormatter: NumberFormatter, @unchecked Sendable {
	override func isPartialStringValid(_ partialString: String, newEditingString newString: AutoreleasingUnsafeMutablePointer<Optional<NSString>>?, errorDescription error: AutoreleasingUnsafeMutablePointer<Optional<NSString>>?) -> Bool {
		guard partialString.count <= 5 && partialString.utf8.allSatisfy({ (48...57).contains($0) }) else {
			NSSound.beep()
			return false
		}
		return true
	}
}
