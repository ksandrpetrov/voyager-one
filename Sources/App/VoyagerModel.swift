import AppKit
import SwiftUI
import Combine

extension NSAlert {
    // AppKit supports a single key equivalent per button. Keep Return on the
    // safe default and let Escape dismiss just this alert with the same result.
    static func isPlainEscape(_ event: NSEvent) -> Bool {
        event.charactersIgnoringModifiers == "\u{1b}" &&
            event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
    }

    func handleEscape(with button: NSButton) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak button] event in
            guard Self.isPlainEscape(event),
                  let button, let window = button.window, window.isKeyWindow, event.window === window else {
                return event
            }
            button.performClick(nil)
            return nil
        }
    }
}

/// Only the settings preview needs the status item's second-by-second updates.
@MainActor
final class MenuBarClock: ObservableObject {
    @Published var text = ""
}

@MainActor
final class VoyagerModel: ObservableObject {
    typealias MenuBarDisplay = AppVisibility.MenuBarDisplay
    let menuBarClock = MenuBarClock()
    private let preferences: UserDefaults?
    private static let languageKey = "VoyagerOne.Language"
    @Published var language: LanguagePreference = .system {
        didSet {
            guard language != oldValue else { return }
            preferences?.set(language == .system ? nil : language.rawValue, forKey: Self.languageKey)
            refreshLanguage()
        }
    }
    @Published private(set) var resolvedLanguage: InterfaceLanguage = .russian

    func refreshLanguage(preferredLanguages: [String] = Locale.preferredLanguages) {
        let resolved = language.resolve(preferredLanguages: preferredLanguages)
        L10n.language = resolved
        if resolved != resolvedLanguage { resolvedLanguage = resolved }
    }

    private static let displayKey = "VoyagerOne.MenuBarDisplay"
    private static let dockKey = "VoyagerOne.ShowInDock"
    private static let lidKey = "VoyagerOne.LidBehavior"
    @Published private var preferredLidBehavior: LidBehavior = .keepAwake

    var lidBehavior: LidBehavior {
        if managed || state.mode == .otherClient { return state.lidBehavior ?? .keepAwake }
        return preferredLidBehavior
    }

    var canChangeLidBehavior: Bool {
        guard !working, !terminating, !hasDialog, !awaitingTimerResult, batteryAtEditStart == nil,
              state.mode != .otherClient, state.mode != .recovering else { return false }
        return !managed || (installation == .ready && canStart)
    }

    var lidHint: String {
        if state.mode == .otherClient { return tr("lid.other") }
        if case .request(.changeLidBehavior) = activity { return tr("lid.wait") }
        if managed && !canChangeLidBehavior { return tr("lid.waitHint") }
        if state.mode == .external { return tr("lid.external") }
        if lidBehavior == .allowSleep {
            return tr("lid.openHelp")
        }
        return tr("lid.closedHelp")
    }

    func chooseLidBehavior(_ value: LidBehavior, from context: MenuContext) {
        guard canChangeLidBehavior, context == menuContext, value != lidBehavior else { return }
        if managed {
            perform(.changeLidBehavior(value))
        } else {
            saveLidBehavior(value)
        }
    }

    private func saveLidBehavior(_ value: LidBehavior) {
        preferences?.set(value.rawValue, forKey: Self.lidKey)
        preferredLidBehavior = value
    }
    @Published private(set) var visibility: AppVisibility
    var applyDockVisibility: ((Bool) -> Bool)?

    var menuBarDisplay: MenuBarDisplay {
        get { visibility.menuBar }
        set { setVisibility(visibility.settingMenuBar(newValue)) }
    }

    var showInDock: Bool {
        get { visibility.showInDock }
        set { setVisibility(visibility.settingDock(newValue)) }
    }

    private func setVisibility(_ next: AppVisibility) {
        guard next != visibility else { return }
        if showInDock != next.showInDock, applyDockVisibility?(next.showInDock) == false {
            alertMessage = AlertMessage(tr("error.dock"),
                                        tr("error.apply"))
            return
        }
        visibility = next
        preferences?.set(next.menuBar.rawValue, forKey: Self.displayKey)
        preferences?.set(next.showInDock, forKey: Self.dockKey)
    }

    @Published private(set) var state = Snapshot()
    @Published private(set) var installation = Installation.ready
    @Published private(set) var hasLegacyService = false
    @Published private(set) var activity: SessionActivity?
    var working: Bool { activity != nil }
    @Published private(set) var terminating = false
    @Published private(set) var awaitingTimerResult = false
    enum RetryState: Equatable { case idle, checking, failed(Date) }
    @Published private(set) var retryState = RetryState.idle
    private enum RetryIssue { case power, restoration }
    private var retryIssue: RetryIssue? {
        switch state.mode {
        case .unknown: return .power
        case .recovering: return .restoration
        default: return nil
        }
    }
    @Published var threshold: Int
    @Published var alertMessage: AlertMessage?
    // The sheet clears confirmation just before handing its reply to confirm(_:).
    // Only a new prompt can authorize a different service or sleep restriction.
    @Published var confirmation: Confirmation? {
        didSet { if confirmation != nil { confirmationInvalidated = false } }
    }
    private var confirmationInvalidated = false
    private lazy var controller = SessionController()
    private var timer: Timer?
    private var deadlineCheck: Timer?
    private var readingRevision: Int?
    private var revision = 0
    // A held edit must not become a fresh start on mouse-up. Keep the same
    // controls through start, edits and polling so keyboard focus survives.
    private(set) var finishedSessions = 0
    // The power reading can change while the user is still dragging.
    @Published private var batteryAtEditStart: Battery?
    private var preferredThreshold: Int
    private var interruption: String?
    var interruptedSessionNotice: String? { interruption.map(L10n.diagnostic) }
    // Keep our timer through restoration. Only a confirmed expiry can enable Repeat.
    private var repeatCandidate: Int?
    private var lastCheck = -TimeInterval.infinity
    private var settingsObserver: NSObjectProtocol?
    static let thresholdKey = "VoyagerOne.BatteryThreshold"

