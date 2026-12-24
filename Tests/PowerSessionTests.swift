import XCTest
#if SWIFT_PACKAGE
@testable import VoyagerCore
#endif

/// Run the production shell program as this user, replacing only pmset and its journal.
/// The tests never invoke the administrator dialog or write a system setting.
final class PowerSessionTests: XCTestCase {
    private var directory: URL!
    private var record: URL { directory.appendingPathComponent("session") }
    private var flag: URL { directory.appendingPathComponent("flag") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try write("0")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func write(_ value: String) throws {
        try value.write(to: flag, atomically: true, encoding: .utf8)
    }

    private func read() throws -> String { try String(contentsOf: flag, encoding: .utf8) }

    private func session(failWrite: Bool = false, failRead: Bool = false) -> PowerLease {
        PowerLease(record: record) { [self] script in
            let stub = """
            flag='\(flag.path)'
            power_test() {
              if [ "$1" = "-g" ]; then
                printf 'System-wide power settings:\\n SleepDisabled %s\\nCurrently in use:\\n sleep 0\\n' "$(/bin/cat "$flag")"
                return \(failRead ? 1 : 0)
              else
                \(failWrite ? "return 1" : "printf '%s' \"$3\" > \"$flag\"")
              fi
            }
            """
            let local = script.replacingOccurrences(of: PowerAuthorization.record.path, with: record.path)
                .replacingOccurrences(of: "/usr/bin/pmset", with: "power_test")
            XCTAssertFalse(local.contains("/private/var/db/"))
            XCTAssertFalse(local.contains("launchctl"))
            return ("/bin/sh", ["-c", stub + "\n" + local])
        }
    }

    func testActivationOwnsVerifiedFlagAndRestoresOnClose() throws {
        let lease = session()
        try lease.start(takeOver: false)
        defer { try? lease.finish() }
        XCTAssertEqual(try read(), "1")
        XCTAssertEqual(PowerLease.status(at: record), .running)
        XCTAssertThrowsError(try session().start(takeOver: true))
        XCTAssertThrowsError(try session().allowExternalSleep())
        XCTAssertEqual(try read(), "1")
        try lease.finish()
        XCTAssertEqual(try read(), "0")
        XCTAssertEqual(PowerLease.status(at: record), .idle)
    }

    func testLeaseRestoresIndependentlyWhenTheServiceCannotReadPower() throws {
        final class Observer: PowerSystem {
            var readFlag: () throws -> Bool = { false }
            func sleepDisabled() throws -> Bool { try readFlag() }
            func battery() -> Battery { Battery(onBattery: false, percent: 64) }
            func allowExternalSleep() { XCTFail("No external release requested") }
            func lidClosed() -> Bool? { true }
            func sleepNow() { XCTFail("Never request sleep after an unverified stop") }
        }

        let power = Observer()
        let lease = session()
        defer { try? lease.finish() }
        let client = UUID()
        let engine = SessionEngine(system: power, journal: lease, clock: Monotonic.now)
        power.readFlag = { [self] in try read() == "1" }
        let start = Command.begin(minutes: 15, threshold: 20, takeOver: false)
        XCTAssertEqual(engine.handle(start, client: client).mode, .active)
        power.readFlag = { throw VoyagerError("Ошибка чтения") }
        XCTAssertEqual(engine.handle(.stop, client: client).mode, .recovering)
        let limit = Monotonic.now() + 3
        while PowerLease.status(at: record) == .running && Monotonic.now() < limit {
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertEqual(try read(), "0")
        XCTAssertEqual(PowerLease.status(at: record), .idle)
        XCTAssertNil(engine.check())
        XCTAssertEqual(engine.handle(.status, client: client).mode, .recovering)
        power.readFlag = { [self] in try read() == "1" }
        XCTAssertNil(engine.check())
        XCTAssertFalse(lease.hasCommand)
        XCTAssertEqual(engine.handle(.status, client: client).mode, .normal)
    }

    func testConsentCannotBeReusedAfterExternalChange() throws {
        let lease = session()
        XCTAssertThrowsError(try lease.start(takeOver: true))
        try write("1")
        XCTAssertThrowsError(try lease.start(takeOver: false))
        XCTAssertEqual(try read(), "1")
        try lease.start(takeOver: true)
        try lease.finish()
        XCTAssertEqual(try read(), "0")
    }

    func testFailedWritesAreNotReportedAsRunning() throws {
        XCTAssertThrowsError(try session(failWrite: true).start(takeOver: false))
        XCTAssertEqual(try read(), "0")
        XCTAssertEqual(PowerLease.status(at: record), .idle)
    }

    func testFailedReadWithPartialOutputNeverChangesPower() throws {
        try write("1")
        let lease = session(failRead: true)
        XCTAssertThrowsError(try lease.allowExternalSleep())
        XCTAssertEqual(try read(), "1")
        XCTAssertEqual(PowerLease.status(at: record), .idle)
    }

    func testTimeoutCoversInheritedPipeAndClosedOutput() throws {
        for program in [
            "trap '' TERM; /bin/sleep 2; printf late",
            "exec 1>&- 2>&-; trap '' TERM; /bin/sleep 2"
        ] {
            let start = Monotonic.now()
            XCTAssertThrowsError(try Tool.run("/bin/sh", ["-c", program], timeout: 0.2))
            XCTAssertLessThan(Monotonic.now() - start, 1.5)
        }
    }

    func testToolKeepsBothStreamsWhenOutputFillsPipe() throws {
        let script = "/usr/bin/awk 'BEGIN { for (i=0;i<200000;i++) printf \"a\" }'; echo end >&2; exit 42"
        let result = try Tool.run("/bin/sh", ["-c", script])
        XCTAssertEqual(result.status, 42)
        XCTAssertEqual(result.output.utf8.count, 200004)
        XCTAssertTrue(result.output.hasSuffix("end\n"))
    }

    func testFailedCommandDoesNotWaitForInheritedDiagnosticPipe() {
        let lease = PowerLease(record: record) { _ in
            ("/bin/sh", ["-c", "/bin/sleep 2 & echo VO_WRITE >&2; exit 1"])
        }
        let start = Monotonic.now()
        XCTAssertThrowsError(try lease.start(takeOver: false)) { error in
            XCTAssertEqual(error.localizedDescription, PowerAuthorization.error("VO_WRITE").localizedDescription)
        }
        XCTAssertLessThan(Monotonic.now() - start, 1.5)
        XCTAssertFalse(lease.hasCommand)
    }

    func testTruncatedSettingsCannotBeUsedAsProofOfRestoration() throws {
        try "unfinished".write(to: record, atomically: true, encoding: .utf8)
        let lease = PowerLease(record: record) { [self] program in
            let script = program.replacingOccurrences(of: PowerAuthorization.record.path, with: record.path)
                .replacingOccurrences(of: "/usr/bin/pmset", with: "power_test")
            let stub = "power_test() { printf 'System-wide power settings:\\nCurrently in use:\\n sleep\\n'; }"
            return ("/bin/sh", ["-c", stub + "\n" + script])
        }
        XCTAssertThrowsError(try lease.allowExternalSleep())
        XCTAssertEqual(PowerLease.status(at: record), .interrupted)
    }

    func testLossOfLifetimePipeRestoresSleep() throws {
        var lease: PowerLease? = session()
        try lease?.start(takeOver: false)
        XCTAssertEqual(try read(), "1")
        lease = nil
        let end = Date().addingTimeInterval(5)
        while PowerLease.status(at: record) == .running && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(try read(), "0")
        XCTAssertEqual(PowerLease.status(at: record), .idle)
    }

    func testOrphanedClaimNeedsExplicitRecovery() throws {
        try write("1")
        try "interrupted".write(to: record, atomically: true, encoding: .utf8)
        XCTAssertEqual(PowerLease.status(at: record), .interrupted)
        XCTAssertEqual(try read(), "1")
        try session().allowExternalSleep()
        XCTAssertEqual(try read(), "0")
        XCTAssertEqual(PowerLease.status(at: record), .idle)
    }

    func testInterruptedClaimChangesTheMeaningOfAnExternalSetting() throws {
        var current = Snapshot(mode: .external)
        SessionRecord.annotate(&current, at: record)
        XCTAssertFalse(current.interruptedSession)
        try "interrupted".write(to: record, atomically: true, encoding: .utf8)
        var interrupted = Snapshot(mode: .external)
        SessionRecord.annotate(&interrupted, at: record)
        XCTAssertTrue(interrupted.interruptedSession)
        XCTAssertFalse(current.sameSleepContext(as: interrupted))
        XCTAssertFalse(interrupted.sameSleepContext(as: current))
        XCTAssertFalse(Snapshot(mode: .normal, message: "Таймер завершён.").interruptedSession)
    }

    func testSleepConfirmationTracksModeIndependentlyOfBatteryReadings() {
        let current = Snapshot(mode: .external, battery: Battery(onBattery: false, percent: 42))
        var next = Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 41))
        XCTAssertTrue(current.sameSleepContext(as: next))
        for mode in [Mode.normal, .otherClient, .active, .recovering, .unknown] {
            next.mode = mode
            XCTAssertFalse(current.sameSleepContext(as: next))
        }
    }

