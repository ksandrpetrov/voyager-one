import XCTest
import Security
#if SWIFT_PACKAGE
@testable import VoyagerCore
#endif

private final class TestIdleHold: IdleSleepHolding {
    var held = false
    var unavailable = false
    var failRelease = false
    var onAcquire: (() -> Void)?
    func acquire() throws {
        guard !held, !unavailable else { throw VoyagerError("Не удалось начать сеанс.") }
        held = true
        onAcquire?()
    }
    func release() throws {
        guard !failRelease else { throw VoyagerError("Ошибка завершения.") }
        held = false
    }
}

private final class Rig: PowerSystem, SessionJournal {
    var time = 10.0
    var disabled = false
    var exists = false
    var shouldFailRead = false
    var readDelay: TimeInterval = 0
    var batteryReadDelay: TimeInterval = 0
    var onBatteryRead: (() -> Void)?
    var onRead: (() -> Void)?
    var shouldFailClear = false
    var ignoreWrite = false
    var power = Battery(onBattery: false, percent: 90)
    var lid: Bool? = true
    var writes: [Bool] = []
    var sleeps = 0
    var sleepFailure: Error?
    var onSleep: (() -> Void)?
    var client = UUID()
    let idle = TestIdleHold()
    lazy var engine = SessionEngine(system: self, journal: self, idle: idle, clock: { [unowned self] in self.time })

    func sleepDisabled() throws -> Bool {
        time += readDelay
        onRead?()
        if shouldFailRead { throw VoyagerError("Ошибка чтения") }
        return disabled
    }

    func setSleepDisabled(_ value: Bool) {
        writes.append(value)
        if !ignoreWrite { disabled = value }
    }

    func battery() -> Battery {
        time += batteryReadDelay
        onBatteryRead?()
        return power
    }
    private(set) var lidReads = 0
    func lidClosed() -> Bool? { lidReads += 1; return lid }
    func sleepNow() throws {
        sleeps += 1
        if let sleepFailure { throw sleepFailure }
        onSleep?()
    }
    var isAlive = true
    var failAfterClaim = false
    var onClaim: (() -> Void)?
    func claim(takeOver: Bool) throws {
        exists = true
        if !takeOver { setSleepDisabled(true) }
        onClaim?()
        if failAfterClaim { throw VoyagerError("Не удалось подтвердить запуск.") }
    }
    var onRestore: (() -> Void)?
    func restore() { setSleepDisabled(false); onRestore?() }
    func allowExternalSleep() { setSleepDisabled(false) }
    func clear() throws {
        if shouldFailClear { throw VoyagerError("Ошибка удаления") }
        exists = false
    }

    @discardableResult
    func send(_ command: Command) -> Snapshot { engine.handle(command, client: client) }
    @discardableResult
    func start(_ minutes: Int = 15, accept: Bool = false) -> Snapshot {
        send(.begin(minutes: minutes, threshold: 20, takeOver: accept))
    }
    func expire() -> SessionEngine.SleepCheck? {
        time += 900
        return engine.check()
    }
}

final class SessionTests: XCTestCase {
    func testExpiredOpenLidTimerCannotAuthorizeSleepThroughAnUnconfirmedSwitch() {
        let r = Rig()
        r.send(.beginOpenLid(minutes: 15, threshold: 25))
        r.time += 899
        r.onClaim = { [unowned r] in r.time += 2 }
        let reply = r.send(.changeLidBehavior(.keepAwake))
        XCTAssertEqual(reply.mode, .normal)
        XCTAssertNotNil(reply.error)
        XCTAssertEqual(reply.message, Snapshot.AutomaticStop.timer.rawValue)
        XCTAssertNil(reply.lidBehavior)
        XCTAssertFalse(r.disabled)
        XCTAssertFalse(r.idle.held)
        XCTAssertNil(r.engine.check(), "An open-lid timer must never initiate a forced sleep check")
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertNil(r.engine.handle(.status, client: UUID()).message)
    }

