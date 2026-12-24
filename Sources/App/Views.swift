import AppKit
import SwiftUI

private struct Sky: View {
    let scene: SessionPresentation.Scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static func painting(_ name: String) -> NSImage {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return NSImage() }
        return image
    }

    private static let night = painting("Night")
    private static let sunrise = painting("Sunrise")

    private func artwork(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
    }

    var body: some View {
        GeometryReader { bounds in
            Color(red: 0.025, green: 0.05, blue: 0.115)
                .overlay(alignment: .trailing) {
                    artwork(Self.night)
                        .overlay { artwork(Self.sunrise).opacity(scene == .sunrise ? 1 : 0) }
                        .opacity(scene == .neutral ? 0.32 : 1)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: scene)
                        .frame(width: bounds.size.width, height: bounds.size.height, alignment: .trailing)
                }
                .overlay {
                    // Only cap the brightest stars under the text, fading out before the horizon.
                    EllipticalGradient(colors: [Color(red: 0.24, green: 0.29, blue: 0.39), .clear],
                                       center: UnitPoint(x: 0.23, y: 0.47),
                                       startRadiusFraction: 0.28, endRadiusFraction: 0.31)
                        .blendMode(.darken)
                }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct Panorama: View {
    let presentation: SessionPresentation
    let completionTitle: String?
    let awaitingResult: Bool
    let compact: Bool
    private let sunlight = Color(red: 1, green: 0.81, blue: 0.55)
    @Environment(\.colorSchemeContrast) private var contrast

    private func amount(_ value: Int, _ unit: String, pad: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: compact ? 2 : 3) {
            Text(pad ? String(format: "%02d", value) : String(value))
            Text(unit)
                .font(.system(size: compact ? 13 : 18, weight: .medium, design: .rounded))
                .foregroundStyle(contrast == .increased ? .white : Color(white: 0.92))
        }
    }

    private func countdown(_ clock: SessionPresentation.Countdown, until end: Date, at now: Date) -> some View {
        let hasHours = clock.hours > 0
        let hasMinutes = hasHours || clock.minutes > 0
        let size: CGFloat = hasHours ? (compact ? 27 : 39) : (compact ? 32 : 46)
        return HStack(alignment: .firstTextBaseline, spacing: compact ? 7 : 10) {
            if hasHours { amount(clock.hours, tr("unit.hour")) }
            if hasMinutes { amount(clock.minutes, tr("unit.minute"), pad: hasHours) }
            amount(clock.seconds, tr("unit.second"), pad: hasMinutes)
        }
        .font(.system(size: size, weight: .semibold, design: .rounded))
        .monospacedDigit()
        // The baseline group and track keep their space across hour and minute boundaries.
        .frame(width: compact ? 150 : 212, height: compact ? 38 : 55, alignment: .leading)
        .padding(.bottom, compact ? 8 : 12)
        .overlay(alignment: .bottom) {
            if let fraction = presentation.remainingFraction(at: now) {
                GeometryReader { track in
                    Capsule().fill(Color(red: 0.38, green: 0.42, blue: 0.50))
                        .background {
                            Capsule().fill(.black.opacity(0.65)).padding(contrast == .increased ? -1 : -0.5)
                        }
                    // Preserve a round tip when the remaining time is less than one pixel.
                    if fraction > 0 {
                        Capsule().fill(sunlight).frame(width: max(track.size.height, track.size.width * fraction))
                    }
                }
                .frame(height: contrast == .increased ? 4 : 3)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SessionPresentation.spokenRemaining(until: end, at: now))
    }

    private var sessionTitle: String {
        if let title = presentation.timerTitle ?? completionTitle ?? presentation.externalContext { return title }
        if presentation.selectedMinutes == 0 && !presentation.sessionHasError { return tr("timer.none") }
        return "Voyager One"
    }

    private func status(at now: Date) -> some View {
        let clock = presentation.timeLeft(at: now)
        let elapsed = presentation.deadline != nil && clock == nil
        return VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(spacing: 6) {
                Image(systemName: elapsed ? "clock" : presentation.statusSymbol)
                    .foregroundStyle(!elapsed && presentation.scene == .sunrise ? sunlight : .white)
                    .accessibilityHidden(true)
                Text(elapsed ? tr("status.checkSleep") : sessionTitle).monospacedDigit()
            }
            .font((compact ? Font.callout : .body).weight(.medium))
            .foregroundStyle(Color(white: 0.95))
            if let end = presentation.deadline, let clock {
                countdown(clock, until: end, at: now)
            } else {
                Text(elapsed ? tr("timer.timeUp") : presentation.headline)
                    .font(.system(size: compact ? 21 : 29, weight: .semibold))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.84)
        .foregroundStyle(.white)
        .frame(maxWidth: compact ? 162 : 246, alignment: .leading)
        .padding(.leading, compact ? 16 : 24)
        .padding(.top, compact ? 0 : 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    var body: some View {
        let now = Date()
        Sky(scene: awaitingResult ? .neutral : presentation.scene)
            .overlay(alignment: .leading) {
                if let tick = presentation.nextTick(after: now) {
                    // Start on the current second, even for a newly opened popover.
                    TimelineView(.periodic(from: tick.addingTimeInterval(-1), by: 1)) { context in
                        status(at: context.date)
                    }
                } else {
                    status(at: now)
                }
            }
            .frame(height: compact ? 128 : 190)
    }
}

/// Keep the same native menu accessible by pointer, Tab and Space.
private struct ProtectionMenu: NSViewRepresentable {
    @ObservedObject var model: VoyagerModel
    let compact: Bool

    final class ThresholdButton: NSPopUpButton, NSMenuDelegate {
        override var acceptsFirstResponder: Bool { isEnabled }
        override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
        var choices: SessionPresentation.ThresholdMenu?
        var showsWarning = false
        private var openedChoices: SessionPresentation.ThresholdMenu?
        var choose: ((Int, SessionPresentation.ThresholdMenu) -> Bool)?
        private weak var focusWindow: NSWindow?

        func menuWillOpen(_ menu: NSMenu) {
            openedChoices = choices
        }

        @objc func selectLevel(_ sender: NSMenuItem) {
            guard let shown = openedChoices ?? choices else { return }
            let hadFocus = window?.firstResponder === self
            // Clear focus before SwiftUI disables the picker. Otherwise AppKit
            // can move Space to the first timer preset while the service answers.
            if choose?(sender.tag, shown) == true, hadFocus, let window {
                focusWindow = window
                window.makeFirstResponder(nil)
            }
        }

        func restoreFocusIfNeeded() {
            guard let previous = focusWindow else { return }
            focusWindow = nil
            if isEnabled, window === previous, previous.isKeyWindow, previous.firstResponder === previous {
                previous.makeFirstResponder(self)
            }
        }
    }

    private var title: String {
        compact || model.state.mode == .external || model.state.mode == .recovering || model.state.battery.incomplete
            ? tr("threshold.short", model.sessionThreshold) : tr("threshold.protectAt", model.sessionThreshold)
    }

    func makeNSView(context: Context) -> ThresholdButton {
        let button = ThresholdButton(frame: .zero, pullsDown: false)
        button.controlSize = .large
        button.bezelStyle = .push
        button.autoenablesItems = false
        button.menu?.delegate = button
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        // Keep the compact title independent of the longer consequences in the menu.
        if let cell = button.cell as? NSPopUpButtonCell {
            cell.usesItemFromMenu = false
            cell.altersStateOfSelectedItem = false
            let label = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            label.image = NSImage(systemSymbolName: "shield", accessibilityDescription: nil)
            cell.menuItem = label
            cell.setAccessibilityLabel(tr("threshold.title"))
        }
        for value in VoyagerModel.thresholdOptions {
            let item = NSMenuItem(title: model.thresholdLabel(for: value), action: #selector(ThresholdButton.selectLevel(_:)),
                                  keyEquivalent: "")
            item.tag = value
            item.target = button
            button.menu?.addItem(item)
        }
        return button
    }

    func updateNSView(_ button: ThresholdButton, context: Context) {
        button.choose = { [model] value, shown in
            model.chooseThreshold(value, from: shown)
            return model.changingThreshold
        }
        let choices = model.presentation.thresholdMenu
        let changed = button.choices != choices
        let enabled = model.canEditThreshold && context.environment.isEnabled
        if changed || (!enabled && button.isEnabled) { button.menu?.cancelTracking() }
        button.choices = choices
        button.isEnabled = enabled
        if !model.changingThreshold { button.restoreFocusIfNeeded() }
        let value = model.sessionThreshold
        (button.cell as? NSPopUpButtonCell)?.menuItem?.title = title
        if button.selectedTag() != value { button.selectItem(withTag: value) }
        button.cell?.setAccessibilityValue(tr("threshold.percent", value) as NSString)
        let warning = model.menuProtectionWarning
        if button.showsWarning != (warning != nil) {
            button.showsWarning = warning != nil
            let symbol = button.showsWarning ? SessionPresentation.protectionSymbol : "shield"
            (button.cell as? NSPopUpButtonCell)?.menuItem?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        button.toolTip = warning ?? model.thresholdHelp
        for item in button.itemArray {
            item.isEnabled = enabled
            if changed { item.title = choices.label(for: item.tag) }
            item.state = item.tag == value ? .on : .off
        }
    }
}

private struct PowerReading: View {
    let presentation: SessionPresentation
    let colors: Palette
    var warning = false
    var showMissingCharge = false

    var body: some View {
        let detail = Text(presentation.powerSource).foregroundStyle(colors.secondary)
        HStack(spacing: 6) {
            Image(systemName: presentation.batterySymbol)
            if let value = presentation.state.battery.percent {
                let charge = Text("\(value)%").monospacedDigit().fontWeight(.semibold)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        charge
                        Text("· " + presentation.powerSource.lowercased()).foregroundStyle(colors.secondary)
                    }
                    .fixedSize()
                    // Two callout lines fit the same row as a single battery reading.
                    VStack(alignment: .leading, spacing: 0) {
                        charge
                        detail.fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }
            } else {
                Text(showMissingCharge ? presentation.powerDescription : presentation.powerSource)
                    .foregroundStyle(colors.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(warning ? colors.warning : colors.text)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(presentation.powerDescription)
        .help(presentation.powerDescription)
    }
}

/// Keep the confirmed cutoff visible on all three surfaces until the service replies.
private struct PendingThreshold: View {
    let current: Int
    let requested: Int

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("\(current)%")
            Image(systemName: "arrow.right")
            Text("\(requested)%").fontWeight(.semibold)
        }
        .font(.body.monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(tr("threshold.changingSpoken", current, requested))
    }
}

private struct PowerLine: View {
    @ObservedObject var model: VoyagerModel
    let compact: Bool
    let colors: Palette
    let settings: () -> Void

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            if model.presentation.readingSleepMode && model.state.battery == .unknown {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(tr("status.reading")).font(.callout)
                }
                .foregroundStyle(colors.secondary)
            } else {
                PowerReading(presentation: model.presentation, colors: colors,
                             warning: model.protectionWarning != nil ||
                                 (model.showsThreshold && model.state.battery.low(at: model.sessionThreshold)),
                             showMissingCharge: model.installation == .unreachable ||
                                 model.state.mode == .unknown || model.state.mode == .recovering)
                    .font(.body)
                    // Keep the reading on one line before fitting the Settings label.
                    .layoutPriority(compact ? 0 : 1)
            }
            Spacer(minLength: 0)
            if model.state.mode != .unknown && model.showsThreshold {
                // Preserve both the size and disabled state when opened mid-request.
                ProtectionMenu(model: model, compact: compact)
                    .disabled(!model.canEditThreshold)
                    .controlSize(.large).fixedSize().frame(minHeight: 30)
                    .opacity(model.changingThreshold ? 0 : 1)
                    .accessibilityHidden(model.changingThreshold)
                    .overlay {
                        if model.changingThreshold {
                            PendingThreshold(current: model.sessionThreshold, requested: model.threshold)
                        }
                    }
            }
            if !compact {
                Button(action: settings) {
                    ViewThatFits(in: .horizontal) {
                        Label(tr("action.settings"), systemImage: "gearshape").font(.body.weight(.medium)).fixedSize()
                        Text(tr("action.settings")).font(.body).fixedSize()
                        Image(systemName: "gearshape").font(.title2).frame(width: 30)
                    }
                    .frame(minHeight: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .keyboardAction(settings, tabStop: !model.presentation.readingSleepMode)
                .modifier(SettingsFocus(colors: colors, outset: 4))
                .foregroundStyle(model.suggestsServiceUpdate ? colors.accent : colors.secondary)
                .accessibilityLabel(tr("settings.title")).help(tr("settings.shortcut"))
            }
        }
    }
}

/// Keep the entire row clickable, including the space before the shortcut.
/// Keyboard equivalents are owned by the app menu, never registered twice.
private struct PanelAction: View {
    let title: String
    let icon: String
    let key: String
    let colors: Palette
    var suggested = false
    let action: () -> Void
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 18)
                Text(title)
                Spacer(minLength: 4)
                HStack(spacing: 1) {
                    Text("⌘")
                    Text(key).frame(width: 10)
                }
                .foregroundStyle(hovered ? .white : colors.secondary)
                .accessibilityHidden(true)
            }
            .font(.body)
            .foregroundStyle(hovered ? .white : suggested ? colors.accent : colors.text)
            .padding(.horizontal, 8)
            .frame(minHeight: 30)
            .background(hovered ? colors.fill : .clear, in: shape)
            .overlay {
                if focused { shape.strokeBorder(hovered ? .white : colors.accent, lineWidth: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.space, phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            action()
            return .handled
        }
        .accessibilityLabel(title)
        .help("\(title) (⌘\(key))")
        .padding(.horizontal, -8)
    }
}

struct Dashboard: View {
    @ObservedObject var model: VoyagerModel
    let colors: Palette
    let settings: () -> Void
    var openWindow: (() -> Void)?
    private var compact: Bool { openWindow != nil }
    // A compact error must never move Quit into the space occupied by Open Window.
    @State private var panelSessionHeight = MenuPanel.sessionHeight

    private var completionTitle: String? {
        model.notice?.event != nil ? model.presentation.completionTitle : nil
    }

    private func session(tight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: tight ? 6 : 14)
            SessionControls(model: model, compact: compact, tight: tight, colors: colors)
            Spacer(minLength: tight ? 8 : 14)
            // External sessions explain the available actions above their buttons.
            if completionTitle != nil, let warning = model.presentation.sleepWarning {
                StatusLine(text: warning, symbol: "exclamationmark.triangle", color: colors.warning)
                    .font(.callout)
                    .padding(.bottom, 10)
            } else if completionTitle == nil, model.state.mode != .external || model.installation == .otherUser,
                      model.durationNotice == nil, let notice = model.notice {
                VStack(alignment: .leading, spacing: 4) {
                    if let error = notice.error {
                        StatusLine(text: error, symbol: "exclamationmark.triangle", color: colors.warning)
                    }
                    if let event = notice.event {
                        let warning = model.state.held && model.state.battery.incomplete
                        StatusLine(text: event, symbol: warning ? "exclamationmark.triangle" : "info.circle",
                                   color: warning ? colors.warning : colors.secondary)
                    }
                }
                .font(.callout)
                .padding(.bottom, notice.event != nil || notice.error != nil ? 10 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(spacing: 0) {
            Panorama(presentation: model.presentation, completionTitle: completionTitle,
                     awaitingResult: model.awaitingTimerResult, compact: compact)
            VStack(spacing: 0) {
                if compact {
                    // Allow longer warnings to expand the panel. Keep that space until
                    // the next opening, even if a background poll clears the warning.
                    session(tight: false)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if height > panelSessionHeight { panelSessionHeight = height }
                        }
                        .frame(minHeight: MenuPanel.sessionHeight)
                        .frame(minHeight: panelSessionHeight, alignment: .top)
                } else {
                    ViewThatFits(in: .vertical) {
                        session(tight: false)
                        session(tight: true)
                        ScrollView { session(tight: true) }
                    }
                }
                if !compact { Divider() }
                PowerLine(model: model, compact: compact, colors: colors, settings: settings)
                    .frame(minHeight: 30)
                    .padding(.top, compact ? 0 : 10)
                    .padding(.bottom, 10)
                if let openWindow {
                    Divider()
                    VStack(spacing: 0) {
                        PanelAction(title: tr("action.openWindow"), icon: "macwindow", key: "1", colors: colors, action: openWindow)
                        PanelAction(title: tr("action.settings"), icon: "gearshape", key: ",", colors: colors,
                                    suggested: model.suggestsServiceUpdate, action: settings)
                        Divider().padding(.vertical, 4)
                        PanelAction(title: model.panelQuitTitle, icon: "power", key: "Q", colors: colors) {
                            NSApp.terminate(nil)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, compact ? 16 : 24)
        }
        .background(colors.background)
        .foregroundStyle(colors.text)
    }
}

private struct MenuBarPreview: View {
    let session: SessionPresentation
    @ObservedObject var clock: MenuBarClock

    var body: some View {
        let now = Date()
        HStack(spacing: 4) {
            Image(systemName: session.menuSymbol(at: now)).accessibilityHidden(true)
            if !clock.text.isEmpty, let end = session.deadline {
                Text(clock.text)
                    .fontWeight(.semibold)
                    .accessibilityLabel(SessionPresentation.spokenRemaining(until: end, at: now))
            }
        }
        .font(.body.monospacedDigit())
    }
}

struct ServiceSetupDetails: View {
    let setup: VoyagerModel.Confirmation.Setup
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var colors: Palette { Palette(scheme, contrast) }

    private func row(_ title: String, symbol: String, value: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).frame(width: 16).foregroundStyle(colors.secondary)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 10)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .font(.body)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let session = setup.session {
                VStack(spacing: 9) {
                    row(tr("timer.duration"), symbol: session.minutes == 0 ? "infinity" : "timer",
                        value: SessionPresentation.duration(session.minutes))
                    row(tr("power.battery"), symbol: "shield", value: tr("setup.battery", session.threshold))
                }
                .accessibilityRepresentation { Text(session.spoken) }
                Divider()
            }
            Text(setup.permissions)
            Text(setup.removal).foregroundStyle(colors.secondary)
        }
        .font(.callout)
        .frame(width: 288, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6)
    }
}

/// One Tab stop per control. Arrow keys can carry the numeric-pad flag.
struct AdjustmentKeys: ViewModifier {
    @Environment(\.layoutDirection) private var direction
    let change: (_ increasing: Bool) -> Void

    func body(content: Content) -> some View {
        content.focusable().onKeyPress(keys: [.leftArrow, .rightArrow], phases: .down) { key in
            guard key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            change((key.key == .rightArrow) == (direction == .leftToRight))
            return .handled
        }
    }
}

/// Keep keyboard focus distinct from the filled selection, even in a dark window.
struct SettingsFocus: ViewModifier {
    let colors: Palette
    var outset: CGFloat = 0
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .focusEffectDisabled()
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .inset(by: -outset)
                        .strokeBorder(colors.accent, lineWidth: colors.contrast ? 3 : 2)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct InterfaceSettings: View {
    @ObservedObject var model: VoyagerModel
    let colors: Palette
    @State private var hoveringDock = false

    private func title(_ text: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .foregroundStyle(colors.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(text)
        }
    }

    private var menuBar: some View {
        HStack(spacing: 10) {
            title(tr("icon.menuBar"), symbol: "rectangle.topthird.inset.filled")
                .fixedSize().accessibilityHidden(true)
            Picker(tr("icon.menuBar"), selection: $model.menuBarDisplay) {
                Text(tr("icon.only")).tag(VoyagerModel.MenuBarDisplay.icon)
                    .help(tr("icon.onlyHint"))
                Text(tr("icon.countdown")).tag(VoyagerModel.MenuBarDisplay.countdown)
                    .help(tr("icon.timerHint"))
                Text(tr("icon.hidden")).tag(VoyagerModel.MenuBarDisplay.hidden)
                    .help(model.showInDock ? tr("icon.dockOnlyHint") :
                            tr("icon.moveHint"))
            }
            .pickerStyle(.segmented)
            .tint(colors.fill)
            .labelsHidden()
            .modifier(AdjustmentKeys { increasing in
                if let next = model.menuBarDisplay.adjacent(increasing: increasing) {
                    model.menuBarDisplay = next
                }
            })
            .modifier(SettingsFocus(colors: colors, outset: 4))
            .frame(maxWidth: .infinity)
        }
    }

    private var dock: some View {
        // Both the switch and its label must request the same destination.
        let show = !model.showInDock
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Toggle(isOn: $model.showInDock) {
            HStack(spacing: 0) {
                title(tr("icon.showDock"), symbol: "rectangle.bottomthird.inset.filled")
                Spacer(minLength: 0)
            }
            .accessibilityHidden(true)
        }
        .toggleStyle(.switch)
        .tint(colors.fill)
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background(hoveringDock ? colors.control : .clear, in: shape)
        .contentShape(Rectangle().inset(by: -2))
        .onTapGesture { model.showInDock = show }
        .onHover { hoveringDock = $0 }
        .onDisappear { hoveringDock = false }
        .keyboardAction { model.showInDock.toggle() }
        .modifier(SettingsFocus(colors: colors))
        .accessibilityLabel(tr("icon.showDock"))
        .help(model.visibility.dockHint)
        .accessibilityHint(model.visibility.dockHint)
        .padding(.horizontal, -6)
        .padding(.vertical, -7)
    }

    var body: some View {
        Section {
            Picker(selection: $model.language) {
                ForEach(LanguagePreference.allCases, id: \.self) { choice in
                    Text(verbatim: choice.title).tag(choice)
                }
            } label: {
                title(tr("settings.language"), symbol: "globe")
            }
            .pickerStyle(.menu)
            .disabled(model.hasDialog || model.terminating)
            menuBar
            // Keep the label inside the switch. Form otherwise makes it a separate view.
            VStack { dock }
        } header: {
            HStack {
                Text(tr("settings.interface"))
                Spacer()
                if model.menuBarDisplay == .hidden {
                    Text(tr("icon.dockOnly")).font(.callout).foregroundStyle(colors.secondary)
                } else {
                    if !model.showInDock {
                        Text(tr("icon.menuOnly")).font(.callout).foregroundStyle(colors.secondary)
                    }
                    MenuBarPreview(session: model.presentation, clock: model.menuBarClock)
                        .foregroundStyle(colors.text)
                }
            }
        } footer: {
            Group {
                if model.showsCountdownExample {
                    HStack(spacing: 6) {
                        Text(tr("icon.example"))
                        HStack(spacing: 4) {
                            Image(systemName: "timer")
                            Text("07:30").monospacedDigit()
                        }
                        .fixedSize()
                    }
                    .accessibilityRepresentation {
                        Text(tr("icon.exampleSpoken"))
                    }
                } else {
                    Text(model.visibility.detail(for: model.presentation, at: .now))
                }
            }
            .font(.callout).foregroundStyle(colors.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension View {
    // A native picker and views with unchanged input (such as the power reading)
    // can keep their previous text. Refresh each surface, retaining the shared model.
    func interfaceLanguage(_ language: InterfaceLanguage) -> some View {
        id(language).environment(\.locale, language.locale)
    }
}

struct SettingsView: View {
    static let size = NSSize(width: 470, height: 580)
    @ObservedObject var model: VoyagerModel
    let openWindow: () -> Void
    // Reserve room for two lines even when a short message is showing.
    @ScaledMetric(relativeTo: .callout) private var footerHeight: CGFloat = 30

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private enum Step {
        case lower, raise

        var title: String { self == .raise ? tr("threshold.increase") : tr("threshold.decrease") }
        var symbol: String { self == .raise ? "plus" : "minus" }
    }
    @State private var hoveredStep: Step?

    // macOS wraps the slider's value labels in buttons that remain actionable
    // at both limits. Separate controls let AppKit report the disabled state.
    private func thresholdStep(_ step: Step, colors: Palette) -> some View {
        let next = model.adjacentThreshold(increasing: step == .raise)
        let choices = model.presentation.thresholdMenu
        let warning = next.flatMap { model.presentation.thresholdStepWarning(at: $0) }
        let label = next.map { step.title + tr("threshold.step", $0) } ?? step.title
        let help = warning.map { label + ". " + $0 + "." } ?? label
        let color = warning == nil ? colors.accent : colors.warning
        // A service reply can recreate the button under a stationary pointer.
        // Keep hover tracking outside its identity so the next step stays a separate choice.
        return ZStack {
            Button {
                if let next {
                    hoveredStep = nil
                    model.chooseThreshold(next, from: choices)
                }
            } label: {
                Image(systemName: step.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(next == nil ? colors.secondary : color)
                    // Give both symbols a square label. The native bezel otherwise shrinks the minus.
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel(help)
            .help(help)
            .disabled(next == nil)
            // SwiftUI can replace the action of a pressed button. Cancel that
            // press if the session or the consequences of a step change.
            .id(choices)
            // The menu has no immediate-stop warning on AC, but a step can warn about unplugging.
            .id(warning)
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredStep = step }
            else if hoveredStep == step { hoveredStep = nil }
        }
        .onDisappear { if hoveredStep == step { hoveredStep = nil } }
    }

    @ViewBuilder private func thresholdSlider(title: String) -> some View {
        let value = Binding(get: { Double(model.threshold) }, set: { model.threshold = Int($0.rounded()) })
        if #available(macOS 26, *) {
            Slider(value: value, in: 10...50, step: 5) {
                Text(title)
            } tick: { level in
                Int(level).isMultiple(of: 10) ? SliderTick("\(Int(level))%", level) : SliderTick(level)
            } onEditingChanged: { model.editThreshold($0) }
        } else {
            Slider(value: value, in: 10...50, step: 5) {
                Text(title)
            } minimumValueLabel: {
                Text("10%").accessibilityLabel(tr("threshold.decreaseStep"))
            } maximumValueLabel: {
                Text("50%").accessibilityLabel(tr("threshold.increaseStep"))
            } onEditingChanged: { model.editThreshold($0) }
        }
    }

    private func openWindowLink(_ colors: Palette) -> some View {
        let title = model.recoveryLink?.title ?? tr("action.openWindow")
        return Button(action: openWindow) {
            HStack(spacing: 6) {
                Text(title)
                Text("⌘1").foregroundStyle(colors.secondary).accessibilityHidden(true)
            }
            .font(.callout)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.link)
        .keyboardAction(openWindow)
        .padding(.horizontal, 5)
        .modifier(SettingsFocus(colors: colors, outset: 2))
        .padding(.horizontal, -5)
        .foregroundStyle(colors.accent)
        .accessibilityLabel(model.recoveryLink?.title ?? tr("action.openMain"))
        .help(model.recoveryLink?.help ?? "\(title) (⌘1)")
        .disabled(model.hasDialog || model.terminating)
        // Let the hit target extend into the existing space between groups.
        .padding(.vertical, -6)
    }

    // A proposed threshold is a preference, not the current session’s stopping point.
    private var showsLiveCutoff: Bool {
        model.protectionWarning != nil && model.state.battery.onBattery == true &&
            model.threshold == model.sessionThreshold && !model.changingThreshold
    }

    private var thresholdTitle: String {
        guard model.showsThreshold else { return tr("threshold.yours") }
        if model.state.mode == .recovering { return tr("threshold.saved") }
        if model.state.mode == .external { return tr("threshold.future") }
        if showsLiveCutoff {
            return model.state.battery.low(at: model.sessionThreshold)
                ? tr("threshold.limitReached") : tr("threshold.ends")
        }
        return model.state.mode == .otherClient ? tr("threshold.other") : tr("threshold.endAt")
    }

    private func thresholdHeading(_ colors: Palette, blocked: Bool, warning: Bool) -> some View {
        HStack {
            if model.changingThreshold {
                Text(tr("threshold.changing")).accessibilityHidden(true)
                Spacer()
                PendingThreshold(current: model.sessionThreshold, requested: model.threshold)
            } else if let step = hoveredStep, let target = model.adjacentThreshold(increasing: step == .raise) {
                let consequence = model.presentation.thresholdStepWarning(at: target)
                HStack {
                    if consequence != nil { Image(systemName: "exclamationmark.triangle") }
                    Text(consequence ?? step.title)
                    Spacer(minLength: 4)
                    Text("\(model.sessionThreshold)%")
                    Image(systemName: "arrow.right").imageScale(.small)
                    Text("\(target)%").fontWeight(.semibold)
                        .foregroundStyle(consequence == nil ? colors.accent : colors.warning)
                }
                .monospacedDigit()
                .foregroundStyle(consequence == nil ? colors.text : colors.warning)
                .accessibilityHidden(true)
            } else {
                if blocked || showsLiveCutoff {
                    Image(systemName: blocked ? "exclamationmark.triangle" : SessionPresentation.protectionSymbol)
                        .foregroundStyle(colors.warning).accessibilityHidden(true)
                }
                Text(blocked ? tr("threshold.startAbove") : thresholdTitle).accessibilityHidden(true)
                Spacer()
                Text("\(model.threshold)%").monospacedDigit().fontWeight(.semibold)
                    .foregroundStyle(showsLiveCutoff || warning ? colors.warning : colors.text)
                    .accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        let colors = Palette(scheme, contrast)
        let hint = model.protectionHint
        let choices = model.presentation.thresholdMenu
        let result = model.installation == .ready && !model.terminating ? model.presentation.completionTitle : nil
        let advice = result == nil ? hint.text : hint.advice
        // A separate service message must stay visible even if the battery is low.
        let reduction = result != nil || hint.event == nil ? model.startThresholdReduction : nil
        Form {
            Section {
                VStack(alignment: .leading, spacing: 7) {
                    thresholdHeading(colors, blocked: reduction != nil, warning: hint.warning)
                    HStack(spacing: 8) {
                        if #available(macOS 26, *) { thresholdStep(.lower, colors: colors) }
                        thresholdSlider(title: thresholdTitle)
                            .tint(colors.fill)
                            .labelsHidden()
                            .modifier(AdjustmentKeys { increasing in
                                hoveredStep = nil
                                if let next = model.adjacentThreshold(increasing: increasing) {
                                    model.chooseThreshold(next, from: choices)
                                }
                            })
                            // The native thumb ring can stay at the previous tick after an arrow key.
                            .modifier(SettingsFocus(colors: colors, outset: 4))
                            .accessibilityValue(tr("threshold.percent", model.threshold))
                            .accessibilityHint(model.canEditThreshold ? hint.text : "")
                            .help(hint.text)
                            .disabled(!model.canEditThreshold)
                        if #available(macOS 26, *) { thresholdStep(.raise, colors: colors) }
                    }
                }
            } header: {
                HStack {
                    Text(tr("threshold.protection"))
                    Spacer()
                    if model.state.battery != .unknown {
                        PowerReading(presentation: model.presentation, colors: colors,
                                     warning: model.protectionWarning != nil)
                            .font(.callout)
                    }
                }
            } footer: {
                Group {
                    if let reduction {
                        ThresholdReductionRow(reduction: reduction, colors: colors, apply: model.applyThresholdReduction)
                    } else if hint.warning {
                        StatusLine(text: advice, symbol: "exclamationmark.triangle", color: colors.warning)
                    } else {
                        Text(advice).foregroundStyle(colors.secondary)
                    }
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: footerHeight, alignment: .topLeading)
            }

            InterfaceSettings(model: model, colors: colors)

            Section {
                HStack {
                    if model.installation == .ready {
                        Image(systemName: "checkmark.circle").foregroundStyle(colors.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(model.installation.label)
                    Spacer()
                    if model.sessionActivity != nil { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    if model.installation == .unreachable, model.setupAwaitingReply != nil {
                        Button(tr("action.updatePrompt"), action: model.install)
                            .keyboardAction(model.install)
                    } else if model.installation == .missing || model.installation.offersUpdate {
                        Button(model.installation == .missing ? tr("action.installPrompt") : tr("action.updatePrompt"), action: model.install)
                            .buttonStyle(.borderedProminent).tint(colors.fill)
                            .keyboardAction(model.install)
                    }
                    if model.installation == .ready || model.installation.offersUpdate {
                        Button(tr("action.removePrompt"), role: .destructive, action: model.requestRemoval)
                            .keyboardAction(model.requestRemoval)
                    }
                }
                .frame(minHeight: 24)
                .disabled(!model.canConfigure)
            } header: {
                HStack {
                    HStack(spacing: 5) {
                        Text(model.settingsSleepTitle).monospacedDigit()
                        if let result {
                            Text("· " + result)
                                .font(.callout).foregroundStyle(colors.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel([model.settingsSleepTitle, result].compactMap { $0 }.joined(separator: ". "))
                    Spacer(minLength: 8)
                    openWindowLink(colors)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        if result != nil, model.sessionActivity == nil, let warning = model.presentation.sleepWarning {
                            StatusLine(text: warning, symbol: "exclamationmark.triangle", color: colors.warning)
                        } else {
                            Text(model.recoveryLink?.message ?? model.serviceDetail)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: footerHeight, alignment: .topLeading)
                    Divider()
                    StatusLine(text: tr("safety.ventilation"),
                               symbol: "exclamationmark.triangle", color: colors.secondary)
                }
                .font(.callout)
                .foregroundStyle(colors.secondary)
            }
        }
        .formStyle(.grouped)
        .interfaceLanguage(model.resolvedLanguage)
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

struct MainWindow: View {
    static let size = NSSize(width: 520, height: 448)
    @ObservedObject var model: VoyagerModel
    let settings: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Dashboard(model: model, colors: Palette(scheme, contrast), settings: settings)
            .frame(width: Self.size.width, height: Self.size.height)
            .interfaceLanguage(model.resolvedLanguage)
    }
}

struct MenuPanel: View {
    static let width: CGFloat = 350
    // Space occupied by the mode switch, duration choices and their insets.
    static let sessionHeight: CGFloat = 146
    @ObservedObject var model: VoyagerModel
    let presentWindow: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Dashboard(model: model, colors: Palette(scheme, contrast),
                  settings: { presentWindow(true) }, openWindow: { presentWindow(false) })
            .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
            .interfaceLanguage(model.resolvedLanguage)
    }
}
