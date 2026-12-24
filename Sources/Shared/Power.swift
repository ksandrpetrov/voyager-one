import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import Darwin

struct ProcessResult {
    let status: Int32
    let output: String
}

enum Tool {
    static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
    /// Limit both the process lifetime and the wait for EOF. A child may close
    /// its output early, or pass the open pipe to a longer-lived subprocess.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 6) throws -> ProcessResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        let exited = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in exited.signal() }
        try task.run()
        let deadline = Monotonic.now() + timeout
        let timeoutError = VoyagerError("macOS не ответила вовремя. Проверьте состояние и повторите попытку.")
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: 8192)
        var data = Data()
        do {
            while true {
                let remaining = deadline - Monotonic.now()
                guard remaining > 0 else { throw timeoutError }
                let ready = poll(&descriptor, 1, Int32(ceil(remaining * 1000)))
                if ready == 0 { throw timeoutError }
                if ready < 0 && errno == EINTR { continue }
                guard ready > 0 else { throw VoyagerError("Не удалось прочитать ответ macOS.") }
                let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw VoyagerError("Не удалось прочитать ответ macOS.") }
                if count == 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
            guard exited.wait(timeout: .now() + max(0, deadline - Monotonic.now())) == .success else {
                throw timeoutError
            }
        } catch {
            if task.isRunning {
                task.terminate()
                if exited.wait(timeout: .now() + 0.25) == .timedOut && task.isRunning {
                    kill(task.processIdentifier, SIGKILL)
                }
            }
            throw error
        }
        return ProcessResult(status: task.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}

enum MacPower {
    static func disabled() throws -> Bool {
        let result = try Tool.run("/usr/bin/pmset", ["-g"])
        guard result.status == 0 else { throw VoyagerError("Не удалось прочитать настройки питания.") }
        return try PMSettings.parse(result.output)
    }

    static func battery() -> Battery {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        else { return .unknown }
        let onBattery: Bool? = source == kIOPSBatteryPowerValue ? true : (source == kIOPSACPowerValue ? false : nil)
        var state = Battery(onBattery: onBattery, percent: nil)
        guard let items = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return state }
        for item in items {
            guard let dict = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  dict[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  (dict[kIOPSIsPresentKey] as? Bool) != false,
                  let current = dict[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = dict[kIOPSMaxCapacityKey] as? Int,
                  current >= 0, maximum > 0, current <= maximum else { continue }
            state.percent = Int((Double(current) * 100 / Double(maximum)).rounded())
            break
        }
        return state
    }

    static func lidClosed() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }
}

enum Monotonic {
    private static let start = ContinuousClock.now
    static func now() -> TimeInterval {
        let parts = start.duration(to: .now).components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }
}

/// Shared with the read-only UI so an older running session is never
/// mistaken for a setting that can be taken over or cleared.
enum SessionRecord {
    static let url = URL(fileURLWithPath: "/private/var/db/com.voyagerone.mac.awake")
    // An open-lid session needs no administrator authorization, even before
    // the first full session creates the system journal.
    static let userLock = FileManager.default.temporaryDirectory.appendingPathComponent("com.voyagerone.mac.lock")

    static func lock(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_RDWR | O_CREAT | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else {
            if fd >= 0 { close(fd) }
            throw VoyagerError("Не удалось открыть запись сеанса Voyager One.")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw VoyagerError("Сном уже управляет другой сеанс Voyager One.")
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    enum Status { case idle, running, interrupted, unavailable }
    static func status(at url: URL = SessionRecord.url) -> Status {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .idle : .unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { return errno == EWOULDBLOCK ? .running : .unavailable }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { return .unavailable }
        return metadata.st_size == 0 ? .idle : .interrupted
    }

    static func annotate(_ state: inout Snapshot, at url: URL = SessionRecord.url) {
        // An open-lid session or the installer can hold the lock without
        // disabling system sleep. Don't carry our old result into that state.
        if state.mode == .normal, status(at: url) == .running {
            state.mode = .otherClient
            state.journalBusy = true
            state.message = nil
            state.sleepWarning = nil
            return
        }
        guard state.mode == .external else { return }
        switch status(at: url) {
        case .running: state.mode = .otherClient
        case .interrupted:
            state.message = "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет."
        case .unavailable:
            state.mode = .unknown
            state.error = "Сон отключён. Не удалось проверить, кто управляет сеансом. Повторите проверку."
        case .idle: break
        }
    }
}

/// Neither the assertion nor the lock survives process exit. Never change pmset
/// or the recovery marker.
final class IdleSleepLease {
    static let name = "Voyager One - Prevent idle system sleep"
    private let record: URL
    private let userLock: URL?
    private var local: FileHandle?
    private var descriptor: Int32 = -1
    private var assertion: IOPMAssertionID?
    var held: Bool { assertion != nil }

    init(record: URL = SessionRecord.url, userLock: URL? = nil) {
        self.record = record
        self.userLock = userLock
    }

    func acquire() throws {
        guard !held else { throw VoyagerError("Сеанс уже запущен.") }
        let userFile = try userLock.map(SessionRecord.lock)
        // Also honor any journal owned by an older version. Only a genuinely
        // absent journal is optional, and only with the user lock held.
        let fd = open(record.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        let missing = fd < 0 && errno == ENOENT && userFile != nil
        var metadata = stat()
        guard missing || (fd >= 0 && fstat(fd, &metadata) == 0 && metadata.st_mode & S_IFMT == S_IFREG) else {
            if fd >= 0 { close(fd) }
            throw VoyagerError("Не удалось открыть запись сеанса Voyager One.")
        }
        guard missing || flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw VoyagerError("Запись сеанса занята. Повторите попытку.")
        }
        var id = IOPMAssertionID(kIOPMNullAssertionID)
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                Self.name as CFString, &id)
        guard result == kIOReturnSuccess else {
            if fd >= 0 { close(fd) }
            throw VoyagerError("macOS не подтвердила запрет сна при бездействии.")
        }
        local = userFile
        descriptor = fd
        assertion = id
    }

    func release() throws {
        guard let assertion else { return }
        let result = IOPMAssertionRelease(assertion)
        guard result == kIOReturnSuccess || result == kIOReturnNotFound else {
            throw VoyagerError("Не удалось снять запрет сна при бездействии. Voyager One повторит попытку.")
        }
        self.assertion = nil
        if descriptor >= 0 { close(descriptor) }
        local = nil
        descriptor = -1
    }

    deinit { try? release() }
}
