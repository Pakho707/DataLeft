import Foundation
import Testing

/// Reboot, wraparound, plan reset and calibration math, with fake counter values.
/// (Shared/ is compiled straight into this test target, so no @testable import is needed.)
struct CellularCounterTests {
    let boot1: TimeInterval = 1_700_000_000
    let boot2: TimeInterval = 1_700_090_000
    let t0 = Date(timeIntervalSince1970: 1_700_100_000)
    let gb = DataFormat.bytesPerGB
    let max32 = UInt64(UInt32.max) + 1   // 2^32

    func reading(_ counters: [String: UInt32], boot: TimeInterval? = nil) -> CounterReading {
        CounterReading(counters: counters, bootTime: boot ?? boot1)
    }

    /// A 10 GB plan started with both counters at `inBytes` / `outBytes`.
    func plan(in inBytes: UInt32 = 1_000, out outBytes: UInt32 = 500) -> UsageState {
        var state = UsageState()
        state.startPlan(sizeBytes: 10 * gb,
                        reading: reading(["pdp_ip0.in": inBytes, "pdp_ip0.out": outBytes]),
                        at: t0)
        return state
    }

    // MARK: Normal delta

    @Test func normalDeltaAddsInAndOut() {
        var state = plan()
        state.advance(with: reading(["pdp_ip0.in": 51_000, "pdp_ip0.out": 2_500]), at: t0)
        #expect(state.usedBytes == 50_000 + 2_000)
        #expect(state.leftBytes == 10 * gb - 52_000)
    }

