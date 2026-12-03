import Foundation
import UserNotifications

enum AppGroup {
    /// Must match the App Groups entitlement of both targets (see project.yml).
    static let id = "group.com.martinsailliez.DataLeft.dataleft"
}

/// What the UI shows. Built from `UsageState` after every read.
struct UsageSnapshot: Equatable, Sendable {
    var hasPlan: Bool
    var planSizeBytes: Int64
    var usedBytes: Int64
    var leftBytes: Int64
    var fractionLeft: Double
    var fractionUsed: Double
    var lastUpdated: Date
    /// Learned Revolut rate (1 = counting 1:1).
    var rateScale: Double
    /// Bytes counted since the first calibration of this plan (nil = not calibrated yet).
    var countedSinceRateBase: Int64?
    var level: UsageLevel { UsageLevel(fractionLeft: fractionLeft) }

    init(state: UsageState, now: Date) {
        hasPlan = state.hasPlan
        planSizeBytes = state.planSizeBytes
        usedBytes = state.usedBytes
        leftBytes = max(state.leftBytes, 0)
        fractionLeft = state.fractionLeft
        fractionUsed = state.fractionUsed
        lastUpdated = state.lastUpdated ?? now
        rateScale = state.rateScale
        countedSinceRateBase = state.rateBase.map { state.accumulatedBytes - $0.countedBytes }
    }

    /// Sample data for widget previews / gallery.
    static let sample: UsageSnapshot = {
        var state = UsageState()
        state.planSizeBytes = 10 * DataFormat.bytesPerGB
        state.planStartDate = .now
        state.accumulatedBytes = 6_580_000_000
        return UsageSnapshot(state: state, now: .now)
    }()
}

/// Shared App Group `UserDefaults`, read and written by the app, the widget and the intent.
final class UsageStore: @unchecked Sendable {   // UserDefaults is thread-safe
    private enum Key {
        static let planSizeBytes = "planSizeBytes"
        static let planStartDate = "planStartDate"
        static let accumulatedBytes = "accumulatedBytes"
        static let lastRawCounter = "lastRawCounter"       // sum, kept for reference/debugging
        static let lastRawCounters = "lastRawCounters"     // per-counter values used for deltas
        static let lastBootTime = "lastBootTime"
        static let lastUpdated = "lastUpdated"
        static let calibrationOffset = "calibrationOffset"   // v1 only: migrated on load
        static let anchorCountedBytes = "anchorCountedBytes"
        static let anchorBilledBytes = "anchorBilledBytes"
        static let rateScale = "rateScale"
        static let rateBaseCounted = "rateBaseCounted"
        static let rateBaseBilled = "rateBaseBilled"
        static let notifiedThresholds = "notifiedThresholds"
    }

    let defaults: UserDefaults
    private let notify: Bool

    init(defaults: UserDefaults? = nil, notify: Bool = true) {
        self.defaults = defaults ?? UserDefaults(suiteName: AppGroup.id) ?? .standard
        self.notify = notify
    }

    // MARK: Persistence

    func load() -> UsageState {
        var state = UsageState()
        state.planSizeBytes = Int64(defaults.integer(forKey: Key.planSizeBytes))
        state.planStartDate = defaults.object(forKey: Key.planStartDate) as? Date
        state.accumulatedBytes = Int64(defaults.integer(forKey: Key.accumulatedBytes))
        let raw = defaults.dictionary(forKey: Key.lastRawCounters) as? [String: Int] ?? [:]
        state.lastCounters = raw.compactMapValues { UInt32(exactly: $0) }
        state.lastBootTime = defaults.double(forKey: Key.lastBootTime)
        state.lastUpdated = defaults.object(forKey: Key.lastUpdated) as? Date
        if defaults.object(forKey: Key.anchorBilledBytes) != nil {
            state.anchorCountedBytes = Int64(defaults.integer(forKey: Key.anchorCountedBytes))
            state.anchorBilledBytes = Int64(defaults.integer(forKey: Key.anchorBilledBytes))
        } else {
            // v1 stored left = plan − used − offset, which is the same as an anchor at
            // (counted 0, billed offset) with a 1:1 rate.
            state.anchorBilledBytes = Int64(defaults.integer(forKey: Key.calibrationOffset))
        }
        if let rate = defaults.object(forKey: Key.rateScale) as? Double,
           UsageState.rateRange.contains(rate) {
            state.rateScale = rate
        }
        if defaults.object(forKey: Key.rateBaseBilled) != nil {
            state.rateBase = .init(countedBytes: Int64(defaults.integer(forKey: Key.rateBaseCounted)),
                                   billedBytes: Int64(defaults.integer(forKey: Key.rateBaseBilled)))
        }
        state.notifiedThresholds = Set(defaults.array(forKey: Key.notifiedThresholds) as? [Int] ?? [])
        return state
    }

