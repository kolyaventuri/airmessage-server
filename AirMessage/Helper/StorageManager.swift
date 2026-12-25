//
//  StorageManager.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-07-15.
//

import Foundation

enum StorageManager {
	static let storageDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		.appendingPathComponent(Bundle.main.bundleIdentifier!, isDirectory: true)
}
