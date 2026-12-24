import Foundation

/// Keep at least one way back to Voyager One when both windows are closed.
struct AppVisibility: Equatable {
    enum MenuBarDisplay: String, CaseIterable {
        case icon, countdown, hidden

        func adjacent(increasing: Bool) -> Self? {
            guard let index = Self.allCases.firstIndex(of: self) else { return nil }
            let next = index + (increasing ? 1 : -1)
            return Self.allCases.indices.contains(next) ? Self.allCases[next] : nil
        }
    }

    let menuBar: MenuBarDisplay
    let showInDock: Bool

    init(menuBar: MenuBarDisplay = .icon, showInDock: Bool = true) {
        self.menuBar = !showInDock && menuBar == .hidden ? .icon : menuBar
        self.showInDock = showInDock
    }

    func settingDock(_ visible: Bool) -> Self {
        Self(menuBar: menuBar, showInDock: visible)
    }

    func settingMenuBar(_ display: MenuBarDisplay) -> Self {
        Self(menuBar: display, showInDock: showInDock || display == .hidden)
    }

    var dockHint: String {
        if !showInDock { return "Значок появится в Dock и останется в строке меню." }
        if menuBar == .hidden { return "Значок переместится из Dock в строку меню." }
        return "Значок останется только в строке меню."
    }

    var detail: String {
        switch menuBar {
        case .hidden: return "Если скрыть значок в Dock, он появится в строке меню."
        case .countdown: return "Отсчёт рядом со значком виден, пока идёт таймер."
        case .icon where !showInDock: return "Если скрыть значок в строке меню, он появится в Dock."
        case .icon: return "Щелчок по значку вверху открывает панель, правый — меню."
        }
    }

    func detail(for session: SessionPresentation, at now: Date) -> String {
        guard menuBar == .countdown, let end = session.deadline, end > now else { return detail }
        if session.state.mode == .otherClient {
            return "Таймер запущен в другой копии Voyager One."
        }
        if session.sessionHasError, let title = session.timerTitle {
            return title + ". Отсчёт скрыт, пока режим сна неизвестен."
        }
        return detail
    }
}

/// An action in progress is separate from the last confirmed state of the Mac.
enum SessionActivity: Equatable {
    case install, update, remove, verifyService
    case request(Command)

    var title: String {
        switch self {
        case .install: return "Устанавливаем службу…"
        case .update: return "Обновляем службу…"
        case .remove: return "Удаляем службу…"
        case .verifyService: return "Проверяем связь со службой…"
        case .request(.begin(_, _, true)): return "Принимаем управление сном…"
        case .request(.begin(0, _, false)), .request(.beginOpenLid(0, _)): return "Запускаем сеанс без таймера…"
        case .request(.changeLidBehavior): return "Меняем режим сна…"
        case .request(.changeDuration(0)): return "Снимаем таймер…"
        case .request(.begin(let minutes, _, false)), .request(.beginOpenLid(let minutes, _)),
             .request(.changeDuration(let minutes)):
            return "Запускаем таймер на \(SessionPresentation.duration(minutes))…"
        case .request(.threshold(let level, _)): return "Меняем порог на \(level)%…"
        case .request(.stop): return "Завершаем сеанс…"
        case .request(.allowExternalSleep): return "Разрешаем сон…"
        case .request(.status): return "Проверяем режим сна…"
        }
    }
}

/// Several key events can arrive before SwiftUI reports the new focus.
struct PresetNavigation {
    private(set) var pending: Int?

    enum Target: Equatable {
        case pointer(Int)
        case keyboard(Int)
        case both(keyboard: Int, pointer: Int)
    }

    func keyboardTarget(_ focused: Int?) -> Int? { pending ?? focused }

