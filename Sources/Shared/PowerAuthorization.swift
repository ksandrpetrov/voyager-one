import Foundation
import Darwin

/// Only fixed operations generated here are passed to the macOS dialog.
enum PowerAuthorization {
    static let record = SessionRecord.url

    static func interactive(_ script: String) -> (String, [String]) {
        let purpose = script == release ? tr("authorize.release") : tr("authorize.session")
        return administrator(script, prompt: purpose)
    }

    static func administrator(_ script: String, prompt: String) -> (String, [String]) {
        let appleScript = """
        on run argv
          do shell script (item 1 of argv) with administrator privileges with prompt (item 2 of argv)
        end run
        """
        return ("/usr/bin/osascript", ["-e", appleScript, script, prompt])
    }

    static func command(_ script: String) -> (String, [String]) {
        // The helper inherits its privileges from the user-approved installation.
        // Never start an authorization dialog from a power session.
        guard geteuid() == 0 else { return ("/usr/bin/false", []) }
        return ("/bin/sh", ["-c", script])
    }

    // Keep the same inode between sessions. Opening a journal with > instead of >>
    // would erase another owner's recovery information before acquiring the lock.
    private static var preflight: String {
        """
        set -eu
        cd /
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
        umask 022
        marker='\(record.path)'
        fail() { echo "$1" >&2; exit 1; }
        [ ! -L "$marker" ] || fail VO_RECORD
        exec 9>>"$marker"
        /usr/bin/lockf -s -t 0 9 || {
          [ "$?" = 75 ] && fail VO_BUSY
          fail VO_RECORD
        }
        /bin/chmod 644 "$marker"
        state() {
          settings=$(/usr/bin/pmset -g) || return 1
          printf '%s\\n' "$settings" | /usr/bin/awk '
            /^System-wide power settings:/ { systemSettings=1 }
            /^Currently in use:/ { current=1 }
            current && $1=="sleep" && $2 ~ /^[0-9]+$/ { timer=1 }
            $1=="SleepDisabled" {
              if (++seen>1 || NF!=2 || $2 !~ /^[01]$/) exit 1
              flag=$2
            }
            END {
              if (!seen && !(systemSettings && current && timer)) exit 1
              print (seen ? flag : 0)
            }'
        }
        restore() {
          previous=$(state) || return 1
          if [ "$previous" = 1 ]; then /usr/bin/pmset -a disablesleep 0 || return 1; fi
          current=$(state) || return 1
          [ "$current" = 0 ] && : > "$marker"
        }
        """
    }

    static func session(pid: pid_t, token: UUID, takeOver: Bool) -> String {
        precondition(pid > 1)
        return """
        \(preflight)
        previous=$(state) || fail VO_READ
        [ "$previous" = \(takeOver ? 1 : 0) ] || fail VO_CHANGED
        kill -0 \(pid) 2>/dev/null || fail VO_CANCELLED
        cleanup() {
          trap - EXIT
          trap '' HUP INT TERM
          until restore >/dev/null 2>&1; do /bin/sleep 5; done
        }
        trap cleanup EXIT
        trap 'exit 1' HUP INT TERM
        printf 'starting' > "$marker"
        if [ "$previous" = 0 ]; then /usr/bin/pmset -a disablesleep 1 || fail VO_WRITE; fi
        current=$(state) || fail VO_READ
        [ "$current" = 1 ] || fail VO_WRITE
        printf '%s' '\(token.uuidString)' > "$marker"
        /usr/bin/caffeinate -i -w \(pid)
        """
    }

    static var release: String {
        """
        \(preflight)
        restore || fail VO_RESTORE
        """
    }

    static let cancelled = "Действие отменено."

    static func error(_ output: String) -> VoyagerError {
        if output.contains("(-128)") || output.contains("VO_CANCELLED") {
            return VoyagerError(cancelled)
        }
        if output.contains("VO_BUSY") { return VoyagerError("Сном уже управляет другой сеанс Voyager One.") }
        if output.contains("VO_CHANGED") { return VoyagerError("Настройки сна изменились. Проверьте состояние и повторите действие.") }
        if output.contains("VO_READ") { return VoyagerError("Не удалось проверить состояние сна через pmset.") }
        if output.contains("VO_WRITE") { return VoyagerError("macOS не подтвердила включение режима. Проверьте настройки питания.") }
        if output.contains("VO_RESTORE") { return VoyagerError("Не удалось разрешить сон. Повторите попытку.") }
        if output.contains("VO_RECORD") { return VoyagerError("Не удалось открыть запись сеанса Voyager One.") }
        return VoyagerError("Не удалось изменить режим сна. Проверьте права администратора и настройки питания.")
    }
}

