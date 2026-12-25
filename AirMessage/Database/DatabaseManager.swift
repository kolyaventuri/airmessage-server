//
//  DatabaseManager.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-11-11.
//

import Foundation
import SQLite

class DatabaseManager {
	//Instance
	public static let shared = DatabaseManager()
	
	//Constants
	private static let databaseLocation = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Messages/chat.db")
	
	//Dispatch queues
	private let queueScanner = DispatchQueue(label: Bundle.main.bundleIdentifier! + ".database.scanner", qos: .utility)
	
	//Timers
	private var timerScanner: DispatchSourceTimer?
	
	//Database state
	private let connection = AtomicValue<Connection?>(initialValue: nil)
	private var dbConnection: Connection? { connection.value }
	
	//Query state
	private let _lastScannedMessageID = AtomicValue<Int64?>(initialValue: nil)
	public var lastScannedMessageID: Int64? {
		_lastScannedMessageID.value
	}
	private struct MessageTrackingState: Equatable {
		let id: Int64
		let state: MessageInfo.State
	}
	private var messageStateDict: [Int64: MessageTrackingState] = [:] //chat ID: message state
	
	/// Opens a read-only connection without starting the live scanner.
	func openDatabase(at url: URL) throws {
		let db = try Connection(url.path, readonly: true)
		// Preparing the primary query catches unreadable or incompatible databases
		// before advertising a running server. No messages need to be fetched.
		_ = try fetchMessages(using: db)
		connection.value = db
	}
	
	deinit {
		//Make sure timers are canceled on deinit
		stop()
	}
	
	func start() throws {
		guard timerScanner == nil else { return }
		try openDatabase(at: DatabaseManager.databaseLocation)
		
		//Start the scanner timer
		let timer = DispatchSource.makeTimerSource(queue: queueScanner)
		timer.schedule(deadline: .now(), repeating: .seconds(2))
		timer.setEventHandler { [weak self] in
			self?.runScan()
		}
		timer.resume()
		timerScanner = timer
	}
	
	func stop() {
		//Disconnect from the database
		connection.value = nil
		
		//Stop the scanner timer
		timerScanner?.cancel()
		timerScanner = nil
	}
	
	//MARK: Scanner
	
	private func runScan() {
		guard let dbConnection = dbConnection else {
			LogManager.log("Trying to run scan, but database is unavailable", level: .error)
			return
		}

		do {
			//Resolve the last message ID to start scanning from
			let lastMessageID: Int64
			
			//Try to use the cached value in memory
			if let lastScannedMessageID = _lastScannedMessageID.value {
				lastMessageID = lastScannedMessageID
			} else {
				//Query the value from the database
				//If no value is returned, the table is empty, and 0 is used
				//because the first actual ID is always 1
				let id = (try dbConnection.scalar("SELECT MAX(ROWID) from message") as? Int64) ?? 0
				
				lastMessageID = id
				_lastScannedMessageID.value = id
			}
			
			//Build the WHERE clause and fetch messages
			let stmt = try fetchMessages(using: dbConnection, where: "message.ROWID > ?", bindings: [lastMessageID])
			var updatedMessageID: Int64?
			let rows: [DatabaseMessageRow] = try stmt.compactMapRows { row in
				updatedMessageID = row["message.ROWID"] as? Int64
				return try DatabaseConverter.processMessageRow(row, ofDB: dbConnection)
			}
			let (conversationItems, looseModifiers) = DatabaseConverter.groupMessageRows(rows).destructured

			// Only advance after all queries succeeded so transient SQLite errors
			// cannot make the scanner skip a batch.
			let messageStateUpdates = try updateMessageStates()
			if let id = updatedMessageID {
				_lastScannedMessageID.value = id
			}

			//Send message updates
			if !conversationItems.isEmpty {
				ConnectionManager.shared.send(messageUpdate: conversationItems)
			}
			
			//Send modifier updates
			let combinedModifiers = looseModifiers + messageStateUpdates
			if !combinedModifiers.isEmpty {
				ConnectionManager.shared.send(modifierUpdate: combinedModifiers)
			}
			
			//Send push notifications
			ConnectionManager.shared.sendPushNotification(
				messages: conversationItems.compactMap { conversationItem in
					//Only notify incoming messages
					if let message = conversationItem as? MessageInfo, message.sender != nil {
						return message
					} else {
						return nil
					}
				},
				modifiers: looseModifiers.filter { modifier in
					//Only notify incoming tapbacks
					if let tapback = modifier as? TapbackModifierInfo, tapback.sender != nil {
						return true
					} else {
						return false
					}
				}
			)
			
			//Notify clients of the latest message ID
			if let id = updatedMessageID {
				ConnectionManager.shared.send(idUpdate: id, to: nil)
			}
		} catch {
			LogManager.log("Error fetching scan data: \(error)", level: .error)
		}
	}
	
