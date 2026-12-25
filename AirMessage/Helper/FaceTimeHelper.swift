//
//  FaceTimeHelper.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-12-03.
//

import Foundation
import Sentry

// FaceTime UI scripting and timer state are confined to the main queue.
enum FaceTimeHelper {
	private static var incomingCallTimer: DispatchSourceTimer?
	private static var outgoingCallTimer: DispatchSourceTimer?
	private static var acceptEntryTimer: DispatchSourceTimer?
	private static var outgoingCallListeners: [(InitiateCallResult) -> Void] = []
	private static var acceptEntryListeners: [(Error?) -> Void] = []
	private(set) static var currentIncomingCaller: String?

	static var isSupported: Bool {
		// The FaceTime scripts rely on localized UI labels.
		["en", "fr", "ja"].contains(Locale.current.languageCode ?? "")
	}

	static var isRunning: Bool { runOnMain { incomingCallTimer != nil } }

	private static func poll(every interval: TimeInterval, action: @escaping () -> Void) -> DispatchSourceTimer {
		let timer = DispatchSource.makeTimerSource(queue: .main)
		timer.schedule(deadline: .now(), repeating: interval)
		timer.setEventHandler(handler: action)
		timer.resume()
		return timer
	}

	static func startIncomingCallTimer() {
		assertDispatchQueue(.main)
		guard incomingCallTimer == nil else { return }
		incomingCallTimer = poll(every: 1, action: runIncomingCallListener)
	}

	static func stop() {
		assertDispatchQueue(.main)
		incomingCallTimer?.cancel()
		incomingCallTimer = nil
		currentIncomingCaller = nil
		cancelCallTimers()
	}

	static func cancelCallTimers() {
		assertDispatchQueue(.main)
		outgoingCallTimer?.cancel()
		outgoingCallTimer = nil
		outgoingCallListeners.removeAll()
		acceptEntryTimer?.cancel()
		acceptEntryTimer = nil
		acceptEntryListeners.removeAll()
	}

	private static func runIncomingCallListener() {
		//Check for incoming calls
		let incomingCaller: String?
		do {
			incomingCaller = try AppleScriptBridge.shared.queryIncomingCall()
		} catch {
			LogManager.log("Failed to query incoming FaceTime call: \(error)", level: .error)
			
			//Ignore -25211 (permission not granted)
			if let error = error as? AppleScriptError, error.code != -25211 {
				SentrySDK.capture(error: error)
			}
			return
		}
		
		guard incomingCaller != currentIncomingCaller else { return }
		currentIncomingCaller = incomingCaller

		//Notify clients
		ConnectionManager.shared.send(faceTimeCaller: incomingCaller)
		ConnectionManager.shared.sendPushNotification(faceTimeCaller: incomingCaller)
	}
	
	enum InitiateCallResult {
		case accepted(link: String)
		case rejected
		case error(Error)
	}
	
	static func waitInitiatedCall(onResult listener: @escaping (InitiateCallResult) -> Void) {
		assertDispatchQueue(.main)
		guard isRunning else { return }
		outgoingCallListeners.append(listener)
		if outgoingCallTimer == nil {
			outgoingCallTimer = poll(every: 1, action: runOutgoingCallListener)
		}
	}

	static func waitAcceptEntry(onResult listener: @escaping (Error?) -> Void) {
		assertDispatchQueue(.main)
		guard isRunning else { return }
		acceptEntryListeners.append(listener)
		if acceptEntryTimer == nil {
			acceptEntryTimer = poll(every: 0.5, action: runAcceptEntryListener)
		}
	}

	private static func runOutgoingCallListener() {
		func cancelAndNotify(result: InitiateCallResult) {
			outgoingCallTimer?.cancel()
			outgoingCallTimer = nil
			let listeners = outgoingCallListeners
			outgoingCallListeners.removeAll()
			listeners.forEach { $0(result) }
		}

		//Check the status of the outgoing call
		let status: AppleScriptBridge.OutgoingCallStatus
		do {
			status = try AppleScriptBridge.shared.queryOutgoingCall()
		} catch {
			LogManager.log("Failed to query outgoing FaceTime call status: \(error)", level: .error)
			SentrySDK.capture(error: error)
			cancelAndNotify(result: .error(error))
			return
		}
		
		if status == .accepted {
			//Get the FaceTime link for the call
			let link: String
			do {
				link = try AppleScriptBridge.shared.getActiveFaceTimeLink()
			} catch {
				//Report the error
				LogManager.log("Failed to get active FaceTime link: \(error)", level: .error)
				SentrySDK.capture(error: error)
				cancelAndNotify(result: .error(error))
				
				//Leave the call
				try? AppleScriptBridge.shared.leaveFaceTimeCall()
				
				return
			}
			
			//Send the link
			cancelAndNotify(result: .accepted(link: link))
		} else if status == .rejected {
			cancelAndNotify(result: .rejected)
		}
	}
	
	private static func runAcceptEntryListener() {
		func cancelAndNotify(error: Error?) {
			acceptEntryTimer?.cancel()
			acceptEntryTimer = nil
			let listeners = acceptEntryListeners
			acceptEntryListeners.removeAll()
			listeners.forEach { $0(error) }
		}

		let accepted: Bool
		do {
			accepted = try AppleScriptBridge.shared.acceptFaceTimeEntry()
		} catch {
			//Report the error
			cancelAndNotify(error: error)
			
			//Leave the call
			try? AppleScriptBridge.shared.leaveFaceTimeCall()
			
			return
		}
		
		if accepted {
			//Finish
			cancelAndNotify(error: nil)
		}
	}
}