    // Hover never changes what Space will do. Show a single result when
    // both inputs lead to the same timer, including the restart shortcut.
    func target(focused: Int?, hovered: Int?, canChoose: (Int) -> Bool = Voyager.presets.contains) -> Target? {
        let pointer = hovered.flatMap { canChoose($0) ? $0 : nil }
        if let key = keyboardTarget(focused), canChoose(key) {
            if let pointer, pointer != key { return .both(keyboard: key, pointer: pointer) }
            return .keyboard(key)
        }
        return pointer.map(Target.pointer)
    }

    mutating func move(from focused: Int, forward: Bool, canChoose: (Int) -> Bool) -> Int? {
        guard let index = Voyager.presets.firstIndex(of: pending ?? focused) else { return nil }
        let next = index + (forward ? 1 : -1)
        guard Voyager.presets.indices.contains(next), canChoose(Voyager.presets[next]) else { return nil }
        pending = Voyager.presets[next]
        return pending
    }

    // Keep Space and the next arrow on a keyboard choice, including when
    // the last focus update is still in flight. Drop a superseded preview.
    mutating func focusAfterChoosing(_ minutes: Int, focused: Int?) -> Int? {
        let target = keyboardTarget(focused)
        reset()
        return target == minutes ? target : nil
    }

    mutating func reset() { pending = nil }
}

/// A read-only projection shared by the two SwiftUI surfaces and the status item.
struct SessionPresentation {
    enum Scene { case neutral, night, sunrise }
    let state: Snapshot

    // The timer belongs to the service even when the last power read failed.
    var sessionHasError: Bool {
        state.error != nil && (state.mode == .active || state.mode == .otherClient)
    }

    var scene: Scene {
        if state.mode == .unknown || state.mode == .recovering || sessionHasError { return .neutral }
        return state.held ? .sunrise : .night
    }

    var readingSleepMode: Bool { state.mode == .unknown && state.error == nil }

    var headline: String {
        if state.mode == .recovering { return "Завершаем сеанс" }
        if sessionHasError { return "Сеанс активен" }
        if state.lidBehavior == .allowSleep, state.mode == .active || state.mode == .otherClient {
            return "Mac не спит"
        }
        switch scene {
        case .neutral: return state.error == nil ? "Проверка…" : "Нет данных"
        case .night: return "Сон разрешён"
        case .sunrise: return "Сон отключён"
        }
    }

    var deadline: Date? {
        state.mode == .active || state.mode == .otherClient ? state.endsAt : nil
    }

    /// Only confirmed automatic stops replace the app name. Keep diagnostics in the body.
    var completion: Snapshot.AutomaticStop? {
        guard state.mode == .normal, state.error == nil, let message = state.message else { return nil }
        return Snapshot.AutomaticStop(rawValue: message)
    }

    var completionTitle: String? {
        completion?.rawValue.trimmingCharacters(in: .punctuationCharacters)
    }

    var sleepWarning: String? { completionTitle == nil ? nil : state.sleepWarning }

    var endLabel: String? {
        deadline.map { "До " + $0.formatted(date: .omitted, time: .shortened) }
    }

    var timerTitle: String? {
        deadline.map { (sessionHasError || state.lidBehavior == .allowSleep ? "Таймер до " : "Сон отключён до ") +
            $0.formatted(date: .omitted, time: .shortened) }
    }

    /// The Dock takes a snapshot. Use a confirmed time, never a ticking value
    /// or the projected end of an action that hasn't happened yet.
    func dockSessionTitle(at now: Date) -> String? {
        guard state.mode == .active, !sessionHasError, !checkingExpiry(at: now) else { return nil }
        if state.lidBehavior == .allowSleep { return menuDescription }
        guard let deadline else { return "Сеанс без таймера" }
        return "Таймер до " + deadline.formatted(date: .omitted, time: .shortened)
    }

    /// The external flag says nothing about which other app might need it.
    var externalContext: String? {
        guard state.mode == .external else { return nil }
        return state.interruptedSession ? "Сеанс прерван" : "Вне Voyager One"
    }

    enum ExternalAction: CaseIterable {
        case release, transfer

        var title: String {
            switch self {
            case .release: return "Разрешить сон…"
            case .transfer: return "Передать управление…"
            }
        }