	/**
	 Runs a check for any updated message states
	 - Parameter db: The connection to query
	 - Returns: An array of activity status updates
	 - Throws: SQL execution errors
	 */
	private func updateMessageStates() throws -> [ActivityStatusModifierInfo] {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		//Create the result array
		var resultArray: [ActivityStatusModifierInfo] = []
		
		//Get the most recent outgoing message for each conversation
		let template = try loadQuery("QueryOutgoingMessages")
		let query = String(format: template, "") //Don't add any special WHERE clauses
		let stmt = try dbConnection.prepare(query)
		let indices = DatabaseConverter.makeColumnIndexDict(stmt.columnNames)
		
		//Keep track of chats that don't show up in our query, so we can remove them from our tracking dict
		var untrackedChats: Set<Int64> = Set(messageStateDict.keys)
		while let values = try stmt.failableNext() {
			let row = DatabaseRow(values: values, indices: indices)
			guard let chatID = row["chat.ROWID"] as? Int64,
				  let messageID = row["message.ROWID"] as? Int64,
				  let modifier = DatabaseConverter.processActivityStatusRow(row) else { continue }
			
			//Remove this chat from the untracked chats
			untrackedChats.remove(chatID)
			
			//Create an entry for this update
			let newUpdate = MessageTrackingState(id: messageID, state: modifier.state)
			
			//Compare against the existing update
			if let existingUpdate = messageStateDict[chatID] {
				if existingUpdate != newUpdate {
					LogManager.log("Discovered activity status update for message \(modifier.messageGUID): \(existingUpdate) -> \(newUpdate)", level: .info)
					
					//Create an update
					if newUpdate.state != .idle && newUpdate.state != .sent {
						resultArray.append(modifier)
					}
					
					//Update the dictionary entry
					messageStateDict[chatID] = newUpdate
				}
			} else {
				//Add this update to the dictionary
				messageStateDict[chatID] = newUpdate
			}
		}
		
		//Remove all untracked chats from the tracking dict
		for chatID in untrackedChats {
			messageStateDict[chatID] = nil
		}
		
		//Return the results
		return resultArray
	}
	
	//MARK: Fetch
	
	private func loadQuery(_ name: String) throws -> String {
		guard let url = Bundle.main.url(forResource: name, withExtension: "sql", subdirectory: "SQL") else {
			throw CocoaError(.fileNoSuchFile)
		}
		return try String(contentsOf: url, encoding: .utf8)
	}

	// Apply modifiers in insertion order unless building a backwards-paginated thread.
	private func fetchMessages(using db: Connection, where predicate: String? = nil, descending: Bool = false, bindings: [Binding?] = []) throws -> Statement {
		var query = try loadQuery("QueryMessageChatHandle")
		if let predicate = predicate {
			query += " WHERE \(predicate)"
		}
		query += descending ? " ORDER BY message.ROWID DESC" : " ORDER BY message.ROWID ASC"
		return try db.prepare(query, bindings)
	}

	//MARK: Requests
	
	/**
	 Fetches grouped messages from a specified time range
	 */
	public func fetchGrouping(fromTime timeLowerUNIX: Int64, to timeUpperUNIX: Int64) throws -> DBFetchGrouping {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		//Convert the times to database times
		let timeLower = convertDBTime(fromUNIX: timeLowerUNIX)
		let timeUpper = convertDBTime(fromUNIX: timeUpperUNIX)
		
		let stmt = try fetchMessages(using: dbConnection, where: "message.date > ? AND message.date < ?", bindings: [timeLower, timeUpper])
		let rows = try stmt.compactMapRows { row in
			try DatabaseConverter.processMessageRow(row, ofDB: dbConnection)
		}
		return DatabaseConverter.groupMessageRows(rows)
	}
	
	/**
	 Fetches messages since a specified ID (exclusive)
	 */
	public func fetchGrouping(fromID idLower: Int64) throws -> DBFetchGrouping {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		let stmt = try fetchMessages(using: dbConnection, where: "message.ROWID > ?", bindings: [idLower])
		let rows = try stmt.compactMapRows { row in
			try DatabaseConverter.processMessageRow(row, ofDB: dbConnection)
		}
		return DatabaseConverter.groupMessageRows(rows)
	}
	