    @Test func deltasAreCumulativeAcrossReads() {
        var state = plan(in: 0, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 100, "pdp_ip0.out": 0]), at: t0)
        state.advance(with: reading(["pdp_ip0.in": 300, "pdp_ip0.out": 50]), at: t0)
        state.advance(with: reading(["pdp_ip0.in": 300, "pdp_ip0.out": 50]), at: t0)  // idle
        #expect(state.usedBytes == 350)
    }

    @Test func sumsAllCellularInterfaces() {
        var state = UsageState()
        state.startPlan(sizeBytes: gb,
                        reading: reading(["pdp_ip0.in": 10, "pdp_ip1.in": 20]),
                        at: t0)
        state.advance(with: reading(["pdp_ip0.in": 110, "pdp_ip1.in": 220]), at: t0)
        #expect(state.usedBytes == 300)
    }

    @Test func newInterfaceCountsFromZero() {
        var state = plan(in: 0, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 0, "pdp_ip0.out": 0, "pdp_ip1.in": 700]), at: t0)
        #expect(state.usedBytes == 700)
    }

    @Test func vanishedInterfaceIsNotRecountedWhenItReturns() {
        var state = UsageState()
        state.startPlan(sizeBytes: gb, reading: reading(["pdp_ip0.in": 0, "pdp_ip1.in": 1_000]), at: t0)
        state.advance(with: reading(["pdp_ip0.in": 10]), at: t0)                     // pdp_ip1 gone
        state.advance(with: reading(["pdp_ip0.in": 10, "pdp_ip1.in": 1_500]), at: t0) // back
        #expect(state.usedBytes == 10 + 500)
    }

    @Test func firstEverReadingIsOnlyABaseline() {
        var state = UsageState()
        state.advance(with: reading(["pdp_ip0.in": 123_456]), at: t0)
        #expect(state.usedBytes == 0)
        #expect(state.lastCounters["pdp_ip0.in"] == 123_456)
        #expect(state.lastBootTime == boot1)
    }

    // MARK: Reboot

    @Test func rebootKeepsAccumulatedAndCountsNewCountersFromZero() {
        var state = plan(in: 0, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 5_000_000, "pdp_ip0.out": 1_000_000]), at: t0)
        #expect(state.usedBytes == 6_000_000)

        // Phone restarts: counters reset, boot time changes.
        state.advance(with: reading(["pdp_ip0.in": 200, "pdp_ip0.out": 100], boot: boot2), at: t0)
        #expect(state.usedBytes == 6_000_300)   // not lost, not doubled
        #expect(state.lastBootTime == boot2)

        state.advance(with: reading(["pdp_ip0.in": 1_200, "pdp_ip0.out": 100], boot: boot2), at: t0)
        #expect(state.usedBytes == 6_001_300)
    }

    @Test func rebootDetectedEvenIfNewCountersAreHigher() {
        // Counters after reboot happen to exceed the old ones: only boot time reveals it.
        var state = plan(in: 100, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 900, "pdp_ip0.out": 0], boot: boot2), at: t0)
        #expect(state.usedBytes == 900)   // not 800
    }

    @Test func smallBootTimeJitterIsNotAReboot() {
        var state = plan(in: 1_000, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 1_500, "pdp_ip0.out": 0], boot: boot1 + 2), at: t0)
        #expect(state.usedBytes == 500)
    }

    @Test func counterDropWithoutBootChangeIsTreatedAsReset() {
        // Drop that would mean > 2 GiB if it were a wrap: interface was reset instead.
        var state = plan(in: 1_000_000, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 300, "pdp_ip0.out": 0]), at: t0)
        #expect(state.usedBytes == 300)
    }

    // MARK: 32-bit wrap

    @Test func wraparoundAdds2Pow32() {
        let nearMax = UInt32.max - 999          // 1 000 bytes before wrapping
        var state = plan(in: nearMax, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 4_000, "pdp_ip0.out": 0]), at: t0)
        #expect(state.usedBytes == 1_000 + 4_000)
        #expect(UsageState.delta(from: nearMax, to: 4_000) == UInt64(4_000) + max32 - UInt64(nearMax))
    }

    @Test func wrapOnOneCounterDoesNotAffectTheOther() {
        var state = plan(in: UInt32.max - 9, out: 50)
        state.advance(with: reading(["pdp_ip0.in": 10, "pdp_ip0.out": 80]), at: t0)
        #expect(state.usedBytes == 20 + 30)
    }

    @Test func largeButPlausibleWrapIsCounted() {
        // 1.5 GB between two snapshots (e.g. phone in a drawer, big download) still counts as a wrap.
        let last = UInt32.max - 1_000_000_000
        var state = plan(in: last, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 500_000_000, "pdp_ip0.out": 0]), at: t0)
        #expect(state.usedBytes == 1_500_000_001)
    }

    // MARK: Plan reset

    @Test func newPlanResetsUsageToCurrentBaseline() {
        var state = plan(in: 0, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 9_000, "pdp_ip0.out": 0]), at: t0)
        state.calibrate(remainingBytes: 5 * gb)
        _ = state.takeCrossedThresholds()

        state.startPlan(sizeBytes: 3 * gb, reading: reading(["pdp_ip0.in": 9_000, "pdp_ip0.out": 0]), at: t0)
        #expect(state.usedBytes == 0)
        #expect(state.anchorCountedBytes == 0)
        #expect(state.anchorBilledBytes == 0)
        #expect(state.rateBase == nil)
        #expect(state.notifiedThresholds.isEmpty)
        #expect(state.leftBytes == 3 * gb)

        state.advance(with: reading(["pdp_ip0.in": 9_500, "pdp_ip0.out": 0]), at: t0)
        #expect(state.usedBytes == 500)
    }

    // MARK: Calibration

    @Test func calibrationMakesLeftMatchRevolut() {
        var state = plan(in: 0, out: 0)
        state.advance(with: reading(["pdp_ip0.in": 2_000_000_000, "pdp_ip0.out": 0]), at: t0)
        #expect(state.leftBytes == 8 * gb)

        // Revolut says 8.2 GB (it doesn't charge for its own app's traffic).
        state.calibrate(remainingBytes: 8_200_000_000)
        #expect(state.leftBytes == 8_200_000_000)
        #expect(state.anchorBilledBytes == 1_800_000_000)
        #expect(state.rateScale == 1)               // one calibration: offset only

        // Further usage still subtracts normally.
        state.advance(with: reading(["pdp_ip0.in": 2_100_000_000, "pdp_ip0.out": 0]), at: t0)
        #expect(state.leftBytes == 8_100_000_000)
    }

    // MARK: Rate learning

    /// Moves the counted total of a fresh `plan(in: 0, out: 0)` to `bytes`.
    func count(_ state: inout UsageState, to bytes: UInt32) {
        state.advance(with: reading(["pdp_ip0.in": bytes, "pdp_ip0.out": 0]), at: t0)
    }

    @Test func secondCalibrationLearnsRevolutRate() {
        var state = plan(in: 0, out: 0)
        count(&state, to: 1_000_000_000)
        state.calibrate(remainingBytes: 9_000_000_000)            // base: billed 1 GB
        count(&state, to: 2_000_000_000)
        #expect(state.leftBytes == 8_000_000_000)                 // still 1:1

        // Revolut counted 1.07 GB for the 1 GB this iPhone counted.
        let learned = state.calibrate(remainingBytes: 7_930_000_000)
        #expect(learned)
        #expect(state.rateScale == 1.07)
        #expect(state.leftBytes == 7_930_000_000)

        // From now on, every counted GB costs 1.07 GB.
        count(&state, to: 3_000_000_000)
        #expect(state.leftBytes == 6_860_000_000)
    }

    @Test func rateUsesFirstCalibrationOfPlanAsBase() {
        var state = plan(in: 0, out: 0)
        count(&state, to: 1_000_000_000)
        state.calibrate(remainingBytes: 10 * gb - 1_100_000_000)  // base
        count(&state, to: 2_000_000_000)
        state.calibrate(remainingBytes: 10 * gb - 2_200_000_000)
        #expect(state.rateScale == 1.1)
        count(&state, to: 3_000_000_000)
        state.calibrate(remainingBytes: 10 * gb - 3_400_000_000)
        #expect(state.rateScale == 1.15)                          // (3.4−1.1)/(3−1), not 1.2/1
    }

    @Test func rateNotLearnedFromTooLittleUsage() {
        var state = plan(in: 0, out: 0)
        count(&state, to: 1_000_000_000)
        state.calibrate(remainingBytes: 9_000_000_000)
        count(&state, to: 1_100_000_000)                          // only 100 MB since
        #expect(state.calibrate(remainingBytes: 8_850_000_000) == false)
        #expect(state.rateScale == 1)
        #expect(state.leftBytes == 8_850_000_000)                 // offset still applied
    }

    @Test func implausibleRateIsIgnored() {
        // Revolut hasn't caught up yet: 1 GB counted, only 300 MB billed.
        var state = plan(in: 0, out: 0)
        count(&state, to: 1_000_000_000)
        state.calibrate(remainingBytes: 9_000_000_000)
        count(&state, to: 2_000_000_000)
        #expect(state.calibrate(remainingBytes: 8_700_000_000) == false)
        #expect(state.rateScale == 1)
    }

    @Test func rateIsKeptForNextPlanAndCanBeReset() {
        var state = plan(in: 0, out: 0)
        count(&state, to: 1_000_000_000)
        state.calibrate(remainingBytes: 9_000_000_000)
        count(&state, to: 2_000_000_000)
        state.calibrate(remainingBytes: 7_930_000_000)

        state.startPlan(sizeBytes: 5 * gb, reading: reading(["pdp_ip0.in": 0, "pdp_ip0.out": 0]), at: t0)
        #expect(state.rateScale == 1.07)
        count(&state, to: 1_000_000_000)
        #expect(state.leftBytes == 5 * gb - 1_070_000_000)

        state.resetRate()
        #expect(state.rateScale == 1)
        #expect(state.leftBytes == 5 * gb - 1_000_000_000)
    }

    @Test func storeMigratesV1OffsetAndPersistsRate() throws {
        let suite = "DataLeftTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // What version 1 saved: left = plan − used − calibrationOffset.
        defaults.set(10 * Int(gb), forKey: "planSizeBytes")
        defaults.set(t0, forKey: "planStartDate")
        defaults.set(2_000_000_000, forKey: "accumulatedBytes")
        defaults.set(["pdp_ip0.in": 2_000_000_000, "pdp_ip0.out": 0], forKey: "lastRawCounters")
        defaults.set(boot1, forKey: "lastBootTime")
        defaults.set(-200_000_000, forKey: "calibrationOffset")

        let store = UsageStore(defaults: defaults, notify: false)
        #expect(store.load().leftBytes == 8_200_000_000)

        // Learn a rate through the store, then reopen.
        store.calibrate(remainingBytes: 8_200_000_000, reading: reading(["pdp_ip0.in": 2_000_000_000, "pdp_ip0.out": 0]), now: t0)
        let snapshot = store.calibrate(remainingBytes: 6_950_000_000,
                                       reading: reading(["pdp_ip0.in": 3_000_000_000, "pdp_ip0.out": 0]), now: t0)
        #expect(snapshot.rateScale == 1.25)
        #expect(defaults.object(forKey: "calibrationOffset") == nil)

        let reopened = UsageStore(defaults: defaults, notify: false).load()
        #expect(reopened.rateScale == 1.25)
        #expect(reopened.rateBase == .init(countedBytes: 2_000_000_000, billedBytes: 1_800_000_000))
        #expect(reopened.leftBytes == 6_950_000_000)
    }

    @Test func fractionAndLevel() {
        var state = plan(in: 0, out: 0)
        state.calibrate(remainingBytes: 3 * gb)
        #expect(state.fractionLeft == 0.3)
        #expect(UsageLevel(fractionLeft: state.fractionLeft) == .low)
        #expect(UsageLevel(fractionLeft: 0.31) == .good)
        #expect(UsageLevel(fractionLeft: 0.09) == .critical)

        state.calibrate(remainingBytes: -1 * gb)   // over the limit
        #expect(state.fractionLeft == 0)
        #expect(UsageSnapshot(state: state, now: t0).leftBytes == 0)
    }

    // MARK: Low-data notifications

    @Test func notifiesOncePerThresholdAndRearmsAfterCalibration() {
        var state = plan(in: 0, out: 0)
        #expect(state.takeCrossedThresholds().isEmpty)

        state.calibrate(remainingBytes: 2 * gb)          // 20 % left
        #expect(state.takeCrossedThresholds() == [20])
        #expect(state.takeCrossedThresholds().isEmpty)    // not again

        state.calibrate(remainingBytes: gb / 2)           // 5 % left
        #expect(state.takeCrossedThresholds() == [5])

        state.calibrate(remainingBytes: 6 * gb)           // back up: re-armed
        #expect(state.takeCrossedThresholds().isEmpty)
        #expect(state.notifiedThresholds.isEmpty)
    }

    @Test func noNotificationsWithoutAPlan() {
        var state = UsageState()
        #expect(state.takeCrossedThresholds().isEmpty)
    }

    // MARK: Store round trip

    @Test func storePersistsStateAcrossInstances() throws {
        let suite = "DataLeftTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = UsageStore(defaults: defaults, notify: false)
        store.startNewPlan(sizeBytes: 10 * gb, reading: reading(["pdp_ip0.in": UInt32.max - 10]), now: t0)
        store.refresh(reading: reading(["pdp_ip0.in": 89]), now: t0)
        let snapshot = store.calibrate(remainingBytes: 9 * gb, reading: reading(["pdp_ip0.in": 189]), now: t0)
        #expect(snapshot.leftBytes == 9 * gb)

        let reopened = UsageStore(defaults: defaults, notify: false).load()
        #expect(reopened.usedBytes == 200)
        #expect(reopened.lastCounters == ["pdp_ip0.in": 189])
        #expect(reopened.lastBootTime == boot1)
        #expect(reopened.planStartDate == t0)
        #expect(reopened.leftBytes == 9 * gb)
    }

    // MARK: Formatting

    @Test func parsesGBInput() {
        #expect(DataFormat.parseGB("3.42") == 3.42)
        #expect(DataFormat.parseGB("3,42") == 3.42)
        #expect(DataFormat.parseGB(" 10 GB ") == 10)
        #expect(DataFormat.parseGB("-1") == nil)
        #expect(DataFormat.parseGB("abc") == nil)
    }
}