        var symbol: String {
            switch self {
            case .release: return "moon.stars"
            case .transfer: return "sun.max.fill"
            }
        }
    }

    var externalStatus: String {
        state.interruptedSession ? "Сеанс прерван. Сон отключён" : "Сон отключён вне Voyager One"
    }

    var menuDescription: String {
        if let error = state.error {
            return state.mode == .external ? externalStatus + ". " + error : error
        }
        switch state.mode {
        case .external: return externalStatus
        case .otherClient: return "Сном управляет другая копия Voyager One"
        case .active:
            if state.lidBehavior == .allowSleep {
                return (timerTitle ?? "Без таймера") + " · только с открытой крышкой"
            }
            if let timerTitle { return timerTitle }
            return "Сон отключён без таймера"
        default: return headline
        }
    }

    var statusSymbol: String {
        if state.interruptedSession || state.error != nil || sleepWarning != nil { return "exclamationmark.circle" }
        switch scene {
        case .neutral: return "ellipsis.circle"
        case .night: return "moon.stars"
        case .sunrise: return "sun.max.fill"
        }
    }

    var menuSymbol: String {
        state.mode == .active && state.error == nil && deadline != nil ? "timer" : statusSymbol
    }

    private func checkingExpiry(at now: Date) -> Bool {
        guard state.mode == .active, state.error == nil, let deadline else { return false }
        return deadline <= now
    }

    static let protectionSymbol = "exclamationmark.shield"

    // Only the owning service can report that protection was lost. An empty
    // initial reading alone isn't evidence of an interrupted battery check.
    private var protectionIssue: String? {
        guard state.mode == .active, let issue = state.battery.protectionIssue,
              state.message == issue else { return nil }
        return issue
    }

    /// Only abbreviate the known protection message. Keep other diagnostics verbatim.
    var compactProtectionIssue: String? {
        guard protectionIssue != nil else { return nil }
        let reason = state.battery.onBattery == nil ? "Питание неизвестно" : "Заряд неизвестен"
        return reason + ". Защита недоступна."
    }

    func menuSymbol(at now: Date) -> String {
        if checkingExpiry(at: now) { return "clock" }
        if protectionIssue != nil { return "exclamationmark.circle" }
        return protectionWarning == nil ? menuSymbol : Self.protectionSymbol
    }

    /// Keep the native menu heading short. The status item has room for a second line.
    func statusItemDescription(at now: Date, interruption: String? = nil) -> String {
        let label = menuDescription(at: now)
        if state.mode == .normal, state.error == nil, completion == nil,
           let reason = state.message ?? interruption, !reason.isEmpty {
            return reason + " " + label + "."
        }
        if let deadline, deadline <= now { return label }
        if let protectionIssue { return label + "\n" + protectionIssue }
        guard let warning = cutoffWarning else { return label }
        return label + "\n" + warning + "."
    }

    /// Keep a timed session distinct from a manual one, even when the main window is closed.
    func menuCountdown(at now: Date) -> String? {
        guard state.mode == .active, state.error == nil else { return nil }
        return countdown(at: now)
    }

    /// Anchor all clocks to the service deadline, including windows opened mid-second.
    func nextTick(after now: Date) -> Date? {
        guard let deadline, let clock = timeLeft(at: now) else { return nil }
        return deadline.addingTimeInterval(1 - Double(clock.total))
    }

    struct Countdown {
        let total: Int
        var hours: Int { total / 3600 }
        var minutes: Int { total / 60 % 60 }
        var seconds: Int { total % 60 }

        var digits: String { String(format: "%02d:%02d:%02d", hours, minutes, seconds) }
        var compact: String {
            let time = String(format: "%02d:%02d", minutes, seconds)
            return hours == 0 ? time : "\(hours):" + time
        }
    }

    func timeLeft(at now: Date) -> Countdown? {
        guard let deadline, deadline > now else { return nil }
        return Countdown(total: Self.seconds(until: deadline, at: now))
    }

