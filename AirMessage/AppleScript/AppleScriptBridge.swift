//
//  AppleScriptBridge.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-07-10.
//

import Foundation
import ApplicationServices
import Carbon

final class AppleScriptBridge {
	static let shared = AppleScriptBridge()

	private enum Script: String {
		case testPermissionsAutomation
		case testPermissionsMessages, sendMessageExisting, sendMessageDirect
		case getNewLink, getActiveLink, leaveCall, acceptPendingUser, centerWindow
		case queryIncomingCall, handleIncomingCall, initiateOutgoingCall, queryOutgoingCall

		var directory: String {
			switch self {
			case .testPermissionsAutomation:
				return "Common"
			case .testPermissionsMessages, .sendMessageExisting, .sendMessageDirect:
				return "Messages"
			default:
				return "FaceTime"
			}
		}
	}

	private var scripts: [Script: NSAppleScript] = [:]

	private init() {}

	private func load(_ resource: Script) throws -> NSAppleScript {
		if let cached = scripts[resource] { return cached }

		guard let url = Bundle.main.url(forResource: resource.rawValue, withExtension: "applescript",
										subdirectory: "AppleScriptSource/\(resource.directory)") else {
			throw AppleScriptError(message: "Missing AppleScript resource \(resource.rawValue)")
		}

		var error: NSDictionary?
		guard let script = NSAppleScript(contentsOf: url, error: &error) else {
			if let error = error { throw AppleScriptError(error: error, fileURL: url) }
			throw AppleScriptError(message: "Could not load AppleScript resource \(resource.rawValue)")
		}
		scripts[resource] = script
		return script
	}

	// Network clients and FaceTime timers run on background queues. Serialize
	// both the cache and NSAppleScript execution on the application's main thread.
	@discardableResult
	private func execute(_ resource: Script, arguments: [NSAppleEventDescriptor]? = nil) throws -> NSAppleEventDescriptor {
		try runOnMain {
			let script = try load(resource)
			var error: NSDictionary?
			let result: NSAppleEventDescriptor?
			if let arguments = arguments {
				let event = NSAppleEventDescriptor.appleEvent(
					withEventClass: AEEventClass(kASAppleScriptSuite),
					eventID: AEEventID(kASSubroutineEvent),
					targetDescriptor: .currentProcess(),
					returnID: AEReturnID(kAutoGenerateReturnID),
					transactionID: AETransactionID(kAnyTransactionID)
				)
				event.setParam(NSAppleEventDescriptor(string: "main"), forKeyword: AEKeyword(keyASSubroutineName))
				event.setParam(list(arguments), forKeyword: AEKeyword(keyDirectObject))
				result = script.executeAppleEvent(event, error: &error)
			} else {
				result = script.executeAndReturnError(&error)
			}
			if let error = error { throw AppleScriptError(error: error) }
			guard let result = result else {
				throw AppleScriptError(message: "Missing result from \(resource.rawValue)")
			}
			return result
		}
	}

	private func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
		let list = NSAppleEventDescriptor.list()
		for (index, item) in items.enumerated() {
			list.insert(item, at: index + 1)
		}
		return list
	}

	// MARK: - Permissions

	func checkPermissionsAutomation() -> Bool {
		guard AXIsProcessTrusted() else { return false }
		do {
			return try execute(.testPermissionsAutomation).booleanValue
		} catch {
			LogManager.log("System Events permission check failed: \(error.localizedDescription)", level: .debug)
			return false
		}
	}

	func checkPermissionsMessages() -> Bool {
		do {
			try execute(.testPermissionsMessages)
			return true
		} catch {
			LogManager.log("Messages permission check failed: \(error.localizedDescription)", level: .debug)
			return false
		}
	}

	// MARK: - Messages

	func sendMessage(toExistingChat chatID: String, message: String, isFile: Bool) throws {
		try execute(.sendMessageExisting, arguments: [
			.init(string: chatID), .init(string: message), .init(boolean: isFile)
		])
	}

	func sendMessage(toDirect address: String, service: String, message: String, isFile: Bool) throws {
		try execute(.sendMessageDirect, arguments: [
			.init(string: address), .init(string: service), .init(string: message), .init(boolean: isFile)
		])
	}

	// MARK: - FaceTime

	enum OutgoingCallStatus: String {
		case pending, accepted, rejected
	}

	private func faceTimeLink(_ resource: Script) throws -> String {
		// The share menu uses the system clipboard. Never relay unrelated text
		// if the clipboard changes while waiting for FaceTime to copy its URL.
		guard let link = try execute(resource).stringValue,
			  let url = URL(string: link), url.scheme == "https", url.host == "facetime.apple.com" else {
			throw AppleScriptError(message: "FaceTime did not return a valid link")
		}
		return link
	}

	func getNewFaceTimeLink() throws -> String {
		try faceTimeLink(.getNewLink)
	}

	func getActiveFaceTimeLink() throws -> String {
		try faceTimeLink(.getActiveLink)
	}

	func leaveFaceTimeCall() throws {
		try execute(.leaveCall)
	}

	func acceptFaceTimeEntry() throws -> Bool {
		try execute(.acceptPendingUser).booleanValue
	}

	func centerFaceTimeWindow() throws {
		let displayID = CGMainDisplayID()
		let bounds = CGDisplayBounds(displayID)
		let moveX = bounds.width / 2
		let moveY = bounds.height / 2
		try execute(.centerWindow, arguments: [.init(int32: Int32(moveX)), .init(int32: Int32(moveY))])
		CGDisplayMoveCursorToPoint(displayID, CGPoint(x: moveX, y: moveY))
	}

	func queryIncomingCall() throws -> String? {
		do {
			let caller = try execute(.queryIncomingCall).stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
			guard let caller = caller, !caller.isEmpty else { return nil }
			return caller
		} catch let error as AppleScriptError where error.code == -1719 {
			// Notification Center can change while the script reads a notification.
			return nil
		}
	}

	func handleIncomingCall(accept: Bool) throws -> Bool {
		try execute(.handleIncomingCall, arguments: [.init(boolean: accept)]).booleanValue
	}

	func initiateOutgoingCall(with addresses: [String]) throws -> Bool {
		let participants = list(addresses.map { NSAppleEventDescriptor(string: $0) })
		return try execute(.initiateOutgoingCall, arguments: [participants]).booleanValue
	}

	func queryOutgoingCall() throws -> OutgoingCallStatus {
		guard let value = try execute(.queryOutgoingCall).stringValue,
			  let status = OutgoingCallStatus(rawValue: value) else {
			throw AppleScriptError(message: "FaceTime did not report a call status")
		}
		return status
	}
}