    func testUnconfirmedLidSwitchCannotRequestSleepWhilePreparingReply() {
        for reason in [Snapshot.AutomaticStop.timer, .battery] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine)
            r.send(.beginOpenLid(minutes: 15, threshold: 20))
            r.time += 899
            r.onClaim = { [unowned r] in
                // The lease verification succeeds. The reading for the reply
                // is the first one to see the timer expire or the adapter go away.
                var verified = false
                r.onBatteryRead = { [unowned r] in
                    guard verified else { verified = true; return }
                    r.onBatteryRead = nil
                    if reason == .timer { r.time += 2 }
                    else { r.power = Battery(onBattery: true, percent: 18) }
                }
            }
            let reply = host.request(.changeLidBehavior(.keepAwake), client: r.client)
            XCTAssertEqual(reply.mode, .normal)
            XCTAssertEqual(reply.message, reason.rawValue)
            XCTAssertNotNil(reply.error)
            XCTAssertNil(reply.lidBehavior)
            XCTAssertEqual(r.writes, [true, false])
            XCTAssertEqual(r.lidReads, 0, "No forced sleep check until the new mode is confirmed")
            XCTAssertNil(r.engine.nextCheck)
            XCTAssertNil(host.request(.status, client: UUID()).message)
        }
    }

    func testLidSwitchVerifiesOwnershipAndPowerBeforeReply() {
        for event in ["disconnect", "replug", "timeout"] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine)
            r.send(.beginOpenLid(minutes: 15, threshold: 20))
            r.time += 899
            r.onClaim = { [unowned r] in
                var sample = 0
                r.onBatteryRead = { [unowned r] in
                    sample += 1
                    if sample == 2 {
                        if event == "disconnect" { r.isAlive = false }
                        else { r.power = Battery(onBattery: true, percent: 18) }
                    } else if sample == 3 {
                        r.power = Battery(onBattery: false, percent: 18)
                        if event == "timeout" { r.time += 2 }
                    }
                }
            }
            let reply = host.request(.changeLidBehavior(.keepAwake), client: r.client)
            if event == "replug" {
                XCTAssertEqual(reply.mode, .active)
                XCTAssertEqual(reply.lidBehavior, .keepAwake)
                XCTAssertEqual(reply.battery.onBattery, false)
                XCTAssertNil(reply.error)
                _ = r.send(.stop)
            } else {
                XCTAssertEqual(reply.mode, .normal, event)
                XCTAssertNotNil(reply.error, event)
                XCTAssertEqual(reply.message, event == "timeout" ? Snapshot.AutomaticStop.timer.rawValue :
                                "Соединение с сеансом прервано.", event)
            }
            XCTAssertEqual(r.writes, [true, false], event)
            XCTAssertEqual(r.lidReads, 0)
        }
    }

    func testConfirmedLidSwitchStillAllowsSleepOnSubsequentExpiry() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine)
        r.send(.beginOpenLid(minutes: 15, threshold: 20))
        let reply = host.request(.changeLidBehavior(.keepAwake), client: r.client)
        XCTAssertEqual(reply.mode, .active)
        XCTAssertEqual(reply.lidBehavior, .keepAwake)
        XCTAssertNil(reply.error)
        guard let check = r.expire() else { return XCTFail("Missing display check") }
        r.engine.complete(check, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 1)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testLidSwitchKeepsTheCutoffReasonIfPowerChangesWhileSwitching() {
        for target in [LidBehavior.keepAwake, .allowSleep] {
            let r = Rig()
            let unplug = { [unowned r] in r.power = Battery(onBattery: true, percent: 20) }
            if target == .allowSleep {
                r.start()
                r.idle.onAcquire = unplug
            } else {
                r.send(.beginOpenLid(minutes: 15, threshold: 20))
                r.onClaim = unplug
            }
            let reply = r.send(.changeLidBehavior(target))
            XCTAssertEqual(reply.mode, .normal)
            XCTAssertNotNil(reply.error)
            XCTAssertEqual(reply.message, Snapshot.AutomaticStop.battery.rawValue)
            XCTAssertEqual(r.send(.status).message, reply.message)
            XCTAssertNil(r.engine.handle(.status, client: UUID()).message)
            XCTAssertFalse(r.disabled)
            XCTAssertFalse(r.idle.held)
            XCTAssertNil(r.engine.check())
        }
    }

    func testExpiredSwitchKeepsTimerPriorityAndOwnershipThroughRecovery() {
        let r = Rig()
        r.send(.beginOpenLid(minutes: 15, threshold: 20))
        r.time += 899
        r.shouldFailClear = true
        r.onClaim = { [unowned r] in
            r.time += 2
            r.power = Battery(onBattery: true, percent: 18)
        }
        let host = ServiceHost(user: getuid(), engine: r.engine)
        let reply = host.request(.changeLidBehavior(.keepAwake), client: r.client)
        XCTAssertEqual(reply.mode, .recovering)
        XCTAssertNil(reply.message)
        XCTAssertNil(reply.lidBehavior)
        XCTAssertFalse(r.disabled)
        r.shouldFailClear = false
        let peer = host.request(.status, client: UUID())
        XCTAssertEqual(peer.mode, .normal)
        XCTAssertNil(peer.message)
        XCTAssertEqual(host.request(.status, client: r.client).message, Snapshot.AutomaticStop.timer.rawValue)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertNil(r.engine.nextCheck)
    }

    func testOpenLidModesNeverChangeGlobalFlagOrRequestSleepOnExpiry() {
        for minutes in Voyager.presets {
            for lid in [true, false, nil] as [Bool?] {
                let r = Rig()
                r.lid = lid
                let started = r.send(.beginOpenLid(minutes: minutes, threshold: 25))
                XCTAssertEqual(started.mode, .active)
                XCTAssertEqual(started.lidBehavior, .allowSleep)
                XCTAssertEqual(started.threshold, 25)
                XCTAssertTrue(r.idle.held)
                XCTAssertFalse(r.exists)
                XCTAssertFalse(r.disabled)
                if minutes == 0 {
                    XCTAssertNil(started.endsAt)
                    r.power = Battery(onBattery: true, percent: 25)
                } else {
                    r.time += Double(minutes * 60)
                }
                XCTAssertNil(r.engine.check())
                XCTAssertEqual(r.send(.status).message, (minutes == 0 ? Snapshot.AutomaticStop.battery : .timer).rawValue)
                XCTAssertFalse(r.idle.held)
                XCTAssertNil(r.engine.nextCheck)
                XCTAssertTrue(r.writes.isEmpty)
                XCTAssertEqual(r.sleeps, 0)
            }
        }
    }

    func testLidSwitchPreservesOriginalDeadlineAndThresholdInBothDirections() {
        for minutes in Voyager.presets {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            _ = r.start(minutes)
            _ = r.send(.threshold(35))
            r.time += 75
            for target in [LidBehavior.allowSleep, .keepAwake, .allowSleep] {
                let response = host.request(.changeLidBehavior(target), client: r.client)
                XCTAssertEqual(response.mode, .active)
                XCTAssertEqual(response.lidBehavior, target)
                XCTAssertEqual(response.threshold, 35)
                XCTAssertEqual(response.minutes, minutes)
                XCTAssertEqual(r.idle.held, target == .allowSleep)
                XCTAssertEqual(r.disabled, target == .keepAwake)
                if minutes == 0 {
                    XCTAssertNil(response.endsAt)
                } else {
                    XCTAssertEqual(response.endsAt?.timeIntervalSinceNow ?? 0, Double(minutes * 60 - 75), accuracy: 1)
                }
            }
            XCTAssertEqual(r.send(.stop).mode, .normal)
            XCTAssertFalse(r.idle.held)
            XCTAssertEqual(r.writes, [true, false, true, false])
        }
    }

    func testOpenLidDurationChangesAndDisconnect() {
        let r = Rig()
        _ = r.send(.beginOpenLid(minutes: 0, threshold: 20))
        for minutes in [30, 60, 0] {
            let result = r.send(.changeDuration(minutes: minutes))
            XCTAssertEqual(result.lidBehavior, .allowSleep)
            XCTAssertEqual(result.minutes, minutes)
            XCTAssertEqual(result.endsAt == nil, minutes == 0)
        }
        let peer = UUID()
        let denied = r.engine.handle(.changeLidBehavior(.keepAwake), client: peer)
        XCTAssertEqual(denied.mode, .otherClient)
        XCTAssertEqual(denied.lidBehavior, .allowSleep)
        XCTAssertNotNil(denied.error)
        r.engine.disconnected(peer)
        XCTAssertTrue(r.idle.held)
        r.engine.disconnected(r.client)
        XCTAssertFalse(r.idle.held)
        XCTAssertEqual(r.send(.status).mode, .normal)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testOpenLidSessionRespectsAnExternalFlagBeforeAndDuringSession() {
        let r = Rig()
        r.disabled = true
        let start = Command.beginOpenLid(minutes: 15, threshold: 20)
        XCTAssertNotNil(r.send(start).error)
        XCTAssertFalse(r.idle.held)
        r.disabled = false
        XCTAssertEqual(r.send(start).mode, .active)
        r.disabled = true
        r.time += 11
        XCTAssertNil(r.engine.check())
        XCTAssertEqual(r.send(.status).mode, .external)
        XCTAssertFalse(r.idle.held)
        XCTAssertTrue(r.disabled)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testOpenLidReportsNewExternalBlockOnFirstStatusRead() {
        let r = Rig()
        _ = r.send(.beginOpenLid(minutes: 15, threshold: 20))
        r.time += 4
        r.disabled = true
        let snapshot = r.send(.status)
        XCTAssertEqual(snapshot.mode, .external)
        XCTAssertNil(snapshot.message)
        XCTAssertNil(snapshot.lidBehavior)
        XCTAssertFalse(r.idle.held)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testLidSwitchCannotAcquireAfterExpiryDuringRelease() {
        let r = Rig()
        r.start()
        r.onRestore = { [unowned r] in r.time += 1 }
        r.time += 899.5
        let result = r.send(.changeLidBehavior(.allowSleep))
        XCTAssertEqual(result.mode, .normal)
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.message, Snapshot.AutomaticStop.timer.rawValue)
        XCTAssertFalse(r.idle.held)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testLidSwitchCannotReportSuccessIfTimerExpiresWhileAcquiring() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 899
        r.idle.onAcquire = { [unowned r] in r.time += 2 }
        let result = host.request(.changeLidBehavior(.allowSleep), client: r.client)
        XCTAssertEqual(result.mode, .normal)
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.message, Snapshot.AutomaticStop.timer.rawValue)
        XCTAssertFalse(r.idle.held)
        XCTAssertNil(r.engine.nextCheck)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testFailedIdleHoldAndPowerChangeNeverFallBackToDisablingSleep() {
        let r = Rig()
        let start = Command.beginOpenLid(minutes: 0, threshold: 20)
        r.idle.unavailable = true
        XCTAssertNotNil(r.send(start).error)
        r.idle.unavailable = false
        r.idle.onAcquire = { [unowned r] in r.power = Battery(onBattery: true, percent: 20) }
        XCTAssertNotNil(r.send(start).error)
        XCTAssertFalse(r.idle.held)
        XCTAssertNil(r.engine.nextCheck)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testIdleReleaseFailureRetriesWithoutChangingPMSet() {
        let r = Rig()
        _ = r.send(.beginOpenLid(minutes: 0, threshold: 20))
        r.idle.failRelease = true
        XCTAssertEqual(r.send(.stop).mode, .recovering)
        XCTAssertEqual(r.engine.nextCheck, 5)
        XCTAssertTrue(r.idle.held)
        r.idle.failRelease = false
        XCTAssertNil(r.engine.check())
        XCTAssertFalse(r.idle.held)
        XCTAssertEqual(r.send(.status).mode, .normal)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testImmediateIdleReleaseRetryRechecksExternalSleepRestriction() {
        for expected in [Mode.normal, .external, .unknown] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine)
            let start = Command.beginOpenLid(minutes: 15, threshold: 20)
            XCTAssertEqual(host.request(start, client: r.client).mode, .active)
            r.time += 4
            r.disabled = true
            r.idle.failRelease = true
            XCTAssertEqual(host.request(.status, client: r.client).mode, .recovering)
            XCTAssertTrue(r.idle.held)

            // "Check again" can arrive before the last power reading expires.
            r.time += 0.5
            r.idle.failRelease = false
            r.disabled = expected == .external
            r.shouldFailRead = expected == .unknown
            let reply = host.request(.status, client: r.client)
            XCTAssertEqual(reply.mode, expected)
            XCTAssertEqual(reply.error != nil, expected == .unknown)
            XCTAssertNil(reply.message)
            XCTAssertNil(reply.endsAt)
            XCTAssertFalse(r.idle.held)
            XCTAssertTrue(r.writes.isEmpty)
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testExpiredOrBlockedLidChangeDoesNotRestartTheSession() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        _ = r.send(.beginOpenLid(minutes: 15, threshold: 25))
        r.power = .unknown
        let blocked = host.request(.changeLidBehavior(.keepAwake), client: r.client)
        XCTAssertNotNil(blocked.error)
        XCTAssertEqual(blocked.lidBehavior, .allowSleep)
        r.power = Battery(onBattery: false, percent: 80)
        r.time += 899
        r.readDelay = 2
        let ended = host.request(.changeLidBehavior(.keepAwake), client: r.client)
        XCTAssertEqual(ended.mode, .normal)
        XCTAssertEqual(ended.message, Snapshot.AutomaticStop.timer.rawValue)
        XCTAssertNotNil(ended.error)
        XCTAssertFalse(r.idle.held)
        XCTAssertTrue(r.writes.isEmpty)
        XCTAssertEqual(r.sleeps, 0)
    }

    func testLidCommandsRoundTripAndLegacyRepliesRemainReadable() throws {
        for command in [Command.beginOpenLid(minutes: 30, threshold: 25),
                        .changeLidBehavior(.allowSleep), .changeLidBehavior(.keepAwake)] {
            XCTAssertEqual(try JSONDecoder().decode(Command.self, from: JSONEncoder().encode(command)), command)
        }
        let original = Snapshot(mode: .active, minutes: 0, threshold: 20)
        let data = try JSONEncoder().encode(original)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("lidBehavior"))
        XCTAssertNil(try JSONDecoder().decode(Snapshot.self, from: data).lidBehavior)
        let changed = Snapshot(mode: .active, error: "Ошибка чтения", lidBehavior: .allowSleep)
        XCTAssertNil(changed.commandError(for: .changeLidBehavior(.allowSleep)))
        XCTAssertNotNil(changed.commandError(for: .changeLidBehavior(.keepAwake)))
    }

    func testExternalStateIsPreservedOnOpenAndQuit() {
        let r = Rig()
        r.disabled = true
        XCTAssertEqual(r.send(.status).mode, .external)
        XCTAssertNotNil(r.start().error)
        r.send(.stop)
        r.engine.disconnected(r.client)
        XCTAssertTrue(r.disabled)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testExplicitTakeover() {
        let r = Rig()
        r.disabled = true
        XCTAssertEqual(r.start(0, accept: true).mode, .active)
        XCTAssertTrue(r.exists)
        XCTAssertTrue(r.writes.isEmpty)
        XCTAssertEqual(r.send(.stop).mode, .normal)
        XCTAssertEqual(r.writes, [false])
        XCTAssertFalse(r.exists)
        XCTAssertEqual(r.sleeps, 0)
    }

    func testExpiredRequestForTransferCannotReenableSleepBlock() {
        let r = Rig()
        XCTAssertNotNil(r.start(accept: true).error)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testRejectsUnknownAndUntrustedParameters() {
        let r = Rig()
        for minutes in [-1, 1, 999, Int.max] { XCTAssertNotNil(r.start(minutes).error) }
        XCTAssertNotNil(r.send(.begin(minutes: 60, threshold: 0, takeOver: false)).error)
        r.shouldFailRead = true
        XCTAssertNotNil(r.start().error)
        XCTAssertEqual(r.send(.status).mode, .unknown)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testVerifiesPMSetChanges() {
        let r = Rig()
        r.ignoreWrite = true
        XCTAssertNotNil(r.start().error)
        XCTAssertFalse(r.exists)
        XCTAssertEqual(r.send(.status).mode, .normal)
    }

    func testManualModeAndIdempotentStop() {
        let r = Rig()
        XCTAssertNil(r.start(0).endsAt)
        r.time += 360_000
        XCTAssertNil(r.engine.check())
        XCTAssertTrue(r.disabled)
        r.send(.stop)
        r.send(.stop)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertEqual(r.sleeps, 0)
    }

    func testTimerDoesNotRestartWhenBatteryLevelChanges() throws {
        let r = Rig()
        r.start()
        r.time += 899
        r.send(.threshold(25))
        XCTAssertNil(r.engine.check())
        r.time += 1
        let request = try XCTUnwrap(r.engine.check())
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertFalse(r.exists)
        r.engine.complete(request, noExternalDisplay: true)
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 1)
    }

    func testReplacingDurationAndSwitchingToUnlimited() {
        let r = Rig()
        r.start()
        r.time += 800
        r.start(30)
        XCTAssertNil(r.expire())
        r.start(0)
        r.time += 10_000
        XCTAssertNil(r.engine.check())
        XCTAssertTrue(r.disabled)
        XCTAssertEqual(r.writes, [true])
    }

    func testLateDurationEditCannotReopenAnExpiredSession() {
        for callbackFirst in [true, false] {
            for minutes in Voyager.presets {
                let r = Rig()
                let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
                r.lid = false
                r.start()
                r.time += 900
                if callbackFirst { host.check() }
                let edit = Command.changeDuration(minutes: minutes)
                let reply = host.request(edit, client: r.client)
                XCTAssertEqual(reply.mode, .normal)
                XCTAssertNotNil(reply.commandError(for: edit))
                XCTAssertEqual(reply.message, Snapshot.AutomaticStop.timer.rawValue)
                XCTAssertEqual(host.request(.status, client: r.client).message, reply.message)
                XCTAssertNil(r.engine.nextCheck)
                XCTAssertEqual(r.writes, [true, false])
                XCTAssertFalse(r.exists)
                XCTAssertEqual(r.start(minutes).mode, .active)
                XCTAssertEqual(r.send(.stop).mode, .normal)
            }
        }
    }

    func testDurationEditRequiresTheOriginalOwnerAndPreservesCutoff() throws {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        let change = Command.changeDuration(minutes: 30)
        XCTAssertNotNil(host.request(change, client: r.client).error)
        XCTAssertTrue(r.writes.isEmpty)
        r.start(0)
        XCTAssertEqual(host.request(.threshold(35), client: r.client).threshold, 35)
        let peer = host.request(change, client: UUID())
        XCTAssertEqual(peer.mode, .otherClient)
        XCTAssertNotNil(peer.error)
        XCTAssertNil(peer.endsAt)
        for minutes in [30, 30, 240, 0] {
            r.time += 10
            let reply = host.request(.changeDuration(minutes: minutes), client: r.client)
            XCTAssertEqual(reply.mode, .active)
            XCTAssertNil(reply.error)
            XCTAssertEqual(reply.threshold, 35)
            XCTAssertEqual(reply.minutes, minutes)
            if minutes == 0 { XCTAssertNil(reply.endsAt) }
            else { XCTAssertEqual(try XCTUnwrap(reply.endsAt).timeIntervalSinceNow, Double(minutes * 60), accuracy: 1) }
            XCTAssertEqual(r.writes, [true])
        }
        r.engine.disconnected(r.client)
        XCTAssertNotNil(host.request(change, client: UUID()).error)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertFalse(r.disabled || r.exists)
    }

    func testRejectedDurationEditKeepsDeadlineAndBatteryProtection() throws {
        let r = Rig()
        r.lid = false
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 25
        let change = Command.changeDuration(minutes: 0)
        r.onRead = { [weak r] in r?.power = .unknown }
        let active = host.request(change, client: r.client)
        XCTAssertNotNil(active.error)
        XCTAssertEqual(active.mode, .active)
        XCTAssertEqual(try XCTUnwrap(active.endsAt).timeIntervalSinceNow, 875, accuracy: 1)
        XCTAssertEqual(active.threshold, 20)
        r.onRead = nil
        r.power = Battery(onBattery: true, percent: 18)
        let stopped = host.request(change, client: r.client)
        XCTAssertNotNil(stopped.error)
        XCTAssertEqual(stopped.mode, .normal)
        XCTAssertEqual(stopped.message, Snapshot.AutomaticStop.battery.rawValue)
        r.power = Battery(onBattery: false, percent: 19)
        XCTAssertNotNil(host.request(change, client: r.client).error)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testOpenOrUnknownLidNeverRequestsSleep() {
        for lid in [false, nil] as [Bool?] {
            let r = Rig()
            r.lid = lid
            r.start()
            XCTAssertNil(r.expire())
            XCTAssertFalse(r.disabled)
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testUnknownOrExternalScreenNeverRequestsSleep() throws {
        for absent in [false, nil] as [Bool?] {
            let r = Rig()
            r.start()
            r.engine.complete(try XCTUnwrap(r.expire()), noExternalDisplay: absent)
            XCTAssertFalse(r.disabled)
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testDisplayCheckCannotReplaceAutomaticStopReason() throws {
        for expired in [true, false] {
            for result in ["missing", "late", "slow read", "read failed", "rejected", "external", "success"] {
                let r = Rig()
                let reason: Snapshot.AutomaticStop = expired ? .timer : .battery
                r.start()
                if expired { r.time += 900 } else { r.power = Battery(onBattery: true, percent: 18) }
                let request = try XCTUnwrap(r.engine.check())
                XCTAssertEqual(r.send(.status).message, reason.rawValue)
                if result == "late" { r.time += 3 }
                if result == "slow read" { r.readDelay = 3 }
                if result == "read failed" { r.shouldFailRead = true }
                if result == "rejected" { r.sleepFailure = VoyagerError("macOS отклонила запрос на переход в сон.") }
                r.engine.complete(request, noExternalDisplay: result == "missing" ? nil : result != "external")
                r.shouldFailRead = false
                let reply = r.send(.status)
                XCTAssertEqual(reply.mode, .normal)
                XCTAssertEqual(reply.message, reason.rawValue, result)
                let presentation = SessionPresentation(state: reply)
                XCTAssertNotNil(presentation.completionTitle, result)
                XCTAssertNil(reply.error)
                switch result {
                case "success", "external":
                    XCTAssertNil(reply.sleepWarning)
                case "read failed":
                    XCTAssertTrue(try XCTUnwrap(reply.sleepWarning).contains("проверить режим сна"))
                case "rejected":
                    XCTAssertTrue(try XCTUnwrap(reply.sleepWarning).contains("отклонила"))
                default:
                    XCTAssertTrue(try XCTUnwrap(reply.sleepWarning).contains("дисплеи"))
                }
                if let warning = reply.sleepWarning {
                    XCTAssertEqual(presentation.sleepWarning, warning)
                    XCTAssertEqual(presentation.statusSymbol, "exclamationmark.circle")
                    XCTAssertTrue(presentation.menuDescription(at: .now).contains(reason.rawValue))
                    XCTAssertTrue(presentation.menuDescription(at: .now).contains(warning))
                }
                XCTAssertEqual(r.sleeps, ["success", "rejected"].contains(result) ? 1 : 0)
                XCTAssertEqual(r.writes, [true, false])
                let other = r.engine.handle(.status, client: UUID())
                XCTAssertNil(other.message)
                XCTAssertNil(other.sleepWarning)
                r.engine.complete(request, noExternalDisplay: nil)
                XCTAssertEqual(r.send(.status), reply, "A second display reply must have no effect")
                r.power = Battery(onBattery: false, percent: 64)
                XCTAssertNil(r.start().sleepWarning)
                XCTAssertNil(r.send(.stop).sleepWarning)
            }
        }
    }

    func testSleepWarningIsOptionalForEarlierServiceReplies() throws {
        let legacy = Snapshot(mode: .normal, message: Snapshot.AutomaticStop.timer.rawValue)
        let data = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("sleepWarning"))
        let decoded = try JSONDecoder().decode(Snapshot.self, from: data)
        XCTAssertEqual(decoded, legacy)
        XCTAssertNil(SessionPresentation(state: decoded).sleepWarning)
        var current = legacy
        current.sleepWarning = "Не удалось проверить дисплеи."
        XCTAssertEqual(try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(current)), current)
        current.mode = .external
        XCTAssertNil(SessionPresentation(state: current).sleepWarning)
        current.mode = .normal
        current.error = "Нет связи со службой."
        XCTAssertNil(SessionPresentation(state: current).sleepWarning)
    }

    func testRacingNewSessionLidAndStaleDisplayResults() throws {
        for change in 0..<5 {
            let r = Rig()
            r.start()
            let request = try XCTUnwrap(r.expire())
            switch change {
            case 0: r.lid = false
            case 1: r.time += 3
            case 2: r.start()
            case 3: r.disabled = true
            default: r.engine.disconnected(r.client)
            }
            r.engine.complete(request, noExternalDisplay: true)
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testOpeningLidDuringFinalBatterySampleCancelsSleepRequest() throws {
        for lid in [false, nil, true] as [Bool?] {
            let r = Rig()
            r.start(0)
            r.power = Battery(onBattery: true, percent: 18)
            let ticket = try XCTUnwrap(r.engine.check())
            r.onBatteryRead = { [unowned r] in r.lid = lid }
            r.engine.complete(ticket, noExternalDisplay: true)
            XCTAssertEqual(r.sleeps, lid == true ? 1 : 0)
            XCTAssertEqual(r.send(.status).message, Snapshot.AutomaticStop.battery.rawValue)
            XCTAssertFalse(r.disabled)
        }
    }

    func testBatteryStartAndSwitchFromAC() throws {
        let r = Rig()
        r.power = Battery(onBattery: true, percent: 20)
        XCTAssertNotNil(r.start().error)
        r.power = .unknown
        XCTAssertNotNil(r.start().error)
        r.power = Battery(onBattery: false, percent: 12)
        XCTAssertEqual(r.start(0).mode, .active)
        XCTAssertNil(r.engine.check())
        r.power.onBattery = true
        let request = try XCTUnwrap(r.engine.check())
        XCTAssertFalse(r.disabled)
        r.power.onBattery = false
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 0)
    }

    func testBatteryOnlyProtectionAndUnknownLevel() throws {
        let r = Rig()
        r.start(0)
        r.power = Battery(onBattery: true, percent: nil)
        XCTAssertNil(r.engine.check())
        XCTAssertNotNil(r.send(.status).message)
        r.power.percent = 25
        r.send(.threshold(25))
        let request = try XCTUnwrap(r.engine.check())
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 1)
    }

    func testMissingSourceDoesNotReportKnownChargeAsUnknown() {
        let r = Rig()
        r.start()
        r.power = Battery(onBattery: nil, percent: 33)
        let reply = r.send(.status)
        XCTAssertEqual(reply.battery.percent, 33)
        XCTAssertTrue(reply.message?.contains("Источник питания") == true)
        XCTAssertFalse(reply.message?.contains("Заряд неизвестен") == true)
        XCTAssertTrue(reply.message?.contains("Защита батареи") == true)
        XCTAssertEqual(reply.mode, .active)
        r.power = Battery(onBattery: false)
        XCTAssertNil(r.send(.status).message)
        r.power = Battery(onBattery: true)
        XCTAssertTrue(r.send(.status).message?.contains("Заряд неизвестен") == true)
        r.power.percent = 33
        XCTAssertNil(r.send(.status).message)
        XCTAssertEqual(r.writes, [true])
    }

    func testMissingSourceBlocksStartWithoutAskingForAKnownCharge() {
        let r = Rig()
        r.power = Battery(onBattery: nil, percent: 72)
        let result = r.start()
        XCTAssertEqual(result.mode, .normal)
        XCTAssertTrue(result.error?.contains("источник питания") == true)
        XCTAssertFalse(result.error?.contains("Дождитесь данных о батарее") == true)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testLowBatteryAndDeadlineOnlyFireOnce() throws {
        let r = Rig()
        r.start()
        r.power = Battery(onBattery: true, percent: 19)
        let request = try XCTUnwrap(r.expire())
        XCTAssertNil(r.engine.check())
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertEqual(r.sleeps, 1)
    }

    func testPowerLossDuringFirstReadPreventsClaimAndPreservesExternalSetting() {
        for transfer in [true, false] {
            for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: true, percent: 20),
                            Battery(onBattery: true, percent: 18)] {
                let r = Rig()
                let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
                r.disabled = transfer
                r.readDelay = 2
                r.onRead = { [weak r] in r?.power = battery }
                var claimed = false
                r.onClaim = { claimed = true }
                let command = Command.begin(minutes: transfer ? 0 : 30, threshold: 20, takeOver: transfer)
                let reply = host.request(command, client: r.client)
                XCTAssertEqual(reply.commandError(for: command), battery.startProblem(at: 20))
                XCTAssertEqual(reply.mode, transfer ? .external : .normal)
                XCTAssertFalse(claimed)
                XCTAssertTrue(r.writes.isEmpty)
                XCTAssertEqual(r.disabled, transfer)
                XCTAssertFalse(r.exists)
                XCTAssertNil(r.engine.nextCheck)
                XCTAssertEqual(r.sleeps, 0)
            }
        }
    }

    func testPermittedPowerChangeBeforeClaimStillStartsTheSession() {
        for transfer in [true, false] {
            for battery in [Battery(onBattery: false), Battery(onBattery: true, percent: 21)] {
                let r = Rig()
                r.disabled = transfer
                r.onRead = { [weak r] in r?.power = battery }
                let active = r.start(0, accept: transfer)
                XCTAssertNil(active.error)
                XCTAssertEqual(active.mode, .active)
                XCTAssertEqual(active.threshold, 20)
                XCTAssertTrue(r.exists)
                XCTAssertEqual(r.writes, transfer ? [] : [true])
                XCTAssertEqual(r.send(.stop).mode, .normal)
                XCTAssertFalse(r.exists || r.disabled)
            }
        }
    }

    func testStartRequiresKnownPowerAfterFinalVerification() {
        for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: true, percent: 20)] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            // The first read is before the write. Lose power data during its verification.
            r.onRead = { [weak r] in
                if r?.exists == true { r?.power = battery }
            }
            let reply = host.request(.begin(minutes: 15, threshold: 20, takeOver: false), client: r.client)
            XCTAssertEqual(reply.mode, .normal)
            XCTAssertEqual(reply.error, battery.startProblem(at: 20))
            XCTAssertNil(reply.endsAt)
            XCTAssertFalse(r.exists)
            XCTAssertEqual(r.writes, [true, false])
        }
    }

    func testLostBatteryReadingDoesNotReplaceAnExistingDeadline() throws {
        for duration in [0, 15, 60] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.time += 60
            r.onRead = { [weak r] in r?.power = Battery(onBattery: true) }
            let reply = host.request(.begin(minutes: duration, threshold: 20, takeOver: false), client: r.client)
            XCTAssertEqual(reply.mode, .active)
            XCTAssertEqual(reply.error, r.power.startProblem(at: 20))
            XCTAssertEqual(reply.minutes, 15)
            XCTAssertEqual(try XCTUnwrap(reply.endsAt).timeIntervalSinceNow, 840, accuracy: 1)
            XCTAssertEqual(r.writes, [true])
        }
    }

    func testReplacementCanContinueOnACWithoutChargeReading() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.onRead = { [weak r] in r?.power = Battery(onBattery: false) }
        let reply = host.request(.begin(minutes: 60, threshold: 20, takeOver: false), client: r.client)
        XCTAssertEqual(reply.mode, .active)
        XCTAssertEqual(reply.minutes, 60)
        XCTAssertNil(reply.error)
        XCTAssertEqual(r.writes, [true])
    }

    func testAcceptedCutoffSurvivesPendingRestoreOnlyInTheCommandReply() throws {
        enum Failure { case read, write, clear }
        for failure in [Failure.read, .write, .clear] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.lid = false
            r.start(30)
            r.power = Battery(onBattery: true, percent: 23)
            r.shouldFailRead = failure == .read
            r.ignoreWrite = failure == .write
            r.shouldFailClear = failure == .clear
            let change = Command.threshold(25)
            let reply = host.request(change, client: r.client)
            let data = try JSONEncoder().encode(reply)
            let received = try JSONDecoder().decode(Snapshot.self, from: data)
            XCTAssertEqual(received.mode, .recovering)
            XCTAssertNotNil(received.error)
            XCTAssertEqual(received.threshold, 25)
            XCTAssertNil(received.commandError(for: change))
            XCTAssertNil(host.request(.status, client: r.client).threshold)
            XCTAssertNil(host.request(.status, client: UUID()).threshold)
            let repeatReply = host.request(change, client: r.client)
            XCTAssertNil(repeatReply.threshold)
            XCTAssertNotNil(repeatReply.commandError(for: change))
            r.shouldFailRead = false
            r.ignoreWrite = false
            r.shouldFailClear = false
            let done = host.request(.status, client: r.client)
            XCTAssertEqual(done.mode, .normal)
            XCTAssertEqual(done.message, Snapshot.AutomaticStop.battery.rawValue)
            XCTAssertFalse(r.exists || r.disabled)
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testRecoveryCannotAcknowledgeARejectedCutoffOrAnotherClient() {
        for owner in [true, false] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.power = Battery(onBattery: true, percent: 20)
            r.ignoreWrite = true
            let command = owner ? Command.threshold(25, preventImmediateStop: true) : .threshold(20)
            let reply = host.request(command, client: owner ? r.client : UUID())
            XCTAssertEqual(reply.mode, .recovering)
            XCTAssertNil(reply.threshold)
            XCTAssertNotNil(reply.commandError(for: command))
        }
    }

    func testPendingRestoreAcknowledgesOnlyCutoffsReceivedBeforeExpiry() {
        for arrivedInTime in [true, false] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.time += arrivedInTime ? 899 : 900
            r.readDelay = 2
            r.shouldFailClear = true
            let command = Command.threshold(25)
            let reply = host.request(command, client: r.client)
            XCTAssertEqual(reply.mode, .recovering)
            XCTAssertNotNil(reply.error)
            XCTAssertEqual(reply.threshold, arrivedInTime ? 25 : nil)
            XCTAssertEqual(reply.commandError(for: command) == nil, arrivedInTime)
        }
    }

    func testUnwarnedCutoffCannotStopATimerWhileTheChangeIsInTransit() throws {
        for charge in [23, 25] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start(30)
            r.time += 60
            let change = Command.threshold(25, preventImmediateStop: true)
            r.power = Battery(onBattery: true, percent: charge)
            let reply = host.request(change, client: r.client)
            XCTAssertEqual(reply.mode, .active)
            XCTAssertEqual(reply.threshold, 20)
            XCTAssertEqual(try XCTUnwrap(reply.endsAt).timeIntervalSinceNow, 1740, accuracy: 1)
            let reason = try XCTUnwrap(reply.commandError(for: change))
            XCTAssertTrue(reason.contains("\(charge)%") && reason.contains("25%"))
            XCTAssertEqual(r.writes, [true])
            XCTAssertEqual(r.sleeps, 0)
            XCTAssertNil(host.request(.status, client: r.client).error)

            // The refreshed controls now explicitly say that choosing 25% ends the session.
            r.lid = false
            let confirmed = host.request(.threshold(25), client: r.client)
            XCTAssertEqual(confirmed.message, Snapshot.AutomaticStop.battery.rawValue)
            XCTAssertNil(confirmed.error)
            XCTAssertEqual(r.writes, [true, false])
        }
    }

    func testGuardedCutoffStillAllowsSafeChangesAndProtectsAtTheNewLevel() {
        for input in [Battery(onBattery: false, percent: 18), Battery(onBattery: true, percent: 26)] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.lid = false
            r.start(0)
            r.power = input
            let reply = host.request(.threshold(25, preventImmediateStop: true), client: r.client)
            XCTAssertEqual(reply.mode, .active)
            XCTAssertEqual(reply.threshold, 25)
            XCTAssertNil(reply.error)
            XCTAssertNil(reply.endsAt)
            r.power = Battery(onBattery: true, percent: 25)
            let stopped = host.request(.status, client: r.client)
            XCTAssertEqual(stopped.message, Snapshot.AutomaticStop.battery.rawValue)
            XCTAssertEqual(r.writes, [true, false])
        }
    }

    func testRefusedCutoffDoesNotDisableExistingProtection() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.lid = false
        r.start(0)
        r.power = Battery(onBattery: true, percent: 20)
        let change = Command.threshold(25, preventImmediateStop: true)
        let result = host.request(change, client: r.client)
        XCTAssertNotNil(result.commandError(for: change))
        XCTAssertEqual(result.mode, .normal)
        XCTAssertEqual(result.message, Snapshot.AutomaticStop.battery.rawValue)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testQueuedThresholdCannotBypassBatteryCutoffBeforePowerCallback() {
        for duration in [0, 30] {
            for charge in [28, 30] {
                for callbackFirst in [false, true] {
                    for guarded in [true, nil] as [Bool?] {
                        let r = Rig()
                        r.lid = false
                        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
                        r.power = Battery(onBattery: false, percent: charge)
                        r.start(duration)
                        XCTAssertEqual(host.request(.threshold(30), client: r.client).threshold, 30)
                        r.power.onBattery = true
                        if callbackFirst { host.check() }
                        let command = Command.threshold(25, preventImmediateStop: guarded)
                        let result = host.request(command, client: r.client)
                        XCTAssertEqual(result.mode, .normal)
                        XCTAssertEqual(result.message, Snapshot.AutomaticStop.battery.rawValue)
                        XCTAssertNotNil(result.commandError(for: command))
                        XCTAssertNil(result.threshold)
                        XCTAssertNil(result.endsAt)
                        XCTAssertEqual(host.request(.status, client: r.client).message, result.message)
                        XCTAssertEqual(r.writes, [true, false])
                        XCTAssertFalse(r.exists || r.disabled)
                    }
                }
            }
        }
    }

    func testLowerThresholdStillAppliesBeforeBatteryCutoff() throws {
        for power in [Battery(onBattery: false, percent: 18), Battery(onBattery: true, percent: 21)] {
            let r = Rig()
            r.lid = false
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start(30)
            r.time += 60
            r.power = power
            let command = Command.threshold(15, preventImmediateStop: true)
            let result = host.request(command, client: r.client)
            XCTAssertEqual(result.mode, .active)
            XCTAssertEqual(result.threshold, 15)
            XCTAssertNil(result.commandError(for: command))
            XCTAssertEqual(try XCTUnwrap(result.endsAt).timeIntervalSinceNow, 1740, accuracy: 1)
            r.power = Battery(onBattery: true, percent: 18)
            XCTAssertEqual(host.request(.status, client: r.client).mode, .active)
            r.power.percent = 15
            XCTAssertEqual(host.request(.status, client: r.client).message, Snapshot.AutomaticStop.battery.rawValue)
            XCTAssertEqual(r.writes, [true, false])
        }
    }

    func testThresholdArrivingAtDeadlineHasSameResultBeforeAndAfterTimerCallback() {
        for callbackFirst in [false, true] {
            let r = Rig()
            r.lid = false
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.time += 900
            if callbackFirst { host.check() }
            let command = Command.threshold(35)
            let result = host.request(command, client: r.client)
            XCTAssertEqual(result.mode, .normal)
            XCTAssertEqual(result.message, Snapshot.AutomaticStop.timer.rawValue)
            XCTAssertNotNil(result.commandError(for: command), "An expired session cannot accept a new cutoff")
            XCTAssertEqual(r.writes, [true, false])
            XCTAssertNil(r.engine.nextCheck)
            XCTAssertEqual(host.request(.status, client: r.client).message, result.message)
        }
    }

    func testThresholdVerificationMustFinishBeforeTimerExpires() {
        for delay in [0.0625, 0.125, 0.25] {
            for level in [15, 35] {
                for guarded in [true, nil] as [Bool?] {
                    let r = Rig()
                    r.lid = false
                    let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
                    r.start()
                    r.time += 899.875
                    r.batteryReadDelay = delay
                    let command = Command.threshold(level, preventImmediateStop: guarded)
                    let reply = host.request(command, client: r.client)
                    XCTAssertEqual(reply.commandError(for: command) == nil, delay < 0.125,
                                   "Level \(level), verification took \(delay) s")
                    XCTAssertEqual(reply.mode, .normal)
                    XCTAssertEqual(reply.message, Snapshot.AutomaticStop.timer.rawValue)
                    XCTAssertEqual(r.writes, [true, false])
                    XCTAssertNil(r.engine.nextCheck)
                }
            }
        }
    }

    func testTimerExpiresDuringBatteryCheck() throws {
        for charge in [19, 20, 21] {
            for delay in [0.0625, 0.125] {
                let r = Rig()
                r.start()
                r.time += 898
                _ = r.send(.status) // The system sleep setting is still fresh at the next check.
                r.time += 1.875
                r.power = Battery(onBattery: true, percent: charge)
                r.batteryReadDelay = delay
                if charge > 20 && delay < 0.125 {
                    XCTAssertNil(r.engine.check())
                    XCTAssertEqual(r.writes, [true])
                    continue
                }
                let check = try XCTUnwrap(r.engine.check())
                XCTAssertEqual(r.send(.status).message, Snapshot.AutomaticStop.timer.rawValue)
                XCTAssertNil(check.batteryLevel)
                XCTAssertNil(r.engine.nextCheck)
                r.power.onBattery = false
                r.engine.complete(check, noExternalDisplay: true)
                XCTAssertEqual(r.sleeps, 1)
                XCTAssertEqual(r.writes, [true, false])
            }
        }
    }

    func testThresholdAcceptedBeforeDeadlineRemainsConfirmedIfReadCrossesIt() {
        let r = Rig()
        r.lid = false
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 899
        r.readDelay = 2
        let command = Command.threshold(35)
        let result = host.request(command, client: r.client)
        XCTAssertEqual(result.mode, .normal)
        XCTAssertEqual(result.message, Snapshot.AutomaticStop.timer.rawValue)
        XCTAssertNil(result.commandError(for: command))
        XCTAssertEqual(r.writes, [true, false])
    }

    func testDurationChangeCannotReplaceTimerThatExpiresDuringVerification() {
        for minutes in Voyager.presets {
            let r = Rig()
            r.lid = false
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.time += 899.875
            r.readDelay = 0.25
            let command = Command.changeDuration(minutes: minutes)
            let result = host.request(command, client: r.client)
            XCTAssertEqual(result.mode, .normal, "Requested duration: \(minutes)")
            XCTAssertEqual(result.message, Snapshot.AutomaticStop.timer.rawValue)
            XCTAssertNotNil(result.commandError(for: command))
            XCTAssertNil(result.endsAt)
            XCTAssertEqual(r.writes, [true, false])
            XCTAssertFalse(r.exists)
            XCTAssertNil(r.engine.nextCheck)
        }
    }

    func testDurationChangeVerifiedBeforeDeadlineStartsFreshCountdown() {
        let r = Rig()
        r.lid = false
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 899.5
        r.readDelay = 0.25
        let command = Command.changeDuration(minutes: 30)
        let result = host.request(command, client: r.client)
        XCTAssertEqual(result.mode, .active)
        XCTAssertNil(result.commandError(for: command))
        XCTAssertEqual(result.minutes, 30)
        r.time += 1799.875
        XCTAssertFalse(r.engine.deadlinePassed)
        r.time += 0.125
        XCTAssertTrue(r.engine.deadlinePassed)
        XCTAssertEqual(host.request(.status, client: r.client).mode, .normal)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testTimerExpiresDuringRoutinePowerRead() {
        let r = Rig()
        r.lid = false
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 899
        r.readDelay = 2
        let result = host.request(.status, client: r.client)
        XCTAssertEqual(result.mode, .normal)
        XCTAssertNil(result.endsAt)
        XCTAssertEqual(result.message, "Таймер завершён.")
        XCTAssertFalse(r.disabled)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testTimerExpiresWhileReadingStatusBetweenPeriodicChecks() {
        let r = Rig()
        r.lid = false
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 895
        XCTAssertEqual(host.request(.status, client: r.client).mode, .active)
        r.time += 4
        r.readDelay = 2
        XCTAssertEqual(host.request(.status, client: r.client).mode, .normal)
        XCTAssertFalse(r.disabled)
    }

    func testFinalReplySampleCannotPublishAnExpiredOrUnprotectedTimer() {
        enum Event { case measure, unplug, replug, expiry, lostWatch }
        for openLid in [false, true] {
            for command in [Command.changeDuration(minutes: 30), .threshold(35)] {
                var finalSample = 0
                for event in [Event.measure, .unplug, .replug, .expiry, .lostWatch] {
                    if openLid && event == .lostWatch { continue }
                    let r = Rig()
                    let host = ServiceHost(user: getuid(), engine: r.engine)
                    r.power = Battery(onBattery: false, percent: 18)
                    let start: Command = openLid ? .beginOpenLid(minutes: 15, threshold: 20)
                        : .begin(minutes: 15, threshold: 20, takeOver: false)
                    XCTAssertEqual(host.request(start, client: r.client).mode, .active)
                    var reads = 0
                    r.onBatteryRead = { [unowned r] in
                        reads += 1
                        if reads == finalSample {
                            switch event {
                            case .unplug, .replug: r.power.onBattery = true
                            case .expiry: r.time += 1800
                            case .lostWatch: r.isAlive = false
                            case .measure: break
                            }
                        } else if event == .replug { r.power.onBattery = false }
                    }
                    let reply = host.request(command, client: r.client)
                    if event == .measure {
                        // Repeat the same operation with a change during its last
                        // reading, independent of how many earlier checks it took.
                        XCTAssertGreaterThan(reads, 0)
                        finalSample = reads
                        XCTAssertEqual(reply.mode, .active)
                    } else if event == .replug {
                        XCTAssertEqual(reply.mode, .active)
                        XCTAssertEqual(reply.battery.onBattery, false)
                        XCTAssertNotNil(reply.endsAt)
                        XCTAssertEqual(r.lidReads, 0)
                    } else {
                        XCTAssertEqual(reply.mode, .normal)
                        XCTAssertNil(reply.endsAt)
                        XCTAssertNil(reply.threshold)
                        XCTAssertFalse(r.disabled || r.exists || r.idle.held)
                        XCTAssertNil(r.engine.nextCheck)
                        // Only a confirmed automatic stop with a full lease can
                        // initiate the display check preceding a sleep request.
                        XCTAssertEqual(r.lidReads, openLid || event == .lostWatch ? 0 : 1)
                        if event == .lostWatch {
                            XCTAssertEqual(reply.message, "Соединение с сеансом прервано.")
                            if case .threshold = command { XCTAssertNotNil(reply.commandError(for: command)) }
                        } else {
                            let reason: Snapshot.AutomaticStop = event == .expiry ? .timer : .battery
                            XCTAssertEqual(reply.message, reason.rawValue)
                            XCTAssertNil(reply.commandError(for: command))
                        }
                    }
                    XCTAssertEqual(r.sleeps, 0)
                }
            }
        }
    }

    func testFinalStatusReadChecksTheWatchForBothClients() {
        for owner in [true, false] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine)
            r.start()
            var reads = 0
            r.onBatteryRead = { [unowned r] in
                reads += 1
                if reads == 2 { r.isAlive = false }
            }
            let reply = host.request(.status, client: owner ? r.client : UUID())
            XCTAssertEqual(reply.mode, .normal)
            XCTAssertNil(reply.endsAt)
            XCTAssertEqual(reply.message, owner ? "Соединение с сеансом прервано." : nil)
            XCTAssertEqual(r.writes, [true, false])
            XCTAssertEqual(r.lidReads, 0)
            XCTAssertNil(r.engine.nextCheck)
        }
    }

    func testStatusDropsWatchLostDuringPowerReadForEitherClient() {
        for owner in [true, false] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.time += 4
            r.onRead = { [weak r] in r?.isAlive = false }
            let reply = host.request(.status, client: owner ? r.client : UUID())
            XCTAssertEqual(reply.mode, .normal)
            XCTAssertNil(reply.endsAt)
            XCTAssertEqual(reply.message, owner ? "Соединение с сеансом прервано." : nil)
            XCTAssertEqual(r.writes, [true, false])
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testThresholdCannotAcknowledgeAJustReplacedSleepSetting() {
        for openLid in [false, true] {
            for age in [0.0, 0.1, 2.99, 3.1] {
                let r = Rig()
                let host = ServiceHost(user: getuid(), engine: r.engine)
                let start: Command = openLid ? .beginOpenLid(minutes: 15, threshold: 20)
                    : .begin(minutes: 15, threshold: 20, takeOver: false)
                XCTAssertEqual(host.request(start, client: r.client).mode, .active)
                r.time += age
                r.disabled = openLid
                let command = Command.threshold(35, preventImmediateStop: true)
                let result = host.request(command, client: r.client)
                let message = "Lid open: \(openLid), time since check: \(age)"
                XCTAssertEqual(result.mode, openLid ? .external : .normal, message)
                XCTAssertNotNil(result.commandError(for: command), message)
                if openLid { XCTAssertNotEqual(result.error, "Запрет снят вне приложения.", message) }
                XCTAssertNil(result.threshold, message)
                XCTAssertNil(result.endsAt, message)
                XCTAssertFalse(r.idle.held, message)
                XCTAssertFalse(r.exists, message)
                XCTAssertEqual(r.disabled, openLid, message)
                XCTAssertEqual(r.writes, openLid ? [] : [true], message)
                XCTAssertEqual(r.sleeps, 0, message)
            }
        }
    }

    func testThresholdLosingSessionDuringRetryCannotConfirmAnEdit() {
        for openLid in [false, true] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine)
            let start: Command = openLid ? .beginOpenLid(minutes: 15, threshold: 20)
                : .begin(minutes: 15, threshold: 20, takeOver: false)
            XCTAssertEqual(host.request(start, client: r.client).mode, .active)
            var reads = 0
            r.onRead = { [weak r] in
                reads += 1
                r?.shouldFailRead = reads == 1
                r?.disabled = openLid
            }
            let command = Command.threshold(35, preventImmediateStop: true)
            let reply = host.request(command, client: r.client)
            XCTAssertEqual(reply.mode, openLid ? .external : .normal)
            XCTAssertNil(reply.threshold)
            XCTAssertNotNil(reply.commandError(for: command))
            XCTAssertEqual(r.disabled, openLid)
            XCTAssertEqual(r.writes, openLid ? [] : [true])
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testLostWatchCannotConfirmAChangeToTheOldSession() {
        for command in [Command.threshold(35), .begin(minutes: 30, threshold: 20, takeOver: false),
                        .changeDuration(minutes: 30)] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.time += 4
            r.onRead = { [weak r] in r?.isAlive = false }
            let reply = host.request(command, client: r.client)
            XCTAssertNotNil(reply.commandError(for: command))
            XCTAssertEqual(reply.mode, .normal)
            XCTAssertNil(reply.endsAt)
            XCTAssertEqual(r.writes, [true, false])
        }
    }

    func testPeriodicCheckReactsToChangesDuringPowerReadWithoutAnotherPoll() {
        for event in ["expired", "unplugged", "lost"] {
            let r = Rig()
            r.lid = false
            r.start()
            r.time += event == "expired" ? 899 : 10
            r.onRead = { [weak r] in
                guard let r else { return }
                r.onRead = nil
                switch event {
                case "expired": r.time += 2
                case "unplugged": r.power = Battery(onBattery: true, percent: 18)
                default: r.isAlive = false
                }
            }
            XCTAssertNil(r.engine.check())
            XCTAssertEqual(r.writes, [true, false], event)
            XCTAssertNil(r.engine.nextCheck, event)
        }
    }

    func testStatusHonorsUnplugDuringPowerReadForEitherClient() {
        for owner in [true, false] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.lid = false
            r.power = Battery(onBattery: false, percent: 20)
            r.start()
            r.time += 4
            r.onRead = { [weak r] in r?.power.onBattery = true }
            let result = host.request(.status, client: owner ? r.client : UUID())
            XCTAssertEqual(result.mode, .normal)
            XCTAssertNil(result.endsAt)
            XCTAssertEqual(result.message, owner ? "Сработала защита батареи." : nil)
            XCTAssertEqual(r.writes, [true, false])
            XCTAssertEqual(host.request(.status, client: r.client).message, "Сработала защита батареи.")
        }
    }

    func testStatusLeavesSessionRunningWhenBatteryIsNotLowAfterRead() {
        for charge in [21, nil] as [Int?] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
            r.start()
            r.time += 4
            r.onRead = { [weak r] in r?.power = Battery(onBattery: true, percent: charge) }
            let result = host.request(.status, client: r.client)
            XCTAssertEqual(result.mode, .active)
            XCTAssertEqual(result.battery.percent, charge)
            XCTAssertEqual(r.writes, [true])
        }
    }

    func testConfirmedThresholdDoesNotKeepASupersededPowerError() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 4
        var reads = 0
        r.onRead = { [weak r] in
            reads += 1
            r?.shouldFailRead = reads == 1
        }
        let reply = host.request(.threshold(35), client: r.client)
        XCTAssertGreaterThanOrEqual(reads, 2)
        XCTAssertEqual(reply.mode, .active)
        XCTAssertEqual(reply.threshold, 35)
        XCTAssertNil(reply.error)
        XCTAssertEqual(r.writes, [true])
    }

    func testAppliedThresholdAndFailedPowerReadHaveSeparateOutcomes() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.start()
        r.time += 4
        r.shouldFailRead = true
        let reply = host.request(.threshold(35), client: r.client)
        XCTAssertEqual(reply.mode, .active)
        XCTAssertEqual(reply.threshold, 35)
        XCTAssertNotNil(reply.error)
        XCTAssertNil(reply.commandError(for: .threshold(35)))
        XCTAssertTrue(SessionPresentation(state: reply).sessionHasError)
        let foreign = host.request(.threshold(35), client: UUID())
        XCTAssertEqual(foreign.mode, .otherClient)
        XCTAssertNotNil(foreign.commandError(for: .threshold(35)))
        r.shouldFailRead = false
        let invalid = host.request(.threshold(60), client: r.client)
        XCTAssertNotNil(invalid.commandError(for: .threshold(60)))
        let restored = host.request(.status, client: r.client)
        XCTAssertEqual(restored.threshold, 35)
        XCTAssertNil(restored.error)
        XCTAssertEqual(r.writes, [true])
    }

    func testStatusReportsVerifiedBatteryStopAfterTransientReadFailure() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.lid = false
        r.start()
        r.time += 4
        var reads = 0
        r.onRead = { [weak r] in
            reads += 1
            r?.power = Battery(onBattery: true, percent: 18)
            r?.shouldFailRead = reads == 1
        }
        let reply = host.request(.status, client: r.client)
        XCTAssertEqual(reply.mode, .normal)
        XCTAssertEqual(reply.message, "Сработала защита батареи.")
        XCTAssertNil(reply.error)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testAutomaticStopKeepsItsReasonAcrossLatePowerVerification() {
        let r = Rig()
        r.start()
        r.onRestore = { [weak r] in
            r?.exists = false
            r?.shouldFailRead = true
        }
        XCTAssertNil(r.expire())
        XCTAssertEqual(r.send(.status).mode, .unknown)
        r.shouldFailRead = false
        let result = r.send(.status)
        XCTAssertEqual(result.mode, .normal)
        XCTAssertEqual(result.message, "Таймер завершён.")
        XCTAssertNil(result.error)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertEqual(r.sleeps, 0)
    }

    func testUnrelatedStopCannotCancelOwnersPendingSleep() throws {
        let r = Rig()
        r.start()
        let request = try XCTUnwrap(r.expire())
        _ = r.engine.handle(.stop, client: UUID())
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 1)
    }

    func testOwnerCanStillCancelPendingSleep() throws {
        let r = Rig()
        r.start()
        let request = try XCTUnwrap(r.expire())
        r.send(.stop)
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 0)
    }

    func testFinishedTimerNoticeBelongsToItsWindow() {
        let r = Rig()
        r.lid = false
        r.start()
        XCTAssertNil(r.expire())
        XCTAssertEqual(r.send(.status).message, "Таймер завершён.")
        XCTAssertNil(r.engine.handle(.status, client: UUID()).message)
        XCTAssertEqual(r.send(.status).message, "Таймер завершён.")
        r.engine.disconnected(r.client)
        XCTAssertNil(r.engine.handle(.status, client: UUID()).message)
    }

    func testNewClientAfterDisconnectReadsCurrentPowerState() {
        let r = Rig()
        r.start()
        r.engine.disconnected(r.client)
        XCTAssertFalse(r.disabled)
        r.disabled = true
        let fresh = r.engine.handle(.status, client: UUID())
        XCTAssertEqual(fresh.mode, .external)
        XCTAssertNil(fresh.message)
    }

    func testNewClientDoesNotInheritDisconnectedSessionNotice() {
        let r = Rig()
        r.start()
        r.engine.disconnected(r.client)
        let fresh = r.engine.handle(.status, client: UUID())
        XCTAssertEqual(fresh.mode, .normal)
        XCTAssertNil(fresh.message)
        XCTAssertFalse(r.disabled)
    }

    func testRecoveryKeepsStopReasonOnlyForTheOwner() {
        for expired in [true, false] {
            let r = Rig()
            r.start()
            r.ignoreWrite = true
            if expired { r.time += 900 }
            else { r.power = Battery(onBattery: true, percent: 18) }
            XCTAssertNil(r.engine.check())
            let recovering = r.send(.status)
            XCTAssertEqual(recovering.mode, .recovering)
            XCTAssertNil(recovering.message)
            r.ignoreWrite = false
            r.time += 5
            XCTAssertNil(r.engine.check())
            let result = r.send(.status)
            XCTAssertEqual(result.mode, .normal)
            XCTAssertEqual(result.message, expired ? "Таймер завершён." : "Сработала защита батареи.")
            XCTAssertNil(r.engine.handle(.status, client: UUID()).message)
            XCTAssertEqual(r.sleeps, 0)
        }
    }

    func testStatusDuringDisplayCheckDetectsTemporaryExternalBlock() throws {
        for expired in [true, false] {
            let r = Rig()
            let host = ServiceHost(user: getuid(), engine: r.engine)
            r.start()
            if expired { r.time += 900 }
            else { r.power = Battery(onBattery: true, percent: 18) }
            let check = try XCTUnwrap(r.engine.check())

            // The same window refreshes before the display callback returns.
            r.disabled = true
            let observed = host.request(.status, client: r.client)
            XCTAssertEqual(observed.mode, .external)
            XCTAssertNil(observed.message)
            r.disabled = false
            r.engine.complete(check, noExternalDisplay: true)
            XCTAssertEqual(r.sleeps, 0)
            XCTAssertEqual(r.writes, [true, false])
        }
    }

    func testObservedExternalBlockCancelsPendingSleepEvenIfRemovedBeforeDisplayReply() throws {
        let r = Rig()
        r.start()
        let request = try XCTUnwrap(r.expire())
        r.disabled = true
        let rejected = r.start(30)
        XCTAssertEqual(rejected.mode, .external)
        XCTAssertNotNil(rejected.error)
        r.disabled = false
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 0)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testStaleDisplayTimeoutCannotReplaceNoticeAfterExternalBlock() throws {
        let r = Rig()
        r.start()
        let request = try XCTUnwrap(r.expire())
        r.disabled = true
        XCTAssertEqual(r.engine.handle(.begin(minutes: 0, threshold: 20, takeOver: false),
                                       client: UUID()).mode, .external)
        r.engine.complete(request, noExternalDisplay: nil)
        r.disabled = false
        r.time += 3
        let next = r.send(.status)
        XCTAssertEqual(next.mode, .normal)
        XCTAssertNil(next.message)
        XCTAssertEqual(r.sleeps, 0)
    }

    func testOverlappingExternalRequestCannotCancelAnotherClientsSleepCheck() throws {
        let r = Rig()
        r.start()
        let request = try XCTUnwrap(r.expire())
        let stale = r.engine.handle(.allowExternalSleep, client: UUID())
        XCTAssertEqual(stale.mode, .normal)
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertEqual(r.sleeps, 1)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testMarkerDisappearingDuringCleanupCannotAffectTheNextSession() {
        let r = Rig()
        r.start()
        r.onRestore = { [weak r] in r?.exists = false }
        r.shouldFailClear = true
        _ = r.send(.stop)
        XCTAssertFalse(r.disabled)
        r.onRestore = nil
        r.shouldFailClear = false
        XCTAssertEqual(r.start().mode, .active)
        XCTAssertEqual(r.send(.stop).mode, .normal)
        XCTAssertFalse(r.disabled)
        XCTAssertEqual(r.writes, [true, false, true, false])
    }

    func testDisconnectCleansUpOnlyMatchingClient() {
        let r = Rig()
        r.start()
        let other = UUID()
        XCTAssertEqual(r.engine.handle(.status, client: other).mode, .otherClient)
        XCTAssertNotNil(r.engine.handle(.stop, client: other).error)
        r.engine.disconnected(other)
        XCTAssertTrue(r.disabled)
        r.engine.disconnected(r.client)
        XCTAssertFalse(r.disabled)
    }

    func testExternalRemovalCancelsAutomaticSleep() {
        let r = Rig()
        r.start()
        r.disabled = false
        XCTAssertNil(r.expire())
        XCTAssertEqual(r.sleeps, 0)
        XCTAssertFalse(r.exists)
    }

    func testExternalRemovalAtCutoffIsNotReportedAsAnAutomaticStop() {
        for expired in [true, false] {
            for retry in [true, false] {
                let r = Rig()
                r.start()
                r.disabled = false
                r.shouldFailClear = retry
                if expired { r.time += 900 }
                else { r.power = Battery(onBattery: true, percent: 18) }

                XCTAssertNil(r.engine.check())
                if retry {
                    XCTAssertEqual(r.send(.status).mode, .recovering)
                    r.shouldFailClear = false
                    XCTAssertNil(r.engine.check())
                }
                let reply = r.send(.status)
                XCTAssertEqual(reply.mode, .normal)
                XCTAssertEqual(reply.message, "Запрет снят вне приложения.")
                XCTAssertNil(SessionPresentation(state: reply).completionTitle)
                XCTAssertNil(r.engine.handle(.status, client: UUID()).message)
                XCTAssertNil(r.engine.nextCheck)
                XCTAssertEqual(r.writes, [true])
                XCTAssertFalse(r.exists)
            }
        }
    }

    func testWatchLostDuringFinalReadCannotRequestSleep() {
        for expired in [true, false] {
            for retry in [true, false] {
                let r = Rig()
                r.start()
                if expired { r.time += 900 }
                else { r.power = Battery(onBattery: true, percent: 18) }
                r.onRead = { [weak r] in r?.isAlive = false }
                r.ignoreWrite = retry
                if let check = r.engine.check() {
                    XCTFail("No display check may outlive the session's power watch")
                    r.engine.complete(check, noExternalDisplay: true)
                }
                if retry {
                    XCTAssertEqual(r.send(.status).mode, .recovering)
                    r.ignoreWrite = false
                    XCTAssertNil(r.engine.check())
                }
                let reply = r.send(.status)
                XCTAssertEqual(reply.mode, .normal)
                XCTAssertEqual(reply.message, "Соединение с сеансом прервано.")
                XCTAssertNil(reply.sleepWarning)
                XCTAssertNil(r.engine.handle(.status, client: UUID()).message)
                XCTAssertEqual(r.sleeps, 0)
                XCTAssertFalse(r.exists || r.disabled)
                XCTAssertNil(r.engine.nextCheck)
            }
        }
    }

    func testDisplayConfirmationExpiresDuringLastPowerRead() throws {
        let r = Rig()
        r.start()
        let request = try XCTUnwrap(r.expire())
        r.readDelay = 3
        r.engine.complete(request, noExternalDisplay: true)
        XCTAssertFalse(r.disabled)
        XCTAssertEqual(r.sleeps, 0)
    }

    func testRejectedTimerChangeStillReportsBatteryStop() {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        r.lid = false
        r.start()
        r.power = Battery(onBattery: true, percent: 18)
        let result = host.request(.begin(minutes: 30, threshold: 20, takeOver: false), client: r.client)
        XCTAssertEqual(result.mode, .normal)
        XCTAssertNil(result.endsAt)
        XCTAssertNotNil(result.error)
        XCTAssertFalse(r.disabled)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testLateVerificationClearsRecoveryErrorWhenCommandAlreadyEnded() {
        let r = Rig()
        r.start()
        r.onRestore = { [weak r] in
            // The real lease drops ownership as soon as its shell process exits.
            r?.exists = false
            r?.shouldFailRead = true
        }
        XCTAssertNotNil(r.send(.stop).error)
        r.shouldFailRead = false
        let verified = r.send(.status)
        XCTAssertEqual(verified.mode, .normal)
        XCTAssertNil(verified.error)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testFailedStartWithRunningCleanupRemainsUnderRecovery() {
        let r = Rig()
        r.failAfterClaim = true
        r.onClaim = { [weak r] in r?.ignoreWrite = true }
        let failed = r.start()
        XCTAssertEqual(failed.mode, .recovering)
        XCTAssertNotNil(failed.error)
        XCTAssertTrue(r.disabled)
        XCTAssertNotNil(r.engine.nextCheck)
        r.ignoreWrite = false
        r.time += 5
        XCTAssertNil(r.engine.check())
        XCTAssertFalse(r.disabled)
        XCTAssertFalse(r.exists)
        XCTAssertNil(r.engine.nextCheck)
        XCTAssertEqual(r.send(.status).mode, .normal)
    }

    func testExplicitRecoveryClearsErrorAfterInterruptedLease() {
        let r = Rig()
        r.start()
        r.ignoreWrite = true
        r.onRestore = { [weak r] in r?.exists = false }
        let interrupted = r.send(.stop)
        XCTAssertEqual(interrupted.mode, .external)
        XCTAssertNotNil(interrupted.error)
        XCTAssertTrue(r.disabled)
        r.ignoreWrite = false
        let restored = r.send(.allowExternalSleep)
        XCTAssertEqual(restored.mode, .normal)
        XCTAssertNil(restored.error)
        XCTAssertNil(r.send(.status).error)
        XCTAssertFalse(r.disabled)
    }

    func testOldTimerMessageCannotDescribeAnExternalSession() {
        let r = Rig()
        r.lid = false
        r.start()
        XCTAssertNil(r.expire())
        XCTAssertNotNil(r.send(.status).message)
        r.disabled = true
        r.time += 4
        let external = r.send(.status)
        XCTAssertEqual(external.mode, .external)
        XCTAssertNil(external.message)
    }

    func testRestartRestoresOnlyJournalledState() {
        let r = Rig()
        r.disabled = true
        r.exists = true
        XCTAssertEqual(r.send(.status).mode, .normal)
        XCTAssertFalse(r.exists)
        XCTAssertEqual(r.writes, [false])
    }

    func testRecoveryAfterFailedRelease() {
        let r = Rig()
        r.start()
        r.ignoreWrite = true
        XCTAssertNotNil(r.send(.stop).error)
        XCTAssertTrue(r.exists)
        r.ignoreWrite = false
        XCTAssertNil(r.engine.check())
        XCTAssertFalse(r.exists)
        XCTAssertFalse(r.disabled)
    }

    func testOwnFailedReleaseIsNeverOfferedAsAnExternalSession() {
        let r = Rig()
        r.start()
        r.ignoreWrite = true
        let stopped = r.send(.stop)
        XCTAssertNotNil(stopped.error)
        XCTAssertNotEqual(stopped.mode, .external)
        XCTAssertEqual(stopped.mode, .recovering)
        XCTAssertTrue(stopped.needsStopBeforeQuit)
        XCTAssertFalse(SessionPresentation(state: stopped).canControl)
        for _ in 0..<4 {
            r.time += 5
            XCTAssertNil(r.engine.check())
            let retry = r.send(.status)
            XCTAssertNotEqual(retry.mode, .external)
            XCTAssertNotEqual(retry.mode, .otherClient)
            XCTAssertEqual(retry.mode, .recovering)
            XCTAssertTrue(retry.needsStopBeforeQuit)
            XCTAssertNil(retry.endsAt)
            XCTAssertTrue(r.exists)
        }
        r.ignoreWrite = false
        XCTAssertEqual(r.send(.stop).mode, .normal)
        XCTAssertFalse(r.disabled)
        XCTAssertFalse(r.exists)
        XCTAssertNil(r.engine.nextCheck)
    }

    func testRecoveryBlocksNewCommandsUntilAutomaticRelease() {
        let r = Rig()
        r.start(0)
        r.power = Battery(onBattery: true, percent: 18)
        r.shouldFailRead = true
        XCTAssertNil(r.engine.check())
        XCTAssertEqual(r.send(.status).mode, .recovering)
        r.shouldFailRead = false
        r.power.onBattery = false
        for action in [Command.allowExternalSleep, .begin(minutes: 15, threshold: 20, takeOver: true), .threshold(30)] {
            XCTAssertEqual(r.send(action).mode, .recovering)
        }
        XCTAssertEqual(r.writes, [true])
        r.time += 5
        XCTAssertNil(r.engine.check())
        let final = r.send(.status)
        XCTAssertEqual(final.mode, .normal)
        XCTAssertFalse(final.needsStopBeforeQuit)
        XCTAssertNil(final.error)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertEqual(r.sleeps, 0)
    }

    func testFailureToRemoveMarkerIsRetried() {
        let r = Rig()
        r.start()
        r.shouldFailClear = true
        XCTAssertNotNil(r.send(.stop).error)
        XCTAssertEqual(r.send(.status).mode, .recovering)
        XCTAssertTrue(r.send(.status).needsStopBeforeQuit)
        r.shouldFailClear = false
        XCTAssertNil(r.engine.check())
        XCTAssertFalse(r.exists)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testMarkerRetryPreservesNewExternalSetting() {
        let r = Rig()
        r.start()
        r.shouldFailClear = true
        XCTAssertNotNil(r.send(.stop).error)
        XCTAssertFalse(r.disabled)
        r.shouldFailClear = false
        r.disabled = true
        r.time += 5
        XCTAssertNil(r.engine.check())
        XCTAssertFalse(r.exists)
        XCTAssertEqual(r.send(.status).mode, .external)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testImmediateMarkerRetryRechecksTheSystemSetting() {
        let r = Rig()
        r.start()
        r.shouldFailClear = true
        XCTAssertEqual(r.send(.stop).mode, .recovering)
        r.shouldFailClear = false
        r.disabled = true
        // "Проверить снова" can arrive within the three-second reading cache.
        let result = r.send(.stop)
        XCTAssertEqual(result.mode, .external)
        XCTAssertNil(result.error)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testQuickRetryDoesNotConfirmSleepWithoutANewReading() {
        let r = Rig()
        r.start()
        r.shouldFailClear = true
        XCTAssertEqual(r.send(.stop).mode, .recovering)
        r.shouldFailClear = false
        r.shouldFailRead = true
        let unverified = r.send(.stop)
        XCTAssertEqual(unverified.mode, .unknown)
        XCTAssertNotNil(unverified.error)
        r.shouldFailRead = false
        XCTAssertEqual(r.send(.status).mode, .normal)
        XCTAssertEqual(r.writes, [true, false])
    }

    func testExplicitReleaseOfExternalFlag() {
        let r = Rig()
        r.disabled = true
        XCTAssertEqual(r.send(.allowExternalSleep).mode, .normal)
        XCTAssertEqual(r.writes, [false])
        XCTAssertFalse(r.exists)
        XCTAssertEqual(r.sleeps, 0)
    }

    func testPMSetOutput() throws {
        XCTAssertTrue(try PMSettings.parse(" SleepDisabled \t  1\n sleep 0"))
        XCTAssertFalse(try PMSettings.parse(" SleepDisabled 0"))
        XCTAssertFalse(try PMSettings.parse("System-wide power settings:\nCurrently in use:\n sleep 10"))
        for invalid in ["sleep", "sleep invalid", "sleep -1", "sleep 3.5"] {
            XCTAssertThrowsError(try PMSettings.parse("System-wide power settings:\nCurrently in use:\n " + invalid))
        }
        for output in ["", "unknown", "SleepDisabled Y", "SleepDisabled 0\nSleepDisabled 1"] {
            XCTAssertThrowsError(try PMSettings.parse(output))
        }
    }

    func testBatteryCanDropDuringAuthorization() {
        let r = Rig()
        r.onClaim = { [weak r] in r?.power = Battery(onBattery: true, percent: 20) }
        let result = r.start()
        XCTAssertNotNil(result.error)
        XCTAssertEqual(result.mode, .normal)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertFalse(r.exists)
    }

    func testUnexpectedEndOfPowerWatchStopsTimer() {
        let r = Rig()
        r.start()
        r.isAlive = false
        XCTAssertNil(r.engine.check())
        XCTAssertNil(r.engine.nextCheck)
        XCTAssertEqual(r.send(.status).mode, .normal)
        XCTAssertFalse(r.disabled)
    }

    func testProtocolAndPinValidation() throws {
        let original = Data(#"{"threshold":{"_0":30}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(Command.self, from: original), .threshold(30))
        let commands: [Command] = [.status, .begin(minutes: 60, threshold: 23, takeOver: false),
                                   .threshold(30), .threshold(30, preventImmediateStop: true), .stop, .allowExternalSleep]
        for request in commands {
            XCTAssertEqual(try JSONDecoder().decode(Command.self, from: JSONEncoder().encode(request)), request)
        }
        XCTAssertTrue(Voyager.validHash(String(repeating: "ab", count: 20)))
        XCTAssertFalse(Voyager.validHash("bad"))
        XCTAssertFalse(Voyager.validHash(String(repeating: "x", count: 40)))
    }

    func testLegacyRemovalChecksOwnerAndSessionBeforeChangingFiles() throws {
        let script = ServiceSetup.uninstallScript(uid: 502)
        let syntax = try Tool.run("/bin/sh", ["-n", "-c", script])
        XCTAssertEqual(syntax.status, 0, syntax.output)
        XCTAssertTrue(script.contains("VO_SESSION"))
        XCTAssertTrue(script.contains("VO_OTHER_USER"))
        XCTAssertFalse(script.contains("sudo"))
        XCTAssertFalse(script.contains("pmset"))
    }

    func testLocalHostHandlesFirstStartAndStopWithoutXPC() async {
        let r = Rig()
        let host = ServiceHost(user: 0, engine: r.engine, queue: DispatchQueue(label: "VoyagerTests.local"), records: [])
        let started = await host.submit(.begin(minutes: 0, threshold: 20, takeOver: false))
        XCTAssertEqual(started.mode, .active)
        XCTAssertEqual(started.minutes, 0)
        XCTAssertNil(started.endsAt)
        let timer = await host.submit(.changeDuration(minutes: 15))
        XCTAssertEqual(timer.minutes, 15)
        let stopped = await host.submit(.stop)
        XCTAssertEqual(stopped.mode, .normal)
        XCTAssertEqual(r.writes, [true, false])
    }

    private func processHash() throws -> String {
        var process: SecCode?
        let flags = SecCSFlags(rawValue: 0)
        XCTAssertEqual(SecCodeCopySelf(flags, &process), errSecSuccess)
        var info: CFDictionary?
        var copy: SecStaticCode?
        XCTAssertEqual(SecCodeCopyStaticCode(try XCTUnwrap(process), flags, &copy), errSecSuccess)
        let code = try XCTUnwrap(copy)
        let result = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        XCTAssertEqual(result, errSecSuccess)
        let signature = try XCTUnwrap(info as? [String: Any])
        let digest = try XCTUnwrap(signature[kSecCodeInfoUnique as String] as? Data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func request(_ command: Command, via connection: NSXPCConnection) throws -> Snapshot {
        let response = expectation(description: "XPC reply")
        var received: Snapshot?
        let proxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { error in
            XCTFail(error.localizedDescription)
            response.fulfill()
        } as? ServiceProtocol)
        proxy.request(try JSONEncoder().encode(command)) { data in
            received = try? JSONDecoder().decode(Snapshot.self, from: data)
            response.fulfill()
        }
        wait(for: [response], timeout: 3)
        return try XCTUnwrap(received)
    }

    func testFirstStatusOnNewConnectionReadsCurrentPowerState() throws {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine)
        let pin = Voyager.requirement(try processHash())
        let listener = NSXPCListener.anonymous()
        listener.setConnectionCodeSigningRequirement(pin)
        listener.delegate = host
        listener.activate()
        func connect() -> NSXPCConnection {
            let channel = NSXPCConnection(listenerEndpoint: listener.endpoint)
            channel.remoteObjectInterface = NSXPCInterface(with: ServiceProtocol.self)
            channel.setCodeSigningRequirement(pin)
            channel.activate()
            return channel
        }
        let first = connect()
        defer { first.invalidate(); listener.invalidate(); withExtendedLifetime(host) {} }
        var reads = 0
        r.onRead = { reads += 1 }
        XCTAssertEqual(try request(.status, via: first).mode, .normal)

        // A different app changes the setting inside the three-second cache.
        r.disabled = true
        let second = connect()
        defer { second.invalidate() }
        XCTAssertEqual(try request(.status, via: second).mode, .external)
        XCTAssertEqual(try request(.status, via: first).mode, .external)
        XCTAssertEqual(try request(.status, via: second).mode, .external)
        XCTAssertEqual(reads, 2, "Ordinary polls should share the refreshed reading")
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testSignedXPCRoundTripAndBatteryStop() throws {
        let r = Rig()
        r.power = Battery(onBattery: true, percent: 25)
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        let pin = Voyager.requirement(try processHash())
        let listener = NSXPCListener.anonymous()
        listener.setConnectionCodeSigningRequirement(pin)
        listener.delegate = host
        listener.activate()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: ServiceProtocol.self)
        connection.exportedInterface = NSXPCInterface(with: DisplayProtocol.self)
        let displays = TestDisplays()
        connection.exportedObject = displays
        connection.setCodeSigningRequirement(pin)
        connection.activate()
        defer { connection.invalidate(); listener.invalidate(); withExtendedLifetime(host) {} }

        func send(_ command: Command) throws -> Snapshot {
            try request(command, via: connection)
        }

        XCTAssertEqual(try send(.status).mode, .normal)
        XCTAssertEqual(try send(.begin(minutes: 60, threshold: 20, takeOver: false)).mode, .active)
        XCTAssertTrue(r.disabled)
        XCTAssertEqual(try send(.changeDuration(minutes: 30)).minutes, 30)
        let asleep = expectation(description: "Sleep after display check")
        r.onSleep = { asleep.fulfill() }
        _ = try send(.threshold(30))
        wait(for: [asleep], timeout: 3)
        XCTAssertEqual(try send(.status).mode, .normal)
        XCTAssertEqual(r.writes, [true, false])
        XCTAssertEqual(r.sleeps, 1)
        // The same service connection accepts a new session without installation.
        r.power = Battery(onBattery: false, percent: 86)
        XCTAssertNotNil(try send(.changeDuration(minutes: 0)).error)
        XCTAssertFalse(r.disabled)
        XCTAssertEqual(try send(.begin(minutes: 0, threshold: 20, takeOver: false)).mode, .active)
        XCTAssertEqual(try send(.begin(minutes: 15, threshold: 20, takeOver: false)).minutes, 15)
        XCTAssertEqual(try send(.stop).mode, .normal)
        XCTAssertEqual(r.writes, [true, false, true, false])
        XCTAssertEqual(try send(.begin(minutes: 0, threshold: 20, takeOver: false)).mode, .active)
        let restored = expectation(description: "Lost XPC client releases its session")
        r.onRestore = { restored.fulfill() }
        connection.invalidate()
        wait(for: [restored], timeout: 3)
        XCTAssertFalse(r.disabled)
        XCTAssertFalse(r.exists)
    }

    func testUnmatchedClientIsRejectedBeforeCommand() throws {
        let r = Rig()
        let host = ServiceHost(user: getuid(), engine: r.engine, records: [])
        let listener = NSXPCListener.anonymous()
        listener.setConnectionCodeSigningRequirement(Voyager.requirement(String(repeating: "0", count: 40)))
        listener.delegate = host
        listener.activate()
        let channel = NSXPCConnection(listenerEndpoint: listener.endpoint)
        channel.remoteObjectInterface = NSXPCInterface(with: ServiceProtocol.self)
        channel.activate()
        defer { channel.invalidate(); listener.invalidate(); withExtendedLifetime(host) {} }
        let denied = expectation(description: "Rejected")
        let proxy = try XCTUnwrap(channel.remoteObjectProxyWithErrorHandler { _ in
            denied.fulfill()
        } as? ServiceProtocol)
        let begin = Command.begin(minutes: 0, threshold: 20, takeOver: false)
        proxy.request(try JSONEncoder().encode(begin)) { _ in
            XCTFail("Unexpected XPC reply")
            denied.fulfill()
        }
        wait(for: [denied], timeout: 3)
        XCTAssertTrue(r.writes.isEmpty)
    }

    func testLivePMSetReadOnly() throws {
        _ = try MacPower.disabled()
        if let charge = MacPower.battery().percent {
            XCTAssertTrue((0...100).contains(charge))
        }
    }
}

private final class TestDisplays: NSObject, DisplayProtocol {
    func displays(reply: @escaping (Int) -> Void) { reply(0) }
}
