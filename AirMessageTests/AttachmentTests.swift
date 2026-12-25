import XCTest
@testable import AirMessage

final class AttachmentTests: XCTestCase {
	private let temporaryDirectory = FileManager.default.temporaryDirectory
		.appendingPathComponent(UUID().uuidString, isDirectory: true)

	override func setUpWithError() throws {
		try super.setUpWithError()
		try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: false)
	}

	override func tearDownWithError() throws {
		try FileManager.default.removeItem(at: temporaryDirectory)
		try super.tearDownWithError()
	}

	private func makeRequest(_ fileName: String) throws -> FileDownloadRequest {
		try FileDownloadRequest(fileName: fileName, requestID: 1, destination: .existing("test"), temporaryDirectory: temporaryDirectory)
	}

	private func assertDirectoryEmpty() throws {
		let contents = try FileManager.default.contentsOfDirectory(at: temporaryDirectory, includingPropertiesForKeys: nil)
		XCTAssertTrue(contents.isEmpty)
	}

	func testCompressedAttachmentRoundTripAndCleanup() throws {
		let fileName = "Résumé 100% 📨.bin"
		let request = try makeRequest(fileName)
		let original = Data(UInt8.min...UInt8.max)
		var source = original
		let packet = try XCTUnwrap(compressData(&source))
		var first = packet.prefix(packet.count / 2)
		var second = packet.dropFirst(first.count)
		try request.append(&first)
		XCTAssertFalse(request.isDataComplete)
		try request.append(&second)
		XCTAssertTrue(request.isDataComplete)
		XCTAssertEqual(request.packetsWritten, 2)
		XCTAssertEqual(request.fileURL.lastPathComponent, fileName)
		XCTAssertEqual(try Data(contentsOf: request.fileURL), original)

		try request.cleanUp()
		try assertDirectoryEmpty()
	}

	func testRejectsInvalidFileNames() throws {
		for name in ["", "  ", ".", "..", "../outside", "sub/file", "sub\\file", "sub:file",
					 "file\0.txt", "a/\u{0301}b", temporaryDirectory.path + "/absolute"] {
			XCTAssertThrowsError(try makeRequest(name)) { error in
				XCTAssertEqual((error as? CocoaError)?.code, .fileWriteInvalidFileName)
			}
		}
		try assertDirectoryEmpty()
	}

	func testFailedFileCreationRemovesUploadDirectory() throws {
		// Exceed the filesystem's maximum filename length after creating the upload directory.
		XCTAssertThrowsError(try makeRequest(String(repeating: "a", count: 1024)))
		try assertDirectoryEmpty()
	}

	func testTimerCanBeManagedOnItsOwnQueue() throws {
		let request = try makeRequest("upload.txt")
		try CustomQueue.timerQueue.sync {
			_ = try XCTUnwrap(DispatchQueue.getSpecific(key: CustomQueue.timerQueueKey))
			request.startTimeoutTimer()
			request.stopTimeoutTimer()
		}
		try request.cleanUp()
		try assertDirectoryEmpty()
	}
}
