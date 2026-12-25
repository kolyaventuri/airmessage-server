//
// Created by Cole Feuer on 2021-06-27.
//

import Foundation

let defaultServerPort = 1359

class PreferencesManager {
	static let shared = PreferencesManager(defaults: .standard)
	private let defaults: UserDefaults

	init(defaults: UserDefaults) {
		self.defaults = defaults
	}

	private enum UDKeys: String {
		case serverPort
		case faceTimeIntegration
		case isConfigured
	}

	func registerPreferences() {
		// Older installations stored direct setup as the integer 0. A missing
		// value must still open setup, even though integer(forKey:) returns 0.
		if defaults.object(forKey: UDKeys.isConfigured.rawValue) == nil,
		   defaults.object(forKey: "accountType") as? Int == 0 {
			isConfigured = true
		}
		defaults.register(defaults: [
			UDKeys.serverPort.rawValue: defaultServerPort,
			UDKeys.faceTimeIntegration.rawValue: false
		])
	}

	var serverPort: Int {
		get { defaults.integer(forKey: UDKeys.serverPort.rawValue) }
		set { defaults.set(newValue, forKey: UDKeys.serverPort.rawValue) }
	}

	var faceTimeIntegration: Bool {
		get { defaults.bool(forKey: UDKeys.faceTimeIntegration.rawValue) }
		set { defaults.set(newValue, forKey: UDKeys.faceTimeIntegration.rawValue) }
	}

	var isConfigured: Bool {
		get { defaults.bool(forKey: UDKeys.isConfigured.rawValue) }
		set { defaults.set(newValue, forKey: UDKeys.isConfigured.rawValue) }
	}

	// MARK: Keychain
	
	private enum KeychainAccount: String, CaseIterable {
		case password = "airmessage-password"
		case installationID = "airmessage-installation"
	}
	
	private var keychainInitialized = false
	private var keychainValues = [String: String]()
	
	func initializeKeychain() throws {
		try runOnMain {
			guard !keychainInitialized else { return }
			
			do {
				//Load all Keychain accounts into the cache map
				for account in KeychainAccount.allCases {
					keychainValues[account.rawValue] = try KeychainManager.getValue(for: account.rawValue)
				}
				
				//Generate an installation ID if one isn't present
				if keychainValues[KeychainAccount.installationID.rawValue] == nil {
					let generatedInstallationID = UUID().uuidString
					try setValue(generatedInstallationID, for: KeychainAccount.installationID)
				}
				
				keychainInitialized = true
			} catch {
				LogManager.log("Failed to load Keychain values: \(error.localizedDescription)", level: .notice)
				
				//Rethrow error
				throw error
			}
		}
	}
	
	private func setValue(_ value: String, for account: KeychainAccount) throws {
		try runOnMain {
			guard !value.isEmpty else { throw KeychainError.emptyValue }
			try KeychainManager.setValue(value, for: account.rawValue)
			keychainValues[account.rawValue] = value
		}
	}
	
	var password: String {
		runOnMain {
			keychainValues[KeychainAccount.password.rawValue] ?? ""
		}
	}
	
	func setPassword(_ password: String) throws {
		try setValue(password, for: KeychainAccount.password)
	}
	
	var installationID: String {
		runOnMain {
			keychainValues[KeychainAccount.installationID.rawValue]!
		}
	}
}
