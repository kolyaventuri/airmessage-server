//
// Created by Cole Feuer on 2021-10-02.
//

import Foundation
import AppKit
import Sentry

class UpdateHelper {
	//Constants
	private static let updateBaseURL = httpsURL(Bundle.main.object(forInfoDictionaryKey: "UPDATE_BASE_URL") as? String)
	static var isConfigured: Bool { updateBaseURL != nil }

	static func httpsURL(_ value: String?) -> URL? {
		guard let value, let components = URLComponents(string: value),
			  components.scheme?.lowercased() == "https",
			  let host = components.host, !host.isEmpty,
			  components.user == nil, components.password == nil else { return nil }
		return components.url
	}

	private static let updateCheckInterval: TimeInterval = 60 * 60 * 24
	
	//Pending update state
	private(set) static var pendingUpdate: UpdateStruct?
	
	//Timer for periodic update checks
	private static var updateTimer: Timer?
	
	//The currently displayed update prompt window
	private static var updatePromptWindow: NSWindow?
	
	//Incremented update ID value
	private static var nextUpdateID: Int32 = 0
	
	/**
	 Queries the online server for available updates
	 - Parameters:
	   - onError: A callback to run if an error occurs
	   - onUpdate: A callback to run if an update is found.
	    		   Called with the update data, or nil if the app is up-to-date,
	    		   and a boolean that represents whether this update is new information.
	 */
	public static func checkUpdates(onError: ((UpdateError) -> Void)?, onUpdate: @escaping (UpdateStruct?, Bool) -> Void) {
		guard let updateBaseURL else {
			onError?(.parseError)
			return
		}
		let fileName = PreferencesManager.shared.betaUpdates ? "server-beta.json" : "server.json"
		let request = URLRequest(url: updateBaseURL.appendingPathComponent(fileName), cachePolicy: .reloadIgnoringLocalCacheData)
		let task = URLSession.shared.dataTask(with: request) { [self] (data, response, error) in
			func notifyError(_ error: UpdateError) {
				if let onError = onError {
					DispatchQueue.main.async { onError(error) }
				}
			}
			
			if let error = error {
				LogManager.log("Failed to download updates: \(error)", level: .notice)
				notifyError(.networkError(error: error))
				return
			}
			
			guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode),
				  let data else {
				LogManager.log("No update data available", level: .notice)
				notifyError(.parseError)
				return
			}
			
			let updateData: UpdateCheckResult
			do {
				updateData = try JSONDecoder().decode(UpdateCheckResult.self, from: data)
			} catch {
				LogManager.log("Failed to parse update data: \(error)", level: .notice)
				SentrySDK.capture(error: error)
				notifyError(.parseError)
				return
			}
			
			//Checking if the update is newer
			guard updateData.versionCode > Int(Bundle.main.infoDictionary!["CFBundleVersion"] as! String)! else {
				LogManager.log("No newer update available", level: .info)
				DispatchQueue.main.async {
					let updateNew = pendingUpdate != nil
					pendingUpdate = nil
					onUpdate(nil, updateNew)
				}
				return
			}
			
			//Ignoring if the update is incompatible
			var versionSplit: [Int] = []
			for version in updateData.osRequirement.components(separatedBy: ".") {
				guard let versionInt = Int(version) else {
					LogManager.log("Failed to parse OS version int \(version) in \(updateData.osRequirement)", level: .notice)
					SentrySDK.capture(message: "Failed to parse OS version int \(version) in \(updateData.osRequirement)")
					notifyError(.parseError)
					return
				}
				versionSplit.append(versionInt)
			}
			
			var minimumVersion = OperatingSystemVersion()
			switch versionSplit.count {
				case 3..<Int.max:
					minimumVersion.patchVersion = versionSplit[2]
					fallthrough
				case 2:
					minimumVersion.minorVersion = versionSplit[1]
					fallthrough
				case 1:
					minimumVersion.majorVersion = versionSplit[0]
					fallthrough
				default:
					break
			}
			
			guard ProcessInfo.processInfo.isOperatingSystemAtLeast(minimumVersion) else {
				LogManager.log("Can't apply update, required OS version is \(minimumVersion.majorVersion).\(minimumVersion.minorVersion).\(minimumVersion.patchVersion)", level: .info)
				notifyError(.osCompatibilityError(minVersion: minimumVersion))
				return
			}
			
			//Parsing the protocol requirement
			var protocolSplit: [Int32] = []
			for version in updateData.protocolRequirement.components(separatedBy: ".") {
				guard let versionInt = Int32(version) else {
					LogManager.log("Failed to parse protocol version int \(version) in \(updateData.protocolRequirement)", level: .notice)
					SentrySDK.capture(message: "Failed to parse protocol version int \(version) in \(updateData.protocolRequirement)")
					notifyError(.parseError)
					return
				}
				protocolSplit.append(versionInt)
			}
			
			//Indexing update notes
			guard !updateData.notes.isEmpty else {
				LogManager.log("Can't apply update, no update notes found", level: .notice)
				notifyError(.parseError)
				return
			}
			
			let updateNotesDict = updateData.notes.reduce(into: [String: String]()) { (array, notes) in
				array[notes.lang] = notes.message
			}
			
			//Find a matching locale
			let updateNotes: String
			if let languageCode = Locale.autoupdatingCurrent.languageCode,
			   let languageNotes = updateNotesDict[languageCode] {
				updateNotes = languageNotes
			} else {
				//Default to the first locale
				updateNotes = updateData.notes[0].message
			}
			
			//Get the download URL
			guard let downloadURL = httpsURL(updateData.url) else {
				LogManager.log("Can't apply update, invalid URL \(updateData.url)", level: .notice)
				SentrySDK.capture(message: "Can't apply update, invalid URL \(updateData.url)")
				notifyError(.parseError)
				return
			}
			
			DispatchQueue.main.async {
				//Checking if this update is the same as the pending update
				if let pendingUpdate = pendingUpdate,
				   pendingUpdate.versionCode == updateData.versionCode,
				   pendingUpdate.versionName == updateData.versionName,
				   pendingUpdate.downloadURL == downloadURL {
					LogManager.log("Discovered matching update \(updateData.versionName)", level: .info)
					onUpdate(pendingUpdate, false)
				} else {
					LogManager.log("Discovered new update \(updateData.versionName) (ID \(nextUpdateID))", level: .info)
					
					//Setting the pending update
					let updateStruct = UpdateStruct(
							id: nextUpdateID,
							protocolRequirement: protocolSplit,
							versionCode: updateData.versionCode,
							versionName: updateData.versionName,
							notes: updateNotes,
							downloadURL: downloadURL
					)
					nextUpdateID &+= 1
					
					pendingUpdate = updateStruct
					onUpdate(updateStruct, true)
				}
			}
		}
		task.resume()
	}
	
	/**
	 Starts background checking of updates
	 */
	public static func startUpdateTimer() {
		guard isConfigured, updateTimer == nil else { return }
		
		let timer = Timer.scheduledTimer(timeInterval: UpdateHelper.updateCheckInterval, target: self, selector: #selector(updateTimerCheck), userInfo: nil, repeats: true)
		timer.fire() //Check for updates immediately
		updateTimer = timer
	}
	
	/**
	 Stops background checking of updates
	 */
	public static func stopUpdateTimer() {
		updateTimer?.invalidate()
		updateTimer = nil
	}
	
	@objc private static func updateTimerCheck() {
		LogManager.log("Running automatic update check", level: .info)
		
		//Check for updates, show window
		checkUpdates(onError: nil, onUpdate: { update, isNew in
			if isNew {
				//Notify connected clients of an update
				DispatchQueue.global(qos: .default).async {
					ConnectionManager.shared.send(update: update)
				}
			}
			
			//Show the update window
			showUpdateWindow(for: update, isNew: isNew, backgroundMode: true)
		})
	}
	
	/**
	 Handles the display of a window that prompts the user to update.
	 If no update is available, the window is closed.
	 
	 - Parameters:
	   - update: The update to display, or nil if there is no update
	   - isNew: If the update changed from the previous time this window was shown
	   - backgroundMode: Whether to pass up focus to this window
	 */
	public static func showUpdateWindow(for update: UpdateStruct?, isNew: Bool, backgroundMode: Bool) {
		if let window = updatePromptWindow {
			//If this is a new update or no update is available, close the window
			if isNew || update == nil {
				window.close()
				updatePromptWindow = nil
			}
			//If this is not a new update, re-focus the window
			else if update != nil {
				if !backgroundMode {
					//Focus the window
					window.makeKey()
				}
				
				//Don't create a new window
				return
			}
		}
		
		//Get update data
		guard let updateData = pendingUpdate else { return }
		
		//Show window
		let storyboard = NSStoryboard(name: "Main", bundle: nil)
		let windowController = storyboard.instantiateController(withIdentifier: "SoftwareUpdate") as! NSWindowController
		let viewController = windowController.window!.contentViewController as! SoftwareUpdateViewController
		viewController.updateData = updateData
		windowController.showWindow(nil)
		
		//Save the window reference for later
		updatePromptWindow = windowController.window!
		
		//Register for updates when the window closes
		NotificationCenter.default.addObserver(self, selector: #selector(onUpdateWindowClose), name: NSWindow.willCloseNotification, object: nil)
	}
	
	@objc private static func onUpdateWindowClose() {
		//Clean up references
		updatePromptWindow = nil
		
		//Unregister the observer
		NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
	}
}

private struct UpdateCheckResult: Decodable {
	let versionCode: Int32
	let versionName: String
	let osRequirement: String
	let protocolRequirement: String
	let notes: [UpdateNotes]
	let url: String
}

private struct UpdateNotes: Decodable {
	let lang: String
	let message: String
}

enum UpdateError: Error, LocalizedError {
	case networkError(error: Error)
	case parseError
	case osCompatibilityError(minVersion: OperatingSystemVersion)
	
	var errorDescription: String? {
		switch self {
			case .networkError(let error):
				return error.localizedDescription
			case .parseError:
				return NSLocalizedString("message.update.error.parse", comment: "")
			case .osCompatibilityError(let minVersion):
				return String(format: NSLocalizedString("message.update.error.os_compat", comment: ""), minVersion.majorVersion, minVersion.minorVersion, minVersion.patchVersion)
		}
	}
}
