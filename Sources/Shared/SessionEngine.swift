import Foundation

protocol PowerSystem {
    func sleepDisabled() throws -> Bool
    func allowExternalSleep() throws
    func battery() -> Battery
    func lidClosed() -> Bool?
    func sleepNow() throws
}

protocol SessionJournal {
    var exists: Bool { get }
    var isAlive: Bool { get }
    func claim(takeOver: Bool) throws
    func requestRelease() throws
    func restore() throws
    func clear() throws
}

protocol IdleSleepHolding {
    var held: Bool { get }
    func acquire() throws
    func release() throws
}

// The app also compiles Power.swift, but only the engine needs this interface.
extension IdleSleepLease: IdleSleepHolding {}

extension SessionJournal {
    // Passive journals have no independent process to notify.
    func requestRelease() throws {}
}

/// A serial queue owns the engine. The system journal arbitrates across app instances.
final class SessionEngine {
    struct SleepCheck {
        let client: UUID
        let ticket: UUID
        let started: TimeInterval
        let batteryLevel: Int?
    }

    private struct Session {
        let client: UUID
        var minutes: Int
        var deadline: TimeInterval?
        var threshold: Int
    }

    // Both mechanisms share one lock. During the handoff the previous
    // session is no longer installed, but its cutoff still applies.
    private struct EndedDuringSwitch: Error {
        let reason: Snapshot.AutomaticStop
    }

    private enum ReleaseReason {
        case automatic(Snapshot.AutomaticStop)
        case external, disconnected, unfinished

        var message: String {
            switch self {
            case .automatic(let stop): return stop.rawValue
            case .external: return "Запрет снят вне приложения."
            case .disconnected: return "Соединение с сеансом прервано."
            case .unfinished: return "Незавершённый сеанс остановлен."
            }
        }
    }

    private let system: PowerSystem
    private let journal: SessionJournal
    private let idle: IdleSleepHolding
    private var lidBehavior: LidBehavior { idle.held ? .allowSleep : .keepAwake }
    private let clock: () -> TimeInterval
    private var session: Session?
    private var pending: SleepCheck?
    // The service can outlive a window or serve multiple copies of the app.
    // Only the owner should see the result of its session.
    private struct Notice {
        let client: UUID?
        var reason: ReleaseReason
        var sleepWarning: String?
    }
    private var notice: Notice?
    private var problem: String?
    private var retryRelease = false
    private var onlyJournalRemains = false
    private var lastFlagRead: TimeInterval = -.infinity
    private var flag: Bool?
    var activeLidBehavior: LidBehavior? { session == nil ? nil : lidBehavior }
    var deadlinePassed: Bool { session?.deadline.map { $0 <= clock() } == true }
    var nextCheck: TimeInterval? {
        if retryRelease { return 5 }
        guard let session else { return nil }
        guard let deadline = session.deadline else { return 10 }
        return max(0.05, min(10, deadline - clock()))
    }

    init(system: PowerSystem, journal: SessionJournal, idle: IdleSleepHolding = IdleSleepLease(),
         clock: @escaping () -> TimeInterval) {
        self.system = system
        self.journal = journal
        self.idle = idle
        self.clock = clock
        if journal.exists { releaseOrRetry(.unfinished) }
    }

    private func readFlag() throws -> Bool {
        flag = nil
        let value = try system.sleepDisabled()
        flag = value
        if session == nil && !retryRelease {
            if value {
                // A new external block supersedes the last session, even if it
                // disappears again before the display reply arrives.
                pending = nil
                notice = nil
            } else { problem = nil }
        }
        lastFlagRead = clock()
        return value
    }

