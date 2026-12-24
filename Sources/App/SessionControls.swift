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
    let colors: Palette
    let focused: Bool
    let hovered: Bool
    let updateHover: (Bool) -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        // A little space between adjacent selections and focus rings, without shrinking the hit area.
        let surface = shape.inset(by: 1.5)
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
                surface.fill(selected ? colors.fill : .clear)
                surface.fill((selected ? Color.black : colors.accent)
                    .opacity(configuration.isPressed ? 0.16 : hovered && enabled ? 0.08 : 0))
            }
            .overlay {
                if colors.contrast && selected { surface.strokeBorder(.white) }
                if pending || (enabled && focused) {
                    shape.inset(by: selected ? 0 : 1)
                        .strokeBorder(colors.accent, lineWidth: colors.contrast ? 3 : 2)
                    if selected { shape.inset(by: 1).strokeBorder(.white, lineWidth: 1.5) }
                }
            }
            .overlay(alignment: .bottom) {
                if selected && differentiate {
                    Capsule().fill(.white).frame(width: 16, height: 2).padding(.bottom, 4)
                        .allowsHitTesting(false)
                }
            }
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
            .onDisappear { focused = false }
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
            Text(tr("threshold.orPlugIn"))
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
    var restartEnd: String? = nil
    var compact = false
    let choose: () -> Void

    private func label(_ text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: restarting ? "arrow.clockwise" : "play.fill")
                .imageScale(restarting ? .medium : .small)
            Text(text)
        }
        .font(.callout.weight(.medium))
        .frame(minHeight: 28)
    }

    var body: some View {
        let title = restarting ? tr("timer.restart") + SessionPresentation.duration(minutes)
                               : SessionPresentation.repeatLabel(minutes)
        Button(action: choose) {
            if let restartEnd {
                let short = label(tr("timer.restartUntil", restartEnd))
                ViewThatFits(in: .horizontal) {
                    label(title + " · " + tr("time.untilLower") + restartEnd)
                    short
                    short.fontWidth(.condensed)
                }
                .monospacedDigit()
                .lineLimit(1)
                // Leave room for Space and the time difference, even before focus.
                .frame(maxWidth: compact ? 196 : 272)
            } else {
                label(title)
            }
        }
        .buttonStyle(ActionButtonStyle(colors: colors, inset: 0, focused: focused, prominent: !restarting))
        .fixedSize()
        .accessibilityLabel(title)
    }
}

private struct SpaceKey: View {
    let colors: Palette
    let compact: Bool
    var symbol = false

    var body: some View {
        Group {
            if symbol { Image(systemName: "space").frame(width: 17) }
            else { Text(tr("input.space")) }
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, compact ? 3 : 5)
        .frame(height: 18)
        .background(colors.control, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .fixedSize()
    }
}

/// Keep the action verb visible beside the shortcut, even in the status panel.
private struct ActionHint: View {
    let text: String
    let keyboard: Bool
    let compact: Bool
    let colors: Palette

    private func hint(symbol: Bool) -> some View {
        HStack(spacing: compact ? 4 : 6) {
            if keyboard { SpaceKey(colors: colors, compact: compact, symbol: symbol) }
            Text(text)
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            hint(symbol: false)
            hint(symbol: true).font(.subheadline.weight(.medium))
            hint(symbol: true).font(.subheadline.weight(.medium)).fontWidth(.condensed)
        }
        .lineLimit(1)
    }
}

private struct TimerChoices: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focusedPreset: Int?
    @State private var navigation = PresetNavigation()
    // A request can disable the row before SwiftUI publishes a Tab or arrow move.
    @State private var keyChoice: Int?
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

    private var comparingPresets: Bool { hoveredPreset != nil || focusedPreset != nil }

    private var inputTarget: PresetNavigation.Target? {
        let shortcut = model.presentation.selectedMinutes ?? model.repeatMinutes
        return navigation.target(focused: shortcutFocused ? shortcut : focusedPreset,
                                 hovered: shortcutHovered ? shortcut : hoveredPreset,
                                 canChoose: model.canChoose)
    }

