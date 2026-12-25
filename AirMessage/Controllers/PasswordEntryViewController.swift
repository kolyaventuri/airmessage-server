//
//  PasswordEntry.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-01-04.
//

import AppKit

class PasswordEntryViewController: NSViewController {
	@IBOutlet weak var secureField: NSSecureTextField!
	@IBOutlet weak var plainField: NSTextField!

	@IBOutlet weak var strengthLabel: NSTextField!

	@IBOutlet weak var confirmButton: NSButton!

	private var currentTextField: NSTextField!

	var onSubmit: (() -> Void)?

	static func canOpen(in window: NSWindow) -> Bool {
		do {
			try PreferencesManager.shared.initializeKeychain()
			return true
		} catch {
			KeychainManager.getErrorAlert(error).beginSheetModal(for: window)
			return false
		}
	}

	override func viewDidLoad() {
		super.viewDidLoad()

		secureField.delegate = self
		plainField.delegate = self

		currentTextField = secureField
		currentTextField.stringValue = PreferencesManager.shared.password

		//Perform initial UI update
		updateUI()
	}

	@IBAction func onClickPasswordVisibility(_ sender: NSButton) {
		//Toggle password visibility
		if sender.state == .on {
			secureField.isHidden = true
			plainField.isHidden = false
			plainField.stringValue = secureField.stringValue
			plainField.becomeFirstResponder()

			currentTextField = plainField
		} else {
			secureField.isHidden = false
			plainField.isHidden = true
			secureField.stringValue = plainField.stringValue
			secureField.becomeFirstResponder()

			currentTextField = secureField
		}
	}

	func updateUI() {
		confirmButton.isEnabled = !getText().isEmpty

		//Update the password strength label
		strengthLabel.stringValue = String(format: NSLocalizedString("label.password_strength", comment: ""), getPasswordStrengthLabel(calculatePasswordStrength(getText())))
	}

	func getText() -> String { currentTextField.stringValue }

	@IBAction func onClickConfirm(_ sender: NSButton) {
		let password = getText()
		guard !password.isEmpty else { return }
		do {
			try PreferencesManager.shared.setPassword(password)
		} catch {
			KeychainManager.getErrorAlert(error).beginSheetModal(for: view.window!)
			return
		}

		dismiss(self)
		onSubmit?()
	}
}

extension PasswordEntryViewController: NSTextFieldDelegate {
	func controlTextDidChange(_ obj: Notification) {
		updateUI()
	}
}