    // A marker is written before the first change. Never clear it on failed restoration.
    @discardableResult
    private func releaseOrRetry(_ reason: ReleaseReason?) -> Bool {
        // A retry has no Session left. Keep the original reason and recipient
        // until restoration is confirmed, even if a different client polls us.
        var completion = retryRelease ? notice : reason.map { Notice(client: session?.client, reason: $0) }
        pending = nil
        session = nil
        if idle.held {
            // This session has no global setting to restore and must never
            // request sleep, even if the lid happens to be closed at expiry.
            // A newly observed block belongs to another app. Keep that
            // reading for this reply and discard any stale completion text.
            if flag == true {
                notice = nil
            } else {
                flag = nil
                notice = completion
            }
            do {
                try idle.release()
                retryRelease = false
                problem = nil
            } catch {
                // A different app can lift its sleep restriction before the
                // next retry, even within the three-second power cache.
                flag = nil
                retryRelease = true
                problem = error.localizedDescription
            }
            return false
        }
        guard journal.exists else {
            retryRelease = false
            onlyJournalRemains = false
            flag = nil
            if case .automatic = reason { completion?.reason = .disconnected }
            notice = completion
            return false
        }
        do {
            var wasDisabled = false
            if onlyJournalRemains {
                // A manual retry can be faster than the power cache. Observe the
                // current flag after cleanup without touching a new external block.
                flag = nil
            } else {
                do {
                    wasDisabled = try readFlag()
                    // This is the last read before releasing our lease. The
                    // flag or its watch can disappear while pmset is running.
                    // Finish cleanup, but only our own cutoff can request sleep.
                    if case .automatic = reason, let interruptionReason {
                        completion?.reason = interruptionReason
                    }
                } catch {
                    // The lease has its own verified restore loop. Let it start
                    // even when the service cannot read power. Keep retrying
                    // here until both the flag and the journal are confirmed.
                    try journal.requestRelease()
                    throw error
                }
                if wasDisabled {
                    flag = nil
                    try journal.restore()
                    guard try !readFlag() else { throw VoyagerError("macOS не подтвердила восстановление сна.") }
                }
                // If deleting the marker fails, the next attempt must leave any new
                // external power setting alone.
                onlyJournalRemains = true
            }
            try journal.clear()
            onlyJournalRemains = false
            retryRelease = false
            problem = nil
            notice = completion
            if case .automatic = completion?.reason { return wasDisabled }
            return false
        } catch {
            retryRelease = journal.exists
            if !retryRelease {
                onlyJournalRemains = false
                // The command can exit before the verifying power read succeeds.
                // handle() will show the reason only after a confirmed normal state.
                notice = flag == true ? nil : completion
                problem = "Не удалось подтвердить завершение сеанса. Проверьте состояние сна."
                return false
            }
            notice = completion
            problem = onlyJournalRemains
                ? "Не удалось закрыть запись сеанса. Voyager One попробует ещё раз."
                : "macOS пока не подтвердила снятие запрета сна. Voyager One повторит попытку."
            return false
        }
    }

    private func checkStart(_ level: Int, continuing previous: Session? = nil) throws {
        guard Voyager.levels.contains(level) else { throw VoyagerError("Недопустимый порог заряда.") }
        let battery = system.battery()
        if let previous {
            if let end = previous.deadline, end <= clock() { throw EndedDuringSwitch(reason: .timer) }
            if battery.low(at: previous.threshold) { throw EndedDuringSwitch(reason: .battery) }
        }
        if let message = battery.startProblem(at: level) { throw VoyagerError(message) }
    }

    private func begin(client: UUID, minutes: Int, level: Int, takeOver: Bool,
                       lid: LidBehavior, continuing previous: Session? = nil) throws {
        guard Voyager.presets.contains(minutes) else { throw VoyagerError("Недопустимая длительность.") }
        guard session == nil || lid == lidBehavior else {
            throw VoyagerError("Режим сна изменился. Проверьте выбор в главном окне.")
        }
        try checkStart(level, continuing: previous)
        let alreadyDisabled = try readFlag()
        if session != nil && alreadyDisabled != (lid == .keepAwake) {
            releaseOrRetry(.external)
            throw VoyagerError("Состояние изменилось. Повторите действие.")
        }
        let starting = session == nil
        if starting {
            guard takeOver == alreadyDisabled else {
                throw VoyagerError(alreadyDisabled ? "Запрет уже установлен. Подтвердите передачу управления." :
                    "Запрет уже снят. Проверьте состояние и повторите действие.")
            }
            // Power can change while reading the sleep setting. Once claimed,
            // even a failed takeover would release the previous owner's block.
            try checkStart(level, continuing: previous)
        }
        do {
            if starting {
                if lid == .allowSleep {
                    try idle.acquire()
                } else {
                    try journal.claim(takeOver: takeOver)
                }
                guard try readFlag() == (lid == .keepAwake), idle.held || journal.isAlive else {
                    throw VoyagerError("macOS не подтвердила включение режима.")
                }
            }
            // Even the last power read can outlive a change of power source.
            // On a rejected restart keep the previous deadline and its protection.
            try checkStart(level, continuing: previous)
        } catch {
            if starting && (idle.held || journal.exists) { releaseOrRetry(nil) }
            throw error
        }
        // Verification may outlast the timer. Leave an expired session intact
        // for the host's automatic release instead of overwriting its deadline.
        let now = clock()
        if let deadline = session?.deadline, deadline <= now {
            throw VoyagerError("Сеанс уже завершён.")
        }
        pending = nil
        notice = nil
        problem = nil
        session = previous ?? Session(client: client, minutes: minutes,
                                     deadline: minutes == 0 ? nil : now + Double(minutes * 60),
                                     threshold: level)
    }