    func save(_ state: UsageState) {
        defaults.set(Int(state.planSizeBytes), forKey: Key.planSizeBytes)
        defaults.set(state.planStartDate, forKey: Key.planStartDate)
        defaults.set(Int(state.accumulatedBytes), forKey: Key.accumulatedBytes)
        defaults.set(Int(state.lastCounters.values.reduce(0) { $0 + UInt64($1) }), forKey: Key.lastRawCounter)
        defaults.set(state.lastCounters.mapValues { Int($0) }, forKey: Key.lastRawCounters)
        defaults.set(state.lastBootTime, forKey: Key.lastBootTime)
        defaults.set(state.lastUpdated, forKey: Key.lastUpdated)
        defaults.removeObject(forKey: Key.calibrationOffset)
        defaults.set(Int(state.anchorCountedBytes), forKey: Key.anchorCountedBytes)
        defaults.set(Int(state.anchorBilledBytes), forKey: Key.anchorBilledBytes)
        defaults.set(state.rateScale, forKey: Key.rateScale)
        if let base = state.rateBase {
            defaults.set(Int(base.countedBytes), forKey: Key.rateBaseCounted)
            defaults.set(Int(base.billedBytes), forKey: Key.rateBaseBilled)
        } else {
            defaults.removeObject(forKey: Key.rateBaseCounted)
            defaults.removeObject(forKey: Key.rateBaseBilled)
        }
        defaults.set(Array(state.notifiedThresholds).sorted(), forKey: Key.notifiedThresholds)
    }

    // MARK: Operations

    /// Takes a snapshot of the counters, updates usage, fires low-data notifications if needed.
    @discardableResult
    func refresh(reading: CounterReading = CellularCounter.read(), now: Date = .now) -> UsageSnapshot {
        var state = load()
        state.advance(with: reading, at: now)
        finish(&state, now: now)
        return UsageSnapshot(state: state, now: now)
    }

    @discardableResult
    func startNewPlan(sizeBytes: Int64, reading: CounterReading = CellularCounter.read(), now: Date = .now) -> UsageSnapshot {
        var state = load()
        state.startPlan(sizeBytes: sizeBytes, reading: reading, at: now)
        finish(&state, now: now)
        return UsageSnapshot(state: state, now: now)
    }

    @discardableResult
    func calibrate(remainingBytes: Int64, reading: CounterReading = CellularCounter.read(), now: Date = .now) -> UsageSnapshot {
        var state = load()
        state.advance(with: reading, at: now)
        state.calibrate(remainingBytes: remainingBytes)
        finish(&state, now: now)
        return UsageSnapshot(state: state, now: now)
    }

    @discardableResult
    func resetRate(reading: CounterReading = CellularCounter.read(), now: Date = .now) -> UsageSnapshot {
        var state = load()
        state.advance(with: reading, at: now)
        state.resetRate()
        finish(&state, now: now)
        return UsageSnapshot(state: state, now: now)
    }

    private func finish(_ state: inout UsageState, now: Date) {
        let crossed = state.takeCrossedThresholds()
        save(state)
        if notify, let worst = crossed.min() {
            LowDataNotifier.post(threshold: worst, left: max(state.leftBytes, 0))
        }
    }
}

enum LowDataNotifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(threshold: Int, left: Int64) {
        let content = UNMutableNotificationContent()
        content.title = "Revolut eSIM: \(threshold)% data left"
        content.body = "\(DataFormat.amount(left)) remaining on your plan."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "lowData-\(threshold)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
