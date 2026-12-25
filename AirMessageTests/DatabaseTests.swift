import XCTest
import SQLite3
@testable import AirMessage

final class DatabaseTests: XCTestCase {
	// Only synthetic SQLite databases are opened. Never start the scanner.
	private func fixture(_ rows: String) throws -> DatabaseManager {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
		addTeardownBlock { try FileManager.default.removeItem(at: url) }

		var handle: OpaquePointer?
		defer { sqlite3_close(handle) }
		guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
			throw CocoaError(.fileWriteUnknown)
		}
		let sql = """
			CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, display_name TEXT, service_name TEXT);
			CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
			CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
			CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
			CREATE TABLE message (
				ROWID INTEGER PRIMARY KEY, guid TEXT, date INTEGER, item_type INTEGER DEFAULT 0,
				attributedBody BLOB, text TEXT, subject TEXT, handle_id INTEGER, other_handle INTEGER,
				group_action_type INTEGER, group_title TEXT, error INTEGER, is_from_me INTEGER DEFAULT 0,
				is_sent INTEGER, is_delivered INTEGER, is_read INTEGER, date_read INTEGER, date_delivered INTEGER,
				expressive_send_style_id TEXT, associated_message_guid TEXT, associated_message_type INTEGER,
				associated_message_range_location INTEGER
			);
			CREATE TABLE attachment (
				ROWID INTEGER PRIMARY KEY, guid TEXT, transfer_name TEXT, filename TEXT,
				mime_type TEXT, total_bytes INTEGER, hide_attachment INTEGER
			);
			CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
			INSERT INTO chat VALUES (1, 'iMessage;-;test', NULL, NULL);
			INSERT INTO handle VALUES (1, 'test');
			INSERT INTO chat_handle_join VALUES (1, 1);
			\(rows)
			INSERT INTO chat_message_join SELECT 1, ROWID FROM message;
			"""
		guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
			throw NSError(domain: "Fixture", code: Int(sqlite3_errcode(handle)),
						  userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(handle))])
		}
		let manager = DatabaseManager()
		try manager.openDatabase(at: url)
		return manager
	}

	func testArchivedBodyTakesPrecedenceOverPlainText() throws {
		// Non-keyed NSArchiver fixture generated from a synthetic NSAttributedString.
		let body = try XCTUnwrap(Data(base64Encoded:
			"BAtzdHJlYW10eXBlZIHoA4QBQISEhBJOU0F0dHJpYnV0ZWRTdHJpbmcAhIQITlNPYmplY3QAhZKEhIQITlNTdHJpbmcBlIQBKxZCb2R5IGZyb20gYXJjaGl2ZSDwn5OmhoQCaUkBFJKEhIQMTlNEaWN0aW9uYXJ5AJSEAWkAhoY="))
		let hex = body.map { String(format: "%02x", $0) }.joined()
		let db = try fixture("""
			INSERT INTO message (guid, date, text, attributedBody) VALUES ('archive', 1000000, 'fallback', x'\(hex)');
			""")
		let message = try XCTUnwrap(db.fetchGrouping(fromID: 0).conversationItems.first as? MessageInfo)
		XCTAssertEqual(message.text, "Body from archive 📦")
		XCTAssertEqual(try db.fetchLiteConversations().first?.previewText, message.text)
	}

	func testPlainTextFallbackAndMissingMetadata() throws {
		let db = try fixture("""
			INSERT INTO message (guid, date, text, handle_id) VALUES ('first', 1000000, 'plain', 1);
			INSERT INTO message (guid, date, text, attributedBody) VALUES ('second', 2000000, 'Hello\u{fffc} 🌏', x'000102');
			INSERT INTO attachment (guid) VALUES ('incomplete');
			INSERT INTO attachment (guid, transfer_name) VALUES ('remote', 'photo.jpg');
			INSERT INTO attachment (guid, transfer_name, hide_attachment) VALUES ('hidden', 'hidden.jpg', 1);
			INSERT INTO message_attachment_join VALUES (2, 1), (2, 2), (2, 3);
			""")
		let result = try db.fetchGrouping(fromID: 0)
		let messages = result.conversationItems.compactMap { $0 as? MessageInfo }
		XCTAssertEqual(messages.compactMap(\.text), ["plain", "Hello 🌏"])
		XCTAssertEqual(messages.first?.sender, "test")
		XCTAssertEqual(messages.last?.attachments.map(\.name), ["photo.jpg"])
		XCTAssertNil(try db.fetchFile(fromAttachmentGUID: "incomplete"))
		XCTAssertNil(try db.fetchFile(fromAttachmentGUID: "remote"))

		let preview = try XCTUnwrap(db.fetchLiteConversations().first)
		XCTAssertEqual(preview.previewText, "Hello 🌏")
		XCTAssertNil(preview.previewSender)
		XCTAssertEqual(preview.service, "iMessage")
		XCTAssertEqual(try db.fetchConversationArray().first?.service, preview.service)
		XCTAssertEqual(try db.fetchConversationArray(since: 978_307_200_001).first?.members, ["test"])
		let chats = try db.fetchBaseConversations(in: [preview.guid, "missing"])
		XCTAssertTrue(chats.first is ConversationInfo)
		XCTAssertTrue(chats.last is UnavailableConversationInfo)
	}

	func testAssociationsAndMalformedRows() throws {
		let db = try fixture("""
			INSERT INTO message (guid, date, text) VALUES ('target', 1, 'content');
			INSERT INTO message (guid, date, associated_message_guid, associated_message_type, associated_message_range_location)
			VALUES ('add', 2, 'p:0/target', 2001, 0),
			       ('remove', 3, 'bp:target', 3001, 0),
			       ('broken', 4, 'p:0', 2002, 1),
			       ('large', 5, 'p:0/target', 2003, 9223372036854775807),
			       ('empty', 6, 'bp:', 2003, 1),
			       ('missing', 7, NULL, 2003, 1);
			""")
		let result = try db.fetchGrouping(fromID: 0)
		XCTAssertEqual(result.conversationItems.count, 1)
		XCTAssertTrue(result.looseModifiers.isEmpty)
		let message = try XCTUnwrap(result.conversationItems.first as? MessageInfo)
		XCTAssertEqual(message.tapbacks.map(\.isAddition), [true, false])
		XCTAssertEqual(message.tapbacks.map(\.tapbackType), [1, 1])
		let thread = try db.fetchLiteThread(chatGUID: message.chatGUID, before: nil)
		let preview = try XCTUnwrap(thread.first as? MessageInfo)
		XCTAssertEqual(preview.tapbacks.map(\.isAddition), [true, false])
		XCTAssertEqual(try db.fetchGrouping(fromID: 1).looseModifiers.count, 2)
	}

	func testReadReceiptsAndTimeBounds() throws {
		XCTAssertEqual(convertDBTime(fromUNIX: .min), .min)
		XCTAssertEqual(convertDBTime(fromUNIX: .max), .max)
		XCTAssertEqual(convertDBTime(fromUNIX: 978_307_200_001), 1_000_000)
		XCTAssertEqual(convertDBTime(fromDB: -1_000_000), 978_307_199_999)
		let db = try fixture("""
			INSERT INTO message (guid, date, text, is_from_me, is_read, date_read)
			VALUES ('outgoing', 1000000, 'sent', 1, 1, 2000000);
			""")
		XCTAssertEqual(try db.fetchGrouping(fromTime: .min, to: .max).conversationItems.count, 1)
		XCTAssertEqual(try db.countMessages(since: 978_307_200_001), 0)
		let status = try XCTUnwrap(db.fetchActivityStatus(fromTime: 978_307_200_001).first)
		XCTAssertEqual(status.state, .read)
		XCTAssertEqual(status.dateRead, 978_307_200_002)
	}

	func testLazyIterationStopsOnDisconnectOrEnd() throws {
		let db = try fixture("INSERT INTO message (guid, date) VALUES ('first', 1);")
		let iterator = try db.fetchMessagesLazy()
		XCTAssertNotNil(iterator.next()?.row)
		XCTAssertNil(iterator.next())
		XCTAssertNil(iterator.next())
		let interrupted = try db.fetchMessagesLazy()
		db.stop()
		XCTAssertEqual(interrupted.next()?.isError, true)
		XCTAssertNil(interrupted.next())
		XCTAssertThrowsError(try db.fetchConversationArray())
	}

	func testOpeningMissingDatabaseDoesNotCreateIt() {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
		XCTAssertThrowsError(try DatabaseManager().openDatabase(at: url))
		XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
	}
}