    func testUnreadableJournalIsNotEvidenceOfInterruptedOrIdleSession() throws {
        try FileManager.default.createSymbolicLink(at: record, withDestinationURL: flag)
        let status = PowerLease.status(at: record)
        XCTAssertNotEqual(status, .idle)
        XCTAssertNotEqual(status, .interrupted)
        XCTAssertNotEqual(status, .running)
        XCTAssertEqual(status, .unavailable)
        var state = Snapshot(mode: .external)
        SessionRecord.annotate(&state, at: record)
        XCTAssertEqual(state.mode, .unknown)
        XCTAssertNotNil(state.error)
        XCTAssertEqual(try read(), "0")
    }

    func testFirstOpenLidSessionWithoutAServiceOrRootJournal() throws {
        let lock = directory.appendingPathComponent("user.lock")
        let first = IdleSleepLease(record: record, userLock: lock)
        let other = IdleSleepLease(record: record, userLock: lock)
        try first.acquire()
        defer { try? first.release() }
        XCTAssertTrue(first.held)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
        XCTAssertEqual(SessionRecord.status(at: lock), .running)
        XCTAssertThrowsError(try other.acquire())
        var prompted = false
        let full = PowerLease(record: record, userLock: lock) { _ in
            prompted = true
            return ("/usr/bin/false", [])
        }
        XCTAssertThrowsError(try full.start(takeOver: false))
        XCTAssertThrowsError(try full.allowExternalSleep())
        XCTAssertFalse(prompted)
        try first.release()
        try other.acquire()
        try other.release()
        XCTAssertEqual(SessionRecord.status(at: lock), .idle)
        XCTAssertEqual(try read(), "0")
    }

