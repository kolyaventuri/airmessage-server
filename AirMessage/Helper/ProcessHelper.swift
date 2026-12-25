//
//  ProcessHelper.swift
//  AirMessage
//
//  Created by Cole Feuer on 2022-08-13.
//

import Foundation

///Starts a process, waits for it to finish, and logs any errors the process encountered while running
func runProcessCatchError(_ process: Process) throws {
	//Capture the process' error pipe
	let errorPipe = Pipe()
	process.standardOutput = nil
	process.standardError = errorPipe
	
	try process.run()
	// Drain the pipe before waiting so a verbose failure cannot fill it and block exit.
	let data = try? errorPipe.fileHandleForReading.readToEnd()
	process.waitUntilExit()
	guard process.terminationStatus == 0 else {
		let message = data.flatMap { String(data: $0, encoding: .utf8) }
		throw ProcessError(exitCode: process.terminationStatus, message: message)
	}
}

struct ProcessError: Error {
	let exitCode: Int32
	let message: String?
	
	init(exitCode: Int32, message: String?) {
		self.exitCode = exitCode
		self.message = message
	}
	
	public var localizedDescription: String {
		if let message = message {
			return "Exit code \(exitCode): \(message)"
		} else {
			return "Exit code \(exitCode)"
		}
	}
}