//
//  FileHandleCompat.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-11-16.
//

import Foundation

extension FileHandle {
	// Foundation reports EOF as nil. The packet and attachment loops expect empty data.
	func readCompat(upToCount count: Int) throws -> Data {
		try read(upToCount: count) ?? Data()
	}

	// A socket can be closed concurrently with a write. Preserve the Objective-C
	// exception boundary as well as errors from the throwing FileHandle API.
	func writeCompat(contentsOf data: Data) throws {
		var result: Result<Void, Error>?
		try ObjC.catchException {
			result = Result { try write(contentsOf: data) }
		}
		try result?.get()
	}
}
