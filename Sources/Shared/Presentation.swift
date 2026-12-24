import Foundation

extension LidBehavior {
    var title: String {
        self == .allowSleep ? tr("lid.open") : tr("lid.closed")
    }

    var removeTimerHint: String {
        switch self {
        case .allowSleep: return tr("timer.clearOpenHint")
        case .keepAwake: return tr("timer.clearHint")
        }
    }
}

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

    var iconLocation: String {
        if menuBar == .hidden { return tr("icon.dockOnly") }
        return showInDock ? tr("icon.both") : tr("icon.menuOnly")
    }

    var dockHint: String {
        if !showInDock { return tr("dock.showHint") }
        if menuBar == .hidden { return tr("dock.moveHint") }
        return tr("dock.hideHint")
    }

    var detail: String {
        switch menuBar {
        case .hidden: return tr("icon.hiddenHint")
        case .countdown: return tr("icon.countdownHint")
        case .icon where !showInDock: return tr("icon.menuOnlyHint")
        case .icon: return tr("icon.clickHint")
        }
    }

    func detail(for session: SessionPresentation, at now: Date) -> String {
        guard menuBar == .countdown, let end = session.deadline, end > now else { return detail }
        if session.state.mode == .otherClient {
            return tr("icon.otherTimer")
        }
        if session.sessionHasError, let title = session.timerTitle {
            return title + tr("icon.countdownHidden")
        }
        return detail
    }

    /// Once the clock is visible, explain how to use the icon. With only one
    /// icon, explain where it will move, unless a missing clock needs explaining.
    func settingsHint(for session: SessionPresentation, at now: Date) -> String {
        if menuBar == .countdown,
           session.menuCountdown(at: now) != nil || (!showInDock && session.deadline == nil) {
            return settingMenuBar(.icon).detail
        }
        return detail(for: session, at: now)
    }
}

/// An action in progress is separate from the last confirmed state of the Mac.
enum SessionActivity: Equatable {
    case remove
    case request(Command)

