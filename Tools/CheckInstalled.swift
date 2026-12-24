// Explicit, opt-in smoke test against the installed app, never linked into it.
// Compile with Sources/Shared/*.swift. See docs/development.md for prerequisites.
import AppKit
import ApplicationServices

private struct CheckFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@main
enum CheckInstalled {
    static func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func controls(_ app: AXUIElement) -> [AXUIElement] {
        // AX can return references to ancestors, especially with the lid closed.
        var pending = attribute(app, "AXWindows") as? [AXUIElement] ?? []
        var items = [AXUIElement]()
        while let item = pending.popLast(), items.count < 128 {
            if CFEqual(item, app) || items.contains(where: { CFEqual(item, $0) }) { continue }
            items.append(item)
            guard let role = attribute(item, "AXRole") as? String,
                  ["AXWindow", "AXGroup", "AXScrollArea"].contains(role) else { continue }
            let children = attribute(item, "AXChildren") as? [AXUIElement] ?? []
            pending.append(contentsOf: children.prefix(128))
        }
        return items
    }

    static func element(_ app: AXUIElement, role: String, labels: [String]) -> AXUIElement? {
        controls(app).first {
            attribute($0, "AXRole") as? String == role &&
            labels.contains(attribute($0, "AXDescription") as? String ?? "") &&
            (attribute($0, "AXEnabled") as? NSNumber)?.boolValue == true
        }
    }

    static func toggle(_ app: AXUIElement, on: Bool) -> AXUIElement? {
        guard let item = element(app, role: "AXCheckBox", labels: ["Не засыпать", "Keep Awake"]),
              (attribute(item, "AXValue") as? NSNumber)?.boolValue == on else { return nil }
        return item
    }

    static func click(_ item: AXUIElement) throws {
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        guard result == .success else { throw CheckFailure("AXPress failed: \(result.rawValue)") }
    }