    private func changeLidBehavior(_ target: LidBehavior) throws {
        guard let running = session, !deadlinePassed else { throw VoyagerError("Сеанс уже завершён.") }
        guard target != lidBehavior else { return }
        _ = try readFlag()
        if let interruptionReason {
            releaseOrRetry(interruptionReason)
            throw VoyagerError("Состояние изменилось. Проверьте режим сна.")
        }
        try checkStart(running.threshold)
        guard !deadlinePassed else { throw VoyagerError("Таймер завершён.") }
        // Both mechanisms require the same exclusive lock. Drop the old one
        // first and recheck the system before claiming the new one. Never take
        // over another app's setting or extend the original deadline.
        releaseOrRetry(nil)
        guard !retryRelease, problem == nil else {
            throw VoyagerError(problem ?? "Завершение сеанса не подтверждено.")
        }
        do {
            try begin(client: running.client, minutes: running.minutes, level: running.threshold,
                      takeOver: false, lid: target, continuing: running)
        } catch let stop as EndedDuringSwitch {
            // begin has rolled back the unconfirmed mechanism. Never use it
            // to request sleep, even if the lid closed while we were waiting.
            notice = Notice(client: running.client, reason: .automatic(stop.reason))
            throw VoyagerError(stop.reason.rawValue)
        }
    }

    func handle(_ command: Command, client: UUID) -> Snapshot {
        var failure: String?
        do {
            if command != .status {
                if retryRelease && command != .stop {
                    throw VoyagerError(problem ?? "Восстановление сна не завершено.")
                }
                if let session, session.client != client {
                    throw VoyagerError("Режимом управляет другой экземпляр Voyager One.")
                }
            }
            switch command {
            case .status: break
            case .begin(let minutes, let threshold, let takeOver):
                try begin(client: client, minutes: minutes, level: threshold, takeOver: takeOver, lid: .keepAwake)
            case .beginOpenLid(let minutes, let threshold):
                try begin(client: client, minutes: minutes, level: threshold, takeOver: false, lid: .allowSleep)
            case .changeLidBehavior(let target):
                try changeLidBehavior(target)
            case .changeDuration(let minutes):
                guard let session, !deadlinePassed else { throw VoyagerError("Сеанс уже завершён.") }
                try begin(client: client, minutes: minutes, level: session.threshold, takeOver: false, lid: lidBehavior)
            case .threshold(let level, let preventImmediateStop):
                guard Voyager.levels.contains(level) else { throw VoyagerError("Недопустимый порог заряда.") }
                guard let current = session?.threshold else { throw VoyagerError("Нет активного сеанса.") }
                // A power notification can still be queued. Keep the confirmed
                // cutoff for the host's automatic stop if it has already fired.
                let battery = system.battery()
                guard !battery.low(at: current) else {
                    throw VoyagerError("Заряд достиг действующего порога защиты \(current)%.")
                }
                if preventImmediateStop == true, let reason = battery.unexpectedStop(at: level) {
                    throw VoyagerError(reason)
                }
                // Only a cutoff verified before expiry belongs to this session.
                guard !deadlinePassed else { throw VoyagerError("Сеанс уже завершён.") }
                session?.threshold = level
                // Verify the live setting before acknowledging this edit. The
                // cached flag may predate another app taking or releasing control.
                flag = nil
            case .stop:
                if pending?.client == client { pending = nil }
                if session != nil || retryRelease { releaseOrRetry(nil) }
            case .allowExternalSleep:
                guard session == nil else { throw VoyagerError("Остановите текущий сеанс.") }
                if try readFlag() {
                    flag = nil
                    try system.allowExternalSleep()
                    guard try !readFlag() else { throw VoyagerError("macOS не подтвердила восстановление сна.") }
                }
                if pending?.client == client { pending = nil }
                if notice?.client == client { notice = nil }
            }
        } catch { failure = error.localizedDescription }

        if !retryRelease, flag == nil || failure != nil || clock() - lastFlagRead >= 3 {
            do { _ = try readFlag() }
            catch { failure = failure ?? error.localizedDescription }
        }
        // A power read can outlive the process that owns the session. Never
        // acknowledge a restart or save a new threshold for a lost session.
        if session != nil, let interruption = interruptionReason {
            // Losing an idle assertion to a new external block is the
            // opposite of another app removing our global sleep restriction.
            let reason = idle.held ? "Состояние изменилось. Проверьте режим сна." : interruption.message
            releaseOrRetry(interruption)
            switch command {
            case .begin, .beginOpenLid, .changeLidBehavior, .changeDuration, .threshold:
                failure = failure ?? reason
            default: break
            }
        }

        let battery = system.battery()
        var snapshot = Snapshot(battery: battery, error: failure ?? problem)
        // The lock still belongs to this process until the journal is released.
        // A system-wide flag alone cannot distinguish us from a second instance.
        if retryRelease {
            snapshot.mode = .recovering
            snapshot.error = problem ?? failure
        } else if let session {
            snapshot.mode = session.client == client ? .active : .otherClient
            snapshot.minutes = session.minutes
            snapshot.lidBehavior = lidBehavior
            snapshot.threshold = session.threshold
            snapshot.endsAt = session.deadline.map { Date().addingTimeInterval(max(0, $0 - clock())) }
            snapshot.message = battery.protectionIssue
        } else if let flag {
            snapshot.mode = flag ? .external : .normal
            if !flag, let notice, notice.client == nil || notice.client == client {
                snapshot.message = notice.reason.message
                snapshot.sleepWarning = notice.sleepWarning
            }
        }
        return snapshot
    }