	/**
	 Fetches an array of updated `ActivityStatusModifierInfo` after a certain time
	 */
	public func fetchActivityStatus(fromTime timeLowerUNIX: Int64) throws -> [ActivityStatusModifierInfo] {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		//Convert the time to database time
		let timeLower = convertDBTime(fromUNIX: timeLowerUNIX)
		
		let template = try loadQuery("QueryOutgoingMessages")
		let query = String(format: template, "AND (message.date_delivered > ? OR message.date_read > ?)")
		let stmt = try dbConnection.prepare(query, timeLower, timeLower)
		return try stmt.compactMapRows(DatabaseConverter.processActivityStatusRow)
	}
	
	struct AttachmentFile {
		let url: URL
		let type: String?
		let name: String
	}
	
	/**
	 Fetches the path to the file of the attachment of GUID guid
	 */
	public func fetchFile(fromAttachmentGUID guid: String) throws -> AttachmentFile? {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		//Run the query
		let stmt = try dbConnection.prepare("SELECT filename, mime_type, transfer_name FROM attachment WHERE guid = ? LIMIT 1", guid)
		
		guard let row = try stmt.failableNext(),
			  let path = row[0] as? String, !path.isEmpty,
			  let name = row[2] as? String, !name.isEmpty else { return nil }
		return AttachmentFile(url: DatabaseConverter.createURL(dbPath: path), type: row[1] as? String, name: name)
	}

	/**
	 Fetches an array of conversations from their GUID, returning an array of mixed available and unavailable conversations
	 */
	public func fetchBaseConversations(in guidArray: [String]) throws -> [BaseConversationInfo] {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		let query = try loadQuery("QuerySpecificChatDetails")
		
		//Update the query to take as many parameters as we have
		let queryParameterTemplate = Array(repeating: "?", count: guidArray.count).joined(separator: ", ")
		let queryMultipleParams = query.replacingOccurrences(of: "?", with: queryParameterTemplate)
		
		let stmt = try dbConnection.prepare(queryMultipleParams, guidArray)
		let availableArray = try stmt.compactMapRows(DatabaseConverter.processConversationRow)

		//Fill in conversations that weren't found in the database as UnavailableConversationInfos
		let unavailableArray = guidArray.filter { guid in
			!availableArray.contains { availableConversation in
				availableConversation.guid == guid
			}
		}.map { guid in UnavailableConversationInfo(guid: guid) }
		
		return availableArray + unavailableArray
	}
	
	/**
	 Fetches an array of conversations, optionally that have had activity since a certain time
	 */
	public func fetchConversationArray(since timeLowerUNIX: Int64? = nil) throws -> [ConversationInfo] {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		let stmt: Statement
		if let timeLowerUNIX = timeLowerUNIX {
			let timeLower = convertDBTime(fromUNIX: timeLowerUNIX)
			
			let query = try loadQuery("QueryAllChatDetailsSince")
			stmt = try dbConnection.prepare(query, timeLower)
		} else {
			let query = try loadQuery("QueryAllChatDetails")
			stmt = try dbConnection.prepare(query)
		}
		return try stmt.compactMapRows(DatabaseConverter.processConversationRow)
	}
	
	/**
	 Counts the number of message rows, optionally since a certain time
	 */
	public func countMessages(since timeLowerUNIX: Int64? = nil) throws -> Int64 {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		if let timeLowerUNIX = timeLowerUNIX {
			let timeLower = convertDBTime(fromUNIX: timeLowerUNIX)
			
			return try dbConnection.scalar("SELECT count(*) FROM message WHERE message.date > ?", timeLower) as? Int64 ?? 0
		} else {
			return try dbConnection.scalar("SELECT count(*) FROM message") as? Int64 ?? 0
		}
	}
	
	enum FailableDatabaseMessageRow {
		case deallocError
		case sqlError(Error)
		case row(DatabaseMessageRow?)

		var isError: Bool {
			switch self {
				case .row:
					return false
				default:
					return true
			}
		}
		
		var row: DatabaseMessageRow? {
			switch self {
				case .row(let row):
					return row
				default:
					return nil
			}
		}
	}
	