    func testLocalSessionDoesNotIgnoreAnExistingSystemLock() throws {
        let lock = directory.appendingPathComponent("user.lock")
        try Data().write(to: record)
        let legacy = IdleSleepLease(record: record)
        try legacy.acquire()
        defer { try? legacy.release() }
        XCTAssertThrowsError(try IdleSleepLease(record: record, userLock: lock).acquire())
        XCTAssertEqual(SessionRecord.status(at: lock), .idle)
    }

    func testDirectAuthorizationUsesSystemDialogAndNoDaemon() throws {
        for program in [PowerAuthorization.session(pid: getpid(), token: UUID(), takeOver: false),
                        PowerAuthorization.release] {
            let (path, args) = PowerAuthorization.interactive(program)
            XCTAssertEqual(path, "/usr/bin/osascript")
            XCTAssertEqual(args.first, "-e")
            XCTAssertTrue(args[1].contains("with administrator privileges"))
            XCTAssertEqual(args[2], program)
            XCTAssertFalse(program.contains("launchctl"))
            XCTAssertFalse(program.contains("PrivilegedHelperTools"))
            XCTAssertEqual(try Tool.run("/bin/sh", ["-n", "-c", program]).status, 0)
        }
    }

    func testOpenLidCannotBypassTheInstallerOrAnotherSessionLock() throws {
        let hold = IdleSleepLease(record: record)
        XCTAssertThrowsError(try hold.acquire())
        try Data().write(to: record)
        let file = try FileHandle(forUpdating: record)
        defer { try? file.close() }
        XCTAssertEqual(flock(file.fileDescriptor, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try hold.acquire())
        XCTAssertFalse(hold.held)
        var local = Snapshot(mode: .normal)
        SessionRecord.annotate(&local, at: record)
        XCTAssertEqual(local.mode, .otherClient)
        XCTAssertEqual(flock(file.fileDescriptor, LOCK_UN), 0)
        XCTAssertEqual(SessionRecord.status(at: record), .idle)
        XCTAssertTrue(try Data(contentsOf: record).isEmpty)
    }

    func testBusyJournalDoesNotImplyGlobalSleepIsDisabledOrRevealAnOldCompletion() throws {
        try Data().write(to: record)
        let file = try FileHandle(forUpdating: record)
        defer { try? file.close() }
        XCTAssertEqual(flock(file.fileDescriptor, LOCK_EX | LOCK_NB), 0)
        var local = Snapshot(mode: .normal, message: Snapshot.AutomaticStop.timer.rawValue,
                             sleepWarning: "Старое предупреждение")
        SessionRecord.annotate(&local, at: record)
        let status = SessionPresentation(state: local)
        XCTAssertEqual(local.mode, .otherClient)
        XCTAssertNil(local.message)
        XCTAssertNil(local.sleepWarning)
        XCTAssertFalse(status.headline.contains("Сон отключён"))
        XCTAssertFalse(status.canControl)
        XCTAssertNil(status.selectedMinutes)
        var external = Snapshot(mode: .external)
        SessionRecord.annotate(&external, at: record)
        XCTAssertEqual(external.mode, .otherClient)
        XCTAssertEqual(SessionPresentation(state: external).headline, "Сон отключён")
    }

    func testStartupTimeoutRetainsCommandUntilRollbackExits() {
        let lease = PowerLease(record: record) { _ in
            ("/bin/sh", ["-c", "trap '' TERM; /bin/sleep 1"])
        }
        XCTAssertThrowsError(try lease.start(takeOver: false, timeout: 0.3))
        XCTAssertTrue(lease.hasCommand)
        XCTAssertThrowsError(try lease.start(takeOver: false, timeout: 0.1))
        let limit = Monotonic.now() + 3
        while lease.hasCommand && Monotonic.now() < limit {
            try? lease.finish()
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertFalse(lease.hasCommand)
    }

    func testAuthorizationCancellationDoesNotChangeSleep() throws {
        let lease = PowerLease(record: record) { _ in
            ("/bin/sh", ["-c", "echo 'cancelled (-128)' >&2; exit 1"])
        }
        XCTAssertThrowsError(try lease.start(takeOver: false)) {
            XCTAssertTrue($0.localizedDescription.contains("отмен"))
        }
        XCTAssertEqual(try read(), "0")
    }

    func testLegacyRemovalInTemporaryDirectory() throws {
        // Run only as the current user. Redirect every service path into a
        // private fixture before parsing the shell program. No system jobs.
        let root = directory.path
        let binary = directory.appendingPathComponent("bin")
        let plist = directory.appendingPathComponent("job.plist")
        func run(_ script: String, fail: Bool = false) throws -> ProcessResult {
            let local = script
                .replacingOccurrences(of: Voyager.executable, with: binary.path)
                .replacingOccurrences(of: Voyager.plist, with: plist.path)
                .replacingOccurrences(of: Voyager.legacyJournal, with: root + "/old-session")
                .replacingOccurrences(of: SessionRecord.url.path, with: record.path)
                .replacingOccurrences(of: "/Library/PrivilegedHelperTools", with: root)
                .replacingOccurrences(of: "/Library/LaunchDaemons", with: root)
                .replacingOccurrences(of: "/bin/launchctl", with: "mock_launch")
                .replacingOccurrences(of: "/usr/bin/stat -f %u", with: "mock_owner")
                .replacingOccurrences(of: "/usr/bin/plutil -extract ProgramArguments.0 raw -o -", with: "mock_path")
            let blocked = ["/Library/", "/private/var/db/", "/bin/launchctl", "osascript", "/usr/bin/pmset"]
            guard !blocked.contains(where: local.contains) else {
                throw VoyagerError("Unexpected system path in installer fixture.")
            }
            let stubs = """
            mock_owner() { echo 0; }
            mock_path() { echo "$bin"; }
            mock_launch() {
              if [ "$1" = bootout ] && [ "\(fail ? "yes" : "no")" = yes ]; then
                return 32
              fi
              return 0
            }
            """
            return try Tool.run("/bin/sh", ["-c", stubs + "\n" + local])
        }
        try "old".write(to: binary, atomically: true, encoding: .utf8)
        let job: [String: Any] = ["Label": Voyager.service, "ProgramArguments": [binary.path, String(getuid())]]
        let original = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
        try original.write(to: plist)
        let removal = ServiceSetup.uninstallScript(uid: getuid())
        XCTAssertNotEqual(try run(removal, fail: true).status, 0)
        XCTAssertEqual(try String(contentsOf: binary, encoding: .utf8), "old")
        XCTAssertEqual(try Data(contentsOf: plist), original)
        let active = session()
        try active.start(takeOver: false)
        defer { try? active.finish() }
        XCTAssertTrue(try run(removal).output.contains("VO_SESSION"))
        XCTAssertEqual(try read(), "1")
        try active.finish()
        XCTAssertTrue(try run(ServiceSetup.uninstallScript(uid: getuid() + 1)).output.contains("VO_OTHER_USER"))
        XCTAssertEqual(try run(removal).status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: binary.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path))
    }
}
