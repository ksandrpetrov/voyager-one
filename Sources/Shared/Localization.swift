import Foundation
import os

enum LanguagePreference: String, CaseIterable {
    case system, russian = "ru", english = "en"

    func resolve(preferredLanguages: [String] = Locale.preferredLanguages) -> InterfaceLanguage {
        switch self {
        case .russian: return .russian
        case .english: return .english
        case .system:
            for identifier in preferredLanguages {
                if let code = Locale.Language(identifier: identifier).languageCode?.identifier,
                   let supported = InterfaceLanguage(rawValue: code) {
                    return supported
                }
            }
            return .english
        }
    }

    var title: String {
        switch self {
        case .system: return tr("language.system")
        case .russian: return "Русский"
        case .english: return "English"
        }
    }
}

enum InterfaceLanguage: String, CaseIterable {
    case russian = "ru", english = "en"

    var locale: Locale { Locale(identifier: rawValue) }

    private final class ResourceMarker {}

    func loadBundle() -> Bundle {
        #if SWIFT_PACKAGE
        let resources = Bundle.module
        #else
        let resources = Bundle(for: ResourceMarker.self)
        #endif
        guard let url = resources.url(forResource: rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else {
            preconditionFailure("Missing \(rawValue).lproj in \(resources.bundlePath)")
        }
        return bundle
    }

    private static let russianBundle = Self.russian.loadBundle()
    private static let englishBundle = Self.english.loadBundle()
    var bundle: Bundle { self == .russian ? Self.russianBundle : Self.englishBundle }
}

/// One language for the entire app, including AppKit menus and the background installer.
/// The app model sets it at launch. Standalone core tests use the development language.
enum L10n {
    private static let selected = OSAllocatedUnfairLock(initialState: InterfaceLanguage.russian)
    static var language: InterfaceLanguage {
        get { selected.withLock { $0 } }
        set { selected.withLock { $0 = newValue } }
    }

    /// The service and previous builds exchange the original messages, including
    /// automatic stop reasons. Only translate at display time. Match entire known
    /// diagnostics and keep unfamiliar system errors and their details verbatim.
    static func diagnostic(_ message: String) -> String {
        let language = language
        guard language != .russian else { return message }
        let bundle = language.bundle
        guard message.contains("%") else {
            return bundle.localizedString(forKey: message, value: message, table: "Service")
        }
        let percentage = #/[0-9]+%/#
        let key = message.replacing(percentage, with: "%@")
        let format = bundle.localizedString(forKey: key, value: key, table: "Service")
        guard format != key else { return message }
        let values = message.matches(of: percentage).map { String($0.output) }
        guard values.count == format.components(separatedBy: "%@").count - 1 else { return message }
        return String(format: format, arguments: values)
    }
}

func tr(_ key: String, _ arguments: CVarArg...) -> String {
    let format = L10n.language.bundle.localizedString(forKey: key, value: nil, table: nil)
    assert(format != key, "Missing translation for \(key)")
    return arguments.isEmpty ? format : String(format: format, arguments: arguments)
}

extension Snapshot {
    var displayError: String? { error.map(L10n.diagnostic) }
    var displayMessage: String? { message.map(L10n.diagnostic) }
}
