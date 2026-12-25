//
// Created by Cole Feuer on 2021-11-12.
//

import Foundation
import SQLite

/// Shared column indices keep large syncs from rebuilding a dictionary for each row.
/// Some Messages fields are nullable, including fields supplied by an outer join.
struct DatabaseRow {
	let values: Statement.Element
	let indices: [String: Int]

	subscript(_ column: String) -> Binding? {
		guard let index = indices[column] else { return nil }
		return values[index]
	}

	func integer(_ column: String) -> Int64 {
		self[column] as? Int64 ?? 0
	}

	func string(_ column: String) -> String? {
		self[column] as? String
	}
}

extension Statement {
	// SQLite.swift's Sequence iterator uses try! internally. Let database errors
	// propagate to the request or scanner instead of terminating the process.
	func compactMapRows<T>(_ transform: (DatabaseRow) throws -> T?) throws -> [T] {
		let indices = DatabaseConverter.makeColumnIndexDict(columnNames)
		var result: [T] = []
		while let values = try failableNext() {
			if let item = try transform(DatabaseRow(values: values, indices: indices)) {
				result.append(item)
			}
		}
		return result
	}
}

class DatabaseConverter {
	enum MessageItemType: Int {
		case message = 0
		case groupAction = 1
		case chatRename = 2
		case chatLeave = 3
	}
	
	private init() {}
	
	/**
	 Groups an array of message rows to messages and loose modifiers.
	 The array must have modifiers ordered after their associated message.
	 - Parameters:
	   - rows: The rows to group
	 - Returns: A tuple containing conversation items and loose modifiers
	 - Throws: SQL execution errors
	 */
	static func groupMessageRows(_ rows: [DatabaseMessageRow?]) -> DBFetchGrouping {
		var conversationItemArray: [ConversationItem] = []
		//Modifiers that couldn't be attached to a conversation,
		//and should be sent separately to clients
		var looseModifiers: [ModifierInfo] = []
		
		for row in rows {
			switch row {
				case .message(let message):
					conversationItemArray.append(message)
					break
				case .modifier(let modifier):
					//Find the associated message
					if let conversationItemIndex = conversationItemArray.lastIndex(where: { $0.guid == modifier.messageGUID }) {
						let conversationItem = conversationItemArray[conversationItemIndex]
						
						//Make sure the conversation item is a message
						guard var message = conversationItem as? MessageInfo else { continue }
						
						//Add the modifier to the message
						if let tapback = modifier as? TapbackModifierInfo {
							message.tapbacks.append(tapback)
						} else if let sticker = modifier as? StickerModifierInfo {
							message.stickers.append(sticker)
						}
						conversationItemArray[conversationItemIndex] = message
					} else {
						looseModifiers.append(modifier)
					}
					
					break
				case .none:
					break
			}
		}
		
		return DBFetchGrouping(conversationItems: conversationItemArray, looseModifiers: looseModifiers)
	}
	
	static func processMessageRow(_ row: DatabaseRow, ofDB db: Connection) throws -> DatabaseMessageRow? {
		guard let rowID = row["message.ROWID"] as? Int64,
			  let guid = row.string("message.guid"),
			  let chatGUID = row.string("chat.guid"),
			  let date = row["message.date"] as? Int64,
			  let type = row["message.item_type"] as? Int64,
			  let itemType = MessageItemType(rawValue: Int(type)) else { return nil }

		let sender = row.integer("message.is_from_me") != 0 ? nil : row.string("sender_handle.id")

		switch itemType {
		case .message:
			let associationType = row.integer("message.associated_message_type")
			if (1000..<4000).contains(associationType) {
				guard let associatedMessage = row.string("message.associated_message_guid"),
					  let targetGUID = associationTarget(associatedMessage),
					  let index = Int32(exactly: row.integer("message.associated_message_range_location")) else {
					return nil
				}

				if associationType < 2000 {
					guard let sticker = try fetchStickerData(ofMessage: rowID, ofDB: db) else { return nil }
					return .modifier(StickerModifierInfo(
						messageGUID: targetGUID,
						messageIndex: index,
						fileGUID: sticker.guid,
						sender: sender,
						date: convertDBTime(fromDB: date),
						data: sticker.data,
						type: sticker.type
					))
				}

				return .modifier(TapbackModifierInfo(
					messageGUID: targetGUID,
					messageIndex: index,
					sender: sender,
					isAddition: associationType < 3000,
					tapbackType: Int32(associationType % 1000)
				))
			}

			let attachments = try fetchAttachments(ofMessage: rowID, withChecksum: sender == nil, ofDB: db)
			return .message(MessageInfo(
				serverID: rowID,
				guid: guid,
				chatGUID: chatGUID,
				date: convertDBTime(fromDB: date),
				text: messageText(row),
				subject: row.string("message.subject"),
				sender: sender,
				attachments: attachments,
				stickers: [],
				tapbacks: [],
				sendEffect: row.string("message.expressive_send_style_id"),
				state: messageState(row),
				error: mapMessageErrorCode(Int(row.integer("message.error"))),
				dateRead: convertDBTime(fromDB: row.integer("message.date_read"))
			))
		case .groupAction:
			return .message(GroupActionInfo(
				serverID: rowID,
				guid: guid,
				chatGUID: chatGUID,
				date: convertDBTime(fromDB: date),
				agent: sender,
				other: row.string("other_handle.id"),
				subtype: mapGroupActionType(Int(row.integer("message.group_action_type")))
			))
		case .chatRename:
			return .message(ChatRenameActionInfo(
				serverID: rowID,
				guid: guid,
				chatGUID: chatGUID,
				date: convertDBTime(fromDB: date),
				agent: sender,
				updatedName: row.string("message.group_title")
			))
		case .chatLeave:
			return nil
		}
	}