    private enum Preview {
        case unlimited
        case until(String, start: String?)
        case change(SessionPresentation.EndChange, clock: String)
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
            return .unlimited
        }
        guard canPreview else { return nil }
        if let change = model.presentation.endChange(for: minutes, at: now, includingDay: true) {
            return .change(change, clock: SessionPresentation.projectedEnd(for: minutes, at: now))
        }
        // On a running timer the banner already shows an unchanged end.
        if case .pointer = target, model.presentation.deadline != nil { return nil }
        let start = model.showsEndTimeLabel ? SessionPresentation.projectedStart(for: minutes, at: now) : nil
        return .until(SessionPresentation.projectedEnd(for: minutes, at: now, includingDay: true), start: start)
    }

    private var disabledReason: String? {
        guard !model.canStart else { return nil }
        if model.showsTimerChoices { return model.activity?.title }
        return model.notice?.block ?? model.notice?.error ?? model.startProblem
    }

    private var heading: String {
        guard model.showsTimerChoices, model.installation == .ready else { return tr("timer.sessionDuration") }
        switch model.presentation.selectedMinutes {
        case nil: return tr("action.startSession")
        case 0: return tr("timer.set")
        default: return compact ? tr("timer.shortTitle") : tr("timer.change")
        }
    }

    private func destination(_ minutes: Int, at now: Date, showTime: Bool) -> Text {
        if minutes == 0 { return showTime ? Text(tr("timer.none")) : Text(Image(systemName: "infinity")) }
        let duration = Text(SessionPresentation.duration(minutes)).fontWeight(.semibold)
        guard showTime else { return duration }
        let end = SessionPresentation.projectedEnd(for: minutes, at: now, includingDay: true)
        return Text("\(duration) · \(tr("time.preposition")) \(end)")
    }

    private func inputPair(_ key: Int, _ pointer: Int, at now: Date, showTime: Bool, short: Bool = false) -> some View {
        HStack(spacing: compact ? 3 : 5) {
            SpaceKey(colors: colors, compact: compact)
            destination(key, at: now, showTime: showTime).foregroundStyle(colors.text)
            colors.line.frame(width: 1, height: 13).padding(.horizontal, compact ? 0 : 3)
            if short { Image(systemName: "cursorarrow") } else { Text(tr("input.click")) }
            destination(pointer, at: now, showTime: showTime).foregroundStyle(colors.text)
        }
        .font((compact ? Font.subheadline : .callout).weight(.medium))
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private func previewLabel(_ preview: Preview, keyboard: Bool, at now: Date) -> some View {
        switch preview {
        case .both(let key, let pointer):
            ViewThatFits(in: .horizontal) {
                if !compact { inputPair(key, pointer, at: now, showTime: true) }
                inputPair(key, pointer, at: now, showTime: false)
                inputPair(key, pointer, at: now, showTime: false, short: true)
            }
        case .unlimited:
            let label = model.presentation.deadline != nil ? model.presentation.actionLabel(for: 0) : tr("timer.none")
            ActionHint(text: label, keyboard: keyboard, compact: compact, colors: colors)
                .foregroundStyle(keyboard ? colors.text : colors.secondary)
        case .until(let end, let start):
            if keyboard { SpaceKey(colors: colors, compact: compact) }
            ViewThatFits(in: .horizontal) {
                if let start {
                    HStack(spacing: 4) {
                        if !keyboard { Image(systemName: "clock").padding(.trailing, 2) }
                        Text(start)
                        Text("–")
                        Text(end).fontWeight(.semibold).foregroundStyle(colors.text)
                    }
                }
                if keyboard {
                    Text(tr("time.untilLower") + end).foregroundStyle(colors.text)
                } else {
                    Label(tr("time.until") + end, systemImage: "clock")
                }
            }
        case .change(let change, let clock):
            if keyboard {
                SpaceKey(colors: colors, compact: compact,
                         symbol: compact && change.showsInterval && change.proposed != clock)
            }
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
                    if keyboard { Text(tr("time.preposition")) } else { Image(systemName: "clock") }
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
                    .fontWidth(usesDayPeriod || change.proposed != clock ? .condensed : .standard)
                    if change.proposed != clock {
                        HStack(spacing: 4) {
                            Text(clock).fontWeight(.semibold).foregroundStyle(colors.text)
                            Text(change.signedInterval)
                        }
                        .font(.subheadline.weight(.medium))
                        .fontWidth(.condensed)
                    }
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
            .font(.system(size: compact ? 8 : 10, weight: .semibold))
            .frame(width: compact ? 8 : 11)
            .accessibilityHidden(true)
    }

    // Emphasize the number without splitting the localized duration into separate labels.
    private func durationTitle(_ duration: String) -> some View {
        var title = AttributedString(duration)
        let unit = title.characters.firstIndex { !$0.isNumber } ?? title.endIndex
        title[..<unit].font = .system(size: compact ? 14 : 16, weight: .semibold, design: .rounded)
        return Text(title)
            .font((compact ? Font.subheadline : .callout).weight(.medium))
    }

    @ViewBuilder private func presetLabel(_ minutes: Int, selected: Bool, now: Date) -> some View {
        let duration = SessionPresentation.duration(minutes)
        VStack(spacing: compact ? 1 : 2) {
            if minutes == 0 {
                let hasCaption = selected || model.showsRemoveTimerLabel
                Image(systemName: "infinity")
                    .font((compact || hasCaption ? Font.title3 : .title).weight(.medium))
                    .frame(minHeight: 16)
                if hasCaption {
                    HStack(spacing: 2) {
                        if selected {
                            timerMark(restarting: false)
                            if !compact { Text(duration) }
                        } else {
                            Text(compact ? tr("timer.clearShort") : tr("timer.clear"))
                        }
                    }
                    .font(.subheadline)
                    // The checkmark replaces the caption without moving the symbol.
                    .frame(minHeight: 14)
                    .foregroundStyle(.secondary)
                }
            } else {
                let end = model.presetEnd(for: minutes, at: now)
                durationTitle(duration)
                if let end {
                    // When Restart carries its own forecast, leave the current end checked.
                    let restart = selected && comparingPresets && canPreview
                        ? model.presentation.restartPreview(for: inputTarget, at: now) : nil
                    HStack(spacing: compact ? (usesDayPeriod ? 1 : 2) : 3) {
                        if selected { timerMark(restarting: restart != nil) }
                        Text(restart ?? end)
                            .fontWidth(compact && usesDayPeriod ? .condensed : .standard)
                            .monospacedDigit()
                            .minimumScaleFactor(0.91)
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
        if minutes == 0, model.state.mode == .normal, model.canToggle { return model.untimedStartHint }
        guard canPreview else { return disabledReason ?? "" }
        if minutes == 0 {
            return model.presentation.deadline == nil ? "" : model.lidBehavior.removeTimerHint
        }
        let action = minutes == model.presentation.selectedMinutes ? tr("timer.restartHint") : tr("timer.startHint")
        let change = model.presentation.endChange(for: minutes, at: now)
        let end = SessionPresentation.projectedEnd(for: minutes, at: now, includingDay: true)
        let hint = tr("timer.endHint", action, end)
        guard let change else { return hint }
        let comparison = change.showsInterval ? ", " + change.spokenDifference : ""
        let current = model.presentation.deadline.map {
            SessionPresentation.timedText(change.current, endingAt: $0, at: now)
        } ?? change.current
        return tr("timer.compareHint", hint, current, comparison)
    }

    private func preset(_ minutes: Int, now: Date) -> some View {
        let presentation = model.presentation
        let selected = presentation.selectedMinutes == minutes
        let elapsed = selected && model.awaitingTimerResult
        let value = selected ? (elapsed ? tr("timer.timeUp") : presentation.endLabel(at: now)) : nil
        let requested = pending?.minutes == minutes
        let action = model.startLabel(for: minutes)
        let context = model.menuContext
        // A held click belongs to the command shown on mouse-down. Keep
        // keyboard focus outside the button so it survives a delayed reply.
        let enabled = model.canChoose(minutes)
        return ZStack {
            Button {
                model.choose(minutes, from: context)
            } label: {
                presetLabel(minutes, selected: selected, now: now)
                    .padding(.horizontal, 3)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: compact ? 46 : 50)
                    .contentShape(Rectangle())
            }
            .buttonStyle(DurationStyle(selected: selected && !elapsed, pending: requested, colors: colors,
                                       focused: focusedPreset == minutes,
                                       hovered: hoveredPreset == minutes) { inside in
                if inside { hoveredPreset = minutes }
                else if hoveredPreset == minutes { hoveredPreset = nil }
            })
            .disabled(!enabled)
            .id(context)
        }
        // Keep the new target eligible while the service answers. The previous
        // target must also survive until SwiftUI clears or moves its focus.
        .focusable(enabled || (requested && keyChoice == minutes) || (pending != nil && focusedPreset == minutes))
        .focused($focusedPreset, equals: minutes)
        .focusEffectDisabled()
        // Arrows move the preview. Only an explicit press starts or restarts a session.
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            guard model.canChooseDuration,
                  key.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            let forward = (key.key == .rightArrow) == (layoutDirection == .leftToRight)
            // Move in the same key loop as Tab so the very next event reaches
            // the new button. Keep the pending SwiftUI move for indirect input.
            if let next = navigation.move(from: minutes, forward: forward, canChoose: model.canChoose) {
                if let window = NSApp.currentEvent?.window,
                   let current = window.firstResponder as? NSView,
                   let neighbor = forward ? current.nextValidKeyView : current.previousValidKeyView,
                   neighbor !== current, window.makeFirstResponder(neighbor) {
                    navigation.reset()
                } else {
                    focusedPreset = next
                }
            }
            return .handled
        }
        .onKeyPress(.space, phases: .down) { key in
            guard key.modifiers.isEmpty, model.canChooseDuration else { return .ignored }
            // The button receiving Space already knows about a preceding Tab.
            let target = navigation.pending ?? minutes
            keyChoice = target
            model.choose(target, from: context)
            if !model.working { keyChoice = nil }
            return .handled
        }
        .help(disabledReason ?? action)
        .accessibilityLabel(action)
        .accessibilityHint(hint(for: minutes, at: now))
        .accessibilityAddTraits(selected && !elapsed ? .isSelected : [])
        .accessibilityValue(Text(value ?? ""), isEnabled: value != nil)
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

    private func isHighlighted(_ minutes: Int) -> Bool {
        (!model.awaitingTimerResult && minutes == model.presentation.selectedMinutes) ||
            minutes == pending?.minutes || (model.canStart && (minutes == focusedPreset || minutes == hoveredPreset))
    }

    private var presetSurface: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return shape.fill(colors.control.opacity(model.canStart || pending != nil ? 1 : 0.6))
            .overlay { if colors.contrast { shape.strokeBorder(colors.line) } }
    }

    @ViewBuilder private func restartHint(_ change: SessionPresentation.EndChange, keyboard: Bool) -> some View {
        if change.showsInterval {
            let difference = change.difference
            let text = compact ? change.signedInterval : difference.prefix(1).uppercased() + difference.dropFirst()
            ActionHint(text: text, keyboard: keyboard, compact: compact, colors: colors)
        } else if keyboard {
            SpaceKey(colors: colors, compact: compact)
        } else {
            Text(heading)
        }
    }

    private func choices(at now: Date) -> some View {
        let selected = model.presentation.selectedMinutes
        let showsRestart = (selected ?? 0) > 0 && model.showsTimerChoices
        let shortcut = showsRestart ? selected : model.repeatMinutes
        // Let two warnings fit without scrolling. Keep the full row for a clickable action.
        let reduction = model.startThresholdReduction
        let smallHeading = tight && shortcut == nil && reduction == nil
        let target = inputTarget
        let candidate = preview(target, at: now)
        let keyboard = if case .keyboard = target { true } else { false }
        let mixed = if case .both = candidate { true } else { false }
        // The checked preset names the current deadline. Put the new one on
        // Restart, unless the user is comparing a specific duration instead.
        let restart = showsRestart && canPreview && !comparingPresets
            ? selected.flatMap { model.presentation.endChange(for: $0, at: now, includingDay: true) } : nil
        let keepsHeading = shortcut == nil && reduction == nil && !mixed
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
                } else if compact, let block = model.notice?.block {
                    // There is no lower threshold to offer. Use the inactive heading
                    // for the next step so the lid choice is still available.
                    StatusLine(text: block, symbol: "exclamationmark.triangle", color: colors.warning)
                        .font(.callout)
                } else if keepsHeading || candidate == nil {
                    Text(heading)
                }
                if keepsHeading { Spacer(minLength: 0) }
                if let candidate {
                    Group {
                        if let restart { restartHint(restart, keyboard: keyboard) }
                        else { previewLabel(candidate, keyboard: keyboard, at: now) }
                    }
                    .monospacedDigit()
                    .foregroundStyle(colors.secondary)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .accessibilityHidden(true)
                } else if keepsHeading && !tight && model.showsEndTimeLabel {
                    // Explain the second row once. The pointer or keyboard preview
                    // takes over this space without moving the duration buttons.
                    Label(SessionPresentation.presetEndHeading(at: now), systemImage: "clock")
                        .font(.callout)
                        .foregroundStyle(colors.secondary)
                        .accessibilityHidden(true)
                }
                if let minutes = shortcut {
                    let context = model.menuContext
                    let activate = {
                        guard showsRestart ? model.presentation.selectedMinutes == minutes
                                           : model.repeatMinutes == minutes else { return }
                        model.choose(minutes, from: context)
                    }
                    Spacer(minLength: 0)
                    // A held click belongs to the original timer.
                    ZStack {
                        TimerShortcut(minutes: minutes, restarting: showsRestart, colors: colors,
                                      focused: shortcutFocused, restartEnd: restart?.proposed,
                                      compact: compact, choose: activate)
                            .id(context)
                    }
                    .keyboardAction(activate)
                    .focused($shortcutFocused)
                    .focusEffectDisabled()
                    .disabled(!model.canChoose(minutes))
                    .onHover { shortcutHovered = $0 }
                    .onDisappear { shortcutHovered = false }
                    .help(disabledReason ?? model.presentation.actionLabel(for: minutes))
                    .accessibilityHint(hint(for: minutes, at: now))
                }
            }
            .font(.body.weight(.medium))
            .frame(minHeight: smallHeading ? nil : compact ? 28 : 29)
            // The row survives when Restart or Repeat disappears. Clear its
            // focus here before SwiftUI hands Space to the unlimited preset.
            .onChange(of: shortcut) { _, next in
                if next == nil { shortcutFocused = false }
            }
            .onChange(of: model.finishedSessions) { _, _ in shortcutFocused = false }
            // Starting without a deadline is distinct from choosing how long to run.
            // Keep each timed command a button so the selected duration can still restart.
            HStack(spacing: compact ? 6 : 8) {
                preset(0, now: now)
                    .frame(width: compact ? 43 : 96)
                    .background(presetSurface)
                HStack(spacing: 0) {
                    ForEach(Voyager.presets.indices.dropFirst(), id: \.self) { index in
                        let minutes = Voyager.presets[index]
                        preset(minutes, now: now)
                            .overlay(alignment: .trailing) {
                                if index + 1 < Voyager.presets.count, !isHighlighted(minutes),
                                   !isHighlighted(Voyager.presets[index + 1]) {
                                    colors.line.frame(width: 1, height: compact ? 24 : 28)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                }
                .background(presetSurface)
            }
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
            // Mouse clicks can leave a Space hint on the newly started timer.
            // Keep the keyboard preview only for keyboard navigation.
            let target = navigation.focusAfterChoosing(minutes, focused: keyChoice ?? focusedPreset)
            let pointer = NSApp.currentEvent?.type == .leftMouseUp && !NSApp.isFullKeyboardAccessEnabled
            // The unlimited button becomes unavailable once the timer is removed.
            focusedPreset = pointer || minutes == 0 ? nil : target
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
            keyChoice = nil
            shortcutHovered = false
            hoveredPreset = nil
            shortcutFocused = false
            focusedPreset = nil
        }
        .onReceive(model.$activity) { activity in
            if activity == nil { keyChoice = nil }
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
            // A duration changes from editing this timer to starting a new
            // session. Retire that key target even with Keyboard Navigation on.
            if previous == .active, current == .normal {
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
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let filled = prominent && enabled
        let background = filled ? colors.fill : (enabled && hovered ? colors.control : .clear)
        configuration.label
            .foregroundStyle(filled ? .white : enabled ? colors.accent : colors.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, inset)
            .contentShape(Rectangle())
            .background {
                shape.fill(background)
                if filled && (hovered || configuration.isPressed) {
                    shape.fill(.black.opacity(configuration.isPressed ? 0.18 : 0.08))
                }
            }
            .overlay {
                if enabled && (focused || configuration.isPressed) {
                    shape.inset(by: filled ? 1.5 : 0)
                        .strokeBorder(filled ? .white : colors.accent,
                                      lineWidth: configuration.isPressed || colors.contrast ? 3 : 2)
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

private extension NSControl {
    // When another window disables this control, AppKit would otherwise
    // redirect the next Space to a timer, battery step or navigation button.
    func clearFocusIfDisabling(_ enabled: Bool) {
        if !enabled, let window, window.firstResponder === self {
            window.makeFirstResponder(nil)
        }
    }
}

/// Use equal segments across the full row. A checkmark keeps the selection legible
/// when macOS removes the accent color from an inactive window.
struct ConfirmedPicker<Value: Equatable>: NSViewRepresentable {
    let label: String
    let options: [(value: Value, title: String, help: String)]
    let selection: Value
    let colors: Palette
    var help: String? = nil
    var waiting = false
    // Return the confirmed value (including a rejected change), or nil while waiting for the service.
    let choose: (Value) -> Value?

    final class Control: NSSegmentedControl {
        override var isEnabled: Bool { willSet { clearFocusIfDisabling(newValue) } }
        var choose: ((Int) -> Int?)?
        private var pressedChoice: ((Int) -> Int?)?
        private weak var focusWindow: NSWindow?
        private let mark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        // AppKit centers a segment's image and title together. Reserve the same
        // width on unselected segments so the titles stay put as the check moves.
        private lazy var reservedSpace: NSImage? = mark.map { symbol in
            let blank = NSImage(size: symbol.size, flipped: false) { _ in true }
            blank.alignmentRect = symbol.alignmentRect
            return blank
        }
        private var confirmed = -1

        override var acceptsFirstResponder: Bool { isEnabled }
        override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

        func show(_ index: Int) {
            guard index != confirmed else { return }
            confirmed = index
            selectedSegment = index
            for segment in 0..<segmentCount {
                setImage(segment == index ? mark : reservedSpace, forSegment: segment)
            }
        }

        // A tracking loop can process a service reply before mouse-up.
        // Keep the command that belonged to the segment when it was pressed.
        override func mouseDown(with event: NSEvent) {
            let owner = window as? SessionWindow
            pressedChoice = choose
            defer {
                pressedChoice = nil
                owner?.finishPress(event)
            }
            super.mouseDown(with: event)
        }

        private func request(_ index: Int) {
            guard isEnabled, index != confirmed, (0..<segmentCount).contains(index),
                  let choose = pressedChoice ?? choose else { return }
            let hadFocus = window?.firstResponder === self
            // Multiple key events can arrive before SwiftUI's next update.
            if let accepted = choose(index) {
                show(accepted)
            } else if hadFocus, let window {
                // Clear focus before AppKit assigns Space to the next control.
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

        @objc func selectMode() {
            let proposed = selectedSegment
            // AppKit selects on mouse-up. Keep the last confirmed state while the service answers.
            selectedSegment = confirmed
            request(proposed)
        }

        override func keyDown(with event: NSEvent) {
            guard isEnabled, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  event.specialKey == .leftArrow || event.specialKey == .rightArrow else {
                super.keyDown(with: event)
                return
            }
            let forward = (event.specialKey == .rightArrow) == (userInterfaceLayoutDirection == .leftToRight)
            if !event.isARepeat { request(confirmed + (forward ? 1 : -1)) }
        }
    }

    func makeNSView(context: Context) -> Control {
        let control = Control(labels: options.map(\.title), trackingMode: .selectOne,
                              target: nil, action: #selector(Control.selectMode))
        control.target = control
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // The extra checkmark must not widen the surrounding Form when the
        // longest label is selected.
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: Control, context: Context) {
        control.setAccessibilityLabel(label)
        for (index, option) in options.enumerated() {
            if control.label(forSegment: index) != option.title {
                control.setLabel(option.title, forSegment: index)
            }
            control.setToolTip(option.help, forSegment: index)
        }
        control.choose = { index in
            guard let value = choose(options[index].value) else { return nil }
            return options.firstIndex { $0.value == value }
        }
        control.selectedSegmentBezelColor = NSColor(colors.fill)
        if let index = options.firstIndex(where: { $0.value == selection }) { control.show(index) }
        control.isEnabled = context.environment.isEnabled
        if !waiting { control.restoreFocusIfNeeded() }
        control.setAccessibilityHelp(help)
    }
}

/// Native pop-ups can dispatch the selected item after a poll has changed the
/// available commands. Retain the action bound to the menu that actually opened.
class SessionPopUpButton: NSPopUpButton, NSMenuDelegate {
    override var isEnabled: Bool { willSet { clearFocusIfDisabling(newValue) } }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    var choose: ((Int) -> Bool)?
    private var opened: ((Int) -> Bool)?
    private weak var focusWindow: NSWindow?

    override func mouseDown(with event: NSEvent) {
        let owner = window as? SessionWindow
        super.mouseDown(with: event)
        owner?.finishPress(event)
    }

    // While the menu tracks, AppKit handles navigation inside it. Once it
    // closes, a held key must not reopen it after Escape or a status change.
    static func isRepeatedOpeningKey(_ event: NSEvent) -> Bool {
        guard event.isARepeat, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else {
            return false
        }
        return event.charactersIgnoringModifiers == " " || event.specialKey == .downArrow || event.specialKey == .upArrow
    }

    override func keyDown(with event: NSEvent) {
        guard !Self.isRepeatedOpeningKey(event) else { return }
        super.keyDown(with: event)
    }

    func menuWillOpen(_ menu: NSMenu) { opened = choose }

    @objc func selectOption(_ item: NSMenuItem) {
        // AppKit selects the clicked row even when its command is stale.
        // Match keyboard selection to the checkmark until the model confirms a change.
        defer {
            if let confirmed = itemArray.first(where: { $0.state == .on }), confirmed !== selectedItem {
                select(confirmed)
            }
        }
        let action = opened ?? choose
        opened = nil
        guard isEnabled, item.isEnabled else { return }
        let hadFocus = window?.firstResponder === self
        // Clear focus before a pending request can move Space to the first preset.
        if action?(item.tag) == true, hadFocus, let window {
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

extension LidBehavior {
    var closingAction: String {
        self == .allowSleep ? tr("lid.sleepAllowed") : tr("lid.stayAwake")
    }
}

/// The lid choice and the session switch have separate hit areas in the popover.
struct PanelLidPicker: NSViewRepresentable {
    static var closingLabel: String { tr("lid.onClosing") }
    private static let modes: [LidBehavior] = [.allowSleep, .keepAwake]

    @ObservedObject var model: VoyagerModel
    let colors: Palette
    let showsAction: Bool

    private func title(for mode: LidBehavior) -> String {
        showsAction ? mode.closingAction : mode.title
    }

    final class Button: SessionPopUpButton {
        var shown: VoyagerModel.MenuContext?
    }

    func makeNSView(context: Context) -> Button {
        let button = Button(frame: .zero, pullsDown: false)
        button.autoenablesItems = false
        button.menu?.delegate = button
        button.isBordered = false
        if showsAction {
            button.alignment = .right
            button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        button.focusRingType = .exterior
        button.font = .preferredFont(forTextStyle: .callout)
        if let cell = button.cell as? NSPopUpButtonCell {
            cell.usesItemFromMenu = false
            cell.altersStateOfSelectedItem = false
            cell.menuItem = NSMenuItem(title: title(for: model.lidBehavior), action: nil, keyEquivalent: "")
        }
        for (index, mode) in Self.modes.enumerated() {
            let item = NSMenuItem(title: title(for: mode), action: #selector(Button.selectOption(_:)), keyEquivalent: "")
            item.tag = index
            item.target = button
            button.menu?.addItem(item)
        }
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        let shown = model.menuContext
        let enabled = model.canChangeLidBehavior && context.environment.isEnabled
        if button.shown?.lidTarget != shown.lidTarget || (!enabled && button.isEnabled) {
            button.menu?.cancelTracking()
        }
        button.shown = shown
        button.choose = { [model] index in
            guard Self.modes.indices.contains(index) else { return false }
            model.chooseLidBehavior(Self.modes[index], from: shown)
            return model.working
        }
        button.isEnabled = enabled
        if !model.working { button.restoreFocusIfNeeded() }
        button.toolTip = model.lidHint
        let current = title(for: shown.session.lid)
        button.cell?.setAccessibilityLabel(showsAction ? Self.closingLabel : tr("lid.menu"))
        button.setAccessibilityValue(current as NSString)
        button.setAccessibilityHelp(model.lidHint)
        (button.cell as? NSPopUpButtonCell)?.menuItem?.attributedTitle = NSAttributedString(
            string: current, attributes: [.foregroundColor: NSColor(enabled ? colors.accent : colors.secondary)])
        for (mode, item) in zip(Self.modes, button.itemArray) {
            let option = title(for: mode)
            if item.title != option { item.title = option }
            item.toolTip = mode.help
            item.isEnabled = enabled
            item.state = mode == shown.session.lid ? .on : .off
            if mode == shown.session.lid && button.selectedItem !== item { button.select(item) }
        }
    }
}

struct SessionControls: View {
    @State private var switchHovered = false
    @State private var lidHovered = false
    @FocusState private var switchFocused: Bool
    @FocusState private var retryFocused: Bool
    @FocusState private var externalFocus: SessionPresentation.ExternalAction?
    @ObservedObject var model: VoyagerModel
    let compact: Bool
    let tight: Bool
    let colors: Palette

    private var pendingLid: LidBehavior? {
        guard !model.terminating, case .request(.changeLidBehavior(let target)) = model.sessionActivity else {
            return nil
        }
        return target
    }

    private var subtitle: String {
        if model.terminating { return tr("activity.quit") }
        if let activity = model.sessionActivity, model.pendingPreset == nil { return activity.title }
        if model.awaitingTimerResult { return tr("activity.wait") }
        if let block = model.notice?.block { return block }
        if model.presentation.sessionHasError { return tr("activity.check") }
        if let warning = model.protectionWarning { return warning }
        if model.presentation.readingSleepMode || (model.state.mode == .normal && model.pendingPreset == nil) {
            return model.untimedDescription
        }
        return model.lidBehavior.title
    }

    @ViewBuilder private var modeDetail: some View {
        if let reduction = model.startThresholdReduction {
            StatusLine(text: reduction.reason, symbol: "exclamationmark.triangle", color: colors.warning)
        } else if model.sessionActivity == nil, !model.terminating, let block = model.notice?.block {
            StatusLine(text: block, symbol: "exclamationmark.triangle", color: colors.warning)
        } else {
            Text(subtitle).foregroundStyle(colors.secondary)
        }
    }

    private var switchHelp: String {
        if let pending = model.pendingPreset { return pending.title }
        if model.working || model.awaitingTimerResult { return subtitle }
        if let block = model.notice?.block { return block }
        return model.state.held ? tr("action.endSession") : model.startLabel(for: 0)
    }

    private var switchHint: String {
        guard model.canToggle else { return model.pendingPreset?.title ?? subtitle }
        if !model.state.held { return model.untimedStartHint }
        let action = model.presentation.sessionHasError
            ? tr("switch.checkHint")
            : (model.lidBehavior == .allowSleep ? tr("switch.openHint")
                                               : tr("switch.closedHint"))
        return model.protectionWarning.map { action + " " + $0 } ?? action
    }

    private var modeLabel: some View {
        Text(tr("switch.awake")).font((compact ? Font.title3 : .title2).weight(.semibold))
            .fixedSize()
    }

    @ViewBuilder private var switchAction: some View {
        if switchFocused || (switchHovered && !model.state.held) {
            ActionHint(text: switchHelp, keyboard: switchFocused, compact: compact, colors: colors)
                .foregroundStyle(colors.accent)
        } else {
            HStack(spacing: 5) {
                Image(systemName: model.state.held ? "stop.circle" : "infinity")
                Text(model.state.held ? switchHelp : tr("timer.none"))
            }
            .foregroundStyle(switchHovered ? colors.accent : colors.secondary)
        }
    }

    private struct SwitchRowStyle: ButtonStyle {
        let colors: Palette
        let hovered: Bool

        func makeBody(configuration: Configuration) -> some View {
            let fill = configuration.isPressed ? colors.accent.opacity(0.13) : hovered ? colors.control : .clear
            configuration.label.background(fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private var lidPicker: some View {
        var shown = model.menuContext
        let modes: [LidBehavior] = [.allowSleep, .keepAwake]
        return ConfirmedPicker(label: tr("lid.when"), options: modes.map { ($0, $0.title, $0.help) },
                               selection: model.lidBehavior, colors: colors, help: model.lidHint,
                               waiting: model.working) { mode in
            model.chooseLidBehavior(mode, from: shown)
            guard !model.working else { return nil }
            // Advance this control's command only after a synchronous preference change.
            if model.lidBehavior == mode { shown = model.menuContext }
            return model.lidBehavior
        }
        .controlSize(.large)
        .disabled(!model.canChangeLidBehavior || model.presentation.readingSleepMode)
        .id(model.finishedSessions)
    }

    private var modeSwitch: some View {
        let verticalInset: CGFloat = compact ? 0 : tight ? 2 : 5
        let context = model.menuContext
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let control = HStack(spacing: 8) {
            HStack(spacing: compact ? 6 : 10) {
                modeLabel
                Spacer(minLength: 0)
                if model.sessionActivity != nil && model.pendingPreset == nil && !(compact && pendingLid != nil) {
                    // The switch is disabled while its request is in flight, the indicator is active.
                    ProgressView().controlSize(.small).environment(\.isEnabled, true).accessibilityHidden(true)
                }
                if model.sessionStatusRow(compact: compact) == .toggle {
                    modeDetail.font(.callout).fixedSize(horizontal: false, vertical: true)
                } else if model.canToggle {
                    switchAction.font(.callout)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            Toggle(isOn: Binding(get: { model.state.held }, set: { desired in
                if desired != model.state.held { model.toggle(from: context) }
            })) { modeLabel }
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(colors.fill)
            .controlSize(.large)
            .accessibilityHint(switchHint)
        }
        .frame(minHeight: compact ? 28 : 30)
        .padding(.horizontal, 8)
        .padding(.vertical, verticalInset)
        .overlay {
            if switchFocused && model.canToggle {
                shape.strokeBorder(colors.accent, lineWidth: 2)
                    .padding(.vertical, compact ? -2 : 0)
                    .allowsHitTesting(false)
            }
        }
        .background {
            // The background catches clicks in the label, gaps and padding.
            // Keep drags, keyboard focus and accessibility on the switch itself.
            Button { model.toggle(from: context) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(SwitchRowStyle(colors: colors, hovered: switchHovered && model.canToggle))
            .focusable(false)
            .accessibilityHidden(true)
        }
        .onHover { switchHovered = $0 }
        .onDisappear { switchHovered = false }
        .help(switchHelp)
        .disabled(!model.canToggle)
        .id(context.toggleTarget)

        // Keep focus outside the mouse target. Replacing a focused switch
        // on a service reply would move Space to the first timer.
        return ZStack { control }
            .focusable(model.state.held || switchFocused || NSApp.isFullKeyboardAccessEnabled)
            .focused($switchFocused)
            .onDisappear { switchFocused = false }
            .focusEffectDisabled()
            .onChange(of: model.finishedSessions) { _, _ in switchFocused = false }
            .onKeyPress(.space, phases: .down) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                guard model.canToggle else { return .handled }
                switchFocused = false
                // The timer can expire before AppKit delivers Space to the
                // focused Stop row. Do not turn that press into a new start.
                model.toggle(from: context)
                return .handled
            }
            .padding(.horizontal, -8)
            .padding(.vertical, -verticalInset)
    }

    private func choice(_ option: SessionPresentation.ExternalAction, detail: String?,
                        blocked: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: blocked ? "shield.slash" : option.symbol).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title).font(.body.weight(.medium))
                    if let detail {
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(blocked ? colors.warning : colors.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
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
        .accessibilityHint(detail ?? "")
    }

    private var futureLid: some View {
        HStack(spacing: 6) {
            Text(tr("lid.future"))
                .font(.callout)
                .foregroundStyle(colors.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            lidMenu(showsAction: false)
        }
    }

    @ViewBuilder private var transferChoice: some View {
        if model.lidBehavior == .allowSleep {
            Text(tr("external.openHint"))
                .font(.callout).foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.top, tight ? 3 : 7)
        } else if let reduction = model.transferThresholdReduction {
            let menu = model.presentation.thresholdMenu
            // Keep the shortcut separate from the unavailable transfer command.
            VStack(alignment: .leading, spacing: 0) {
                choice(.transfer, detail: nil, blocked: true, action: model.takeOver)
                    .accessibilityHint(reduction.reason)
                    .disabled(true)
                ThresholdReductionRow(reduction: reduction, colors: colors) {
                    model.applyTransferReduction($0, from: menu)
                }
                .font(.callout)
            }
        } else {
            let block = model.notice?.block ?? model.startProblem
            let transfer = block ?? tr("external.transfer", model.sessionThreshold)
            choice(.transfer, detail: transfer, blocked: block != nil, action: model.takeOver)
                .disabled(!model.canStart)
        }
    }

    private var external: some View {
        let notice = model.notice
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
                    Text(tr("external.quit"))
                }
            }
            .font(compact ? .callout : .body)
            .fixedSize(horizontal: false, vertical: true)

            // Low charge restricts taking over the session, never releasing the restriction.
            choice(.release, detail: tr("external.allow"), action: model.requestRelease)
                .disabled(!model.canChange)
            Divider()
            futureLid
            // Reserve room for the reduction button. A shorter hint must not
            // move the lid pop-up or the release action under the pointer.
            transferChoice
                .frame(minHeight: tight ? nil : 59, alignment: .topLeading)
        }
        // A power or lid change can replace the focused action. AppKit would
        // otherwise send the next Space or arrow key to the battery menu.
        .onChange(of: model.canStart) { _, allowed in
            if !allowed, externalFocus == .transfer { externalFocus = nil }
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
                    Label(tr("action.retry"), systemImage: "arrow.clockwise")
                        .opacity(checking ? 0 : 1)
                }
                .controlSize(.large)
                .fixedSize()
                .keyboardAction(model.retryCheck)
                .focused($retryFocused)
                .onDisappear { retryFocused = false }
                .disabled(checking || model.working || model.terminating || model.hasDialog)
                .accessibilityHidden(checking)
                // Keep progress readable even though the underlying button is disabled.
                .overlay {
                    if checking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).accessibilityLabel(tr("status.checkSleep"))
                            Text(tr("retry.checking")).accessibilityHidden(true)
                        }
                        .foregroundStyle(colors.text)
                        .allowsHitTesting(false)
                    }
                }
                if let activity = model.sessionActivity {
                    ProgressView().controlSize(.small).accessibilityLabel(activity.title)
                } else if case .failed(let date) = model.retryState {
                    let time = date.formatted(.dateTime.hour().minute().second())
                    Text(tr("retry.at", time))
                        .accessibilityLabel(tr("retry.failedAt", time))
                        .font(.callout).monospacedDigit()
                        .foregroundStyle(colors.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func lidMenu(showsAction: Bool) -> some View {
        PanelLidPicker(model: model, colors: colors, showsAction: showsAction)
            .fixedSize(horizontal: !showsAction, vertical: false)
            .frame(height: 22)
            .overlay(alignment: .leading) {
                if showsAction {
                    Text(PanelLidPicker.closingLabel)
                        .font(.callout)
                        .foregroundStyle(colors.secondary)
                        .padding(.leading, 5)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .background {
                if lidHovered && model.canChangeLidBehavior {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(colors.control).padding(.horizontal, showsAction ? 0 : -5)
                        .allowsHitTesting(false)
                }
            }
            .onHover { lidHovered = $0 }
            .onDisappear { lidHovered = false }
            .padding(.horizontal, showsAction ? -5 : 0)
            .padding(.leading, showsAction ? 0 : -3)
    }

    // Keep an editable lid choice in place during battery warnings. When the
    // service can't verify the mode, its status still takes precedence.
    private var panelLid: some View {
        let showStatus = model.sessionStatusRow(compact: true) == .lid
        // Keep the AppKit control alive to restore keyboard focus after a reply.
        return ZStack(alignment: .leading) {
            lidMenu(showsAction: true)
                .disabled(showStatus)
                .allowsHitTesting(!showStatus)
                .opacity(showStatus ? 0 : 1)
                .accessibilityHidden(showStatus)
                .id(model.finishedSessions)
            if let pendingLid {
                HStack(spacing: 6) {
                    Text(PanelLidPicker.closingLabel)
                    Spacer(minLength: 0)
                    ProgressView().controlSize(.small)
                    Text(pendingLid == .allowSleep ? tr("activity.allowLidSleepShort") : tr("activity.keepAwakeShort"))
                        .fontWeight(.medium)
                        .foregroundStyle(colors.text)
                }
                .font(.callout)
                .foregroundStyle(colors.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(subtitle)
            } else if showStatus {
                modeDetail.font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var sessionOptions: some View {
        VStack(alignment: .leading, spacing: compact ? 0 : tight ? 4 : 14) {
            // Neither switch position is reliable until macOS answers.
            if model.presentation.readingSleepMode { modeLabel } else { modeSwitch }
            if compact { panelLid } else { lidPicker }
            TimerChoices(model: model, compact: compact, tight: tight, colors: colors,
                         pending: model.pendingPreset)
        }
        // Keep the timer and command rows in place when splitting the panel switch in two.
        .padding(.top, compact ? -8 : 0)
        .padding(.bottom, compact ? -2 : 0)
    }

    @ViewBuilder var body: some View {
        switch model.state.mode {
        case .normal where model.installation == .otherUser, .external where model.installation == .otherUser:
            VStack(alignment: .leading, spacing: 7) {
                Text(model.installation.label).font(.headline)
                Text(model.state.interruptedSession ? VoyagerModel.ownerInstruction : model.serviceDetail)
                    .foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .external:
            external.onDisappear { externalFocus = nil }
        case .recovering:
            retry(model.state.displayError ?? tr("retry.wait"))
        case .otherClient:
            VStack(alignment: .leading, spacing: 7) {
                let busy = model.presentation.busyWithoutDetails
                Text(busy ? tr("status.busyTitle") : tr("status.runningElsewhere"))
                    .font(.headline)
                Text(busy ? model.serviceDetail : tr("status.openOther"))
                    .foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .unknown:
            if let error = model.state.displayError {
                retry(error)
            } else {
                sessionOptions
                    .foregroundStyle(colors.secondary)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        case .normal, .active:
            sessionOptions
                .id(model.installation)
        }
    }
}