    struct AlertMessage {
        let title: String
        let detail: String

        init(_ title: String, _ detail: String) {
            self.title = title
            self.detail = L10n.diagnostic(detail)
        }

        init(for command: Command, detail: String, previousMinutes: Int? = nil) {
            self.detail = L10n.diagnostic(detail)
            switch command {
            case .begin(_, _, true): title = tr("error.transfer")
            case .begin(let minutes, _, _), .beginOpenLid(let minutes, _), .changeDuration(let minutes):
                if let previousMinutes, previousMinutes > 0 {
                    if minutes == 0 { title = tr("error.clearTimer") }
                    else if minutes == previousMinutes { title = tr("error.restart") }
                    else { title = tr("error.changeTimer") }
                } else {
                    title = minutes == 0 ? tr("error.startUntimed") : tr("error.startTimer")
                }
            case .threshold: title = tr("error.threshold")
            case .changeLidBehavior: title = tr("error.mode")
            case .allowExternalSleep: title = tr("error.allow")
            case .stop: title = tr("error.stop")
            case .status: title = tr("error.check")
            }
        }
    }

    enum Confirmation: Identifiable, Equatable {
        case transfer(threshold: Int)
        case release
        case remove(mode: Mode)
        var id: String { title }
        var destructive: Bool {
            if case .transfer = self { return false }
            return true
        }
        var title: String {
            switch self {
            case .transfer: return tr("confirm.transfer")
            case .release: return tr("confirm.allow")
            case .remove: return tr("confirm.remove")
            }
        }
        func detail(for presentation: SessionPresentation) -> String {
            if case .remove = self { return detail }
            return presentation.externalStatus + ". " + detail
        }
        var detail: String {
            switch self {
            case .transfer(let level): return tr("confirm.transferDetail") + tr("confirm.cutoff", level)
            case .release: return tr("confirm.allowDetail")
            case .remove(.external): return tr("confirm.removeExternal")
            case .remove(.unknown): return tr("confirm.removeUnknown")
            case .remove: return tr("confirm.removeDetail")
            }
        }
        var button: String {
            switch self {
            case .transfer: return tr("action.transfer")
            case .release: return tr("action.allow")
            case .remove: return tr("action.remove")
            }
        }
    }

    private var managed: Bool { state.mode == .active }

    init(defaults: UserDefaults = .standard) {
        preferences = defaults
        language = defaults.string(forKey: Self.languageKey).flatMap(LanguagePreference.init(rawValue:)) ?? .system
        preferredLidBehavior = defaults.string(forKey: Self.lidKey).flatMap(LidBehavior.init(rawValue:)) ?? .keepAwake
        let display = defaults.string(forKey: Self.displayKey).flatMap(MenuBarDisplay.init(rawValue:)) ?? .icon
        visibility = AppVisibility(menuBar: display, showInDock: defaults.object(forKey: Self.dockKey) as? Bool ?? true)
        let saved = defaults.integer(forKey: Self.thresholdKey)
        let level = Voyager.levels.contains(saved) ? saved : Voyager.defaultLevel
        preferredThreshold = level
        threshold = level
        refreshLanguage()
    }

    #if VOYAGER_PREVIEWS
    init(preview: Snapshot, working: Bool, installation: Installation = .ready, retryState: RetryState = .idle,
         activity: SessionActivity? = nil, hasLegacyService: Bool = false) {
        preferences = nil
        language = L10n.language == .russian ? .russian : .english
        resolvedLanguage = L10n.language
        visibility = AppVisibility()
        preferredThreshold = Voyager.defaultLevel
        self.installation = installation
        self.hasLegacyService = hasLegacyService
        state = preview
        self.activity = activity ?? (working ? .request(.status) : nil)
        self.retryState = retryState
        threshold = preview.threshold ?? Voyager.defaultLevel
        updateDeadlineCheck()
    }
    #endif

