import XCTest
@testable import AirMessage

final class EncryptionTests: XCTestCase {
	private let password = "pässword 🔑"

	func testDecryptWebCryptoPacket() throws {
		// Generated independently with Web Crypto using UTF-8, PBKDF2-SHA256
		// (10,000 iterations, salt 00…07), and AES-128-GCM (nonce 08…13 hex).
		let packet = try XCTUnwrap(Data(base64Encoded:
			"AAECAwQFBgcICQoLDA0ODxAREhOp1YRXt4mIQCqcl8NHQtU9eCR4huM6nMBTKnZTLSGIbF9iY3I="))
		let plaintext = try networkDecrypt(data: packet, password: password)
		XCTAssertEqual(plaintext, Data("AirMessage test 📨".utf8))
	}

	func testRoundTripEmptyAndBinaryPayloads() throws {
		for plaintext in [Data(), Data(UInt8.min...UInt8.max)] {
			let packet = try networkEncrypt(data: plaintext, password: password)
			XCTAssertEqual(packet.count, 8 + 12 + plaintext.count + 16)
			XCTAssertEqual(try networkDecrypt(data: packet, password: password), plaintext)
		}
	}

	func testRequiresAPasswordInBothDirections() throws {
		XCTAssertThrowsError(try networkEncrypt(data: Data(), password: ""))
		let packet = try networkEncrypt(data: Data(), password: password)
		XCTAssertThrowsError(try networkDecrypt(data: packet, password: "")) { error in
			XCTAssertEqual(error as? EncryptionError, .inputError)
		}
	}

	func testRejectsTruncatedPackets() {
		for length in 0..<(8 + 12 + 16) {
			let packet = Data(repeating: 0, count: length)
			XCTAssertThrowsError(try networkDecrypt(data: packet, password: password)) { error in
				XCTAssertEqual(error as? EncryptionError, .inputError)
			}
		}
	}

	func testRejectsWrongPasswordAndModifiedPackets() throws {
		let packet = try networkEncrypt(data: Data([1, 2, 3]), password: password)
		XCTAssertThrowsError(try networkDecrypt(data: packet, password: "incorrect")) { error in
			XCTAssertEqual(error as? EncryptionError, .cryptoError)
		}

		// Alter the salt, nonce, ciphertext, and tag separately.
		for index in [0, 8, 20, packet.count - 1] {
			var modified = packet
			modified[index] ^= 1
			XCTAssertThrowsError(try networkDecrypt(data: modified, password: password)) { error in
				XCTAssertEqual(error as? EncryptionError, .cryptoError)
			}
		}
	}

	func testAttachmentChecksumSpansMultipleReads() throws {
		let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try Data(repeating: 0x41, count: 1024 * 1024 + 1).write(to: file)
		defer { try? FileManager.default.removeItem(at: file) }

		let digest = try XCTUnwrap(md5HashFile(url: file))
		XCTAssertEqual(digest.base64EncodedString(), "uXD6n4rdmUboyicBU/1VOg==")
	}
}
