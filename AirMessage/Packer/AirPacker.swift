//
//  AirPacker.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-11-14.
//

import Foundation

/// Encodes and decodes AirMessage's length-prefixed payloads and collections.
struct AirPacker {
	private var buffer: BytePacker
	var data: Data { buffer.data }

	init(capacity: Int = 0) {
		buffer = BytePacker(capacity: capacity)
	}

	init(from source: Data) {
		buffer = BytePacker(from: source)
	}

	mutating func reset(capacity: Int = 0) {
		buffer.reset(capacity: capacity)
	}

	// MARK: - Write

	mutating func pack(bool value: Bool) { buffer.pack(bool: value) }
	mutating func pack(byte value: Int8) { buffer.pack(byte: value) }
	mutating func pack(short value: Int16) { buffer.pack(short: value) }
	mutating func pack(int value: Int32) { buffer.pack(int: value) }
	mutating func pack(long value: Int64) { buffer.pack(long: value) }

	mutating func pack(payload value: Data) {
		pack(int: Int32(value.count))
		buffer.pack(data: value)
	}

	mutating func pack(optionalPayload value: Data?) {
		pack(bool: value != nil)
		if let value = value { pack(payload: value) }
	}

	mutating func pack(string value: String) {
		pack(payload: Data(value.utf8))
	}

	mutating func pack(optionalString value: String?) {
		pack(bool: value != nil)
		if let value = value { pack(string: value) }
	}

	mutating func pack(arrayHeader value: Int32) {
		pack(int: value)
	}

	mutating func pack(stringArray value: [String]) {
		pack(arrayHeader: Int32(value.count))
		for item in value {
			pack(string: item)
		}
	}

	mutating func pack(packableArray value: [Packable]) {
		pack(arrayHeader: Int32(value.count))
		for item in value {
			item.pack(to: &self)
		}
	}

	// MARK: - Read

	mutating func unpackBool() throws -> Bool { try buffer.unpackBool() }
	mutating func unpackByte() throws -> Int8 { try buffer.unpackByte() }
	mutating func unpackShort() throws -> Int16 { try buffer.unpackShort() }
	mutating func unpackInt() throws -> Int32 { try buffer.unpackInt() }
	mutating func unpackLong() throws -> Int64 { try buffer.unpackLong() }

	mutating func unpackPayload() throws -> Data {
		let length = Int(try unpackInt())
		return try buffer.unpackData(length: length)
	}

	mutating func unpackOptionalPayload() throws -> Data? {
		try unpackBool() ? unpackPayload() : nil
	}

	mutating func unpackString() throws -> String {
		guard let string = String(data: try unpackPayload(), encoding: .utf8) else {
			throw PackingError.encodingError
		}
		return string
	}

	mutating func unpackOptionalString() throws -> String? {
		try unpackBool() ? unpackString() : nil
	}

	mutating func unpackArrayHeader() throws -> Int32 {
		let count = try unpackInt()
		guard count >= 0 else { throw PackingError.rangeError }
		guard count < CommConst.maxPacketAllocation else { throw PackingError.allocationError }
		return count
	}

	mutating func unpackStringArray() throws -> [String] {
		let count = Int(try unpackArrayHeader())
		// Check both the array allocation and the minimum bytes on the wire before map reserves space.
		guard count < CommConst.maxPacketAllocation / MemoryLayout<String>.stride else {
			throw PackingError.allocationError
		}
		guard count <= buffer.remaining / MemoryLayout<Int32>.size else {
			throw PackingError.rangeError
		}
		return try (0..<count).map { _ in try unpackString() }
	}

	mutating func backtrack<T>(size type: T.Type) throws {
		try buffer.backtrack(size: type)
	}
}

protocol Packable {
	func pack(to packer: inout AirPacker)
}
