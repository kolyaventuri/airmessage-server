//
//  BytePacker.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-11-25.
//

import Foundation

/// Reads and writes big-endian primitives and raw bytes.
struct BytePacker {
	private(set) var data: Data
	private(set) var currentIndex = 0
	var count: Int { data.count }
	var remaining: Int { count - currentIndex }

	init(capacity: Int = 0) {
		data = Data(capacity: capacity)
	}

	init(from source: Data) {
		data = source
	}

	mutating func reset(capacity: Int = 0) {
		self = BytePacker(capacity: capacity)
	}

	// MARK: - Write

	private mutating func appendInteger<T: FixedWidthInteger>(_ value: T) {
		withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
	}

	mutating func pack(bool value: Bool) { data.append(value ? 1 : 0) }
	mutating func pack(byte value: Int8) { appendInteger(value) }
	mutating func pack(short value: Int16) { appendInteger(value) }
	mutating func pack(int value: Int32) { appendInteger(value) }
	mutating func pack(long value: Int64) { appendInteger(value) }
	mutating func pack(data value: Data) { data.append(value) }

	// MARK: - Read

	/// The cursor is a byte offset from the start of this buffer, even for a Data slice.
	private mutating func unpackInteger<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
		guard MemoryLayout<T>.size <= remaining else { throw PackingError.rangeError }
		let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: currentIndex, as: type) }
		currentIndex += MemoryLayout<T>.size
		return T(bigEndian: value)
	}

	mutating func unpackBool() throws -> Bool { try unpackByte() != 0 }
	mutating func unpackByte() throws -> Int8 { try unpackInteger(Int8.self) }
	mutating func unpackShort() throws -> Int16 { try unpackInteger(Int16.self) }
	mutating func unpackInt() throws -> Int32 { try unpackInteger(Int32.self) }
	mutating func unpackLong() throws -> Int64 { try unpackInteger(Int64.self) }

	mutating func unpackData(length: Int? = nil) throws -> Data {
		let size = length ?? remaining
		guard size >= 0, length != nil || size > 0 else { throw PackingError.rangeError }
		guard size < CommConst.maxPacketAllocation else { throw PackingError.allocationError }
		guard size <= remaining else { throw PackingError.rangeError }

		let start = data.startIndex + currentIndex
		currentIndex += size
		return data.subdata(in: start..<start + size)
	}

	mutating func backtrack<T>(size type: T.Type) throws {
		guard currentIndex >= MemoryLayout<T>.size else { throw PackingError.rangeError }
		currentIndex -= MemoryLayout<T>.size
	}
}
