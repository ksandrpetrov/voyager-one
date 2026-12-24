import AppKit
import Combine
import SwiftUI

// Exercise both navigation modes without changing the Mac's preferences.
private final class PreviewApplication: NSApplication {
    var keyboardNavigation: Bool?
    override var isFullKeyboardAccessEnabled: Bool {
        keyboardNavigation ?? super.isFullKeyboardAccessEnabled
    }
}

private final class PreviewWindow: SessionWindow {
    override var backingScaleFactor: CGFloat { 2 }
    override var isKeyWindow: Bool { true }
}

/// Compile separately using Tools/preview.sh. No model.start, authorization, preferences or real power state.
@main @MainActor
enum Preview {
    static let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

    static func findPicker(_ view: NSView, segments: Int) -> NSSegmentedControl? {
        if let picker = view as? NSSegmentedControl, picker.segmentCount == segments { return picker }
        return view.subviews.lazy.compactMap { findPicker($0, segments: segments) }.first
    }

    // A checkmark and its empty counterpart share a footprint. Check what
    // actually draws, including the absence of ink on every unselected item.
    static func checkSelectionMark(_ picker: NSSegmentedControl, at index: Int, selected: Bool) {
        guard let mark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil),
              let image = picker.image(forSegment: index), let data = image.tiffRepresentation else {
            preconditionFailure("Missing image for segment \(index)")
        }
        precondition(image.size == mark.size && image.alignmentRect == mark.alignmentRect)
        precondition(picker.isSelected(forSegment: index) == selected)
        if selected {
            precondition(data == mark.tiffRepresentation)
        } else {
            guard let pixels = NSBitmapImageRep(data: data) else { preconditionFailure("No bitmap") }
            for y in 0..<pixels.pixelsHigh {
                for x in 0..<pixels.pixelsWide {
                    precondition(pixels.colorAt(x: x, y: y)?.alphaComponent == 0)
                }
            }
        }
    }

    static func checkLidPicker(in view: NSView, selected: LidBehavior, enabled: Bool) {
        guard let picker = findPicker(view, segments: 2) else { preconditionFailure("Missing lid control") }
        precondition(picker.isEnabled == enabled && picker.canBecomeKeyView == enabled)
        precondition(picker.segmentCount == 2 && picker.frame.height >= 28)
        precondition(picker.frame.width == view.bounds.width - 48, "Lid picker must align with the timer row")
        precondition(picker.segmentDistribution == .fillEqually)
        precondition(picker.accessibilityLabel() == tr("lid.when"))
        for (index, option) in [LidBehavior.allowSleep, .keepAwake].enumerated() {
            precondition(picker.label(forSegment: index) == option.title)
            precondition(picker.toolTip(forSegment: index) == option.help)
            precondition(picker.isSelected(forSegment: index) == (option == selected))
            checkSelectionMark(picker, at: index, selected: option == selected)
        }
    }

    static func thresholdButton(in view: NSView) -> SessionPopUpButton? {
        if let button = view as? SessionPopUpButton, !(button is PanelLidPicker.Button) { return button }
        return view.subviews.lazy.compactMap { thresholdButton(in: $0) }.first
    }

    static func checkThresholdMenu(in view: NSView, enabled: Bool?, confirmed: Int? = nil,
                                   warning: String? = nil) {
        guard let enabled else {
            precondition(thresholdButton(in: view) == nil, "Do not show another user's or an unknown threshold")
            return
        }
        guard let button = thresholdButton(in: view) else { preconditionFailure("Missing battery menu") }
        precondition(button.isEnabled == enabled, "Battery menu availability must match the session on first display")
        precondition(!button.pullsDown && button.frame.height >= 28,
                     "Use a native pop-up with a full-height target, even in the status panel")
        if let warning {
            precondition(button.toolTip?.contains(warning) == true,
                         "Show the current battery warning on the threshold control")
        }
        let headers = button.itemArray.filter(\.isSectionHeader)
        precondition(headers.count <= 1 && headers.allSatisfy {
            !$0.isEnabled && $0.action == nil && !$0.title.isEmpty && !$0.isHidden
        }, "A warning can only appear as a noninteractive section title")
        let choices = button.itemArray.filter { !$0.isSectionHeader }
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
        if name.hasSuffix("-menu"),
           ["low", "first-use-low", "minimum-charge", "open-lid-low", "open-lid-timer-warning",
            "timer-long", "near-limit", "plugged-session"].contains(scenario) {
            guard let lid = panelLid(in: hosting) else { preconditionFailure("Missing lid choice in " + name) }
            let area = lid.convert(lid.bounds, to: hosting)
            precondition(lid.isEnabled && lid.canBecomeKeyView && !lid.isHiddenOrHasHiddenAncestor)
            precondition(area.minY >= 162 && area.maxY <= 185 && area.height >= 20)
            precondition(hosting.bounds.contains(area))
            // AppKit's alignment insets are outside the interactive part of a pop-up button.
            let row = hosting.convert(lid.alignmentRect(forFrame: lid.frame), from: lid.superview)
            precondition(row.width >= hosting.bounds.width - 32)
            for x in [row.minX + 0.5, row.midX, row.maxX - 0.5] {
                let point = NSPoint(x: x, y: row.midY)
                let hit = hosting.hitTest(hosting.convert(point, to: hosting.superview))
                precondition(hit === lid, "Lid row missed \(point) in " + name + " with \(String(describing: hit))")
            }
            precondition(hosting.bounds.height == 426, "Power warnings must not move the commands in " + name)
        }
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
            if name == "settings-normal" || name.hasPrefix("settings-countdown") || name.hasPrefix("settings-hidden") {
                guard let picker = findPicker(hosting, segments: 3) else { preconditionFailure("Missing menu bar control") }
                let frame = picker.convert(picker.bounds, to: hosting)
                precondition(frame.maxX <= bounds.maxX - 20 && frame.height >= 28,
                             "\(name) moved the settings form: \(frame)")
                let index = name.hasPrefix("settings-hidden") ? 2 : name.hasPrefix("settings-countdown") ? 1 : 0
                precondition(picker.selectedSegment == index)
                for segment in 0..<3 {
                    checkSelectionMark(picker, at: segment, selected: segment == index)
                    precondition(picker.toolTip(forSegment: segment)?.isEmpty == false)
                }
            }
        } else if name.hasSuffix("-menu") {
            precondition(bounds.width == 350)
            // Do not move Quit into the previous position of Open Window on a status change.
            precondition(bounds.height >= 426, "\(name) moved the panel commands up")
            switch scenario {
            case "loading", "normal", "first-use", "timer", "unknown", "other", "recovering", "unreachable",
                 "timer-unverified", "timer-failed-readings", "timer-unverified-unplug", "timer-elapsed-error",
                 "manual-unverified", "manual-unverified-low", "timer-missing-source", "timer-missing-charge",
                 "timer-midway", "timer-long", "timer-short", "repeat-short", "repeat-long", "repeat-contrast",
                 "stopping", "stopping-unverified", "quitting":
                precondition(bounds.height == 426, "\(name) displaced the standard command rows")
            default: break
            }
        } else {
            precondition(bounds.size == MainWindow.size)
            switch name {
            case "normal", "timer", "first-use", "contrast":
                checkLidPicker(in: hosting, selected: .keepAwake, enabled: true)
            case "open-lid-ready", "open-lid-timer", "open-lid-low":
                checkLidPicker(in: hosting, selected: .allowSleep, enabled: true)
            case "open-lid-pending":
                checkLidPicker(in: hosting, selected: .allowSleep, enabled: false)
            case "loading", "timer-failed-readings", "switching", "stopping", "stopping-unverified", "quitting":
                checkLidPicker(in: hosting, selected: .keepAwake, enabled: false)
            default: break
            }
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
        precondition(model.settingsServiceNote.kind == .session && model.settingsServiceNote.text.contains("закрытой крышкой"))
        precondition(!model.canConfigure && model.removalHelp.contains("завершите сеанс"))
        var openOnly = timer
        openOnly.lidBehavior = .allowSleep
        model.receive(openOnly, installation: .ready)
        precondition(model.settingsServiceNote.kind == .session && model.settingsServiceNote.text.contains("может уснуть"))
        let fallback = "Управление сном"
        var unverified = timer
        unverified.error = "Не удалось прочитать настройки питания."
        model.receive(unverified, installation: .ready)
        precondition(model.settingsSleepTitle == fallback)
        precondition(model.settingsServiceNote.kind != .session)
        model.receive(idle, installation: .otherUser)
        precondition(model.settingsSleepTitle == fallback)
        for mode in [Mode.otherClient, .external, .unknown, .recovering] {
            model.receive(Snapshot(mode: mode, battery: battery), installation: .ready)
            precondition(model.settingsSleepTitle == fallback)
        }
        let failure = "Не удалось прочитать настройки питания."
        model.receive(Snapshot(battery: battery, error: failure), installation: .ready)
        precondition(model.settingsServiceNote.kind == .warning && model.settingsServiceNote.text == failure)
        let interrupted = Snapshot(mode: .external, battery: battery, message: "Предыдущий сеанс прерван.")
        model.receive(interrupted, installation: .ready)
        precondition(model.settingsServiceNote.kind == .warning)
        precondition(model.settingsServiceNote.text == model.recoveryLink?.message)
        model.receive(idle, installation: .ready)
        precondition(model.settingsServiceNote.kind == .ready && model.settingsServiceNote.text == Installation.ready.detail)
        model.receive(timer, installation: .ready)
        model.receive(idle, installation: .ready)
        precondition(model.settingsServiceNote.kind == .information && model.settingsServiceNote.text == model.interruptedSessionNotice)
        model.receive(timer, installation: .ready)
        model.receive(idle, installation: .ready, for: .stop)
        precondition(model.settingsServiceNote.kind == .ready)
        print("Settings reflect the confirmed session independently of menu bar visibility")
    }

    static func checkStartPowerChanges() {
        let plugged = Battery(onBattery: false, percent: 18)
        let low = Battery(onBattery: true, percent: 18)
        for legacy in [false, true] {
            let model = VoyagerModel(preview: Snapshot(mode: .normal, battery: plugged),
                                     working: false, hasLegacyService: legacy)
            let shown = model.menuContext
            precondition(model.quickCommands.durationTitle != nil)
            for battery in [low, .unknown, Battery(onBattery: true, percent: 20)] {
                model.refreshStartPower { battery }
                precondition(model.quickCommands.durationTitle == nil && model.menuContext != shown)
                precondition(!model.canToggle && model.startProblem != nil && !model.hasDialog)
                precondition(model.menuContext.toggleTarget != shown.toggleTarget)
                precondition(model.menuContext.lidTarget == shown.lidTarget)
                model.refreshStartPower { plugged }
                precondition(model.canChoose(15) && model.canToggle && model.threshold == 20)
            }

            let external = VoyagerModel(preview: Snapshot(mode: .external, battery: plugged),
                                        working: false, hasLegacyService: legacy)
            for battery in [low, .unknown, Battery(onBattery: true, percent: 20)] {
                external.refreshStartPower { battery }
                precondition(external.quickCommands.externalActions == [.release])
                external.takeOver()
                precondition(!external.hasDialog && external.state.mode == .external)
                external.refreshStartPower { plugged }
                precondition(external.quickCommands.externalActions == [.release, .transfer])
            }
        }
        for mode in [Mode.normal, .external] {
            var reading = low
            let model = VoyagerModel(preview: Snapshot(mode: mode, battery: plugged),
                                     working: false, startPowerSource: { reading })
            for battery in [low, plugged, .unknown, plugged] {
                reading = battery
                model.refreshForInteraction()
                let allowed = battery == plugged
                precondition(model.state.battery == battery && model.state.mode == mode)
                precondition(model.canStart == allowed && !model.working && !model.hasDialog)
                precondition(model.canToggle == (mode == .normal && allowed))
                precondition(model.quickCommands.externalActions.contains(.transfer) == (mode == .external && allowed))
            }
        }
        // A start or transfer must recheck the battery before authorization.
        for mode in [Mode.normal, .external] {
            for legacy in [false, true] {
                var reading = plugged
                let model = VoyagerModel(preview: Snapshot(mode: mode, battery: plugged),
                                         working: false, hasLegacyService: legacy, startPowerSource: { reading })
                if mode == .normal {
                    reading = Battery(onBattery: true, percent: 14)
                    model.choose(15)
                } else {
                    model.takeOver()
                    guard let prompt = model.confirmation else { preconditionFailure("Missing transfer confirmation") }
                    model.receive(Snapshot(mode: mode, battery: low), installation: .ready)
                    reading = Battery(onBattery: true, percent: 14)
                    model.confirmation = nil
                    model.confirm(prompt)
                }
                precondition(model.state.battery == reading && !model.working && model.state.mode == mode)
                precondition(model.alertMessage?.detail == reading.startProblem(at: 20).map(L10n.diagnostic))
            }
        }
        print("Start confirmations use the latest battery reading before requesting authorization")
        let running = Snapshot(mode: .active, minutes: 15, endsAt: .now.addingTimeInterval(900),
                               threshold: 20, battery: plugged)
        let active = VoyagerModel(preview: running, working: false,
                                  startPowerSource: { preconditionFailure("An active session uses service readings") })
        active.refreshForInteraction()
        active.refreshStartPower { preconditionFailure("An active session uses service readings") }
        precondition(active.quickCommands.canStop && active.state.endsAt == running.endsAt)
        print("Menu commands follow current power before launch and retain the active service reading")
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
        // Repeated input or a second window must not queue more error sheets.
        model.menuBarDisplay = .hidden
        model.showInDock = true
        precondition(!model.canChangeVisibility && requests == [false, true])
        model.alertMessage = nil
        model.confirmation = .remove(mode: .normal)
        model.showInDock = true
        precondition(!model.canChangeVisibility && model.alertMessage == nil && requests == [false, true])
        model.confirmation = nil
        precondition(model.canChangeVisibility)
        model.applyDockVisibility = { _ in true }
        model.menuBarDisplay = .hidden
        precondition(model.showInDock && model.menuBarDisplay == .hidden)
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
        precondition(model.completionHeader?.title == "30 min timer ended")
        model.language = .russian
        precondition(model.repeatMinutes == 30 && model.notice?.event == "Таймер завершён.")
        precondition(VoyagerModel(defaults: defaults).language == .russian)
        model.language = .system
        model.refreshLanguage(preferredLanguages: ["en-US"])
        precondition(model.resolvedLanguage == .english && model.repeatMinutes == 30)
        precondition(Installation.ready.label == "Runs without a service")
        precondition(Installation.ready.detail.contains("password"))
        precondition(VoyagerModel(defaults: defaults).language == .system)
        print("Language selection, persistence, system changes and uninterrupted session verified")
    }

    static func panelLid(in view: NSView) -> PanelLidPicker.Button? {
        if let button = view as? PanelLidPicker.Button { return button }
        return view.subviews.lazy.compactMap(panelLid).first
    }

    /// A charge change during a timed session must not move either mouse target.
    static func checkPowerLayout() {
        for compact in [false, true] {
            var timer = Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(600),
                                 threshold: 25, battery: Battery(onBattery: true, percent: 60))
            let model = VoyagerModel(preview: timer, working: false)
            let view: NSView = compact
                ? NSHostingView(rootView: MenuPanel(model: model) { _ in })
                : NSHostingView(rootView: MainWindow(model: model, settings: {}))
            let window = PreviewWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                       styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            func sessionSwitch(_ root: NSView) -> NSSwitch? {
                if let control = root as? NSSwitch { return control }
                return root.subviews.lazy.compactMap(sessionSwitch).first
            }
            func targets() -> [NSRect] {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                window.displayIfNeeded()
                view.layoutSubtreeIfNeeded()
                guard let menu = thresholdButton(in: view), let control = sessionSwitch(view) else {
                    preconditionFailure("Missing power or session control")
                }
                return [menu.convert(menu.bounds, to: view), control.convert(control.bounds, to: view)]
            }
            let initial = targets()
            for battery in [Battery(onBattery: true, percent: 28), Battery(onBattery: false, percent: 19),
                            Battery(onBattery: true, percent: 25), Battery(onBattery: false, percent: 75)] {
                timer.battery = battery
                model.receive(timer, installation: .ready)
                precondition(targets() == initial, "Power feedback moved a control during the session")
            }
            // A live cutoff warning belongs to the first selectable step at or above the charge.
            let steps: [(Int, Int?)] = [(9, 10), (25, 25), (26, 30), (44, 45), (50, 50), (51, nil)]
            for (charge, expected) in steps {
                timer.battery = Battery(onBattery: true, percent: charge)
                model.receive(timer, installation: .ready)
                precondition(model.firstStoppingThreshold == expected && model.startPowerWarning == nil)
            }

            timer.threshold = 23
            timer.battery = Battery(onBattery: true, percent: 22)
            model.receive(timer, installation: .ready)
            precondition(model.sessionThreshold == 23 && model.firstStoppingThreshold == 25)

            // On AC a low charge permits starting, but the consequence of unplugging
            // should be visible before the click. Changing the cutoff updates it in place.
            let ac = Snapshot(mode: .normal, battery: Battery(onBattery: false, percent: 20))
            model.receive(ac, installation: .ready, for: .stop)
            model.chooseThreshold(20)
            let idle = targets()
            guard let warning = model.startPowerWarning else { preconditionFailure("Missing preflight warning") }
            precondition(model.canStart && model.firstStoppingThreshold == nil && model.protectionWarning == nil)
            precondition(model.menuProtectionWarning == warning && model.protectionHint.warning)
            precondition(model.protectionHint.text.contains(warning) && thresholdButton(in: view)?.toolTip == warning)
            model.chooseThreshold(15, from: model.presentation.thresholdMenu)
            precondition(targets() == idle && model.sessionThreshold == 15 && model.startPowerWarning == nil)
            precondition(model.menuProtectionWarning == nil && !model.protectionHint.warning)
            precondition(thresholdButton(in: view)?.toolTip == model.thresholdHelp)
            model.chooseThreshold(20)
            precondition(targets() == idle && model.startPowerWarning == warning)
            for charge in [21, nil] {
                model.receive(Snapshot(mode: .normal, battery: Battery(onBattery: false, percent: charge)),
                              installation: .ready)
                precondition(targets() == idle && model.startPowerWarning == nil)
            }
        }
        print("AC start warning and first stopping threshold verified")
        print("Stable power and session controls in the window and panel verified")
    }

    static func checkPopupKeys() {
        func blocked(_ key: String, _ code: UInt16, repeatKey: Bool, modifiers: NSEvent.ModifierFlags = []) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                         timestamp: 0, windowNumber: 0, context: nil,
                                         characters: key, charactersIgnoringModifiers: key,
                                         isARepeat: repeatKey, keyCode: code)!
            return SessionPopUpButton.isRepeatedOpeningKey(event)
        }
        for (key, code) in [(" ", UInt16(49)), ("\u{F701}", 125), ("\u{F700}", 126)] {
            let flags: NSEvent.ModifierFlags = code == 49 ? [] : [.numericPad, .function]
            precondition(!blocked(key, code, repeatKey: false, modifiers: flags))
            precondition(blocked(key, code, repeatKey: true, modifiers: flags))
            precondition(!blocked(key, code, repeatKey: true, modifiers: flags.union(.command)))
        }
        precondition(!blocked("3", 20, repeatKey: true))
        precondition(!blocked("\u{1B}", 53, repeatKey: true))
        print("Dismissed pop-ups ignore repeated opening keys and accept fresh presses")
    }

    static func checkThresholdSelection() {
        let low = Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 19))
        let model = VoyagerModel(preview: low, working: false)
        let panel = NSHostingView(rootView: MenuPanel(model: model) { _ in })
        let window = PreviewWindow(contentRect: CGRect(origin: .zero, size: panel.fittingSize),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = panel
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            window.displayIfNeeded()
        }
        settle()
        guard let button = thresholdButton(in: panel), let menu = button.menu else {
            preconditionFailure("Missing protection menu")
        }
        let levels = VoyagerModel.thresholdOptions
        let first = menu.indexOfItem(withTag: 20)
        precondition(first == 3 && menu.items[first - 1].isSectionHeader)
        precondition(menu.items[first - 1].title == model.presentation.thresholdMenu.warning(for: 20)?.step)
        for item in menu.items where !item.isSectionHeader {
            precondition(item.title == "\(item.tag)%")
            precondition(item.accessibilityLabel() == model.thresholdLabel(for: item.tag))
        }
        button.menuWillOpen(menu)
        menu.performActionForItem(at: menu.indexOfItem(withTag: 15))
        settle()
        precondition(model.sessionThreshold == 15 && button.selectedTag() == 15)
        button.menuWillOpen(menu)
        let high = Battery(onBattery: true, percent: 75)
        model.receive(Snapshot(mode: .normal, battery: high), installation: .ready)
        settle()
        precondition(menu.items.map(\.tag) == levels)
        menu.performActionForItem(at: menu.indexOfItem(withTag: 45))
        settle()
        precondition(model.sessionThreshold == 15 && button.selectedTag() == 15)
        precondition(menu.items.filter { $0.state == .on }.map(\.tag) == [15])
        let near = Battery(onBattery: true, percent: 28)
        model.receive(Snapshot(mode: .external, battery: near), installation: .ready)
        settle()
        precondition(menu.items.count == levels.count + 1 && menu.items[4].isSectionHeader)
        model.receive(Snapshot(mode: .active, threshold: 23, battery: near), installation: .ready)
        settle()
        precondition(button.selectedTag() == 23 && menu.items.filter { $0.state == .on }.map(\.tag) == [23])
        precondition(menu.items.map(\.tag) == [10, 15, 20, 23, 25, 30, 35, 40, 45, 50])
        precondition(model.adjacentThreshold(increasing: false) == 20 && model.adjacentThreshold(increasing: true) == 25)
        model.receive(Snapshot(mode: .active, threshold: 20, battery: near), installation: .ready)
        settle()
        precondition(menu.items.map(\.tag) == levels)
        precondition(menu.items.allSatisfy { $0.title == model.thresholdLabel(for: $0.tag) })
        print("Protection menu grouping, individual stop warnings and stale keyboard selection verified")
    }

    static func checkPickerNavigation() {
        let model = VoyagerModel(preview: Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 68)),
                                 working: false)
        let settings = NSHostingView(rootView: SettingsView(model: model, openWindow: {}))
        let main = NSHostingView(rootView: MainWindow(model: model, settings: {}))
        func host(_ view: NSView) -> NSWindow {
            let window = PreviewWindow(contentRect: CGRect(origin: .zero, size: view.fittingSize),
                                       styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            window.displayIfNeeded()
            return window
        }
        let panel = NSHostingView(rootView: MenuPanel(model: model) { _ in })
        let windows = [host(settings), host(main), host(panel)]
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            for window in windows { window.displayIfNeeded() }
        }
        func press(_ picker: NSSegmentedControl, right: Bool) {
            let character = right ? "\u{f703}" : "\u{f702}"
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                                         timestamp: 0, windowNumber: picker.window!.windowNumber, context: nil,
                                         characters: character, charactersIgnoringModifiers: character,
                                         isARepeat: false, keyCode: right ? 124 : 123)!
            picker.keyDown(with: event)
        }
        func arrow(_ picker: NSSegmentedControl, right: Bool, expected: Int) {
            press(picker, right: right)
            settle()
            precondition(picker.selectedSegment == expected && picker.image(forSegment: expected) != nil)
        }
        settle()
        guard let icon = findPicker(settings, segments: 3), let lid = findPicker(main, segments: 2) else {
            preconditionFailure("Missing segmented control")
        }
        let original = icon.convert(icon.bounds, to: settings)
        // Dispatch consecutive events before the hosting view has a chance to refresh.
        press(icon, right: true)
        arrow(icon, right: true, expected: 2)
        precondition(model.menuBarDisplay == .hidden && model.showInDock)
        press(icon, right: false)
        arrow(icon, right: false, expected: 0)
        precondition(model.menuBarDisplay == .icon)
        press(lid, right: false)
        arrow(lid, right: true, expected: 1)
        precondition(model.lidBehavior == .keepAwake && !model.working)
        arrow(icon, right: true, expected: 1)
        precondition(model.menuBarDisplay == .countdown && icon.convert(icon.bounds, to: settings) == original)
        arrow(icon, right: true, expected: 2)
        arrow(icon, right: true, expected: 2)
        precondition(model.menuBarDisplay == .hidden && model.showInDock)
        arrow(icon, right: false, expected: 1)
        model.showInDock = false
        model.applyDockVisibility = { _ in false }
        settle()
        arrow(icon, right: true, expected: 1)
        precondition(model.menuBarDisplay == .countdown && !model.showInDock && model.alertMessage != nil)
        precondition(!icon.isEnabled)
        model.alertMessage = nil
        settle()
        precondition(icon.isEnabled)
        arrow(lid, right: false, expected: 0)
        precondition(model.lidBehavior == .allowSleep)
        arrow(lid, right: true, expected: 1)
        precondition(model.lidBehavior == .keepAwake && !model.working)
        guard let button = panelLid(in: panel), let menu = button.menu else {
            preconditionFailure("Missing the panel lid menu")
        }
        // A command from another window must not move Space to a different action.
        for control in [icon, lid, button, thresholdButton(in: main)!, thresholdButton(in: panel)!] as [NSControl] {
            guard let window = control.window else { preconditionFailure("Missing picker window") }
            precondition(window.makeFirstResponder(control))
            settle()
            precondition(window.firstResponder === control)
            model.confirmation = .remove(mode: .normal)
            settle()
            precondition(!control.isEnabled)
            model.confirmation = nil
            settle()
            precondition(control.isEnabled && (window.firstResponder === window || window.firstResponder === control),
                         "A disabled picker redirected keyboard input to an unrelated command")
        }
        let modes: [LidBehavior] = [.allowSleep, .keepAwake]
        let area = button.convert(button.bounds, to: panel)
        precondition(button.isEnabled && button.canBecomeKeyView && area.height >= 20)
        precondition(area.minY >= 162 && area.maxY <= 185, "Keep the lid menu below the session switch")
        precondition(area.width >= panel.bounds.width - 32, "The lid choice must span the panel row")
        precondition(menu.items.map(\.title) == modes.map(\.closingAction))
        precondition(button.selectedItem?.title == LidBehavior.keepAwake.closingAction)
        precondition(button.accessibilityLabel() == PanelLidPicker.closingLabel)
        precondition(button.accessibilityValue() as? String == LidBehavior.keepAwake.closingAction)
        precondition(menu.items.map(\.toolTip) == modes.map(\.help))
        precondition(menu.items.map(\.state) == [.off, .on])
        // The panel choice must not turn on the switch or start service setup.
        button.menuWillOpen(menu)
        menu.performActionForItem(at: 0)
        settle()
        precondition(model.lidBehavior == .allowSleep && lid.selectedSegment == 0)
        precondition(button.selectedItem?.title == LidBehavior.allowSleep.closingAction)
        precondition(button.accessibilityValue() as? String == LidBehavior.allowSleep.closingAction)
        precondition(button.convert(button.bounds, to: panel) == area, "The lid row moved after selection")
        precondition(model.state.mode == .normal && !model.hasDialog && !model.working)
        precondition(menu.items.map(\.state) == [.on, .off])
        // A timer or a battery change can make the original menu obsolete.
        button.menuWillOpen(menu)
        model.chooseThreshold(30)
        settle()
        menu.performActionForItem(at: 1)
        settle()
        precondition(model.lidBehavior == .allowSleep && model.sessionThreshold == 30)
        precondition(button.selectedTag() == 0 && menu.items.map(\.state) == [.on, .off],
                     "A stale lid choice must not become the next keyboard selection")
        button.menuWillOpen(menu)
        menu.performActionForItem(at: 1)
        settle()
        precondition(model.lidBehavior == .keepAwake && lid.selectedSegment == 1)
        precondition(menu.items.map(\.state) == [.off, .on] && !model.working)
        let battery = Battery(onBattery: true, percent: 68)
        model.receive(Snapshot(mode: .active, minutes: 30, endsAt: .now.addingTimeInterval(900),
                               threshold: 30, battery: battery, lidBehavior: .keepAwake), installation: .ready)
        settle()
        guard let active = panelLid(in: panel), let activeMenu = active.menu else {
            preconditionFailure("Missing the active session’s lid menu")
        }
        active.menuWillOpen(activeMenu)
        model.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
        settle()
        activeMenu.performActionForItem(at: 0)
        settle()
        precondition(model.lidBehavior == .keepAwake && !model.working && !model.hasDialog)
        let outside = Snapshot(mode: .external, battery: Battery(onBattery: true, percent: 18))
        model.receive(outside, installation: .ready)
        settle()
        func futureMode(in view: NSView) -> PanelLidPicker.Button {
            guard let control = panelLid(in: view) else { preconditionFailure("No lid menu for new sessions") }
            let area = control.convert(control.bounds, to: view)
            precondition(control.canBecomeKeyView && area.height >= 20 && area.maxX <= view.bounds.maxX)
            precondition(control.itemTitles == modes.map(\.title), "Future sessions use the full lid options")
            return control
        }
        let windowY = futureMode(in: main).convert(NSPoint.zero, to: main).y
        for (index, view) in [panel, main].enumerated() {
            let control = futureMode(in: view)
            let menu = control.menu!
            control.menuWillOpen(menu)
            menu.performActionForItem(at: index)
            settle()
            precondition(model.lidBehavior == modes[index] && !model.working && !model.hasDialog)
            precondition(model.state.mode == .external && model.quickCommands.externalActions == [.release])
            precondition(futureMode(in: main).selectedTag() == index && futureMode(in: panel).selectedTag() == index)
            let nextY = futureMode(in: main).convert(NSPoint.zero, to: main).y
            precondition(abs(nextY - windowY) <= 1, "The lid choice must stay under the pointer")
        }
        print("Full-width lid row and stable selected titles verified")
        print("Panel and window agree on lid mode, old menu actions ignored after a change or an expired session")
        print("Keyboard selection, fixed settings width and rollback after a rejected Dock change verified")
    }

    static func checkLidChoices() {
        let suite = "VoyagerLidPreview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let battery = Battery(onBattery: false, percent: 64)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(defaults: defaults)
        model.language = .russian
        model.receive(idle, installation: .ready)
        precondition(model.lidBehavior == .keepAwake)
        let original = model.menuContext
        precondition(model.quickCommands.lid == .keepAwake)
        model.refreshStartPower { .unknown }
        precondition(!model.canStart && model.canChangeLidBehavior)
        model.chooseLidBehavior(.allowSleep, from: original)
        model.refreshStartPower { battery }
        precondition(model.quickCommands.lid == .allowSleep)
        model.chooseLidBehavior(.keepAwake, from: original)
        precondition(model.lidBehavior == .allowSleep, "An old menu cannot override a newer choice")
        precondition(model.state == idle && !model.working && !model.hasDialog)
        precondition(VoyagerModel(defaults: defaults).lidBehavior == .allowSleep)
        model.choose(30, from: original)
        precondition(!model.hasDialog, "A stale press must not start a different lid mode")
        for minutes in Voyager.presets {
            let choice = VoyagerModel(preview: idle, working: false)
            choice.chooseLidBehavior(.allowSleep, from: choice.menuContext)
            choice.choose(minutes)
            precondition(choice.activity == .request(.beginOpenLid(minutes: minutes, threshold: 20)))
            precondition(choice.confirmation == nil && !choice.canToggle)
            choice.chooseLidBehavior(.keepAwake, from: choice.menuContext)
            precondition(choice.lidBehavior == .allowSleep)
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
        precondition(model.quickCommands.lid == nil)
        model.receive(idle, installation: .ready)
        precondition(model.lidBehavior == .keepAwake)
        model.chooseLidBehavior(.allowSleep, from: model.menuContext)
        precondition(model.sessionMenuHeading.contains(LidBehavior.allowSleep.title))
        precondition(model.quickCommands.durationTitle?.contains("только с открытой крышкой") == true)
        active.lidBehavior = .allowSleep
        model.receive(active, installation: .ready)
        precondition(model.serviceDetail.contains("При закрытии крышки Mac может уснуть"))
        precondition(!model.lidBehavior.removeTimerHint.contains("отключён"))
        precondition(model.settingsSleepTitle.contains("Таймер до"))
        model.receive(Snapshot(mode: .otherClient, battery: battery, journalBusy: true), installation: .ready)
        precondition(model.sessionMenuTitle == model.presentation.headline && !model.canChange)
        precondition(!model.showsThreshold && !model.canConfigure && model.serviceDetail.contains("другой копии"))
        model.language = .english
        precondition(model.presentation.headline == "Sleep Controls Busy" && model.serviceDetail.contains("another copy"))
        precondition(LidBehavior.allowSleep.removeTimerHint.contains("close the lid"))
        model.receive(idle, installation: .ready)
        precondition(model.quickCommands.durationTitle == "Start Session with Lid Open Only")
        model.language = .russian
        print("Both lid choices persist only after confirmation and preserve ownership")
    }

    static func checkMenuTimerImage() {
        let now = Date()
        let end = now.addingTimeInterval(900)
        let timer = Snapshot(mode: .active, minutes: 15, endsAt: end, threshold: 20,
                             battery: Battery(onBattery: true, percent: 68))
        let session = SessionPresentation(state: timer)
        precondition(session.menuTimerImage(at: end) == nil)
        let partial = Battery(onBattery: true)
        for battery in [Battery(onBattery: true, percent: 22), Battery(onBattery: false, percent: 18), partial] {
            var warning = timer
            warning.battery = battery
            warning.message = battery.protectionIssue
            precondition(SessionPresentation(state: warning).menuTimerImage(at: now) == nil)
        }
        if #available(macOS 26.0, *), NSImage(systemSymbolName: "timer.circle", accessibilityDescription: nil) != nil {
            guard let full = session.menuTimerImage(at: now),
                  let half = session.menuTimerImage(at: now.addingTimeInterval(450)) else {
                preconditionFailure("Missing menu bar timer")
            }
            precondition(full.isTemplate && half.isTemplate && full.size == half.size)
            precondition(full.tiffRepresentation != half.tiffRepresentation, "The timer ring must follow the deadline")
        } else {
            precondition(session.menuTimerImage(at: now) == nil)
        }
        print("Menu timer keeps its size and yields to expiry and battery warnings")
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
            precondition(!model.showsEndTimeLabel)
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
        precondition(model.showsEndTimeLabel && model.untimedStartHint.contains("закрытой крышкой"))
        model.chooseLidBehavior(.allowSleep, from: model.menuContext)
        precondition(model.untimedStartHint.contains("сон разрешён") && model.showsEndTimeLabel)
        model.chooseLidBehavior(.keepAwake, from: model.menuContext)
        let untimed = VoyagerModel(preview: Snapshot(mode: .active, threshold: 20, battery: ac), working: false)
        precondition(untimed.showsEndTimeLabel && !untimed.canChoose(0))
        precondition(model.untimedStartHint == tr("switch.startClosed"))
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
        model.receive(Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 18)), installation: .ready)
        precondition(!model.canChooseDuration && model.sessionMenuTitle.contains("18%") && model.sessionMenuTitle.contains("20%"))
        precondition(!model.showsEndTimeLabel)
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
        model.receive(interrupted, installation: .otherUser)
        precondition(model.quickCommands.externalActions.isEmpty)
        precondition(ready.externalActions.isEmpty)
        let timer = Snapshot(mode: .active, minutes: 15, endsAt: Date().addingTimeInterval(200), threshold: 20, battery: ac)
        model.receive(timer, installation: .ready)
        precondition(model.canChooseDuration && model.sessionMenuTitle == model.presentation.timerTitle)
        precondition(!model.showsEndTimeLabel)
        let restart = model.presentation.restartPreview(for: .pointer(15), at: now)
        precondition(restart != nil && restart == model.menuTimer(for: 15, at: now)?.end)
        precondition(model.presetEnd(for: 15, at: now) == timer.endsAt?.formatted(date: .omitted, time: .shortened))
        let running = model.quickCommands
        precondition(model.canToggle && model.sessionStatusRow(compact: true) == nil &&
                     model.sessionStatusRow(compact: false) == nil)
        var reading = timer
        reading.error = "Не удалось прочитать настройки питания."
        model.receive(reading, installation: .ready)
        precondition(model.durationNotice?.error == reading.error && !model.canChooseDuration && model.canToggle)
        precondition(model.sessionStatusRow(compact: true) == .lid && model.sessionStatusRow(compact: false) == nil,
                     "A failed reading must leave room for the Stop action")
        let stopping = VoyagerModel(preview: reading, working: true, activity: .request(.stop))
        precondition(!stopping.canToggle && stopping.durationNotice?.error == reading.error)
        precondition(stopping.sessionStatusRow(compact: true) == .lid && stopping.sessionStatusRow(compact: false) == .toggle)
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
        precondition(!starting.showsRemoveTimerLabel && model.showsRemoveTimerLabel)
        let removing = VoyagerModel(preview: timer, working: true, activity: .request(.changeDuration(minutes: 0)))
        precondition(removing.showsRemoveTimerLabel && !removing.canChoose(0))
        precondition(removing.pendingPreset?.minutes == 0 && removing.presentation.selectedMinutes == 15)
        let stoppingTimer = VoyagerModel(preview: timer, working: true, activity: .request(.stop))
        precondition(!stoppingTimer.showsRemoveTimerLabel && !stopping.showsRemoveTimerLabel)
        precondition(!untimed.showsRemoveTimerLabel)
        for minutes in [0, 15, 30] {
            let change = VoyagerModel(preview: timer, working: true,
                activity: .request(.begin(minutes: minutes, threshold: 20, takeOver: false)))
            precondition(!change.canChooseDuration && !change.canToggle)
            precondition(change.sessionStatusRow(compact: true) == nil && change.sessionStatusRow(compact: false) == nil)
            precondition(change.pendingPreset?.minutes == minutes && change.presentation.selectedMinutes == 15)
            precondition(change.showsRemoveTimerLabel)
            precondition(change.presetEnd(for: 15, at: now) == timer.endsAt?.formatted(date: .omitted, time: .shortened))
            let requestedEnd = minutes == 30 ? SessionPresentation.projectedEnd(for: 30, at: now) : nil
            precondition(change.presetEnd(for: 30, at: now) == requestedEnd)
            precondition(change.presetEnd(for: 60, at: now) == nil)
            precondition(change.settingsSleepTitle == model.presentation.timerTitle)
            precondition(change.sessionMenuTitle == change.pendingPreset?.title &&
                         change.serviceDetail == change.sessionMenuTitle)
        }
        // A setting can change without altering a single time or enabling any command.
        for command in [Command.changeLidBehavior(.allowSleep), .changeLidBehavior(.keepAwake), .threshold(15)] {
            for state in [timer, Snapshot(mode: .active, threshold: 20, battery: ac)] {
                let edit = VoyagerModel(preview: state, working: true, activity: .request(command))
                let before = VoyagerModel(preview: state, working: false)
                precondition(edit.showsTimerChoices && !edit.canChooseDuration && !edit.canToggle)
                for minutes in Voyager.presets {
                    precondition(edit.presetEnd(for: minutes, at: now) == before.presetEnd(for: minutes, at: now))
                    precondition(!edit.canChoose(minutes) && edit.menuTimer(for: minutes, at: now) == nil)
                }
            }
        }
        let atDeadline = Snapshot(mode: .active, minutes: 15, endsAt: now, threshold: 20, battery: ac)
        let elapsed = VoyagerModel(preview: atDeadline, working: true, activity: .request(.changeLidBehavior(.allowSleep)))
        precondition(elapsed.awaitingTimerResult && !elapsed.showsTimerChoices)
        precondition(Voyager.presets.allSatisfy { elapsed.presetEnd(for: $0, at: now) == nil })
        var nearCutoff = timer
        nearCutoff.battery = Battery(onBattery: true, percent: 26)
        let cutoff = VoyagerModel(preview: nearCutoff, working: true, activity: .request(.threshold(30)))
        precondition(!cutoff.showsTimerChoices && cutoff.presetEnd(for: 60, at: now) == nil)
        let error = VoyagerModel(preview: reading, working: true, activity: .request(.changeLidBehavior(.allowSleep)))
        precondition(!error.showsTimerChoices && error.presetEnd(for: 60, at: now) == nil)
        let working = VoyagerModel(preview: timer, working: true, activity: .request(.stop))
        precondition(!working.canToggle && !working.canChangeLidBehavior)
        precondition(working.sessionStatusRow(compact: true) == .toggle && working.sessionStatusRow(compact: false) == .toggle)
        precondition(!working.canChooseDuration && working.sessionMenuTitle == SessionActivity.request(.stop).title)
        precondition(Voyager.presets.filter { working.presetEnd(for: $0, at: now) != nil } == [15])
        let expired = VoyagerModel(preview: Snapshot(mode: .active, minutes: 15, endsAt: now, battery: ac), working: false)
        precondition(Voyager.presets.allSatisfy { expired.presetEnd(for: $0, at: now) == nil })
        precondition(expired.awaitingTimerResult && expired.settingsSleepTitle == "Управление сном")
        model.receive(Snapshot(mode: .otherClient, battery: ac), installation: .ready)
        precondition(!model.canChooseDuration && model.sessionMenuTitle.contains("другой копии"))
        precondition(model.panelQuitTitle == "Выйти из Voyager One")
        // A queued start must not survive a change of owner or a failed power check.
        for (away, installed) in [(Mode.otherClient, Installation.ready), (.external, .ready),
                                  (.normal, .otherUser), (.unknown, .ready), (.recovering, .ready)] {
            model.receive(idle, installation: .ready)
            let shown = model.menuContext
            model.receive(Snapshot(mode: away, battery: ac), installation: installed)
            model.receive(idle, installation: .ready)
            precondition(model.menuContext != shown)
            model.choose(15, from: shown)
            precondition(!model.working && !model.hasDialog && model.canChoose(15))
        }

        // A running session still needs Stop and the battery controls when
        // macOS temporarily cannot confirm there is enough charge to change mode.
        let live = VoyagerModel(preview: timer, working: false)
        let active = live.menuContext
        precondition(live.canChooseLidFromMenu)
        for reading in [Battery.unknown, Battery(onBattery: true, percent: nil), Battery(onBattery: true, percent: 20)] {
            var current = timer
            current.battery = reading
            live.receive(current, installation: .ready)
            let choices = live.quickCommands
            precondition(choices.lid == .keepAwake && !live.canChooseLidFromMenu)
            precondition(choices.canStop && choices.threshold == 20 && choices.durationTitle == nil)
            precondition(live.menuContext != active && live.menuContext.lidTarget != active.lidTarget)
            precondition(live.canToggle && live.menuContext.toggleTarget == active.toggleTarget,
                         "A change in timer availability must not discard a pending Stop")
        }
        let blockedEdit = live.menuContext
        live.receive(timer, installation: .ready)
        precondition(live.canChooseLidFromMenu && live.menuContext.toggleTarget == blockedEdit.toggleTarget)
        live.receive(idle, installation: .ready)
        live.receive(timer, installation: .ready)
        precondition(live.menuContext.toggleTarget != active.toggleTarget,
                     "A previous Stop must not end an identical new session")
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
        for legacy in [false, true] {
            let recovery = VoyagerModel(preview: interrupted, working: false, hasLegacyService: legacy)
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
        for legacy in [false, true] {
            for minutes in Voyager.presets {
                let fresh = VoyagerModel(preview: Snapshot(mode: .normal, battery: ac), working: false,
                                         hasLegacyService: legacy)
                precondition(fresh.canChoose(minutes))
                fresh.choose(minutes)
                precondition(fresh.confirmation == nil && fresh.working)
                precondition(fresh.activity == .request(.begin(minutes: minutes, threshold: 20, takeOver: false)))
                precondition(fresh.shouldQuit() == .terminateLater)
            }
        }
        let starting = VoyagerModel(preview: Snapshot(mode: .normal, battery: ac), working: true,
            activity: .request(.begin(minutes: 30, threshold: 20, takeOver: false)))
        precondition(starting.working && !starting.canStart && !starting.canToggle && !starting.canEditThreshold)
        precondition(starting.presentation.deadline == nil && starting.presentation.selectedMinutes == nil)
        precondition(starting.serviceDetail.contains("30 мин"))
        let recovering = VoyagerModel(preview: Snapshot(mode: .recovering), working: false)
        precondition(!recovering.canConfigure)
        print("Standalone first launch, legacy upgrade, transfer, release and recovery verified")
    }

    static func checkTransitions() {
        let ac = Battery(onBattery: false, percent: 9)
        let local = Snapshot(mode: .normal, battery: ac)
        let model = VoyagerModel(preview: local, working: false, hasLegacyService: true)
        precondition(model.canToggle && model.canStart)
        for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: true, percent: 20)] {
            model.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
            model.toggle()
            model.choose(15)
            precondition(!model.canStart && !model.canToggle && model.confirmation == nil)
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
                               error: "Нет связи."), installation: .ready)
        precondition(model.notice?.text == "Нет связи. Предыдущий сеанс прерван.")
        model.receive(Snapshot(mode: .otherClient, threshold: 45, battery: ac), installation: .ready)
        precondition(!model.canToggle && model.threshold == 45)
        model.receive(local, installation: .ready)
        precondition(model.threshold == Voyager.defaultLevel)
        model.receive(Snapshot(mode: .active, battery: ac), installation: .ready)
        model.receive(Snapshot(mode: .external, battery: ac), installation: .ready)
        model.requestRelease()
        precondition(model.confirmation == .release)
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
        model.requestRemoval()
        precondition(model.confirmation == nil && !model.canToggle && !model.canConfigure)
        print("Battery checks, session ownership and interrupted session recovery verified")
    }

    static func checkChangedConfirmations() {
        let battery = Battery(onBattery: false, percent: 56)
        let idle = Snapshot(mode: .normal, battery: battery)
        let external = Snapshot(mode: .external, battery: battery)
        let checks: [(VoyagerModel.Confirmation, Snapshot, Installation)] = [
            (.release, idle, .ready), (.release, external, .otherUser),
            (.transfer(threshold: 20), idle, .ready),
            (.remove(mode: .normal), Snapshot(mode: .otherClient, battery: battery), .ready),
            (.remove(mode: .normal), idle, .ready)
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
        for legacy in [false, true] {
            for transfer in [false, true] {
                let model = VoyagerModel(preview: external, working: false, hasLegacyService: legacy)
                if transfer { model.takeOver() } else { model.requestRelease() }
                let action = model.confirmation!
                model.receive(idle, installation: .ready)
                model.receive(external, installation: .ready)
                model.confirmation = nil
                model.confirm(action)
                precondition(!model.working && model.alertMessage != nil)
            }
        }
        let removal = VoyagerModel(preview: external, working: false, hasLegacyService: true)
        removal.requestRemoval()
        let action = removal.confirmation!
        precondition(action.destructive && action.detail.contains("останется отключённым"))
        precondition(removal.serviceDetail.contains("не снимет запрет"))
        removal.receive(idle, installation: .ready)
        removal.receive(external, installation: .ready)
        removal.confirmation = nil
        removal.confirm(action)
        precondition(!removal.working && removal.alertMessage?.title.contains("не удалена") == true)
        let owner = VoyagerModel(preview: external, working: false)
        owner.requestRelease()
        let prompt = owner.confirmation!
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
        let model = VoyagerModel(preview: Snapshot(), working: false)
        model.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
        precondition(model.canStart && model.canToggle && model.alertMessage == nil)
        let interrupted = Snapshot(mode: .external, battery: battery,
                                   message: "Предыдущий сеанс прерван. Выберите «Разрешить сон», чтобы снять запрет.")
        model.receive(interrupted, installation: .ready)
        precondition(model.serviceDetail.contains("Сон отключён") && model.serviceDetail.contains("прерван"))
        precondition(model.thresholdHelp.contains("не действует"))
        precondition((model.recoveryLink != nil) == model.canChange)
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
        model.receive(Snapshot(mode: .otherClient, battery: battery), installation: .ready)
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
        print("Interrupted session and ownership controls verified")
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
            model.receive(Snapshot(mode: .recovering, battery: battery, message: "Сеанс прерван."), installation: .ready, for: command)
            precondition(model.state.mode == .recovering && !model.canStart && model.notice == nil)
            model.receive(Snapshot(mode: .normal, battery: battery, message: "Сеанс прерван."), installation: .ready)
            precondition(model.notice?.event == model.serviceDetail && model.serviceDetail.contains("Сеанс прерван"))
            model.receive(active, installation: .ready)
            precondition(model.notice == nil && !model.serviceDetail.contains("прерван"))
        }
        print("Independent warnings, interrupted sessions and delayed release verified")
    }

    static func checkAlertKeys() {
        func key(_ text: String, _ flags: NSEvent.ModifierFlags = [], repeated: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                             windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                             isARepeat: repeated, keyCode: text == "\u{1b}" ? 53 : 36)!
        }
        precondition(NSAlert.isPlainEscape(key("\u{1b}")))
        for modifier in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
            precondition(!NSAlert.isPlainEscape(key("\u{1b}", modifier)))
        }
        precondition(!NSAlert.isPlainEscape(key("\r")) && !NSAlert.isPlainEscape(key(" ")))
        print("Plain Escape kept distinct from Return, Space and shortcuts")
        for text in ["\r", "\u{3}", " ", "\u{1b}"] {
            precondition(!NSAlert.isRepeatedActionKey(key(text)))
            precondition(NSAlert.isRepeatedActionKey(key(text, repeated: true)))
        }
        for text in ["\t", "\u{f700}", "\u{f701}", "\u{f702}", "\u{f703}"] {
            precondition(!NSAlert.isRepeatedActionKey(key(text, repeated: true)))
        }
        print("Alert actions require fresh keys without blocking repeated navigation")
    }

    static func checkQuitDuringOperation() {
        let battery = Battery(onBattery: false, percent: 64)
        let scenarios: [(Mode, Installation)] = [
            (.normal, .ready), (.active, .ready), (.recovering, .ready),
            (.external, .ready), (.normal, .otherUser), (.unknown, .ready)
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
            (.unknown, .ready), (.unknown, .otherUser), (.recovering, .ready)
        ]
        for (mode, installed) in scenarios {
            let failure = Snapshot(mode: mode, battery: battery, error: "Нет данных")
            let model = VoyagerModel(preview: failure, working: false, installation: installed, retryState: .checking)
            model.receive(failure, installation: installed, completingRetry: false)
            precondition(model.retryState == .checking,
                         "A background failure must not end a newer manual check")
            let restored = VoyagerModel(preview: failure, working: false, installation: installed, retryState: .checking)
            restored.receive(Snapshot(mode: .normal, battery: battery), installation: .ready, completingRetry: false)
            precondition(restored.retryState == .idle && restored.canStart)
            model.receive(failure, installation: installed)
            guard case .failed(let date) = model.retryState else { preconditionFailure("Missing retry feedback") }
            model.receive(failure, installation: installed)
            precondition(model.retryState == .failed(date), "Polling must not overwrite the manual attempt")
            model.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
            precondition(model.retryState == .idle && model.canStart)
        }
        let failedRead = Snapshot(battery: Battery(onBattery: nil, percent: 18), error: "Ошибка чтения")
        let restoring = Snapshot(mode: .recovering, battery: battery, error: "Проверяем состояние сна.")
        let retry = VoyagerModel(preview: restoring, working: false, retryState: .checking)
        retry.receive(failedRead, installation: .ready)
        precondition(retry.retryState == .idle)
        print("A changed issue does not inherit the previous manual retry")
        print("A retry accepts an earlier success but never counts a stale failure")
        let model = VoyagerModel(preview: failedRead, working: false, retryState: .failed(.now))
        precondition(model.protectionHint.warning && model.protectionHint.text.contains("источник питания"))
        precondition(model.serviceDetail.contains("Ошибка чтения") && model.recoveryLink?.help.contains("⌘1") == true)
        retry.receive(Snapshot(mode: .normal, battery: battery), installation: .ready)
        precondition(!retry.protectionHint.warning && retry.canStart)
        print("Manual retry result, changing failures, battery advice and recovery verified")
    }

    static func checkPresetSelection() {
        let battery = Battery(onBattery: false, percent: 64)
        let idle = Snapshot(mode: .normal, battery: battery)
        let model = VoyagerModel(preview: idle, working: false, installation: .ready)
        var choices: [Int] = []
        let observer = model.presetChosen.sink { choices.append($0) }
        defer { observer.cancel() }
        model.choose(17)
        for installation in [Installation.otherUser, .ready] {
            model.receive(Snapshot(), installation: installation)
            precondition(!model.canToggle && !model.canChooseDuration)
            model.toggle()
            for minutes in Voyager.presets {
                precondition(!model.canChoose(minutes) && model.presetEnd(for: minutes, at: .now) == nil)
                model.choose(minutes)
            }
            precondition(choices.isEmpty && !model.hasDialog && !model.working)
        }
        model.receive(idle, installation: .ready)
        precondition(choices.isEmpty)
        model.choose(30)
        model.choose(15) // A request is already in flight.
        model.toggle()
        precondition(choices == [30] && model.working && !model.hasDialog)
        let fresh = VoyagerModel(preview: idle, working: false)
        fresh.toggle()
        precondition(fresh.activity == .request(.begin(minutes: 0, threshold: 20, takeOver: false)))
        print("First timer choice, untimed toggle and in-flight command protection verified")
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

        // Power can change before the next status reply, including while a button is held.
        for mode in [Mode.normal, .external] {
            for (reading, expected) in [(battery, 15), (Battery(onBattery: true, percent: 17), 15),
                                        (Battery(onBattery: false, percent: 18), 20), (.unknown, 20),
                                        (Battery(onBattery: true, percent: 23), 20),
                                        (Battery(onBattery: true, percent: 14), 20),
                                        (Battery(onBattery: true, percent: 10), 20)] {
                let fresh = VoyagerModel(preview: Snapshot(mode: mode, battery: battery), working: false,
                                         startPowerSource: { reading })
                if mode == .external {
                    fresh.applyTransferReduction(offer, from: fresh.presentation.thresholdMenu)
                } else {
                    fresh.applyThresholdReduction(offer)
                }
                precondition(fresh.state.battery == reading && fresh.threshold == expected)
                precondition(fresh.state.mode == mode && !fresh.hasDialog && !fresh.working)
                if reading.percent == 14 {
                    let next = mode == .external ? fresh.transferThresholdReduction : fresh.startThresholdReduction
                    precondition(!fresh.canStart && next?.proposed == 10)
                }
            }
        }
        print("Threshold shortcuts rechecked against local power before saving")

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
        model.chooseThreshold(20)
        model.receive(idle, installation: .ready)
        precondition(model.startThresholdReduction == offer)
        model.applyThresholdReduction(offer)
        model.applyThresholdReduction(offer)
        model.receive(idle, installation: .ready)
        precondition(model.threshold == 15 && model.canStart && model.startThresholdReduction == nil)
        precondition(model.activity == nil && model.confirmation == nil && model.state.mode == .normal)
        // A handoff is a separate, confirmed action. This shortcut only saves a preference.
        let outside = Snapshot(mode: .external, battery: battery)
        let transfer = VoyagerModel(preview: outside, working: false)
        let original = transfer.presentation.thresholdMenu
        precondition(transfer.transferThresholdReduction == offer)
        transfer.editThreshold(true)
        precondition(transfer.transferThresholdReduction == nil)
        transfer.applyTransferReduction(offer, from: original)
        transfer.editThreshold(false)
        transfer.chooseLidBehavior(.allowSleep, from: transfer.menuContext)
        precondition(transfer.transferThresholdReduction == nil)
        transfer.applyTransferReduction(offer, from: original)
        transfer.chooseLidBehavior(.keepAwake, from: transfer.menuContext)
        for reading in [Battery(onBattery: true, percent: 15), Battery(onBattery: true, percent: 10),
                        Battery(onBattery: false, percent: 18), Battery.unknown] {
            transfer.receive(Snapshot(mode: .external, battery: reading), installation: .ready)
            transfer.applyTransferReduction(offer, from: original)
            precondition(transfer.threshold == 20 && !transfer.working && !transfer.hasDialog)
        }
        transfer.receive(idle, installation: .ready)
        transfer.receive(outside, installation: .ready)
        transfer.applyTransferReduction(offer, from: original)
        precondition(transfer.threshold == 20, "Reject a shortcut from a previous sleep context")
        transfer.applyTransferReduction(offer, from: transfer.presentation.thresholdMenu)
        precondition(transfer.threshold == 15 && transfer.canStart && !transfer.hasDialog && !transfer.working)
        precondition(transfer.state.mode == .external)
        transfer.takeOver()
        precondition(transfer.confirmation == .transfer(threshold: 15))
        print("External session preference, obsolete reductions and separate handoff confirmation verified")
        print("Threshold shortcut, stale actions and slider ownership verified")
    }

    static func checkCancelledSlider() {
        let suite = "VoyagerSliderPreview." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(20, forKey: VoyagerModel.thresholdKey)
        let initialLanguage = L10n.language
        defer { L10n.language = initialLanguage }
        let model = VoyagerModel(defaults: defaults)
        let battery = Battery(onBattery: true, percent: 40)
        let idle = Snapshot(mode: .normal, battery: battery)
        model.receive(idle, installation: .ready)
        let original = model.presentation.thresholdMenu
        model.editThreshold(true)
        model.previewThreshold(45)
        model.receive(idle, installation: .ready)
        precondition(model.threshold == 45 && !model.canStart && !model.canChangeLidBehavior)
        model.cancelThresholdEdit()
        precondition(model.presentation.thresholdMenu != original)
        model.previewThreshold(50)
        model.receive(idle, installation: .ready)
        precondition(model.threshold == 20 && model.canStart && model.canChangeLidBehavior)
        model.choose(15)
        model.completePreviewRequest(.begin(minutes: 15, threshold: 20, takeOver: false))
        model.editThreshold(true)
        model.previewThreshold(30)
        model.editThreshold(false)
        model.cancelThresholdEdit()
        precondition(model.threshold == 30 && defaults.integer(forKey: VoyagerModel.thresholdKey) == 30)

        model.editThreshold(true)
        model.previewThreshold(35)
        model.receive(Snapshot(mode: .external, battery: battery), installation: .ready)
        model.previewThreshold(45)
        model.takeOver()
        precondition(model.confirmation == .transfer(threshold: 30))
        model.confirmation = nil
        model.editThreshold(false)
        model.receive(Snapshot(mode: .active, threshold: 25, battery: battery), installation: .ready)
        model.editThreshold(true)
        model.previewThreshold(45)
        model.cancelThresholdEdit()
        model.editThreshold(false)
        precondition(model.threshold == 25 && model.canToggle && !model.working)
        precondition(defaults.integer(forKey: VoyagerModel.thresholdKey) == 30)
        print("Interrupted slider tracking restores confirmed protection and permits the next gesture")
    }

    static func checkProtectionInputOwnership() {
        let battery = Battery(onBattery: true, percent: 23)
        let idle = Snapshot(mode: .normal, battery: battery)
        let running = Snapshot(mode: .active, minutes: 15, endsAt: .now.addingTimeInterval(400),
                               threshold: 20, battery: battery)
        let external = Snapshot(mode: .external, battery: battery)
        let model = VoyagerModel(preview: running, working: false)
        let menu = model.presentation.thresholdMenu
        model.receive(running, installation: .ready)
        precondition(model.presentation.thresholdMenu == menu)
        model.editThreshold(true)
        model.threshold = 30
        precondition(model.canToggle && model.sessionThreshold == 20)
        model.receive(idle, installation: .ready)
        let idleMenu = model.presentation.thresholdMenu
        model.receive(running, installation: .ready)
        model.threshold = 45
        model.editThreshold(false)
        model.chooseThreshold(25, from: menu)
        precondition(!model.working && model.threshold == 20)
        model.receive(idle, installation: .ready)
        model.chooseThreshold(25, from: idleMenu)
        precondition(model.threshold == 20 && model.canStart)
        model.chooseThreshold(15, from: model.presentation.thresholdMenu)
        precondition(model.threshold == 15)

        let setup = VoyagerModel(preview: idle, working: false, installation: .ready)
        setup.editThreshold(true)
        setup.threshold = 10
        setup.choose(60)
        precondition(!setup.canStart && !setup.hasDialog && !setup.working)
        setup.editThreshold(false)
        setup.choose(60)
        setup.completePreviewRequest(.begin(minutes: 60, threshold: 10, takeOver: false))
        let transfer = VoyagerModel(preview: idle, working: false)
        transfer.editThreshold(true)
        transfer.threshold = 40
        transfer.receive(external, installation: .ready)
        transfer.editThreshold(false)
        precondition(transfer.threshold == 20 && transfer.canStart)
        transfer.editThreshold(true)
        transfer.threshold = 15
        transfer.takeOver()
        precondition(!transfer.canStart && !transfer.hasDialog)
        transfer.editThreshold(false)
        transfer.takeOver()
        precondition(transfer.confirmation == .transfer(threshold: 15))

        for legacy in [false, true] {
            let model = VoyagerModel(preview: external, working: false, hasLegacyService: legacy)
            model.takeOver()
            guard let prompt = model.confirmation else { preconditionFailure("Missing transfer confirmation") }
            model.receive(Snapshot(mode: .otherClient, battery: battery, journalBusy: true), installation: .ready)
            model.confirmation = nil
            model.confirm(prompt)
            precondition(model.alertMessage?.title == model.presentation.headline)
            precondition(model.alertMessage?.detail == model.serviceDetail)
        }
        print("Protection edits, menu ownership and busy session confirmations verified")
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

    /// Deliver mouse-up to the actual SwiftUI button before the next layout pass.
    /// Preview requests stop at the model without touching system power settings.
    private static func checkWindowPresses() {
        final class TestWindow: SessionWindow {
            override var isKeyWindow: Bool { true }
            var escapes = 0
            override func keyDown(with event: NSEvent) {
                if NSAlert.isPlainEscape(event) { escapes += 1 }
                else { super.keyDown(with: event) }
            }
        }
        let model = VoyagerModel(preview: Snapshot(mode: .normal, battery: Battery(onBattery: false, percent: 84)),
                                 working: false, installation: .ready)
        for settings in [false, true] {
            if #unavailable(macOS 26) { if settings { continue } }
            let size = settings ? SettingsView.size : MainWindow.size
            let window = TestWindow(contentRect: NSRect(origin: .zero, size: size),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            if settings {
                window.host(SettingsView(model: model, openWindow: {}))
            } else {
                window.host(MainWindow(model: model, settings: {}), fixedSize: true)
            }
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            let point = settings ? NSPoint(x: 426, y: 95) : NSPoint(x: 245, y: 354)
            func settle() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                window.displayIfNeeded()
            }
            func mouse(_ type: NSEvent.EventType) {
                let location = window.contentView!.convert(point, to: nil)
                window.sendEvent(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
                settle()
            }
            settle()
            func checkCancellation(_ interrupt: () -> Void) {
                mouse(.leftMouseDown)
                interrupt()
                mouse(.leftMouseUp)
                precondition(!model.hasDialog && !model.working && model.threshold == 20,
                             "A cancelled press must not change the session or preferences")
            }
            checkCancellation {
                window.orderOut(nil)
                window.orderBack(nil)
            }
            checkCancellation { window.resignKey() }
            func escape(_ type: NSEvent.EventType, repeated: Bool = false) {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                 isARepeat: repeated, keyCode: 53)!)
            }
            checkCancellation { escape(.keyDown) }
            precondition(window.makeFirstResponder(window))
            escape(.keyDown, repeated: true)
            escape(.keyUp)
            precondition(window.escapes == 0, "Held Escape must not reach the parent window")
            escape(.keyDown)
            escape(.keyUp)
            precondition(window.escapes == 1, "A fresh Escape must still reach the window")
            mouse(.leftMouseDown)
            mouse(.leftMouseUp)
            if settings {
                precondition(model.threshold == 25)
            } else {
                model.completePreviewRequest(.begin(minutes: 30, threshold: 20, takeOver: false))
            }
        }
        print("Held Escape stops at one action and a fresh press reaches the parent window")
        print("Escape and window changes cancel the press in progress")
        print("Reopened windows ignore interrupted presses and accept fresh clicks")
    }

    private static func checkHeldStart(in app: PreviewApplication) {
        checkWindowPresses()
        // Keep the keyboard sequence separate. AppKit can otherwise transfer
        // focus from the previous window during the next mouse sequence.
        for compact in [false, true] {
            checkSessionInput(compact: compact, input: .pointer)
        }
        for enabled in [false, true] {
            app.keyboardNavigation = enabled
            for compact in [false, true] {
                checkSessionInput(compact: compact, input: .keyboard)
            }
        }
        app.keyboardNavigation = nil
        // NSSegmentedControl runs a nested tracking loop. Its posted mouse-up
        // can cancel a later synthetic SwiftUI press, even in a different window.
        checkSessionInput(compact: false, input: .lidPicker)
        print("Interrupted starts cancelled and fresh clicks accepted in both windows")
    }

    private enum SessionInput { case pointer, keyboard, lidPicker }

    private static func checkSessionInput(compact: Bool, input: SessionInput) {
        let power = Battery(onBattery: false, percent: 84)
        let idle = Snapshot(mode: .normal, battery: power)
        let low = Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 15))
        let model = VoyagerModel(preview: idle, working: false, hasLegacyService: true)
        var navigated = false
        let view: NSView = compact
            ? NSHostingView(rootView: MenuPanel(model: model) { _ in navigated = true })
            : NSHostingView(rootView: MainWindow(model: model) { navigated = true })
        let window = PreviewWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        // AppKit only delivers presses to an ordered window. Keep this one
        // invisible and out of the user's pointer and keyboard paths.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer {
            window.makeFirstResponder(nil)
            window.orderOut(nil)
        }
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            window.displayIfNeeded()
        }
        settle()
        let toggle = NSPoint(x: 70, y: compact ? 146 : 225)
        if input == .keyboard {
            func keyTarget(at point: NSPoint, in root: NSView) -> NSView? {
                if root.acceptsFirstResponder, root.bounds.height < 60,
                   root.convert(root.bounds, to: view).contains(point) { return root }
                return root.subviews.lazy.compactMap { keyTarget(at: point, in: $0) }.first
            }
            func timerStatus(_ minutes: Int, installation: Installation = .ready) {
                let active = Snapshot(mode: .active, minutes: minutes,
                                      endsAt: Date().addingTimeInterval(Double(minutes * 60)),
                                      threshold: 20, battery: power)
                model.receive(active, installation: installation)
                settle()
            }
            // On battery the Take Over action can be replaced by a lower cutoff.
            // AppKit must not redirect the next Space or arrow to a popup.
            let transfer = NSPoint(x: 96, y: compact ? 267 : 337)
            model.receive(Snapshot(mode: .external, battery: power), installation: .ready)
            settle()
            window.recalculateKeyViewLoop()
            guard let target = keyTarget(at: transfer, in: view), window.makeFirstResponder(target) else {
                preconditionFailure("Cannot focus Take Over")
            }
            settle()
            precondition(window.firstResponder === target && model.canStart)
            model.receive(Snapshot(mode: .external, battery: low.battery), installation: .ready)
            settle()
            precondition(!model.canStart && model.transferThresholdReduction != nil)
            precondition(window.firstResponder === window || window.firstResponder == nil,
                         "A disappearing Take Over action must clear keyboard focus")

            let expired = Snapshot(mode: .normal, battery: power, message: Snapshot.AutomaticStop.timer.rawValue)
            func sendKey(_ value: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: value, charactersIgnoringModifiers: value,
                                     isARepeat: false, keyCode: code)!)
                }
            }
            func space() {
                sendKey(" ", code: 49)
                settle()
            }

            // Exercise both delivery orders, with a fresh focus for each.
            for beforeRedraw in [false, true] {
                timerStatus(15)
                window.recalculateKeyViewLoop()
                window.makeFirstResponder(thresholdButton(in: view))
                settle()
                guard let stop = keyTarget(at: toggle, in: view), window.makeFirstResponder(stop) else {
                    preconditionFailure("Cannot focus the active switch")
                }
                settle()
                timerStatus(30)
                precondition(window.firstResponder === stop, "Updating a timer must preserve the stop key")
                model.receive(expired, installation: .ready)
                if !beforeRedraw { settle() }
                space()
                precondition(!model.hasDialog && !model.working, "Space after expiry must not start another session")
            }

            // A pending change of duration must also expire with the timer.
            timerStatus(15)
            window.recalculateKeyViewLoop()
            let duration = NSPoint(x: compact ? 145 : 236, y: compact ? 238 : 354)
            guard let edit = keyTarget(at: duration, in: view), window.makeFirstResponder(edit) else {
                preconditionFailure("Cannot focus the new duration")
            }
            settle()
            precondition(window.firstResponder === edit)
            model.receive(expired, installation: .ready)
            settle()
            space()
            precondition(!model.hasDialog && !model.working, "A pending timer edit must not start a new session")
            print("Stop and timer keys expire with the session, compact: \(compact), keyboard navigation: \(NSApp.isFullKeyboardAccessEnabled)")

            // AppKit moves the key view immediately. Deliver Space (and optionally
            // an arrow) before SwiftUI has a turn to publish the new focus.
            model.receive(idle, installation: .ready)
            settle()
            for withArrow in [false, true] {
                window.recalculateKeyViewLoop()
                let start = NSPoint(x: compact ? 90 : 160, y: compact ? 238 : 354)
                guard let fifteen = keyTarget(at: start, in: view), window.makeFirstResponder(fifteen) else {
                    preconditionFailure("Cannot focus the 15-minute preset")
                }
                settle()
                window.selectNextKeyView(nil)
                let next = NSPoint(x: compact ? 145 : 236, y: start.y)
                guard let thirty = keyTarget(at: next, in: view), window.firstResponder === thirty else {
                    preconditionFailure("Tab must reach the 30-minute preset")
                }
                if withArrow { sendKey("\u{f703}", code: 124, flags: [.numericPad, .function]) }
                space()
                model.completePreviewRequest(.begin(minutes: withArrow ? 60 : 30, threshold: 20, takeOver: false))
                settle()
            }
            print("Rapid keyboard timer selection verified, compact: \(compact)")

            let restart = compact ? NSPoint(x: 260, y: 198) : NSPoint(x: 410, y: 308)
            func focusRestart() {
                timerStatus(15, installation: .ready)
                window.recalculateKeyViewLoop()
                window.makeFirstResponder(thresholdButton(in: view))
                settle()
                guard let shortcut = keyTarget(at: restart, in: view), window.makeFirstResponder(shortcut) else {
                    preconditionFailure("Cannot focus Restart")
                }
                settle()
                precondition(window.firstResponder === shortcut)
            }

            // An interrupted session leaves a notice in place of Restart.
            focusRestart()
            model.receive(idle, installation: .ready)
            settle()
            precondition(model.repeatMinutes == nil && (window.firstResponder === window || window.firstResponder == nil),
                         "Interruption must clear Restart without selecting the unlimited preset")

            // Only a completed timer with local ownership offers Repeat.
            // Inspect the focus transition without invoking either command.
            focusRestart()
            model.receive(expired, installation: .ready)
            settle()
            let unlimited = compact ? NSPoint(x: 36, y: 238) : NSPoint(x: 70, y: 354)
            guard let first = keyTarget(at: unlimited, in: view) else { preconditionFailure("Missing unlimited preset") }
            precondition(model.repeatMinutes == 15 && window.firstResponder !== first,
                         "Restart must not hand off Space to the unlimited preset")

            // Closing a sheet restores Repeat. Space must not move to a
            // different duration while the button is absent.
            guard let repeatButton = keyTarget(at: restart, in: view), window.makeFirstResponder(repeatButton) else {
                preconditionFailure("Cannot focus Repeat")
            }
            settle()
            model.requestRemoval()
            settle()
            precondition(model.hasDialog && model.repeatMinutes == nil)
            model.confirmation = nil
            settle()
            precondition(model.repeatMinutes == 15 && window.firstResponder !== first,
                         "Cancelling a sheet must not move Repeat to the unlimited preset")

            // Losing control to another copy must not redirect Space to
            // Settings in the window or Open Voyager One in the panel.
            let busy = Snapshot(mode: .otherClient, battery: power)
            let external = Snapshot(mode: .external, battery: power)
            let unavailable = Snapshot(mode: .unknown, battery: power, error: "Unavailable")
            for (snapshot, point) in [(idle, NSPoint(x: compact ? 144 : 245, y: compact ? 240 : 354)),
                                      (external, NSPoint(x: 80, y: compact ? 186 : 255)),
                                      (unavailable, NSPoint(x: 80, y: compact ? 215 : 307))] {
                model.receive(snapshot, installation: .ready)
                settle()
                window.recalculateKeyViewLoop()
                guard let target = keyTarget(at: point, in: view), window.makeFirstResponder(target) else {
                    preconditionFailure("Missing keyboard action for \(snapshot.mode)")
                }
                settle()
                precondition(window.firstResponder === target)
                model.receive(busy, installation: .ready)
                settle()
                space()
                precondition(!navigated && !model.hasDialog && !model.working, "Space triggered an unrelated action")
            }
            return
        }
        if input == .lidPicker {
            guard let picker = findPicker(view, segments: 2) else { preconditionFailure("Missing lid control") }
            let frame = picker.convert(picker.bounds, to: nil)
            let point = NSPoint(x: frame.minX + frame.width / 4, y: frame.midY)
            func pressLid(changingThreshold: Bool) {
                // NSSegmentedControl runs its own event loop until mouse-up.
                let release = Timer(timeInterval: 0.1, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        NSApp.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!, atStart: true)
                    }
                }
                release.fireDate = Date().addingTimeInterval(0.1)
                RunLoop.main.add(release, forMode: .common)
                RunLoop.main.perform(inModes: [.eventTracking]) {
                    MainActor.assumeIsolated {
                        if changingThreshold { model.chooseThreshold(30) }
                        else { model.receive(idle, installation: .ready) }
                        window.displayIfNeeded()
                    }
                }
                window.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
                settle()
                precondition(!window.isTrackingPress, "A completed picker click must not consume the next Escape")
            }
            pressLid(changingThreshold: true)
            precondition(model.threshold == 30 && model.lidBehavior == .keepAwake,
                         "A held lid choice must not affect a different session context")
            pressLid(changingThreshold: false)
            precondition(model.lidBehavior == .allowSleep, "A status refresh must preserve a fresh lid click")
            model.chooseLidBehavior(.keepAwake, from: model.menuContext)
            model.chooseThreshold(20)
            settle()
            return
        }
        let timer = compact ? NSPoint(x: 144, y: 240) : NSPoint(x: 245, y: 354)
        // The trailing hint is part of the same switch, even before the first session.
        // The label, empty space and vertical padding all belong to the switch.
        let gap = NSPoint(x: compact ? 130 : 240, y: toggle.y)
        let edge = NSPoint(x: gap.x, y: compact ? 136 : 211)
        let hint = NSPoint(x: compact ? 220 : 385, y: toggle.y)
        var eventNumber = 0
        for point in [toggle, gap, edge, hint, timer] {
            func mouse(_ type: NSEvent.EventType) {
                eventNumber += 1
                let event = NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil),
                                               modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: eventNumber, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                window.sendEvent(event)
                settle()
            }
            mouse(.leftMouseDown)
            model.receive(low, installation: .ready)
            settle()
            model.receive(idle, installation: .ready)
            settle()
            mouse(.leftMouseUp)
            precondition(!model.hasDialog && !model.working, "A blocked start needs a fresh click after power returns")
            mouse(.leftMouseDown)
            model.chooseThreshold(30)
            settle()
            mouse(.leftMouseUp)
            precondition(!model.hasDialog && !model.working, "A new cutoff cannot reuse an old click")
            mouse(.leftMouseDown)
            model.receive(idle, installation: .ready)
            settle()
            mouse(.leftMouseUp)
            let minutes = point == timer ? 30 : 0
            let command = Command.begin(minutes: minutes, threshold: 30, takeOver: false)
            model.completePreviewRequest(command)
            model.chooseThreshold(20)
            settle()
        }
    }

    // Exercise the same Form before and after a session. SwiftUI can retain
    // keyboard handlers even when it replaces the visible button.
    static func checkSettingsInput() {
        let power = Battery(onBattery: false, percent: 84)
        let idle = Snapshot(mode: .normal, battery: power)
        let model = VoyagerModel(preview: idle, working: false, hasLegacyService: true)
        let window = PreviewWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NSHostingView(rootView: SettingsView(model: model, window: window, openWindow: {}))
        window.contentView = view
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            window.displayIfNeeded()
        }
        func key(_ text: String, _ code: UInt16, flags: NSEvent.ModifierFlags = [],
                 timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                              timestamp: timestamp, windowNumber: window.windowNumber,
                              context: nil, characters: text, charactersIgnoringModifiers: text,
                              isARepeat: false, keyCode: code)!)
            }
            // Simulated active sessions must never dispatch a real service task.
            if model.state.mode == .active {
                precondition(!model.working && model.threshold == model.sessionThreshold,
                             "A key pressed before a battery warning must not end the session")
            }
            settle()
        }
        // The helper may be installed, removed or restored by another copy while
        // Settings is open. Space belongs to the command the user focused.
        func serviceButtons(_ root: NSView) -> [NSView] {
            let frame = root.convert(root.bounds, to: view)
            if root.acceptsFirstResponder, !(root is NSButton), frame.minY > view.bounds.height - 155,
               frame.height < 40 { return [root] }
            return root.subviews.flatMap(serviceButtons)
        }
        enum ServiceInput { case space, pendingSpace, pendingClick }
        func checkServiceFocus(_ before: Installation, _ after: Installation,
                               input: ServiceInput = .space,
                               expecting expected: VoyagerModel.Confirmation? = nil) {
            let cutoff = model.threshold
            window.makeFirstResponder(nil)
            model.receive(idle, installation: before)
            settle()
            window.recalculateKeyViewLoop()
            guard let first = serviceButtons(view).min(by: {
                $0.convert($0.bounds, to: view).minX < $1.convert($1.bounds, to: view).minX
            }), window.makeFirstResponder(first) else { preconditionFailure("Missing service action") }
            settle()
            let center = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType) {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
                settle()
            }
            if input == .pendingClick { mouse(.leftMouseDown) }
            model.receive(idle, installation: after)
            if input == .space { settle() }
            if input == .pendingClick { mouse(.leftMouseUp) } else { key(" ", 49) }
            precondition(model.confirmation == expected && model.threshold == cutoff,
                         "A service refresh must not redirect input to a different button")
            model.confirmation = nil
            settle()
        }

        settle()
        checkServiceFocus(.ready, .ready, expecting: .remove(mode: .normal))
        model.receive(Snapshot(mode: .active, threshold: 20, battery: power), installation: .ready)
        settle()
        model.receive(idle, installation: .ready)
        settle()
        window.recalculateKeyViewLoop()
        window.makeFirstResponder(nil)
        window.selectNextKeyView(nil)
        settle()
        if #available(macOS 26, *) {
            window.selectNextKeyView(nil) // From the minus button to the slider.
            settle()
        }
        // A session started elsewhere invalidates any pending drag. The
        // keyboard target must stay on the slider, not move to a step button.
        guard let slider = window.firstResponder as? NSView else { preconditionFailure("Missing slider") }
        model.receive(Snapshot(mode: .active, threshold: 20, battery: power), installation: .ready)
        settle()
        precondition(window.firstResponder === slider, "Starting a session must keep slider focus")
        // A poll arrives just before the key, or while that key is still in the queue.
        let low = Snapshot(mode: .active, threshold: 20, battery: Battery(onBattery: true, percent: 25))
        model.receive(low, installation: .ready)
        key("\u{f703}", 124, flags: [.numericPad, .function])
        precondition(window.firstResponder === slider && !model.hasDialog)
        if #available(macOS 26, *) {
            model.receive(Snapshot(mode: .active, threshold: 20, battery: power), installation: .ready)
            settle()
            window.selectNextKeyView(nil)
            settle()
            let pressed = ProcessInfo.processInfo.systemUptime
            model.receive(low, installation: .ready)
            settle()
            key(" ", 49, timestamp: pressed)
            precondition(!model.hasDialog && window.makeFirstResponder(slider))
            settle()
        }
        print("Pending input cannot accept a new battery warning")
        model.receive(idle, installation: .ready)
        settle()
        precondition(window.firstResponder === slider, "Ending a session must keep slider focus")
        key("\u{f703}", 124, flags: [.numericPad, .function])
        precondition(model.threshold == 25, "Right Arrow must use the current session")
        if #available(macOS 26, *) {
            window.selectNextKeyView(nil)
            settle()
            key(" ", 49)
            key(" ", 49)
            precondition(model.threshold == 35, "Each Space press must adjust the current cutoff once")
            guard let plus = window.firstResponder as? NSView else { preconditionFailure("Lost step focus") }
            let point = plus.convert(NSPoint(x: plus.bounds.midX, y: plus.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType, at point: NSPoint = point) {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!)
                settle()
            }
            mouse(.leftMouseDown)
            model.chooseThreshold(20)
            settle()
            mouse(.leftMouseUp)
            precondition(model.threshold == 20, "A held step must not edit a new cutoff")
            mouse(.leftMouseDown)
            mouse(.leftMouseUp)
            precondition(model.threshold == 25, "A fresh click must still work")

            func dockSwitch(_ root: NSView) -> NSSwitch? {
                if let control = root as? NSSwitch { return control }
                return root.subviews.lazy.compactMap(dockSwitch).first
            }
            guard let control = dockSwitch(view) else { preconditionFailure("Missing Dock switch") }
            let center = NSPoint(x: view.bounds.midX, y: control.convert(control.bounds, to: nil).midY)
            var requests: [Bool] = []
            model.applyDockVisibility = { requests.append($0); return true }
            mouse(.leftMouseDown, at: center)
            mouse(.leftMouseUp, at: center)
            precondition(!model.showInDock && requests == [false], "The space before the Dock switch must work")
            mouse(.leftMouseDown, at: center)
            model.showInDock = true
            settle()
            mouse(.leftMouseUp, at: center)
            precondition(model.showInDock && requests == [false, true], "Ignore an obsolete Dock click")
            window.makeFirstResponder(findPicker(view, segments: 3))
            window.selectNextKeyView(nil)
            settle()
            key(" ", 49)
            key(" ", 49)
            precondition(requests == [false, true, false, true], "Space must keep focus on the Dock row")
        }
        // Legacy removal is the only service action. A change of owner
        // must retire the previous press before the new render.
        for input in [ServiceInput.space, .pendingSpace, .pendingClick] {
            checkServiceFocus(.ready, .otherUser, input: input)
            checkServiceFocus(.ready, .ready, input: input, expecting: .remove(mode: .normal))
        }
        print("Legacy removal tracks the current owner for mouse and keyboard")
        print("Keyboard and pointer edits in reused Settings verified")
    }

    static func checkInterruptedPress() {
        let battery = Battery(onBattery: false, percent: 84)
        let idle = Snapshot(mode: .normal, battery: battery)
        let setup = VoyagerModel(preview: idle, working: false)
        let ready = setup.menuContext
        setup.receive(idle, installation: .otherUser)
        let prompt = setup.menuContext
        precondition(prompt != ready)
        setup.toggle(from: ready)
        setup.choose(30, from: ready)
        precondition(!setup.hasDialog && !setup.working)
        setup.receive(idle, installation: .ready)
        setup.toggle(from: prompt)
        setup.choose(30, from: prompt)
        precondition(!setup.hasDialog && !setup.working && setup.canStart)
        print("A change of owner invalidates an earlier press")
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
        precondition(model.completionHeader?.title == "Таймер завершён")
        for symbol in ["checkmark.circle", "checkmark.shield"] {
            precondition(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
        }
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
            model.receive(waiting, installation: .otherUser)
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
            precondition(model.completionHeader?.title == "Таймер на \(SessionPresentation.duration(minutes)) завершён")
            precondition(model.completionHeader?.symbol == "checkmark.circle")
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
            precondition(model.completionHeader?.symbol == "exclamationmark.circle")
            model.receive(timer, installation: .ready)
            model.receive(done, installation: .ready, for: .stop)
            precondition(model.repeatMinutes == nil)
            model.receive(timer, installation: .ready)
            low.message = Snapshot.AutomaticStop.battery.rawValue
            model.receive(low, installation: .ready)
            precondition(model.sessionMenuHeading.contains("защита батареи") && model.repeatMinutes == nil)
            precondition(model.completionHeader?.symbol == "checkmark.shield")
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
        for mode in [Mode.external, .normal] {
            let lost = Snapshot(mode: mode, battery: battery, message: mode == .normal ? "Запрет снят вне приложения." : nil)
            model.receive(active, installation: .ready)
            model.receive(lost, installation: .ready, for: .threshold(35))
            model.receive(idle, installation: .ready)
            precondition(model.threshold == 20, "A retry that found another owner cannot save this edit")
        }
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
                func size(focused: Bool, contrast: ColorSchemeContrast,
                          restartEnd: String? = nil, compact: Bool = false) -> NSSize {
                    let shortcut = TimerShortcut(minutes: minutes, restarting: restarting,
                                                 colors: Palette(.light, contrast), focused: focused,
                                                 restartEnd: restartEnd, compact: compact, choose: {})
                    return NSHostingView(rootView: shortcut).fittingSize
                }
                let idle = size(focused: false, contrast: .standard)
                precondition(idle.height >= 28 && idle.width >= 28)
                // Keep room for the keyboard preview in the 350 pt menu panel.
                precondition(idle.width <= MenuPanel.width - 2 * 16 - 170, "Shortcut too wide: \(minutes) / \(restarting) / \(idle.width)")
                precondition(size(focused: true, contrast: .standard) == idle)
                precondition(size(focused: true, contrast: .increased) == idle)
                guard restarting else { continue }
                for end in ["23:58", tr("time.tomorrow", "0:17"), tr("time.tomorrow", "12:17 AM")] {
                    for compact in [true, false] {
                        let button = size(focused: false, contrast: .standard, restartEnd: end, compact: compact)
                        // Reserve space for the keyboard hint even when a day label is necessary.
                        precondition(button.width <= (compact ? MenuPanel.width - 2 * 16 - 104 : 290))
                        precondition(button.height == idle.height)
                        precondition(size(focused: true, contrast: .increased,
                                          restartEnd: end, compact: compact) == button)
                    }
                }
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
        let app = PreviewApplication.shared as! PreviewApplication
        app.setActivationPolicy(.prohibited)
        for name in ["Night", "Sunrise"] {
            guard let path = Bundle.main.path(forResource: name, ofType: "png"), NSImage(contentsOfFile: path) != nil
            else { fatalError("Missing \(name).png") }
        }
        checkLanguageChoices()
        checkSettingsStatus()
        checkDockVisibility()
        checkStartPowerChanges()
        checkPickerNavigation()
        checkPopupKeys()
        checkThresholdSelection()
        checkPowerLayout()
        checkMenuTimerImage()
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
        checkCancelledSlider()
        checkProtectionInputOwnership()
        checkDurationAndSliderChanges()
        checkInterruptedPress()
        checkHeldStart(in: app)
        checkSettingsInput()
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
            precondition(model.settingsServiceNote.kind == .warning && model.settingsServiceNote.text == result.sleepWarning)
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
            ("open-lid-timer-warning", Snapshot(mode: .active, minutes: 30, endsAt: .now.addingTimeInterval(1000),
                                               threshold: 25, battery: Battery(onBattery: false, percent: 18),
                                               lidBehavior: .allowSleep)),
            ("open-lid-pending", Snapshot(mode: .active, threshold: 20, battery: ac, lidBehavior: .allowSleep)),
            ("settings-open-lid", Snapshot(mode: .active, threshold: 20, battery: ac, lidBehavior: .allowSleep)),
            ("normal", Snapshot(mode: .normal, battery: mobile)),
            ("first-use", Snapshot(mode: .normal, battery: mobile)),
            ("first-use-low", Snapshot(mode: .normal, battery: Battery(onBattery: true, percent: 18))),
            ("starting", Snapshot(mode: .normal, battery: mobile)),
            ("stopping", active),
            ("stopping-unverified", failedReadings),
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
            ("session-interrupted", active),
            ("settings-session-interrupted", active),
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
            ("settings-unverified", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt, threshold: 35,
                                              battery: ac, error: "Не удалось прочитать настройки питания.")),
            ("settings-unverified-cutoff", Snapshot(mode: .active, minutes: 30, endsAt: active.endsAt,
                                                     threshold: 20, battery: low, error: failedReadings.error)),
            ("settings-unverified-unplug", Snapshot(mode: .active, minutes: 30, endsAt: active.endsAt, threshold: 20,
                                                     battery: Battery(onBattery: false, percent: 18), error: failedReadings.error)),
            ("settings-peer-unavailable", Snapshot(mode: .otherClient, battery: mobile)),
            ("busy", Snapshot(mode: .otherClient, battery: ac, journalBusy: true)),
            ("settings-busy", Snapshot(mode: .otherClient, battery: ac, journalBusy: true)),
            ("settings-open-lid-timer", Snapshot(mode: .active, minutes: 60, endsAt: active.endsAt,
                                                  threshold: 20, battery: low, lidBehavior: .allowSleep)),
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
            ("retry-recovering", recovering),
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
            ("settings-sleep-unknown", Snapshot(battery: mobile, error: "Не удалось прочитать настройки питания.")),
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
                    let installation: Installation = name.hasSuffix("other-user") ? .otherUser : .ready
                    let activity: SessionActivity?
                    switch name {
                    case "open-lid-pending": activity = .request(.changeLidBehavior(.keepAwake))
                    case "external-moving": activity = .request(.begin(minutes: 0, threshold: 20, takeOver: true))
                    case "interrupted-releasing": activity = .request(.allowExternalSleep)
                    case "starting", "settings-starting", "switching":
                        activity = .request(.begin(minutes: 30, threshold: 20, takeOver: false))
                    case "working": activity = .request(.beginOpenLid(minutes: 0, threshold: 20))
                    case "threshold-pending", "settings-threshold-pending": activity = .request(.threshold(15))
                    case "stopping", "stopping-unverified", "quitting", "settings-quitting": activity = .request(.stop)
                    default: activity = nil
                    }
                    let model = VoyagerModel(preview: snapshot, working: activity != nil,
                                             installation: installation, retryState: name.hasPrefix("retry-") ? .failed(.now) : .idle,
                                             activity: activity, hasLegacyService: name.contains("update"))
                    if name == "open-lid-ready" || name == "open-lid-external" {
                        model.chooseLidBehavior(.allowSleep, from: model.menuContext)
                    }
                    if name.hasSuffix("session-interrupted") {
                        model.receive(Snapshot(mode: .normal, battery: ac), installation: .ready)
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