    func countdown(at now: Date) -> String? { timeLeft(at: now)?.compact }

    func menuDescription(at now: Date) -> String {
        if let completion {
            let result = completion.rawValue + " " + headline + "."
            return sleepWarning.map { result + " " + $0 } ?? result
        }
        if checkingExpiry(at: now) {
            return "Время вышло. Проверяем режим сна."
        }
        return menuDescription
    }

    func remainingFraction(at now: Date) -> Double? {
        guard let deadline, state.minutes > 0 else { return nil }
        let fraction = deadline.timeIntervalSince(now) / (Double(state.minutes) * 60)
        return min(1, max(0, fraction))
    }

    var selectedMinutes: Int? { state.mode == .active ? state.minutes : nil }

    /// Keep a requested duration separate from the one already confirmed by the service.
    struct PendingPreset {
        let minutes: Int
        let title: String
    }

    func pendingPreset(for activity: SessionActivity?) -> PendingPreset? {
        guard let activity, state.mode == .normal || state.mode == .active else { return nil }
        let minutes: Int
        switch activity {
        case .request(.begin(let value, _, false)), .request(.beginOpenLid(let value, _)): minutes = value
        case .request(.changeDuration(let value)) where state.mode == .active: minutes = value
        default: return nil
        }
        let title: String
        if minutes == 0, deadline != nil {
            title = "Снимаем таймер…"
        } else if minutes > 0, minutes == selectedMinutes {
            title = "Перезапускаем таймер на \(Self.duration(minutes))…"
        } else {
            title = activity.title
        }
        return PendingPreset(minutes: minutes, title: title)
    }

    var canControl: Bool { state.mode == .normal || state.mode == .active || state.mode == .external }

    static let thresholdOptions = Array(stride(from: Voyager.levels.lowerBound, through: Voyager.levels.upperBound, by: 5))

    /// Keep a menu open across normal polling, but not when an item would
    /// affect a different session or acquire a different warning.
    struct ThresholdMenu: Hashable {
        let mode: Mode
        let firstWarning: Int?

        func warning(for level: Int) -> (menu: String, step: String)? {
            guard let firstWarning, level >= firstWarning else { return nil }
            switch mode {
            case .active: return ("завершить сеанс", "Сеанс завершится сразу")
            case .normal: return ("запуск недоступен", "Запуск будет недоступен")
            case .external: return ("передача недоступна", "Передача управления будет недоступна")
            default: return nil
            }
        }

        func label(for level: Int) -> String {
            "\(level)%" + (warning(for: level).map { " — " + $0.menu } ?? "")
        }
    }

    var thresholdMenu: ThresholdMenu {
        ThresholdMenu(mode: state.mode, firstWarning: Self.thresholdOptions.first(where: state.battery.low(at:)))
    }

    func thresholdStepWarning(at level: Int) -> String? {
        // A plugged-in Mac is safe to adjust now, but unplugging can end the session.
        unplugWarning(at: level) ?? thresholdMenu.warning(for: level)?.step
    }

    struct ThresholdReduction: Hashable {
        let current: Int
        let proposed: Int

        var title: String { "Снизить порог до \(proposed)%" }
        var reason: String { "Нужен заряд выше \(current)%" }
        var hint: String {
            "Порог для следующих сеансов изменится с \(current)% до \(proposed)%. Сеанс не начнётся автоматически."
        }
    }

    /// Equality trips protection. Offer the nearest available step strictly below this reading.
    func thresholdReduction(from current: Int) -> ThresholdReduction? {
        let battery = state.battery
        guard battery.low(at: current), let charge = battery.percent,
              let lower = Self.thresholdOptions.last(where: { $0 < charge }) else { return nil }
        return ThresholdReduction(current: current, proposed: lower)
    }

    func startAdvice(at threshold: Int) -> String? {
        guard let reduction = thresholdReduction(from: threshold) else {
            return state.battery.startProblem(at: threshold)
        }
        return "Снизьте порог до\u{00a0}\(reduction.proposed)% или подключите питание."
    }