	/**
	 Returns a lazy iterator over a sequence of `FailableDatabaseMessageRow`
	 */
	public func fetchMessagesLazy(since timeLowerUNIX: Int64? = nil) throws -> LazyMessageIterator {
		//Fetch the messages
		let stmt: Statement
		do {
			guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
			
			if let timeLowerUNIX = timeLowerUNIX {
				let timeLower = convertDBTime(fromUNIX: timeLowerUNIX)
				
				stmt = try fetchMessages(using: dbConnection, where: "message.date > ?", bindings: [timeLower])
			} else {
				stmt = try fetchMessages(using: dbConnection)
			}
		}
		
		//Return a lazy iterator
		return LazyMessageIterator(databaseManager: self, stmt: stmt)
	}
	
	class LazyMessageIterator: IteratorProtocol {
		private let databaseManager: DatabaseManager
		private let stmt: Statement
		private let indices: [String: Int]
		private var finished = false

		init(databaseManager: DatabaseManager, stmt: Statement) {
			self.databaseManager = databaseManager
			self.stmt = stmt
			indices = DatabaseConverter.makeColumnIndexDict(stmt.columnNames)
		}
		
		func next() -> FailableDatabaseMessageRow? {
			guard !finished else { return nil }
			guard let db = databaseManager.dbConnection else {
				finished = true
				return .deallocError
			}
			do {
				guard let values = try stmt.failableNext() else {
					finished = true
					return nil
				}
				let row = DatabaseRow(values: values, indices: indices)
				return .row(try DatabaseConverter.processMessageRow(row, ofDB: db))
			} catch {
				finished = true
				return .sqlError(error)
			}
		}
	}
	
	/**
	 Fetches all `LiteConversationInfo` from the database
	 */
	public func fetchLiteConversations() throws -> [LiteConversationInfo] {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		let query = try loadQuery("QueryAllChatSummary")
		let stmt = try dbConnection.prepare(query)
		return try stmt.compactMapRows(DatabaseConverter.processLiteConversationRow)
	}
	
	/**
	 Fetches a small collection of messages from newest to oldest.
	 For pagination, `before` should be passed.
	 */
	public func fetchLiteThread(chatGUID: String, before: Int64?) throws -> [ConversationItem] {
		guard let dbConnection = dbConnection else { throw DatabaseDisconnectedError() }
		
		//Filter by chat and optionally message ID
		var fetchWhere: String = "chat.GUID = ?"
		var fetchBindings: [Binding?] = [chatGUID]
		if let before = before {
			fetchWhere += " AND message.ROWID < ?"
			fetchBindings.append(before)
		}
		
		//Fetch messages from newest to oldest
		let stmt = try fetchMessages(
			using: dbConnection,
			where: fetchWhere,
			descending: true,
			bindings: fetchBindings
		)
		let indices = DatabaseConverter.makeColumnIndexDict(stmt.columnNames)
		
		/*
		 Messages are iterated in reverse order.
		 In order to properly apply modifiers, we'll keep track of any modifiers
		 that we hit in a dictionary keyed by their message GUID.
		 We can pull in these modifiers when we reach the target message.
		 
		 This does mean that if a message and its modifiers are queried for in
		 separate requests, the modifiers will be dropped.
		 */
		var conversationItemArray: [ConversationItem] = []
		var isolatedModifierDict: [String: [ModifierInfo]] = [:]
		
		//Collect up to 24 message items
		while conversationItemArray.count < 24 {
			let row = try stmt.failableNext()
			
			//End of iterator, exit loop
			guard let row = row else {
				break
			}
			
			//Process the message row
			let messageRow = try DatabaseConverter.processMessageRow(DatabaseRow(values: row, indices: indices), ofDB: dbConnection)
			guard let messageRow = messageRow else { continue }
			
			switch messageRow {
				case .message(let conversationItem):
					if var message = conversationItem as? MessageInfo {
						//Apply any modifiers
						if let modifierArray = isolatedModifierDict[message.guid] {
							for modifier in modifierArray.reversed() {
								switch modifier {
									case let tapback as TapbackModifierInfo:
										message.tapbacks.append(tapback)
									case let sticker as StickerModifierInfo:
										message.stickers.append(sticker)
									default:
										break
								}
							}
						}
						
						//Save the message
						conversationItemArray.append(message)
					} else {
						//Save the conversation item
						conversationItemArray.append(conversationItem)
					}
				case .modifier(let modifier):
					//Record the modifier for later reference
					isolatedModifierDict[modifier.messageGUID, default: []].append(modifier)
			}
		}
		
		return conversationItemArray
	}
}

struct DatabaseDisconnectedError: Error {
	let localizedDescription = "Database is not connected"
}
