//
//  LogManager.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-07-24.
//

import Foundation
import os

enum LogLevel: String {
	case debug
	case info
	case notice
	case error
	case fault
	
	var osLogType: OSLogType {
		switch self {
			case .debug:
				return .debug
			case .info:
				return .info
			case .notice:
				return .default
			case .error:
				return .error
			case .fault:
				return .fault
		}
	}
}

private let standardDateFormatter: DateFormatter = {
	let dateFormatter = DateFormatter()
	dateFormatter.locale = Locale(identifier: "en_US_POSIX")
	dateFormatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
	return dateFormatter
}()

enum LogManager {
	private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "main")
	private static let lock = NSLock()
	private static let logFile: FileHandle? = {
		let manager = FileManager.default
		do {
			let directory = StorageManager.storageDirectory.appendingPathComponent("logs", isDirectory: true)
			try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
			let file = directory.appendingPathComponent("latest.log")
			if manager.fileExists(atPath: file.path) {
				let timestamp = standardDateFormatter.string(from: Date())
				let archive = directory.appendingPathComponent("\(timestamp)-\(UUID().uuidString).log")
				try manager.moveItem(at: file, to: archive)
			}
			guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
				throw CocoaError(.fileWriteUnknown)
			}
			return try FileHandle(forWritingTo: file)
		} catch {
			logger.error("File logging unavailable: \(error.localizedDescription)")
			return nil
		}
	}()

	static func log(_ message: String, level: LogLevel) {
		guard !isTestHost else { return }
		logger.log(level: level.osLogType, "\(message, privacy: .private)")

		lock.lock()
		defer { lock.unlock() }
		guard let logFile else { return }
		let timestamp = standardDateFormatter.string(from: Date())
		do {
			try logFile.write(contentsOf: Data("\(timestamp) [\(level.rawValue)] \(message)\n".utf8))
		} catch {
			logger.error("Unable to write log: \(error.localizedDescription)")
		}
	}
}