    var powerSource: String {
        switch state.battery.onBattery {
        case true: return "От батареи"
        case false: return "От сети"
        default: return "Питание неизвестно"
        }
    }

    var batterySymbol: String {
        // A charge reading alone doesn't tell us which power source is in use.
        guard let mobile = state.battery.onBattery else { return "questionmark.circle" }
        guard mobile else { return "powerplug" }
        guard let value = state.battery.percent else { return "questionmark.circle" }
        let level = Int((Double(value) / 25).rounded()) * 25
        return "battery.\(level)percent"
    }

    var powerDescription: String {
        if let charge = state.battery.percent { return "\(powerSource), \(charge)%" }
        return state.battery.onBattery == true ? "От батареи, заряд неизвестен" : powerSource
    }

    // The effect of choosing a cutoff is known from the battery reading even
    // if the latest check of the system sleep setting failed.
    func unplugWarning(at level: Int) -> String? {
        guard state.mode == .active, state.battery.onBattery == false,
              let charge = state.battery.percent, charge <= level else { return nil }
        return "Если отключить питание, сеанс\u{00a0}завершится"
    }

    var cutoffAdvice: String? {
        guard state.mode == .active, state.battery.onBattery == true, let charge = state.battery.percent,
              let cutoff = thresholdMenu.firstWarning else { return nil }
        let limit = cutoff == Voyager.levels.upperBound ? "\(cutoff)%" : "от \(cutoff)%"
        return "Заряд \(charge)%. При пороге \(limit) сеанс завершится сразу."
    }

    // The error symbol takes precedence over the shield in the status item.
    var protectionWarning: String? {
        state.error == nil ? cutoffWarning : nil
    }

    // Reading the sleep setting and checking the battery are independent. An
    // active service can still enforce its confirmed cutoff during a read error.
    var cutoffWarning: String? {
        guard state.mode == .active, let level = state.threshold else { return nil }
        if state.battery.onBattery == false { return unplugWarning(at: level) }
        guard state.battery.onBattery == true, let charge = state.battery.percent else { return nil }
        if charge <= level { return "Достигнут порог защиты \(level)%" }
        // Give notice within one slider step. The service's cutoff stays unchanged.
        return charge - level <= 5 ? "При заряде \(level)% сеанс завершится" : nil
    }

    private static func seconds(until end: Date, at now: Date) -> Int {
        max(0, Int(ceil(end.timeIntervalSince(now))))
    }

    static func remaining(until end: Date, at now: Date) -> String {
        Countdown(total: seconds(until: end, at: now)).digits
    }

