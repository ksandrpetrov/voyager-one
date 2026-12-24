import Foundation
import CoreGraphics
import AppKit

final class DisplayObserver: NSObject, DisplayProtocol {
    private var changedAt = Monotonic.now()
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            self?.changedAt = Monotonic.now()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    static func externalDisplay() -> Int {
        // Online displays include sleeping and mirrored displays, unlike NSScreen.screens.
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGSessionCopyCurrentDictionary() != nil,
              CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success,
              count < ids.count else { return -1 }
        for display in ids.prefix(Int(count)) {
            guard display != kCGNullDirectDisplay, CGDisplayIsOnline(display) != 0 else { return -1 }
            if CGDisplayIsBuiltin(display) == 0 { return 1 }
        }
        return 0
    }

    func displays(reply: @escaping (Int) -> Void) {
        DispatchQueue.main.async {
            guard Monotonic.now() - self.changedAt > 1 else { reply(-1); return }
            let first = Self.externalDisplay()
            guard first == 0 else { reply(first); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard Monotonic.now() - self.changedAt > 1 else { reply(-1); return }
                reply(Self.externalDisplay())
            }
        }
    }
}

private final class LocalPower: PowerSystem {
    let lease = PowerLease(userLock: SessionRecord.userLock, authorizationTimeout: 180,
                           invocation: PowerAuthorization.interactive)
    func sleepDisabled() throws -> Bool { try MacPower.disabled() }
    func battery() -> Battery { MacPower.battery() }
    func lidClosed() -> Bool? { MacPower.lidClosed() }

    func allowExternalSleep() throws { try lease.allowExternalSleep() }

    func sleepNow() throws {
        let result: ProcessResult
        do { result = try Tool.run("/usr/bin/pmset", ["sleepnow"]) }
        catch { throw VoyagerError("Не удалось подтвердить запрос на переход в сон.") }
        guard result.status == 0 else { throw VoyagerError("macOS отклонила запрос на переход в сон.") }
    }
}

@MainActor
final class SessionController {
    private let host: ServiceHost
    private var activity: NSObjectProtocol?

    init() {
        let power = LocalPower()
        let engine = SessionEngine(system: power, journal: power.lease,
                                   idle: IdleSleepLease(userLock: SessionRecord.userLock), clock: Monotonic.now)
        host = ServiceHost(user: 0, engine: engine, displays: DisplayObserver(),
                           queue: DispatchQueue(label: "com.voyagerone.mac.session", qos: .userInitiated),
                           records: [SessionRecord.url, SessionRecord.userLock])
    }

    func close() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    func request(_ command: Command) async -> Snapshot {
        let state = await host.submit(command)
        if state.needsStopBeforeQuit {
            if activity == nil {
                // Keep timer and battery checks responsive with the window closed.
                activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                  reason: "Voyager One session")
            }
        } else {
            close()
        }
        return state
    }
}
