import AppKit
import Combine
import SwiftUI

@main
enum VoyagerOneApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        delegate.configureDock(app)
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class SettingsWindow: SessionWindow {
    var onClose: (() -> Void)?

    override func close() {
        // The window and its hosting view are reused, even mid-drag.
        onClose?()
        super.close()
    }

    override func cancelOperation(_ sender: Any?) {
        // AppKit can route Escape through the responder chain during a drag.
        if isTrackingPress { cancelPress() }
        else { performClose(sender) }
    }
}

/// The Dock can send an action with a nil sender after the menu was built.
/// Keep both the action and the session it belongs to on the target.
@MainActor
private final class SessionCommand: NSObject, NSMenuItemValidation {
    enum Action { case duration(Int), repeatTimer(Int), lid(LidBehavior), stop }
    let action: Action
    private let model: VoyagerModel
    private var context: VoyagerModel.MenuContext

    init(_ action: Action, model: VoyagerModel) {
        self.action = action
        self.model = model
        context = model.menuContext
    }

    func prepareForOpening() { context = model.menuContext }

    private var enabled: Bool {
        let current = model.menuContext
        switch action {
        case .duration(let minutes): return context == current && model.canChoose(minutes)
        case .repeatTimer(let minutes): return context == current && model.repeatMinutes == minutes
        case .lid: return context.lidTarget == current.lidTarget && model.canChooseLidFromMenu
        case .stop: return context.toggleTarget == current.toggleTarget && model.canChange && model.state.mode == .active
        }
    }

