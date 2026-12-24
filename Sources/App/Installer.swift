import Foundation

/// Sessions run inside Voyager One. An older installation is relevant only for
/// ownership checks and explicit removal from Settings.
enum Installation: Equatable {
    case ready, otherUser

    var label: String { tr(self == .ready ? "service.ready" : "service.otherUser") }
    var detail: String { tr(self == .ready ? "service.readyDetail" : "service.otherDetail") }
}

enum Installer {
    static func legacyOwner() -> uid_t? {
        guard let raw = try? Data(contentsOf: URL(fileURLWithPath: Voyager.plist)),
              let job = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
              job["Label"] as? String == Voyager.service,
              let args = job["ProgramArguments"] as? [String], args.count >= 2,
              args[0] == Voyager.executable else { return nil }
        return uid_t(args[1])
    }

    static func state() -> Installation {
        if let owner = legacyOwner(), owner != getuid() { return .otherUser }
        return .ready
    }

    static func remove() throws {
        guard legacyOwner() == getuid() else {
            throw VoyagerError("Служба установлена для другого пользователя Mac.")
        }
        let script = ServiceSetup.uninstallScript(uid: getuid())
        let (path, arguments) = PowerAuthorization.administrator(script, prompt: tr("authorize.remove"))
        let result = try Tool.run(path, arguments, timeout: 180)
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
        guard !FileManager.default.fileExists(atPath: Voyager.plist),
              !FileManager.default.fileExists(atPath: Voyager.executable) else {
            throw VoyagerError("macOS не подтвердила изменение службы.")
        }
    }
}
