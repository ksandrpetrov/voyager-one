import AppKit
import SwiftUI
import Combine

extension LidBehavior {
    var help: String {
        switch self {
        case .allowSleep:
            return tr("lid.openHelp")
        case .keepAwake:
            return tr("lid.closedHelp")
        }
    }
}

extension NSAlert {
    // AppKit supports a single key equivalent per button. Keep Return on the
    // safe default and let Escape dismiss just this alert with the same result.
    static func isPlainEscape(_ event: NSEvent) -> Bool {
        event.charactersIgnoringModifiers == "\u{1b}" &&
            event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
    }

    // A held menu key can repeat into a newly presented sheet. A decision
    // needs a fresh press, while arrows and Tab should keep navigating.
    static func isRepeatedActionKey(_ event: NSEvent) -> Bool {
        guard event.isARepeat else { return false }
        switch event.charactersIgnoringModifiers {
        case "\r", "\u{3}", " ", "\u{1b}": return true
        default: return false
        }
    }

    func monitorActionKeys(escape button: NSButton) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak button] event in
            guard let button, let window = button.window, window.isKeyWindow, event.window === window else {
                return event
            }
            if Self.isRepeatedActionKey(event) { return nil }
            guard Self.isPlainEscape(event) else { return event }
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
        if let activity, case .request(.changeLidBehavior) = activity { return activity.title }
        if managed && !canChangeLidBehavior { return tr("lid.waitHint") }
        if state.mode == .external { return tr("lid.external") }
        return lidBehavior.help
    }

    func chooseLidBehavior(_ value: LidBehavior, from context: MenuContext) {
        guard canChangeLidBehavior, context.lidTarget == menuContext.lidTarget, value != lidBehavior else { return }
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

    // A failed activation policy change presents a sheet. Don't compete with
    // an open dialog or a pending command that can report its own failure.
    var canChangeVisibility: Bool { !hasDialog && !working && !terminating }

    private func setVisibility(_ next: AppVisibility) {
        guard canChangeVisibility, next != visibility else { return }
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
    private var startPowerSource: (() -> Battery)?
    private var timer: Timer?
    private var deadlineCheck: Timer?
    private var readingRevision: Int?
    private var refreshAfterRead = false
    private var sampledPowerDuringRead = false
    private var revision = 0
    // A held edit must not become a fresh start on mouse-up. Keep the same
    // controls through start, edits and polling so keyboard focus survives.
    private(set) var finishedSessions = 0
    private(set) var controlRevision = 0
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
    // End the simulated request so a second interaction can use the same window.
    func completePreviewRequest(_ expected: Command) {
        precondition(activity == .request(expected) && !hasDialog, "Unexpected session request")
        activity = nil
    }

    init(preview: Snapshot, working: Bool, installation: Installation = .ready, retryState: RetryState = .idle,
         activity: SessionActivity? = nil, hasLegacyService: Bool = false,
         startPowerSource: (() -> Battery)? = nil) {
        self.startPowerSource = startPowerSource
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
        startPowerSource = { MacPower.battery() }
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
        ) { [weak self] _ in Task { @MainActor in self?.refreshForInteraction() } }
    }

    func receive(_ snapshot: Snapshot, installation installed: Installation, for command: Command = .status,
                 completingRetry: Bool = true) {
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
                // A failed poll already in progress when Retry was pressed isn't its result.
                if completingRetry { retryState = .failed(.now) }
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
        // Retire controls on a change of ownership, even if the next session
        // has exactly the same timer, battery reading and warning labels.
        if !state.sameSleepContext(as: current) || installation != installed {
            controlRevision += 1
            batteryAtEditStart = nil
        }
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
                self?.refresh(requireFreshSample: true)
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

    // Power may have changed while the windows were closed or the Mac was
    // asleep. Update idle controls before the first frame. Only the session controller
    // can confirm ownership and the outcome of an active session.
    func refreshForInteraction() {
        refreshStartPower()
        if timer != nil { refresh(requireFreshSample: true) }
    }

    func refreshStartPower(using read: (() -> Battery)? = nil) {
        guard state.mode == .normal || state.mode == .external, canChange,
              let read = read ?? startPowerSource else { return }
        let battery = read()
        // Even an unchanged reading can be newer than a pending service reply.
        if readingRevision == revision { sampledPowerDuringRead = true }
        if state.battery != battery { state.battery = battery }
    }

    func refresh(requireFreshSample: Bool = false) {
        guard !working, !terminating else { return }
        if readingRevision == revision {
            // The outstanding reply can predate an opening, wake or timer
            // expiry. Coalesce these events without queuing routine polls.
            if requireFreshSample { refreshAfterRead = true }
            return
        }
        readStatus()
    }

    private func readStatus() {
        let current = revision
        readingRevision = current
        Task {
            defer {
                if readingRevision == current {
                    readingRevision = nil
                    if revision != current, retryState == .checking { retryState = .idle }
                    // A successful reply clears the retry. If the same issue remains,
                    // start one fresh check, coalescing any wake or window refresh.
                    if revision == current, refreshAfterRead || retryState == .checking { refresh() }
                }
            }
            guard current == revision else { return }
            // Requests made before the first sample (including launch) are covered by this read.
            refreshAfterRead = false
            sampledPowerDuringRead = false
            let startedForRetry = retryState == .checking
            var snapshot = await controller.request(.status)
            guard current == revision else { return }
            let owner = Installer.legacyOwner()
            let legacyService = owner == getuid()
            if hasLegacyService != legacyService, case .remove = confirmation {
                confirmationInvalidated = true
            }
            hasLegacyService = legacyService
            // Always let a running session stop, even if an older installation
            // changes ownership while it is active.
            let installed: Installation = owner != nil && owner != getuid() && !snapshot.needsStopBeforeQuit
                ? .otherUser : .ready
            // Preserve the session result. A local check during a pending
            // request needs fresh power data, without a second status request.
            if refreshAfterRead || sampledPowerDuringRead,
               snapshot.mode == .normal || snapshot.mode == .external, let startPowerSource {
                snapshot.battery = startPowerSource()
            }
            lastCheck = Monotonic.now()
            receive(snapshot, installation: installed, completingRetry: startedForRetry)
        }
    }

    var presentation: SessionPresentation {
        SessionPresentation(state: state, thresholdRevision: controlRevision, preferredThreshold: sessionThreshold)
    }
    var hasDialog: Bool { confirmation != nil || alertMessage != nil }
    var canChange: Bool {
        !working && !terminating && !hasDialog && !awaitingTimerResult && installation == .ready && presentation.canControl
    }
    // The slider previews a choice. The dashboard, session menu and restarts
    // must use the level last reported by the running session.
    var sessionThreshold: Int { managed ? state.threshold ?? preferredThreshold : threshold }
    var startProblem: String? { state.battery.startProblem(at: sessionThreshold).map(L10n.diagnostic) }
    var canStart: Bool {
        // Only a live session already has a confirmed cutoff while the slider moves.
        (managed || batteryAtEditStart == nil) && canChange && !presentation.sessionHasError && startProblem == nil &&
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

    /// The outcome stays visible even if a dialog or a low battery disables Repeat.
    var completionHeader: (title: String, symbol: String)? {
        guard notice?.event != nil, let title = presentation.completionTitle,
              let outcome = presentation.completion else { return nil }
        if presentation.sleepWarning != nil || state.interruptedSession {
            return (title, presentation.statusSymbol)
        }
        switch outcome {
        case .battery:
            return (title, "checkmark.shield")
        case .timer:
            guard let minutes = repeatCandidate, minutes > 0, Voyager.presets.contains(minutes) else {
                return (title, "checkmark.circle")
            }
            return (tr("timer.completedDuration", SessionPresentation.duration(minutes)), "checkmark.circle")
        }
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

    // A Dock menu can outlive a change of owner or service, even if the
    // next poll looks identical to the first. Ordinary polls keep it usable.
    struct SessionContext: Hashable {
        let revision: Int
        let controlRevision: Int
        let mode: Mode
        let selectedMinutes: Int?
        let installation: Installation
        let threshold: Int
        let lid: LidBehavior
    }

    struct MenuContext: Hashable {
        let session: SessionContext
        let canChooseDuration: Bool

        // Losing a battery reading can block a start or a timer edit. It
        // does not change which session Stop ends or an idle lid preference.
        enum Target: Hashable {
            case session(SessionContext)
            case duration(MenuContext)
        }

        var toggleTarget: Target { session.mode == .active ? .session(session) : .duration(self) }
        var lidTarget: Target { session.mode == .active ? .duration(self) : .session(session) }
    }

    var menuContext: MenuContext {
        let session = SessionContext(revision: revision, controlRevision: controlRevision, mode: state.mode,
                                     selectedMinutes: presentation.selectedMinutes, installation: installation,
                                     threshold: sessionThreshold, lid: lidBehavior)
        return MenuContext(session: session, canChooseDuration: canChooseDuration)
    }

    /// The status menu is built on demand. Only changes to the commands
    /// or their headings should dismiss it during a background check.
    struct QuickCommands: Equatable {
        let heading: String
        let canStop: Bool
        // The Session menu keeps its checkmark even when a change is unavailable.
        let lid: LidBehavior?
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
        let duration = managed ? tr("action.duration") :
            (lidBehavior == .allowSleep ? tr("action.startOpen") : tr("action.startSession"))
        let external: [SessionPresentation.ExternalAction] = state.mode == .external && canChange
            ? (canStart ? SessionPresentation.ExternalAction.allCases : [.release]) : []
        return QuickCommands(heading: sessionMenuTitle, canStop: managed && canChange,
                             lid: canChange && !presentation.sessionHasError ? lidBehavior : nil,
                             durationTitle: canChooseDuration ? duration : nil,
                             selectedMinutes: presentation.selectedMinutes, externalActions: external,
                             threshold: canEditThreshold && state.mode != .unknown ? sessionThreshold : nil,
                             protectionWarning: canEditThreshold ? menuProtectionWarning : nil)
    }

    var canChooseLidFromMenu: Bool {
        canChangeLidBehavior && quickCommands.lid != nil
    }

    // External power permits starting now, even when unplugging would end that session.
    var startPowerWarning: String? {
        guard state.mode == .normal, state.error == nil, canChange,
              state.battery.onBattery == false, let charge = state.battery.percent,
              charge <= sessionThreshold else { return nil }
        return tr("power.acStart", sessionThreshold)
    }

    // The menu can also contain a nonstandard current level. Only mark
    // selectable slider steps, including a step equal to the charge.
    var firstStoppingThreshold: Int? {
        guard state.mode == .active, canEditThreshold else { return nil }
        return Self.thresholdOptions.first(where: state.battery.low(at:))
    }

    var menuProtectionWarning: String? {
        if state.mode == .normal, state.battery.low(at: sessionThreshold) { return notice?.block }
        return startPowerWarning ?? protectionWarning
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
            if !managed, lidBehavior == .allowSleep { return tr("menu.openLidMode", lidBehavior.title) }
            return managed ? presentation.menuDescription(at: .now) : presentation.headline
        case .otherClient: return presentation.busyWithoutDetails ? presentation.headline : tr("menu.other")
        case .external: return presentation.externalStatus
        case .unknown, .recovering: return presentation.headline
        }
    }

    func startLabel(for minutes: Int) -> String {
        presentation.actionLabel(for: minutes)
    }

    /// A lid or cutoff edit leaves the timer intact. Keep its labels in place
    /// without enabling commands, pointer previews or menu shortcuts.
    var showsTimerChoices: Bool {
        if canChooseDuration { return true }
        guard managed, installation == .ready, !terminating, !hasDialog, !awaitingTimerResult,
              !presentation.sessionHasError, startProblem == nil else { return false }
        switch activity {
        case .request(.changeLidBehavior): return true
        case .request(.threshold(let level, _)): return !state.battery.low(at: level)
        default: return false
        }
    }

    /// During a timer change show only the confirmed and requested times.
    func presetEnd(for minutes: Int, at now: Date) -> String? {
        guard installation == .ready, !awaitingTimerResult,
              minutes == presentation.selectedMinutes || minutes == pendingPreset?.minutes ||
                (showsTimerChoices && Voyager.presets.contains(minutes)) else {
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

    var untimedDescription: String {
        if lidBehavior == .allowSleep { return tr("lid.untimedOpen") }
        return tr("lid.untimedClosed")
    }

    /// The switch and the infinity button start the same untimed session.
    var untimedStartHint: String {
        return lidBehavior == .allowSleep ? tr("switch.startOpen")
                                         : tr("switch.startClosed")
    }

    /// Keep the infinity button in place while a timer edit awaits confirmation.
    /// A stop or an expired timer has no countdown to remove.
    var showsRemoveTimerLabel: Bool {
        presentation.deadline != nil && !awaitingTimerResult && (showsTimerChoices || pendingPreset != nil)
    }

    /// The heading also has to fit a restart, repeat or pending timer request.
    var showsEndTimeLabel: Bool {
        installation == .ready && showsTimerChoices && (presentation.selectedMinutes ?? 0) == 0 && repeatMinutes == nil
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
        guard canToggle else { return }
        if let context, context.toggleTarget != menuContext.toggleTarget { return }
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
        guard validateStartPower(for: command) else { return }
        perform(command)
    }

    func takeOver() {
        guard canStart, state.mode == .external else { return }
        let command = Command.begin(minutes: 0, threshold: threshold, takeOver: true)
        guard validateStartPower(for: command) else { return }
        confirmation = .transfer(threshold: threshold)
    }

    // Power may change while a menu is open or a button is held. Check before
    // starting a session or offering a takeover. Releasing a restriction is always independent.
    private func validateStartPower(for command: Command) -> Bool {
        guard let reason = currentStartProblem(at: sessionThreshold) else { return true }
        alertMessage = AlertMessage(for: command, detail: reason)
        return false
    }

    // A user can reconnect power while the confirmation sheet is open.
    // Recheck the cutoff they accepted, even if the last poll blocked starting.
    private func currentStartProblem(at level: Int) -> String? {
        refreshStartPower()
        return state.battery.startProblem(at: level)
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

    enum SessionStatusRow { case toggle, lid }

    /// Show each message once. An unverified lid setting gives way to the status
    /// line in the panel, even when the user can still stop the current session.
    func sessionStatusRow(compact: Bool) -> SessionStatusRow? {
        if terminating || awaitingTimerResult || presentation.sessionHasError {
            if compact { return .lid }
            return canToggle ? nil : .toggle
        }
        if let activity = sessionActivity, pendingPreset == nil {
            return compact && activity != .request(.stop) ? .lid : .toggle
        }
        if compact { return presentation.readingSleepMode ? .lid : nil }
        return notice?.block == nil ? nil : .toggle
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
            if presentation.busyWithoutDetails {
                return ProtectionHint(tr("threshold.busy"), false)
            }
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
            if let startPowerWarning {
                return ProtectionHint(startPowerWarning + ".", true, event: event)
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

    private static var busyServiceHint: String {
        tr("service.busyHint")
    }

    // Keep sleep and battery warnings independent while a session is active.
    enum ServiceNoteKind { case ready, session, information, progress, warning }

    var settingsServiceNote: (text: String, kind: ServiceNoteKind) {
        if terminating || sessionActivity != nil || (managed && awaitingTimerResult) {
            return (serviceDetail, .progress)
        }
        if let link = recoveryLink {
            return (link.message, state.mode == .recovering ? .progress : .warning)
        }
        if installation == .ready, let warning = presentation.sleepWarning {
            return (warning, .warning)
        }
        if state.interruptedSession ||
            (managed && state.battery.incomplete && state.error != nil) {
            return (serviceDetail, .warning)
        }
        if installation == .ready, managed, state.error == nil {
            let effect = lidBehavior == .allowSleep ? tr("service.lidOpen") : lidBehavior.help
            return (effect, .session)
        }
        if installation == .ready, state.mode == .normal, state.error == nil, interruptedSessionNotice == nil {
            return (serviceDetail, .ready)
        }
        return (serviceDetail, .information)
    }

    private static var finishBeforeRemoval: String { tr("service.endFirst") }

    var removalHelp: String {
        if managed { return Self.finishBeforeRemoval }
        return canConfigure ? Confirmation.remove(mode: state.mode).detail : serviceDetail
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
            if hasLegacyService { return Self.finishBeforeRemoval }
            return lidBehavior == .allowSleep ? tr("service.lidOpen") : lidBehavior.help
        case .normal:
            let cause = presentation.completion == nil ? state.displayMessage : nil
            return presentation.sleepWarning ?? cause ?? interruptedSessionNotice ?? installation.detail
        case .external:
            let status = presentation.externalStatus + ". "
            return status + (hasLegacyService ? tr("service.removeExternal") : tr("external.quit"))
        case .unknown: return tr("activity.check")
        case .otherClient:
            if presentation.busyWithoutDetails { return Self.busyServiceHint }
            return tr("service.other")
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

    // A saved preference may unblock a start or a handoff, never change a live session.
    private var availableReduction: SessionPresentation.ThresholdReduction? {
        guard state.error == nil, canChange, batteryAtEditStart == nil,
              notice?.block != nil else { return nil }
        return presentation.thresholdReduction(from: sessionThreshold)
    }

    var startThresholdReduction: SessionPresentation.ThresholdReduction? {
        state.mode == .normal ? availableReduction : nil
    }

    var transferThresholdReduction: SessionPresentation.ThresholdReduction? {
        state.mode == .external && lidBehavior == .keepAwake ? availableReduction : nil
    }

    func applyTransferReduction(_ shown: SessionPresentation.ThresholdReduction,
                                from menu: SessionPresentation.ThresholdMenu) {
        guard shown == transferThresholdReduction else { return }
        refreshStartPower()
        guard shown == transferThresholdReduction else { return }
        chooseThreshold(shown.proposed, from: menu)
    }

    func applyThresholdReduction(_ shown: SessionPresentation.ThresholdReduction) {
        // Never save a different cutoff or a needless reduction between polls.
        guard shown == startThresholdReduction else { return }
        refreshStartPower()
        guard shown == startThresholdReduction else { return }
        chooseThreshold(shown.proposed)
    }

    func chooseThreshold(_ value: Int, from menu: SessionPresentation.ThresholdMenu? = nil) {
        guard canEditThreshold, batteryAtEditStart == nil, Self.thresholdOptions.contains(value),
              value != threshold else { return }
        if let menu, menu != presentation.thresholdMenu { return }
        threshold = value
        commitThreshold(preventImmediateStop: menu != nil && !state.battery.low(at: value))
    }

    // A native slider can still send changes after a new owner takes over.
    // Only the gesture that started in this context can preview a cutoff.
    func previewThreshold(_ value: Int) {
        guard batteryAtEditStart != nil, canEditThreshold else { return }
        threshold = value
    }

    // Closing Settings or replacing its view can end tracking without mouse-up.
    func cancelThresholdEdit() {
        guard batteryAtEditStart != nil else { return }
        controlRevision += 1
        batteryAtEditStart = nil
        threshold = state.threshold ?? preferredThreshold
    }

    func editThreshold(_ editing: Bool, displayedBattery: Battery? = nil) {
        if editing {
            batteryAtEditStart = canEditThreshold ? (displayedBattery ?? state.battery) : nil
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

    var sessionAllowsServiceChanges: Bool {
        !state.needsStopBeforeQuit && state.mode != .otherClient && (state.mode != .unknown || state.error != nil)
    }

    var canConfigure: Bool {
        !working && !terminating && !hasDialog && installation != .otherUser && sessionAllowsServiceChanges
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
        } else if presentation.busyWithoutDetails {
            alertMessage = AlertMessage(presentation.headline, Self.busyServiceHint)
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
                if let problem = currentStartProblem(at: level) {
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
                let current = SessionPresentation(state: local)
                if current.busyWithoutDetails { return AlertMessage(current.headline, Self.busyServiceHint) }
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
            if case .threshold = command, snapshot.mode == .external {
                detail = presentation.externalStatus + ".\n\n" + retainedThresholdDetail
            } else if case .threshold = command, snapshot.mode == .normal {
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
            let keyMonitor = alert.monitorActionKeys(escape: stay)
            let confirmed = alert.runModal() == .alertSecondButtonReturn
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if confirmed { controller.close() }
            terminating = confirmed
            NSApp.reply(toApplicationShouldTerminate: confirmed)
            guard !confirmed else { return }
            refresh()
        }
    }
}