    @objc func performCommand() {
        guard enabled else { return }
        switch action {
        case .duration(let minutes), .repeatTimer(let minutes): model.choose(minutes)
        case .lid(let behavior): model.chooseLidBehavior(behavior, from: context)
        case .stop: model.toggle(from: context)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch action {
        case .duration(let minutes):
            item.state = model.presentation.selectedMinutes == minutes ? .on : .off
        case .lid(let behavior):
            item.state = model.quickCommands.lid == behavior ? .on : .off
        default: break
        }
        return enabled
    }
}

/// The windows and the popover share one session. Closing a window leaves it running.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private final class ProtectionSubmenu: NSMenu {
        var choices: SessionPresentation.ThresholdMenu?
    }

    private final class SessionMenu: NSMenu {
        var commands: VoyagerModel.QuickCommands?
        var lidItem: NSMenuItem?
        var repeatMinutes: Int?
        var clock: Timer? {
            didSet { oldValue?.invalidate() }
        }
    }

    private let model = VoyagerModel()
    private weak var openSessionMenu: SessionMenu?
    private weak var openProtection: ProtectionSubmenu?
    private let panel = NSPopover()
    private var window: SessionWindow!
    private var preferences: NSWindow?
    private var statusItem: NSStatusItem!
    private var observation: AnyCancellable?
    private var languageObservation: AnyCancellable?
    private var localeObservation: AnyCancellable?
    private var countdown: Timer? {
        didSet { oldValue?.invalidate() }
    }
    private var confirmationObservation: AnyCancellable?
    private var errorObservation: AnyCancellable?

    func configureDock(_ app: NSApplication) {
        // Start as an agent so menu-bar-only launches never flash a Dock icon.
        if !app.setActivationPolicy(model.showInDock ? .regular : .accessory) {
            model.showInDock = app.activationPolicy() == .regular
        }
        model.applyDockVisibility = { [weak self] visible in
            let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
            let keyWindow = app.keyWindow
            guard app.setActivationPolicy(policy) else { return false }
            if let keyWindow, keyWindow === self?.preferences {
                // Removing the Dock icon can deactivate the app again after the next run loop.
                // Let that transition finish, respecting a closed window or a later choice.
                DispatchQueue.main.asyncAfter(deadline: .now() + (visible ? 0 : 0.1)) { [weak keyWindow] in
                    guard let keyWindow, keyWindow.isVisible, !keyWindow.isMiniaturized, !app.isHidden,
                          app.activationPolicy() == policy,
                          app.keyWindow == nil || app.keyWindow === keyWindow else { return }
                    // Hiding the Dock icon hands focus to another app. A plain
                    // activate() can leave the visible Settings window inactive.
                    app.activate(ignoringOtherApps: !visible)
                    keyWindow.makeKeyAndOrderFront(nil)
                }
            }
            return true
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureMenu()
        let size = MainWindow.size
        window = SessionWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Voyager One"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.host(MainWindow(model: model) { [weak self] in
            self?.settings()
        }.ignoresSafeArea(), fixedSize: true)
        window.center()
        window.setFrameAutosaveName("VoyagerOneWindow")
        window.setContentSize(size)

        panel.behavior = .transient
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        languageObservation = model.$resolvedLanguage.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.openSessionMenu?.cancelTracking()
            self.openProtection?.cancelTracking()
            self.configureMenu()
            self.preferences?.title = tr("settings.window")
            self.updateStatusItem(self.model.presentation, display: self.model.menuBarDisplay)
        }
        localeObservation = NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.model.refreshLanguage() }
        observation = model.$state.combineLatest(model.$visibility, model.$awaitingTimerResult)
            .sink { [weak self] state, visibility, expired in
                let session = SessionPresentation(state: state, thresholdRevision: self?.model.controlRevision ?? 0,
                                                  preferredThreshold: self?.model.sessionThreshold)
                if let menu = self?.openProtection, expired || menu.choices != session.thresholdMenu {
                    menu.cancelTracking()
                }
                if let menu = self?.openSessionMenu {
                    // @Published sends before the new state and its controls are committed.
                    Task { @MainActor [weak self, weak menu] in
                        guard let self, let menu, menu === self.openSessionMenu else { return }
                        if menu.commands != self.model.quickCommands || menu.repeatMinutes != self.model.repeatMinutes ||
                            menu.items.first?.title != self.model.sessionMenuHeading {
                            menu.cancelTracking()
                        }
                    }
                }
                self?.updateStatusItem(session, display: visibility.menuBar)
            }
        // A command may come from the status item while both windows are closed.
        // Present exactly one sheet, attached to the window that owns the action.
        confirmationObservation = model.$confirmation.compactMap { $0 }
            .receive(on: RunLoop.main).sink { [weak self] action in
                self?.confirm(action)
            }
        errorObservation = model.$alertMessage.compactMap { $0 }
            .receive(on: RunLoop.main).sink { [weak self] message in
                guard let self else { return }
                let alert = NSAlert()
                alert.messageText = message.title
                alert.informativeText = message.detail
                let ok = alert.addButton(withTitle: tr("action.ok"))
                let keyMonitor = alert.monitorActionKeys(escape: ok)
                alert.beginSheetModal(for: self.sheetParent(settings: self.preferences?.isKeyWindow == true)) { _ in
                    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
                    self.model.alertMessage = nil
                }
            }
        model.start { [weak self] in
            guard let self else { return false }
            return self.openSessionMenu != nil || self.panel.isShown || self.preferences?.isVisible == true ||
                (self.window.isVisible && !self.window.isMiniaturized)
        }
        present(settings: false)
    }

    private func updateStatusItem(_ session: SessionPresentation, display: VoyagerModel.MenuBarDisplay) {
        if display == .hidden {
            updateCountdown(nil, at: .now)
            if panel.isShown { panel.performClose(nil) }
            statusItem.isVisible = false
            return
        }
        statusItem.isVisible = true
        let now = Date()
        updateStatusLabel(session, at: now)
        updateCountdown(display == .countdown ? session : nil, at: now)
    }

    private func updateStatusLabel(_ session: SessionPresentation, at now: Date) {
        let text = session.statusItemDescription(at: now, interruption: model.interruptedSessionNotice)
        let symbol = session.menuSymbol(at: now)
        let label = "Voyager One. " + text
        var image = session.menuTimerImage(at: now, accessibilityDescription: label)
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        if symbol == SessionPresentation.protectionSymbol {
            // The narrow shield needs a little more room to match the timer in a variable-length item.
            let size = NSFont.systemFontSize * 1.1
            image = image?.withSymbolConfiguration(.init(pointSize: size, weight: .regular)) ?? image
        }
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "Voyager One · " + text
        statusItem.button?.setAccessibilityLabel(label)
    }

    /// Only the optional countdown ticks. It uses the confirmed deadline, without polling the power source.
    private func updateCountdown(_ session: SessionPresentation?, at now: Date) {
        let title = session?.menuCountdown(at: now) ?? ""
        if let button = statusItem.button, button.title != title {
            let changeLayout = button.title.isEmpty != title.isEmpty
            button.title = title
            model.menuBarClock.text = title
            if changeLayout {
                button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
                statusItem.length = title.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
            }
            if title.isEmpty {
                button.setAccessibilityValue(nil)
                // The old tooltip can outlive the clock while the service confirms the result.
                if let session { updateStatusLabel(session, at: now) }
            }
        }
        if !title.isEmpty, let end = session?.deadline {
            statusItem.button?.setAccessibilityValue(SessionPresentation.spokenRemaining(until: end, at: now))
        }
        guard let tick = session?.nextTick(after: now), !title.isEmpty else {
            countdown = nil
            return
        }
        // Each status reading can shift the projected end by a few microseconds.
        if let countdown, abs(countdown.fireDate.timeIntervalSince(tick)) < 0.01 { return }
        let timer = Timer(fire: tick, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.countdown = nil
                self.updateCountdown(self.model.presentation, at: .now)
            }
        }
        countdown = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func sheetParent(settings: Bool) -> NSWindow {
        if settings, let preferences, preferences.isVisible { return preferences }
        if panel.isShown || !window.isKeyWindow { showWindow() }
        return window
    }

    private func confirm(_ action: VoyagerModel.Confirmation) {
        let inSettings: Bool
        switch action {
        case .remove: inSettings = true
        default: inSettings = false
        }
        let alert = NSAlert()
        alert.alertStyle = action.destructive ? .warning : .informational
        alert.messageText = action.title
        alert.informativeText = action.detail(for: model.presentation)
        let proceed = alert.addButton(withTitle: action.button)
        let cancel = alert.addButton(withTitle: tr("action.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        if action.destructive {
            proceed.hasDestructiveAction = true
            proceed.keyEquivalent = ""
        }
        let keyMonitor = alert.monitorActionKeys(escape: cancel)
        alert.beginSheetModal(for: sheetParent(settings: inSettings)) { [weak self] reply in
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            self?.model.confirmation = nil
            if reply == .alertFirstButtonReturn { self?.model.confirm(action) }
        }
    }

    private func configureMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        let menu = NSMenu(title: "Voyager One")
        menu.addItem(withTitle: tr("menu.about"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("action.settings"), action: #selector(settings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("menu.hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = menu.addItem(withTitle: tr("menu.hideOthers"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.option, .command]
        menu.addItem(withTitle: tr("menu.showAll"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = menu
        bar.addItem(appItem)
        let sessionItem = NSMenuItem()
        let session = SessionMenu(title: tr("menu.session"))
        session.delegate = self
        session.addItem(.sectionHeader(title: model.sessionMenuHeading))
        addDurations(to: session)
        session.addItem(.separator())
        addStop(to: session)
        session.addItem(.separator())
        addExternalActions(SessionPresentation.ExternalAction.allCases, to: session)
        session.addItem(.separator())
        addLidChoices(to: session)
        addProtection(to: session, commands: model.quickCommands)
        sessionItem.submenu = session
        bar.addItem(sessionItem)
        let windowItem = NSMenuItem()
        let windows = NSMenu(title: tr("menu.window"))
        windows.addItem(withTitle: tr("menu.open"), action: #selector(showWindow), keyEquivalent: "1").target = self
        windows.addItem(withTitle: tr("menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: tr("menu.close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windows
        bar.addItem(windowItem)
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows
    }

    func menuWillOpen(_ menu: NSMenu) {
        if let protection = menu as? ProtectionSubmenu {
            protection.choices = model.presentation.thresholdMenu
            openProtection = protection
        } else if let menu = menu as? SessionMenu {
            openSessionMenu = menu
            menu.commands = model.quickCommands
            menu.repeatMinutes = model.repeatMinutes
            model.refresh(requireFreshSample: true)
            // AppKit runs its own tracking loop. Keep estimates current without
            // rebuilding the menu, moving the selection or polling the service.
            if model.canChooseDuration, model.installation == .ready,
               let next = Calendar.current.dateInterval(of: .minute, for: .now)?.end {
                let clock = Timer(fire: next, interval: 60, repeats: true) { [weak self] timer in
                    MainActor.assumeIsolated {
                        guard let self, let menu = self.openSessionMenu, menu.clock === timer else {
                            timer.invalidate()
                            return
                        }
                        self.updateDurationTitles(in: menu, at: .now)
                    }
                }
                menu.clock = clock
                RunLoop.main.add(clock, forMode: .common)
            }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === openProtection { openProtection = nil }
        if menu === openSessionMenu {
            openSessionMenu?.clock = nil
            openSessionMenu = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu is ProtectionSubmenu {
            model.presentation.thresholdMenu.updateOptions(in: menu, target: self, action: #selector(setThreshold(_:)))
            return
        }
        guard let menu = menu as? SessionMenu else { return }
        // The main Session menu is reused. The Dock has no delegate and
        // retains the original context until its action is dispatched.
        if menu !== openSessionMenu {
            // AppKit validates the main menu before menuWillOpen. Use the
            // latest power reading before capturing the commands it displays.
            if let parent = menu.supermenu, parent === NSApp.mainMenu {
                model.refreshStartPower()
            }
            for item in menu.items { (item.target as? SessionCommand)?.prepareForOpening() }
            for item in menu.lidItem?.submenu?.items ?? [] {
                (item.target as? SessionCommand)?.prepareForOpening()
            }
        }
        let commands = model.quickCommands
        let heading = model.sessionMenuHeading
        menu.items.first?.title = heading
        if let item = menu.lidItem {
            item.subtitle = commands.lid.flatMap { mode in
                if model.state.mode == .external { return tr("lid.future") }
                // The session heading can already include the open-lid restriction.
                return heading.localizedCaseInsensitiveContains(mode.title) ? nil : mode.title
            }
        }
        if let protection = menu.items.first(where: { $0.submenu is ProtectionSubmenu }) {
            updateProtectionItem(protection, commands: commands)
        }
        updateDurationTitles(in: menu, at: .now)
    }

    private func updateDurationTitles(in menu: NSMenu, at now: Date) {
        let font = menu.font ?? NSFont.menuFont(ofSize: 0)
        // Use the system menu font and the actual time format (including AM/PM).
        // AppKit still owns selection, checkmarks, contrast and keyboard navigation.
        func width(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        var tab = font.pointSize * 14
        var timers: [(NSMenuItem, SessionPresentation.MenuTimer)] = []
        for item in menu.items {
            guard let command = item.target as? SessionCommand,
                  case .duration(let minutes) = command.action else { continue }
            let action = model.startLabel(for: minutes)
            guard let option = model.menuTimer(for: minutes, at: now) else {
                item.attributedTitle = nil
                item.title = action
                item.setAccessibilityLabel(action)
                continue
            }
            let displayed = option.showingDay(for: minutes, at: now)
            var detailWidth = width(displayed.detail)
            if minutes == model.presentation.selectedMinutes {
                // Reserve both clocks before the first minute passes, so revealing
                // the restart comparison doesn't move the menu under the pointer.
                let clockWidth = max(width("00:00"), width(option.end), width(option.current ?? ""))
                let dayWidth = width(displayed.end) - width(option.end)
                detailWidth = clockWidth * 2 + width(" → ") + dayWidth
            }
            tab = max(tab, width(option.label) + font.pointSize * 1.5 + detailWidth)
            timers.append((item, displayed))
            let label = minutes == model.repeatMinutes ? option.label : action
            item.setAccessibilityLabel(label + ", " + displayed.spokenDetail)
        }
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: ceil(tab))]
        for (item, option) in timers {
            item.attributedTitle = NSAttributedString(string: option.label + "\t" + option.detail,
                                                      attributes: [.paragraphStyle: style])
        }
    }

    private func addCommand(_ action: SessionCommand.Action, title: String, to menu: NSMenu) -> NSMenuItem {
        let command = SessionCommand(action, model: model)
        let item = menu.addItem(withTitle: title, action: #selector(SessionCommand.performCommand), keyEquivalent: "")
        // The target is weak. Keep it alive with the item, including a copy
        // dispatched after AppKit has released the original Dock menu.
        item.representedObject = command
        item.target = command
        return item
    }

    private func addDurations(to menu: NSMenu) {
        for minutes in Voyager.presets {
            let item = addCommand(.duration(minutes), title: model.startLabel(for: minutes), to: menu)
            item.tag = minutes
        }
    }

    private func addLidChoices(to menu: SessionMenu) {
        let item = menu.addItem(withTitle: tr("lid.menu"), action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil)
        let choices = NSMenu(title: item.title)
        for behavior in [LidBehavior.allowSleep, .keepAwake] {
            addCommand(.lid(behavior), title: behavior.title, to: choices).toolTip = behavior.help
        }
        item.submenu = choices
        menu.lidItem = item
    }

    private func updateProtectionItem(_ item: NSMenuItem, commands: VoyagerModel.QuickCommands) {
        item.title = commands.protectionTitle
        item.subtitle = commands.protectionWarning
        let symbol = commands.protectionWarning == nil ? "shield" : SessionPresentation.protectionSymbol
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    private func addProtection(to menu: NSMenu, commands: VoyagerModel.QuickCommands) {
        let protection = ProtectionSubmenu(title: commands.protectionTitle)
        protection.delegate = self
        model.presentation.thresholdMenu.updateOptions(in: protection, target: self, action: #selector(setThreshold(_:)))
        let threshold = menu.addItem(withTitle: protection.title, action: nil, keyEquivalent: "")
        threshold.submenu = protection
        updateProtectionItem(threshold, commands: commands)
    }

    private func addExternalActions(_ options: [SessionPresentation.ExternalAction], to menu: NSMenu) {
        for option in options {
            let action = option == .release ? #selector(releaseSleep) : #selector(takeOver)
            let item = menu.addItem(withTitle: option.title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: option.symbol, accessibilityDescription: nil)
            item.target = self
        }
    }

    private func addStop(to menu: NSMenu) {
        let item = addCommand(.stop, title: tr("action.endSession"), to: menu)
        item.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: nil)
    }

    private func addDockDurations(to menu: NSMenu, action: String) {
        let session = model.presentation.dockSessionTitle(at: .now)
        var title = session ?? action
        if let minutes = model.repeatMinutes {
            let again = addCommand(.repeatTimer(minutes), title: SessionPresentation.repeatLabel(minutes), to: menu)
            again.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
            title = tr("menu.choose")
        }
        let choices = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        choices.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let submenu = NSMenu(title: title)
        addDurations(to: submenu)
        choices.submenu = submenu
        if let session { choices.setAccessibilityLabel(session + ". " + action) }
        submenu.update()
    }

    // Menus can outlive the snapshot that produced them. Command handlers
    // validate the current state again before changing a session.
    private func quickMenu(inStatusBar: Bool) -> NSMenu {
        model.refreshForInteraction()
        let menu = SessionMenu()
        let commands = model.quickCommands
        if inStatusBar {
            menu.delegate = self
            menu.addItem(.sectionHeader(title: model.sessionMenuHeading))
            addExternalActions(commands.externalActions, to: menu)
            if commands.durationTitle != nil {
                addDurations(to: menu)
                menu.addItem(.separator())
            }
        } else {
            if commands.durationTitle == nil || model.presentation.completion != nil {
                menu.addItem(.sectionHeader(title: model.sessionMenuHeading))
            }
            if let action = commands.durationTitle { addDockDurations(to: menu, action: action) }
        }
        if commands.canStop { addStop(to: menu) }
        if inStatusBar, model.canChooseLidFromMenu { addLidChoices(to: menu) }
        if inStatusBar, commands.threshold != nil {
            addProtection(to: menu, commands: commands)
        }
        if menu.items.last?.isSectionHeader == false { menu.addItem(.separator()) }
        let open = menu.addItem(withTitle: tr("menu.open"), action: #selector(showWindow), keyEquivalent: "")
        open.target = self
        open.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        if inStatusBar {
            let prefs = menu.addItem(withTitle: tr("action.settings"), action: #selector(settings), keyEquivalent: "")
            prefs.target = self
            prefs.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        }
        return menu
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        quickMenu(inStatusBar: false)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let available = model.canChange
        switch item.action {
        case #selector(setThreshold(_:)):
            item.state = model.showsThreshold && model.sessionThreshold == item.tag ? .on : .off
            return model.canEditThreshold && model.state.mode != .unknown
        case #selector(takeOver):
            return model.canStart && model.state.mode == .external
        case #selector(releaseSleep):
            return available && model.state.mode == .external
        default:
            return true
        }
    }

    @objc private func setThreshold(_ item: NSMenuItem) {
        guard model.state.mode != .unknown, let shown = (item.menu as? ProtectionSubmenu)?.choices else { return }
        model.chooseThreshold(item.tag, from: shown)
    }
    @objc private func takeOver() { model.takeOver() }
    @objc private func releaseSleep() { model.requestRelease() }
    @objc private func settings() { present(settings: true) }
    @objc private func showWindow() { present(settings: false) }

    private func settingsWindow() -> NSWindow {
        if let preferences { return preferences }
        let preferences = SettingsWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size),
                                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        preferences.title = tr("settings.window")
        preferences.isReleasedWhenClosed = false
        preferences.onClose = { [weak model] in model?.cancelThresholdEdit() }
        preferences.isRestorable = false
        preferences.host(SettingsView(model: model, window: preferences) { [weak self] in
            self?.showWindow()
        })
        preferences.center()
        preferences.setFrameAutosaveName("VoyagerOneSettings")
        preferences.setContentSize(SettingsView.size)
        self.preferences = preferences
        return preferences
    }

    private func present(settings: Bool) {
        guard let window else { return }
        panel.performClose(nil)
        model.refreshForInteraction()
        let target: NSWindow
        if let preferences, preferences.attachedSheet != nil {
            target = preferences
        } else if window.attachedSheet != nil {
            target = window
        } else {
            target = settings ? settingsWindow() : window
        }
        // A shortcut can move between windows before AppKit delivers resignKey.
        if let source = NSApp.keyWindow as? SessionWindow, source !== target {
            source.cancelPress()
        }
        NSApp.activate(ignoringOtherApps: true)
        if target.isMiniaturized { target.deminiaturize(nil) }
        target.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        // A second command must never replace a pending confirmation in either window.
        if model.hasDialog || window.attachedSheet != nil || preferences?.attachedSheet != nil {
            present(settings: preferences?.attachedSheet != nil)
            return
        }
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) {
            if panel.isShown { panel.close() }
            button.highlight(true)
            defer { button.highlight(false) }
            quickMenu(inStatusBar: true).popUp(positioning: nil,
                at: NSPoint(x: button.bounds.minX, y: button.bounds.maxY), in: button)
            return
        }
        if panel.isShown {
            panel.performClose(nil)
        } else {
            model.refreshForInteraction()
            // Each opening owns its height, hover and keyboard focus. Only the
            // model (including any running session) persists across openings.
            let controller = NSHostingController(rootView: MenuPanel(model: model) { [weak self] settings in
                self?.present(settings: settings)
            })
            controller.sizingOptions = [.preferredContentSize]
            panel.contentViewController = controller
            panel.contentSize = controller.view.fittingSize
            panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            guard let panelWindow = controller.view.window else { return }
            panelWindow.recalculateKeyViewLoop()
            panelWindow.makeKey()
            // Keep the first preview tied to an explicit Tab or pointer movement.
            if !NSApp.isFullKeyboardAccessEnabled {
                panelWindow.makeFirstResponder(nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.shouldQuit()
    }
}