    // A reply takes a battery sample of its own. Verify that sample before
    // publishing a timer, even when the previous check just succeeded.
    func confirmReply(_ reply: inout Snapshot, client: UUID, switchingLid: Bool) -> SleepCheck? {
        guard let running = session else { return nil }
        if !deadlinePassed && reply.battery.low(at: running.threshold) {
            reply.battery = system.battery()
            reply.message = reply.battery.protectionIssue
        }
        let check = endIfNeeded(running, low: reply.battery.low(at: running.threshold),
                                allowSleepRequest: !switchingLid)
        // Only a release needs a new snapshot. Never replace a verified live
        // reading with another unchecked one.
        if session == nil { reply = handle(.status, client: client) }
        return check
    }

    func connected() {
        // A new window may be the first to observe a change made outside
        // Voyager One. Do not serve a reading from before this connection.
        lastFlagRead = -.infinity
    }

    func disconnected(_ client: UUID) {
        if pending?.client == client { pending = nil }
        if session?.client == client { releaseOrRetry(nil) }
        if notice?.client == client { notice = nil }
        if session == nil { lastFlagRead = -.infinity }
    }

    private var interruptionReason: ReleaseReason? {
        if idle.held { return flag == true ? .external : nil }
        if !journal.isAlive { return .disconnected }
        return flag == false ? .external : nil
    }

    /// A deadline and low charge arriving together produce one release and at most one sleep.
    func check() -> SleepCheck? {
        if retryRelease { releaseOrRetry(nil); return nil }
        guard let running = session else {
            // A status poll can arrive while we wait for the display reply.
            // Even a short-lived external block must cancel the pending sleep.
            if pending != nil { lastFlagRead = -.infinity }
            return nil
        }
        if let interruptionReason { releaseOrRetry(interruptionReason); return nil }
        var low = system.battery().low(at: running.threshold)
        if !low && !deadlinePassed && clock() - lastFlagRead >= 10 {
            _ = try? readFlag()
            if let interruptionReason { releaseOrRetry(interruptionReason); return nil }
            low = system.battery().low(at: running.threshold)
        }
        if low && !deadlinePassed { low = system.battery().low(at: running.threshold) }
        return endIfNeeded(running, low: low, allowSleepRequest: true)
    }

    private func endIfNeeded(_ running: Session, low: Bool, allowSleepRequest: Bool) -> SleepCheck? {
        // The last battery sample can outlast the watch or the timer.
        if let interruptionReason { releaseOrRetry(interruptionReason); return nil }
        let expired = deadlinePassed
        guard expired || low else { return nil }
        // An unconfirmed lid policy may release its lease, but cannot request sleep.
        guard releaseOrRetry(.automatic(expired ? .timer : .battery)),
              allowSleepRequest, system.lidClosed() == true else { return nil }
        let check = SleepCheck(client: running.client, ticket: UUID(), started: clock(),
                               batteryLevel: expired ? nil : running.threshold)
        pending = check
        return check
    }

    func complete(_ check: SleepCheck, noExternalDisplay: Bool?) {
        guard pending?.ticket == check.ticket, session == nil else { return }
        pending = nil
        let unverified = "Не удалось проверить дисплеи. Переход в сон не запрошен."
        guard noExternalDisplay == true, clock() - check.started <= 2 else {
            if noExternalDisplay != false { notice?.sleepWarning = unverified }
            return
        }
        do {
            guard try !readFlag() else { return }
        } catch {
            notice?.sleepWarning = "Не удалось повторно проверить режим сна. Переход в сон не запрошен."
            return
        }
        if let level = check.batteryLevel, !system.battery().low(at: level) { return }
        // Opening the lid while pmset or the battery query is in flight
        // cancels the request. An unknown lid state is never permission to sleep.
        guard system.lidClosed() == true else { return }
        // The power reads can outlast the display confirmation.
        guard clock() - check.started <= 2 else {
            notice?.sleepWarning = unverified
            return
        }
        do { try system.sleepNow() }
        catch { notice?.sleepWarning = error.localizedDescription }
    }
}
