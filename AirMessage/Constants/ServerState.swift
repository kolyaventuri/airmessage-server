//
//  ServerState.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-07-04.
//

import Foundation

fileprivate let typeStatuses: [ServerState] = [.setup, .starting, .running, .stopped]

enum ServerState: Int {
	case setup = 1
	case starting = 2
	case running = 4
	case stopped = 5
	
	case errorDatabase = 100 //Couldn't connect to database
	case errorKeychain = 104 //Keychain error
	
	case errorTCPPort = 200 //Port unavailable
	case errorTCPInternal = 201 //Internal TCP error
	
	var description: String {
		switch(self) {
			case .setup:
				return NSLocalizedString("message.status.setup", comment: "")
			case .starting:
				return NSLocalizedString("message.status.starting", comment: "")
			case .running:
				return NSLocalizedString("message.status.running", comment: "")
			case .stopped:
				return NSLocalizedString("message.status.stopped", comment: "")
			case .errorDatabase:
				return NSLocalizedString("message.status.error.database", comment: "")
			case .errorKeychain:
				return NSLocalizedString("message.status.error.keychain", comment: "")
			case .errorTCPPort:
				return NSLocalizedString("message.status.error.port_unavailable", comment: "")
			case .errorTCPInternal:
				return NSLocalizedString("message.status.error.port_error", comment: "")
		}
	}
	
	var isError: Bool {
		!typeStatuses.contains(self)
	}
}