    var title: String {
        switch self {
        case .remove: return tr("activity.remove")
        case .request(.begin(_, _, true)): return tr("activity.transfer")
        case .request(.begin(0, _, false)), .request(.beginOpenLid(0, _)): return tr("activity.untimed")
        case .request(.changeLidBehavior(let target)):
            return target == .allowSleep ? tr("activity.allowLidSleep")
                                         : tr("activity.keepAwake")
        case .request(.changeDuration(0)): return tr("activity.clearTimer")
        case .request(.begin(let minutes, _, false)), .request(.beginOpenLid(let minutes, _)),
             .request(.changeDuration(let minutes)):
            return tr("activity.timer", SessionPresentation.duration(minutes))
        case .request(.threshold(let level, _)): return tr("activity.threshold", level)
        case .request(.stop): return tr("activity.stop")
        case .request(.allowExternalSleep): return tr("activity.allow")
        case .request(.status): return tr("activity.check")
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
    // Identical charge and duration do not make a menu from an earlier session current.
    var thresholdRevision = 0
    var preferredThreshold: Int?

    // The timer belongs to the service even when the last power read failed.
    var sessionHasError: Bool {
        state.error != nil && (state.mode == .active || state.mode == .otherClient)
    }

    // A lock alone is not a report from the session's owner.
    var busyWithoutDetails: Bool {
        state.mode == .otherClient && state.journalBusy == true
    }

    var scene: Scene {
        if state.mode == .unknown || state.mode == .recovering || sessionHasError || busyWithoutDetails { return .neutral }
        return state.held ? .sunrise : .night
    }

    var readingSleepMode: Bool { state.mode == .unknown && state.error == nil }

    var headline: String {
        if state.mode == .recovering { return tr("status.ending") }
        if busyWithoutDetails { return tr("status.busy") }
        if sessionHasError { return tr("status.active") }
        if state.lidBehavior == .allowSleep, state.mode == .active || state.mode == .otherClient {
            return tr("status.awake")
        }
        switch scene {
        case .neutral: return state.error == nil ? tr("status.checking") : tr("status.unknown")
        case .night: return tr("status.allowed")
        case .sunrise: return tr("status.disabled")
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
        completion.map { L10n.diagnostic($0.rawValue).trimmingCharacters(in: .punctuationCharacters) }
    }

    var sleepWarning: String? { completionTitle == nil ? nil : state.sleepWarning.map(L10n.diagnostic) }

    var endLabel: String? {
        deadline.map { tr("time.until") + $0.formatted(date: .omitted, time: .shortened) }
    }

    var timerTitle: String? {
        deadline.map { (sessionHasError || state.lidBehavior == .allowSleep ? tr("time.timerUntil") : tr("time.disabledUntil")) +
            $0.formatted(date: .omitted, time: .shortened) }
    }

    func endLabel(at now: Date) -> String? {
        guard let deadline, let endLabel else { return nil }
        return Self.timedText(endLabel, endingAt: deadline, at: now)
    }

    func timerHeading(at now: Date, compact: Bool) -> String? {
        guard let deadline, let title = timerTitle else { return nil }
        guard Self.endsTomorrow(deadline, at: now) else { return title }
        return Self.tomorrow(compact ? endLabel ?? title : title)
    }

    /// The Dock takes a snapshot. Use a confirmed time, never a ticking value
    /// or the projected end of an action that hasn't happened yet.
    func dockSessionTitle(at now: Date) -> String? {
        guard state.mode == .active, !sessionHasError, !checkingExpiry(at: now) else { return nil }
        if state.lidBehavior == .allowSleep { return menuDescription }
        guard let deadline else { return tr("session.untimed") }
        return tr("time.timerUntil") + deadline.formatted(date: .omitted, time: .shortened)
    }

    /// The external flag says nothing about which other app might need it.
    var externalContext: String? {
        guard state.mode == .external else { return nil }
        return state.interruptedSession ? tr("session.interrupted") : tr("session.outside")
    }

    enum ExternalAction: CaseIterable {
        case release, transfer

        var title: String {
            switch self {
            case .release: return tr("action.allowPrompt")
            case .transfer: return tr("action.transferPrompt")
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
        state.interruptedSession ? tr("status.interrupted") : tr("status.external")
    }

    var menuDescription: String {
        if let error = state.displayError {
            return state.mode == .external ? externalStatus + ". " + error : error
        }
        switch state.mode {
        case .external: return externalStatus
        case .otherClient: return busyWithoutDetails ? headline : tr("status.other")
        case .active:
            if state.lidBehavior == .allowSleep {
                return (timerTitle ?? tr("timer.none")) + tr("status.lidOpen")
            }
            if let timerTitle { return timerTitle }
            return tr("status.untimed")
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
        return L10n.diagnostic(issue)
    }

    /// Only abbreviate the known protection message. Keep other diagnostics verbatim.
    var compactProtectionIssue: String? {
        guard protectionIssue != nil else { return nil }
        let reason = state.battery.onBattery == nil ? tr("power.unknown") : tr("power.noLevel")
        return reason + tr("power.noProtection")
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
           let reason = state.displayMessage ?? interruption, !reason.isEmpty {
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

        // A tabular font alone can't prevent a shift from 10 to 9.
        var minuteDigits: String { String(format: "%02d", minutes) }
        var secondDigits: String { String(format: "%02d", seconds) }
        private var minuteSecond: String { minuteDigits + ":" + secondDigits }

        var digits: String { String(format: "%02d:", hours) + minuteSecond }
        var compact: String { hours == 0 ? minuteSecond : "\(hours):" + minuteSecond }
    }

    func timeLeft(at now: Date) -> Countdown? {
        guard let deadline, deadline > now else { return nil }
        return Countdown(total: Self.seconds(until: deadline, at: now))
    }

    func countdown(at now: Date) -> String? { timeLeft(at: now)?.compact }

    func menuDescription(at now: Date) -> String {
        if let completion {
            let result = L10n.diagnostic(completion.rawValue) + " " + headline + "."
            return sleepWarning.map { result + " " + $0 } ?? result
        }
        if checkingExpiry(at: now) {
            return tr("timer.elapsed")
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
            title = tr("activity.clearTimer")
        } else if minutes > 0, minutes == selectedMinutes {
            title = tr("activity.restart", Self.duration(minutes))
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
        let revision: Int
        let mode: Mode
        let levels: [Int]
        let firstWarning: Int?

        func warning(for level: Int) -> (menu: String, step: String)? {
            guard let firstWarning, level >= firstWarning else { return nil }
            switch mode {
            case .active: return (tr("threshold.stop"), tr("threshold.stopNow"))
            case .normal: return (tr("threshold.startBlocked"), tr("threshold.noStart"))
            case .external: return (tr("threshold.transferBlocked"), tr("threshold.noTransfer"))
            default: return nil
            }
        }

        func label(for level: Int) -> String {
            "\(level)%" + (warning(for: level).map { " — " + $0.menu } ?? "")
        }
    }

    var thresholdMenu: ThresholdMenu {
        // The service accepts whole percentages. Keep the current cutoff visible
        // between presets without making it a new preset for future sessions.
        var levels = Self.thresholdOptions
        if let current = state.threshold ?? preferredThreshold,
           Voyager.levels.contains(current), !levels.contains(current) {
            levels.insert(current, at: levels.firstIndex { $0 > current } ?? levels.endIndex)
        }
        return ThresholdMenu(revision: thresholdRevision, mode: state.mode, levels: levels,
                             firstWarning: levels.first(where: state.battery.low(at:)))
    }

    func thresholdStepWarning(at level: Int) -> String? {
        // A plugged-in Mac is safe to adjust now, but unplugging can end the session.
        unplugWarning(at: level) ?? thresholdMenu.warning(for: level)?.step
    }

    struct ThresholdReduction: Hashable {
        let current: Int
        let proposed: Int

        var title: String { tr("threshold.lowerTo", proposed) }
        var reason: String { tr("threshold.required", current) }
        var hint: String {
            tr("threshold.changeHint", current, proposed)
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
            return state.battery.startProblem(at: threshold).map(L10n.diagnostic)
        }
        return tr("threshold.advice", reduction.proposed)
    }

    var powerSource: String {
        switch state.battery.onBattery {
        case true: return tr("power.battery")
        case false: return tr("power.ac")
        default: return tr("power.unknown")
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
        return state.battery.onBattery == true ? tr("power.noCharge") : powerSource
    }

    // The effect of choosing a cutoff is known from the battery reading even
    // if the latest check of the system sleep setting failed.
    func unplugWarning(at level: Int) -> String? {
        guard state.mode == .active, state.battery.onBattery == false,
              let charge = state.battery.percent, charge <= level else { return nil }
        return tr("power.unplug")
    }

    var cutoffAdvice: String? {
        guard state.mode == .active, state.battery.onBattery == true, let charge = state.battery.percent,
              let cutoff = thresholdMenu.firstWarning else { return nil }
        let limit = cutoff == Voyager.levels.upperBound ? "\(cutoff)%" : tr("threshold.atLeast", cutoff)
        return tr("threshold.cutoffAdvice", charge, limit)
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
        if charge <= level { return tr("threshold.reached", level) }
        // Give notice within one slider step. The service's cutoff stays unchanged.
        return charge - level <= 5 ? tr("threshold.near", level) : nil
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
            .locale(L10n.language.locale))
        return tr("time.remaining", value)
    }

    static func duration(_ minutes: Int) -> String {
        if minutes == 0 { return tr("timer.none") }
        return minutes < 60 ? tr("time.minutes", minutes) : tr("time.hours", minutes / 60)
    }

    static func repeatLabel(_ minutes: Int) -> String {
        tr("timer.repeat") + duration(minutes)
    }

    // Use local day boundaries. During a clock change, a later instant can
    // have an earlier time of day without crossing midnight.
    private static func endsTomorrow(_ end: Date, at now: Date) -> Bool {
        let calendar = Calendar.autoupdatingCurrent
        guard end > now, let midnight = calendar.dateInterval(of: .day, for: now)?.end else { return false }
        return end >= midnight && calendar.isDate(end, inSameDayAs: midnight)
    }

    private static func tomorrow(_ text: String) -> String { tr("time.tomorrow", text) }

    static func timedText(_ text: String, endingAt end: Date, at now: Date) -> String {
        endsTomorrow(end, at: now) ? tomorrow(text) : text
    }

    private static func projectedDeadline(for minutes: Int, at start: Date) -> Date {
        start.addingTimeInterval(Double(minutes) * 60)
    }

    // The timed presets are sorted. Name the first one that crosses the local
    // day boundary once above the group, leaving room for AM/PM in each button.
    static func presetEndHeading(at now: Date) -> String {
        let timed = Voyager.presets.dropFirst()
        guard let first = timed.first(where: { endsTomorrow(projectedDeadline(for: $0, at: now), at: now) }) else {
            return tr("timer.endTimes")
        }
        if first == timed.first { return tr("timer.endsTomorrow") }
        if first == timed.last { return tr("timer.lastTomorrow", duration(first)) }
        return tr("timer.fromTomorrow", duration(first))
    }

    // Crossing a clock change, a range like 1:55–1:10 would be misleading.
    // The duration and the exact local end are still useful on their own.
    static func projectedStart(for minutes: Int, at now: Date, in zone: TimeZone = .autoupdatingCurrent) -> String? {
        let end = projectedDeadline(for: minutes, at: now)
        guard zone.secondsFromGMT(for: now) == zone.secondsFromGMT(for: end) else { return nil }
        return now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone))
    }

    // Keep clocks inside the narrow buttons short. Describe the day in
    // their previews, spoken feedback and the confirmed session heading.
    static func projectedEnd(for minutes: Int, at start: Date, includingDay: Bool = false) -> String {
        let end = projectedDeadline(for: minutes, at: start)
        let clock = end.formatted(date: .omitted, time: .shortened)
        return includingDay ? timedText(clock, endingAt: end, at: start) : clock
    }

    struct MenuTimer {
        let label: String
        let end: String
        let current: String?

        // The menu shows one comparison per line. Only the proposed end
        // needs a day suffix, even when both clocks fall after midnight.
        func showingDay(for minutes: Int, at now: Date) -> Self {
            let finish = SessionPresentation.projectedDeadline(for: minutes, at: now)
            let title = SessionPresentation.timedText(end, endingAt: finish, at: now)
            return Self(label: label, end: title, current: current)
        }

        var detail: String { current.map { $0 + " → " + end } ?? tr("time.untilLower") + end }
        var spokenDetail: String {
            current.map { tr("time.current") + $0 + tr("time.restarted") + end } ?? tr("time.untilLower") + end
        }
    }

    /// The checked menu item restarts the timer. Show the change from the
    /// confirmed deadline, without implying a change when both clocks agree.
    func menuTimer(for minutes: Int, at now: Date) -> MenuTimer? {
        guard state.mode == .normal || state.mode == .active, !sessionHasError, !checkingExpiry(at: now),
              minutes > 0, Voyager.presets.contains(minutes) else { return nil }
        let restart = selectedMinutes == minutes
        let label = restart ? tr("timer.restart") + Self.duration(minutes)
            : Duration.seconds(minutes * 60)
                .formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(L10n.language.locale))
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
            if hours == 0 { return tr("time.minutes", remainder) }
            if remainder == 0 { return tr("time.hours", hours) }
            return tr("time.interval", hours, remainder)
        }

        var difference: String { tr(minutes > 0 ? "time.later" : "time.earlier", interval) }
        var signedInterval: String { (minutes > 0 ? "+" : "−") + interval }

        // Two adjacent minute labels can be only a second apart.
        var showsInterval: Bool { abs(minutes) > 1 }

        var spokenDifference: String {
            let time = Duration.seconds(abs(minutes) * 60)
                .formatted(.units(allowed: [.hours, .minutes], width: .wide).locale(L10n.language.locale))
            // Russian uses the accusative after «на», including «1 час 21 минуту».
            let interval = L10n.language == .russian ? time.replacingOccurrences(of: "минута", with: "минуту") : time
            return tr(minutes > 0 ? "time.later" : "time.earlier", interval)
        }
    }

    func endChange(for minutes: Int, at now: Date, includingDay: Bool = false) -> EndChange? {
        guard state.mode == .active, !sessionHasError, state.minutes > 0, minutes > 0,
              Voyager.presets.contains(minutes), let deadline, deadline > now else { return nil }
        let proposed = Self.projectedDeadline(for: minutes, at: now)
        let difference = Int(floor(proposed.timeIntervalSinceReferenceDate / 60)
                             - floor(deadline.timeIntervalSinceReferenceDate / 60))
        guard difference != 0 else { return nil }
        let current = deadline.formatted(date: .omitted, time: .shortened)
        let clock = proposed.formatted(date: .omitted, time: .shortened)
        // The heading already identifies the running timer's day. In a
        // comparison only call out a change of day, in either direction.
        let target: String
        if includingDay, !Calendar.autoupdatingCurrent.isDate(deadline, inSameDayAs: proposed) {
            target = Self.endsTomorrow(proposed, at: now)
                ? Self.tomorrow(clock) : tr("time.today", clock)
        } else {
            target = clock
        }
        return EndChange(current: current, proposed: target, minutes: difference)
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
            if selectedMinutes == 0 { return tr("timer.none") }
            return state.mode == .active ? tr("timer.continue") : tr("timer.startUntimed")
        }
        return tr(selectedMinutes == minutes ? "timer.restartFor" : "timer.startFor", Self.duration(minutes))
    }
}
