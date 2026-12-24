import XCTest
#if SWIFT_PACKAGE
@testable import VoyagerCore
#endif

final class PresentationTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)

    func testVisibilityPreservesExistingMenuChoicesAndShowsDockByDefault() {
        XCTAssertTrue(AppVisibility().showInDock)
        XCTAssertEqual(AppVisibility().menuBar, .icon)
        for display in AppVisibility.MenuBarDisplay.allCases {
            let existing = AppVisibility(menuBar: display)
            XCTAssertEqual(existing.menuBar, display)
            let topOnly = existing.settingDock(false)
            XCTAssertFalse(topOnly.showInDock)
            XCTAssertEqual(topOnly.menuBar, display == .hidden ? .icon : display)
            XCTAssertEqual(topOnly.settingDock(true).menuBar, topOnly.menuBar)
            XCTAssertEqual(topOnly.settingDock(false), topOnly)
        }
    }

    func testIconLocationDescribesWhereToFindVoyagerAfterEachChange() {
        for display in [AppVisibility.MenuBarDisplay.icon, .countdown] {
            let both = AppVisibility(menuBar: display)
            XCTAssertEqual(both.iconLocation, "В строке меню и Dock")
            let menu = both.settingDock(false)
            XCTAssertEqual(menu.iconLocation, "Только в строке меню")
            let dock = menu.settingMenuBar(.hidden)
            XCTAssertEqual(dock.iconLocation, "Только в Dock")
            XCTAssertEqual(dock.settingDock(false).iconLocation, menu.iconLocation)
            XCTAssertEqual(dock.settingMenuBar(display).iconLocation, both.iconLocation)
        }
    }

    func testDockHintDescribesTheResultOfChangingVisibility() {
        let both = AppVisibility(menuBar: .countdown)
        XCTAssertEqual(both.dockHint, "Значок останется только в строке меню.")
        let onlyMenu = both.settingDock(false)
        XCTAssertEqual(onlyMenu.dockHint, "Значок появится в Dock и останется в строке меню.")
        let onlyDock = onlyMenu.settingMenuBar(.hidden)
        XCTAssertEqual(onlyDock.dockHint, "Значок переместится из Dock в строку меню.")
        XCTAssertEqual(onlyDock.settingDock(false).menuBar, .icon)
    }

    func testCountdownExplanationRemainsAvailableWithoutDock() {
        let clock = AppVisibility(menuBar: .countdown)
        XCTAssertTrue(clock.detail.contains("таймер"))
        XCTAssertEqual(clock.settingDock(false).detail, clock.detail)
        XCTAssertNotEqual(clock.settingDock(false).detail, AppVisibility(showInDock: false).detail)
    }

    func testIconHelpKeepsTheLastIconReachableBeforeAndDuringCountdown() {
        let both = AppVisibility(menuBar: .countdown)
        let menu = both.settingDock(false)
        let idle = SessionPresentation(state: Snapshot(mode: .normal))
        let manual = SessionPresentation(state: Snapshot(mode: .active))
        let timer = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: time.addingTimeInterval(60)))
        for session in [idle, manual, timer] {
            XCTAssertEqual(menu.settingsHint(for: session, at: time), "Если скрыть значок, он появится в Dock.")
            let dock = menu.settingMenuBar(.hidden)
            XCTAssertEqual(dock.settingsHint(for: session, at: time), dock.detail)
        }
        XCTAssertEqual(both.settingsHint(for: idle, at: time), both.detail)
        XCTAssertEqual(both.settingsHint(for: timer, at: time), AppVisibility().detail)
    }

    func testMissingCountdownTakesPriorityOverIconHelp() {
        for mode in [Mode.active, .otherClient] {
            let state = Snapshot(mode: mode, minutes: 15, endsAt: time.addingTimeInterval(60), error: "Нет данных.")
            let session = SessionPresentation(state: state)
            for dock in [false, true] {
                let visibility = AppVisibility(menuBar: .countdown, showInDock: dock)
                let hint = visibility.settingsHint(for: session, at: time)
                XCTAssertEqual(hint, visibility.detail(for: session, at: time))
                XCTAssertNotEqual(hint, visibility.detail)
            }
        }
    }

    func testDockDurationUsesTheConfirmedEndOnlyWhileOurTimerIsRunning() {
        let end = time.addingTimeInterval(450)
        var state = Snapshot(mode: .active, minutes: 15, endsAt: end)
        let timer = SessionPresentation(state: state)
        let label = "Таймер до " + end.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(timer.dockSessionTitle(at: time), label)
        XCTAssertEqual(timer.dockSessionTitle(at: end.addingTimeInterval(-1)), label)
        XCTAssertNil(timer.dockSessionTitle(at: end))
        state.lidBehavior = .allowSleep
        let open = SessionPresentation(state: state)
        XCTAssertEqual(open.dockSessionTitle(at: time), open.menuDescription)
        XCTAssertTrue(open.dockSessionTitle(at: time)?.contains(label) == true)
        XCTAssertNil(open.dockSessionTitle(at: end))
        state.error = "Нет данных."
        XCTAssertNil(SessionPresentation(state: state).dockSessionTitle(at: time))
        state.error = nil
        for mode in [Mode.external, .recovering, .normal, .unknown, .otherClient] {
            state.mode = mode
            XCTAssertNil(SessionPresentation(state: state).dockSessionTitle(at: time))
        }
        let manual = SessionPresentation(state: Snapshot(mode: .active))
        XCTAssertEqual(manual.dockSessionTitle(at: time), "Сеанс без таймера")
    }

    func testCountdownDetailExplainsMissingClockUntilSleepReadingReturns() throws {
        let end = time.addingTimeInterval(60)
        var state = Snapshot(mode: .active, minutes: 15, endsAt: end, error: "Нет данных.")
        let unverified = SessionPresentation(state: state)
        XCTAssertNil(unverified.menuCountdown(at: time))
        let title = try XCTUnwrap(unverified.timerTitle)
        for dock in [false, true] {
            let visibility = AppVisibility(menuBar: .countdown, showInDock: dock)
            XCTAssertEqual(visibility.detail(for: unverified, at: time),
                           title + ". Отсчёт скрыт, пока режим сна неизвестен.")
            XCTAssertEqual(visibility.detail(for: unverified, at: end), visibility.detail)
            for other in [visibility.settingMenuBar(.icon), visibility.settingMenuBar(.hidden)] {
                XCTAssertEqual(other.detail(for: unverified, at: time), other.detail)
            }
        }
        state.error = nil
        let resumed = SessionPresentation(state: state)
        let visibility = AppVisibility(menuBar: .countdown)
        XCTAssertEqual(resumed.menuCountdown(at: time), "01:00")
        XCTAssertEqual(visibility.detail(for: resumed, at: time), visibility.detail)
    }

    func testCountdownDetailDistinguishesAnotherCopyAndManualSessions() {
        let visibility = AppVisibility(menuBar: .countdown, showInDock: false)
        var state = Snapshot(mode: .otherClient, minutes: 15, endsAt: time.addingTimeInterval(60))
        for issue in [nil, "Нет данных."] {
            state.error = issue
            let session = SessionPresentation(state: state)
            XCTAssertNil(session.menuCountdown(at: time))
            XCTAssertEqual(visibility.detail(for: session, at: time), "Таймер запущен в другой копии Voyager One.")
        }
        state.minutes = 0
        state.endsAt = nil
        for mode in [Mode.active, .otherClient, .normal, .external, .recovering, .unknown] {
            state.mode = mode
            XCTAssertEqual(visibility.detail(for: SessionPresentation(state: state), at: time), visibility.detail)
        }
    }

    func testChangingEitherLocationAlwaysLeavesAnIcon() {
        for showInDock in [true, false] {
            for bar in AppVisibility.MenuBarDisplay.allCases {
                let initial = AppVisibility(menuBar: bar, showInDock: showInDock)
                XCTAssertTrue(initial.showInDock || initial.menuBar != .hidden)
                for display in AppVisibility.MenuBarDisplay.allCases {
                    let changed = initial.settingMenuBar(display)
                    XCTAssertEqual(changed.menuBar, display)
                    XCTAssertEqual(changed.showInDock, showInDock || display == .hidden)
                    XCTAssertEqual(changed.settingMenuBar(display), changed)
                }
            }
        }
    }

    func testCutoffAdviceUsesBatteryDataEvenWhenTheSleepSettingIsUnavailable() {
        var state = Snapshot(mode: .active, threshold: 20, battery: .unknown, error: "Ошибка чтения")
        XCTAssertNil(SessionPresentation(state: state).cutoffAdvice)
        for (charge, limit) in [(23, "от 25%"), (25, "от 25%"), (26, "от 30%"), (49, "50%"), (50, "50%")] {
            state.battery = Battery(onBattery: true, percent: charge)
            let view = SessionPresentation(state: state)
            XCTAssertEqual(view.cutoffAdvice, "Заряд \(charge)%. При пороге \(limit) сеанс завершится сразу.")
            XCTAssertNil(view.protectionWarning)
            XCTAssertNil(view.unplugWarning(at: 25))
        }
        state.battery.percent = 51
        XCTAssertNil(SessionPresentation(state: state).cutoffAdvice)
        state.battery = Battery(onBattery: false, percent: 18)
        let plugged = SessionPresentation(state: state)
        XCTAssertNil(plugged.cutoffAdvice)
        XCTAssertNil(plugged.protectionWarning)
        XCTAssertNotNil(plugged.unplugWarning(at: 20))
        XCTAssertNil(plugged.unplugWarning(at: 15))
        for mode in [Mode.normal, .recovering, .otherClient, .external, .unknown] {
            state.mode = mode
            state.battery.onBattery = false
            XCTAssertNil(SessionPresentation(state: state).unplugWarning(at: 20))
            state.battery.onBattery = true
            XCTAssertNil(SessionPresentation(state: state).cutoffAdvice)
        }
    }

    func testThresholdMenuInvalidatesOnlyWhenAWarningChangesOrTheSessionEnds() {
        var state = Snapshot(mode: .active, minutes: 15, endsAt: time, threshold: 25,
                             battery: Battery(onBattery: false, percent: 33))
        func menu() -> SessionPresentation.ThresholdMenu { SessionPresentation(state: state).thresholdMenu }
        let plugged = menu()
        XCTAssertEqual(plugged.label(for: 35), "35%")
        state.battery.onBattery = true
        let battery = menu()
        XCTAssertNotEqual(battery, plugged)
        XCTAssertEqual(battery.label(for: 30), "30%")
        XCTAssertEqual(battery.label(for: 35), "35% — завершить сеанс")
        state.endsAt = time.addingTimeInterval(0.001)
        state.battery.percent = 32
        XCTAssertEqual(menu(), battery)
        state.battery.percent = 30
        XCTAssertNotEqual(menu(), battery)
        XCTAssertEqual(menu().label(for: 30), "30% — завершить сеанс")
        state.battery.onBattery = false
        XCTAssertEqual(menu(), plugged)
        state.mode = .normal
        XCTAssertNotEqual(menu(), plugged)
        state.battery.onBattery = true
        XCTAssertEqual(menu().label(for: 30), "30% — запуск недоступен")
        state.mode = .external
        XCTAssertEqual(menu().label(for: 30), "30% — передача недоступна")
    }

    func testThresholdMenuIncludesOnlyTheCurrentCutoffBetweenPresets() {
        let battery = Battery(onBattery: true, percent: 22)
        var view = SessionPresentation(state: Snapshot(mode: .normal, battery: battery), preferredThreshold: 23)
        let saved = view.thresholdMenu
        XCTAssertEqual(saved.levels, [10, 15, 20, 23, 25, 30, 35, 40, 45, 50])
        XCTAssertEqual(saved.firstWarning, 23)
        XCTAssertNil(saved.warning(for: 20))
        view.preferredThreshold = 24
        XCTAssertNotEqual(saved, view.thresholdMenu)
        let active = Snapshot(mode: .active, threshold: 21, battery: battery)
        let live = SessionPresentation(state: active, preferredThreshold: 23).thresholdMenu
        XCTAssertEqual(live.levels, [10, 15, 20, 21, 25, 30, 35, 40, 45, 50])
        XCTAssertEqual(live.firstWarning, 25)
        for level in [9, 20, 50, 51] {
            view.preferredThreshold = level
            XCTAssertEqual(view.thresholdMenu.levels, SessionPresentation.thresholdOptions)
        }
    }

    func testThresholdMenuCannotBeReusedAcrossIdenticalSessions() {
        let state = Snapshot(mode: .active, minutes: 15, endsAt: time, threshold: 20,
                             battery: Battery(onBattery: true, percent: 23))
        let old = SessionPresentation(state: state, thresholdRevision: 1).thresholdMenu
        let current = SessionPresentation(state: state, thresholdRevision: 2).thresholdMenu
        XCTAssertEqual(old.label(for: 25), current.label(for: 25))
        XCTAssertNotEqual(old, current)
        XCTAssertEqual(current, SessionPresentation(state: state, thresholdRevision: 2).thresholdMenu)
    }

    func testThresholdMenuMatchesProtectionAtEverySelectableLevel() {
        for charge in 0...100 {
            for source: Bool? in [true, false, nil] {
                let battery = Battery(onBattery: source, percent: charge)
                let menu = SessionPresentation(state: Snapshot(mode: .active, battery: battery)).thresholdMenu
                for level in SessionPresentation.thresholdOptions {
                    let warning = battery.low(at: level) ? " — завершить сеанс" : ""
                    XCTAssertEqual(menu.label(for: level), "\(level)%" + warning)
                }
            }
        }
    }

    func testThresholdStepDistinguishesStoppingFromLosingStartOrTransfer() {
        for (mode, warning) in [(Mode.active, "Сеанс завершится сразу"),
                                (.normal, "Запуск будет недоступен"),
                                (.external, "Передача управления будет недоступна")] {
            let state = Snapshot(mode: mode, battery: Battery(onBattery: true, percent: 25))
            let view = SessionPresentation(state: state)
            XCTAssertNil(view.thresholdStepWarning(at: 20))
            XCTAssertEqual(view.thresholdStepWarning(at: 25), warning)
            XCTAssertEqual(view.thresholdStepWarning(at: 30), warning)
        }
    }

    func testThresholdStepDistinguishesUnpluggingFromImmediateStop() {
        var state = Snapshot(mode: .active, threshold: 20, battery: Battery(onBattery: false, percent: 24))
        let plugged = SessionPresentation(state: state)
        XCTAssertNil(plugged.thresholdStepWarning(at: 20))
        XCTAssertEqual(plugged.thresholdStepWarning(at: 25), plugged.unplugWarning(at: 25))
        XCTAssertNotNil(plugged.thresholdStepWarning(at: 25))
        XCTAssertEqual(plugged.thresholdMenu.label(for: 25), "25%")
        state.mode = .normal
        XCTAssertNil(SessionPresentation(state: state).thresholdStepWarning(at: 25))
        state.mode = .active
        for reading in [Battery(onBattery: nil, percent: 24), Battery(onBattery: true), .unknown] {
            state.battery = reading
            XCTAssertNil(SessionPresentation(state: state).thresholdStepWarning(at: 25))
        }
    }

    func testInterruptedSessionIsNotAttributedToAnotherApplicationInTheMenuBar() {
        let external = SessionPresentation(state: Snapshot(mode: .external))
        let interrupted = SessionPresentation(state: Snapshot(mode: .external, message: "Предыдущий сеанс прерван."))
        XCTAssertEqual(external.menuDescription(at: time), "Сон отключён вне Voyager One")
        XCTAssertTrue(interrupted.menuDescription(at: time).contains("прерван"))
        XCTAssertTrue(interrupted.menuDescription(at: time).lowercased().contains("сон отключён"))
        XCTAssertFalse(interrupted.menuDescription(at: time).contains("вне Voyager"))
    }

    func testInterruptedSessionIsVisibleBeforeOpeningTheMenu() {
        let session = SessionPresentation(state: Snapshot(mode: .external, message: "Предыдущий сеанс прерван."))
        XCTAssertEqual(session.externalContext, "Сеанс прерван")
        XCTAssertEqual(session.scene, .sunrise)
        XCTAssertEqual(session.headline, "Сон отключён")
        XCTAssertEqual(session.menuSymbol(at: time), "exclamationmark.circle")
        XCTAssertNil(session.menuCountdown(at: time))
        let external = SessionPresentation(state: Snapshot(mode: .external))
        XCTAssertEqual(external.externalContext, "Вне Voyager One")
        XCTAssertEqual(external.menuSymbol(at: time), "sun.max.fill")
        for mode: Mode in [.normal, .active, .otherClient, .recovering, .unknown] {
            XCTAssertNil(SessionPresentation(state: Snapshot(mode: mode, message: "Сеанс прерван.")).externalContext)
        }
    }

    func testExternalPowerErrorKeepsTheSleepStatusInTheMenuTooltip() {
        let error = "Нет связи со службой."
        for message: String? in [nil, "Сеанс прерван."] {
            let session = SessionPresentation(state: Snapshot(mode: .external, message: message, error: error))
            XCTAssertEqual(session.menuDescription(at: time), session.externalStatus + ". " + error)
            XCTAssertEqual(session.menuSymbol(at: time), "exclamationmark.circle")
        }
    }

    func testStartingTimerReportsTheChosenDurationWithoutAnUnconfirmedDeadline() {
        for minutes in Voyager.presets {
            let activity = SessionActivity.request(.begin(minutes: minutes, threshold: 25, takeOver: false))
            let name = minutes == 0 ? "без таймера" : SessionPresentation.duration(minutes)
            XCTAssertTrue(activity.title.contains(name))
            XCTAssertFalse(activity.title.contains("до "))
            XCTAssertFalse(activity.title.contains("Сон отключён"))
        }
    }

    func testLidProgressNamesTheRequestedActionWhileTheTimerStaysConfirmed() {
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: time.addingTimeInterval(201)))
        let allow = SessionActivity.request(.changeLidBehavior(.allowSleep))
        let prevent = SessionActivity.request(.changeLidBehavior(.keepAwake))
        XCTAssertEqual(allow.title, "Разрешаем сон при закрытии крышки…")
        XCTAssertEqual(prevent.title, "Отключаем сон при закрытии крышки…")
        XCTAssertNil(session.pendingPreset(for: allow))
        XCTAssertNil(session.pendingPreset(for: prevent))
        XCTAssertEqual(session.selectedMinutes, 15)
    }

    func testPendingChoiceNeverReplacesTheConfirmedTimer() throws {
        let start = SessionPresentation(state: Snapshot(mode: .normal))
        let end = time.addingTimeInterval(201)
        let active = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: end))
        for minutes in Voyager.presets {
            let action = SessionActivity.request(.begin(minutes: minutes, threshold: 25, takeOver: false))
            let initial = try XCTUnwrap(start.pendingPreset(for: action))
            XCTAssertEqual(initial.minutes, minutes)
            XCTAssertEqual(initial.title, action.title)
            XCTAssertNil(start.selectedMinutes)
            let pending = try XCTUnwrap(active.pendingPreset(for: action))
            XCTAssertEqual(pending.minutes, minutes)
            switch minutes {
            case 0: XCTAssertEqual(pending.title, "Снимаем таймер…")
            case 15: XCTAssertEqual(pending.title, "Перезапускаем таймер на 15 мин…")
            default: XCTAssertEqual(pending.title, action.title)
            }
            XCTAssertEqual(active.selectedMinutes, 15)
            XCTAssertEqual(active.deadline, end)
        }
    }

    func testDurationEditShowsProgressOnlyForItsOwnersActiveSession() throws {
        let end = time.addingTimeInterval(190)
        for minutes in Voyager.presets {
            let edit = SessionActivity.request(.changeDuration(minutes: minutes))
            let active = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: end))
            let pending = try XCTUnwrap(active.pendingPreset(for: edit))
            XCTAssertEqual(pending.minutes, minutes)
            XCTAssertEqual(active.deadline, end)
            XCTAssertEqual(active.selectedMinutes, 15)
            switch minutes {
            case 0: XCTAssertEqual(pending.title, "Снимаем таймер…")
            case 15: XCTAssertEqual(pending.title, "Перезапускаем таймер на 15 мин…")
            default: XCTAssertTrue(pending.title.contains(SessionPresentation.duration(minutes)))
            }
            for mode in [Mode.normal, .otherClient, .external, .unknown, .recovering] {
                XCTAssertNil(SessionPresentation(state: Snapshot(mode: mode)).pendingPreset(for: edit))
            }
        }
    }

    func testOnlyOurSessionStartShowsProgressInTheDurationRow() {
        let start = SessionActivity.request(.begin(minutes: 30, threshold: 20, takeOver: false))
        for mode: Mode in [.external, .unknown, .otherClient, .recovering] {
            XCTAssertNil(SessionPresentation(state: Snapshot(mode: mode)).pendingPreset(for: start))
        }
        let idle = SessionPresentation(state: Snapshot(mode: .normal))
        let others: [SessionActivity?] = [nil, .remove, .request(.threshold(20)),
            .request(.status), .request(.stop), .request(.allowExternalSleep),
            .request(.begin(minutes: 0, threshold: 20, takeOver: true))]
        for action in others { XCTAssertNil(idle.pendingPreset(for: action)) }
    }

    func testTimerComparisonUsesRemainingTimeAndCrossesMidnight() throws {
        let start = try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 10, second: 20, of: time))
        let deadline = start.addingTimeInterval(40 * 60)
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 60, endsAt: deadline))
        let earlier = try XCTUnwrap(session.endChange(for: 15, at: start))
        XCTAssertEqual(earlier.current, deadline.formatted(date: .omitted, time: .shortened))
        XCTAssertEqual(earlier.proposed, SessionPresentation.projectedEnd(for: 15, at: start))
        XCTAssertEqual(earlier.minutes, -25)
        XCTAssertEqual(earlier.difference, "на 25 мин раньше")
        XCTAssertEqual(earlier.signedInterval, "−25 мин")
        XCTAssertTrue(earlier.spokenDifference.contains("25 минут"))
        let later = try XCTUnwrap(session.endChange(for: 120, at: start))
        XCTAssertEqual(later.minutes, 80)
        XCTAssertEqual(later.proposed, SessionPresentation.projectedEnd(for: 120, at: start))
        XCTAssertEqual(later.difference, "на 1 ч 20 мин позже")
        XCTAssertEqual(later.signedInterval, "+1 ч 20 мин")
        XCTAssertTrue(later.spokenDifference.contains("1 час"))
        XCTAssertEqual(session.endChange(for: 60, at: start)?.minutes, 20)
        XCTAssertEqual(session.endChange(for: 60, at: start.addingTimeInterval(60))?.minutes, 21)
        XCTAssertEqual(session.deadline, deadline)
    }

    func testSpokenTimeChangesUseTheRussianAccusativeAfterThePreposition() {
        for (minutes, expected) in [(1, "1 минуту"), (11, "11 минут"), (21, "21 минуту"),
                                    (22, "22 минуты"), (41, "41 минуту"), (81, "1 час 21 минуту")] {
            for sign in [-1, 1] {
                let change = SessionPresentation.EndChange(current: "", proposed: "", minutes: sign * minutes)
                let spoken = change.spokenDifference.replacingOccurrences(of: ",", with: "")
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                XCTAssertEqual(spoken, "на " + expected + (sign < 0 ? " раньше" : " позже"))
            }
        }
    }

    func testTimerPreviewAvoidsDuplicateOrMisleadingMinuteDifferences() throws {
        let start = try XCTUnwrap(Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: time))
        let target = start.addingTimeInterval(900)
        func change(offset: TimeInterval) -> SessionPresentation.EndChange? {
            let state = Snapshot(mode: .active, minutes: 30, endsAt: target.addingTimeInterval(offset))
            return SessionPresentation(state: state).endChange(for: 15, at: start)
        }
        XCTAssertNil(change(offset: 0))
        XCTAssertNil(change(offset: 59.9))
        XCTAssertFalse(try XCTUnwrap(change(offset: -0.01)).showsInterval)
        XCTAssertFalse(try XCTUnwrap(change(offset: 60)).showsInterval)
        XCTAssertTrue(try XCTUnwrap(change(offset: 120)).showsInterval)
        let remainingHour = Snapshot(mode: .active, minutes: 120, endsAt: start.addingTimeInterval(3600))
        XCTAssertEqual(SessionPresentation(state: remainingHour).endChange(for: 120, at: start)?.difference,
                       "на 1 ч позже")
    }

    func testTimerPreviewOnlyComparesOurConfirmedRunningTimer() {
        let end = time.addingTimeInterval(600)
        for mode: Mode in [.normal, .unknown, .recovering, .external, .otherClient] {
            let session = SessionPresentation(state: Snapshot(mode: mode, minutes: 15, endsAt: end))
            XCTAssertNil(session.endChange(for: 30, at: time))
        }
        let manual = SessionPresentation(state: Snapshot(mode: .active))
        XCTAssertNil(manual.endChange(for: 30, at: time))
        let failed = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: end, error: "Нет связи."))
        XCTAssertNil(failed.endChange(for: 30, at: time))
        let active = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: end))
        XCTAssertNil(active.endChange(for: 0, at: time))
        XCTAssertNil(active.endChange(for: 30, at: end))
    }

    func testRestartPreviewOnlyAddsASecondTimeWhenTheVisibleMinuteChanges() throws {
        let start = try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 50, second: 0, of: time))
        let active = SessionPresentation(state: Snapshot(mode: .active, minutes: 15,
                                                        endsAt: start.addingTimeInterval(900)))
        XCTAssertFalse(active.restartChangesDisplayedEnd(at: start))
        XCTAssertFalse(active.restartChangesDisplayedEnd(at: start.addingTimeInterval(59)))
        XCTAssertTrue(active.restartChangesDisplayedEnd(at: start.addingTimeInterval(60)))
        XCTAssertFalse(active.restartChangesDisplayedEnd(at: start.addingTimeInterval(900)))
        for mode: Mode in [.normal, .active] {
            XCTAssertFalse(SessionPresentation(state: Snapshot(mode: mode)).restartChangesDisplayedEnd(at: start))
        }
    }

    func testServiceAndSessionActionsHaveDistinctProgressDescriptions() {
        let actions: [SessionActivity] = [.remove, .request(.stop),
            .request(.begin(minutes: 0, threshold: 30, takeOver: true)),
            .request(.begin(minutes: 0, threshold: 30, takeOver: false)),
            .request(.allowExternalSleep), .request(.threshold(30)), .request(.status)]
        XCTAssertEqual(Set(actions.map(\.title)).count, actions.count)
        XCTAssertTrue(SessionActivity.request(.threshold(35)).title.contains("35%"))
        XCTAssertTrue(SessionActivity.request(.stop).title.contains("Завершаем"))
    }

    func testUnknownIsNotPresentedAsAllowedOrOn() {
        let loading = SessionPresentation(state: Snapshot())
        XCTAssertEqual(loading.scene, .neutral)
        XCTAssertFalse(loading.canControl)
        XCTAssertEqual(loading.headline, "Проверка…")
        let failed = SessionPresentation(state: Snapshot(error: "Не удалось проверить питание."))
        XCTAssertEqual(failed.scene, .neutral)
        XCTAssertEqual(failed.headline, "Нет данных")
        XCTAssertEqual(failed.menuDescription, failed.state.error)
        XCTAssertEqual(failed.statusSymbol, "exclamationmark.circle")
    }

    func testOnlyAnUnansweredSleepReadUsesTheLoadingLayout() {
        for battery in [Battery.unknown, Battery(onBattery: true, percent: 31)] {
            let waiting = SessionPresentation(state: Snapshot(battery: battery))
            XCTAssertTrue(waiting.readingSleepMode)
            XCTAssertFalse(waiting.canControl)
            XCTAssertNil(waiting.deadline)
            XCTAssertNil(waiting.selectedMinutes)
            let error = SessionPresentation(state: Snapshot(battery: battery, error: "Нет данных"))
            XCTAssertFalse(error.readingSleepMode)
            XCTAssertEqual(error.headline, "Нет данных")
        }
        for mode: Mode in [.normal, .active, .external, .otherClient, .recovering] {
            XCTAssertFalse(SessionPresentation(state: Snapshot(mode: mode)).readingSleepMode)
        }
    }

    func testNightAndManualModeDoNotConfuseInfinityWithOff() {
        let normal = SessionPresentation(state: Snapshot(mode: .normal))
        XCTAssertEqual(normal.scene, .night)
        XCTAssertNil(normal.selectedMinutes)
        XCTAssertEqual(normal.headline, "Сон разрешён")
        let manual = SessionPresentation(state: Snapshot(mode: .active))
        XCTAssertEqual(manual.scene, .sunrise)
        XCTAssertEqual(manual.selectedMinutes, 0)
        XCTAssertNil(manual.endLabel)
        XCTAssertTrue(manual.canControl)
        XCTAssertEqual(manual.actionLabel(for: 15), "Запустить на 15 мин")
    }

    func testInfinityOnlyOffersAnActionWhenItCanChangeTheSession() {
        let idle = SessionPresentation(state: Snapshot(mode: .normal))
        let manual = SessionPresentation(state: Snapshot(mode: .active, minutes: 0))
        let timer = SessionPresentation(state: Snapshot(mode: .active, minutes: 15))
        XCTAssertEqual(idle.actionLabel(for: 0), "Включить без таймера")
        XCTAssertEqual(manual.actionLabel(for: 0), "Без таймера")
        XCTAssertEqual(timer.actionLabel(for: 0), "Продолжить без таймера")
        XCTAssertEqual(timer.actionLabel(for: 15), "Перезапустить на 15 мин")
    }

    func testExternalAndOtherClientAreDistinctFromManagedSessions() {
        let external = SessionPresentation(state: Snapshot(mode: .external))
        XCTAssertTrue(external.canControl)
        XCTAssertEqual(external.scene, .sunrise)
        XCTAssertNil(external.selectedMinutes)
        XCTAssertTrue(external.menuDescription.contains("вне"))
        let other = SessionPresentation(state: Snapshot(mode: .otherClient, minutes: 60, endsAt: time))
        XCTAssertEqual(other.scene, .sunrise)
        XCTAssertEqual(other.deadline, time)
        XCTAssertNil(other.selectedMinutes)
        XCTAssertFalse(other.canControl)
        XCTAssertTrue(other.menuDescription.contains("другая копия"))
    }

    func testRecoveryIsDistinctFromForeignLocksAndRequiresConfirmationOnQuit() {
        let state = Snapshot(mode: .recovering, error: "Ждём подтверждения от macOS.")
        let presentation = SessionPresentation(state: state)
        XCTAssertEqual(presentation.scene, .neutral)
        XCTAssertEqual(presentation.headline, "Завершаем сеанс")
        XCTAssertEqual(presentation.menuDescription, state.error)
        XCTAssertFalse(presentation.canControl)
        XCTAssertNil(presentation.selectedMinutes)
        XCTAssertNil(presentation.deadline)
        XCTAssertTrue(state.needsStopBeforeQuit)
        XCTAssertTrue(Snapshot(mode: .active).needsStopBeforeQuit)
        for mode: Mode in [.normal, .unknown, .external, .otherClient] {
            XCTAssertFalse(Snapshot(mode: mode).needsStopBeforeQuit)
        }
    }

    func testFailedPowerReadingDoesNotPromiseSleepIsDisabled() {
        for mode: Mode in [.active, .otherClient] {
            var state = Snapshot(mode: mode, minutes: 60, endsAt: time, error: "Не удалось прочитать настройки питания.")
            let timer = SessionPresentation(state: state)
            XCTAssertEqual(timer.scene, .neutral)
            XCTAssertEqual(timer.deadline, time)
            XCTAssertEqual(timer.timerTitle, "Таймер до " + time.formatted(date: .omitted, time: .shortened))
            XCTAssertEqual(timer.menuDescription, state.error)
            XCTAssertEqual(timer.canControl, mode == .active)
            state.endsAt = nil
            let manual = SessionPresentation(state: state)
            XCTAssertEqual(manual.headline, "Сеанс активен")
            state.error = nil
            XCTAssertEqual(SessionPresentation(state: state).scene, .sunrise)
            XCTAssertEqual(SessionPresentation(state: state).headline, "Сон отключён")
        }
    }

    func testTimerPreviewIdentifiesTheInputAndMergesMatchingDestinations() {
        let navigation = PresetNavigation()
        XCTAssertNil(navigation.target(focused: nil, hovered: nil))
        XCTAssertEqual(navigation.target(focused: nil, hovered: 60), .pointer(60))
        XCTAssertEqual(navigation.target(focused: 15, hovered: nil), .keyboard(15))
        XCTAssertEqual(navigation.target(focused: 30, hovered: 30), .keyboard(30))
        XCTAssertEqual(navigation.target(focused: 0, hovered: 0), .keyboard(0))
    }

    func testHoverAndSpaceCanLeadToDifferentTimers() {
        let navigation = PresetNavigation()
        for key in Voyager.presets {
            for pointer in Voyager.presets where pointer != key {
                XCTAssertEqual(navigation.target(focused: key, hovered: pointer), .both(keyboard: key, pointer: pointer))
                XCTAssertEqual(navigation.keyboardTarget(key), key)
            }
        }
    }

    func testUnavailableTimersLeaveNoMisleadingPreview() {
        var navigation = PresetNavigation()
        let timed = { (minutes: Int) in minutes > 0 }
        XCTAssertEqual(navigation.target(focused: 0, hovered: 30, canChoose: timed), .pointer(30))
        XCTAssertEqual(navigation.target(focused: 15, hovered: 0, canChoose: timed), .keyboard(15))
        _ = navigation.move(from: 15, forward: true, canChoose: timed)
        XCTAssertNil(navigation.target(focused: 15, hovered: 0) { _ in false })
    }

    func testTimerPreviewTracksRapidArrowsBeforeFocusCatchesUp() {
        var navigation = PresetNavigation()
        _ = navigation.move(from: 0, forward: true) { _ in true }
        _ = navigation.move(from: 0, forward: true) { _ in true }
        XCTAssertEqual(navigation.target(focused: 0, hovered: 240), .both(keyboard: 30, pointer: 240))
        XCTAssertEqual(navigation.keyboardTarget(0), 30)
        XCTAssertEqual(navigation.target(focused: 0, hovered: 30), .keyboard(30))
        let focus = navigation.focusAfterChoosing(240, focused: 0)
        XCTAssertNil(navigation.target(focused: focus, hovered: nil))
    }

    func testAnotherDurationClearsOnlySupersededKeyboardFocus() {
        var navigation = PresetNavigation()
        XCTAssertNil(navigation.focusAfterChoosing(15, focused: 120))
        XCTAssertNil(navigation.focusAfterChoosing(0, focused: 15))
        XCTAssertNil(navigation.focusAfterChoosing(60, focused: nil))
        XCTAssertEqual(navigation.focusAfterChoosing(30, focused: 30), 30)
        XCTAssertEqual(navigation.move(from: 30, forward: true) { _ in true }, 60)
        XCTAssertNil(navigation.focusAfterChoosing(15, focused: 30))
        XCTAssertNil(navigation.pending)
        XCTAssertEqual(navigation.move(from: 15, forward: true) { _ in true }, 30)
        XCTAssertEqual(navigation.focusAfterChoosing(30, focused: 15), 30)
        XCTAssertNil(navigation.pending)
    }

    func testKeyboardCrossesBetweenUnlimitedAndTimedGroupsWithoutChoosing() {
        var navigation = PresetNavigation()
        XCTAssertEqual(navigation.move(from: 0, forward: true) { _ in true }, 15)
        XCTAssertEqual(navigation.move(from: 0, forward: false) { _ in true }, 0)
        XCTAssertEqual(navigation.focusAfterChoosing(0, focused: 15), 0)
        XCTAssertNil(navigation.pending)

        // An existing unlimited session disables just the first group.
        XCTAssertNil(navigation.move(from: 15, forward: false) { $0 != 0 })
        XCTAssertNil(navigation.pending)
        XCTAssertEqual(navigation.move(from: 15, forward: true) { $0 != 0 }, 30)
    }

    func testRapidArrowKeysUsePendingFocusUntilTheViewUpdates() {
        var navigation = PresetNavigation()
        // Two key presses delivered to the same button before focus advances.
        XCTAssertEqual(navigation.move(from: 30, forward: true) { _ in true }, 60)
        XCTAssertEqual(navigation.move(from: 30, forward: true) { _ in true }, 120)
        XCTAssertEqual(navigation.pending, 120) // Space must act on this choice.
        XCTAssertEqual(navigation.move(from: 30, forward: false) { _ in true }, 60)
        navigation.reset()
        XCTAssertNil(navigation.pending)
        XCTAssertEqual(navigation.move(from: 60, forward: false) { _ in true }, 30)
        XCTAssertEqual(navigation.move(from: 60, forward: false) { _ in true }, 15)
        XCTAssertNil(navigation.move(from: 60, forward: false) { $0 != 0 })
        XCTAssertEqual(navigation.pending, 15)
        navigation.reset()
        XCTAssertNil(navigation.move(from: 240, forward: true) { _ in true })
        XCTAssertNil(navigation.move(from: 0, forward: false) { _ in true })
    }

    func testDurationButtonsAndTimerDescription() {
        XCTAssertEqual(Voyager.presets.map(SessionPresentation.duration),
                       ["Без таймера", "15 мин", "30 мин", "1 ч", "2 ч", "4 ч"])
        let timer = SessionPresentation(state: Snapshot(mode: .active, minutes: 60, endsAt: time))
        XCTAssertEqual(timer.selectedMinutes, 60)
        XCTAssertEqual(timer.actionLabel(for: 60), "Перезапустить на 1 ч")
        XCTAssertEqual(timer.actionLabel(for: 0), "Продолжить без таймера")
        XCTAssertEqual(timer.endLabel, "До " + time.formatted(date: .omitted, time: .shortened))
        XCTAssertTrue(timer.menuDescription.contains(time.formatted(date: .omitted, time: .shortened)))
    }

    func testProjectedEndUsesElapsedMinutesAndTheSameLocalTimeAsTheClock() throws {
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.date(bySettingHour: 23, minute: 50, second: 42, of: time))
        for minutes in Voyager.presets where minutes > 0 {
            let end = try XCTUnwrap(calendar.date(byAdding: .minute, value: minutes, to: start))
            let active = SessionPresentation(state: Snapshot(mode: .active, minutes: minutes, endsAt: end))
            XCTAssertEqual(active.endLabel, "До " + SessionPresentation.projectedEnd(for: minutes, at: start))
        }
    }

    func testPresetHeadingFollowsTheFirstTimerEndingOnTheNextLocalDay() {
        let midnight = Calendar.current.startOfDay(for: time)
        func heading(_ secondsBeforeMidnight: Int) -> String {
            SessionPresentation.presetEndHeading(at: midnight.addingTimeInterval(-Double(secondsBeforeMidnight)))
        }
        XCTAssertEqual(heading(240 * 60 + 1), "Время окончания")
        XCTAssertEqual(heading(240 * 60), "4 ч — до завтра")
        XCTAssertEqual(heading(120 * 60), "От 2 ч — до завтра")
        XCTAssertEqual(heading(60 * 60), "От 1 ч — до завтра")
        XCTAssertEqual(heading(30 * 60), "От 30 мин — до завтра")
        XCTAssertEqual(heading(15 * 60 + 1), "От 30 мин — до завтра")
        XCTAssertEqual(heading(15 * 60), "Окончание завтра")
        XCTAssertEqual(heading(1), "Окончание завтра")
        XCTAssertEqual(heading(0), "Время окончания")
    }

    func testPreviewOmitsTheStartWhenClocksChangeDuringTheTimer() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var date = time
        for _ in 0..<2 {
            let change = try XCTUnwrap(zone.nextDaylightSavingTimeTransition(after: date))
            let start = change.addingTimeInterval(-30 * 60)
            XCTAssertNotNil(SessionPresentation.projectedStart(for: 15, at: start, in: zone))
            XCTAssertNil(SessionPresentation.projectedStart(for: 30, at: start, in: zone))
            XCTAssertNil(SessionPresentation.projectedStart(for: 60, at: start, in: zone))
            date = change.addingTimeInterval(1)
        }
        let beforeMidnight = Calendar.current.startOfDay(for: time).addingTimeInterval(-1200)
        XCTAssertEqual(SessionPresentation.projectedStart(for: 30, at: beforeMidnight),
                       beforeMidnight.formatted(date: .omitted, time: .shortened))
    }

    func testMidnightUpdatesTheHeadingWithoutChangingTheTimerOrPresetClock() throws {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: time)
        let start = midnight.addingTimeInterval(-15 * 60)
        let end = midnight.addingTimeInterval(15 * 60)
        let clock = end.formatted(date: .omitted, time: .shortened)
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 30, endsAt: end))
        XCTAssertEqual(session.presetEnd(for: 30, at: start), clock)
        XCTAssertEqual(SessionPresentation.projectedEnd(for: 30, at: start, includingDay: true), clock + " завтра")
        XCTAssertEqual(session.endLabel(at: start), "До " + clock + " завтра")
        for compact in [true, false] {
            let before = try XCTUnwrap(session.timerHeading(at: midnight.addingTimeInterval(-1), compact: compact))
            XCTAssertTrue(before.hasSuffix(clock + " завтра"))
            XCTAssertEqual(session.timerHeading(at: midnight, compact: compact), session.timerTitle)
        }
        XCTAssertEqual(session.timeLeft(at: midnight)?.total, 900)
        XCTAssertEqual(session.deadline, end)
        XCTAssertNil(SessionPresentation(state: Snapshot(mode: .normal)).timerHeading(at: start, compact: false))
    }

    func testTimerComparisonNamesOnlyTheDayThatChanges() throws {
        let midnight = Calendar.current.startOfDay(for: time)
        let now = midnight.addingTimeInterval(-20 * 60)
        let today = now.addingTimeInterval(10 * 60)
        let tomorrow = midnight.addingTimeInterval(10 * 60)
        let early = SessionPresentation(state: Snapshot(mode: .active, minutes: 30, endsAt: today))
        let late = SessionPresentation(state: Snapshot(mode: .active, minutes: 30, endsAt: tomorrow))
        let later = try XCTUnwrap(early.endChange(for: 30, at: now, includingDay: true))
        let earlier = try XCTUnwrap(late.endChange(for: 15, at: now, includingDay: true))
        XCTAssertEqual(later.proposed, tomorrow.formatted(date: .omitted, time: .shortened) + " завтра")
        XCTAssertEqual(later.minutes, 20)
        XCTAssertTrue(earlier.proposed.hasSuffix(" сегодня"))
        XCTAssertEqual(earlier.minutes, -15)
        XCTAssertEqual(late.endChange(for: 60, at: now, includingDay: true)?.proposed,
                       SessionPresentation.projectedEnd(for: 60, at: now))
        let item = try XCTUnwrap(early.menuTimer(for: 30, at: now))
        let displayed = item.showingDay(for: 30, at: now)
        XCTAssertEqual(displayed.current, today.formatted(date: .omitted, time: .shortened))
        XCTAssertEqual(displayed.end, later.proposed)
        XCTAssertTrue(displayed.spokenDetail.hasSuffix(later.proposed))
        let exact = SessionPresentation.projectedEnd(for: 15, at: midnight.addingTimeInterval(-900), includingDay: true)
        XCTAssertEqual(exact, midnight.formatted(date: .omitted, time: .shortened) + " завтра")
    }

    func testSessionMenuShowsLocalTimesForAllTimedChoices() throws {
        let start = try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 56, second: 50, of: time))
        let session = SessionPresentation(state: Snapshot(mode: .normal))
        let labels = ["15 минут", "30 минут", "1 час", "2 часа", "4 часа"]
        for (minutes, label) in zip(Voyager.presets.dropFirst(), labels) {
            let item = try XCTUnwrap(session.menuTimer(for: minutes, at: start))
            XCTAssertEqual(item.label, label)
            XCTAssertNil(item.current)
            XCTAssertEqual(item.detail, "до " + SessionPresentation.projectedEnd(for: minutes, at: start))
            XCTAssertEqual(item.spokenDetail, item.detail)
        }
        XCTAssertNil(session.menuTimer(for: 0, at: start))
        XCTAssertNil(session.menuTimer(for: 17, at: start))
    }

    func testSessionMenuRestartDistinguishesTheConfirmedEndFromTheProposedEnd() throws {
        let end = time.addingTimeInterval(1800)
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 30, endsAt: end))
        let first = try XCTUnwrap(session.menuTimer(for: 30, at: time))
        XCTAssertEqual(first.label, "Заново на 30 мин")
        XCTAssertNil(first.current)
        let later = time.addingTimeInterval(60)
        let restart = try XCTUnwrap(session.menuTimer(for: 30, at: later))
        XCTAssertEqual(restart.current, first.end)
        XCTAssertEqual(restart.end, SessionPresentation.projectedEnd(for: 30, at: later))
        XCTAssertEqual(restart.detail, first.end + " → " + restart.end)
        XCTAssertEqual(restart.spokenDetail, "сейчас до " + first.end + ", после перезапуска до " + restart.end)
        XCTAssertNil(session.menuTimer(for: 60, at: later)?.current)
        XCTAssertNil(session.menuTimer(for: 30, at: end))
        XCTAssertNil(session.menuTimer(for: 15, at: end))
    }

    func testSessionMenuOmitsEstimatesForUncontrolledOrUnconfirmedTimers() {
        for mode: Mode in [.unknown, .external, .otherClient, .recovering] {
            let session = SessionPresentation(state: Snapshot(mode: mode))
            XCTAssertNil(session.menuTimer(for: 15, at: time))
        }
        let failed = SessionPresentation(state: Snapshot(mode: .active, error: "Нет данных"))
        XCTAssertNil(failed.menuTimer(for: 15, at: time))
    }

    func testSelectedDurationKeepsConfirmedEndAsOtherChoicesAdvance() throws {
        let confirmed = time.addingTimeInterval(252)
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: confirmed))
        for now in [time, time.addingTimeInterval(60)] {
            let selected = try XCTUnwrap(session.presetEnd(for: 15, at: now))
            XCTAssertEqual(selected, confirmed.formatted(date: .omitted, time: .shortened))
            XCTAssertNotEqual(selected, SessionPresentation.projectedEnd(for: 15, at: now))
            XCTAssertEqual(session.presetEnd(for: 30, at: now), SessionPresentation.projectedEnd(for: 30, at: now))
            XCTAssertNil(session.presetEnd(for: 0, at: now))
        }
        XCTAssertNil(session.presetEnd(for: 15, at: confirmed))
        XCTAssertNil(SessionPresentation(state: Snapshot(mode: .active, minutes: 15)).presetEnd(for: 15, at: time))
    }

    func testFailedSleepReadingKeepsOnlyTheRunningTimerUntilItsDeadline() {
        let end = time.addingTimeInterval(127)
        for minutes in Voyager.presets where minutes > 0 {
            let session = SessionPresentation(state: Snapshot(mode: .active, minutes: minutes, endsAt: end,
                                                             error: "Не удалось прочитать настройки питания."))
            for now in [time, end.addingTimeInterval(-1)] {
                XCTAssertEqual(Voyager.presets.filter { session.presetEnd(for: $0, at: now) != nil }, [minutes])
                XCTAssertEqual(session.presetEnd(for: minutes, at: now), end.formatted(date: .omitted, time: .shortened))
                XCTAssertNil(session.restartPreview(for: .pointer(minutes), at: now))
            }
            XCTAssertNil(session.presetEnd(for: minutes, at: end))
        }
    }

    func testPanelShortensOnlyConfirmedBatteryDiagnostics() {
        for battery in [Battery.unknown, Battery(onBattery: true)] {
            var state = Snapshot(mode: .active, battery: battery)
            XCTAssertNil(SessionPresentation(state: state).compactProtectionIssue)
            state.message = "Другая причина"
            XCTAssertNil(SessionPresentation(state: state).compactProtectionIssue)
            state.message = battery.protectionIssue
            let session = SessionPresentation(state: state)
            XCTAssertEqual(session.compactProtectionIssue, battery.onBattery == nil
                           ? "Питание неизвестно. Защита недоступна." : "Заряд неизвестен. Защита недоступна.")
            XCTAssertTrue(session.statusItemDescription(at: time).contains(state.message!))
            state.mode = .otherClient
            XCTAssertNil(SessionPresentation(state: state).compactProtectionIssue)
        }
    }

    func testRestartPreviewFollowsEitherInputWithoutReplacingTheConfirmedEnd() throws {
        let start = try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 48, second: 30, of: time))
        let end = start.addingTimeInterval(9)
        for minutes in Voyager.presets where minutes > 0 {
            let session = SessionPresentation(state: Snapshot(mode: .active, minutes: minutes, endsAt: end))
            let expected = try XCTUnwrap(session.menuTimer(for: minutes, at: start)?.end)
            let other = minutes == 15 ? 30 : 15
            let targets: [PresetNavigation.Target] = [
                .pointer(minutes), .keyboard(minutes),
                .both(keyboard: other, pointer: minutes), .both(keyboard: minutes, pointer: 0)
            ]
            for target in targets {
                XCTAssertEqual(session.restartPreview(for: target, at: start), expected)
                XCTAssertEqual(session.presetEnd(for: minutes, at: start), end.formatted(date: .omitted, time: .shortened))
                XCTAssertNil(session.restartPreview(for: target, at: end))
            }
            XCTAssertNil(session.restartPreview(for: nil, at: start))
            XCTAssertNil(session.restartPreview(for: .pointer(other), at: start))
            XCTAssertNil(session.restartPreview(for: .keyboard(other), at: start))
            XCTAssertNil(session.restartPreview(for: .both(keyboard: 0, pointer: other), at: start))
        }
    }

    func testRestartPreviewRequiresAnAvailableTimerAndAVisibleTimeChange() {
        var state = Snapshot(mode: .active, minutes: 30, endsAt: time.addingTimeInterval(1800))
        func preview(_ at: Date) -> String? {
            SessionPresentation(state: state).restartPreview(for: .keyboard(30), at: at)
        }
        XCTAssertNil(preview(time))
        let later = time.addingTimeInterval(60)
        XCTAssertEqual(preview(later), SessionPresentation.projectedEnd(for: 30, at: later))
        state.error = "Нет данных"
        XCTAssertNil(preview(later))
        state.error = nil
        for mode: Mode in [.normal, .unknown, .external, .recovering, .otherClient] {
            state.mode = mode
            XCTAssertNil(preview(later))
        }
        state = Snapshot(mode: .active)
        XCTAssertNil(SessionPresentation(state: state).restartPreview(for: .pointer(0), at: later))
    }

    func testIdleAndManualChoicesUseTheSameLocalTimeAcrossMidnight() throws {
        let start = try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 58, second: 50, of: time))
        for mode: Mode in [.normal, .active] {
            let session = SessionPresentation(state: Snapshot(mode: mode))
            XCTAssertNil(session.presetEnd(for: 0, at: start))
            for minutes in Voyager.presets where minutes > 0 {
                let end = start.addingTimeInterval(Double(minutes) * 60)
                XCTAssertEqual(session.presetEnd(for: minutes, at: start), end.formatted(date: .omitted, time: .shortened))
            }
        }
    }

    func testCountdownRoundingAndExpiration() {
        for (interval, value) in [(14400.0, "04:00:00"), (3599.1, "01:00:00"), (3599, "00:59:59"),
                                  (0.2, "00:00:01"), (0, "00:00:00"), (-1, "00:00:00")] {
            XCTAssertEqual(SessionPresentation.remaining(until: time.addingTimeInterval(interval), at: time), value)
        }
    }

    func testClockBoundariesFollowTheDeadlineEvenWhenThePanelOpensLater() throws {
        let end = time.addingTimeInterval(38.17)
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: end))
        let first = try XCTUnwrap(session.nextTick(after: time))
        XCTAssertEqual(first.timeIntervalSince(time), 0.17, accuracy: 0.000001)
        XCTAssertEqual(session.nextTick(after: time.addingTimeInterval(0.15)), first)
        XCTAssertEqual(session.nextTick(after: first), first.addingTimeInterval(1))
        XCTAssertEqual(session.nextTick(after: first.addingTimeInterval(5.47)), first.addingTimeInterval(6))
        XCTAssertEqual(session.nextTick(after: end.addingTimeInterval(-0.02)), end)
        XCTAssertNil(session.nextTick(after: end))
        XCTAssertNil(session.nextTick(after: end.addingTimeInterval(10)))
        XCTAssertNil(SessionPresentation(state: Snapshot(mode: .active)).nextTick(after: time))
    }

    func testCountdownKeepsTwoDigitsThroughTheLastSecond() throws {
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 120, endsAt: time))
        for (left, minutes, seconds) in [(3600, "00", "00"), (600, "10", "00"), (599, "09", "59"),
                                         (60, "01", "00"), (59, "00", "59"), (10, "00", "10"),
                                         (9, "00", "09"), (1, "00", "01")] {
            let now = time.addingTimeInterval(-Double(left))
            let clock = try XCTUnwrap(session.timeLeft(at: now))
            XCTAssertEqual(clock.minuteDigits, minutes)
            XCTAssertEqual(clock.secondDigits, seconds)
            XCTAssertTrue(clock.compact.hasSuffix(minutes + ":" + seconds))
        }
        XCTAssertNil(session.timeLeft(at: time))
    }

    func testPanoramaUnitsAndStatusItemRoundTogetherAcrossBoundaries() throws {
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 240, endsAt: time))
        for (interval, h, m, s, label) in [(8346.2, 2, 19, 7, "2:19:07"), (3599.2, 1, 0, 0, "1:00:00"),
                                          (3599, 0, 59, 59, "59:59"), (59.6, 0, 1, 0, "01:00"),
                                          (59, 0, 0, 59, "00:59"), (0.01, 0, 0, 1, "00:01")] {
            let now = time.addingTimeInterval(-interval)
            let clock = try XCTUnwrap(session.timeLeft(at: now))
            XCTAssertEqual([clock.hours, clock.minutes, clock.seconds], [h, m, s])
            XCTAssertEqual(session.menuCountdown(at: now), label)
        }
        XCTAssertNil(session.timeLeft(at: time))
    }

    func testExpiredStatusSymbolOnlyReplacesOurOwnConfirmedTimer() {
        var state = Snapshot(mode: .active, minutes: 15, endsAt: time)
        let timer = SessionPresentation(state: state)
        XCTAssertEqual(timer.menuSymbol(at: time.addingTimeInterval(-0.01)), "timer")
        XCTAssertEqual(timer.menuSymbol(at: time), "clock")
        state.error = "Нет связи."
        XCTAssertEqual(SessionPresentation(state: state).menuSymbol(at: time), "exclamationmark.circle")
        state.error = nil
        state.mode = .otherClient
        XCTAssertEqual(SessionPresentation(state: state).menuSymbol(at: time), "sun.max.fill")
    }

    func testMenuClockUsesTheSameDeadlineAndRoundingAsTheWindow() {
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 240, endsAt: time))
        XCTAssertEqual(session.menuSymbol, "timer")
        for (seconds, expected) in [(14400.0, "4:00:00"), (3599.8, "1:00:00"),
                                    (3599.0, "59:59"), (61.0, "01:01"), (0.25, "00:01")] {
            XCTAssertEqual(session.menuCountdown(at: time.addingTimeInterval(-seconds)), expected)
        }
        XCTAssertNil(session.menuCountdown(at: time))
        XCTAssertNil(session.menuCountdown(at: time.addingTimeInterval(1)))
        XCTAssertEqual(session.remainingFraction(at: time.addingTimeInterval(-15000)), 1)
        XCTAssertEqual(session.remainingFraction(at: time.addingTimeInterval(-7200)), 0.5)
        XCTAssertEqual(session.remainingFraction(at: time.addingTimeInterval(1)), 0)
    }

    func testMenuClockOnlyRunsForOurConfirmedTimer() {
        let end = time.addingTimeInterval(600)
        for mode: Mode in [.unknown, .normal, .external, .recovering, .otherClient] {
            let session = SessionPresentation(state: Snapshot(mode: mode, minutes: 15, endsAt: end))
            XCTAssertNil(session.menuCountdown(at: time))
            XCTAssertNotEqual(session.menuSymbol, "timer")
        }
        let manual = SessionPresentation(state: Snapshot(mode: .active))
        XCTAssertEqual(manual.menuSymbol, "sun.max.fill")
        XCTAssertNil(manual.menuCountdown(at: time))
        XCTAssertNil(manual.remainingFraction(at: time))
        let failed = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: end, error: "Ошибка"))
        XCTAssertEqual(failed.menuSymbol, "exclamationmark.circle")
        XCTAssertNil(failed.menuCountdown(at: time))
    }

    func testVisibleCountdownDropsEmptyHoursWithoutChangingTheProgressScale() {
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 120, endsAt: time))
        for (interval, label) in [(7200.0, "2:00:00"), (3600, "1:00:00"), (3599.2, "1:00:00"),
                                  (3599, "59:59"), (562.7, "09:23"), (34, "00:34"), (0.01, "00:01")] {
            let now = time.addingTimeInterval(-interval)
            XCTAssertEqual(session.countdown(at: now), label)
            XCTAssertEqual(session.menuCountdown(at: now), label)
        }
        XCTAssertEqual(session.remainingFraction(at: time.addingTimeInterval(-3600)), 0.5)
        XCTAssertNil(SessionPresentation(state: Snapshot(mode: .active)).countdown(at: time))
    }

    func testMenuExtraWarnsWhenTheServiceReportsLostBatteryProtection() throws {
        for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: nil, percent: 18)] {
            let issue = try XCTUnwrap(battery.protectionIssue)
            for minutes in [0, 15] {
                let end = minutes == 0 ? nil : time.addingTimeInterval(60)
                var state = Snapshot(mode: .active, minutes: minutes, endsAt: end, threshold: 20,
                                     battery: battery, message: issue)
                let live = SessionPresentation(state: state)
                XCTAssertEqual(live.menuSymbol(at: time), "exclamationmark.circle")
                XCTAssertEqual(live.statusItemDescription(at: time), live.menuDescription(at: time) + "\n" + issue)
                XCTAssertEqual(live.menuCountdown(at: time), end == nil ? nil : "01:00")
                if let end {
                    XCTAssertEqual(live.menuSymbol(at: end), "clock")
                    XCTAssertFalse(live.statusItemDescription(at: end).contains(issue))
                }
                let error = "Не удалось прочитать настройки питания."
                state.error = error
                XCTAssertEqual(SessionPresentation(state: state).statusItemDescription(at: time), error + "\n" + issue)
                state.error = nil
                state.mode = .otherClient
                XCTAssertFalse(SessionPresentation(state: state).statusItemDescription(at: time).contains(issue))
                state.mode = .active
                state.battery = Battery(onBattery: false, percent: 80)
                state.message = nil
                XCTAssertEqual(SessionPresentation(state: state).menuSymbol(at: time), end == nil ? "sun.max.fill" : "timer")
            }
        }
    }

    func testMenuExtraExplainsAReleasedSessionWithoutOfferingTimerCompletion() {
        let interrupted = "Сеанс прерван при потере связи со службой."
        let reconnected = SessionPresentation(state: Snapshot(mode: .normal))
        XCTAssertEqual(reconnected.statusItemDescription(at: time, interruption: interrupted),
                       interrupted + " Сон разрешён.")
        for reason in ["Запрет снят вне приложения.", "Соединение с сеансом прервано.", "Незавершённый сеанс остановлен."] {
            var state = Snapshot(mode: .normal, message: reason)
            let released = SessionPresentation(state: state)
            XCTAssertEqual(released.statusItemDescription(at: time), reason + " Сон разрешён.")
            XCTAssertEqual(released.statusItemDescription(at: time, interruption: interrupted), reason + " Сон разрешён.")
            XCTAssertEqual(released.menuSymbol(at: time), "moon.stars")
            XCTAssertNil(released.completion)
            state.error = "Проверка не удалась."
            XCTAssertEqual(SessionPresentation(state: state).statusItemDescription(at: time), state.error)
            state.error = nil
            state.mode = .active
            XCTAssertFalse(SessionPresentation(state: state).statusItemDescription(at: time).contains(reason))
        }
    }

    func testMenuExtraDistinguishesAutomaticStopsFromIdleWithoutChangingTheMoon() {
        for reason in [Snapshot.AutomaticStop.timer, .battery] {
            let session = SessionPresentation(state: Snapshot(mode: .normal, message: reason.rawValue))
            XCTAssertEqual(session.completion, reason)
            XCTAssertEqual(session.statusItemDescription(at: time), reason.rawValue + " Сон разрешён.")
            XCTAssertEqual(session.menuSymbol(at: time), "moon.stars")
            XCTAssertNil(session.menuCountdown(at: time))
            XCTAssertNil(session.selectedMinutes)
        }
        let idle = SessionPresentation(state: Snapshot(mode: .normal))
        XCTAssertEqual(idle.statusItemDescription(at: time), "Сон разрешён")
    }

    func testMenuExtraRequiresConfirmedCompletionAndKeepsSleepWarning() {
        var state = Snapshot(mode: .normal, message: Snapshot.AutomaticStop.timer.rawValue,
                             sleepWarning: "macOS отклонила запрос на переход в сон.")
        let result = SessionPresentation(state: state)
        XCTAssertEqual(result.statusItemDescription(at: time),
                       "Таймер завершён. Сон разрешён. macOS отклонила запрос на переход в сон.")
        XCTAssertEqual(result.menuSymbol(at: time), "exclamationmark.circle")
        state.error = "Нет связи."
        XCTAssertEqual(SessionPresentation(state: state).statusItemDescription(at: time), state.error)
        state.error = nil
        for mode: Mode in [.unknown, .active, .otherClient, .external, .recovering] {
            state.mode = mode
            let session = SessionPresentation(state: state)
            XCTAssertNil(session.completion)
            XCTAssertFalse(session.statusItemDescription(at: time).contains("Таймер завершён"))
        }
    }

    func testRepeatingAFinishedTimerUsesTheSameDurationNamesAsThePresets() {
        let options = Voyager.presets.filter { $0 > 0 }
        XCTAssertEqual(options.map(SessionPresentation.repeatLabel),
                       ["Ещё 15 мин", "Ещё 30 мин", "Ещё 1 ч", "Ещё 2 ч", "Ещё 4 ч"])
    }

    func testOnlyConfirmedAutomaticStopsMoveToTheHeader() {
        var state = Snapshot(mode: .normal, message: "Таймер завершён.")
        XCTAssertEqual(SessionPresentation(state: state).completionTitle, "Таймер завершён")
        state.message = "Сработала защита батареи."
        XCTAssertEqual(SessionPresentation(state: state).completionTitle, "Сработала защита батареи")
        state.mode = .external
        XCTAssertNil(SessionPresentation(state: state).completionTitle)
        state.mode = .normal
        state.error = "Нет связи."
        XCTAssertNil(SessionPresentation(state: state).completionTitle)
        state.error = nil
        state.message = "Сон разрешён. Не удалось проверить дисплеи."
        XCTAssertNil(SessionPresentation(state: state).completionTitle)
    }

    func testExpiredTimerDoesNotClaimSleepIsAllowedBeforeConfirmation() {
        let session = SessionPresentation(state: Snapshot(mode: .active, minutes: 30, endsAt: time))
        XCTAssertEqual(session.menuDescription(at: time.addingTimeInterval(-1)), session.timerTitle)
        for now in [time, time.addingTimeInterval(3)] {
            XCTAssertNil(session.countdown(at: now))
            XCTAssertNil(session.menuCountdown(at: now))
            XCTAssertEqual(session.menuDescription(at: now), "Время вышло. Проверяем режим сна.")
            XCTAssertTrue(session.state.needsStopBeforeQuit)
        }
    }

    func testForeignAndUnverifiedTimersKeepTheirOwnDescriptions() {
        let peer = SessionPresentation(state: Snapshot(mode: .otherClient, minutes: 15, endsAt: time))
        let failed = SessionPresentation(state: Snapshot(mode: .active, minutes: 15, endsAt: time, error: "Нет связи."))
        for timer in [peer, failed] {
            let earlier = time.addingTimeInterval(-92)
            XCTAssertEqual(timer.countdown(at: earlier), "01:32")
            XCTAssertNil(timer.menuCountdown(at: earlier))
            XCTAssertNil(timer.countdown(at: time))
            XCTAssertEqual(timer.menuDescription(at: time), timer.menuDescription)
        }
    }

    func testSpokenCountdownUsesRussianDurationAndRoundsLikeTheClock() {
        let spoken = SessionPresentation.spokenRemaining(until: time.addingTimeInterval(642.1), at: time)
        XCTAssertTrue(spoken.contains("10") && spoken.contains("минут"))
        XCTAssertTrue(spoken.contains("43") && spoken.contains("секунды"))
        let before = SessionPresentation.spokenRemaining(until: time.addingTimeInterval(0.1), at: time)
        XCTAssertTrue(before.contains("1") && before.contains("секунда"))
        let after = SessionPresentation.spokenRemaining(until: time.addingTimeInterval(-2), at: time)
        XCTAssertTrue(after.contains("0") && after.contains("секунд"))
    }

    func testSpokenCountdownIsACompleteLabelForEachUnit() {
        for (interval, unit) in [(3600.0, "час"), (60.0, "минута"), (1.0, "секунда")] {
            let label = SessionPresentation.spokenRemaining(until: time.addingTimeInterval(interval), at: time)
            XCTAssertTrue(label.hasPrefix("До конца сеанса ") && label.contains(unit), label)
        }
    }

    func testBlockedStartShowsActualChargeAndOnlyAvailableActions() {
        for percent in [0, 9, 10, 11, 25, 50] {
            let battery = Battery(onBattery: true, percent: percent)
            let action = percent <= 10 ? "Подключите питание." : "Снизьте порог или подключите питание."
            XCTAssertEqual(battery.startProblem(at: 50), "Заряд \(percent)%. \(action)")
            if percent > 10 { XCTAssertNil(battery.startProblem(at: 10)) }
            XCTAssertNil(Battery(onBattery: false, percent: percent).startProblem(at: 50))
        }
    }

    func testBlockedStartSuggestsHighestUsableThresholdWithoutCrossingCharge() {
        let options = [10, 15, 20, 25, 30, 35, 40, 45, 50]
        XCTAssertEqual(SessionPresentation.thresholdOptions, options)
        for charge in 0...100 {
            let battery = Battery(onBattery: true, percent: charge)
            let session = SessionPresentation(state: Snapshot(mode: .normal, battery: battery))
            for threshold in options {
                let text = session.startAdvice(at: threshold)
                if charge > threshold {
                    XCTAssertNil(text)
                } else if let safe = options.last(where: { $0 < charge }) {
                    XCTAssertEqual(text, "Снизьте порог до\u{00a0}\(safe)% или подключите питание.")
                    XCTAssertNil(battery.startProblem(at: safe))
                } else {
                    XCTAssertEqual(text, "Заряд \(charge)%. Подключите питание.")
                }
            }
        }
    }

    func testThresholdReductionAgreesWithEveryDisplayedSuggestion() {
        for charge in 0...100 {
            let battery = Battery(onBattery: true, percent: charge)
            let view = SessionPresentation(state: Snapshot(mode: .normal, battery: battery))
            for current in SessionPresentation.thresholdOptions {
                let reduction = view.thresholdReduction(from: current)
                if charge <= 10 || charge > current {
                    XCTAssertNil(reduction)
                    continue
                }
                let expected = ((charge - 1) / 5) * 5
                XCTAssertEqual(reduction?.current, current)
                XCTAssertEqual(reduction?.proposed, expected)
                XCTAssertEqual(reduction?.title, "Снизить порог до \(expected)%")
                XCTAssertEqual(reduction?.reason, "Нужен заряд выше \(current)%")
                XCTAssertTrue(view.startAdvice(at: current)?.contains("\(expected)%") == true)
                XCTAssertNil(battery.startProblem(at: expected))
            }
        }
    }

    func testReductionIsUnavailableWithoutConfirmedBatteryUseAndCharge() {
        for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: nil, percent: 18),
                        Battery(onBattery: false, percent: 18), Battery(onBattery: false)] {
            let view = SessionPresentation(state: Snapshot(mode: .normal, battery: battery))
            XCTAssertNil(view.thresholdReduction(from: 20))
        }
    }

    func testNoThresholdAdviceForACOrIncompleteReadings() {
        for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: nil, percent: 18),
                        Battery(onBattery: false, percent: 18), Battery(onBattery: false)] {
            let session = SessionPresentation(state: Snapshot(mode: .external, battery: battery))
            XCTAssertEqual(session.startAdvice(at: 20), battery.startProblem(at: 20))
        }
    }

    func testPowerReadoutDoesNotInferACOrBatteryUseFromCharge() {
        var state = Snapshot(mode: .normal, battery: Battery(onBattery: nil, percent: 33))
        XCTAssertEqual(SessionPresentation(state: state).batterySymbol, "questionmark.circle")
        XCTAssertEqual(SessionPresentation(state: state).powerDescription, "Питание неизвестно, 33%")
        state.battery = Battery(onBattery: true)
        XCTAssertEqual(SessionPresentation(state: state).powerDescription, "От батареи, заряд неизвестен")
        state.battery = Battery(onBattery: false)
        XCTAssertEqual(SessionPresentation(state: state).powerDescription, "От сети")
        state.battery.percent = 9
        XCTAssertEqual(SessionPresentation(state: state).powerDescription, "От сети, 9%")
    }

    func testBatteryIconUsesNearestQuarterAndKeepsExactPercentage() {
        for (charge, level) in [(0, 0), (12, 0), (13, 25), (37, 25), (38, 50), (62, 50),
                                (63, 75), (68, 75), (87, 75), (88, 100), (100, 100)] {
            let battery = Battery(onBattery: true, percent: charge)
            let session = SessionPresentation(state: Snapshot(mode: .active, battery: battery))
            XCTAssertEqual(session.batterySymbol, "battery.\(level)percent")
            XCTAssertEqual(session.powerDescription, "От батареи, \(charge)%")
        }
    }

    func testProtectionAdviceUsesConfirmedThresholdAndPowerSource() {
        var state = Snapshot(mode: .active, threshold: 25, battery: Battery(onBattery: true, percent: 31))
        XCTAssertNil(SessionPresentation(state: state).protectionWarning)
        state.battery.percent = 30
        XCTAssertEqual(SessionPresentation(state: state).protectionWarning, "При заряде 25% сеанс завершится")
        state.battery.percent = 25
        XCTAssertEqual(SessionPresentation(state: state).protectionWarning, "Достигнут порог защиты 25%")
        state.battery.onBattery = false
        XCTAssertTrue(SessionPresentation(state: state).protectionWarning?.contains("питание") == true)
        state.battery.percent = 26
        XCTAssertNil(SessionPresentation(state: state).protectionWarning)
        state.battery = Battery(onBattery: nil, percent: 15)
        XCTAssertNil(SessionPresentation(state: state).protectionWarning)
        state.battery = Battery(onBattery: true)
        XCTAssertNil(SessionPresentation(state: state).protectionWarning)
    }

    func testProtectionAdviceIsOnlyForOurVerifiedActiveSession() {
        var state = Snapshot(threshold: 20, battery: Battery(onBattery: true, percent: 23))
        for mode in [Mode.normal, .otherClient, .external, .unknown, .recovering] {
            state.mode = mode
            XCTAssertNil(SessionPresentation(state: state).protectionWarning)
        }
        state.mode = .active
        state.error = "Нет связи."
        XCTAssertNil(SessionPresentation(state: state).protectionWarning)
        state.error = nil
        state.threshold = nil
        XCTAssertNil(SessionPresentation(state: state).protectionWarning)
    }

    func testMenuBarProtectionWarningKeepsCountdownAndClearsWhenRiskPasses() {
        var state = Snapshot(mode: .active, minutes: 15, endsAt: time.addingTimeInterval(563),
                             threshold: 25, battery: Battery(onBattery: true, percent: 31))
        for (onBattery, charge, warns) in [(true, 31, false), (true, 30, true), (true, 28, true),
                                            (true, 25, true), (false, 25, true), (false, 26, false)] {
            state.battery = Battery(onBattery: onBattery, percent: charge)
            let session = SessionPresentation(state: state)
            XCTAssertEqual(session.menuSymbol(at: time), warns ? "exclamationmark.shield" : "timer")
            XCTAssertEqual(session.menuCountdown(at: time), "09:23")
            let text = session.statusItemDescription(at: time)
            XCTAssertEqual(text.components(separatedBy: "\n").first, session.timerTitle)
            XCTAssertEqual(text.contains("\n"), warns)
            XCTAssertEqual(text.contains("отключить питание"), !onBattery && warns)
            XCTAssertEqual(text.contains("25%"), onBattery && warns)
        }
    }

    func testReadErrorKeepsTheBatteryAdviceAlongsideTheDiagnostic() throws {
        let failure = "Не удалось прочитать настройки питания."
        var state = Snapshot(mode: .active, minutes: 15, endsAt: time.addingTimeInterval(60),
                             threshold: 20, battery: Battery(onBattery: false, percent: 17), error: failure)
        for battery in [Battery(onBattery: false, percent: 17), Battery(onBattery: true, percent: 23)] {
            state.battery = battery
            let view = SessionPresentation(state: state)
            let advice = try XCTUnwrap(view.cutoffWarning)
            XCTAssertTrue(advice.contains(battery.onBattery == true ? "20%" : "отключить питание"))
            XCTAssertEqual(view.menuSymbol(at: time), "exclamationmark.circle")
            XCTAssertNil(view.menuCountdown(at: time))
            XCTAssertEqual(view.statusItemDescription(at: time), failure + "\n" + advice + ".")
            XCTAssertEqual(view.statusItemDescription(at: time.addingTimeInterval(60)), failure)
        }
        state.battery = .unknown
        XCTAssertNil(SessionPresentation(state: state).cutoffWarning)
        state.battery = Battery(onBattery: true, percent: 23)
        state.mode = .otherClient
        XCTAssertNil(SessionPresentation(state: state).cutoffWarning)
    }

    func testExpiryAndReadErrorsTakePrecedenceOverBatteryWarnings() {
        var state = Snapshot(mode: .active, minutes: 15, endsAt: time, threshold: 20,
                             battery: Battery(onBattery: true, percent: 22))
        let session = SessionPresentation(state: state)
        XCTAssertEqual(session.menuSymbol(at: time), "clock")
        XCTAssertEqual(session.statusItemDescription(at: time), "Время вышло. Проверяем режим сна.")
        XCTAssertNil(session.menuCountdown(at: time))
        state.error = "Нет связи."
        let failed = SessionPresentation(state: state)
        XCTAssertEqual(failed.menuSymbol(at: time), "exclamationmark.circle")
        XCTAssertEqual(failed.statusItemDescription(at: time), state.error)
    }

    func testMenuBarProtectionRequiresAConfirmedSessionAndPowerReading() {
        var state = Snapshot(mode: .active, threshold: 25, battery: Battery(onBattery: false, percent: 18))
        let manual = SessionPresentation(state: state)
        XCTAssertEqual(manual.menuSymbol(at: time), "exclamationmark.shield")
        XCTAssertNil(manual.menuCountdown(at: time))
        XCTAssertTrue(manual.statusItemDescription(at: time).contains("без таймера"))
        for mode in [Mode.normal, .external, .otherClient, .recovering, .unknown] {
            state.mode = mode
            let session = SessionPresentation(state: state)
            XCTAssertNotEqual(session.menuSymbol(at: time), "exclamationmark.shield")
            XCTAssertEqual(session.statusItemDescription(at: time), session.menuDescription(at: time))
        }
        state.mode = .active
        for battery in [Battery.unknown, Battery(onBattery: true), Battery(onBattery: nil, percent: 20)] {
            state.battery = battery
            let session = SessionPresentation(state: state)
            XCTAssertEqual(session.menuSymbol(at: time), "sun.max.fill")
            XCTAssertEqual(session.statusItemDescription(at: time), session.menuDescription(at: time))
        }
    }

    func testBatteryReadingsAreIndependentOfProtectionThreshold() {
        let missing = SessionPresentation(state: Snapshot(mode: .normal))
        XCTAssertEqual(missing.powerSource, "Питание неизвестно")
        XCTAssertEqual(missing.batterySymbol, "questionmark.circle")
        let ac = SessionPresentation(state: Snapshot(mode: .active, battery: Battery(onBattery: false)))
        XCTAssertEqual(ac.powerSource, "От сети")
        XCTAssertEqual(ac.batterySymbol, "powerplug")
        let plugged = SessionPresentation(state: Snapshot(mode: .normal, battery: Battery(onBattery: false, percent: 9)))
        XCTAssertEqual(plugged.batterySymbol, "powerplug")
        let battery = SessionPresentation(state: Snapshot(mode: .active, threshold: 20,
                                                          battery: Battery(onBattery: true, percent: 82)))
        XCTAssertEqual(battery.batterySymbol, "battery.75percent")
        XCTAssertEqual(battery.powerSource, "От батареи")
    }
}

