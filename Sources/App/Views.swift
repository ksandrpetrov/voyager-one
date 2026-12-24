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
    let completion: (title: String, symbol: String)?
    let awaitingResult: Bool
    let compact: Bool
    private let sunlight = Color(red: 1, green: 0.81, blue: 0.55)
    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.colorSchemeContrast) private var contrast

    private func amount(_ digits: String, _ unit: String, size: CGFloat, secondary: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: compact ? 2 : 3) {
            Text(verbatim: digits)
                .font(.system(size: size, weight: secondary ? .medium : .semibold, design: .rounded))
            Text(unit)
                .font(.system(size: compact ? 13 : 17, weight: .medium, design: .rounded))
                .foregroundStyle(contrast == .increased ? .white : Color(white: 0.92))
        }
    }

    private func countdown(_ clock: SessionPresentation.Countdown, until end: Date, at now: Date) -> some View {
        let hasHours = clock.hours > 0
        let hasMinutes = hasHours || clock.minutes > 0
        let size: CGFloat = hasHours ? (compact ? 29 : 41) : (compact ? 33 : 47)
        // Keep the leading pair in place when seconds take over in the final minute.
        let secondarySize: CGFloat = hasHours ? (compact ? 21 : 30) : (compact ? 26 : 37)
        let seconds = hasMinutes ? secondarySize : size
        return HStack(alignment: .firstTextBaseline, spacing: compact ? 7 : 11) {
            if hasHours { amount(String(clock.hours), tr("unit.hour"), size: size) }
            if hasMinutes { amount(clock.minuteDigits, tr("unit.minute"), size: size) }
            amount(clock.secondDigits, tr("unit.second"), size: seconds, secondary: hasMinutes)
        }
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
                    // A cap as wide as the track is tall would stop shrinking almost
                    // five minutes early on a four-hour timer in the panel.
                    if fraction > 0 {
                        Capsule().fill(sunlight)
                            .frame(width: max(pixelLength, track.size.width * fraction))
                    }
                }
                .frame(height: contrast == .increased ? 4 : 3)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SessionPresentation.spokenRemaining(until: end, at: now))
    }

    private func sessionTitle(at now: Date) -> String {
        // The narrow panel already gives the duration in the Repeat action.
        if compact, completion != nil, let title = presentation.completionTitle { return title }
        if let title = presentation.timerHeading(at: now, compact: compact) { return title }
        if let title = completion?.title ?? presentation.externalContext { return title }
        if presentation.selectedMinutes == 0 && !presentation.sessionHasError { return tr("timer.none") }
        return "Voyager One"
    }

    private func status(at now: Date) -> some View {
        let clock = presentation.timeLeft(at: now)
        let elapsed = presentation.deadline != nil && clock == nil
        return VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(spacing: 6) {
                Image(systemName: elapsed ? "clock" : completion?.symbol ?? presentation.statusSymbol)
                    .foregroundStyle(!elapsed && presentation.scene == .sunrise ? sunlight : .white)
                    .accessibilityHidden(true)
                Text(elapsed ? tr("status.checkSleep") : sessionTitle(at: now)).monospacedDigit()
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

extension SessionPresentation.ThresholdMenu {
    /// A blocked start is a property of the whole range. During a live session
    /// every command that would end it must still say so, even in a scrolled menu.
    @MainActor func updateOptions(in menu: NSMenu, target: AnyObject, action: Selector) {
        if let header = menu.items.first(where: { $0.isSectionHeader }) {
            menu.removeItem(header)
        }
        if menu.items.map(\.tag) != levels {
            menu.removeAllItems()
            for level in levels {
                let item = menu.addItem(withTitle: label(for: level), action: action, keyEquivalent: "")
                item.tag = level
                item.target = target
            }
        }
        let grouped = mode == .normal || mode == .external
        for item in menu.items {
            let fullTitle = label(for: item.tag)
            item.title = grouped ? "\(item.tag)%" : fullTitle
            item.setAccessibilityLabel(fullTitle)
            item.toolTip = grouped ? warning(for: item.tag)?.step : nil
        }
        if grouped, let firstWarning, let message = warning(for: firstWarning)?.step,
           let first = menu.item(withTag: firstWarning) {
            let heading = NSMenuItem.sectionHeader(title: message)
            menu.insertItem(heading, at: menu.index(of: first))
            // The pop-up cell assigns its selection action at insertion.
            heading.action = nil
            heading.target = nil
            heading.isEnabled = false
        }
    }
}

/// Keep the same native menu accessible by pointer, Tab and Space.
private struct ProtectionMenu: NSViewRepresentable {
    @ObservedObject var model: VoyagerModel

    final class ThresholdButton: SessionPopUpButton {
        var choices: SessionPresentation.ThresholdMenu?
        var language: InterfaceLanguage?
        var showsWarning = false
    }

    private var title: String {
        let battery = model.state.battery
        let cutoff = model.sessionThreshold
        guard battery.onBattery == true, let charge = battery.percent, charge > cutoff,
              model.state.mode == .normal || model.state.mode == .active else {
            return tr("threshold.short", cutoff)
        }
        return tr("threshold.protectAt", cutoff)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: ThresholdButton, context: Context) -> CGSize? {
        // Keep the longer title's space when the power source changes under the pointer.
        let size = button.intrinsicContentSize
        return CGSize(width: max(162, size.width), height: size.height)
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
        return button
    }

    func updateNSView(_ button: ThresholdButton, context: Context) {
        let choices = model.presentation.thresholdMenu
        button.choose = { [model] value in
            model.chooseThreshold(value, from: choices)
            return model.changingThreshold
        }
        let changed = button.choices != choices || button.language != model.resolvedLanguage
        button.language = model.resolvedLanguage
        let enabled = model.canEditThreshold && context.environment.isEnabled
        if changed || (!enabled && button.isEnabled) { button.menu?.cancelTracking() }
        button.choices = choices
        if changed, let menu = button.menu {
            choices.updateOptions(in: menu, target: button, action: #selector(ThresholdButton.selectOption(_:)))
        }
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
        for item in button.itemArray where !item.isSectionHeader {
            item.isEnabled = enabled
            item.state = item.tag == value ? .on : .off
        }
    }
}

private struct PowerReading: View {
    let presentation: SessionPresentation
    let colors: Palette
    var warning = false
    var showMissingCharge = false

    // SF Symbols offers battery levels in quarters. Clip the filled symbol
    // to the live reading, preserving the system outline and its optical size.
    @ViewBuilder private var sourceIcon: some View {
        let battery = presentation.state.battery
        if battery.onBattery == true, let percent = battery.percent, (1..<100).contains(percent) {
            Image(systemName: "battery.0percent")
                .overlay {
                    Image(systemName: "battery.100percent")
                        .mask {
                            GeometryReader { bounds in
                                // The symbol's cavity starts after the bezel and ends before the terminal.
                                let width = bounds.size.width
                                let capacity = width * 2 / 3
                                let fill = capacity * CGFloat(percent) / 100
                                // Reserve a visible sliver at both ends until empty or full.
                                Rectangle().frame(width: width / 9 + min(max(fill, 1), capacity - 1))
                            }
                        }
                }
        } else {
            Image(systemName: presentation.batterySymbol)
        }
    }

    private var sourceLabel: some View {
        let missing = showMissingCharge && presentation.state.battery.percent == nil
        let label = Text(missing ? presentation.powerDescription : presentation.powerSource)
        return ViewThatFits(in: .horizontal) {
            label.fixedSize()
            label.fontWidth(.condensed)
        }
        .foregroundStyle(colors.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        HStack(spacing: 6) {
            sourceIcon.frame(width: 22)
            if let value = presentation.state.battery.percent {
                let charge = Text("\(value)%").monospacedDigit().fontWeight(.semibold)
                let reading = HStack(spacing: 4) {
                    charge
                    Text("· " + presentation.powerSource.lowercased()).foregroundStyle(colors.secondary)
                }
                .fixedSize()
                ViewThatFits(in: .horizontal) {
                    reading
                    reading.font(.callout)
                    // Two callout lines fit the same row as a single battery reading.
                    VStack(alignment: .leading, spacing: 0) {
                        charge
                        sourceLabel
                    }
                    .font(.callout)
                }
            } else {
                sourceLabel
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

    // Two lines fit beside the 30 pt pop-up. Never replace the lid menu
    // or move the timer shortcuts in response to a power-source change.
    private var powerWarning: String? {
        if compact, let reduction = model.startThresholdReduction { return reduction.reason }
        if model.startPowerWarning != nil { return tr("power.acOnly") }
        guard model.protectionWarning != nil else { return nil }
        if model.state.battery.onBattery == false { return tr("power.untilUnplug") }
        if model.state.battery.low(at: model.sessionThreshold) { return tr("threshold.limitReached") }
        return tr("power.plugIn")
    }

    var body: some View {
        let warning = powerWarning
        let detail = model.startPowerWarning ?? model.protectionWarning
        HStack(spacing: 8) {
            if model.presentation.readingSleepMode && model.state.battery == .unknown {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(tr("status.reading")).font(.callout)
                }
                .foregroundStyle(colors.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    PowerReading(presentation: model.presentation, colors: colors,
                                 warning: detail != nil ||
                                     (model.showsThreshold && model.state.battery.low(at: model.sessionThreshold)),
                                 showMissingCharge: model.state.mode == .unknown || model.state.mode == .recovering)
                        .font(warning == nil ? .body : .callout)
                    if let warning {
                        ViewThatFits(in: .horizontal) {
                            Text(warning).fixedSize()
                            Text(warning).fontWidth(.condensed)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(colors.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(detail ?? warning)
                        .help(detail ?? warning)
                    }
                }
                // Reserve the same column for the reading, warnings and missing data.
                .frame(width: compact ? nil : 160, alignment: .leading)
                .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
            }
            if model.state.mode != .unknown && model.showsThreshold {
                // Preserve both the size and disabled state when opened mid-request.
                ProtectionMenu(model: model)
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
                Spacer(minLength: 0)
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
                .foregroundStyle(colors.secondary)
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

    private struct RowStyle: ButtonStyle {
        let colors: Palette
        let suggested: Bool
        let focused: Bool
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            let highlighted = hovered || configuration.isPressed
            let ink = suggested ? colors.accent : colors.text
            configuration.label
                .foregroundStyle(highlighted ? .white : ink, highlighted ? .white : colors.secondary)
                .background {
                    shape.fill(highlighted ? colors.fill : .clear)
                    if configuration.isPressed { shape.fill(.black.opacity(0.16)) }
                }
                .overlay {
                    if focused {
                        shape.inset(by: highlighted ? 1.5 : 0)
                            .strokeBorder(highlighted ? .white : colors.accent, lineWidth: colors.contrast ? 3 : 2)
                    }
                }
                .onHover { hovered = $0 }
                .onDisappear { hovered = false }
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 18)
                    .foregroundStyle(suggested ? .primary : .secondary)
                Text(title)
                Spacer(minLength: 4)
                Text(verbatim: "⌘\(key)")
                    .frame(width: 24, alignment: .leading)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .font(.body)
            .padding(.horizontal, 8)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle(colors: colors, suggested: suggested, focused: focused))
        .keyboardAction(action)
        .focused($focused)
        .focusEffectDisabled()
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

    private func session(tight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: tight ? 6 : 14)
            SessionControls(model: model, compact: compact, tight: tight, colors: colors)
            Spacer(minLength: tight ? 8 : 14)
            // External sessions explain the available actions above their buttons.
            if model.completionHeader != nil, let warning = model.presentation.sleepWarning {
                StatusLine(text: warning, symbol: "exclamationmark.triangle", color: colors.warning)
                    .font(.callout)
                    .padding(.bottom, 10)
            } else if model.completionHeader == nil, model.state.mode != .external || model.installation == .otherUser,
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
            Panorama(presentation: model.presentation, completion: model.completionHeader,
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
                                    action: settings)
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

extension SessionPresentation {
    /// Only replace the timer. Warnings and the expiry clock take priority.
    @MainActor func menuTimerImage(at now: Date, accessibilityDescription: String? = nil) -> NSImage? {
        guard menuSymbol(at: now) == "timer", let remaining = remainingFraction(at: now) else { return nil }
        return Self.timerRing(remaining: remaining, accessibilityDescription: accessibilityDescription)
    }

    @MainActor fileprivate static func timerRing(remaining: Double, accessibilityDescription: String? = nil) -> NSImage? {
        guard #available(macOS 26.0, *) else { return nil }
        // Variable Draw alone can leave a black glyph on a dark menu bar.
        let configuration = NSImage.SymbolConfiguration(variableValueMode: .draw)
            .applying(.preferringMonochrome())
        let image = NSImage(systemSymbolName: "timer.circle", variableValue: remaining,
                            accessibilityDescription: accessibilityDescription)?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }
}

/// Only the live reading observes the clock. The controls and their
/// explanation stay in place as the menu extra ticks.
private struct MenuBarPreview: View {
    let session: SessionPresentation
    let visibility: AppVisibility
    @ObservedObject var clock: MenuBarClock
    let colors: Palette

    private func currentIcon(at now: Date, counting: Bool) -> some View {
        let status = session.statusItemDescription(at: now)
        return HStack(spacing: 4) {
            Group {
                if let timer = session.menuTimerImage(at: now) {
                    Image(nsImage: timer)
                } else {
                    Image(systemName: session.menuSymbol(at: now))
                }
            }
            .accessibilityLabel(status)
            if counting, let end = session.deadline {
                Text(clock.text)
                    .fontWeight(.semibold)
                    .accessibilityLabel(SessionPresentation.spokenRemaining(until: end, at: now))
            }
        }
        .monospacedDigit()
        .foregroundStyle(colors.text)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .help(status)
    }

    var body: some View {
        let now = Date()
        let counting = visibility.menuBar == .countdown && !clock.text.isEmpty && session.menuCountdown(at: now) != nil
        HStack(spacing: 5) {
            if visibility.menuBar != .hidden {
                currentIcon(at: now, counting: counting)
            }
            if counting { Text("·").accessibilityHidden(true) }
            Text(visibility.iconLocation)
        }
        .font(.callout)
        .foregroundStyle(colors.secondary)
    }
}

private struct InterfaceSettings: View {
    @ObservedObject var model: VoyagerModel
    let colors: Palette
    @State private var hoveringDock = false

    private var menuBar: some View {
        HStack(spacing: 10) {
            Text(tr("icon.menuBar")).fixedSize().accessibilityHidden(true)
            ConfirmedPicker(label: tr("icon.menuBar"), options: [
                (.icon, tr("icon.only"), tr("icon.onlyHint")),
                (.countdown, tr("icon.countdown"), tr("icon.timerHint")),
                (.hidden, tr("icon.hidden"), model.showInDock ? tr("icon.dockOnlyHint") :
                    tr("icon.moveHint"))
            ], selection: model.menuBarDisplay, colors: colors) { display in
                model.menuBarDisplay = display
                return model.menuBarDisplay
            }
            .controlSize(.large)
            .frame(maxWidth: .infinity)
        }
    }

    private var dock: some View {
        // Form only forwards clicks over the native switch or its text.
        // Reset the two mouse targets together when the value changes.
        // Keep keyboard focus on the row, outside the replaced controls.
        let show = !model.showInDock
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let title = tr("icon.showDock")
        return ZStack(alignment: .trailing) {
            Button {
                model.showInDock = show
            } label: {
                Text(title)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityHidden(true)
            .id(show)
            Toggle(isOn: $model.showInDock) { Text(title) }
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(colors.fill)
                .padding(.trailing, 6)
                // A reused switch in a background Form can draw the old thumb position.
                .id(model.showInDock)
        }
        .background(hoveringDock ? colors.control : .clear, in: shape)
        .onHover { hoveringDock = $0 }
        .onDisappear { hoveringDock = false }
        .keyboardAction { model.showInDock.toggle() }
        .modifier(SettingsFocus(colors: colors))
        .accessibilityLabel(title)
        .help(model.visibility.dockHint)
        .accessibilityHint(model.visibility.dockHint)
        .padding(.horizontal, -6)
        .padding(.vertical, -7)
    }

    private var iconHelp: some View {
        HStack(spacing: 8) {
            Text(model.visibility.settingsHint(for: model.presentation, at: Date()))
            if model.showsCountdownExample {
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text(tr("icon.example"))
                    if let timer = SessionPresentation.timerRing(remaining: 0.5) {
                        Image(nsImage: timer)
                    } else {
                        Image(systemName: "timer")
                    }
                    Text("07:30").monospacedDigit()
                }
                .fixedSize()
                .accessibilityRepresentation { Text(tr("icon.exampleSpoken")) }
            }
        }
        .font(.callout)
        .foregroundStyle(colors.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
    }

    var body: some View {
        Section {
            Picker(selection: $model.language) {
                ForEach(LanguagePreference.allCases, id: \.self) { choice in
                    Text(verbatim: choice.title).tag(choice)
                }
            } label: {
                Text(tr("settings.language"))
            }
            .pickerStyle(.menu)
            .disabled(model.hasDialog || model.terminating)
            menuBar.padding(.vertical, -2)
                .disabled(!model.canChangeVisibility)
            VStack { dock }
                .disabled(!model.canChangeVisibility)
        } header: {
            HStack {
                Text(tr("settings.interface"))
                Spacer()
                MenuBarPreview(session: model.presentation, visibility: model.visibility,
                               clock: model.menuBarClock, colors: colors)
            }
        } footer: {
            iconHelp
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
    weak var window: SessionWindow?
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
    @FocusState private var focusedStep: Step?

    // A poll can make a previously safe step end the session. A click
    // or key already in AppKit's queue didn't see the new warning.
    private struct ThresholdFrame {
        let menu: SessionPresentation.ThresholdMenu
        let updatedAt = ProcessInfo.processInfo.systemUptime
    }
    @State private var thresholdFrame: ThresholdFrame?

    private var displayedBattery: Battery? {
        guard let frame = thresholdFrame, frame.menu.revision == model.controlRevision else { return nil }
        let time = window?.inputTimestamp ?? ProcessInfo.processInfo.systemUptime
        // Allow a frame for the warning to appear. Unknown power still
        // permits safe edits, with a final power check by the service.
        guard frame.menu == model.presentation.thresholdMenu,
              time - frame.updatedAt >= 1.0 / 60 else { return .unknown }
        return model.state.battery
    }

    private func chooseStep(_ next: Int, from menu: SessionPresentation.ThresholdMenu) {
        guard let shown = displayedBattery else { return }
        hoveredStep = nil
        if model.state.mode == .active, model.state.battery.low(at: next), !shown.low(at: next) { return }
        model.chooseThreshold(next, from: menu)
    }

    private func adjustThreshold(increasing: Bool) {
        guard let next = model.adjacentThreshold(increasing: increasing) else { return }
        chooseStep(next, from: model.presentation.thresholdMenu)
    }

    private func editSlider(_ editing: Bool) {
        if editing {
            guard let shown = displayedBattery else { return }
            model.editThreshold(true, displayedBattery: shown)
        } else {
            model.editThreshold(false)
        }
    }

    // macOS wraps the slider's value labels in buttons that remain actionable
    // at both limits. Separate controls let AppKit report the disabled state.
    private func thresholdStep(_ step: Step, colors: Palette) -> some View {
        let next = model.adjacentThreshold(increasing: step == .raise)
        let choices = model.presentation.thresholdMenu
        let warning = next.flatMap { model.presentation.thresholdStepWarning(at: $0) }
        let label = next.map { step.title + tr("threshold.step", $0) } ?? step.title
        let help = warning.map { label + ". " + $0 + "." } ?? label
        let color = warning == nil ? colors.accent : colors.warning
        let apply = {
            if let next { chooseStep(next, from: choices) }
        }
        // A service reply can recreate the button under a stationary pointer.
        // Keep hover tracking outside its identity so the next step stays a separate choice.
        return ZStack {
            Button(action: apply) {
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
            .id(next)
        }
        // Keep focus while the service confirms a step. Only the button, not
        // its keyboard target, is replaced when the next value changes.
        .keyboardAction({ adjustThreshold(increasing: step == .raise) },
                        tabStop: next != nil || (model.changingThreshold && focusedStep == step))
        .focused($focusedStep, equals: step)
        .focusEffectDisabled()
        .overlay {
            if focusedStep == step, next != nil {
                Circle().inset(by: -2)
                    .strokeBorder(colors.accent, lineWidth: colors.contrast ? 3 : 2)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
        // A stationary pointer can outlive a Tab press. Moving it again
        // inside the same button should preview that button's consequence.
        .onContinuousHover { phase in
            if case .active = phase {
                if hoveredStep != step { hoveredStep = step }
            } else if hoveredStep == step {
                hoveredStep = nil
            }
        }
        .onDisappear { if hoveredStep == step { hoveredStep = nil } }
    }

    // Slider retains its tick views. Observe the charge here so the warning
    // moves without replacing the slider or interrupting a drag.
    private struct ThresholdTick: View {
        @ObservedObject var model: VoyagerModel
        let level: Int
        @Environment(\.colorScheme) private var scheme
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            if level == model.firstStoppingThreshold {
                HStack(spacing: 2) {
                    Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                    Text("\(level)%").fontWeight(.semibold)
                }
                .foregroundStyle(Palette(scheme, contrast).warning)
            } else if level.isMultiple(of: 10) {
                Text("\(level)%")
            }
        }
    }

    @ViewBuilder private func thresholdSlider(title: String) -> some View {
        let value = Binding(get: { Double(model.threshold) }, set: { model.previewThreshold(Int($0.rounded())) })
        if #available(macOS 26, *) {
            Slider(value: value, in: 10...50, step: 5) {
                Text(title)
            } tick: { level in
                SliderTick(level) {
                    ThresholdTick(model: model, level: Int(level))
                }
            } onEditingChanged: { editSlider($0) }
        } else {
            Slider(value: value, in: 10...50, step: 5) {
                Text(title)
            } minimumValueLabel: {
                Text("10%").accessibilityLabel(tr("threshold.decreaseStep"))
            } maximumValueLabel: {
                Text("50%").accessibilityLabel(tr("threshold.increaseStep"))
            } onEditingChanged: { editSlider($0) }
        }
    }

    private func openWindowLink(_ colors: Palette) -> some View {
        let title = model.recoveryLink?.title ?? tr("action.openWindow")
        return Button(action: openWindow) {
            HStack(spacing: 6) {
                Text(title).fontWeight(model.recoveryLink == nil ? .regular : .semibold)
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
            } else if let step = hoveredStep ?? focusedStep, let target = model.adjacentThreshold(increasing: step == .raise) {
                let consequence = model.presentation.thresholdStepWarning(at: target)
                HStack {
                    if consequence != nil { Image(systemName: "exclamationmark.triangle") }
                    Text(consequence ?? step.title)
                    Spacer(minLength: 4)
                    Text("\(model.sessionThreshold)%")
                    Image(systemName: "arrow.right").imageScale(.small)
                    Text("\(target)%").font(.title3.monospacedDigit().weight(.semibold))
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
                Text("\(model.threshold)%").font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(showsLiveCutoff || warning ? colors.warning : colors.text)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: focusedStep) { _, _ in hoveredStep = nil }
    }

    @FocusState private var removalFocused: Bool

    private func removalButton(_ colors: Palette) -> some View {
        Button(role: .destructive, action: model.requestRemoval) {
            Text(tr("action.removePrompt")).frame(minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(colors.secondary)
        .opacity(model.canConfigure ? 1 : 0.5)
        .help(model.removalHelp)
        .accessibilityHint(model.removalHelp)
        .keyboardAction(model.requestRemoval)
        .focused($removalFocused)
        .modifier(SettingsFocus(colors: colors, outset: 3))
        .disabled(!model.canConfigure)
        .onChange(of: model.sessionAllowsServiceChanges) { _, allowed in
            if !allowed { removalFocused = false }
        }
        .onDisappear { removalFocused = false }
    }

    private func serviceRow(_ colors: Palette) -> some View {
        let note = model.settingsServiceNote
        let title = model.installation.label
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title).fontWeight(.medium)
                Spacer(minLength: 4)
                if model.hasLegacyService { removalButton(colors) }
            }
            .frame(minHeight: 24)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Group {
                    switch note.kind {
                    case .progress: ProgressView().controlSize(.small)
                    case .ready: Image(systemName: "checkmark.circle")
                    case .session: Image(systemName: "laptopcomputer")
                    case .information: Image(systemName: "info.circle")
                    case .warning: Image(systemName: "exclamationmark.triangle")
                    }
                }
                .frame(width: 16)
                .accessibilityHidden(true)
                Text(note.text).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(note.kind == .warning ? colors.warning : colors.secondary)
        }
    }

    var body: some View {
        let colors = Palette(scheme, contrast)
        let hint = model.protectionHint
        let result = model.installation == .ready && !model.terminating ? model.presentation.completionTitle : nil
        let advice = result == nil ? hint.text : hint.advice
        // A separate service message must stay visible even if the battery is low.
        let reduction = result != nil || hint.event == nil ? model.startThresholdReduction : nil
        Form {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    thresholdHeading(colors, blocked: reduction != nil, warning: hint.warning)
                        .frame(minHeight: 19)
                    HStack(spacing: 8) {
                        if #available(macOS 26, *) { thresholdStep(.lower, colors: colors) }
                        // Replace the native drag when ownership changes, keeping
                        // the keyboard target stable so Space cannot jump to +.
                        ZStack {
                            thresholdSlider(title: thresholdTitle)
                                .id(model.controlRevision)
                                .onDisappear { model.cancelThresholdEdit() }
                                .tint(colors.fill)
                                .labelsHidden()
                        }
                        .modifier(AdjustmentKeys(change: adjustThreshold))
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
                                     warning: model.startPowerWarning != nil || model.protectionWarning != nil)
                            .font(.callout)
                    }
                }
            } footer: {
                Group {
                    if let reduction {
                        ThresholdReductionRow(reduction: reduction, colors: colors, apply: model.applyThresholdReduction)
                    } else if hint.warning {
                        StatusLine(text: advice, symbol: "exclamationmark.triangle", color: colors.warning)
                    } else if let level = model.firstStoppingThreshold {
                        Text(level == Voyager.levels.upperBound
                             ? tr("threshold.stopAt", level)
                             : tr("threshold.stopFrom", level))
                            .foregroundStyle(colors.secondary)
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
                serviceRow(colors)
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
                StatusLine(text: tr("safety.ventilation"),
                           symbol: "exclamationmark.triangle", color: colors.secondary)
                    .font(.callout)
                    .padding(.top, 5)
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.presentation.thresholdMenu, initial: true) { _, menu in
            thresholdFrame = ThresholdFrame(menu: menu)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// A press belongs to the window where it began. Retire it on cancellation
/// or focus changes, even when the same window comes back before mouse-up.
class SessionWindow: NSWindow {
    private var press: NSEvent?
    private(set) var inputTimestamp: TimeInterval?
    var isTrackingPress: Bool { press != nil }
    private var resetContent: (() -> Void)?

    func host<Content: View>(_ content: Content, fixedSize: Bool = false) {
        let host = NSHostingView(rootView: content.id(UUID()))
        if fixedSize { host.sizingOptions = [] }
        contentView = host
        resetContent = { [weak host] in
            // Retire the pressed controls before the next event, even when
            // the window returns in the same run loop. Keep the shared model.
            host?.rootView = content.id(UUID())
            host?.layoutSubtreeIfNeeded()
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(cancelPress(_:)),
                           name: NSWindow.willMiniaturizeNotification, object: self)
        center.addObserver(self, selector: #selector(cancelPress(_:)),
                           name: NSApplication.willHideNotification, object: NSApp)
        center.addObserver(self, selector: #selector(menuBeganTracking(_:)),
                           name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, NSAlert.isPlainEscape(event) {
            // A held Escape can reach the parent just after dismissing a sheet
            // or cancelling a drag. Closing Settings needs a fresh key press.
            if event.isARepeat { return }
            if isTrackingPress {
                cancelPress()
                return
            }
        }
        // A button fires on release, but the choice was made on mouse-down.
        // NSApp.currentEvent can still point to a previous press during tracking.
        let previous = inputTimestamp
        defer { inputTimestamp = previous }
        if event.type == .leftMouseDown { press = event }
        inputTimestamp = event.type == .keyDown ? event.timestamp : press?.timestamp
        if event.type == .leftMouseUp { press = nil }
        super.sendEvent(event)
    }

    // Native controls can consume mouse-up in their own tracking loop.
    // Finish only the matching press, without replacing the focused view.
    func finishPress(_ event: NSEvent) {
        if press === event { press = nil }
    }

    // SwiftUI can open a menu after mouseDown has already returned.
    @objc private func menuBeganTracking(_ notification: Notification) {
        if let event = NSApp.currentEvent { finishPress(event) }
    }

    override func resignKey() {
        cancelPress()
        super.resignKey()
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place == .out { cancelPress() }
        super.order(place, relativeTo: otherWin)
    }

    @objc func cancelPress(_ notification: Notification? = nil) {
        guard isTrackingPress else { return }
        press = nil
        resetContent?()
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
