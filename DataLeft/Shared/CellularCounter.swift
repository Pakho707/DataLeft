import Darwin
import Foundation

// MARK: - Raw reading

/// One read of the iPhone's cellular interface counters.
///
/// `counters` holds every individual 32-bit counter, keyed as `"pdp_ip0.in"`, `"pdp_ip0.out"`, …
/// Each one wraps on its own at 4 GiB, so they are kept apart (not pre-summed) to make
/// wraparound detection exact.
struct CounterReading: Equatable, Sendable {
    var counters: [String: UInt32]
    /// `kern.boottime` in seconds since 1970. 0 if it could not be read.
    var bootTime: TimeInterval

    /// Sum of all counters right now (what the spec calls the "raw counter").
    var rawTotal: UInt64 { counters.values.reduce(0) { $0 + UInt64($1) } }
}

enum CellularCounter {
    /// Reads `ifi_ibytes` + `ifi_obytes` of every `pdp_ip*` interface via `getifaddrs()`.
    /// Returns an empty dictionary on the simulator (it has no cellular interfaces).
    static func read() -> CounterReading {
        CounterReading(counters: readInterfaceCounters(), bootTime: readBootTime())
    }

    static func readInterfaceCounters() -> [String: UInt32] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [:] }
        defer { freeifaddrs(head) }

        var result: [String: UInt32] = [:]
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = pointer.pointee
            guard let addr = ifa.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = ifa.ifa_data
            else { continue }

            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("pdp_ip") else { continue }

            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            result[name + ".in"] = stats.ifi_ibytes
            result[name + ".out"] = stats.ifi_obytes
        }
        return result
    }

    static func readBootTime() -> TimeInterval {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctl(&mib, u_int(mib.count), &boot, &size, nil, 0) == 0 else { return 0 }
        return TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000
    }
}

// MARK: - Usage state + math (pure, unit-tested)

enum UsageLevel: Sendable {
    case good       // > 30 % left
    case low        // 10–30 % left
    case critical   // < 10 % left

    init(fractionLeft: Double) {
        switch fractionLeft {
        case let f where f > 0.30: self = .good
        case let f where f >= 0.10: self = .low
        default: self = .critical
        }
    }
}

/// Everything persisted between reads. Pure value type: all the reboot / wrap / calibration
/// logic lives here so it can be tested with fake readings.
struct UsageState: Equatable, Sendable {
    var planSizeBytes: Int64 = 0
    var planStartDate: Date?
    /// Bytes used since the plan started, up to the last reading.
    var accumulatedBytes: Int64 = 0
    /// Last value of every individual counter (see `CounterReading.counters`).
    var lastCounters: [String: UInt32] = [:]
    var lastBootTime: TimeInterval = 0
    var lastUpdated: Date?
    // Calibration. Revolut's "used" is modelled as:
    //   billedUsed = anchorBilledBytes + rateScale × (accumulatedBytes − anchorCountedBytes)
    // i.e. the last value Revolut showed, plus what we counted since, corrected by the rate.
    /// Our count at the last calibration (0 = plan start).
    var anchorCountedBytes: Int64 = 0
    /// Revolut's "used" (plan − remaining) at the last calibration (0 = plan start).
    var anchorBilledBytes: Int64 = 0
    /// Revolut-billed bytes per byte we count. Learned from calibrations, kept across plans,
    /// because it reflects how the carrier counts (GB unit, rounding, free Revolut traffic).
    var rateScale: Double = 1
    /// First calibration of the current plan: the base the rate is measured from.
    /// Using the first one (not the previous one) gives a longer span, so Revolut's
    /// reporting delay matters less.
    var rateBase: CalibrationPoint?
    /// Low-data thresholds (in % left) already notified for the current plan.
    var notifiedThresholds: Set<Int> = []

    static let lowDataThresholds = [20, 5]
    /// Two different boots are always far apart; small clock adjustments are not reboots.
    static let bootTimeTolerance: TimeInterval = 30
    /// A real 32-bit wrap between two frequent snapshots means a small delta. If "wrapping"
    /// would imply more than 2 GiB of traffic, the counter was reset instead (interface
    /// recreated, or a reboot that `kern.boottime` didn't reveal).
    static let maxPlausibleWrapDelta: UInt64 = 1 << 31
    /// Both sides must have moved at least this much before a rate is learned,
    /// otherwise rounding and Revolut's reporting delay dominate.
    static let minBytesToLearnRate: Int64 = 200_000_000
    /// Anything outside this range is a bad reading (e.g. Revolut not updated yet), not a rate.
    static let rateRange: ClosedRange<Double> = 0.5...2

    struct CalibrationPoint: Equatable, Sendable {
        var countedBytes: Int64
        var billedBytes: Int64
    }