    func start(isVisible: @escaping @MainActor () -> Bool) {
        guard timer == nil else { return }
        refresh()
        let poll = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.state.needsStopBeforeQuit || isVisible() || Monotonic.now() - self.lastCheck > 30 {
                    self.refresh()
                }
            }
        }
        poll.tolerance = 0.3
        timer = poll
        // AppKit runs a separate tracking loop while a native menu is open.
        RunLoop.main.add(poll, forMode: .common)
        settingsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    func receive(_ snapshot: Snapshot, installation installed: Installation, for command: Command = .status) {
        let previousIssue = retryIssue
        // A restriction can disappear and be replaced before the user answers.
        // A matching final reading alone doesn't identify the original restriction.
        if confirmation != nil, installation != installed || !state.sameSleepContext(as: snapshot) {
            confirmationInvalidated = true
        }
        // A confirmed change can immediately end the session. In that case the
        // normal snapshot has no live threshold, but the new preference is valid.
        if case .threshold(let level, _) = command, snapshot.commandError(for: command) == nil {
            saveThreshold(level)
        }
        if case .changeLidBehavior(let target) = command, snapshot.mode == .active, snapshot.lidBehavior == target {
            saveLidBehavior(target)
        }
        defer {
            updateDeadlineCheck()
            if !canEditThreshold { batteryAtEditStart = nil }
            if batteryAtEditStart == nil { threshold = state.threshold ?? preferredThreshold }
            // A direct check can fail, but a retry for one problem must not
            // count as a failed retry for a different problem in the reply.
            if retryState == .checking, let issue = retryIssue, previousIssue == nil || previousIssue == issue {
                retryState = .failed(.now)
            } else if retryState != .idle, retryIssue == nil || retryIssue != previousIssue {
                retryState = .idle
            }
        }
        let current = snapshot
        if current.held || current.message != nil || installed == .otherUser {
            interruption = nil
        } else if managed && current.mode == .normal && command != .stop {
            interruption = "Сеанс прерван."
        }
        // A drag that began on a running session must not become a change to
        // the next session's preference if the service finishes it mid-gesture.
        if managed != (current.mode == .active) { batteryAtEditStart = nil }
        if managed && current.mode != .active { finishedSessions += 1 }
        // A slow restore can take several polls. Only carry a running timer into
        // recovery, never a duration from an earlier completion or another client.
        let restoring = current.mode == .recovering && (managed || state.mode == .recovering)
        let expired = current.mode == .normal && current.message == Snapshot.AutomaticStop.timer.rawValue
        if installed != .ready || command == .stop || !(restoring || expired) {
            repeatCandidate = nil
        } else if managed {
            repeatCandidate = installation == .ready && state.endsAt != nil ? state.minutes : nil
        }
        installation = installed
        state = current
    }

    // The local clock can expire during an outstanding status request. Retire
    // controls for that session, but only the service can confirm its outcome.
    private func updateDeadlineCheck() {
        let deadline = presentation.deadline
        let elapsed = deadline.map { $0 <= Date() } ?? false
        if awaitingTimerResult != elapsed { awaitingTimerResult = elapsed }
        guard timer != nil, let end = deadline, !elapsed else {
            deadlineCheck?.invalidate()
            deadlineCheck = nil
            return
        }
        if let check = deadlineCheck, check.isValid, abs(check.fireDate.timeIntervalSince(end)) < 0.1 { return }
        deadlineCheck?.invalidate()
        let fire = max(end, Date().addingTimeInterval(0.1))
        let check = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.updateDeadlineCheck()
                self?.refresh()
            }
        }
        deadlineCheck = check
        RunLoop.main.add(check, forMode: .common)
    }

    private static func localState(_ error: String? = nil) async -> Snapshot {
        await Task.detached {
            var result = Snapshot(battery: MacPower.battery(), error: error)
            do { result.mode = try MacPower.disabled() ? .external : .normal }
            catch { result.error = error.localizedDescription }
            SessionRecord.annotate(&result)
            SessionRecord.annotate(&result, at: SessionRecord.userLock)
            return result
        }.value
    }

    func refresh() {
        guard readingRevision != revision, !working, !terminating else { return }
        readStatus()
    }

    private func readStatus() {
        let current = revision
        readingRevision = current
        Task {
            defer {
                if readingRevision == current {
                    readingRevision = nil
                    if retryState == .checking { retryState = .idle }
                }
            }
            let snapshot = await controller.request(.status)
            guard current == revision else { return }
            let owner = Installer.legacyOwner()
            hasLegacyService = owner == getuid()
            // Always let a running session stop, even if an older installation
            // changes ownership while it is active.
            let installed: Installation = owner != nil && owner != getuid() && !snapshot.needsStopBeforeQuit
                ? .otherUser : .ready
            lastCheck = Monotonic.now()
            receive(snapshot, installation: installed)
        }
    }

    var presentation: SessionPresentation { SessionPresentation(state: state) }
    var hasDialog: Bool { confirmation != nil || alertMessage != nil }
    var canChange: Bool {
        !working && !terminating && !hasDialog && !awaitingTimerResult && installation == .ready && presentation.canControl
    }
    // The slider previews a choice. The dashboard, session menu and restarts
    // must use the level last reported by the running session.
    var sessionThreshold: Int { managed ? state.threshold ?? preferredThreshold : threshold }
    var startProblem: String? { state.battery.startProblem(at: sessionThreshold).map(L10n.diagnostic) }
    var canStart: Bool {
        canChange && !presentation.sessionHasError && startProblem == nil &&
            (state.mode != .external || lidBehavior == .keepAwake)
    }
    var canChooseDuration: Bool { canStart && (state.mode == .normal || managed) }
    var canToggle: Bool { managed ? canChange : canStart && state.mode == .normal }

    // Illustrate the preference only before a timer starts. A stopped clock,
    // another session or a warning needs its own explanation instead.
    var showsCountdownExample: Bool {
        menuBarDisplay == .countdown && canChooseDuration && presentation.deadline == nil &&
            notice == nil && protectionWarning == nil
    }

    func canChoose(_ minutes: Int) -> Bool {
        // A fixed timer can restart, but an unlimited session has no clock to reset.
        canChooseDuration && Voyager.presets.contains(minutes) &&
            !(minutes == 0 && presentation.selectedMinutes == 0)
    }

    /// Repeat is a new start with the current protection level. Never infer a
    /// duration from a generic notice, a manual stop or another client's timer.
    var repeatMinutes: Int? {
        guard let minutes = repeatCandidate, minutes > 0, canChoose(minutes), presentation.completion == .timer,
              presentation.sleepWarning == nil else { return nil }
        return minutes
    }

    var panelQuitTitle: String {
        if case .request(let request) = activity, request.start != nil { return tr("action.endAndQuit") }
        return state.needsStopBeforeQuit ? tr("action.endAndQuit") : tr("menu.quit")
    }

    // A menu can outlive a session, including a stop followed by a new timer
    // of the same length. Background status reads don't advance the revision.
    struct MenuContext: Equatable {
        let revision: Int
        let finishedSessions: Int
        let mode: Mode
        let selectedMinutes: Int?
        let installation: Installation
        let threshold: Int
        let lid: LidBehavior
    }

    var menuContext: MenuContext {
        MenuContext(revision: revision, finishedSessions: finishedSessions, mode: state.mode,
                    selectedMinutes: presentation.selectedMinutes, installation: installation,
                    threshold: sessionThreshold, lid: lidBehavior)
    }

    /// The status menu is built on demand. Only changes to the commands
    /// or their headings should dismiss it during a background check.
    struct QuickCommands: Equatable {
        let heading: String
        let canStop: Bool
        let durationTitle: String?
        let selectedMinutes: Int?
        let externalActions: [SessionPresentation.ExternalAction]
        let threshold: Int?
        let protectionWarning: String?

        var protectionTitle: String {
            tr("threshold.title") + (threshold.map { " · \($0)%" } ?? "")
        }
    }

    var quickCommands: QuickCommands {
        let duration = managed ? tr("action.duration") : tr("action.startSession")
        let external: [SessionPresentation.ExternalAction] = state.mode == .external && canChange
            ? (canStart ? SessionPresentation.ExternalAction.allCases : [.release]) : []
        return QuickCommands(heading: sessionMenuTitle, canStop: managed && canChange,
                             durationTitle: canChooseDuration ? duration : nil,
                             selectedMinutes: presentation.selectedMinutes, externalActions: external,
                             threshold: canEditThreshold && state.mode != .unknown ? sessionThreshold : nil,
                             protectionWarning: canEditThreshold ? menuProtectionWarning : nil)
    }

    var menuProtectionWarning: String? {
        if state.mode == .normal, state.battery.low(at: sessionThreshold) { return notice?.block }
        return protectionWarning
    }

    // The result adds context to the same set of available commands.
    var sessionMenuHeading: String {
        guard !terminating, !working, installation == .ready, let result = presentation.completionTitle else {
            return sessionMenuTitle
        }
        if state.battery.low(at: sessionThreshold), let charge = state.battery.percent {
            return result + tr("menu.charge", charge)
        }
        return result + " · " + sessionMenuTitle
    }

    /// Keep the native menu useful even with both windows closed.
    var sessionMenuTitle: String {
        if terminating { return tr("activity.quit") }
        if let activity { return pendingPreset?.title ?? activity.title }
        if awaitingTimerResult { return tr("activity.check") }
        if installation == .otherUser { return installation.label }
        switch state.mode {
        case .normal, .active:
            if presentation.sessionHasError { return tr("activity.check") }
            if state.battery.onBattery == nil { return tr("menu.powerUnknown") }
            if state.battery.incomplete { return tr("power.noLevel") }
            if state.battery.low(at: sessionThreshold), let charge = state.battery.percent {
                return tr("menu.battery", charge, sessionThreshold)
            }
            return managed ? presentation.menuDescription(at: .now) : presentation.headline
        case .otherClient: return tr("menu.other")
        case .external: return presentation.externalStatus
        case .unknown, .recovering: return presentation.headline
        }
    }

    func startLabel(for minutes: Int) -> String {
        presentation.actionLabel(for: minutes)
    }

    /// Share the same time labels between the window and the popover. While
    /// waiting for the service, keep only the current and requested timers.
    func presetEnd(for minutes: Int, at now: Date) -> String? {
        guard installation == .ready, !awaitingTimerResult,
              minutes == presentation.selectedMinutes || minutes == pendingPreset?.minutes || canChoose(minutes) else {
            return nil
        }
        return presentation.presetEnd(for: minutes, at: now)
    }

    /// Only preview a timer that can start now.
    func menuTimer(for minutes: Int, at now: Date) -> SessionPresentation.MenuTimer? {
        guard installation == .ready, canChoose(minutes),
              let timer = presentation.menuTimer(for: minutes, at: now) else { return nil }
        if minutes == repeatMinutes {
            return .init(label: SessionPresentation.repeatLabel(minutes), end: timer.end, current: nil)
        }
        return timer
    }

    /// An event describes the last session. A block explains why a new one can't start.
    struct Notice {
        let error: String?
        let event: String?
        let block: String?
        let warning: Bool

        var text: String { [error, event, block].compactMap { $0 }.joined(separator: " ") }
    }

    var notice: Notice? {
        guard state.mode != .unknown, state.mode != .recovering else { return nil }
        let block = installation != .otherUser && (state.mode == .normal || state.mode == .external)
            ? startProblem : nil
        let error = state.displayError
        let message = state.displayMessage ?? (state.mode == .normal ? interruptedSessionNotice : nil)
        // A failed sleep-mode read and unavailable battery protection are
        // independent. Keep both visible until their respective readings recover.
        let showEvent = state.error == nil || state.mode == .external ||
            (presentation.sessionHasError && state.battery.incomplete)
        let event = installation != .otherUser && showEvent && message != error ? message : nil
        guard state.error != nil || event != nil || block != nil else { return nil }
        let warning = state.error != nil || block != nil || (state.held && state.battery.incomplete)
        let showAdvice = block != nil && block != error && block != event
        return Notice(error: error, event: event,
                      block: showAdvice ? presentation.startAdvice(at: sessionThreshold) : nil, warning: warning)
    }

    /// A blocked timer has room for its explanation in place of the action heading.
    var durationNotice: Notice? {
        guard managed, !canChooseDuration, pendingPreset == nil, let notice, notice.warning else { return nil }
        return notice
    }

    func toggle(from context: MenuContext? = nil) {
        guard canToggle, context == nil || context == menuContext else { return }
        switch state.mode {
        case .normal: choose(0)
        case .active: stop()
        default: break
        }
    }

    func requestRelease() {
        guard canChange, state.mode == .external else { return }
        confirmation = .release
    }

    func retryCheck() {
        guard !working, !terminating, !hasDialog, retryState != .checking else { return }
        // A status request also retries pending restoration in the service.
        // Join an outstanding check instead of sending a second stop.
        retryState = .checking
        refresh()
    }

    // Both timer pickers can retain keyboard focus, even behind a menu. Notify
    // them on each explicit choice, including restarts of the same duration.
    let presetChosen = PassthroughSubject<Int, Never>()

    func choose(_ minutes: Int, from context: MenuContext? = nil) {
        guard canChoose(minutes), context == nil || context == menuContext else { return }
        presetChosen.send(minutes)
        if managed {
            perform(.changeDuration(minutes: minutes))
            return
        }
        let command: Command = lidBehavior == .allowSleep
            ? .beginOpenLid(minutes: minutes, threshold: sessionThreshold)
            : .begin(minutes: minutes, threshold: sessionThreshold, takeOver: false)
        perform(command)
    }

    func takeOver() {
        guard canStart, state.mode == .external else { return }
        confirmation = .transfer(threshold: threshold)
    }

    static let thresholdOptions = SessionPresentation.thresholdOptions

    func thresholdLabel(for value: Int) -> String {
        presentation.thresholdMenu.label(for: value)
    }

    func adjacentThreshold(increasing: Bool) -> Int? {
        guard canEditThreshold else { return nil }
        return increasing ? Self.thresholdOptions.first { $0 > threshold }
                          : Self.thresholdOptions.last { $0 < threshold }
    }

    var changingThreshold: Bool {
        if case .request(.threshold) = activity { return true }
        return false
    }

    // A threshold change reports its progress beside the battery controls.
    var sessionActivity: SessionActivity? { changingThreshold ? nil : activity }

    var pendingPreset: SessionPresentation.PendingPreset? {
        terminating ? nil : presentation.pendingPreset(for: sessionActivity)
    }

    /// Only the last confirmed cutoff applies while a slider edit or request is pending.
    var protectionWarning: String? {
        guard !terminating, sessionActivity == nil, !awaitingTimerResult, installation == .ready else { return nil }
        return presentation.cutoffWarning
    }

    var thresholdHelp: String {
        if state.mode == .recovering {
            return tr("threshold.futureHint", sessionThreshold)
        }
        if state.mode == .external {
            return tr("threshold.external")
        }
        return state.battery.protectionIssue.map(L10n.diagnostic) ??
            tr("threshold.hint", sessionThreshold)
    }

    struct ProtectionHint {
        let advice: String
        let warning: Bool
        let event: String?

        init(_ advice: String, _ warning: Bool, event: String? = nil) {
            self.advice = advice
            self.warning = warning
            self.event = event
        }

        // Keep the entire explanation available when the slider has focus.
        var text: String { [event, advice].compactMap { $0 }.joined(separator: "\n") }
    }

    var protectionHint: ProtectionHint {
        let battery = state.battery
        if awaitingTimerResult && managed {
            return ProtectionHint(tr("threshold.wait"), false)
        }
        if !showsThreshold {
            return ProtectionHint(installation == .otherUser ? tr("threshold.owner") :
                tr("threshold.checkOther"), false)
        }
        if state.mode == .recovering { return ProtectionHint(thresholdHelp, false) }
        if managed || state.mode == .otherClient, let issue = battery.protectionIssue {
            return ProtectionHint(L10n.diagnostic(issue), true)
        }
        if state.mode == .otherClient {
            return ProtectionHint(tr("threshold.changeOther"), false)
        }
        if managed {
            if changingThreshold, sessionThreshold != threshold {
                let confirmed = tr("threshold.confirmed", sessionThreshold)
                if let error = state.displayError { return ProtectionHint(confirmed + "\n" + error, true) }
                if let warning = presentation.protectionWarning {
                    return ProtectionHint(confirmed + "\n" + warning + ".", true)
                }
                return ProtectionHint(confirmed, false)
            }
            let immediate = battery.low(at: threshold)
            let unplug = presentation.unplugWarning(at: threshold)
            let advice = immediate ? tr("threshold.immediate") :
                unplug.map { $0 + "." } ?? presentation.cutoffAdvice
            if let error = state.displayError {
                return ProtectionHint([error, advice].compactMap { $0 }.joined(separator: "\n"), true)
            }
            if let advice { return ProtectionHint(advice, immediate || unplug != nil) }
        } else if state.mode == .normal || state.mode == .external || (state.mode == .unknown && state.error != nil) {
            // The service section describes a failed read or connection. The
            // battery section can still explain what prevents the next start.
            let event = state.mode == .normal && state.error == nil ? state.displayMessage : nil
            if let block = presentation.startAdvice(at: sessionThreshold) {
                if state.mode == .external {
                    let context = battery.incomplete ? tr("threshold.inactive") :
                        tr("threshold.noTakeover")
                    return ProtectionHint(context + block, true)
                }
                return ProtectionHint(block, true, event: event)
            }
            // Settings may be the only open window when a session ends mid-drag.
            if let event, installation == .ready {
                return ProtectionHint(tr("threshold.next", threshold), false, event: event)
            }
        }
        if state.mode == .external {
            return ProtectionHint(thresholdHelp, state.interruptedSession || battery.low(at: threshold))
        }
        return ProtectionHint(tr("threshold.onlyBattery"), false)
    }

    static var ownerInstruction: String { tr("service.owner") }

    private static func ownerDetail(for snapshot: Snapshot) -> String {
        snapshot.interruptedSession
            ? tr("service.interrupted") + ownerInstruction
            : Installation.otherUser.detail
    }

    struct RecoveryLink {
        let message: String
        let title: String
        var help: String { title + " (⌘1)" }
    }

    // Settings can be the only visible window. Offer a way back to an
    // available recovery action without silently issuing that command.
    var recoveryLink: RecoveryLink? {
        guard !terminating, !working, installation != .otherUser else { return nil }
        if state.interruptedSession {
            return RecoveryLink(message: presentation.externalStatus + tr("service.allowHint"),
                                title: tr("action.mainWindow"))
        }
        if state.mode == .unknown, let error = state.displayError {
            return RecoveryLink(message: error, title: tr("action.recheck"))
        }
        if state.mode == .recovering {
            return RecoveryLink(message: tr("service.ending"),
                                title: tr("action.recheck"))
        }
        return nil
    }

    /// A menu extra may be hidden. Keep the confirmed status visible, without
    /// presenting another client's session or a stale deadline as our own.
    var settingsSleepTitle: String {
        guard installation == .ready, state.error == nil, !terminating, !awaitingTimerResult,
              state.mode == .normal || managed else { return tr("settings.sleep") }
        if managed, lidBehavior == .allowSleep { return presentation.timerTitle ?? tr("session.untimed") }
        return presentation.menuDescription
    }

    var serviceDetail: String {
        if terminating { return tr("activity.quitting") }
        if let sessionActivity { return pendingPreset?.title ?? sessionActivity.title }
        if awaitingTimerResult && managed { return tr("activity.expired") }
        if installation == .otherUser { return Self.ownerDetail(for: state) }
        if let link = recoveryLink { return link.message + " " + link.help }
        switch state.mode {
        case .active:
            // The battery section already explains which reading is unavailable.
            if state.battery.incomplete, let error = state.displayError { return error }
            return hasLegacyService ? tr("service.endFirst") : installation.detail
        case .normal:
            let cause = presentation.completion == nil ? state.displayMessage : nil
            return presentation.sleepWarning ?? cause ?? interruptedSessionNotice ?? installation.detail
        case .external:
            let status = presentation.externalStatus + ". "
            return status + (hasLegacyService ? tr("service.removeExternal") : tr("external.quit"))
        case .unknown: return tr("activity.check")
        case .otherClient: return tr("service.other")
        case .recovering: return tr("service.wait")
        }
    }

    var showsThreshold: Bool {
        installation != .otherUser && (state.mode != .otherClient || state.threshold != nil)
    }

    var canEditThreshold: Bool {
        !working && !terminating && !hasDialog && !awaitingTimerResult && installation != .otherUser &&
            state.mode != .otherClient && state.mode != .recovering
    }

    // Only offer to change the preference when low charge blocks an otherwise
    // available start. A live session and an in-progress slider edit own their cutoff.
    var startThresholdReduction: SessionPresentation.ThresholdReduction? {
        guard state.mode == .normal, state.error == nil, canChange, batteryAtEditStart == nil,
              notice?.block != nil else { return nil }
        return presentation.thresholdReduction(from: sessionThreshold)
    }

    func applyThresholdReduction(_ shown: SessionPresentation.ThresholdReduction) {
        // A refresh between mouse-down and release may have changed either value.
        guard shown == startThresholdReduction else { return }
        chooseThreshold(shown.proposed)
    }

    func chooseThreshold(_ value: Int, from menu: SessionPresentation.ThresholdMenu? = nil) {
        guard canEditThreshold, Self.thresholdOptions.contains(value), value != threshold else { return }
        if let menu, menu != presentation.thresholdMenu { return }
        threshold = value
        commitThreshold(preventImmediateStop: menu != nil && !state.battery.low(at: value))
    }

    func editThreshold(_ editing: Bool) {
        if editing {
            batteryAtEditStart = canEditThreshold ? state.battery : nil
            return
        }
        // AppKit can deliver one last slider value after the session changed.
        guard let initial = batteryAtEditStart, canEditThreshold else {
            batteryAtEditStart = nil
            threshold = state.threshold ?? preferredThreshold
            return
        }
        // A warning that appeared during a gesture may never have been seen.
        let warned = initial.low(at: threshold) && state.battery.low(at: threshold)
        commitThreshold(preventImmediateStop: !warned)
    }

    private func commitThreshold(preventImmediateStop: Bool) {
        batteryAtEditStart = nil
        guard managed else {
            saveThreshold(threshold)
            return
        }
        guard threshold != state.threshold else { return }
        if preventImmediateStop {
            if let reason = MacPower.battery().unexpectedStop(at: threshold) {
                threshold = sessionThreshold
                alertMessage = AlertMessage(tr("error.thresholdUnchanged"), reason)
                refresh()
                return
            }
            perform(.threshold(threshold, preventImmediateStop: true))
        } else {
            perform(.threshold(threshold))
        }
    }

    private func saveThreshold(_ value: Int) {
        guard value != preferredThreshold else { return }
        preferredThreshold = value
        preferences?.set(value, forKey: Self.thresholdKey)
    }

    var canConfigure: Bool {
        !working && !terminating && !hasDialog && installation != .otherUser && !state.needsStopBeforeQuit &&
            state.mode != .otherClient && (state.mode != .unknown || state.error != nil)
    }

    func requestRemoval() {
        guard canConfigure, hasLegacyService else { return }
        confirmation = .remove(mode: state.mode)
    }

    // Power, service and session ownership can change while a sheet is open.
    // Explain why the confirmed action no longer matches, without changing its intent.
    private func changedConfirmation() {
        if installation == .otherUser {
            alertMessage = AlertMessage(installation.label, serviceDetail)
        } else if state.mode == .otherClient {
            alertMessage = AlertMessage(tr("error.otherSession"), tr("error.endOther"))
        } else if state.mode == .recovering {
            alertMessage = AlertMessage(tr("error.restoring"), tr("error.wait"))
        } else if state.mode == .external && confirmationInvalidated {
            alertMessage = AlertMessage(tr("error.disabled"), tr("error.sleepChanged"))
        } else {
            alertMessage = AlertMessage(tr("error.serviceChanged"), tr("error.tryAgain"))
        }
    }

    func confirm(_ action: Confirmation) {
        guard !working, !terminating, !hasDialog else { return }
        guard canConfigure else { changedConfirmation(); return }
        switch action {
        case .transfer, .release:
            guard state.mode == .external else {
                if state.mode == .normal { alertMessage = AlertMessage(tr("error.alreadyAllowed"), tr("error.canSleep")) }
                else { changedConfirmation() }
                return
            }
            guard installation == .ready, !confirmationInvalidated else { changedConfirmation(); return }
            if case .transfer(let level) = action {
                guard lidBehavior == .keepAwake else { changedConfirmation(); return }
                if let problem = state.battery.startProblem(at: level) {
                    alertMessage = AlertMessage(tr("error.cannotTransfer"), problem)
                    return
                }
                perform(.begin(minutes: 0, threshold: level, takeOver: true))
            } else {
                perform(.allowExternalSleep)
            }
        case .remove(let mode):
            guard hasLegacyService, !confirmationInvalidated, state.mode == mode else {
                alertMessage = Self.removalChanged
                return
            }
            removeLegacyService()
        }
    }

    private static var removalChanged: AlertMessage {
        AlertMessage(tr("error.notRemoved"), tr("error.settingsChanged"))
    }

    private func removeLegacyService() {
        activity = .remove
        revision += 1
        Task {
            let local = await Self.localState()
            guard state.sameSleepContext(as: local), Installer.legacyOwner() == getuid() else {
                finishOperation(Self.removalChanged)
                return
            }
            var failure: AlertMessage?
            do {
                try await Task.detached { try Installer.remove() }.value
                hasLegacyService = false
            } catch is CancellationError {
                // The user dismissed the system dialog.
            } catch {
                failure = AlertMessage(tr("error.service", tr("error.removeVerb")), error.localizedDescription)
            }
            finishOperation(failure)
        }
    }

    private var retainedThresholdDetail: String {
        tr("error.keptThreshold", preferredThreshold)
    }

    // Both an app sheet and the system authorization prompt can outlive the
    // restriction they describe. An external flag alone can't identify its owner.
    private func externalRequestProblem(for command: Command) async -> AlertMessage? {
        let current = await Task.detached { Installer.state() }.value
        let local = await Self.localState()
        if current == .otherUser { return AlertMessage(current.label, Self.ownerDetail(for: local)) }
        guard current == .ready, state.mode == .external, state.sameSleepContext(as: local) else {
            if local.mode == .normal {
                return AlertMessage(tr("error.alreadyAllowed"), tr("error.canSleep"))
            }
            if local.mode == .otherClient {
                return AlertMessage(tr("status.runningElsewhere"), tr("error.openOther"))
            }
            if current == .ready, local.mode == .external {
                let detail = local.interruptedSession
                    ? tr("error.interrupted")
                    : tr("error.unrelated")
                return AlertMessage(for: command, detail: detail + tr("error.checkSleep"))
            }
            return AlertMessage(for: command, detail: local.error ??
                tr("error.checkStatus"))
        }
        if case .begin(_, let level, _) = command, let problem = local.battery.startProblem(at: level) {
            return AlertMessage(for: command, detail: problem)
        }
        return nil
    }

    private func apply(_ command: Command) async -> AlertMessage? {
        switch command {
        case .allowExternalSleep, .begin(_, _, true):
            if let problem = await externalRequestProblem(for: command) { return problem }
            if terminating && command != .allowExternalSleep { return nil }
        default: break
        }
        let previousMinutes = presentation.selectedMinutes
        let snapshot = await controller.request(command)
        if snapshot.error == PowerAuthorization.cancelled, snapshot.mode != .recovering {
            var current = snapshot
            current.error = nil
            receive(current, installation: .ready, for: command)
            return nil
        }
        receive(snapshot, installation: .ready, for: command)
        if snapshot.mode != .recovering, let problem = snapshot.commandError(for: command) {
            // A failed edit doesn't block Quit if the service has already
            // confirmed that our session ended and sleep is allowed.
            if terminating, previousMinutes != nil, snapshot.mode == .normal { return nil }
            var detail = L10n.diagnostic(problem)
            if case .threshold = command, snapshot.mode == .normal {
                if let reason = snapshot.message, Snapshot.AutomaticStop(rawValue: reason) != nil {
                    detail = L10n.diagnostic(reason)
                }
                detail += "\n\n" + retainedThresholdDetail
            } else if case .changeLidBehavior = command, snapshot.mode == .normal {
                detail = L10n.diagnostic(snapshot.message ?? problem) + tr("error.keptMode")
            } else if case .changeDuration = command, snapshot.mode == .normal {
                let advice = presentation.startAdvice(at: sessionThreshold)
                    ?? tr("error.chooseAgain")
                detail = L10n.diagnostic(snapshot.message ?? problem) + " " + advice
            } else if case .changeDuration = command, snapshot.mode == .active {
                if let end = snapshot.endsAt, end > .now {
                    detail += tr("error.timerContinues")
                } else if snapshot.minutes == 0 {
                    detail += tr("error.sessionContinues")
                }
            }
            return AlertMessage(for: command, detail: detail, previousMinutes: previousMinutes)
        }
        return nil
    }

    private func perform(_ command: Command) {
        guard !working, !terminating, installation == .ready else { return }
        activity = .request(command)
        revision += 1
        #if !VOYAGER_PREVIEWS
        Task { finishOperation(await apply(command)) }
        #endif
    }

    private func finishOperation(_ failure: AlertMessage?) {
        activity = nil
        if terminating {
            // Only the reply tells us whether there is a lease to release.
            if state.needsStopBeforeQuit {
                stop()
                return
            }
            if failure == nil {
                controller.close()
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            terminating = false
            NSApp.reply(toApplicationShouldTerminate: false)
        }
        if let failure { alertMessage = failure }
        if state.mode != .recovering { refresh() }
    }

    func shouldQuit() -> NSApplication.TerminateReply {
        if terminating { return .terminateLater }
        terminating = true
        if working { return .terminateLater }
        guard state.needsStopBeforeQuit else {
            revision += 1
            controller.close()
            return .terminateNow
        }
        stop()
        return .terminateLater
    }

    private func stop() {
        guard !working else { return }
        activity = .request(.stop)
        revision += 1
        Task {
            let stopped = await controller.request(.stop)
            receive(stopped, installation: .ready, for: .stop)
            activity = nil
            guard terminating else {
                if stopped.mode != .recovering {
                    alertMessage = stopped.error.map { AlertMessage(for: .stop, detail: $0) }
                }
                if stopped.mode != .recovering { refresh() }
                return
            }
            guard stopped.error != nil || stopped.needsStopBeforeQuit else {
                controller.close()
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = tr("error.stop")
            alert.informativeText = stopped.displayError ?? tr("error.checkStatusHint")
            let stay = alert.addButton(withTitle: tr("action.stay"))
            if stopped.mode == .recovering {
                alert.informativeText += tr("error.quitWarning")
                let quit = alert.addButton(withTitle: tr("action.quitAnyway"))
                quit.hasDestructiveAction = true
            }
            let escape = alert.handleEscape(with: stay)
            let confirmed = alert.runModal() == .alertSecondButtonReturn
            if let escape { NSEvent.removeMonitor(escape) }
            if confirmed { controller.close() }
            terminating = confirmed
            NSApp.reply(toApplicationShouldTerminate: confirmed)
            guard !confirmed else { return }
            refresh()
        }
    }
}
