import AppKit
import Combine
import SwiftUI

private final class PreviewWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
    override var isKeyWindow: Bool { true }
}

/// Compile separately using Tools/preview.sh. No model.start, authorization, preferences or real power state.
@main @MainActor
enum Preview {
    static let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

    static func checkThresholdMenu(in view: NSView, enabled: Bool?, confirmed: Int? = nil,
                                   warning: String? = nil) {
        func findButton(_ view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton { return button }
            return view.subviews.lazy.compactMap(findButton).first
        }
        guard let enabled else {
            precondition(findButton(view) == nil, "Do not show another user's or an unknown threshold")
            return
        }
        guard let button = findButton(view) else { preconditionFailure("Missing battery menu") }
        precondition(button.isEnabled == enabled, "Battery menu availability must match the session on first display")
        precondition(!button.pullsDown && button.frame.height >= 28,
                     "Use a native pop-up with a full-height target, even in the status panel")
        if let warning {
            precondition(button.toolTip?.contains(warning) == true,
                         "Show the current battery warning on the threshold control")
        }
        let choices = button.itemArray
        precondition(choices.map(\.tag) == VoyagerModel.thresholdOptions,
                     "The battery menu must offer every threshold from 10% to 50%")
        precondition(choices.allSatisfy { $0.action != nil && !$0.isHidden && $0.isEnabled == enabled })
        if let confirmed {
            precondition(choices.filter { $0.state == .on }.map(\.tag) == [confirmed],
                         "The menu must keep the last confirmed threshold until the service replies")
        }
    }

