import Foundation
import Security

enum Installation: Equatable {
    case missing, needsUpdate, unreachable, ready, otherUser

    var offersUpdate: Bool { self == .needsUpdate || self == .unreachable }

    var label: String {
        switch self {
        case .missing: return "Служба не установлена"
        case .needsUpdate: return "Проверьте службу"
        case .unreachable: return "Нет связи со службой"
        case .ready: return "Служба установлена"
        case .otherUser: return "Службу установил другой пользователь"
        }
    }

    var detail: String {
        switch self {
        case .missing: return "Один раз подтвердите установку в macOS. Дальше сеансы будут запускаться без пароля."
        case .needsUpdate: return "Служба недоступна или установлена для другой сборки. Для обновления понадобится подтверждение macOS."
        case .unreachable: return "Пробуем подключиться снова. Если связь не восстановится, обновите службу."
        case .ready: return "Сеансы запускаются без пароля."
        case .otherUser: return "Чтобы управлять сном из этой учётной записи, попросите владельца службы удалить её в настройках Voyager One."
        }
    }
}

enum Installer {
    private static let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/VoyagerOneService")

    private static func cdHash(of url: URL, expectedID: String, verify: Bool) throws -> String {
        var staticCode: SecStaticCode?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &staticCode) == errSecSuccess,
              let code = staticCode else { throw VoyagerError("Компонент приложения не найден.") }
        if verify, SecStaticCodeCheckValidity(code, flags, nil) != errSecSuccess {
            throw VoyagerError("Нарушена целостность приложения. Переустановите Voyager One.")
        }
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
              let info = raw as? [String: Any],
              info[kSecCodeInfoIdentifier as String] as? String == expectedID,
              let cd = info[kSecCodeInfoUnique as String] as? Data, cd.count == 20
        else { throw VoyagerError("Не удалось проверить подпись компонента Voyager One.") }
        return cd.map { String(format: "%02x", $0) }.joined()
    }

    static func setup(verify: Bool = false) throws -> ServiceSetup {
        let client = try cdHash(of: Bundle.main.bundleURL, expectedID: Voyager.identifier, verify: verify)
        let daemon = try cdHash(of: helper, expectedID: Voyager.service, verify: verify)
        if verify {
            var process: SecCode?
            var requirement: SecRequirement?
            let flags = SecCSFlags(rawValue: 0)
            guard SecCodeCopySelf(flags, &process) == errSecSuccess, let process,
                  SecRequirementCreateWithString(Voyager.requirement(client) as CFString, flags, &requirement) == errSecSuccess,
                  let requirement, SecCodeCheckValidity(process, flags, requirement) == errSecSuccess else {
                throw VoyagerError("Приложение изменилось после запуска. Откройте Voyager One заново.")
            }
        }
        return ServiceSetup(uid: getuid(), clientHash: client, serviceHash: daemon, embeddedPath: helper.path)
    }

    static func state() -> Installation {
        guard FileManager.default.fileExists(atPath: Voyager.plist) ||
              FileManager.default.fileExists(atPath: Voyager.executable) else { return .missing }
        guard let raw = try? Data(contentsOf: URL(fileURLWithPath: Voyager.plist)),
              let job = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
              job["Label"] as? String == Voyager.service,
              let args = job["ProgramArguments"] as? [String],
              args.count >= 2, args[0] == Voyager.executable, let owner = uid_t(args[1])
        else { return .needsUpdate }
        guard owner == getuid() else { return .otherUser }
        guard let info = try? setup(),
              args == [Voyager.executable, String(getuid()), info.clientHash],
              let installed = try? cdHash(of: URL(fileURLWithPath: Voyager.executable),
                                          expectedID: Voyager.service, verify: false),
              info.serviceHash == installed else { return .needsUpdate }
        return .ready
    }

    /// osascript receives a fixed AppleScript program and the command as separate arguments.
    /// macOS itself draws the authorization dialog and handles the credentials.
    static func authorize(install: Bool) throws {
        let script = try install ? setup(verify: true).installScript() : ServiceSetup.uninstallScript(uid: getuid())
        let appleScript = """
        on run argv
          do shell script (item 1 of argv) with administrator privileges with prompt (item 2 of argv)
        end run
        """
        let purpose = install ? "Установить службу Voyager One для управления сном этого Mac."
                              : "Удалить службу управления сном Voyager One с этого Mac."
        let result = try Tool.run("/usr/bin/osascript", ["-e", appleScript, script, purpose], timeout: 180)
        guard result.status == 0 else {
            if result.output.contains("(-128)") { throw CancellationError() }
            if result.output.contains("VO_SESSION") {
                throw VoyagerError("Сначала завершите сеанс Voyager One и дождитесь восстановления сна.")
            }
            if result.output.contains("VO_OTHER_USER") {
                throw VoyagerError("Служба установлена для другого пользователя Mac.")
            }
            throw VoyagerError("Операция со службой не завершена. Проверьте разрешения в разделе «Объекты входа и расширения».")
        }
        guard state() == (install ? .ready : .missing) else {
            throw VoyagerError("macOS не подтвердила изменение службы.")
        }
    }
}