final class LocalizationTests: XCTestCase {
    func testSystemRespectsLanguageOrderAndRegionWithEnglishFallback() {
        let system = LanguagePreference.system
        XCTAssertEqual(system.resolve(preferredLanguages: ["ru-RU", "en"]), .russian)
        XCTAssertEqual(system.resolve(preferredLanguages: ["en-GB", "ru"]), .english)
        XCTAssertEqual(system.resolve(preferredLanguages: ["fr-CA", "ru_KZ", "en-US"]), .russian)
        XCTAssertEqual(system.resolve(preferredLanguages: ["fr", "it"]), .english)
        XCTAssertEqual(system.resolve(preferredLanguages: []), .english)
        XCTAssertEqual(LanguagePreference.russian.resolve(preferredLanguages: ["en-US"]), .russian)
        XCTAssertEqual(LanguagePreference.english.resolve(preferredLanguages: ["ru-RU"]), .english)
    }

    func testCatalogsHaveTheSameKeysAndFormatArguments() throws {
        func catalog(_ language: InterfaceLanguage) throws -> [String: String] {
            let url = try XCTUnwrap(language.bundle.url(forResource: "Localizable", withExtension: "strings"))
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            return try XCTUnwrap(plist as? [String: String])
        }
        let ru = try catalog(.russian)
        let en = try catalog(.english)
        XCTAssertFalse(ru.isEmpty)
        XCTAssertEqual(Set(ru.keys), Set(en.keys))
        for (key, source) in ru {
            let translation = try XCTUnwrap(en[key])
            XCTAssertFalse(translation.isEmpty, key)
            XCTAssertNil(translation.firstMatch(of: #/[А-Яа-яЁё]/#), key)
            let argument = #/%(?:ld|@|%)/#
            XCTAssertEqual(source.matches(of: argument).map(\.output),
                           translation.matches(of: argument).map(\.output), key)
        }
    }

    func testSwitchingLanguageReusesRawSessionAndCompletion() {
        let previous = L10n.language
        defer { L10n.language = previous }
        let finished = Snapshot(mode: .normal, message: Snapshot.AutomaticStop.timer.rawValue,
                                sleepWarning: "macOS отклонила запрос на переход в сон.")
        let session = SessionPresentation(state: finished)
        L10n.language = .english
        XCTAssertEqual(session.completion, .timer)
        XCTAssertEqual(session.completionTitle, "Timer ended")
        XCTAssertEqual(session.menuDescription(at: .now), "Timer ended. Sleep allowed. macOS declined the sleep request.")
        XCTAssertEqual(SessionPresentation.duration(60), "1 hr")
        XCTAssertEqual(SessionPresentation.duration(15), "15 min")
        XCTAssertEqual(session.actionLabel(for: 15), "Start for 15 min")
        XCTAssertEqual(SessionActivity.request(.threshold(25)).title, "Changing the threshold to 25%…")
        let start = Date()
        let speech = SessionPresentation.spokenRemaining(until: start.addingTimeInterval(3661), at: start)
        for unit in ["1 hour", "1 minute", "1 second"] { XCTAssertTrue(speech.contains(unit), speech) }
        L10n.language = .russian
        XCTAssertEqual(session.completion, .timer)
        XCTAssertEqual(session.completionTitle, "Таймер завершён")
        XCTAssertEqual(session.sleepWarning, finished.sleepWarning)
        XCTAssertEqual(session.state, finished)
    }

    func testBatteryMessagesPreserveValuesAndUnknownErrors() throws {
        let previous = L10n.language
        defer { L10n.language = previous }
        L10n.language = .english
        let low = Battery(onBattery: true, percent: 18)
        let zero = Battery(onBattery: true, percent: 0)
        XCTAssertEqual(L10n.diagnostic(try XCTUnwrap(low.startProblem(at: 20))),
                       "Battery at 18%. Lower the threshold or plug in your Mac.")
        XCTAssertEqual(L10n.diagnostic(try XCTUnwrap(zero.startProblem(at: 20))), "Battery at 0%. Plug in your Mac.")
        XCTAssertEqual(L10n.diagnostic(try XCTUnwrap(low.unexpectedStop(at: 30))),
                       "Your Mac is on battery power at 18%. Choosing 30% again will end the session immediately.")
        let state = Snapshot(mode: .active, battery: .unknown, message: Battery.unknown.protectionIssue)
        let presentation = SessionPresentation(state: state)
        XCTAssertEqual(presentation.compactProtectionIssue, "Power source unknown. Protection unavailable.")
        XCTAssertTrue(presentation.statusItemDescription(at: .now).contains("Battery protection is temporarily unavailable."))
        let unknown = "macOS 42. Ошибка 17, 15% (%@)"
        XCTAssertEqual(L10n.diagnostic(unknown), unknown)
    }
}