	/// Associations refer to a part (p:0/GUID), a balloon (bp:GUID), or the message itself.
	private static func associationTarget(_ value: String) -> String? {
		if value.hasPrefix("bp:"), value.count > 3 {
			return String(value.dropFirst(3))
		}
		if value.hasPrefix("p:") {
			let parts = value.dropFirst(2).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
			guard parts.count == 2, UInt(parts[0]) != nil, !parts[1].isEmpty else { return nil }
			return String(parts[1])
		}
		return UUID(uuidString: value) == nil ? nil : value
	}

	private static func messageState(_ row: DatabaseRow) -> MessageInfo.State {
		mapMessageStateCode(
			isSent: row.integer("message.is_sent") != 0,
			isDelivered: row.integer("message.is_delivered") != 0,
			isRead: row.integer("message.is_read") != 0
		)
	}

	static func processActivityStatusRow(_ row: DatabaseRow) -> ActivityStatusModifierInfo? {
		guard let guid = row.string("message.guid") else { return nil }
		return ActivityStatusModifierInfo(
			messageGUID: guid,
			state: messageState(row),
			dateRead: convertDBTime(fromDB: row.integer("message.date_read"))
		)
	}

	static func processConversationRow(_ row: DatabaseRow) -> ConversationInfo? {
		guard let guid = row.string("chat.guid") else { return nil }
		// Older or merged chats can have a NULL service_name. The legacy GUID
		// format stores the service before the first semicolon.
		let service = row.string("chat.service_name") ?? guid.firstIndex(of: ";").map { String(guid[..<$0]) } ?? ""
		return ConversationInfo(
			guid: guid,
			service: service,
			name: row.string("chat.display_name"),
			members: row.string("member_list")?.components(separatedBy: ",") ?? []
		)
	}

	static func processLiteConversationRow(_ row: DatabaseRow) -> LiteConversationInfo? {
		guard let chat = processConversationRow(row),
			  let date = row["message.date"] as? Int64 else { return nil }
		return LiteConversationInfo(
			guid: chat.guid,
			service: chat.service,
			name: chat.name,
			members: chat.members,
			previewDate: convertDBTime(fromDB: date),
			previewSender: row.integer("message.is_from_me") != 0 ? nil : row.string("handle.id"),
			previewText: messageText(row),
			previewSendStyle: row.string("message.expressive_send_style_id"),
			previewAttachments: row.string("attachment_list")?.components(separatedBy: ",") ?? []
		)
	}

	/**
	 Converts a string array to a dictionary that maps the string value to its index
	*/
	static func makeColumnIndexDict(_ columnNames: [String]) -> [String: Int] {
		columnNames.enumerated().reduce(into: [String: Int]()) { dict, element in
			dict[element.element] = element.offset
		}
	}
	
	//MARK: Fetch data
	