    static func spokenRemaining(until end: Date, at now: Date) -> String {
        let duration = Duration.seconds(seconds(until: end, at: now))
        let value = duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide)
            .locale(Locale(identifier: "ru")))
        return "До конца сеанса \(value)"
    }

    static func duration(_ minutes: Int) -> String {
        if minutes == 0 { return "Без таймера" }
        return minutes < 60 ? "\(minutes) мин" : "\(minutes / 60) ч"
    }

    static func repeatLabel(_ minutes: Int) -> String {
        "Ещё " + duration(minutes)
    }

    static func projectedEnd(for minutes: Int, at start: Date) -> String {
        start.addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened)
    }

    struct MenuTimer {
        let label: String
        let end: String
        let current: String?

        var detail: String { current.map { $0 + " → " + end } ?? "до " + end }
        var spokenDetail: String {
            current.map { "сейчас до " + $0 + ", после перезапуска до " + end } ?? "до " + end
        }
    }

    /// The checked menu item restarts the timer. Show the change from the
    /// confirmed deadline, without implying a change when both clocks agree.
    func menuTimer(for minutes: Int, at now: Date) -> MenuTimer? {
        guard state.mode == .normal || state.mode == .active, !sessionHasError, !checkingExpiry(at: now),
              minutes > 0, Voyager.presets.contains(minutes) else { return nil }
        let restart = selectedMinutes == minutes
        let label = restart ? "Заново на " + Self.duration(minutes)
            : Duration.seconds(minutes * 60)
                .formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(Locale(identifier: "ru")))
        let end = Self.projectedEnd(for: minutes, at: now)
        let current = restart ? deadline?.formatted(date: .omitted, time: .shortened) : nil
        return MenuTimer(label: label, end: end, current: current == end ? nil : current)
    }

    /// The selected button describes the running timer. Only an explicit restart uses a new end.
    func presetEnd(for minutes: Int, at now: Date) -> String? {
        guard minutes > 0 else { return nil }
        if selectedMinutes == minutes {
            guard let deadline, deadline > now else { return nil }
            return deadline.formatted(date: .omitted, time: .shortened)
        }
        // The service still counts down when the sleep-mode reading fails.
        // Only forecasts for starting a different timer become unavailable.
        guard !sessionHasError else { return nil }
        return Self.projectedEnd(for: minutes, at: now)
    }

    /// Compare the two clock readings at their displayed precision. The running
    /// timer keeps its exact deadline and the service still counts elapsed seconds.
    struct EndChange {
        let current: String
        let proposed: String
        let minutes: Int

        private var interval: String {
            let hours = abs(minutes) / 60
            let remainder = abs(minutes) % 60
            if hours == 0 { return "\(remainder) мин" }
            if remainder == 0 { return "\(hours) ч" }
            return "\(hours) ч \(remainder) мин"
        }

        var difference: String { "на " + interval + (minutes > 0 ? " позже" : " раньше") }
        var signedInterval: String { (minutes > 0 ? "+" : "−") + interval }

        // Two adjacent minute labels can be only a second apart.
        var showsInterval: Bool { abs(minutes) > 1 }

        var spokenDifference: String {
            let time = Duration.seconds(abs(minutes) * 60)
                .formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(Locale(identifier: "ru")))
            // Russian uses the accusative after «на», including «1 час 21 минуту».
            let interval = time.replacingOccurrences(of: "минута", with: "минуту")
            return "на " + interval + (minutes > 0 ? " позже" : " раньше")
        }
    }

    func endChange(for minutes: Int, at now: Date) -> EndChange? {
        guard state.mode == .active, !sessionHasError, state.minutes > 0, minutes > 0,
              Voyager.presets.contains(minutes), let deadline, deadline > now else { return nil }
        let proposed = now.addingTimeInterval(Double(minutes) * 60)
        let difference = Int(floor(proposed.timeIntervalSinceReferenceDate / 60)
                             - floor(deadline.timeIntervalSinceReferenceDate / 60))
        guard difference != 0 else { return nil }
        return EndChange(current: deadline.formatted(date: .omitted, time: .shortened),
                         proposed: proposed.formatted(date: .omitted, time: .shortened), minutes: difference)
    }

    /// The active preset and the restart shortcut act on the same timer.
    /// A preview can belong to either input while both targets are visible.
    func restartPreview(for target: PresetNavigation.Target?, at now: Date) -> String? {
        guard let minutes = selectedMinutes, let target else { return nil }
        switch target {
        case .pointer(let value), .keyboard(let value):
            guard value == minutes else { return nil }
        case .both(let key, let pointer):
            guard key == minutes || pointer == minutes else { return nil }
        }
        return endChange(for: minutes, at: now)?.proposed
    }

    func restartChangesDisplayedEnd(at now: Date) -> Bool {
        guard let minutes = selectedMinutes else { return false }
        return endChange(for: minutes, at: now) != nil
    }

    func actionLabel(for minutes: Int) -> String {
        if minutes == 0 {
            if selectedMinutes == 0 { return "Без таймера" }
            return state.mode == .active ? "Продолжить без таймера" : "Включить без таймера"
        }
        let verb = selectedMinutes == minutes ? "Перезапустить" : "Запустить"
        return verb + " на " + Self.duration(minutes)
    }
}