/// Serialized by ServiceHost. A pipe keeps a /bin/cat process alive.
/// Its only writer belongs to the owner. Close, crash and SIGKILL all cause EOF.
/// The fixed command waits for that PID, then restores sleep without a prompt.
final class PowerLease {
    typealias Status = SessionRecord.Status
    typealias Invocation = (String) -> (String, [String])
    private let record: URL
    private let invocation: Invocation
    private let userLock: URL?
    private var local: FileHandle?
    private let authorizationTimeout: TimeInterval
    private var writer: FileHandle?
    private var keeper: Process?
    private var script: Process?
    private var output: Pipe?
    private var token: UUID?

    init(record: URL = PowerAuthorization.record, userLock: URL? = nil,
         authorizationTimeout: TimeInterval = 12, invocation: @escaping Invocation = PowerAuthorization.command) {
        self.record = record
        self.userLock = userLock
        self.authorizationTimeout = authorizationTimeout
        self.invocation = invocation
    }

    deinit { try? writer?.close() }

    static func status(at url: URL = SessionRecord.url) -> Status {
        SessionRecord.status(at: url)
    }

    var hasCommand: Bool { script != nil }

    var isAlive: Bool {
        guard let token, script?.isRunning == true, keeper?.isRunning == true else { return false }
        return (try? String(contentsOf: record, encoding: .utf8)) == token.uuidString
    }

    func start(takeOver: Bool, timeout: TimeInterval? = nil) throws {
        guard script == nil else { throw VoyagerError("Предыдущий сеанс ещё не завершён.") }
        let userFile = try userLock.map(SessionRecord.lock)
        let pipe = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/cat")
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        local = userFile
        writer = pipe.fileHandleForWriting
        keeper = child

        let token = UUID()
        self.token = token
        let program = PowerAuthorization.session(pid: child.processIdentifier, token: token, takeOver: takeOver)
        let (path, arguments) = invocation(program)
        let task = Process()
        let messages = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.environment = Tool.environment
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = messages
        task.standardError = messages
        do {
            try task.run()
            script = task
            output = messages
            let limit = Monotonic.now() + (timeout ?? authorizationTimeout)
            while task.isRunning && Monotonic.now() < limit {
                if isAlive { return }
                Thread.sleep(forTimeInterval: 0.05)
            }
            if task.isRunning {
                throw VoyagerError("macOS не ответила вовремя. Проверьте состояние и повторите попытку.")
            }
            throw PowerAuthorization.error(diagnostic())
        } catch {
            try? writer?.close()
            writer = nil
            // Keep the command until its EXIT trap has completed restoration.
            if task.isRunning { task.terminate() }
            else { reset() }
            throw error
        }
    }

    func requestRelease() throws {
        try writer?.close()
        writer = nil
    }

    func finish() throws {
        guard let task = script else { return }
        // Wait only on the initial stop. The same command keeps retrying on
        // its own. Later status reads must not each block the queue for 6 s.
        if writer != nil {
            try requestRelease()
            let limit = Monotonic.now() + 6
            while task.isRunning && Monotonic.now() < limit { Thread.sleep(forTimeInterval: 0.05) }
        }
        guard !task.isRunning else {
            throw VoyagerError("Восстановление сна ещё не подтверждено.")
        }
        defer { reset() }
        if task.terminationStatus != 0 { throw PowerAuthorization.error(diagnostic()) }
    }

    private func diagnostic() -> String {
        // The script has exited. A surviving child can still hold the write
        // end, so read only the diagnostics already available.
        guard let output else { return "" }
        let fd = output.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = Darwin.read(fd, &buffer, buffer.count)
        return String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
    }

    private func reset() {
        local = nil
        writer = nil
        keeper = nil
        output = nil
        script = nil
        token = nil
    }

    func allowExternalSleep() throws {
        let lock = try userLock.map(SessionRecord.lock)
        defer { try? lock?.close() }
        let (path, arguments) = invocation(PowerAuthorization.release)
        let result = try Tool.run(path, arguments, timeout: authorizationTimeout)
        guard result.status == 0 else { throw PowerAuthorization.error(result.output) }
    }
}

// Only this process's command is a live claim. A leftover file from an
// interrupted session still requires explicit recovery by the user.
extension PowerLease: SessionJournal {
    var exists: Bool { hasCommand }
    func claim(takeOver: Bool) throws { try start(takeOver: takeOver) }
    func restore() throws { try finish() }
    func clear() throws { try finish() }
}
