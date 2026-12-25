//
//  DatabaseTimeConverter.swift
//  AirMessage
//

import Foundation

// Messages stores nanoseconds since 2001. AirMessage clients send milliseconds since 1970.
private let appleEpochMilliseconds: Int64 = 978_307_200_000
private let nanosecondsPerMillisecond: Int64 = 1_000_000

func convertDBTime(fromUNIX time: Int64) -> Int64 {
	// Clients may use Int64.min/max for unbounded query ranges. Clamp before
	// subtracting the epoch or scaling so neither operation can overflow.
	if time < Int64.min / nanosecondsPerMillisecond + appleEpochMilliseconds { return .min }
	if time > Int64.max / nanosecondsPerMillisecond + appleEpochMilliseconds { return .max }
	return (time - appleEpochMilliseconds) * nanosecondsPerMillisecond
}

func convertDBTime(fromDB time: Int64) -> Int64 {
	time / nanosecondsPerMillisecond + appleEpochMilliseconds
}
