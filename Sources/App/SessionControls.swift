import SwiftUI

/// The controls sit on an opaque surface, independent of the desktop and the painting.
struct Palette {
    let dark: Bool
    let contrast: Bool

    init(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) {
        dark = scheme == .dark
        self.contrast = contrast == .increased
    }

    var background: Color { dark ? Color(0x1c1d22) : Color(0xfafafc) }
    var text: Color { dark ? Color(0xf7f7fa) : Color(0x191a1e) }
    var secondary: Color {
        if contrast { return text }
        return dark ? Color(0xbcbec7) : Color(0x555963)
    }
    var accent: Color { dark ? Color(0x9ec5ff) : Color(0x2055b0) }
    var fill: Color { dark ? Color(0x315fca) : Color(0x2359c4) }
    var control: Color { dark ? Color(0x303138) : Color(0xececf0) }
    var line: Color { contrast ? secondary : text.opacity(dark ? 0.19 : 0.14) }
    var warning: Color { dark ? Color(0xffc684) : Color(0x8a4206) }
}

private extension Color {
    init(_ rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

/// Only timed presets have a restart action when selected.
private struct DurationStyle: ButtonStyle {
    let selected: Bool
    let pending: Bool
    let insetEdges: Edge.Set
    let colors: Palette
    let focused: Bool
    let hovered: Bool
    let updateHover: (Bool) -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let preview = enabled && (hovered || focused || configuration.isPressed)
        let ink: Color = if selected {
            .white
        } else if preview {
            colors.accent
        } else {
            enabled || pending ? colors.text : colors.secondary
        }
        configuration.label
            .foregroundStyle(ink, selected || preview ? ink : colors.secondary)
            .background {
                shape.fill(selected ? colors.fill : .clear)
                shape.fill((selected ? Color.black : colors.accent)
                    .opacity(configuration.isPressed ? 0.16 : hovered && enabled ? 0.08 : 0))
            }
            .overlay {
                if pending {
                    shape.inset(by: 1).strokeBorder(selected ? .white : colors.accent,
                                                    lineWidth: colors.contrast ? 2 : 1.5)
                } else if enabled && focused {
                    if selected && colors.contrast {
                        // Move the outer line onto the track to keep both the symbol
                        // and a two-digit hour clear of the inner focus ring.
                        shape.inset(by: -1).strokeBorder(colors.text, lineWidth: 1)
                        shape.inset(by: 1).strokeBorder(.white, lineWidth: 2)
                    } else {
                        shape.strokeBorder(selected ? .white : colors.accent, lineWidth: 2)
                    }
                } else if selected && colors.contrast {
                    shape.strokeBorder(.white, lineWidth: 2)
                }
            }
            .overlay(alignment: .bottom) {
                if selected && differentiate {
                    Capsule().fill(.white).frame(width: 16, height: 2).padding(.bottom, 2)
                        .allowsHitTesting(false)
                }
            }
            // Keep the track margin inside the button so edge clicks reach the same action.
            .padding(insetEdges, 3)
            .contentShape(Rectangle())
            .onHover(perform: updateHover)
    }
}

/// Keep the shortcut at the leading edge, away from the Repeat button
/// that may appear at the trailing edge when starting becomes available.
struct ThresholdReductionRow: View {
    let reduction: SessionPresentation.ThresholdReduction
    let colors: Palette
    let apply: (SessionPresentation.ThresholdReduction) -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    private func reduce() {
        // Clear focus before the next row of controls becomes enabled.
        focused = false
        apply(reduction)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Button(action: reduce) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "arrow.down.circle").frame(width: 14)
                    Text(reduction.title).underline(differentiate)
                }
                .fontWeight(.medium)
                .frame(minHeight: 28)
            }
            .buttonStyle(ActionButtonStyle(colors: colors, inset: 0, focused: focused))
            .padding(.leading, -8)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.space, phases: .down) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                reduce()
                return .handled
            }
            .accessibilityLabel(reduction.title)
            .accessibilityHint(reduction.hint)
            .help(reduction.hint)
            .fixedSize()
            .id(reduction)
            Text("или подключить питание")
                .foregroundStyle(colors.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Both shortcuts share the same target and keyboard behaviour. Only a
/// completed timer starts a new session, shown with a play symbol.
struct TimerShortcut: View {
    let minutes: Int
    let restarting: Bool
    let colors: Palette
    let focused: Bool
    let choose: () -> Void

    var body: some View {
        let title = restarting ? "Заново на \(SessionPresentation.duration(minutes))"
                               : SessionPresentation.repeatLabel(minutes)
        Button(action: choose) {
            HStack(spacing: 5) {
                Image(systemName: restarting ? "arrow.clockwise" : "play.fill")
                    .imageScale(restarting ? .medium : .small)
                Text(title)
            }
            .font(.callout.weight(.medium))
            .frame(minHeight: 28)
        }
        .buttonStyle(ActionButtonStyle(colors: colors, inset: 0, focused: focused, tinted: true))
        .fixedSize()
        .keyboardAction(choose)
        .focusEffectDisabled()
        .accessibilityLabel(title)
    }
}

private struct TimerChoices: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focusedPreset: Int?
    @State private var navigation = PresetNavigation()
    @State private var hoveredPreset: Int?
    @FocusState private var shortcutFocused: Bool
    @State private var shortcutHovered = false
    @State private var initialFocusHandled = false
    @ObservedObject var model: VoyagerModel
    let compact: Bool
    let tight: Bool
    let colors: Palette
    let pending: SessionPresentation.PendingPreset?

    // Installation and authorization can delay the start by an arbitrary amount.
    private var canPreview: Bool { model.canStart && model.installation == .ready }

    private var inputTarget: PresetNavigation.Target? {
        let shortcut = model.presentation.selectedMinutes ?? model.repeatMinutes
        return navigation.target(focused: shortcutFocused ? shortcut : focusedPreset,
                                 hovered: shortcutHovered ? shortcut : hoveredPreset,
                                 canChoose: model.canChoose)
    }

    private enum Preview {
        case unlimited
        case until(String)
        case change(SessionPresentation.EndChange)
        case both(keyboard: Int, pointer: Int)
    }

    private func preview(_ target: PresetNavigation.Target?, at now: Date) -> Preview? {
        guard model.canStart, let target else { return nil }
        let minutes: Int
        switch target {
        case .both(let key, let pointer) where canPreview:
            return .both(keyboard: key, pointer: pointer)
        case .keyboard(let value), .pointer(let value), .both(let value, _):
            minutes = value
        }
        if minutes == 0 {
            // The window already spells out “Без таймера” under the infinity symbol.
            if !compact, model.presentation.selectedMinutes == nil, case .pointer = target { return nil }
            return .unlimited
        }
        guard canPreview else { return nil }
        if let change = model.presentation.endChange(for: minutes, at: now) { return .change(change) }
        if case .pointer = target, !(shortcutHovered && model.repeatMinutes == minutes) { return nil }
        return .until(SessionPresentation.projectedEnd(for: minutes, at: now))
    }

    private var disabledReason: String? {
        guard !model.canStart else { return nil }
        return model.notice?.block ?? model.notice?.error ?? model.startProblem
    }

    private var setupNotice: String? {
        guard model.state.mode == .normal, model.startProblem == nil,
              !model.working, !model.terminating else { return nil }
        return model.setupHint(compact: true)
    }

    private var heading: String {
        guard canPreview else { return "Длительность сеанса" }
        switch model.presentation.selectedMinutes {
        case nil: return "Начать сеанс"
        case 0: return "Установить таймер"
        default: return "Изменить таймер"
        }
    }

    private func destination(_ minutes: Int, at now: Date, showTime: Bool) -> Text {
        if minutes == 0 { return showTime ? Text("Без таймера") : Text(Image(systemName: "infinity")) }
        let duration = Text(SessionPresentation.duration(minutes)).fontWeight(.semibold)
        guard showTime else { return duration }
        let end = SessionPresentation.projectedEnd(for: minutes, at: now)
        return Text("\(duration) · до \(end)")
    }

    private var spaceKey: some View {
        Text("Пробел")
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, compact ? 3 : 5)
            .frame(height: 18)
            .background(colors.control, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .fixedSize()
    }

    private func inputPair(_ key: Int, _ pointer: Int, at now: Date, showTime: Bool, short: Bool = false) -> some View {
        HStack(spacing: compact ? 3 : 5) {
            spaceKey
            destination(key, at: now, showTime: showTime).foregroundStyle(colors.text)
            colors.line.frame(width: 1, height: 13).padding(.horizontal, compact ? 0 : 3)
            if short { Image(systemName: "cursorarrow") } else { Text("Щелчок") }
            destination(pointer, at: now, showTime: showTime).foregroundStyle(colors.text)
        }
        .font((compact ? Font.subheadline : .callout).weight(.medium))
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private func previewLabel(_ preview: Preview, keyboard: Bool, at now: Date) -> some View {
        if keyboard { spaceKey }
        switch preview {
        case .both(let key, let pointer):
            ViewThatFits(in: .horizontal) {
                if !compact { inputPair(key, pointer, at: now, showTime: true) }
                inputPair(key, pointer, at: now, showTime: false)
                inputPair(key, pointer, at: now, showTime: false, short: true)
            }
        case .unlimited:
            ViewThatFits(in: .horizontal) {
                if model.presentation.deadline != nil { Text(model.presentation.actionLabel(for: 0)) }
                Text("Без таймера")
            }
            .foregroundStyle(keyboard ? colors.text : colors.secondary)
        case .until(let end):
            if keyboard { Text("до " + end).foregroundStyle(colors.text) }
            else { Label("До " + end, systemImage: "clock") }
        case .change(let change):
            let proposed = Text(change.proposed).fontWeight(.semibold).foregroundStyle(colors.text)
            ViewThatFits(in: .horizontal) {
                if (!compact || !change.showsInterval), change.current != change.proposed {
                    HStack(spacing: 6) {
                        if !keyboard { Image(systemName: "clock") }
                        Text(change.current)
                        Image(systemName: "arrow.right")
                        proposed
                        if change.showsInterval { Text("· " + change.difference) }
                    }
                }
                HStack(spacing: 6) {
                    if keyboard { Text("до") } else { Image(systemName: "clock") }
                    proposed
                    if change.showsInterval { Text("· " + change.signedInterval) }
                }
                if compact, change.showsInterval {
                    // In a narrow panel keep both the end time and the change beside the Space key.
                    HStack(spacing: 4) {
                        proposed
                        Text(change.signedInterval)
                    }
                    .font(.subheadline.weight(.medium))
                    .fontWidth(usesDayPeriod ? .condensed : .standard)
                }
                proposed
            }
        }
    }

    private var usesDayPeriod: Bool {
        switch Locale.autoupdatingCurrent.hourCycle {
        case .zeroToEleven, .oneToTwelve: return true
        default: return false
        }
    }

    private var reservesEndTimes: Bool {
        guard model.installation == .ready else { return false }
        return model.presentation.deadline != nil || (model.working && model.startProblem == nil)
    }

    private func timerMark(restarting: Bool) -> some View {
        Image(systemName: restarting ? "arrow.clockwise" : "checkmark")
            .font(.system(size: compact ? 9 : 10, weight: .semibold))
            .frame(width: compact ? 9 : 11)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func presetLabel(_ minutes: Int, selected: Bool, now: Date) -> some View {
        let duration = SessionPresentation.duration(minutes)
        let font = (compact ? Font.callout : .body).weight(selected ? .semibold : .medium)
        VStack(spacing: compact ? 1 : 2) {
            if minutes == 0 {
                Image(systemName: "infinity")
                    .font((compact ? Font.title3 : .body).weight(.medium))
                    .frame(minHeight: 16)
                if !compact || selected {
                    HStack(spacing: 2) {
                        if selected { timerMark(restarting: false) }
                        if !compact { Text(duration).font(.subheadline) }
                    }
                    .foregroundStyle(.secondary)
                }
            } else {
                let end = model.presetEnd(for: minutes, at: now)
                let restart = selected && canPreview ? model.presentation.restartPreview(for: inputTarget, at: now) : nil
                // In the popover a 12-hour time needs the entire second line for AM or PM.
                let markAbove = selected && end != nil && compact && usesDayPeriod
                let narrow = markAbove && minutes < 60
                HStack(spacing: 2) {
                    if markAbove { timerMark(restarting: restart != nil) }
                    Text(duration)
                        .font(narrow ? .subheadline.weight(.semibold) : font)
                        .fontWidth(narrow ? .condensed : .standard)
                }
                if let end {
                    HStack(spacing: compact ? 2 : 3) {
                        if selected && !markAbove { timerMark(restarting: restart != nil) }
                        let prefix = compact || usesDayPeriod || selected ? "" : "до "
                        Text(prefix + (restart ?? end))
                            .fontWidth(compact && usesDayPeriod ? .condensed : .standard)
                            .monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
                } else if selected && model.awaitingTimerResult {
                    Image(systemName: "clock")
                        .foregroundStyle(colors.secondary)
                        .accessibilityHidden(true)
                } else if reservesEndTimes {
                    // Keep all durations aligned when only the confirmed time remains.
                    Text(verbatim: "").lineLimit(1, reservesSpace: true).hidden()
                }
            }
        }
        .font(compact || usesDayPeriod ? .subheadline : .callout)
        .lineLimit(1)
        .minimumScaleFactor(0.92)
    }

    private func hint(for minutes: Int, at now: Date) -> String {
        guard canPreview else { return disabledReason ?? model.setupHint() ?? "" }
        if minutes == 0 {
            return model.presentation.deadline == nil ? "" : "Таймер остановится. Сон останется отключённым."
        }
        let action = minutes == model.presentation.selectedMinutes ? "После перезапуска" : "При запуске сейчас"
        let change = model.presentation.endChange(for: minutes, at: now)
        let end = change?.proposed ?? SessionPresentation.projectedEnd(for: minutes, at: now)
        let hint = "\(action) таймер закончится в \(end)"
        guard let change else { return hint }
        let comparison = change.showsInterval ? ", " + change.spokenDifference : ""
        return "\(hint) вместо \(change.current)\(comparison)"
    }

    private func preset(at index: Int, in group: Range<Int>, now: Date) -> some View {
        var insetEdges: Edge.Set = .vertical
        if index == group.first { insetEdges.insert(.leading) }
        if index == group.last { insetEdges.insert(.trailing) }
        let minutes = Voyager.presets[index]
        let presentation = model.presentation
        let selected = presentation.selectedMinutes == minutes
        let elapsed = selected && model.awaitingTimerResult
        let value = selected ? (elapsed ? "Время вышло" : presentation.endLabel) : nil
        let requested = pending?.minutes == minutes
        let action = model.startLabel(for: minutes)
        let context = model.menuContext
        return Button {
            model.choose(minutes, from: context)
        } label: {
            presetLabel(minutes, selected: selected, now: now)
                .padding(.horizontal, compact ? 2 : 3)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: compact ? 40 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(DurationStyle(selected: selected && !elapsed, pending: requested, insetEdges: insetEdges, colors: colors,
                                   focused: focusedPreset == minutes,
                                   hovered: hoveredPreset == minutes) { inside in
            if inside { hoveredPreset = minutes }
            else if hoveredPreset == minutes { hoveredPreset = nil }
        })
        // SwiftUI can deliver mouse-up to the replacement action at the same
        // position. End the old press when the session it would edit ends.
        .id(model.finishedSessions)
        .focusable(model.canChoose(minutes))
        .focused($focusedPreset, equals: minutes)
        .focusEffectDisabled()
        // Arrows move the preview. Only an explicit press starts or restarts a session.
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            guard model.canChooseDuration,
                  key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            let forward = (key.key == .rightArrow) == (layoutDirection == .leftToRight)
            if let next = navigation.move(from: focusedPreset ?? minutes, forward: forward, canChoose: model.canChoose) {
                focusedPreset = next
            }
            return .handled
        }
        .onKeyPress(.space, phases: .down) { key in
            guard key.modifiers.isEmpty, model.canChooseDuration else { return .ignored }
            model.choose(navigation.keyboardTarget(focusedPreset) ?? minutes, from: context)
            return .handled
        }
        .help(disabledReason ?? action)
        .accessibilityLabel(action)
        .accessibilityHint(hint(for: minutes, at: now))
        .accessibilityAddTraits(selected && !elapsed ? .isSelected : [])
        .accessibilityValue(Text(value ?? ""), isEnabled: value != nil)
        .disabled(!model.canChoose(minutes))
    }

    private func highlights(_ minutes: Int) -> Bool {
        (!model.awaitingTimerResult && model.presentation.selectedMinutes == minutes) || pending?.minutes == minutes ||
            (model.canStart && (hoveredPreset == minutes || focusedPreset == minutes))
    }

    private func presetGroup(_ indices: Range<Int>, at now: Date) -> some View {
        HStack(spacing: 0) {
            ForEach(indices, id: \.self) { index in
                let minutes = Voyager.presets[index]
                preset(at: index, in: indices, now: now)
                    .overlay(alignment: .leading) {
                        if index > indices.lowerBound, !highlights(minutes), !highlights(Voyager.presets[index - 1]) {
                            colors.line.frame(width: 1, height: compact ? 20 : 21)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
        }
        .background(colors.control, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            if colors.contrast {
                RoundedRectangle(cornerRadius: 11).strokeBorder(colors.line).allowsHitTesting(false)
            }
        }
    }

    private func warning(_ notice: VoyagerModel.Notice) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = notice.error {
                StatusLine(text: error, symbol: "exclamationmark.triangle", color: colors.warning)
            }
            if let event = notice.event {
                let brief = model.presentation.compactProtectionIssue
                StatusLine(text: compact ? brief ?? event : event,
                           symbol: brief == nil ? "exclamationmark.triangle" : SessionPresentation.protectionSymbol,
                           color: colors.warning)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(event)
                    .help(event)
            }
        }
        .font(notice.error != nil && notice.event != nil ? .subheadline : .callout)
    }

    private func choices(at now: Date) -> some View {
        let selected = model.presentation.selectedMinutes
        let showsRestart = (selected ?? 0) > 0 && model.canStart
        let shortcut = showsRestart ? selected : model.repeatMinutes
        // Let two warnings fit without scrolling. Keep the full row for a clickable action.
        let reduction = model.startThresholdReduction
        let smallHeading = tight && shortcut == nil && reduction == nil
        let target = inputTarget
        let candidate = preview(target, at: now)
        let keyboard = if case .keyboard = target { true } else { false }
        let mixed = if case .both = candidate { true } else { false }
        let keepsHeading = shortcut == nil && reduction == nil && !mixed
        let notice = pending == nil ? setupNotice : nil
        return VStack(alignment: .leading, spacing: smallHeading ? 3 : compact ? 4 : 6) {
            HStack(spacing: mixed && compact ? 3 : 6) {
                if let pending {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(pending.title)
                } else if let problem = model.durationNotice {
                    warning(problem)
                } else if let reduction {
                    ThresholdReductionRow(reduction: reduction, colors: colors, apply: model.applyThresholdReduction)
                        .font(compact ? .callout : .body)
                } else if notice != nil {
                    if case .unlimited = candidate { Text("Без таймера") }
                    else { Text(compact ? "Длительность" : "Выберите длительность") }
                } else if keepsHeading || candidate == nil {
                    Text(heading)
                }
                if keepsHeading { Spacer(minLength: 0) }
                if let notice {
                    HStack(spacing: 6) {
                        if !compact { Image(systemName: "lock").accessibilityHidden(true) }
                        Text(notice)
                    }
                    .foregroundStyle(colors.secondary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                } else if let candidate {
                    previewLabel(candidate, keyboard: keyboard, at: now)
                        .monospacedDigit()
                        .foregroundStyle(colors.secondary)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
                if let minutes = shortcut {
                    let context = model.menuContext
                    Spacer(minLength: 0)
                    TimerShortcut(minutes: minutes, restarting: showsRestart, colors: colors, focused: shortcutFocused) {
                        guard showsRestart ? model.presentation.selectedMinutes == minutes
                                           : model.repeatMinutes == minutes else { return }
                        model.choose(minutes, from: context)
                    }
                    .focused($shortcutFocused)
                    .onHover { shortcutHovered = $0 }
                    .onDisappear { shortcutHovered = false }
                    .help(model.presentation.actionLabel(for: minutes))
                    .accessibilityHint(hint(for: minutes, at: now))
                    .id(model.finishedSessions)
                }
            }
            .font(.body.weight(.medium))
            .frame(minHeight: smallHeading ? nil : 29)
            // The first choice keeps the Mac awake without an end time.
            HStack(spacing: compact ? 6 : 8) {
                presetGroup(0..<1, at: now)
                    .frame(width: compact ? 44 : 100)
                presetGroup(1..<Voyager.presets.count, at: now)
            }
            .disabled(!model.canStart)
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            choices(at: context.date)
        }
        .onReceive(model.presetChosen) { minutes in
            // Menu commands also remove the shortcut while the request is pending.
            // Release it before SwiftUI moves focus to “Без таймера”.
            if shortcutFocused { shortcutFocused = false }
            // A mouse click doesn't move SwiftUI's keyboard focus. Retire a
            // different preview before Space can apply it to the new timer.
            let target = navigation.focusAfterChoosing(minutes, focused: focusedPreset)
            if target != focusedPreset { focusedPreset = target }
            hoveredPreset = nil
            shortcutHovered = false
        }
        // Keep hover when only keyboard focus moves. The pointer can still be on another button.
        .onChange(of: focusedPreset) { _, preset in
            navigation.reset()
            guard !compact, !initialFocusHandled else { return }
            initialFocusHandled = true
            // Discard automatic launch focus, but keep the first Tab even if it arrives on key-up.
            let event = NSApp.currentEvent?.type
            if preset == 0, !NSApp.isFullKeyboardAccessEnabled, event != .keyDown, event != .keyUp {
                focusedPreset = nil
            }
        }
        .onDisappear {
            // A status change can temporarily replace all the session controls.
            navigation.reset()
            if compact {
                shortcutHovered = false
                hoveredPreset = nil
                focusedPreset = nil
            }
        }
        .onChange(of: model.canStart) { _, enabled in
            if !enabled {
                navigation.reset()
                hoveredPreset = nil
                shortcutHovered = false
            }
        }
        .onChange(of: model.startProblem != nil) { _, blocked in
            if blocked { focusedPreset = nil }
        }
        .onChange(of: model.state.mode) { previous, current in
            // Don't leave the stopped timer's end time visible under the idle header.
            if previous == .active, current == .normal, !NSApp.isFullKeyboardAccessEnabled {
                focusedPreset = nil
            }
        }
    }
}

struct StatusLine: View {
    let text: String
    let symbol: String
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(color)
    }
}

/// Shared feedback for inline actions. Keep unavailable actions legible so they can explain the reason.
private struct ActionButtonStyle: ButtonStyle {
    let colors: Palette
    let inset: CGFloat
    let focused: Bool
    var tinted = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let highlight = colors.accent.opacity(configuration.isPressed ? 0.20 : hovered ? 0.14 : 0.08)
        let background = tinted ? highlight : (enabled && hovered ? colors.control : .clear)
        configuration.label
            .foregroundStyle(enabled ? colors.accent : colors.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, inset)
            .contentShape(Rectangle())
            .background(background, in: shape)
            .overlay {
                if enabled && (focused || configuration.isPressed) {
                    shape.strokeBorder(colors.accent, lineWidth: configuration.isPressed || colors.contrast ? 3 : 2)
                }
            }
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
    }
}

extension View {
    /// With Keyboard Navigation off, a focusable SwiftUI button gets a ring
    /// but AppKit doesn't dispatch Space to its action.
    func keyboardAction(_ action: @escaping () -> Void, tabStop: Bool = true) -> some View {
        focusable(tabStop)
            .onKeyPress(.space, phases: .down) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                action()
                return .handled
            }
    }
}

struct SessionControls: View {
    @State private var switchHovered = false
    @FocusState private var switchFocused: Bool
    @FocusState private var externalFocus: SessionPresentation.ExternalAction?
    @ObservedObject var model: VoyagerModel
    let compact: Bool
    let tight: Bool
    let colors: Palette

    private var subtitle: String {
        if model.terminating { return "Завершаем работу…" }
        if let activity = model.sessionActivity, model.pendingPreset == nil { return activity.title }
        if model.awaitingTimerResult { return "Ждём ответа службы…" }
        if let block = model.notice?.block { return block }
        if model.presentation.sessionHasError { return "Проверяем режим сна…" }
        if let warning = model.protectionWarning { return warning }
        if model.presentation.readingSleepMode || (model.state.mode == .normal && model.pendingPreset == nil) {
            if model.lidBehavior == .allowSleep { return "Без таймера, с открытой крышкой" }
            return "Без таймера, даже с закрытой крышкой"
        }
        return model.lidBehavior == .allowSleep ? "Только с открытой крышкой" : "Даже с закрытой крышкой"
    }

    @ViewBuilder private var modeDetail: some View {
        if let reduction = model.startThresholdReduction {
            StatusLine(text: reduction.reason, symbol: "exclamationmark.triangle", color: colors.warning)
        } else if model.sessionActivity == nil, !model.terminating, let block = model.notice?.block {
            StatusLine(text: block, symbol: "exclamationmark.triangle", color: colors.warning)
        } else if let warning = model.protectionWarning {
            let unplug = compact && model.state.battery.onBattery == false
            StatusLine(text: unplug ? "Отключение питания завершит сеанс" : warning,
                       symbol: SessionPresentation.protectionSymbol, color: colors.warning)
        } else if switchHovered || switchFocused, model.canToggle, !model.presentation.sessionHasError {
            Label(model.state.held ? "Завершить сеанс и разрешить сон" : model.startLabel(for: 0),
                  systemImage: model.state.held ? "stop.circle" : "infinity")
                .foregroundStyle(colors.secondary)
        } else {
            Text(subtitle).foregroundStyle(colors.secondary)
        }
    }

    private var switchHelp: String {
        if let pending = model.pendingPreset { return pending.title }
        if model.working || model.awaitingTimerResult { return subtitle }
        if let block = model.notice?.block { return block }
        return model.state.held ? "Завершить сеанс" : model.startLabel(for: 0)
    }

    private var switchHint: String {
        guard model.canToggle else { return model.pendingPreset?.title ?? subtitle }
        if let setup = model.setupHint() { return setup + ". " + subtitle + "." }
        if model.state.held {
            let action = model.presentation.sessionHasError
                ? "Выключение завершит сеанс. Проверяем режим сна."
                : (model.lidBehavior == .allowSleep ? "С закрытой крышкой сон разрешён. Выключение завершит сеанс."
                                                   : "Выключение завершит сеанс и разрешит сон.")
            return model.protectionWarning.map { action + " " + $0 } ?? action
        }
        if model.lidBehavior == .allowSleep { return "Без таймера. При закрытии крышки сон разрешён." }
        return "Начнётся сеанс без таймера, даже с закрытой крышкой."
    }

    @ViewBuilder private var modeLabel: some View {
        let title = Text("Не засыпать").font((compact ? Font.title3 : .title2).weight(.semibold))
        if compact {
            VStack(alignment: .leading, spacing: 3) {
                title
                modeDetail.font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 10) {
                title.fixedSize()
                if switchHovered || switchFocused || model.protectionWarning != nil || model.notice?.block != nil ||
                    model.sessionActivity != nil || model.terminating || model.awaitingTimerResult ||
                    model.presentation.sessionHasError {
                    modeDetail.font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var lidPicker: some View {
        let context = model.menuContext
        let selection = Binding(get: { model.lidBehavior }, set: { model.chooseLidBehavior($0, from: context) })
        return Picker("Когда не засыпать", selection: selection) {
            Text("Только с открытой крышкой").tag(LidBehavior.allowSleep)
                .help("Mac не уснёт от бездействия. С внешним монитором он может работать и с закрытой крышкой.")
            Text("Даже с закрытой крышкой").tag(LidBehavior.keepAwake)
                .help("Во время сеанса Mac продолжит работать и с закрытой крышкой.")
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .tint(colors.fill)
        .labelsHidden()
        .modifier(AdjustmentKeys { selection.wrappedValue = $0 ? .keepAwake : .allowSleep })
        .modifier(SettingsFocus(colors: colors, outset: 3))
        .frame(maxWidth: .infinity)
        .accessibilityHint(model.lidHint)
        .disabled(!model.canChangeLidBehavior)
        .id(model.finishedSessions)
    }

    private var modeSwitch: some View {
        let verticalInset: CGFloat = tight ? 2 : 5
        let context = model.menuContext
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Toggle(isOn: Binding(get: { model.state.held }, set: { desired in
            if desired != model.state.held { model.toggle(from: context) }
        })) {
            HStack(spacing: 10) {
                modeLabel
                Spacer(minLength: 0)
                if model.sessionActivity != nil && model.pendingPreset == nil {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
            }
            .accessibilityHidden(true)
        }
        .toggleStyle(.switch)
        .tint(colors.fill)
        // In the idle layout the first timer button already offers the same
        // action. During a session the switch is the only way to stop here.
        .focusable(model.state.held || NSApp.isFullKeyboardAccessEnabled)
        .focused($switchFocused)
        .focusEffectDisabled()
        .onKeyPress(.space, phases: .down) { key in
            guard key.modifiers.isEmpty, model.canToggle else { return .ignored }
            switchFocused = false
            model.toggle(from: context)
            return .handled
        }
        .controlSize(.large)
        .frame(minHeight: 30)
        .padding(.horizontal, 8)
        .padding(.vertical, verticalInset)
        .background(switchHovered && model.canToggle ? colors.control : .clear, in: shape)
        .overlay {
            if switchFocused && model.canToggle {
                shape.strokeBorder(colors.accent, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.toggle(from: context) }
        .onHover { switchHovered = $0 }
        .onDisappear { switchHovered = false }
        .accessibilityLabel("Не засыпать")
        .help(switchHelp)
        .accessibilityHint(switchHint)
        .disabled(!model.canToggle)
        .id(model.finishedSessions)
        .padding(.horizontal, -8)
        .padding(.vertical, -verticalInset)
    }

    private func choice(_ option: SessionPresentation.ExternalAction, detail: String,
                        blocked: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: blocked ? "shield.slash" : option.symbol).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title).font(.body.weight(.medium))
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(blocked ? colors.warning : colors.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(ActionButtonStyle(colors: colors, inset: tight ? 3 : 7, focused: externalFocus == option))
        .focusable()
        .focused($externalFocus, equals: option)
        .focusEffectDisabled()
        .onKeyPress(.space, phases: .down) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            action()
            return .handled
        }
        .padding(.horizontal, -8)
        .accessibilityLabel(option.title)
        .accessibilityHint(detail)
    }

    private var external: some View {
        let notice = model.notice
        let block = notice?.block ?? model.startProblem
        let transfer = block ?? "Без таймера, с защитой батареи при\u{00a0}\(model.sessionThreshold)%."
        return VStack(alignment: .leading, spacing: tight ? 2 : 5) {
            VStack(alignment: .leading, spacing: 3) {
                if let activity = model.activity {
                    HStack {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(activity.title)
                    }
                } else if let error = notice?.error {
                    StatusLine(text: error, symbol: "exclamationmark.triangle", color: colors.warning)
                } else {
                    Text("Выход из Voyager One не снимет запрет сна.")
                    if model.installation == .missing {
                        Text("Сначала потребуется установить службу.").foregroundStyle(colors.secondary)
                    } else if model.installation == .needsUpdate {
                        Text("Сначала потребуется обновить службу.").foregroundStyle(colors.secondary)
                    }
                }
            }
            .font(compact ? .callout : .body)
            .fixedSize(horizontal: false, vertical: true)

            // Low charge restricts taking over the session, never releasing the restriction.
            choice(.release, detail: "Mac снова сможет засыпать как обычно.", action: model.requestRelease)
                .disabled(!model.canChange)
            if model.lidBehavior == .keepAwake {
                Divider().padding(.leading, 26)
                choice(.transfer, detail: transfer, blocked: block != nil, action: model.takeOver)
                    .disabled(!model.canStart)
            } else {
                Text("Чтобы начать сеанс только с открытой крышкой, сначала разрешите сон.")
                    .font(.callout).foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func retry(_ text: String, title: String? = nil) -> some View {
        let checking = model.retryState == .checking
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let title {
                    Text(title).font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                Text(text).font(.body)
                    .foregroundStyle(title == nil ? colors.text : colors.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(action: model.retryCheck) {
                    // Keep the original label's footprint throughout the request.
                    Label("Проверить снова", systemImage: "arrow.clockwise")
                        .opacity(checking ? 0 : 1)
                }
                .controlSize(.large)
                .fixedSize()
                .keyboardAction(model.retryCheck)
                .disabled(checking || model.working || model.terminating || model.hasDialog)
                .accessibilityHidden(checking)
                // Keep progress readable even though the underlying button is disabled.
                .overlay {
                    if checking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).accessibilityLabel("Проверяем режим сна")
                            Text("Проверяем…").accessibilityHidden(true)
                        }
                        .foregroundStyle(colors.text)
                        .allowsHitTesting(false)
                    }
                }
                if let activity = model.sessionActivity {
                    ProgressView().controlSize(.small).accessibilityLabel(activity.title)
                } else if case .failed(let date) = model.retryState {
                    let time = date.formatted(.dateTime.hour().minute().second())
                    Text("Попытка в \(time)")
                        .accessibilityLabel("Последняя неудачная проверка в \(time)")
                        .font(.callout).monospacedDigit()
                        .foregroundStyle(colors.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var sessionOptions: some View {
        VStack(alignment: .leading, spacing: tight ? 4 : compact ? 6 : 14) {
            // Neither switch position is reliable until macOS answers.
            if model.presentation.readingSleepMode { modeLabel } else { modeSwitch }
            if !compact { lidPicker }
            TimerChoices(model: model, compact: compact, tight: tight, colors: colors,
                         pending: model.pendingPreset)
        }
        // Borrow two points from each outer gap only where we show the taller buttons.
        .padding(.vertical, compact ? -2 : 0)
    }

    @ViewBuilder var body: some View {
        switch model.state.mode {
        case .normal where model.installation == .unreachable, .external where model.installation == .unreachable:
            retry(model.connectionHint, title: model.connectionTitle)
        case .normal where model.installation == .otherUser, .external where model.installation == .otherUser:
            VStack(alignment: .leading, spacing: 7) {
                Text(model.installation.label).font(.headline)
                Text(model.state.interruptedSession ? VoyagerModel.ownerInstruction : model.serviceDetail)
                    .foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .external:
            VStack(alignment: .leading, spacing: tight ? 6 : 12) {
                if !compact { lidPicker }
                external
            }
        case .recovering:
            retry(model.state.error ?? "Ждём подтверждения от macOS.")
        case .otherClient:
            VStack(alignment: .leading, spacing: 7) {
                Text("Сеанс запущен в другой копии Voyager One").font(.headline)
                Text("Откройте её, чтобы изменить таймер или завершить сеанс.")
                    .foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .unknown:
            if let error = model.state.error {
                retry(error)
            } else {
                sessionOptions
                    .foregroundStyle(colors.secondary)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        case .normal, .active:
            // A press that promised an installation or update must never turn
            // into a direct start if another copy sets up the service mid-click.
            sessionOptions
                .id(model.installation)
        }
    }
}