	/**
	 Fetches an array of attachments for a certain message
	 - Parameters:
	   - ofMessage: The ID of the message to fetch attachments for
	   - withChecksum: Whether to calculate the checksum of discovered attachments
	   - db: The database connection to use for queries
	 - Returns: An array of attachments associated with the message
	 - Throws: SQL-related errors
	 */
	static func fetchAttachments(ofMessage messageID: Int64, withChecksum: Bool, ofDB db: Connection) throws -> [AttachmentInfo] {
		let stmt = try db.prepare("""
			SELECT attachment.ROWID AS id, attachment.guid, attachment.filename,
				attachment.transfer_name, attachment.mime_type, attachment.total_bytes
			FROM message_attachment_join
			JOIN attachment ON message_attachment_join.attachment_id = attachment.ROWID
			WHERE message_attachment_join.message_id = ? AND COALESCE(attachment.hide_attachment, 0) = 0
			ORDER BY attachment.ROWID
			""", messageID)

		return try stmt.compactMapRows { row in
			guard let guid = row.string("guid"),
				  let name = row.string("transfer_name"), !name.isEmpty else { return nil }
			let url = row.string("filename").flatMap { $0.isEmpty ? nil : createURL(dbPath: $0) }
			return AttachmentInfo(
				guid: guid,
				name: name,
				type: row.string("mime_type"),
				size: row.integer("total_bytes"),
				checksum: withChecksum ? url.flatMap { md5HashFile(url: $0) } : nil,
				sort: row.integer("id"),
				localURL: url
			)
		}
	}

	struct StickerData {
		let type: String
		let guid: String
		let data: Data
	}
	
	/**
	 Fetches a sticker attachment for a given message
	 - Parameters:
	   - ofMessage: The ID of the message to fetch the sticker for
	   - db: The database connection to use for queries
	 - Returns: The sticker associated with the message
	 - Throws: SQL-related errors
	 */
	static func fetchStickerData(ofMessage messageID: Int64, ofDB db: Connection) throws -> StickerData? {
		let stmt = try db.prepare("""
			SELECT attachment.guid, attachment.filename, attachment.mime_type
			FROM message_attachment_join
			JOIN attachment ON message_attachment_join.attachment_id = attachment.ROWID
			WHERE message_attachment_join.message_id = ?
			LIMIT 1
			""", messageID)
		guard let row = try stmt.failableNext(),
			  let guid = row[0] as? String,
			  let filePath = row[1] as? String, !filePath.isEmpty,
			  let type = row[2] as? String,
			  var fileData = try? Data(contentsOf: createURL(dbPath: filePath)),
			  let compressed = compressData(&fileData) else { return nil }
		return StickerData(type: type, guid: guid, data: compressed)
	}

	//MARK: Map Codes
	
	/**
	 Maps a series of boolean values from the database to a `MessageInfo.State`
	 */
	static func mapMessageStateCode(isSent: Bool, isDelivered: Bool, isRead: Bool) -> MessageInfo.State {
		if isRead {
			return .read
		} else if isDelivered {
			return .delivered
		} else if isSent {
			return .sent
		} else {
			return .idle
		}
	}
	
	/**
	 Maps a message error code from the database to a `MessageInfo.Error`
	 */
	static func mapMessageErrorCode(_ code: Int) -> MessageInfo.Error {
		switch code {
			case 0: return .ok
			case 3: return .network
			case 22: return .unregistered
			default: return .unknown
		}
	}
	
	/**
	 Maps a group action type to a `GroupActionInfo.Subtype`
	 */
	static func mapGroupActionType(_ code: Int) -> GroupActionInfo.Subtype {
		switch code {
			case 0: return .join
			case 1: return .leave
			default: return .unknown
		}
	}
	
	//MARK: Helpers
	
	private static func messageText(_ row: DatabaseRow) -> String? {
		// The two columns are populated independently. Both thread and preview
		// queries should fall back to text if an archive is absent or unreadable.
		if let body = row["message.attributedBody"] as? SQLite.Blob, !body.bytes.isEmpty {
			// Messages stores legacy, non-keyed NSArchiver streams. Keep both
			// initialization and decoding within the Objective-C exception boundary.
			var text: String?
			do {
				try ObjC.catchException {
					let decoder = NSUnarchiver(forReadingWith: Data(body.bytes))
					text = (decoder?.decodeObject() as? NSAttributedString)?.string
				}
				if let text = text { return cleanMessageText(text) }
			} catch {
				// An unknown attribute class can prevent decoding an otherwise valid message.
			}
		}
		return cleanMessageText(row.string("message.text"))
	}

	///Cleans a message string found in the database
	static func cleanMessageText(_ message: String?) -> String? {
		//Skip if the message is nil
		guard let message = message else { return nil }
		
		//Replace some characters that can magically appear in messages
		let cleanMessage = message.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{FFFD}", with: "")
		
		//Return nil if the message is empty
		if cleanMessage.isEmpty {
			return nil
		} else {
			return cleanMessage
		}
	}
	
	/**
	 Creates a URL from a filename path found in the database
	 */
	static func createURL(dbPath: String) -> URL {
		URL(fileURLWithPath: NSString(string: dbPath).expandingTildeInPath)
	}
}

enum DatabaseMessageRow {
	case message(ConversationItem)
	case modifier(ModifierInfo)
}