    static func capture<V: View>(_ view: V, named name: String, dark: Bool) throws {
        let hosting = NSHostingView(rootView: view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.displayScale, 2)
            .environment(\.appearsActive, true))
        let increased = name.contains("contrast")
        hosting.appearance = NSAppearance(named: increased
            ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua))
        let size = hosting.fittingSize
        let window = PreviewWindow(contentRect: CGRect(origin: .zero, size: size),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = hosting.appearance
        window.contentView = hosting
        window.displayIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        if name == "timer-failed-readings" || name == "long" || name.hasPrefix("settings") ||
            name.hasPrefix("external") || name.hasPrefix("interrupted") ||
            name.hasPrefix("timer-display-unavailable") || name.hasPrefix("battery-sleep-rejected") ||
            name.hasPrefix("retry-") || name.hasPrefix("verify-service") {
            // Keep the dashboard notices and the complete settings form in view.
            func checkVisible(_ view: NSView) {
                if let scroll = view as? NSScrollView, let document = scroll.documentView {
                    precondition(document.frame.height <= scroll.contentSize.height,
                                 "Content in \(name) requires scrolling (\(document.frame.height) in \(scroll.contentSize.height))")
                }
                view.subviews.forEach(checkVisible)
            }
            checkVisible(hosting)
        }
        let scenario = name.hasSuffix("-menu") ? String(name.dropLast(5)) : name
        let english = L10n.language == .english
        switch scenario {
        case "normal", "timer", "minimum-charge", "first-use", "update", "repeat-short", "repeat-long", "repeat-contrast":
            checkThresholdMenu(in: hosting, enabled: true)
        case "near-limit": checkThresholdMenu(in: hosting, enabled: true, confirmed: 25, warning: english ? "end at 25%" : "При заряде 25%")
        case "plugged-session": checkThresholdMenu(in: hosting, enabled: true, confirmed: 25, warning: english ? "Unplugging" : "Если отключить питание")
        case "low": checkThresholdMenu(in: hosting, enabled: true, confirmed: 20, warning: english ? "Lower the threshold" : "Снизьте порог")
        case "threshold-pending": checkThresholdMenu(in: hosting, enabled: false, confirmed: 20)
        case "timer-elapsed", "recovering", "working", "quitting", "other-known":
            checkThresholdMenu(in: hosting, enabled: false)
        case "loading", "other", "other-user", "unknown": checkThresholdMenu(in: hosting, enabled: nil)
        default: break
        }
        let bounds = hosting.bounds
        if name.hasPrefix("settings") {
            precondition(bounds.size == SettingsView.size)
        } else if name.hasSuffix("-menu") {
            precondition(bounds.width == 350)
            // Do not move Quit into the previous position of Open Window on a status change.
            precondition(bounds.height >= 426, "\(name) moved the panel commands up")
            switch scenario {
            case "loading", "normal", "first-use", "timer", "unknown", "other", "recovering", "unreachable",
                 "timer-unverified", "timer-failed-readings", "timer-unverified-unplug", "timer-elapsed-error",
                 "manual-unverified", "manual-unverified-low", "timer-missing-source", "timer-missing-charge",
                 "timer-midway", "timer-long", "timer-short", "repeat-short", "repeat-long", "repeat-contrast":
                precondition(bounds.height == 426, "\(name) displaced the standard command rows")
            default: break
            }
        } else {
            precondition(bounds.size == MainWindow.size)
        }
        precondition(bounds.height < 600, "\(name) is too tall")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
                                    pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8,
                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = bounds.size
        hosting.cacheDisplay(in: bounds, to: rep)
        let file = name + (english ? "-en" : "") + (dark ? "-dark" : "-light") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
        print(file, bounds.size)
    }

    static func checkSettingsStatus() {
        let battery = Battery(onBattery: true, percent: 68)
        let idle = Snapshot(mode: .normal, battery: battery)
        let timer = Snapshot(mode: .active, minutes: 30, endsAt: Date().addingTimeInterval(1200),
                             threshold: 20, battery: battery)
        let model = VoyagerModel(preview: idle, working: false)
        for display in [VoyagerModel.MenuBarDisplay.icon, .countdown, .hidden] {
            model.menuBarDisplay = display
            model.receive(idle, installation: .ready)
            precondition(model.settingsSleepTitle == "Сон разрешён")
            model.receive(timer, installation: .ready)
            precondition(model.settingsSleepTitle == model.presentation.timerTitle && !model.canConfigure)
            model.receive(Snapshot(mode: .active, minutes: 0, threshold: 20, battery: battery), installation: .ready)
            precondition(model.settingsSleepTitle == "Сон отключён без таймера")
        }
        let fallback = "Управление сном"
        var unverified = timer
        unverified.error = "Не удалось прочитать настройки питания."
        model.receive(unverified, installation: .ready)
        precondition(model.settingsSleepTitle == fallback)
        for installation in [Installation.otherUser, .unreachable, .missing, .needsUpdate] {
            model.receive(idle, installation: installation)
            precondition(model.settingsSleepTitle == fallback)
        }
        for mode in [Mode.otherClient, .external, .unknown, .recovering] {
            model.receive(Snapshot(mode: mode, battery: battery), installation: .ready)
            precondition(model.settingsSleepTitle == fallback)
        }
        print("Settings reflect the confirmed session independently of menu bar visibility")
    }

    static func checkDockVisibility() {
        let model = VoyagerModel(preview: Snapshot(mode: .normal), working: false)
        var requests: [Bool] = []
        model.applyDockVisibility = { visible in
            requests.append(visible)
            return !visible
        }
        model.menuBarDisplay = .countdown
        model.showInDock = false
        model.showInDock = false
        precondition(requests == [false] && model.menuBarDisplay == .countdown && !model.showInDock)
        model.menuBarDisplay = .hidden
        precondition(requests == [false, true] && model.alertMessage != nil)
        precondition(!model.showInDock && model.menuBarDisplay == .countdown)
        print("Dock policy failure preserves the menu bar and the previous selection")
    }

    static func checkLanguageChoices() {
        let suite = "VoyagerLanguagePreview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let previous = L10n.language
        defer {
            defaults.removePersistentDomain(forName: suite)
            L10n.language = previous
        }
        let model = VoyagerModel(defaults: defaults)
        precondition(model.language == .system && model.resolvedLanguage == LanguagePreference.system.resolve())
        model.refreshLanguage(preferredLanguages: ["ru-RU"])
        precondition(model.resolvedLanguage == .russian && tr("settings.language") == "Язык")
        let battery = Battery(onBattery: true, percent: 42)
        let active = Snapshot(mode: .active, minutes: 30, endsAt: .now.addingTimeInterval(600),
                              threshold: 25, battery: battery, lidBehavior: .allowSleep)
        model.receive(active, installation: .ready)
        let context = model.menuContext
        model.language = .english
        model.refreshLanguage(preferredLanguages: ["ru-RU"])
        precondition(model.resolvedLanguage == .english && model.state == active && model.menuContext == context)
        precondition(model.threshold == 25 && model.lidBehavior == .allowSleep && model.presentation.headline == "Mac is awake")
        precondition(model.sessionMenuHeading.contains("Timer ends at") && !model.working && !model.hasDialog)
        precondition(VoyagerModel(defaults: defaults).language == .english)
        model.receive(Snapshot(mode: .normal, battery: battery, message: Snapshot.AutomaticStop.timer.rawValue),
                      installation: .ready)
        precondition(model.repeatMinutes == 30 && model.notice?.event == "Timer ended.")
        model.language = .russian
        precondition(model.repeatMinutes == 30 && model.notice?.event == "Таймер завершён.")
        precondition(VoyagerModel(defaults: defaults).language == .russian)
        model.language = .system
        model.refreshLanguage(preferredLanguages: ["en-US"])
        precondition(model.resolvedLanguage == .english && model.repeatMinutes == 30)
        let install = VoyagerModel.Confirmation.install(next: .beginOpenLid(minutes: 15, threshold: 25), update: false)
        precondition(install.title == "Install the service and start the timer?")
        precondition(install.button == "Install and Start" && install.detail.contains("15 min") && install.detail.contains("25%"))
        precondition(VoyagerModel(defaults: defaults).language == .system)
        print("Language selection, persistence, system changes and uninterrupted session verified")
    }

    static func checkLidChoices() {
        let suite = "VoyagerLidPreview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let battery = Battery(onBattery: false, percent: 64)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(defaults: defaults)
        model.language = .russian
        model.receive(idle, installation: .missing)
        precondition(model.lidBehavior == .keepAwake)
        let original = model.menuContext
        model.chooseLidBehavior(.allowSleep, from: original)
        precondition(model.state == idle && !model.working && !model.hasDialog)
        precondition(VoyagerModel(defaults: defaults).lidBehavior == .allowSleep)
        model.choose(30, from: original)
        precondition(!model.hasDialog, "A stale press must not start a different lid mode")
        for minutes in Voyager.presets {
            model.choose(minutes)
            precondition(model.confirmation == .install(next: .beginOpenLid(minutes: minutes, threshold: 20), update: false))
            precondition(model.confirmation?.detail.contains("Закрытие крышки разрешит сон") == true)
            model.chooseLidBehavior(.keepAwake, from: model.menuContext)
            precondition(model.lidBehavior == .allowSleep)
            model.confirmation = nil
        }
        model.receive(Snapshot(mode: .external, battery: battery), installation: .ready)
        precondition(!model.canStart && model.quickCommands.externalActions == [.release])
        model.takeOver()
        precondition(!model.hasDialog)
        var active = Snapshot(mode: .active, minutes: 30, endsAt: .now.addingTimeInterval(850),
                              threshold: 20, battery: battery, lidBehavior: .allowSleep)
        model.receive(active, installation: .ready, for: .changeLidBehavior(.keepAwake))
        precondition(VoyagerModel(defaults: defaults).lidBehavior == .allowSleep)
        active.lidBehavior = .keepAwake
        model.receive(active, installation: .ready, for: .changeLidBehavior(.keepAwake))
        precondition(VoyagerModel(defaults: defaults).lidBehavior == .keepAwake)
        model.receive(Snapshot(mode: .otherClient, battery: battery, lidBehavior: .allowSleep), installation: .ready)
        precondition(!model.canChangeLidBehavior && model.lidBehavior == .allowSleep)
        model.receive(idle, installation: .ready)
        precondition(model.lidBehavior == .keepAwake)
        print("Both lid choices persist only after confirmation and preserve ownership")
    }

    static func checkCountdownExample() {
        let battery = Battery(onBattery: true, percent: 68)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: idle, working: false)
        let timer = Snapshot(mode: .active, minutes: 15, endsAt: .now.addingTimeInterval(450),
                             threshold: 20, battery: battery)
        for dock in [false, true] {
            model.menuBarDisplay = .icon
            model.showInDock = dock
            model.receive(idle, installation: .ready, for: .stop)
            precondition(!model.showsCountdownExample)
            model.menuBarDisplay = .countdown
            precondition(model.showsCountdownExample && model.menuBarClock.text.isEmpty)
            model.receive(Snapshot(mode: .active, threshold: 20, battery: battery), installation: .ready)
            precondition(model.showsCountdownExample)
            model.receive(timer, installation: .ready)
            precondition(!model.showsCountdownExample)
            model.receive(Snapshot(mode: .normal, battery: battery, message: Snapshot.AutomaticStop.timer.rawValue),
                          installation: .ready)
            precondition(!model.showsCountdownExample && model.repeatMinutes == 15)
            for state in [
                Snapshot(mode: .otherClient, minutes: 15, endsAt: timer.endsAt, battery: battery),
                Snapshot(mode: .active, minutes: 15, endsAt: timer.endsAt, battery: battery, error: "Нет данных."),
                Snapshot(mode: .active, minutes: 15, endsAt: .distantPast, battery: battery),
                Snapshot(mode: .active, threshold: 20, battery: Battery(onBattery: true, percent: 22)),
                Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 10)),
                Snapshot(mode: .external, battery: battery), Snapshot()
            ] {
                model.receive(state, installation: .ready)
                precondition(!model.showsCountdownExample)
            }
            model.menuBarDisplay = .hidden
            model.receive(idle, installation: .ready)
            precondition(!model.showsCountdownExample)
        }
        print("Menu bar examples stay separate from the clock, completed sessions and warnings")
    }

    static func checkSessionMenu() {
        let ac = Battery(onBattery: false, percent: 18)
        let idle = Snapshot(mode: .normal, battery: ac)
        let model = VoyagerModel(preview: idle, working: false)
        precondition(model.canChooseDuration && model.sessionMenuTitle == "Сон разрешён")
        let ready = model.quickCommands
        let startContext = model.menuContext
        precondition(!ready.canStop && ready.durationTitle == "Начать сеанс" && ready.threshold == 20)
        precondition(model.panelQuitTitle == "Выйти из Voyager One")
        precondition(model.menuTimer(for: 15, at: .now) != nil && ready.protectionTitle.hasSuffix("20%"))
        let now = Date()
        precondition(model.presetEnd(for: 0, at: now) == nil)
        for minutes in Voyager.presets where minutes > 0 {
            precondition(model.presetEnd(for: minutes, at: now) == SessionPresentation.projectedEnd(for: minutes, at: now))
        }
        model.receive(idle, installation: .needsUpdate)
        precondition(model.presetEnd(for: 15, at: now) == nil)
        precondition(model.menuTimer(for: 15, at: .now) == nil && model.startLabel(for: 15).hasSuffix("…"))
        model.receive(idle, installation: .missing)
        precondition(model.menuContext != startContext, "Opening a setup prompt and starting directly are distinct actions")
        precondition(model.presetEnd(for: 15, at: now) == nil)
        precondition(model.menuTimer(for: 15, at: .now) == nil)
        precondition(model.sessionMenuTitle.contains("установки") && model.startLabel(for: 15).hasSuffix("…"))
        model.receive(Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 18)), installation: .ready)
        precondition(!model.canChooseDuration && model.sessionMenuTitle.contains("18%") && model.sessionMenuTitle.contains("20%"))
        precondition(model.presetEnd(for: 15, at: now) == nil)
        precondition(model.menuTimer(for: 15, at: .now) == nil)
        model.receive(Snapshot(mode: .external, battery: ac), installation: .ready)
        precondition(model.canStart && !model.canChooseDuration && model.sessionMenuTitle.contains("вне"))
        let available = model.quickCommands
        precondition(available.externalActions == [.release, .transfer])
        let interrupted = Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 18),
                                   message: "Предыдущий сеанс прерван.")
        model.receive(interrupted, installation: .ready)
        precondition(model.quickCommands.externalActions == [.release] && model.canChange && !model.canStart)
        let blocked = model.quickCommands
        var restored = interrupted
        restored.battery = ac
        model.receive(restored, installation: .ready)
        precondition(blocked != model.quickCommands && blocked.heading == model.quickCommands.heading,
                     "Rebuild the menu if transfer eligibility changes while its title stays the same")
        for unavailable in [Installation.otherUser, .unreachable] {
            model.receive(interrupted, installation: unavailable)
            precondition(model.quickCommands.externalActions.isEmpty)
        }
        precondition(ready.externalActions.isEmpty)
        let timer = Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(200), threshold: 20, battery: ac)
        model.receive(timer, installation: .ready)
        precondition(model.canChooseDuration && model.sessionMenuTitle == model.presentation.timerTitle)
        let restart = model.presentation.restartPreview(for: .pointer(15), at: now)
        precondition(restart != nil && restart == model.menuTimer(for: 15, at: now)?.end)
        precondition(model.presetEnd(for: 15, at: now) == timer.endsAt?.formatted(date: .omitted, time: .shortened))
        let running = model.quickCommands
        var reading = timer
        reading.error = "Не удалось прочитать настройки питания."
        model.receive(reading, installation: .ready)
        precondition(model.durationNotice?.error == reading.error && !model.canChooseDuration && model.canToggle)
        precondition(Voyager.presets.filter { model.presetEnd(for: $0, at: now) != nil } == [15])
        precondition(model.menuTimer(for: 15, at: now) == nil)
        reading.battery = .unknown
        reading.message = reading.battery.protectionIssue
        model.receive(reading, installation: .ready)
        precondition(model.durationNotice?.error == reading.error && model.durationNotice?.event == reading.message)
        model.receive(timer, installation: .ready)
        precondition(model.durationNotice == nil && model.canChooseDuration && model.quickCommands == running)
        let editContext = model.menuContext
        precondition(editContext != startContext)
        precondition(running.protectionWarning?.contains("отключить питание") == true)
        precondition(running != ready && running.canStop && running.durationTitle == "Изменить длительность")
        model.receive(timer, installation: .ready)
        precondition(running == model.quickCommands)
        precondition(model.menuContext == editContext, "Polling must leave a valid command usable")
        var changed = timer
        changed.minutes = 30
        model.receive(changed, installation: .ready)
        precondition(model.menuContext != editContext)
        precondition(model.quickCommands.heading == running.heading && model.quickCommands != running,
                     "A new checked duration changes the menu even when the displayed deadline is the same")
        model.receive(Snapshot(mode: .normal, battery: ac, message: "Таймер завершён."), installation: .ready)
        precondition(model.quickCommands == ready)
        precondition(model.menuContext != editContext, "A menu edit cannot start a new session after expiry")
        model.receive(timer, installation: .ready)
        precondition(model.panelQuitTitle == "Завершить сеанс и выйти")
        let starting = VoyagerModel(preview: Snapshot(mode: .normal, battery: ac), working: true,
            activity: .request(.begin(minutes: 15, threshold: 20, takeOver: false)))
        precondition(starting.panelQuitTitle == model.panelQuitTitle)
        for minutes in [0, 15, 30] {
            let change = VoyagerModel(preview: timer, working: true,
                activity: .request(.begin(minutes: minutes, threshold: 20, takeOver: false)))
            precondition(!change.canChooseDuration && !change.canToggle)
            precondition(change.pendingPreset?.minutes == minutes && change.presentation.selectedMinutes == 15)
            precondition(change.presetEnd(for: 15, at: now) == timer.endsAt?.formatted(date: .omitted, time: .shortened))
            let requestedEnd = minutes == 30 ? SessionPresentation.projectedEnd(for: 30, at: now) : nil
            precondition(change.presetEnd(for: 30, at: now) == requestedEnd)
            precondition(change.presetEnd(for: 60, at: now) == nil)
            precondition(change.settingsSleepTitle == model.presentation.timerTitle)
            precondition(change.sessionMenuTitle == change.pendingPreset?.title &&
                         change.serviceDetail == change.sessionMenuTitle)
        }
        let working = VoyagerModel(preview: timer, working: true, activity: .request(.stop))
        precondition(!working.canChooseDuration && working.sessionMenuTitle == SessionActivity.request(.stop).title)
        precondition(Voyager.presets.filter { working.presetEnd(for: $0, at: now) != nil } == [15])
        let expired = VoyagerModel(preview: Snapshot(mode: .active, minutes: 15, endsAt: now, battery: ac), working: false)
        precondition(Voyager.presets.allSatisfy { expired.presetEnd(for: $0, at: now) == nil })
        precondition(expired.awaitingTimerResult && expired.settingsSleepTitle == "Управление сном")
        model.receive(Snapshot(mode: .otherClient, battery: ac), installation: .ready)
        precondition(!model.canChooseDuration && model.sessionMenuTitle.contains("другой копии"))
        precondition(model.panelQuitTitle == "Выйти из Voyager One")
        print("Session menu titles and duration availability verified")
    }

    static func checkConfirmations() {
        let ac = Battery(onBattery: false)
        let external = VoyagerModel(preview: Snapshot(mode: .external, battery: ac), working: false)
        external.toggle()
        precondition(external.confirmation == nil)
        external.takeOver()
        precondition(external.confirmation == .transfer(threshold: 20))
        precondition(external.confirmation?.detail.contains("без таймера") == true)
        precondition(external.confirmation?.detail.contains("20%") == true)
        external.confirmation = nil
        external.requestRelease()
        precondition(external.confirmation == .release)
        precondition(external.confirmation?.detail(for: external.presentation).contains("вне Voyager") == true)
        let interrupted = Snapshot(mode: .external, battery: ac, message: "Предыдущий сеанс прерван.")
        for setup in [Installation.ready, .missing, .needsUpdate] {
            let recovery = VoyagerModel(preview: interrupted, working: false, installation: setup)
            recovery.chooseThreshold(30)
            precondition(recovery.sessionMenuTitle == recovery.presentation.menuDescription)
            for transfer in [true, false] {
                if transfer { recovery.takeOver() } else { recovery.requestRelease() }
                let detail = recovery.confirmation!.detail(for: recovery.presentation)
                precondition(detail.contains("прерван") && !detail.contains("вне Voyager"))
                if transfer {
                    precondition(detail.contains("без таймера") && detail.contains("30%"))
                } else {
                    precondition(detail.contains("другой программе") && recovery.confirmation!.destructive)
                }
                recovery.confirmation = nil
            }
        }
        let fresh = VoyagerModel(preview: Snapshot(mode: .normal, battery: ac), working: false, installation: .missing)
        precondition(fresh.startLabel(for: 15).hasSuffix("…") && fresh.setupHint() != nil)
        precondition(!external.startLabel(for: 15).hasSuffix("…") && external.setupHint() == nil)
        fresh.choose(15)
        precondition(fresh.confirmation == .install(next: .begin(minutes: 15, threshold: 20, takeOver: false), update: false))
        precondition(fresh.confirmation?.button == "Установить и запустить")
        precondition(fresh.confirmation?.detail.contains("15 мин") == true)
        precondition(fresh.confirmation?.detail.contains("20%") == true)
        precondition(fresh.confirmation?.title.contains("таймер") == true)
        fresh.confirmation = nil
        precondition(!fresh.working && fresh.state.mode == .normal && fresh.installation == .missing)
        fresh.install()
        precondition(fresh.confirmation?.button == "Установить")
        precondition(fresh.confirmation?.title.contains("таймер") == false)
        precondition(fresh.confirmation?.detail.contains("без изменений") == true)
        fresh.confirmation = nil
        fresh.toggle()
        precondition(fresh.confirmation?.detail.contains("без таймера") == true)
        precondition(fresh.confirmation?.detail.contains("администратора") == true)
        precondition(fresh.confirmation?.title.contains("отключить сон") == true)
        for update in [false, true] {
            for minutes in Voyager.presets {
                let start = VoyagerModel.Confirmation.install(
                    next: .begin(minutes: minutes, threshold: 35, takeOver: false), update: update)
                guard let session = start.setup?.session else { preconditionFailure("Missing setup summary") }
                precondition(session.minutes == minutes && session.threshold == 35)
                let expected = minutes == 0 ? "без таймера" : SessionPresentation.duration(minutes)
                precondition(session.spoken.contains(expected) && session.spoken.contains("35%"))
                precondition(start.detail.contains(session.spoken))
                precondition(start.detail.contains("администратора") && start.detail.contains("Удалить"))
                precondition(start.introduction(for: fresh.presentation).contains("закрытой крышкой"))
            }
            let settings = VoyagerModel.Confirmation.install(next: nil, update: update)
            precondition(settings.setup != nil && settings.setup?.session == nil)
            precondition(settings.detail.contains("без изменений"))
            let release = VoyagerModel.Confirmation.install(next: .allowExternalSleep, update: update)
            precondition(release.destructive && release.setup?.session == nil)
            precondition(release.detail.contains("другой программе"))
        }
        let upgrade = VoyagerModel(preview: Snapshot(mode: .external, battery: ac), working: false, installation: .needsUpdate)
        upgrade.takeOver()
        precondition(upgrade.confirmation == .install(next: .begin(minutes: 0, threshold: 20, takeOver: true), update: true))
        precondition(upgrade.confirmation?.detail.contains("без таймера") == true)
        precondition(upgrade.confirmation?.detail.contains("20%") == true)
        let pending = upgrade.confirmation
        upgrade.requestRelease()
        precondition(upgrade.confirmation == pending)
        upgrade.confirmation = nil
        upgrade.requestRelease()
        precondition(upgrade.confirmation == .install(next: .allowExternalSleep, update: true))
        precondition(upgrade.confirmation?.destructive == true)
        precondition(upgrade.confirmation?.title.contains("разрешить сон") == true)
        let starting = VoyagerModel(preview: Snapshot(mode: .normal, battery: ac), working: true,
            activity: .request(.begin(minutes: 30, threshold: 20, takeOver: false)))
        precondition(starting.working && !starting.canStart && !starting.canToggle && !starting.canEditThreshold)
        precondition(starting.presentation.deadline == nil && starting.presentation.selectedMinutes == nil)
        precondition(starting.serviceDetail.contains("30 мин"))
        let recovering = VoyagerModel(preview: Snapshot(mode: .recovering), working: false)
        precondition(!recovering.canConfigure)
        print("First installation, cancellation, update, transfer, release and recovery controls verified")
    }

    static func checkTransitions() {
        let ac = Battery(onBattery: false, percent: 9)
        let local = Snapshot(mode: .normal, battery: ac)
        let model = VoyagerModel(preview: local, working: false, installation: .missing)
        precondition(model.canToggle && model.canStart)
        model.choose(15)
        let prompt = model.confirmation!
        model.confirmation = nil
        for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: true, percent: 20)] {
            model.receive(Snapshot(mode: .normal, battery: battery), installation: .missing)
            model.toggle()
            model.choose(15)
            precondition(!model.canStart && !model.canToggle && model.confirmation == nil)
            model.confirm(prompt)
            precondition(model.alertMessage != nil && !model.working)
            precondition(model.alertMessage?.title.contains("таймер") == true)
            precondition(model.alertMessage?.detail == battery.startProblem(at: 20))
            model.alertMessage = nil
            model.receive(Snapshot(mode: .external, battery: battery), installation: .ready)
            model.takeOver()
            precondition(model.confirmation == nil)
            model.requestRelease()
            precondition(model.confirmation == .release)
            model.confirmation = nil
            model.receive(Snapshot(mode: .active, battery: battery), installation: .ready)
            precondition(model.canToggle && !model.canStart)
        }
        let expired = Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 15),
                               message: "Таймер завершён.")
        model.receive(expired, installation: .ready)
        precondition(model.notice?.text == "Таймер завершён. Снизьте порог до\u{00a0}10% или подключите питание.")
        precondition(model.notice?.event == expired.message && model.notice?.block == model.presentation.startAdvice(at: 20))
        precondition(model.startProblem == expired.battery.startProblem(at: 20) && !model.canStart)
        precondition(model.notice?.warning == true)
        precondition(model.protectionHint.warning && model.protectionHint.text.contains("Таймер завершён."))
        let battery = Battery(onBattery: true, percent: 28)
        model.receive(Snapshot(mode: .active, threshold: 25, battery: battery), installation: .ready)
        precondition(model.thresholdLabel(for: 25) == "25%")
        precondition(model.thresholdLabel(for: 30) == "30% — завершить сеанс")
        precondition(model.protectionHint.text.contains("28%") && model.protectionHint.text.contains("от 30%"))
        precondition(!model.protectionHint.warning)
        precondition(model.serviceDetail.contains("завершите сеанс"))
        model.receive(Snapshot(mode: .active, threshold: 30, battery: battery), installation: .ready)
        precondition(model.protectionHint.warning)
        model.receive(Snapshot(mode: .normal, threshold: 30, battery: battery,
                               message: "Сработала защита батареи."), installation: .ready)
        precondition(model.protectionHint.warning && model.protectionHint.text.contains("Сработала защита"))
        precondition(!model.serviceDetail.contains("завершите сеанс"))
        model.receive(Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 30)), installation: .ready)
        precondition(model.thresholdLabel(for: 25) == "25%")
        precondition(model.thresholdLabel(for: 30) == "30% — запуск недоступен")
        model.receive(Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 18)), installation: .ready)
        precondition(model.thresholdLabel(for: 15) == "15%")
        precondition(model.thresholdLabel(for: 20) == "20% — передача недоступна")
        let advice = "Снизьте порог до\u{00a0}15% или подключите питание."
        precondition(model.notice?.block == advice)
        precondition(model.protectionHint.text == "Защита не действует. Передача управления недоступна.\n" + advice)
        precondition(model.protectionHint.warning && model.canChange && !model.canStart)
        for unavailable in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: true, percent: 9)] {
            model.receive(Snapshot(mode: .external, battery: unavailable), installation: .ready)
            precondition(model.canChange && !model.canStart && model.protectionHint.warning)
            precondition(model.protectionHint.text.contains("Защита не действует"))
            precondition(model.protectionHint.text.hasSuffix(unavailable.startProblem(at: 20)!))
        }
        model.receive(Snapshot(mode: .normal, battery: Battery(onBattery: false, percent: 30)), installation: .ready)
        precondition(model.thresholdLabel(for: 30) == "30%")
        for charge in [18, 20, 21, nil] as [Int?] {
            let plugged = Battery(onBattery: false, percent: charge)
            model.receive(Snapshot(mode: .active, threshold: 20, battery: plugged), installation: .ready)
            let stops = charge.map { $0 <= 20 } == true
            precondition(model.canStart && model.protectionHint.warning == stops,
                         "Warn in settings when unplugging would stop an active session")
            if stops {
                precondition(model.protectionHint.text.contains("отключить питание"))
                model.editThreshold(true)
                model.threshold = 15
                precondition(!model.protectionHint.warning && model.presentation.protectionWarning != nil,
                             "Slider previews must not change the confirmed session")
                model.threshold = 20
                model.editThreshold(false)
            }
        }
        let closeToLimit = Snapshot(mode: .active, threshold: 25, battery: battery)
        let current = VoyagerModel(preview: closeToLimit, working: false)
        let nearCutoff = current.quickCommands
        precondition(nearCutoff.protectionWarning == "При заряде 25% сеанс завершится")
        current.editThreshold(true)
        current.threshold = 15
        precondition(current.quickCommands == nearCutoff && current.protectionWarning == nearCutoff.protectionWarning,
                     "Dragging the slider cannot clear confirmed battery warnings")
        current.threshold = 25
        current.editThreshold(false)
        current.receive(Snapshot(mode: .active, threshold: 25, battery: Battery(onBattery: true, percent: 29)),
                        installation: .ready)
        precondition(current.quickCommands == nearCutoff, "Unchanged warnings must not dismiss an open menu")
        current.receive(Snapshot(mode: .active, threshold: 25, battery: Battery(onBattery: true, percent: 31)),
                        installation: .ready)
        precondition(current.quickCommands != nearCutoff && current.quickCommands.protectionWarning == nil)
        let openMenu = model.presentation.thresholdMenu
        model.receive(Snapshot(mode: .normal, battery: ac, message: expired.message), installation: .ready)
        let savedThreshold = model.threshold
        model.chooseThreshold(savedThreshold == 35 ? 30 : 35, from: openMenu)
        precondition(model.threshold == savedThreshold && !model.working,
                     "A selection from a finished session cannot edit the next session's preference")
        precondition(model.notice?.text == expired.message && model.notice?.warning == false)
        model.receive(Snapshot(mode: .external, battery: ac, message: "Предыдущий сеанс прерван.",
                               error: "Нет связи."), installation: .needsUpdate)
        precondition(model.notice?.text == "Нет связи. Предыдущий сеанс прерван.")
        model.receive(Snapshot(mode: .otherClient, threshold: 45, battery: ac), installation: .ready)
        precondition(!model.canToggle && model.threshold == 45)
        model.receive(local, installation: .ready)
        precondition(model.threshold == Voyager.defaultLevel)
        model.receive(Snapshot(mode: .active, battery: ac), installation: .ready)
        for unavailable in [Mode.unknown, .otherClient] {
            model.receive(Snapshot(mode: unavailable), installation: .needsUpdate)
            precondition(model.state.mode == .recovering && !model.canConfigure)
        }
        model.receive(Snapshot(mode: .external, battery: ac), installation: .needsUpdate)
        model.requestRelease()
        precondition(model.confirmation == .install(next: .allowExternalSleep, update: true))
        precondition(VoyagerModel.thresholdOptions == [10, 15, 20, 25, 30, 35, 40, 45, 50])
        precondition(!model.canEditThreshold && !model.canStart, "A pending confirmation locks the controls")
        model.chooseThreshold(40)
        precondition(model.threshold == Voyager.defaultLevel)
        model.confirmation = nil
        precondition(model.canEditThreshold)
        model.receive(Snapshot(mode: .otherClient, threshold: 45, battery: ac), installation: .ready)
        model.chooseThreshold(15)
        precondition(!model.canEditThreshold && model.threshold == 45)
        model.receive(local, installation: .otherUser)
        model.choose(15)
        model.install()
        precondition(model.confirmation == nil && !model.canToggle && !model.canConfigure)
        print("Battery checks, session ownership and interrupted service recovery verified")
    }

    static func checkChangedConfirmations() {
        let battery = Battery(onBattery: false, percent: 56)
        let idle = Snapshot(mode: .normal, battery: battery)
        let external = Snapshot(mode: .external, battery: battery)
        let timer = Command.begin(minutes: 120, threshold: 20, takeOver: false)
        let prompt = VoyagerModel.Confirmation.install(next: timer, update: false)
        let checks: [(VoyagerModel.Confirmation, Snapshot, Installation)] = [
            (prompt, idle, .ready), (prompt, external, .missing), (prompt, idle, .otherUser),
            (.transfer(threshold: 20), idle, .ready), (.release, external, .needsUpdate),
            (.remove(mode: .normal), Snapshot(mode: .otherClient, battery: battery), .ready),
            (.install(next: .allowExternalSleep, update: true), idle, .needsUpdate)
        ]
        for (action, current, installation) in checks {
            let model = VoyagerModel(preview: current, working: false, installation: installation)
            model.confirm(action)
            precondition(!model.working && model.alertMessage?.title.isEmpty == false &&
                         model.alertMessage?.detail.isEmpty == false,
                         "An outdated confirmation needs an explanation")
        }
        // Keep the prompt open while the original restriction disappears. The
        // final state is identical, but the new restriction needs new consent.
        for setup in [Installation.ready, .missing, .needsUpdate] {
            for transfer in [false, true] {
                let model = VoyagerModel(preview: external, working: false, installation: setup)
                if transfer { model.takeOver() } else { model.requestRelease() }
                let action = model.confirmation!
                model.receive(idle, installation: setup)
                model.receive(external, installation: setup)
                model.confirmation = nil
                model.confirm(action)
                precondition(!model.working && model.alertMessage != nil)
            }
        }
        let removal = VoyagerModel(preview: external, working: false)
        removal.requestRemoval()
        let action = removal.confirmation!
        precondition(action.destructive && action.detail.contains("останется отключённым"))
        precondition(removal.serviceDetail.contains("не снимет запрет"))
        removal.receive(external, installation: .needsUpdate)
        removal.receive(external, installation: .ready)
        removal.confirmation = nil
        removal.confirm(action)
        precondition(!removal.working && removal.alertMessage?.title.contains("не удалена") == true)
        let owner = VoyagerModel(preview: idle, working: false, installation: .missing)
        owner.choose(120)
        owner.receive(Snapshot(mode: .external, battery: battery, message: "Предыдущий сеанс прерван."),
                      installation: .otherUser)
        owner.confirmation = nil
        owner.confirm(prompt)
        precondition(owner.alertMessage?.detail == owner.serviceDetail && owner.serviceDetail.contains("разрешить сон"))
        let active = VoyagerModel(preview: Snapshot(mode: .active, threshold: 20, battery: battery), working: false)
        active.editThreshold(true)
        active.editThreshold(false)
        precondition(!active.working, "Clicking without changing the level must not send a command")
        print("Changed confirmations and unchanged slider verified")
    }

    static func checkConnectionAndOwnership() {
        let battery = Battery(onBattery: true, percent: 21)
        let lost = Snapshot(mode: .normal, battery: battery, error: "Нет связи со службой.")
        let model = VoyagerModel(preview: lost, working: false, installation: .unreachable)
        model.choose(15)
        precondition(!model.canStart && !model.canToggle && model.confirmation == nil)
        model.install()
        precondition(model.confirmation == .install(next: nil, update: true))
        model.confirmation = nil
        model.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
        precondition(model.canStart && model.canToggle && model.alertMessage == nil)
        let interrupted = Snapshot(mode: .external, battery: battery,
                                   message: "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет.")
        for setup in [Installation.ready, .missing, .needsUpdate, .unreachable] {
            model.receive(interrupted, installation: setup)
            precondition(model.serviceDetail.contains("Сон отключён") && model.serviceDetail.contains("прерван"))
            precondition(model.thresholdHelp.contains("не действует"))
            precondition((model.recoveryLink != nil) == model.canChange)
            if setup != .ready {
                model.install()
                let info = model.confirmation?.introduction(for: model.presentation)
                precondition(info?.contains("не снимет запрет") == true && info?.contains("прерван") == true)
                model.confirmation = nil
            }
        }
        let failure = "Не удалось прочитать настройки питания."
        model.receive(Snapshot(battery: battery, error: failure), installation: .ready)
        precondition(model.recoveryLink?.message == failure && !model.canStart)
        model.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
        precondition(model.recoveryLink == nil && model.canStart)
        model.receive(interrupted, installation: .otherUser)
        precondition(model.recoveryLink == nil)
        model.requestRelease()
        precondition(!model.canConfigure && model.confirmation == nil)
        precondition(model.notice?.event == nil, "Do not tell a different user to press a missing button")
        precondition(model.serviceDetail.contains("прерван") && !model.showsThreshold)
        model.receive(interrupted, installation: .ready)
        precondition(model.notice?.event == interrupted.message)
        model.requestRelease()
        precondition(model.confirmation == .release)
        model.confirmation = nil
        model.receive(Snapshot(mode: .otherClient, battery: battery), installation: .needsUpdate)
        precondition(!model.canConfigure && !model.showsThreshold && model.serviceDetail.contains("другой копии"))
        model.receive(Snapshot(mode: .otherClient, threshold: 40, battery: battery), installation: .ready)
        precondition(model.showsThreshold && !model.canEditThreshold && model.threshold == 40)
        for unavailable in [Battery(onBattery: true), Battery(onBattery: nil, percent: 44)] {
            model.receive(Snapshot(mode: .otherClient, threshold: 40, battery: unavailable,
                                   message: unavailable.protectionIssue), installation: .ready)
            precondition(model.protectionHint.warning && model.protectionHint.text == model.notice?.event)
            precondition(!model.canEditThreshold && !model.canToggle && model.threshold == 40)
        }
        let warning = Snapshot(mode: .active, threshold: 35, battery: Battery(onBattery: false, percent: 64),
                               error: "Не удалось прочитать настройки питания.")
        model.receive(warning, installation: .ready)
        precondition(model.protectionHint.warning && model.protectionHint.text == warning.error)
        precondition(model.threshold == 35 && warning.commandError(for: .threshold(35)) == nil)
        precondition(!model.canStart && model.canToggle && model.canEditThreshold,
                     "An unverified session can be stopped or protected, but not restarted")
        model.receive(Snapshot(mode: .active, threshold: 35, battery: warning.battery), installation: .ready)
        precondition(model.canStart && model.canToggle && model.canEditThreshold)
        print("Service reconnection, interrupted session and ownership controls verified")
    }

    static func checkSessionInterruptions() {
        let battery = Battery(onBattery: false, percent: 64)
        let active = Snapshot(mode: .active, threshold: 25, battery: battery)
        let normal = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: active, working: false)
        let partial = Battery(onBattery: nil, percent: 33)
        let error = "Не удалось прочитать настройки питания."
        model.receive(Snapshot(mode: .active, threshold: 25, battery: partial,
                               message: partial.protectionIssue, error: error), installation: .ready)
        precondition(model.notice?.error == error && model.notice?.event == partial.protectionIssue)
        precondition(model.protectionHint.text == partial.protectionIssue && model.protectionHint.warning)
        precondition(model.serviceDetail == error)
        precondition(model.canToggle && !model.canStart && model.canEditThreshold)
        model.receive(active, installation: .ready)
        precondition(model.notice == nil && model.canStart)
        for mode in [Mode.unknown, .otherClient] {
            model.receive(Snapshot(mode: mode, battery: battery), installation: .unreachable)
            precondition(model.state.mode == .recovering && model.notice == nil && !model.canStart)
        }
        model.receive(normal, installation: .unreachable)
        precondition(model.connectionDetail.contains("Сеанс прерван") && !model.canStart)
        precondition(model.connectionTitle.contains("Сеанс прерван") && !model.suggestsServiceUpdate)
        model.receive(normal, installation: .ready)
        model.receive(normal, installation: .ready)
        precondition(model.notice?.event?.contains("Сеанс прерван") == true && model.canStart)
        let restored = model.presentation.statusItemDescription(at: .now, interruption: model.interruptedSessionNotice)
        precondition(restored.contains("Сеанс прерван") && restored.contains("Сон разрешён"))
        model.receive(active, installation: .ready)
        precondition(model.interruptedSessionNotice == nil)
        model.receive(normal, installation: .ready, for: .stop)
        precondition(model.notice == nil, "A deliberate stop isn't a lost session")
        for command in [Command.threshold(30), .begin(minutes: 15, threshold: 25, takeOver: false)] {
            model.receive(active, installation: .ready)
            model.receive(Snapshot(battery: battery, error: "Нет связи."), installation: .unreachable, for: command)
            precondition(model.state.mode == .recovering && !model.canStart && model.notice == nil)
            model.receive(normal, installation: .ready)
            precondition(model.notice?.event == model.serviceDetail && model.serviceDetail.contains("Сеанс прерван"))
            model.receive(active, installation: .ready)
            precondition(model.notice == nil && !model.serviceDetail.contains("прерван"))
        }
        print("Independent warnings, interrupted sessions and delayed release verified")
    }

    static func checkAlertKeys() {
        func key(_ text: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                             isARepeat: false, keyCode: text == "\u{1b}" ? 53 : 36)!
        }
        precondition(NSAlert.isPlainEscape(key("\u{1b}")))
        for modifier in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
            precondition(!NSAlert.isPlainEscape(key("\u{1b}", modifier)))
        }
        precondition(!NSAlert.isPlainEscape(key("\r")) && !NSAlert.isPlainEscape(key(" ")))
        print("Plain Escape kept distinct from Return, Space and shortcuts")
    }

    static func checkQuitDuringOperation() {
        let battery = Battery(onBattery: false, percent: 64)
        let scenarios: [(Mode, Installation)] = [
            (.normal, .ready), (.active, .ready), (.recovering, .ready),
            (.external, .ready), (.normal, .missing), (.unknown, .needsUpdate)
        ]
        for (mode, installation) in scenarios {
            let model = VoyagerModel(preview: Snapshot(mode: mode, battery: battery),
                                     working: true, installation: installation)
            precondition(model.shouldQuit() == .terminateLater, "Quit must wait for the pending operation")
            precondition(model.shouldQuit() == .terminateLater && !model.hasDialog)
            precondition(!model.canChange && !model.canEditThreshold && !model.canConfigure)
        }
        print("Quit waits for pending operations without stacking alerts")
    }

    static func checkRetryFeedback() {
        let battery = Battery(onBattery: false, percent: 64)
        let scenarios: [(Mode, Installation)] = [
            (.unknown, .ready), (.unknown, .missing), (.recovering, .ready),
            (.recovering, .unreachable), (.normal, .unreachable), (.external, .unreachable)
        ]
        for (mode, installed) in scenarios {
            let failure = Snapshot(mode: mode, battery: battery, error: "Нет данных")
            let model = VoyagerModel(preview: failure, working: false, installation: installed, retryState: .checking)
            model.receive(failure, installation: installed)
            guard case .failed(let date) = model.retryState else { preconditionFailure("Missing retry feedback") }
            let lostConnection = installed == .unreachable && (mode == .normal || mode == .external)
            precondition(model.suggestsServiceUpdate == lostConnection)
            model.receive(failure, installation: installed)
            precondition(model.retryState == .failed(date), "Polling must not overwrite the manual attempt")
            model.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
            precondition(model.retryState == .idle && model.canStart)
            precondition(!model.suggestsServiceUpdate)
        }
        let failedRead = Snapshot(battery: Battery(onBattery: nil, percent: 18), error: "Ошибка чтения")
        let offline = Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 18),
                               error: "Нет связи со службой.")
        let restoring = Snapshot(mode: .recovering, battery: battery, error: "Проверяем состояние сна.")
        for (start, first) in [(failedRead, Installation.ready), (restoring, .ready), (offline, .unreachable)] {
            let retry = VoyagerModel(preview: start, working: false, installation: first, retryState: .checking)
            let connectionFailed = first != .unreachable
            retry.receive(connectionFailed ? offline : failedRead, installation: connectionFailed ? .unreachable : .ready)
            precondition(retry.retryState == .idle && !retry.suggestsServiceUpdate)
            precondition(!retry.connectionHint.contains("Обновить"))
        }
        let directCheck = VoyagerModel(preview: Snapshot(mode: .normal, battery: battery),
                                       working: false, retryState: .checking)
        directCheck.receive(offline, installation: .unreachable)
        precondition(directCheck.suggestsServiceUpdate)
        print("A changed issue does not inherit the previous manual retry")
        let model = VoyagerModel(preview: failedRead, working: false, retryState: .failed(.now))
        precondition(model.protectionHint.warning && model.protectionHint.text.contains("источник питания"))
        precondition(model.serviceDetail.contains("Ошибка чтения") && model.recoveryLink?.help.contains("⌘1") == true)
        model.receive(offline, installation: .unreachable)
        precondition(model.retryState == .idle && !model.connectionDetail.contains("обновить"))
        precondition(model.protectionHint.warning && model.protectionHint.text.contains("15%"))
        let retry = VoyagerModel(preview: offline, working: false, installation: .unreachable, retryState: .failed(.now))
        precondition(retry.suggestsServiceUpdate && retry.connectionHint.contains("Обновить…"))
        for result in [VoyagerModel.SetupResult.installed, .updated] {
            let postSetup = VoyagerModel(preview: offline, working: false, installation: .unreachable,
                                         retryState: .failed(.now), setupAwaitingReply: result)
            precondition(!postSetup.canStart && !postSetup.suggestsServiceUpdate)
            precondition(postSetup.connectionHint.contains(result == .installed ? "Служба установлена." : "Служба обновлена.") && postSetup.serviceDetail.contains("macOS"))
            postSetup.receive(offline, installation: .unreachable)
            precondition(postSetup.setupAwaitingReply == result && !postSetup.suggestsServiceUpdate)
            for change in [Installation.ready, .missing, .needsUpdate, .otherUser] {
                let changed = VoyagerModel(preview: offline, working: false, installation: .unreachable,
                                           setupAwaitingReply: result)
                changed.receive(Snapshot(mode: .normal, battery: battery), installation: change)
                precondition(changed.setupAwaitingReply == nil)
            }
        }
        let verifying = VoyagerModel(preview: Snapshot(mode: .normal, battery: battery), working: true,
                                     activity: .verifyService, setupAwaitingReply: .installed)
        precondition(!verifying.canChooseDuration && !verifying.canConfigure && !verifying.canEditThreshold)
        precondition(verifying.serviceDetail == verifying.sessionMenuTitle && verifying.serviceDetail.contains("Проверяем связь"))
        precondition(verifying.quickCommands.durationTitle == nil && verifying.shouldQuit() == .terminateNow)
        print("Service verification, setup result and recovery verified")
        let updating = VoyagerModel(preview: offline, working: true, installation: .unreachable,
                                    retryState: .failed(.now), activity: .update)
        precondition(!updating.suggestsServiceUpdate && updating.connectionHint == SessionActivity.update.title)
        retry.receive(failedRead, installation: .ready)
        precondition(retry.retryState == .idle && retry.protectionHint.warning)
        precondition(!retry.suggestsServiceUpdate)
        retry.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
        precondition(!retry.protectionHint.warning && retry.canStart)
        print("Manual retry result, changing failures, battery advice and recovery verified")
    }

    static func checkPresetSelection() {
        let battery = Battery(onBattery: false, percent: 64)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: idle, working: false, installation: .missing)
        var choices: [Int] = []
        let observer = model.presetChosen.sink { choices.append($0) }
        defer { observer.cancel() }
        model.choose(17)
        for installation in [Installation.missing, .ready] {
            model.receive(Snapshot(), installation: installation)
            precondition(!model.canToggle && !model.canChooseDuration)
            model.toggle()
            for minutes in Voyager.presets {
                precondition(!model.canChoose(minutes) && model.presetEnd(for: minutes, at: .now) == nil)
                model.choose(minutes)
            }
            precondition(choices.isEmpty && !model.hasDialog && !model.working)
        }
        model.receive(idle, installation: .missing)
        precondition(choices.isEmpty)
        model.choose(30)
        model.choose(15) // A sheet is already open.
        precondition(choices == [30] && model.hasDialog)
        model.confirmation = nil
        model.choose(30)
        model.confirmation = nil
        model.toggle()
        precondition(choices == [30, 30, 0])
        print("Timer choices, repeated selections and blocked commands verified")
    }

    static func checkThresholdSteps() {
        let displays: [VoyagerModel.MenuBarDisplay] = [.icon, .countdown, .hidden]
        for (index, display) in displays.enumerated() {
            precondition(display.adjacent(increasing: false) == (index > 0 ? displays[index - 1] : nil))
            precondition(display.adjacent(increasing: true) == (index < displays.count - 1 ? displays[index + 1] : nil))
        }
        let battery = Battery(onBattery: true, percent: 24)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: idle, working: false)
        for level in VoyagerModel.thresholdOptions {
            model.chooseThreshold(level)
            precondition(model.adjacentThreshold(increasing: false) == (level == 10 ? nil : level - 5))
            precondition(model.adjacentThreshold(increasing: true) == (level == 50 ? nil : level + 5))
        }
        let active = Snapshot(mode: .active, threshold: 20, battery: battery)
        model.receive(active, installation: .ready)
        precondition(model.adjacentThreshold(increasing: true) == 25)
        precondition(model.thresholdLabel(for: 25).contains("завершить сеанс"))
        for locked in [VoyagerModel(preview: active, working: true),
                       VoyagerModel(preview: idle, working: false, installation: .otherUser),
                       VoyagerModel(preview: Snapshot(mode: .otherClient, threshold: 20), working: false),
                       VoyagerModel(preview: Snapshot(mode: .recovering), working: false)] {
            precondition(locked.adjacentThreshold(increasing: false) == nil)
            precondition(locked.adjacentThreshold(increasing: true) == nil)
        }
        print("Battery threshold boundaries and disabled steps verified")
    }

    static func checkThresholdReduction() {
        let battery = Battery(onBattery: true, percent: 18)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: idle, working: false)
        guard let offer = model.startThresholdReduction else { preconditionFailure("Missing lower threshold") }
        precondition(offer.current == 20 && offer.proposed == 15 && !model.canStart)

        // Never reinterpret a displayed action as a new offer after a status update.
        for reading in [Battery(onBattery: true, percent: 15), Battery(onBattery: true, percent: 21),
                        Battery(onBattery: false, percent: 18), Battery.unknown] {
            model.receive(Snapshot(mode: .normal, battery: reading), installation: .ready)
            model.applyThresholdReduction(offer)
            precondition(model.threshold == 20 && model.activity == nil)
        }
        for mode in [Mode.active, .otherClient, .recovering, .external, .unknown] {
            let locked = VoyagerModel(preview: Snapshot(mode: mode, threshold: 20, battery: battery), working: false)
            precondition(locked.startThresholdReduction == nil)
            locked.applyThresholdReduction(offer)
            precondition(locked.threshold == 20 && locked.activity == nil)
        }
        for locked in [VoyagerModel(preview: idle, working: true),
                       VoyagerModel(preview: idle, working: false, installation: .otherUser),
                       VoyagerModel(preview: idle, working: false, installation: .unreachable),
                       VoyagerModel(preview: Snapshot(mode: .normal, battery: battery, error: "Ошибка"), working: false)] {
            precondition(locked.startThresholdReduction == nil)
        }
        model.receive(idle, installation: .ready)
        model.chooseThreshold(25)
        model.applyThresholdReduction(offer)
        precondition(model.threshold == 25, "A change to the original threshold invalidates the shortcut")
        model.chooseThreshold(20)
        model.editThreshold(true)
        precondition(model.startThresholdReduction == nil)
        model.applyThresholdReduction(offer)
        precondition(model.threshold == 20)
        model.editThreshold(false)
        for installation in [Installation.ready, .missing, .needsUpdate] {
            model.chooseThreshold(20)
            model.receive(idle, installation: installation)
            precondition(model.startThresholdReduction == offer)
            model.applyThresholdReduction(offer)
            model.applyThresholdReduction(offer)
            model.receive(idle, installation: installation)
            precondition(model.threshold == 15 && model.canStart && model.startThresholdReduction == nil)
            precondition(model.activity == nil && model.confirmation == nil && model.state.mode == .normal)
        }
        print("Threshold shortcut, stale actions, setup and slider ownership verified")
    }

    static func checkDurationAndSliderChanges() {
        let battery = Battery(onBattery: true, percent: 33)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: idle, working: false)
        model.chooseThreshold(25)
        precondition(model.canChoose(0))
        model.receive(Snapshot(mode: .active, threshold: 25, battery: battery), installation: .ready)
        precondition(!model.canChoose(0) && model.canChoose(15) && model.canToggle)
        model.choose(0)
        precondition(!model.working && !model.hasDialog)
        for reason in [Snapshot.AutomaticStop.timer.rawValue, Snapshot.AutomaticStop.battery.rawValue,
                       "Соединение с сеансом прервано."] {
            let timer = Snapshot(mode: .active, minutes: 15, endsAt: .now.addingTimeInterval(30),
                                 threshold: 25, battery: battery)
            model.receive(timer, installation: .ready)
            precondition(model.canChoose(0) && model.canChoose(15))
            model.editThreshold(true)
            model.threshold = 40
            model.receive(timer, installation: .ready)
            precondition(model.threshold == 40 && model.sessionThreshold == 25)
            model.receive(Snapshot(mode: .normal, battery: battery, message: reason), installation: .ready)
            model.threshold = 45
            model.editThreshold(false)
            precondition(model.threshold == 25 && model.canStart && !model.working)
            precondition(model.protectionHint.text.contains(reason) && model.protectionHint.text.contains("25%"))
        }
        model.editThreshold(true)
        model.threshold = 30
        precondition(model.protectionHint.text.contains("30%"), "The hint must track the slider before release")
        model.editThreshold(false)
        model.receive(idle, installation: .ready)
        precondition(model.threshold == 30 && !model.protectionHint.text.contains("25%"))
        print("Unlimited mode, timed restarts and interrupted slider edits verified")
    }

    static func checkInterruptedPress() {
        let battery = Battery(onBattery: false, percent: 84)
        let idle = Snapshot(mode: .normal, battery: battery)
        let setup = VoyagerModel(preview: idle, working: false)
        for installation in [Installation.missing, .needsUpdate] {
            let ready = setup.menuContext
            setup.receive(idle, installation: installation)
            let prompt = setup.menuContext
            precondition(prompt != ready)
            setup.toggle(from: ready)
            setup.choose(30, from: ready)
            precondition(!setup.hasDialog && !setup.working)
            setup.receive(idle, installation: .ready)
            setup.toggle(from: prompt)
            setup.choose(30, from: prompt)
            precondition(!setup.hasDialog && !setup.working && setup.canStart)
        }
        print("Setup and direct start cannot reuse each other's input")
        let timer = Snapshot(mode: .active, minutes: 30, endsAt: .now.addingTimeInterval(60),
                             threshold: 20, battery: battery)
        let done = Snapshot(mode: .normal, battery: battery, message: Snapshot.AutomaticStop.timer.rawValue)
        let model = VoyagerModel(preview: timer, working: false)
        let pressed = model.menuContext
        let original = model.finishedSessions
        model.receive(timer, installation: .ready)
        precondition(model.menuContext == pressed && model.finishedSessions == original)
        model.receive(done, installation: .ready)
        model.receive(done, installation: .ready)
        precondition(model.canStart && model.menuContext != pressed && model.finishedSessions == original + 1)
        model.toggle(from: pressed)
        for minutes in Voyager.presets { model.choose(minutes, from: pressed) }
        precondition(!model.working && !model.hasDialog && model.repeatMinutes == 30)
        model.receive(timer, installation: .ready)
        model.toggle(from: pressed)
        precondition(!model.working && !model.hasDialog && model.finishedSessions == original + 1)
        print("A press from a finished session cannot start or stop another session")
    }

    static func checkDeadlineTransition() {
        let battery = Battery(onBattery: false, percent: 83)
        let expired = Snapshot(mode: .active, minutes: 60, endsAt: .now.addingTimeInterval(-1),
                               threshold: 15, battery: battery)
        let model = VoyagerModel(preview: expired, working: false)
        precondition(!model.canEditThreshold, "The cutoff cannot be changed on an expired timer")
        precondition(!model.canToggle && !model.canStart && !model.canConfigure)
        precondition(model.state.needsStopBeforeQuit)
        model.chooseThreshold(20)
        precondition(model.threshold == 15 && !model.working)
        model.receive(Snapshot(mode: .normal, battery: battery, message: "Таймер завершён."), installation: .ready)
        precondition(model.canEditThreshold && model.canToggle && model.canStart && model.canConfigure)
        model.chooseThreshold(25)
        precondition(model.threshold == 25 && !model.working)
        model.receive(expired, installation: .ready)
        precondition(!model.canEditThreshold)
        model.receive(Snapshot(mode: .active, minutes: 15, endsAt: .now.addingTimeInterval(30),
                               threshold: 25, battery: battery), installation: .ready)
        precondition(model.canEditThreshold && model.canToggle && model.canStart)
        print("Expired timer controls and next session verified")
    }

    static func checkCompletedTimer() {
        let battery = Battery(onBattery: true, percent: 64)
        let done = Snapshot(mode: .normal, battery: battery, message: Snapshot.AutomaticStop.timer.rawValue)
        let model = VoyagerModel(preview: done, working: false)
        precondition(model.repeatMinutes == nil, "A notice alone cannot identify the timer")
        let now = Date()
        for minutes in Voyager.presets where minutes > 0 {
            let timer = Snapshot(mode: .active, minutes: minutes, endsAt: now, threshold: 25, battery: battery)
            let waiting = Snapshot(mode: .recovering, battery: battery, error: "Восстанавливаем сон.")
            for command in [Command.status, .changeDuration(minutes: 0), .threshold(35), .stop] {
                model.receive(timer, installation: .ready)
                model.receive(waiting, installation: .ready, for: command)
                model.receive(waiting, installation: .ready)
                precondition(model.repeatMinutes == nil && !model.canStart)
                model.receive(done, installation: .ready)
                precondition(model.repeatMinutes == (command == .stop ? nil : minutes))
            }
            model.receive(timer, installation: .ready)
            model.receive(waiting, installation: .unreachable)
            model.receive(done, installation: .ready)
            precondition(model.repeatMinutes == nil)
            model.receive(timer, installation: .ready)
            precondition(model.awaitingTimerResult && model.repeatMinutes == nil)
            for change in [Command.changeDuration(minutes: 0), .threshold(35)] {
                var rejected = done
                rejected.error = "Сеанс уже завершён."
                model.receive(rejected, installation: .ready, for: change)
                precondition(model.repeatMinutes == nil)
                model.receive(done, installation: .ready)
                precondition(model.repeatMinutes == minutes)
                model.receive(timer, installation: .ready)
            }
            model.receive(done, installation: .ready)
            model.receive(done, installation: .ready)
            precondition(model.repeatMinutes == minutes && model.presentation.selectedMinutes == nil)
            precondition(model.sessionMenuHeading == "Таймер завершён · Сон разрешён")
            let item = model.menuTimer(for: minutes, at: now)
            precondition(item?.label == SessionPresentation.repeatLabel(minutes) && item?.current == nil)
            precondition(item?.end == SessionPresentation.projectedEnd(for: minutes, at: now))
            model.chooseThreshold(30)
            precondition(model.repeatMinutes == minutes && model.sessionThreshold == 30)
            var low = done
            low.battery.percent = 18
            model.receive(low, installation: .ready)
            precondition(model.repeatMinutes == nil && model.menuTimer(for: minutes, at: now) == nil)
            precondition(model.quickCommands.protectionWarning?.contains("15%") == true)
            model.receive(done, installation: .ready)
            precondition(model.repeatMinutes == minutes)
            var warning = done
            warning.sleepWarning = "Не удалось проверить дисплеи."
            model.receive(warning, installation: .ready)
            precondition(model.repeatMinutes == nil)
            model.receive(timer, installation: .ready)
            model.receive(done, installation: .ready, for: .stop)
            precondition(model.repeatMinutes == nil)
            model.receive(timer, installation: .ready)
            low.message = Snapshot.AutomaticStop.battery.rawValue
            model.receive(low, installation: .ready)
            precondition(model.sessionMenuHeading.contains("защита батареи") && model.repeatMinutes == nil)
            model.receive(done, installation: .ready)
            precondition(model.repeatMinutes == nil)
            for mode: Mode in [.otherClient, .external, .recovering, .normal] {
                model.receive(timer, installation: .ready)
                model.receive(done, installation: .ready)
                model.receive(Snapshot(mode: mode, minutes: minutes, endsAt: now, battery: battery), installation: .ready)
                model.receive(done, installation: .ready)
                precondition(model.repeatMinutes == nil)
            }
        }
        print("Timer repeat, current cutoff, low charge, manual stop and ownership changes verified")
    }

    static func checkThresholdReplies() {
        let battery = Battery(onBattery: false, percent: 40)
        let active = Snapshot(mode: .active, threshold: 20, battery: battery)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: active, working: false)
        model.receive(Snapshot(mode: .otherClient, threshold: 10, battery: battery, error: "Другой сеанс"),
                      installation: .ready, for: .threshold(10))
        model.receive(idle, installation: .ready)
        precondition(model.threshold == 20, "A rejected command cannot set the next session's cutoff")
        model.receive(Snapshot(mode: .active, threshold: 30, battery: battery, error: "Ошибка чтения"),
                      installation: .ready, for: .threshold(30))
        model.receive(idle, installation: .ready)
        precondition(model.threshold == 30, "The service accepted this change despite a power warning")
        let stopped = Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 35),
                               message: "Сработала защита батареи.")
        model.receive(stopped, installation: .ready, for: .threshold(35))
        precondition(model.threshold == 35 && !model.canStart && model.startProblem == stopped.battery.startProblem(at: 35))
        precondition(model.notice?.block == "Снизьте порог до\u{00a0}30% или подключите питание.")
        model.receive(idle, installation: .ready)
        precondition(model.threshold == 35 && model.canStart)
        let low = Battery(onBattery: true, percent: 38)
        let warning = Snapshot(mode: .active, threshold: 35, battery: low, error: "Ошибка чтения")
        model.receive(warning, installation: .ready)
        precondition(model.protectionHint.text == "Ошибка чтения\nЗаряд 38%. При пороге от 40% сеанс завершится сразу.")
        let accepted = Snapshot(mode: .recovering, threshold: 40, battery: low, error: "Восстанавливаем сон")
        model.receive(accepted, installation: .ready, for: .threshold(40))
        model.receive(Snapshot(mode: .recovering, battery: low), installation: .ready)
        precondition(model.threshold == 40 && !model.canEditThreshold && model.recoveryLink != nil)
        precondition(model.protectionHint.text == model.thresholdHelp && model.thresholdHelp.contains("40%"))
        model.receive(Snapshot(mode: .normal, battery: low), installation: .ready)
        precondition(model.threshold == 40 && !model.canStart && model.recoveryLink == nil)
        print("Rejected, accepted and immediately triggered battery thresholds verified")
    }

    static func checkTimerShortcuts() {
        for minutes in Voyager.presets where minutes > 0 {
            for restarting in [true, false] {
                func size(focused: Bool, contrast: ColorSchemeContrast) -> NSSize {
                    let shortcut = TimerShortcut(minutes: minutes, restarting: restarting,
                                                 colors: Palette(.light, contrast), focused: focused, choose: {})
                    return NSHostingView(rootView: shortcut).fittingSize
                }
                let idle = size(focused: false, contrast: .standard)
                precondition(idle.height >= 28 && idle.width >= 28)
                // Keep room for the keyboard preview in the 350 pt menu panel.
                precondition(idle.width <= MenuPanel.width - 2 * 16 - 170, "Shortcut too wide: \(minutes) / \(restarting) / \(idle.width)")
                precondition(size(focused: true, contrast: .standard) == idle)
                precondition(size(focused: true, contrast: .increased) == idle)
            }
        }
        print("Timer shortcuts retain their hit area with focus and increased contrast")
    }

    static func checkContrast() {
        func luminance(_ color: Color) -> Double {
            let rgb = NSColor(color).usingColorSpace(.sRGB)!
            let linear = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { n in
                n <= 0.04045 ? n / 12.92 : pow((n + 0.055) / 1.055, 2.4)
            }
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        }
        for scheme in [ColorScheme.light, .dark] {
            for contrast in [ColorSchemeContrast.standard, .increased] {
                let palette = Palette(scheme, contrast)
                let pairs = [(palette.text, palette.background), (palette.secondary, palette.background),
                             (palette.accent, palette.background), (palette.warning, palette.background),
                             (palette.secondary, palette.control), (palette.text, palette.control),
                             (palette.accent, palette.control), (palette.warning, palette.control),
                             (Color.white, palette.fill)]
                let ratios = pairs.map { text, background in
                    let a = luminance(text), b = luminance(background)
                    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
                }
                precondition(ratios.allSatisfy { $0 >= 4.5 })
                print(scheme, contrast, "minimum text contrast", String(format: "%.2f", ratios.min()!))
            }
        }
    }

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for name in ["Night", "Sunrise"] {
            guard let path = Bundle.main.path(forResource: name, ofType: "png"), NSImage(contentsOfFile: path) != nil
            else { fatalError("Missing \(name).png") }
        }
        checkLanguageChoices()
        checkSettingsStatus()
        checkDockVisibility()
        checkCountdownExample()
        checkLidChoices()
        checkSessionMenu()
        checkConfirmations()
        checkTransitions()
        checkChangedConfirmations()
        checkConnectionAndOwnership()
        checkSessionInterruptions()
        checkThresholdReplies()
        checkPresetSelection()
        checkThresholdSteps()
        checkThresholdReduction()
        checkDurationAndSliderChanges()
        checkInterruptedPress()
        checkDeadlineTransition()
        checkCompletedTimer()
        checkAlertKeys()
        checkQuitDuringOperation()
        checkRetryFeedback()
        checkContrast()
        let ac = Battery(onBattery: false, percent: 75)
        let mobile = Battery(onBattery: true, percent: 68)
        let active = Snapshot(mode: .active, minutes: 60, endsAt: Date().addingTimeInterval(3595),
                              threshold: 20, battery: ac)
        let partial = Battery(onBattery: nil, percent: 33)
        let failedReadings = Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt, threshold: 25,
                                      battery: partial, message: partial.protectionIssue,
                                      error: "Не удалось прочитать настройки питания.")
        let recovering = Snapshot(mode: .recovering, battery: ac,
                                  error: "macOS пока не подтвердила снятие запрета сна. Служба повторит попытку.")
        let low = Battery(onBattery: true, percent: 23)
        let recoveringCutoff = Snapshot(mode: .recovering, threshold: 25, battery: low, error: recovering.error)
        let cleared = Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 16),
                               message: "Запрет снят вне приложения.")
        let disconnected = Snapshot(mode: .normal, battery: ac, message: "Соединение с сеансом прервано.")
        for result in [cleared, disconnected] {
            let model = VoyagerModel(preview: active, working: false)
            model.receive(result, installation: .ready)
            precondition(model.presentation.completionTitle == nil && model.notice?.event == result.message)
            precondition(result.message.map(model.protectionHint.text.contains) == true)
            precondition(model.canStart == !result.battery.low(at: 20))
        }
        let displayUnavailable = Snapshot(mode: .normal, battery: ac, message: Snapshot.AutomaticStop.timer.rawValue,
                                          sleepWarning: "Не удалось проверить дисплеи. Переход в сон не запрошен.")
        let sleepRejected = Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 18),
                                     message: Snapshot.AutomaticStop.battery.rawValue,
                                     sleepWarning: "macOS отклонила запрос на переход в сон.")
        for result in [displayUnavailable, sleepRejected] {
            let model = VoyagerModel(preview: result, working: false)
            precondition(model.notice?.event == result.message && model.presentation.completionTitle != nil)
            precondition(model.settingsSleepTitle == "Сон разрешён" && model.serviceDetail == result.sleepWarning)
            precondition(result.message.map(model.protectionHint.text.contains) == true)
            precondition(!model.protectionHint.text.contains("дисплеи"))
            precondition(model.canStart == !result.battery.low(at: 20))
            model.receive(active, installation: .ready)
            precondition(model.presentation.sleepWarning == nil && model.notice == nil)
        }
        let scenarios: [(String, Snapshot)] = [
            ("open-lid-ready", Snapshot(mode: .normal, battery: mobile)),
            ("open-lid-external", Snapshot(mode: .external, battery: ac)),
            ("open-lid-manual", Snapshot(mode: .active, threshold: 20, battery: mobile, lidBehavior: .allowSleep)),
            ("open-lid-timer", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt,
                                        threshold: 20, battery: ac, lidBehavior: .allowSleep)),
            ("open-lid-low", Snapshot(mode: .active, threshold: 20, battery: low, lidBehavior: .allowSleep)),
            ("open-lid-pending", Snapshot(mode: .active, threshold: 20, battery: ac, lidBehavior: .allowSleep)),
            ("settings-open-lid", Snapshot(mode: .active, threshold: 20, battery: ac, lidBehavior: .allowSleep)),
            ("normal", Snapshot(mode: .normal, battery: mobile)),
            ("first-use", Snapshot(mode: .normal, battery: mobile)),
            ("first-use-low", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 18))),
            ("starting", Snapshot(mode: .normal, battery: mobile)),
            ("stopping", active),
            ("switching", active),
            ("settings-starting", Snapshot(mode: .normal, battery: mobile)),
            ("update", Snapshot(mode: .normal, battery: mobile)),
            ("timer", active),
            ("timer-failed-readings", failedReadings),
            ("timer-missing-source", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt, threshold: 25,
                                              battery: partial, message: partial.protectionIssue)),
            ("timer-missing-charge", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt, threshold: 25,
                                              battery: Battery(onBattery: true),
                                              message: Battery(onBattery: true).protectionIssue)),
            ("settings-failed-readings", failedReadings),
            ("session-disconnected", active),
            ("session-reconnected", active),
            ("settings-session-disconnected", active),
            ("settings-session-reconnected", active),
            ("settings-peer-unverified", Snapshot(mode: .otherClient, minutes: 30, endsAt: active.endsAt,
                                                  threshold: 40, battery: partial, message: partial.protectionIssue)),
            ("timer-midway", Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(450),
                                      threshold: 25, battery: mobile)),
            ("timer-elapsed", Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(-2),
                                       threshold: 25, battery: mobile)),
            ("settings-timer-elapsed", Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(-2),
                                                threshold: 25, battery: mobile)),
            ("timer-elapsed-error", Snapshot(mode: .active, minutes: 30, endsAt: Date().addingTimeInterval(-2),
                                             battery: ac, error: "Не удалось прочитать настройки питания.")),
            ("timer-finished", Snapshot(mode: .normal, battery: mobile, message: "Таймер завершён.")),
            ("repeat-short", Snapshot(mode: .active, minutes: 15, endsAt: .now, threshold: 20, battery: mobile)),
            ("repeat-long", Snapshot(mode: .active, minutes: 240, endsAt: .now, threshold: 20, battery: ac)),
            ("repeat-contrast", Snapshot(mode: .active, minutes: 30, endsAt: .now, threshold: 20, battery: mobile)),
            ("settings-timer-low", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 18),
                                            message: Snapshot.AutomaticStop.timer.rawValue)),
            ("display-check", Snapshot(mode: .normal, battery: ac, message: "Сон разрешён. Не удалось проверить дисплеи.")),
            ("timer-display-unavailable", displayUnavailable),
            ("settings-timer-display-unavailable", displayUnavailable),
            ("battery-sleep-rejected", sleepRejected),
            ("settings-battery-sleep-rejected", sleepRejected),
            ("external-stop", cleared),
            ("settings-external-stop", cleared),
            ("lost-watch", disconnected),
            ("settings-lost-watch", disconnected),
            ("settings-minimum-threshold", Snapshot(mode: .normal, battery: mobile)),
            ("settings-maximum-threshold", Snapshot(mode: .normal, battery: mobile)),
            ("timer-unverified", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt, threshold: 20,
                                          battery: ac, error: "Не удалось прочитать настройки питания.")),
            ("timer-unverified-unplug", Snapshot(mode: .active, minutes: 30, endsAt: active.endsAt, threshold: 20,
                                                battery: Battery(onBattery: false, percent: 17), error: failedReadings.error)),
            ("manual-unverified-low", Snapshot(mode: .active, threshold: 20,
                                               battery: Battery(onBattery: true, percent: 23), error: failedReadings.error)),
            ("manual-unverified", Snapshot(mode: .active, battery: mobile,
                                           error: "Не удалось прочитать настройки питания.")),
            ("timer-long", Snapshot(mode: .active, minutes: 240, endsAt: Date().addingTimeInterval(8350),
                                    threshold: 25, battery: Battery(onBattery: false, percent: 9))),
            ("contrast", Snapshot(mode: .active, minutes: 30, endsAt: Date().addingTimeInterval(1127),
                                  threshold: 25, battery: mobile)),
            ("timer-short", Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(35),
                                     threshold: 50, battery: Battery(onBattery: false, percent: 100))),
            ("manual", Snapshot(mode: .active, battery: mobile)),
            ("interrupted-ready", Snapshot(mode: .external, battery: mobile, message: "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет.")),
            ("interrupted-low", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 15), message: "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет.")),
            ("interrupted-first", Snapshot(mode: .external, battery: mobile, message: "Предыдущий сеанс прерван.")),
            ("interrupted-update", Snapshot(mode: .external, battery: mobile, message: "Предыдущий сеанс прерван.")),
            ("interrupted-charge", Snapshot(mode: .external, battery: Battery(onBattery: true), message: "Предыдущий сеанс прерван.")),
            ("external-unknown", Snapshot(mode: .external)),
            ("external-moving", Snapshot(mode: .external, battery: ac)),
            ("interrupted-releasing", Snapshot(mode: .external, battery: ac, message: "Предыдущий сеанс прерван.")),
            ("external-contrast", Snapshot(mode: .external, battery: mobile)),
            ("external", Snapshot(mode: .external, battery: ac)),
            ("external-low", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 9))),
            ("external-cutoff", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 17))),
            ("settings-external-cutoff", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 17))),
            ("settings-external-no-source", Snapshot(mode: .external, battery: .unknown)),
            ("settings-external-no-charge", Snapshot(mode: .external, battery: Battery(onBattery: true))),
            ("settings-interrupted-low", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 9),
                                                   message: "Предыдущий сеанс прерван.")),
            ("minimum-charge", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 10))),
            ("missing-power", Snapshot(mode: .normal)),
            ("other-user", Snapshot(mode: .normal, battery: ac)),
            ("interrupted-other-user", Snapshot(mode: .external, battery: mobile,
                                message: "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет.")),
            ("unreachable", Snapshot(mode: .normal, battery: ac, error: "Нет связи со службой.")),
            ("verify-service", Snapshot(mode: .normal, battery: ac)),
            ("settings-verify-service", Snapshot(mode: .normal, battery: ac)),
            ("retry-installed-unreachable", Snapshot(mode: .normal, battery: ac, error: "Нет связи со службой.")),
            ("settings-installed-unreachable", Snapshot(mode: .normal, battery: ac, error: "Нет связи со службой.")),
            ("retry-updated-unreachable", Snapshot(mode: .external, battery: low,
                                                    message: "Предыдущий сеанс прерван.", error: "Нет связи со службой.")),
            ("settings-updated-unreachable", Snapshot(mode: .external, battery: low,
                                                       message: "Предыдущий сеанс прерван.", error: "Нет связи со службой.")),
            ("settings-unreachable", Snapshot(mode: .normal, battery: ac, error: "Нет связи со службой.")),
            ("settings-unverified", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt, threshold: 35,
                                              battery: ac, error: "Не удалось прочитать настройки питания.")),
            ("settings-unverified-cutoff", Snapshot(mode: .active, minutes: 30, endsAt: active.endsAt,
                                                     threshold: 20, battery: low, error: failedReadings.error)),
            ("settings-unverified-unplug", Snapshot(mode: .active, minutes: 30, endsAt: active.endsAt, threshold: 20,
                                                     battery: Battery(onBattery: false, percent: 18), error: failedReadings.error)),
            ("settings-peer-unavailable", Snapshot(mode: .otherClient, battery: mobile)),
            ("settings-other-user", Snapshot(mode: .normal, battery: ac)),
            ("recovering", recovering),
            ("other", Snapshot(mode: .otherClient, minutes: 60, endsAt: active.endsAt, battery: mobile)),
            ("other-known", Snapshot(mode: .otherClient, minutes: 60, endsAt: active.endsAt,
                                     threshold: 35, battery: mobile)),
            ("low", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 19),
                             message: "Сработала защита батареи.")),
            ("expired-low", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 15),
                                     message: "Таймер завершён.")),
            ("at-limit", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 20))),
            ("no-battery", Snapshot(mode: .active, battery: Battery(onBattery: true),
                                    message: "Заряд неизвестен. Защита батареи временно недоступна.")),
            ("error", Snapshot(mode: .external, battery: mobile,
                               error: "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет.")),
            ("interrupted", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 15),
                                   message: "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет.",
                                   error: "Служба недоступна. Проверьте её в настройках Voyager One.")),
            ("unknown", Snapshot(error: "macOS не сообщила состояние сна.")),
            ("retry-unknown", Snapshot(error: "Не удалось прочитать настройки питания.")),
            ("retry-partial-power", Snapshot(battery: partial, error: "Не удалось прочитать настройки питания.")),
            ("retry-no-charge", Snapshot(battery: Battery(onBattery: true), error: "Не удалось прочитать настройки питания.")),
            ("settings-retry-partial", Snapshot(battery: partial, error: "Не удалось прочитать настройки питания.")),
            ("settings-no-charge-unreachable", Snapshot(mode: .normal, battery: Battery(onBattery: true),
                                                       error: "Нет связи со службой.")),
            ("settings-source-unreachable", Snapshot(mode: .normal, battery: .unknown, error: "Нет связи со службой.")),
            ("retry-recovering", recovering),
            ("retry-unreachable", Snapshot(mode: .external, battery: ac, message: "Предыдущий сеанс прерван.")),
            ("quitting", active),
            ("settings-quitting", active),
            ("loading", Snapshot()),
            ("working", Snapshot(mode: .normal, battery: mobile)),
            ("settings", active),
            ("settings-countdown", active),
            ("settings-countdown-no-dock", active),
            ("settings-countdown-unverified-no-dock", failedReadings),
            ("settings-countdown-peer", Snapshot(mode: .otherClient, minutes: 60, endsAt: active.endsAt,
                                                  threshold: 25, battery: mobile)),
            ("settings-countdown-idle", Snapshot(mode: .normal, battery: mobile)),
            ("settings-countdown-idle-no-dock", Snapshot(mode: .normal, battery: mobile)),
            ("settings-countdown-manual", Snapshot(mode: .active, minutes: 0, threshold: 20, battery: mobile)),
            ("settings-countdown-long-no-dock", Snapshot(mode: .active, minutes: 240,
                                                        endsAt: Date().addingTimeInterval(13650), threshold: 20, battery: ac)),
            ("settings-no-dock", Snapshot(mode: .normal, battery: mobile)),
            ("settings-countdown-near", Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(563),
                                                threshold: 25, battery: Battery(onBattery: true, percent: 28))),
            ("settings-hidden-near", Snapshot(mode: .active, threshold: 25, battery: Battery(onBattery: true, percent: 28))),
            ("settings-hidden", Snapshot(mode: .normal, battery: mobile)),
            ("settings-hidden-timer", active),
            ("settings-hidden-manual", Snapshot(mode: .active, minutes: 0, threshold: 20, battery: mobile)),
            ("settings-contrast", Snapshot(mode: .normal, threshold: 35, battery: Battery(onBattery: true, percent: 28),
                                           message: "Сработала защита батареи.")),
            ("settings-unknown", Snapshot(mode: .active, battery: .unknown)),
            ("settings-countdown-no-source", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt,
                                                       threshold: 20, battery: partial, message: partial.protectionIssue)),
            ("near-limit", Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(563),
                                    threshold: 25, battery: Battery(onBattery: true, percent: 28))),
            ("plugged-low", Snapshot(mode: .normal, battery: Battery(onBattery: false, percent: 9))),
            ("plugged-session", Snapshot(mode: .active, threshold: 25, battery: Battery(onBattery: false, percent: 9))),
            ("settings-plugged-low", Snapshot(mode: .active, threshold: 20, battery: Battery(onBattery: false, percent: 18))),
            ("threshold-pending", Snapshot(mode: .active, threshold: 20, battery: Battery(onBattery: false, percent: 18))),
            ("settings-threshold-pending", Snapshot(mode: .active, threshold: 20, battery: Battery(onBattery: false, percent: 18))),
            ("at-cutoff", Snapshot(mode: .active, minutes: 30, endsAt: Date().addingTimeInterval(375),
                                   threshold: 25, battery: Battery(onBattery: true, percent: 25))),
            ("desktop", Snapshot(mode: .normal, battery: Battery(onBattery: false))),
            ("settings-partial", Snapshot(mode: .normal, battery: Battery(onBattery: nil, percent: 33))),
            ("settings-desktop", Snapshot(mode: .normal, battery: Battery(onBattery: false))),
            ("full-charge", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 100))),
            ("settings-near", Snapshot(mode: .active, threshold: 20, battery: Battery(onBattery: true, percent: 28))),
            ("settings-cutoff", Snapshot(mode: .active, threshold: 35, battery: Battery(onBattery: true, percent: 32))),
            ("settings-stopped", Snapshot(mode: .normal, threshold: 35, battery: Battery(onBattery: true, percent: 28),
                                          message: "Сработала защита батареи.")),
            ("settings-drag-ended", Snapshot(mode: .active, minutes: 15, endsAt: .now.addingTimeInterval(3),
                                             threshold: 25, battery: Battery(onBattery: true, percent: 33))),
            ("settings-peer", Snapshot(mode: .otherClient, threshold: 25, battery: mobile)),
            ("settings-recovery", Snapshot(mode: .recovering, battery: ac)),
            ("settings-recovery-cutoff", recoveringCutoff),
            ("recovering-cutoff", recoveringCutoff),
            ("long", Snapshot(mode: .normal, battery: ac, error: "Не удалось восстановить сон. Voyager One повторит попытку. macOS не подтвердила изменение режима сна. Повторите попытку позже.")),
            ("unknown-power", Snapshot(mode: .normal, battery: Battery(onBattery: nil, percent: 33))),
            ("settings-external", Snapshot(mode: .external, battery: ac)),
            ("settings-interrupted", Snapshot(mode: .external, battery: ac, message: "Предыдущий сеанс прерван.")),
            ("settings-interrupted-first", Snapshot(mode: .external, battery: ac, message: "Предыдущий сеанс прерван.")),
            ("settings-interrupted-update", Snapshot(mode: .external, battery: ac, message: "Предыдущий сеанс прерван.")),
            ("settings-interrupted-unreachable", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 18),
                                                         message: "Предыдущий сеанс прерван.", error: "Нет связи со службой.")),
            ("settings-sleep-unknown", Snapshot(battery: mobile, error: "Не удалось прочитать настройки питания.")),
            ("interrupted-unreachable", Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 18),
                                                message: "Предыдущий сеанс прерван.", error: "Нет связи со службой.")),
            ("settings-first", Snapshot(mode: .normal, battery: ac)),
            ("settings-update", Snapshot(mode: .normal, battery: ac)),
            ("settings-normal", Snapshot(mode: .normal, battery: mobile))
        ]
        for language in InterfaceLanguage.allCases {
            L10n.language = language
            checkTimerShortcuts()
            try captureScenarios(scenarios, ac: ac)
        }
    }

    static func captureScenarios(_ scenarios: [(String, Snapshot)], ac: Battery) throws {
        for (name, snapshot) in scenarios {
            for dark in [true, false] {
                try autoreleasepool {
                    let installation: Installation = name.hasSuffix("other-user") ? .otherUser :
                        name.hasSuffix("unreachable") ? .unreachable :
                        ["settings-update", "settings-interrupted-update", "update", "interrupted-update"].contains(name) ? .needsUpdate :
                        (["settings-first", "settings-interrupted-first", "interrupted-first", "working", "first-use", "first-use-low"].contains(name) ? .missing : .ready)
                    let activity: SessionActivity?
                    switch name {
                    case "open-lid-pending": activity = .request(.changeLidBehavior(.keepAwake))
                    case "external-moving": activity = .request(.begin(minutes: 0, threshold: 20, takeOver: true))
                    case "interrupted-releasing": activity = .request(.allowExternalSleep)
                    case "starting", "settings-starting", "switching":
                        activity = .request(.begin(minutes: 30, threshold: 20, takeOver: false))
                    case "working": activity = .install
                    case "verify-service", "settings-verify-service": activity = .verifyService
                    case "threshold-pending", "settings-threshold-pending": activity = .request(.threshold(15))
                    case "stopping", "quitting", "settings-quitting": activity = .request(.stop)
                    default: activity = nil
                    }
                    let setup: VoyagerModel.SetupResult? = name.hasSuffix("updated-unreachable") ? .updated :
                        name.hasSuffix("installed-unreachable") || activity == .verifyService ? .installed : nil
                    let model = VoyagerModel(preview: snapshot, working: activity != nil,
                                             installation: installation, retryState: name.hasPrefix("retry-") ? .failed(.now) : .idle,
                                             activity: activity, setupAwaitingReply: setup)
                    if name == "open-lid-ready" || name == "open-lid-external" {
                        model.chooseLidBehavior(.allowSleep, from: model.menuContext)
                    }
                    if name.hasSuffix("session-disconnected") || name.hasSuffix("session-reconnected") {
                        model.receive(Snapshot(mode: .normal, battery: ac, error: "Нет связи со службой."),
                                      installation: .unreachable)
                        if name.hasSuffix("session-reconnected") {
                            model.receive(Snapshot(mode: .normal, battery: ac), installation: .ready)
                        }
                    }
                    if name.hasPrefix("repeat-") {
                        model.receive(Snapshot(mode: .normal, battery: snapshot.battery,
                                               message: Snapshot.AutomaticStop.timer.rawValue), installation: .ready)
                    }
                    if name == "settings-drag-ended" {
                        model.receive(snapshot, installation: .ready, for: .threshold(25))
                        model.editThreshold(true)
                        model.threshold = 45
                        model.receive(Snapshot(mode: .normal, battery: snapshot.battery,
                                               message: Snapshot.AutomaticStop.timer.rawValue), installation: .ready)
                        model.editThreshold(false)
                        precondition(model.threshold == 25 && model.canStart)
                    }
                    if name == "settings-minimum-threshold" { model.chooseThreshold(Voyager.levels.lowerBound) }
                    if name == "settings-maximum-threshold" { model.chooseThreshold(Voyager.levels.upperBound) }
                    if name.hasSuffix("threshold-pending") {
                        model.threshold = 15
                        precondition(model.changingThreshold && model.sessionActivity == nil && !model.canEditThreshold)
                        precondition(!model.serviceDetail.contains(L10n.language == .english ? "Changing the threshold" : "Меняем порог"))
                        precondition(model.sessionThreshold == 20 && model.protectionHint.warning &&
                                     model.protectionHint.text.contains("20%"))
                    }
                    if name.hasSuffix("quitting") { precondition(model.shouldQuit() == .terminateLater) }
                    if name.hasPrefix("settings-countdown") {
                        model.menuBarDisplay = .countdown
                        model.menuBarClock.text = model.presentation.menuCountdown(at: .now) ?? ""
                    }
                    if name.hasPrefix("settings-hidden") { model.menuBarDisplay = .hidden }
                    if name.hasSuffix("-no-dock") { model.showInDock = false }
                    if name == "contrast" || name == "external-contrast" || name == "repeat-contrast" {
                        // NSAppearance alone doesn't set SwiftUI's contrast in an offscreen window.
                        let palette = Palette(dark ? .dark : .light, .increased)
                        try capture(Dashboard(model: model, colors: palette, settings: {})
                            .frame(width: MainWindow.size.width, height: MainWindow.size.height)
                            .dynamicTypeSize(.accessibility5), named: name, dark: dark)
                        try capture(Dashboard(model: model, colors: palette, settings: {}, openWindow: {})
                            .frame(width: MenuPanel.width).fixedSize(horizontal: false, vertical: true)
                            .dynamicTypeSize(.accessibility5), named: name + "-menu", dark: dark)
                    } else if name == "settings-contrast" {
                        try capture(SettingsView(model: model, openWindow: {}).dynamicTypeSize(.accessibility5), named: name, dark: dark)
                    } else if name.hasPrefix("settings") {
                        try capture(SettingsView(model: model, openWindow: {}), named: name, dark: dark)
                    } else {
                        try capture(MainWindow(model: model, settings: {}), named: name, dark: dark)
                        try capture(MenuPanel(model: model) { _ in }, named: name + "-menu", dark: dark)
                    }
                }
            }
        }
    }
}
