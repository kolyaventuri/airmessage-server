//
// Created by Cole Feuer on 2021-11-12.
//

import Foundation
import CryptoKit

/// Existing clients use MD5 to match attachments. This checksum is not used for authentication.
func md5HashFile(url: URL) -> Data? {
	do {
		let file = try FileHandle(forReadingFrom: url)
		defer { try? file.close() }

		var hasher = Insecure.MD5()
		while true {
			let chunk = try autoreleasepool { try file.readCompat(upToCount: 1024 * 1024) }
			guard !chunk.isEmpty else { break }
			hasher.update(data: chunk)
		}
		return Data(hasher.finalize())
	} catch {
		LogManager.log("Failed to calculate MD5 hash: \(error)", level: .error)
		return nil
	}
}
