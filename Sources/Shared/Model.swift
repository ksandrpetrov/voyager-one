import Foundation

enum Voyager {
    static let identifier = "com.voyagerone.mac"
    static let service = identifier + ".service"
    static let executable = "/Library/PrivilegedHelperTools/" + service
    static let plist = "/Library/LaunchDaemons/" + service + ".plist"
    static let legacyJournal = "/private/var/db/" + service + ".session"
    static let presets = [0, 15, 30, 60, 120, 240]
    static let levels = 10...50
    static let defaultLevel = 20

    static func validHash(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func requirement(_ hash: String) -> String {
        precondition(validHash(hash))
        return "cdhash H\"\(hash)\""
    }
}

enum LidBehavior: String, Codable {
    case allowSleep, keepAwake
}

enum Command: Equatable, Codable {
    case status
    case begin(minutes: Int, threshold: Int, takeOver: Bool)
    // A previous helper must reject this request, not silently apply a full block.
    case beginOpenLid(minutes: Int, threshold: Int)
    case changeLidBehavior(LidBehavior)
    // A delayed edit must never acquire a new lease after the original one ended.
    case changeDuration(minutes: Int)
    // Older requests omit the flag. New selections made without a cutoff
    // warning must still be safe when the service receives the command.
    case threshold(Int, preventImmediateStop: Bool? = nil)
    case stop
    case allowExternalSleep

    var start: (minutes: Int, threshold: Int, takeOver: Bool, lid: LidBehavior)? {
        switch self {
        case .begin(let minutes, let threshold, let transfer): return (minutes, threshold, transfer, .keepAwake)
        case .beginOpenLid(let minutes, let threshold): return (minutes, threshold, false, .allowSleep)
        default: return nil
        }
    }
}

enum Mode: String, Codable {
    case unknown, normal, external, active, recovering, otherClient
}

struct Battery: Codable, Equatable {
    var onBattery: Bool?
    var percent: Int?

    static let unknown = Battery(onBattery: nil, percent: nil)

    var incomplete: Bool { onBattery == nil || (onBattery == true && percent == nil) }

    var protectionIssue: String? {
        guard incomplete else { return nil }
        let reason = onBattery == nil ? "Источник питания неизвестен." : "Заряд неизвестен."
        return reason + " Защита батареи временно недоступна."
    }

    func low(at level: Int) -> Bool {
        onBattery == true && percent.map { $0 <= level } == true
    }

    func unexpectedStop(at level: Int) -> String? {
        guard low(at: level), let percent else { return nil }
        return "Mac работает от батареи, заряд \(percent)%. Если снова выбрать \(level)%, сеанс завершится сразу."
    }

    /// The interface can avoid an unnecessary installation prompt. The service
    /// makes the same decision independently using a fresh power reading.
    func startProblem(at level: Int) -> String? {
        if onBattery == nil { return "Не удалось определить источник питания. Дождитесь обновления данных." }
        if incomplete { return "Заряд неизвестен. Подключите питание или дождитесь данных о заряде." }
        if low(at: level), let percent {
            let action = percent > Voyager.levels.lowerBound
                ? "Снизьте порог или подключите питание." : "Подключите питание."
            return "Заряд \(percent)%. \(action)"
        }
        return nil
    }
}

struct Snapshot: Codable, Equatable {
    // Keep the messages understood by existing app and service builds on the wire.
    enum AutomaticStop: String {
        case timer = "Таймер завершён."
        case battery = "Сработала защита батареи."
    }

    var mode: Mode = .unknown
    var minutes: Int = 0
    var endsAt: Date?
    var threshold: Int?
    var battery: Battery = .unknown
    var message: String?
    var error: String?
    // The automatic stop has already succeeded when the optional sleep request runs.
    // Older replies omit this field and older clients still see the stop reason.
    var sleepWarning: String?
    // Absent in older replies, which always kept the Mac awake with the lid closed.
    var lidBehavior: LidBehavior?
    // A busy journal with no global sleep block can also be a service update.
    // Older replies without this field still describe a confirmed session.
    var journalBusy: Bool?
    var held: Bool { mode == .active || mode == .external || mode == .otherClient }
    // Only SessionRecord annotates an external setting with an unfinished session.
    var interruptedSession: Bool { mode == .external && message != nil }
    var needsStopBeforeQuit: Bool { mode == .active || mode == .recovering }

    func sameSleepContext(as other: Snapshot) -> Bool {
        mode == other.mode && interruptedSession == other.interruptedSession
    }

    // A power read can fail after the service has already applied the new level.
    // Keep that warning on the snapshot without reporting a failed command.
    func commandError(for command: Command) -> String? {
        if command == .status { return nil }
        if case .changeLidBehavior(let target) = command, mode == .active, lidBehavior == target { return nil }
        if case .threshold(let level, _) = command {
            if threshold == level, mode == .active || mode == .recovering { return nil }
            // A retry can report that control was lost without a transport error.
            // Only a confirmed automatic stop may omit the accepted threshold.
            if mode == .normal, let message, AutomaticStop(rawValue: message) != nil { return error }
            return error ?? message ?? "Состояние изменилось. Проверьте режим сна."
        }
        return error
    }
}

struct VoyagerError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum PMSettings {
    // On a Mac where the key has never been set, pmset omits SleepDisabled.
    static func parse(_ output: String) throws -> Bool {
        var flag: Bool?
        var systemSettings = false
        var currentSettings = false
        var foundSleepTimer = false
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if line.hasPrefix("System-wide power settings:") { systemSettings = true }
            if line.hasPrefix("Currently in use:") { currentSettings = true }
            if currentSettings, fields.first == "sleep", fields.count >= 2,
               fields[1].utf8.allSatisfy({ (48...57).contains($0) }) { foundSleepTimer = true }
            guard fields.first == "SleepDisabled" else { continue }
            guard flag == nil, fields.count == 2, fields[1] == "0" || fields[1] == "1" else {
                throw VoyagerError("Не удалось определить значение SleepDisabled.")
            }
            flag = fields[1] == "1"
        }
        if let flag { return flag }
        guard systemSettings && currentSettings && foundSleepTimer else {
            throw VoyagerError("macOS не сообщила состояние сна.")
        }
        return false
    }
}
