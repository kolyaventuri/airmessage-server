//
//  MessageManager.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-07-24.
//

import Foundation

enum MessageManager {
	static func createChat(withAddresses addresses: [String], service: String) throws -> String {
		throw ForwardsSupportError(noSupportVer: "11.0")
	}

	static func send(message: String, toExistingChat chatID: String) throws {
		try AppleScriptBridge.shared.sendMessage(toExistingChat: chatID, message: message, isFile: false)
	}

	static func send(file: URL, toExistingChat chatID: String) throws {
		try AppleScriptBridge.shared.sendMessage(toExistingChat: chatID, message: file.path, isFile: true)
	}

	static func send(message: String, toNewChat addresses: [String], onService service: String) throws {
		try AppleScriptBridge.shared.sendMessage(toDirect: recipient(in: addresses), service: service, message: message, isFile: false)
	}

	static func send(file: URL, toNewChat addresses: [String], onService service: String) throws {
		try AppleScriptBridge.shared.sendMessage(toDirect: recipient(in: addresses), service: service, message: file.path, isFile: true)
	}

	// Messages accepts a single participant or an existing chat. A sharing
	// sheet cannot confirm a send or safely target the intended recipients.
	private static func recipient(in addresses: [String]) throws -> String {
		guard addresses.count == 1, let address = addresses.first, !address.isEmpty else {
			throw ForwardsSupportError(noSupportVer: "11.0")
		}
		return address
	}
}
