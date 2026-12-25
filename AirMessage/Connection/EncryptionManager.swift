//
// Created by Cole Feuer on 2021-11-13.
//

import Foundation
import CommonCrypto
import CryptoKit
import Security

// AirMessage clients expect an 8-byte salt followed by the combined AES-GCM
// representation (12-byte nonce, ciphertext, 16-byte authentication tag).
private let saltLen = 8
private let ivLen = 12
private let tagLength = 16
private let keyIterationCount: UInt32 = 10_000
private let keyLength = 16

/// Generates cryptographically secure random data.
func generateSecureData(count: Int) throws -> Data {
	guard count >= 0 else { throw EncryptionError.inputError }
	guard count > 0 else { return Data() }
	var data = Data(count: count)
	let secResult = data.withUnsafeMutableBytes { (ptr: UnsafeMutableRawBufferPointer) in
		SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
	}
	guard secResult == errSecSuccess else {
		throw EncryptionError.randomError
	}
	return data
}

/// PBKDF2 parameters are part of the protocol shared with Android and web clients.
private func deriveKey(password: String, salt: Data) throws -> SymmetricKey {
	guard !password.isEmpty else { throw EncryptionError.inputError }
	var derivedKeyData = Data(count: keyLength)
	let derivationStatus = derivedKeyData.withUnsafeMutableBytes { (derivedKeyBytes: UnsafeMutableRawBufferPointer) in
		salt.withUnsafeBytes { (saltBytes: UnsafeRawBufferPointer) in
			CCKeyDerivationPBKDF(
				CCPBKDFAlgorithm(kCCPBKDF2),
				password, password.utf8.count,
				saltBytes.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count,
				CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
				keyIterationCount,
				derivedKeyBytes.baseAddress!.assumingMemoryBound(to: UInt8.self), keyLength
			)
		}
	}
	guard derivationStatus == kCCSuccess else {
		throw EncryptionError.derivationError
	}
	return SymmetricKey(data: derivedKeyData)
}

/// Encrypts data for network transmission using a fresh salt and random nonce.
func networkEncrypt(data: Data, password: String = PreferencesManager.shared.password) throws -> Data {
	let salt = try generateSecureData(count: saltLen)
	let key = try deriveKey(password: password, salt: salt)
	do {
		let box = try AES.GCM.seal(data, using: key)
		guard let combined = box.combined else { throw EncryptionError.cryptoError }
		return salt + combined
	} catch {
		throw EncryptionError.cryptoError
	}
}

/// Verifies the authentication tag before returning any plaintext.
func networkDecrypt(data: Data, password: String = PreferencesManager.shared.password) throws -> Data {
	guard data.count >= saltLen + ivLen + tagLength else {
		throw EncryptionError.inputError
	}
	let key = try deriveKey(password: password, salt: data.prefix(saltLen))
	do {
		let box = try AES.GCM.SealedBox(combined: data.dropFirst(saltLen))
		return try AES.GCM.open(box, using: key)
	} catch {
		throw EncryptionError.cryptoError
	}
}

enum EncryptionError: Error {
	case randomError
	case derivationError
	case cryptoError
	case inputError
}