    static func wait(_ seconds: TimeInterval, for condition: () -> Bool) -> Bool {
        let limit = Monotonic.now() + seconds
        repeat {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.15)
        } while Monotonic.now() < limit
        return false
    }

    static func verify(_ expected: Bool, _ label: String) throws {
        let result = try Tool.run("/usr/bin/pmset", ["-g"])
        guard result.status == 0, try PMSettings.parse(result.output) == expected else {
            throw CheckFailure("\(label) — unexpected pmset result\n\(result.output)")
        }
        let line = result.output.split(whereSeparator: \.isNewline).first { $0.contains("SleepDisabled") }
        print("\(Date()) \(label) — \(line ?? "SleepDisabled absent")")
        fflush(stdout)
    }

    static func idleAssertion() throws -> Bool {
        let result = try Tool.run("/usr/bin/pmset", ["-g", "assertions"])
        guard result.status == 0 else { throw CheckFailure("Could not read assertions.") }
        return result.output.split(whereSeparator: \.isNewline).contains {
            $0.contains("PreventUserIdleSystemSleep") && $0.contains(IdleSleepLease.name)
        }
    }

    static func verifyRunning(_ label: String) throws -> Bool {
        let full = try MacPower.disabled()
        let idle = try idleAssertion()
        guard SessionRecord.status() == .running, full != idle else {
            throw CheckFailure("\(label) — expected one sleep mechanism and the session lock.")
        }
        try verify(full, label + (full ? " (both lid positions)" : " (open lid only)"))
        return full
    }

    static func run() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let mode = arguments.first
        guard arguments.count <= 1 || (arguments.count == 2 && mode == "--observe") else {
            throw CheckFailure("Expected --observe [app-path], --live or --live-crash.")
        }
        // Only a read-only check can target an unpacked release candidate.
        let expected = URL(fileURLWithPath: arguments.count == 2 ? arguments[1] : "/Applications/Voyager One.app")
            .standardizedFileURL.resolvingSymlinksInPath()
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.voyagerone.mac")
        guard apps.count == 1, let running = apps.first,
              let bundle = running.bundleURL,
              bundle.standardizedFileURL.resolvingSymlinksInPath().path == expected.path else {
            throw CheckFailure("Open only \(expected.path) and show its main window.")
        }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        print("Testing \(bundle.path), PID \(running.processIdentifier)")
        if mode == nil || mode == "--observe" {
            let current = try MacPower.disabled()
            let status = SessionRecord.status()
            try verify(current, "Session \(status)")
            print("Lid closed: \(String(describing: MacPower.lidClosed())), on battery: \(String(describing: MacPower.battery().onBattery))")
            let running = status == .running
            if running {
                _ = try verifyRunning("Session")
            } else if status != .idle || current {
                throw CheckFailure("The power setting and the Voyager One session do not match. Check for an external setting.")
            }
            guard AXIsProcessTrusted(), controls(app).contains(where: { attribute($0, "AXRole") as? String == "AXWindow" }) else {
                print("SKIP — accessibility window unavailable. Only the system setting and session lock were checked.")
                return
            }
            guard wait(5, for: { toggle(app, on: running) != nil }) else {
                throw CheckFailure("No matching enabled switch. Show the main window and check its state.")
            }
            try verify(current, "AX switch \(running ? "on" : "off")")
            return
        }
        guard mode == "--live" || mode == "--live-crash" else {
            throw CheckFailure("Expected --observe, --live or --live-crash.")
        }
        guard AXIsProcessTrusted() else { throw CheckFailure("Accessibility permission required.") }
        guard MacPower.lidClosed() == false, MacPower.battery().onBattery == false else {
            throw CheckFailure("Live check requires AC power and an open lid.")
        }
        guard FileManager.default.isExecutableFile(atPath: Voyager.executable),
              let data = try? Data(contentsOf: URL(fileURLWithPath: Voyager.plist)),
              let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = job["ProgramArguments"] as? [String],
              arguments.count == 3, arguments[0] == Voyager.executable, arguments[1] == String(getuid()),
              Voyager.validHash(arguments[2]) else {
            throw CheckFailure("Live check requires the Voyager One service for this user. No changes made.")
        }
        guard wait(5, for: { toggle(app, on: false) != nil }), let initial = toggle(app, on: false) else {
            throw CheckFailure("No enabled off switch. No changes made.")
        }
        try verify(false, "Before")
        guard SessionRecord.status() == .idle else { throw CheckFailure("Existing session. No changes made.") }
        let started = Monotonic.now()
        try click(initial)
        print("AXPress — Keep Awake. An installed matching service should not prompt for a password.")
        fflush(stdout)
        var stopped = false
        defer {
            if !stopped && !running.isTerminated, let active = toggle(app, on: true) {
                try? click(active)
                _ = wait(8) { (try? MacPower.disabled()) == false }
            }
        }
        guard wait(185, for: {
            toggle(app, on: true) != nil || toggle(app, on: false) != nil && Monotonic.now() - started > 2 ||
            controls(app).contains { attribute($0, "AXRole") as? String == "AXSheet" } || running.isTerminated
        }), toggle(app, on: true) != nil else {
            throw CheckFailure("The app did not confirm activation. Inspect its window.")
        }
        let full = try verifyRunning("Enabled")
        guard let timer = element(app, role: "AXButton", labels: ["Запустить на 15 мин", "Start for 15 min"]) else {
            throw CheckFailure("No 15-minute button.")
        }
        try click(timer)
        guard wait(3, for: {
            element(app, role: "AXButton", labels: ["Перезапустить на 15 мин", "Restart for 15 min"]) != nil
        }) else { throw CheckFailure("Timer did not start.") }
        guard try verifyRunning("15-minute timer selected") == full else {
            throw CheckFailure("Timer selection changed the lid policy.")
        }
        guard let active = toggle(app, on: true) else { throw CheckFailure("Missing active switch.") }
        if mode == "--live-crash" {
            guard !running.isTerminated, kill(running.processIdentifier, SIGKILL) == 0 else {
                throw CheckFailure("Could not stop the test instance.")
            }
            print("SIGKILL — test instance")
        } else {
            try click(active)
            print("AXPress — Keep Awake")
        }
        guard wait(10, for: {
            (mode == "--live-crash" ? running.isTerminated : toggle(app, on: false) != nil)
                && (try? MacPower.disabled()) == false
        }) else { throw CheckFailure("The initial sleep setting was not restored.") }
        try verify(false, "Restored")
        guard wait(3, for: { SessionRecord.status() == .idle }) else { throw CheckFailure("Session still locked.") }
        guard try !idleAssertion() else { throw CheckFailure("Idle assertion still active.") }
        stopped = true
    }

    static func main() {
        do { try run() }
        catch {
            print("FAIL — \(error.localizedDescription)")
            if CommandLine.arguments.contains(where: { $0.hasPrefix("--live") }) && (try? MacPower.disabled()) != false {
                print("WARNING — check pmset -g manually.")
            }
            exit(1)
        }
    }
}
