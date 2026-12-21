//
//  UDPStats.swift
//  Atem
//

import Foundation

/// Diagnostics, on when the environment has `ATEM_UDP_STATS`: once a second, for each UDP endpoint, prints how many
/// datagrams came in and went out, how long handling them took, how long they waited for the event loop (Windows),
/// and how late the 30 ms send timer fired, then flushes stdout so the times in a log are real.
final class UDPStats: @unchecked Sendable {
	static let enabled = ProcessInfo.processInfo.environment["ATEM_UDP_STATS"] != nil
	static func now() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds) }

	private let name: String
	private let lock = NSLock()
	private var received = 0, sent = 0, ticks = 0
	private var handling: Int64 = 0, maxHandling: Int64 = 0
	private var waited: Int64 = 0, maxWaited: Int64 = 0, waits = 0
	private var lateness: Int64 = 0, maxLateness: Int64 = 0, tickTime: Int64 = 0
	private var thread = "?"

	init(name: String) {
		self.name = name
		let report = Thread { [weak self] in
			while let self {
				Thread.sleep(forTimeInterval: 1)
				self.report()
			}
		}
		report.name = "UDP stats"
		report.start()
	}

	/// A datagram was handled, taking `handling` ns, after waiting `waited` ns for the event loop.
	func received(handling: Int64, waited: Int64?) {
		lock.withLock {
			received += 1
			self.handling += handling
			maxHandling = max(maxHandling, handling)
			if let waited {
				waits += 1
				self.waited += waited
				maxWaited = max(maxWaited, waited)
			}
		}
	}

	func countSent() { lock.withLock { sent += 1 } }

	/// The send timer fired `lateness` ns after it was due and took `duration` ns.
	func tick(lateness: Int64, duration: Int64) {
		let thread = Thread.current.name ?? "unnamed"
		lock.withLock {
			ticks += 1
			self.lateness += lateness
			maxLateness = max(maxLateness, lateness)
			tickTime += duration
			self.thread = thread
		}
	}

	private func report() {
		func ms(_ ns: Int64) -> String { String(format: "%.1f", Double(ns) / 1e6) }
		let line: String = lock.withLock {
			defer {
				received = 0; sent = 0; ticks = 0; handling = 0; maxHandling = 0
				waited = 0; maxWaited = 0; waits = 0; lateness = 0; maxLateness = 0; tickTime = 0
			}
			return "UDP stats \(name) on \(thread): in \(received)/s handling \(ms(handling)) ms (max \(ms(maxHandling)))"
				+ (waits > 0 ? ", waited avg \(ms(waited / Int64(waits))) max \(ms(maxWaited)) ms" : "")
				+ ", out \(sent)/s, \(ticks) ticks late avg \(ticks > 0 ? ms(lateness / Int64(ticks)) : "-") max \(ms(maxLateness)) ms"
				+ ", timer work \(ms(tickTime)) ms"
		}
		print(line)
		fflush(stdout)
	}
}