    var hasPlan: Bool { planStartDate != nil && planSizeBytes > 0 }
    /// Raw bytes counted on the phone since the plan started.
    var usedBytes: Int64 { accumulatedBytes }
    /// Estimate of what Revolut counts as used.
    var billedUsedBytes: Int64 {
        let countedSinceAnchor = Double(accumulatedBytes - anchorCountedBytes)
        return anchorBilledBytes + Int64((countedSinceAnchor * rateScale).rounded())
    }
    var leftBytes: Int64 { planSizeBytes - billedUsedBytes }

    var fractionLeft: Double {
        guard planSizeBytes > 0 else { return 0 }
        return min(max(Double(leftBytes) / Double(planSizeBytes), 0), 1)
    }

    var fractionUsed: Double { hasPlan ? 1 - fractionLeft : 0 }

    // MARK: Counting

    /// Folds a new reading into `accumulatedBytes`.
    mutating func advance(with reading: CounterReading, at date: Date) {
        defer { lastUpdated = date }

        // Very first reading: just take a baseline.
        if lastBootTime == 0 && lastCounters.isEmpty {
            lastCounters = reading.counters
            lastBootTime = reading.bootTime
            return
        }

        let rebooted = reading.bootTime > 0 && lastBootTime > 0
            && abs(reading.bootTime - lastBootTime) > Self.bootTimeTolerance
        if rebooted {
            // Counters restarted from 0 at boot: everything they show now is new usage.
            // (Traffic between our last snapshot and the reboot is lost — hence frequent snapshots.)
            accumulatedBytes += Int64(reading.rawTotal)
            lastCounters = reading.counters
            lastBootTime = reading.bootTime
            return
        }

        var delta: UInt64 = 0
        for (key, current) in reading.counters {
            delta += Self.delta(from: lastCounters[key], to: current)
        }
        accumulatedBytes += Int64(delta)
        // Keep counters of interfaces that temporarily vanished, so they don't get re-counted.
        lastCounters.merge(reading.counters) { _, new in new }
        if reading.bootTime > 0 { lastBootTime = reading.bootTime }
    }

    /// Bytes added to one 32-bit counter between two snapshots.
    static func delta(from last: UInt32?, to current: UInt32) -> UInt64 {
        guard let last else { return UInt64(current) }      // new interface since baseline
        if current >= last { return UInt64(current - last) }
        let wrapped = UInt64(current &- last)                // = 2^32 - last + current
        return wrapped <= maxPlausibleWrapDelta ? wrapped : UInt64(current)
    }

    // MARK: Plan + calibration

    /// "New plan": resets usage to 0 from the current counter baseline.
    mutating func startPlan(sizeBytes: Int64, reading: CounterReading, at date: Date) {
        planSizeBytes = sizeBytes
        planStartDate = date
        accumulatedBytes = 0
        lastCounters = reading.counters
        lastBootTime = reading.bootTime
        anchorCountedBytes = 0
        anchorBilledBytes = 0
        rateBase = nil          // rateScale is kept: it's a property of the carrier
        notifiedThresholds = []
        lastUpdated = date
    }

    /// "Calibrate": makes `leftBytes` equal the remaining amount shown in the Revolut app,
    /// and, from the second calibration of a plan on, learns how fast Revolut counts
    /// compared to us. Call `advance` first so the anchor is an up-to-date count.
    /// Returns true when a new rate was learned.
    @discardableResult
    mutating func calibrate(remainingBytes: Int64) -> Bool {
        let billedUsed = planSizeBytes - remainingBytes
        let point = CalibrationPoint(countedBytes: accumulatedBytes, billedBytes: billedUsed)
        var learned = false

        if let base = rateBase {
            let counted = point.countedBytes - base.countedBytes
            let billed = point.billedBytes - base.billedBytes
            if counted >= Self.minBytesToLearnRate, billed >= Self.minBytesToLearnRate {
                let rate = Double(billed) / Double(counted)
                if Self.rateRange.contains(rate) {
                    rateScale = rate
                    learned = true
                }
            }
        } else {
            rateBase = point
        }

        anchorCountedBytes = point.countedBytes
        anchorBilledBytes = point.billedBytes
        return learned
    }

    /// Forget the learned rate (back to counting 1:1).
    mutating func resetRate() {
        rateScale = 1
        rateBase = CalibrationPoint(countedBytes: anchorCountedBytes, billedBytes: anchorBilledBytes)
    }

    // MARK: Low-data notifications

    /// Returns thresholds newly crossed (to notify), and re-arms thresholds that are above
    /// the current level again (e.g. after calibration).
    mutating func takeCrossedThresholds() -> [Int] {
        guard hasPlan else { return [] }
        var crossed: [Int] = []
        for threshold in Self.lowDataThresholds {
            if fractionLeft <= Double(threshold) / 100 {
                if notifiedThresholds.insert(threshold).inserted { crossed.append(threshold) }
            } else {
                notifiedThresholds.remove(threshold)
            }
        }
        return crossed
    }
}
