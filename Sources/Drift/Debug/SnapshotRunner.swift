#if DEBUG
import AppKit
import DriftCore
import SwiftUI

/// Renders the widget and launcher in a set of representative states to PNG
/// files, then quits. Used by CI so UI changes can be reviewed as images
/// without a Mac at hand:
///
///   DRIFT_SNAPSHOT_DIR=out .build/debug/Drift
///
/// Rendering uses AppKit's cached display, which skips the behind-window blur,
/// so each image is drawn over a neutral "desktop" backdrop instead.
@MainActor
final class SnapshotRunner: NSObject, NSApplicationDelegate {
    private let directory: URL
    private let settings: AppSettings
    private let store: TimerStore
    private let schedule: ScheduleStore
    private let voice = VoiceController()
    private var window: NSWindow?

    init(directory: URL) {
        self.directory = directory
        let suite = UserDefaults(suiteName: "drift.snapshots") ?? .standard
        suite.removePersistentDomain(forName: "drift.snapshots")
        settings = AppSettings(defaults: suite)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("drift-snapshots-\(UUID().uuidString).json")
        store = TimerStore(settings: settings, fileURL: file)
        let scheduleFile = FileManager.default.temporaryDirectory.appendingPathComponent("drift-snapshots-schedule-\(UUID().uuidString).json")
        schedule = ScheduleStore(timers: store, settings: settings, fileURL: scheduleFile, autoTick: false)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Task { @MainActor in
            await self.renderAll()
            NSApp.terminate(nil)
        }
    }

    // MARK: - Scenarios

    private struct Scenario {
        var name: String
        var timers: [DriftTimer]
        var primary: UUID?
        var expanded = false
        var hideHint = false
        var alerting = false
        var renaming = false
        var dial: TimeInterval?
        var blocks: [ScheduledBlock] = []
        var promptFor: Int?
        /// Open the editor on this block; -1 for a new one.
        var editBlock: Int?
        var editChange: ((inout BlockDraft) -> Void)?
        var focusSound = false
        var dark = false
        /// Show the "Scheduled" card for this block.
        var confirmFor: Int?
        var shaking = false
        var routine = false
        var idleMode = 0
        var idleDial = false
        var typing = false
        /// Show the Undo bar for this block.
        var deletedFor: Int?
        /// Open the running session's block editor.
        var editingSession = false
        /// Saved sessions for this scene (the only ones it has).
        var saved: [AppSettings.SavedSession] = []
        /// Anything else to set up in the widget's state.
        var configure: ((WidgetUIState) -> Void)?
    }

    private func running(_ name: String?, total: TimeInterval, left: TimeInterval, pomodoro: PomodoroCycle? = nil) -> DriftTimer {
        let now = Date()
        var t = DriftTimer(name: name, duration: total, pomodoro: pomodoro)
        t.state = .running(endDate: now.addingTimeInterval(left))
        t.startedAt = now.addingTimeInterval(left - total)
        return t
    }

    private func paused(_ name: String?, total: TimeInterval, left: TimeInterval) -> DriftTimer {
        var t = DriftTimer(name: name, duration: total)
        t.state = .paused(remaining: left)
        t.startedAt = Date().addingTimeInterval(-60)
        return t
    }

    private func finished(_ name: String?, total: TimeInterval) -> DriftTimer {
        var t = DriftTimer(name: name, duration: total)
        t.state = .finished(at: Date())
        return t
    }

    private func session(_ name: String, step: Int, left: TimeInterval, waiting: TimeInterval? = nil,
                         steps given: [TimeBlock]? = nil) -> DriftTimer {
        let steps = given ?? [TimeBlock(name: "Inbox", seconds: 600), TimeBlock(name: "Plan the day", seconds: 600),
                              TimeBlock(name: "Review calendar", seconds: 300), TimeBlock(name: "Team updates", seconds: 300)]
        var t = running(name, total: steps[step].seconds, left: left)
        t.steps = steps
        t.stepIndex = step
        if let waiting {
            t.state = .paused(remaining: steps[step].seconds)
            t.waitUntil = Date().addingTimeInterval(waiting)
            t.handoff = steps[step - 1].name
        }
        return t
    }

    private func scenarios() -> [Scenario] {
        let writing = running("Draft proposal", total: 2_700, left: 1_453.4)
        // The plan typed in the App Store art ("10m writing, 20m editing, 30m reading"), running.
        let typedPlan = session("Writing, Editing, Reading", step: 1, left: 1_103.4,
                                steps: [TimeBlock(name: "Writing", seconds: 600), TimeBlock(name: "Editing", seconds: 1_200),
                                        TimeBlock(name: "Reading", seconds: 1_800)])
        let unnamed = running(nil, total: 1_500, left: 1_213.4)
        let laundry = running("Code review", total: 3_600, left: 2_462.4)
        let tea = paused("Prep for standup", total: 600, left: 192)
        let morning = session("Morning startup", step: 1, left: 371.4)
        let handoff = session("Morning startup", step: 2, left: 300, waiting: 8.6)
        var sessionDone = session("Morning startup", step: 3, left: 0)
        sessionDone.state = .finished(at: Date())
        var focus = PomodoroCycle()
        focus.round = 2
        let pomo = running(nil, total: 1_500, left: 931.4, pomodoro: focus)
        var rest = PomodoroCycle()
        rest.round = 2
        rest.phase = .rest
        let pomoBreak = running(nil, total: 300, left: 244.4, pomodoro: rest)
        let done = finished("Reply to emails", total: 1_500)

        // Guided breaks
        var moveRest = PomodoroCycle()
        moveRest.round = 2
        moveRest.phase = .rest
        moveRest.breakKind = .move
        moveRest.activity = "Side bends"
        let moveBreak = running(nil, total: 300, left: 214.4, pomodoro: moveRest)
        var waterRest = moveRest
        waterRest.breakKind = .hydrate
        waterRest.activity = "A glass of water"
        let waterBreak = running(nil, total: 300, left: 132.4, pomodoro: waterRest)
        func breakShot(_ kind: BreakKind, _ activity: String, left: TimeInterval) -> DriftTimer {
            var c = moveRest
            c.breakKind = kind
            c.activity = activity
            return running(nil, total: 300, left: left, pomodoro: c)
        }
        let workoutBreak = breakShot(.workout, "Wall push-ups", left: 291.2)
        let walkBreak = breakShot(.walk, "Walk around the block", left: 250.6)
        let breatheBreak = breakShot(.breathe, "Box breathing", left: 287.0)
        let snackBreak = breakShot(.snack, "An apple", left: 260.0)
        let reachBreak = breakShot(.move, "Reach for the sky", left: 296.5)
        let oldNameBreak = breakShot(.move, "Leg swings", left: 280)
        // A few seconds in: the mix going into the glass.
        let electrolyteBreak = breakShot(.hydrate, "Electrolyte drink", left: 295.5)
        var focusNext = PomodoroCycle()
        focusNext.round = 2
        focusNext.breakKind = .walk
        let pomoNext = running(nil, total: 1_500, left: 931.4, pomodoro: focusNext)
        var withBreaks = running("Writing sprint", total: 180, left: 121.4)
        withBreaks.steps = [TimeBlock(name: "Writing", seconds: 1_500),
                            TimeBlock(name: "Move break", seconds: 180, isBreak: true, breakKind: .move, activity: "Reach for the sky"),
                            TimeBlock(name: "Editing", seconds: 1_500),
                            TimeBlock(name: "Hydrate break", seconds: 120, isBreak: true, breakKind: .hydrate)]
        withBreaks.stepIndex = 1

        // Every kind of timer in one list: a timer, a session, Pomodoro and a routine.
        let kindsPlan = plan()
        var routineTimer = running("Deep work", total: 5_400, left: 4_260.4)
        routineTimer.blockID = kindsPlan[0].id
        routineTimer.blockDay = Schedule.dayKey(Date())
        let kinds = [writing, morning, pomo, routineTimer]

        // Saved sessions: the editor, the prompts and Undo.
        let morningSaved = AppSettings.SavedSession(name: "Morning startup", steps: morning.steps ?? [])
        let routineSaved = AppSettings.SavedSession(name: "Morning startup", steps: [
            TimeBlock(name: "Inbox", seconds: 600), TimeBlock(name: "Plan the day", seconds: 600),
            TimeBlock.rest(.move, seconds: 120), TimeBlock(name: "Review calendar", seconds: 300),
            TimeBlock(name: "Team updates", seconds: 300)])
        let deepSaved = AppSettings.SavedSession(name: "Deep work", steps: [
            TimeBlock(name: "Outline", seconds: 900), TimeBlock(name: "Write", seconds: 2_700)])

        return [
            Scenario(name: "01-idle", timers: []),
            Scenario(name: "01b-idle-pomodoro", timers: [], idleMode: 1),
            Scenario(name: "01c-idle-plan", timers: [], idleMode: 2),
            Scenario(name: "01d-idle-dark", timers: [], dark: true),
            Scenario(name: "01e-idle-dial", timers: [], idleDial: true),
            Scenario(name: "01f-idle-folded", timers: [], configure: { $0.idleOpen = false }),
            Scenario(name: "02b-typing-time", timers: [writing], primary: writing.id, typing: true),
            Scenario(name: "02-running-collapsed", timers: [writing], primary: writing.id),
            Scenario(name: "03-several-collapsed", timers: [writing, laundry, tea], primary: writing.id),
            Scenario(name: "04-several-expanded", timers: [writing, laundry, tea], primary: writing.id, expanded: true),
            Scenario(name: "04b-all-kinds-expanded", timers: kinds, primary: writing.id, expanded: true, blocks: kindsPlan),
            Scenario(name: "04c-all-kinds-dark", timers: kinds, primary: writing.id, expanded: true, blocks: kindsPlan, dark: true),
            Scenario(name: "05-unnamed-expanded", timers: [unnamed], primary: unnamed.id, expanded: true, focusSound: true),
            Scenario(name: "06-renaming", timers: [unnamed], primary: unnamed.id, expanded: true, renaming: true),
            Scenario(name: "07-pomodoro-focus-expanded", timers: [pomo], primary: pomo.id, expanded: true),
            Scenario(name: "08-pomodoro-break-collapsed", timers: [pomoBreak], primary: pomoBreak.id),
            Scenario(name: "09-finished-alerting", timers: [done, laundry], primary: done.id, alerting: true, shaking: true),
            Scenario(name: "09b-finished-expanded", timers: [done, laundry], primary: done.id, expanded: true),
            // Dark scenes for the site's "Watch it work" pictures.
            Scenario(name: "02d-running-collapsed-dark", timers: [writing], primary: writing.id, dark: true),
            Scenario(name: "07d-pomodoro-focus-dark", timers: [pomo], primary: pomo.id, expanded: true, dark: true),
            Scenario(name: "09d-finished-alerting-dark", timers: [done, laundry], primary: done.id, alerting: true, dark: true),
            Scenario(name: "18d-session-handoff-dark", timers: [handoff], primary: handoff.id, dark: true),
            Scenario(name: "33d-plan-editor-blocks-dark", timers: [], blocks: plan(), editBlock: 3, dark: true),
            Scenario(name: "16-session-collapsed", timers: [morning], primary: morning.id),
            // Dark twins for the website's hero, which plays the same session through.
            Scenario(name: "16d-session-collapsed-dark", timers: [morning], primary: morning.id, dark: true),
            Scenario(name: "19f-session-complete-dark", timers: [sessionDone], primary: sessionDone.id, dark: true,
                     configure: { ui in ui.askSave = nil }),
            Scenario(name: "17-session-expanded", timers: [morning], primary: morning.id, expanded: true),
            Scenario(name: "18-session-handoff", timers: [handoff], primary: handoff.id),
            Scenario(name: "19-session-complete", timers: [sessionDone], primary: sessionDone.id),
            Scenario(name: "19d-session-complete-saved", timers: [sessionDone], primary: sessionDone.id, saved: [morningSaved],
                     configure: { ui in _ = ui.justSaved.insert(sessionDone.id) }),
            Scenario(name: "19e-session-complete-changes-dark", timers: [sessionDone], primary: sessionDone.id, dark: true,
                     saved: [morningSaved], configure: { $0.askSave = sessionDone.id }),
            Scenario(name: "19b-session-dark", timers: [morning], primary: morning.id, expanded: true, dark: true),
            Scenario(name: "19c-session-typed-dark", timers: [typedPlan], primary: typedPlan.id, expanded: true, dark: true),
            Scenario(name: "10-hide-hint", timers: [writing], primary: writing.id, hideHint: true),
            Scenario(name: "11-dark-expanded", timers: [writing, laundry, tea], primary: writing.id, expanded: true, focusSound: true, dark: true),
            Scenario(name: "12-dark-collapsed", timers: [writing, laundry], primary: writing.id, dark: true),
            Scenario(name: "13-unnamed-collapsed", timers: [unnamed], primary: unnamed.id),
            Scenario(name: "14-dial", timers: [writing], primary: writing.id, dial: 1_920),
            // Dark twins of the shots in the website's Help demo (docs/shots/help-*-dark.jpg).
            Scenario(name: "14d-dial-dark", timers: [writing], primary: writing.id, dial: 1_920, dark: true),
            Scenario(name: "31d-plan-expanded-dark", timers: [writing], primary: writing.id, expanded: true, blocks: plan(), dark: true),
            Scenario(name: "15-dial-dark-hours", timers: [laundry], primary: laundry.id, dial: 5_400, dark: true),
            Scenario(name: "30-plan-idle-next", timers: [], blocks: plan()),
            Scenario(name: "31-plan-expanded", timers: [writing], primary: writing.id, expanded: true, blocks: plan()),
            Scenario(name: "32-plan-prompt", timers: [writing], primary: writing.id, blocks: plan(), promptFor: 1),
            Scenario(name: "33-plan-editor-new", timers: [writing], primary: writing.id, blocks: plan(), editBlock: -1),
            Scenario(name: "34-plan-editor-just-today", timers: [writing], primary: writing.id, blocks: plan(), editBlock: 0,
                     editChange: { $0.startMinute += 30 }),
            Scenario(name: "35-plan-dark-expanded", timers: [], expanded: true, blocks: plan(), dark: true),
            Scenario(name: "33b-plan-editor-routine", timers: [], blocks: plan(), editBlock: -1, routine: true),
            Scenario(name: "33c-plan-editor-blocks", timers: [], blocks: plan(), editBlock: 3),
            Scenario(name: "80-break-move", timers: [moveBreak], primary: moveBreak.id),
            Scenario(name: "81-break-hydrate-dark", timers: [waterBreak], primary: waterBreak.id, dark: true),
            Scenario(name: "80h-break-open", timers: [moveBreak], primary: moveBreak.id, expanded: true),
            Scenario(name: "80b-break-workout", timers: [workoutBreak], primary: workoutBreak.id),
            Scenario(name: "80c-break-walk", timers: [walkBreak], primary: walkBreak.id),
            Scenario(name: "80d-break-breathe-dark", timers: [breatheBreak], primary: breatheBreak.id, dark: true),
            Scenario(name: "80e-break-snack", timers: [snackBreak], primary: snackBreak.id),
            Scenario(name: "80f-break-reach-dark", timers: [reachBreak], primary: reachBreak.id, dark: true),
            // Every kind in dark, for the App Store art.
            Scenario(name: "80i-break-move-dark", timers: [moveBreak], primary: moveBreak.id, dark: true),
            Scenario(name: "80j-break-workout-dark", timers: [workoutBreak], primary: workoutBreak.id, dark: true),
            Scenario(name: "80k-break-walk-dark", timers: [walkBreak], primary: walkBreak.id, dark: true),
            Scenario(name: "80l-break-snack-dark", timers: [snackBreak], primary: snackBreak.id, dark: true),
            Scenario(name: "80g-break-old-name", timers: [oldNameBreak], primary: oldNameBreak.id),
            Scenario(name: "80m-break-electrolyte", timers: [electrolyteBreak], primary: electrolyteBreak.id),
            Scenario(name: "82-break-in-session", timers: [withBreaks], primary: withBreaks.id),
            Scenario(name: "86-session-editing", timers: [morning], primary: morning.id, expanded: true, editingSession: true),
            Scenario(name: "17b-session-saved", timers: [morning], primary: morning.id, expanded: true, saved: [morningSaved]),
            Scenario(name: "86b-session-save-changes", timers: [morning], primary: morning.id, expanded: true, saved: [morningSaved],
                     configure: { $0.askSave = morning.id }),
            Scenario(name: "92-saved-editor", timers: [], saved: [routineSaved, deepSaved],
                     configure: { $0.editSaved(routineSaved) }),
            Scenario(name: "92b-saved-editor-dark", timers: [writing], primary: writing.id, dark: true, saved: [routineSaved, deepSaved],
                     configure: { $0.editSaved(routineSaved) }),
            Scenario(name: "92c-saved-editor-name-taken", timers: [], saved: [routineSaved, deepSaved],
                     configure: { ui in ui.editSaved(routineSaved); ui.savedDraft?.name = "Deep work" }),
            Scenario(name: "92d-saved-undo-delete", timers: [], saved: [deepSaved],
                     configure: { $0.deletedSaved = .init(session: routineSaved, index: 0) }),
            Scenario(name: "87-session-editing-breaks-dark", timers: [withBreaks], primary: withBreaks.id, expanded: true, dark: true, editingSession: true),
            Scenario(name: "83-pomodoro-next-break", timers: [pomoNext], primary: pomoNext.id),
            Scenario(name: "84-planner-with-breaks", timers: [], blocks: plan(), editBlock: 3, editChange: { d in
                d.steps = [TimeBlock(name: "Writing", seconds: 1_200),
                           TimeBlock(name: "Move break", seconds: 300, isBreak: true, breakKind: .move),
                           TimeBlock(name: "Editing", seconds: 1_200),
                           TimeBlock(name: "Break", seconds: 300, isBreak: true)]
                d.duration = 3_000
            }),
            Scenario(name: "36-plan-scheduled-card", timers: [], blocks: plan(), confirmFor: 0),
            Scenario(name: "39-plan-undo-delete", timers: [], expanded: true, blocks: plan(), deletedFor: 1),
            Scenario(name: "37-plan-scheduled-session", timers: [writing], primary: writing.id, blocks: plan(), confirmFor: 3),
            Scenario(name: "38-plan-scheduled-dark", timers: [], blocks: plan(), dark: true, confirmFor: 3),
        ]
    }

    /// A day's plan around the current time: one block every day an hour from
    /// now, one starting now (for the prompt), and one later on.
    private func plan() -> [ScheduledBlock] {
        let cal = Calendar.current
        let now = Date()
        let minute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let key = Schedule.dayKey(now)
        let soon = min(1_380, (minute / 15 + 4) * 15)
        return [
            ScheduledBlock(name: "Deep work", startMinute: soon, duration: 5_400, days: Array(0...6), date: nil),
            ScheduledBlock(name: "Client call", startMinute: max(0, minute - 1), duration: 1_800, days: nil, date: key),
            ScheduledBlock(name: "Weekly planning", startMinute: min(1_410, soon + 120), duration: 1_800, days: [0, 1, 2, 3, 4, 5, 6], date: nil),
            {
                var b = ScheduledBlock(name: "Writing, Editing, Reading", startMinute: min(1_380, soon + 30), duration: 3_600, days: nil,
                                       date: key)
                b.steps = [TimeBlock(name: "Writing", seconds: 600), TimeBlock(name: "Editing", seconds: 1_200),
                           TimeBlock(name: "Reading", seconds: 1_800)]
                return b
            }(),
        ]
    }

    // MARK: - Rendering

    private func renderAll() async {
        // Every agreed feature, driven through the real objects, before any pictures.
        let checks = FeatureChecks.run(settings: settings, store: store)
        let summary = "Feature checks: \(checks.passed.count) passed, \(checks.failed.count) failed\n\(checks.text)\n"
        try? summary.write(to: directory.appendingPathComponent("feature-checks.txt"), atomically: true, encoding: .utf8)
        print(summary)
        if !checks.failed.isEmpty {
            FileHandle.standardError.write(summary.data(using: .utf8)!)
            exit(1)
        }

        for s in scenarios() {
            store.replaceAll(s.timers, primary: s.primary)
            settings.focusSoundEnabled = s.focusSound
            let ui = WidgetUIState()
            ui.expanded = s.expanded
            ui.hideHint = s.hideHint
            ui.alerting = s.alerting
            ui.shaking = s.shaking
            ui.idleMode = s.idleMode
            if s.editingSession { ui.editingSession = s.primary }
            if s.idleDial { ui.openIdleDial(1_800) }
            if s.typing { ui.typingID = s.primary }
            if s.renaming, let id = s.primary {
                ui.renamingID = id
                ui.draft = "Reply to emails"
            }
            if let value = s.dial, let id = s.primary {
                ui.dialID = id
                ui.dialValue = value
            }
            var prompt: ScheduleStore.Prompt?
            if let i = s.promptFor, i < s.blocks.count {
                prompt = .init(blockID: s.blocks[i].id, deadline: Date().addingTimeInterval(42))
            }
            schedule.replaceAll(s.blocks, prompt: prompt)
            if let i = s.deletedFor, i < s.blocks.count { ui.deleted = s.blocks[i] }
            if let i = s.confirmFor, i < s.blocks.count {
                ui.confirmation = .init(blockID: s.blocks[i].id, updated: false, until: Date().addingTimeInterval(15))
            }
            if let i = s.editBlock {
                ui.editBlock(i >= 0 && i < s.blocks.count ? s.blocks[i].id : nil, schedule: schedule, routine: s.routine)
                if i < 0 { ui.blockDraft?.name = "Weekly planning" }
                if let change = s.editChange, var d = ui.blockDraft {
                    change(&d)
                    ui.blockDraft = d
                }
            }
            for old in settings.savedSessions { settings.unsave(session: old.name) }
            for keep in s.saved.reversed() { settings.save(session: keep.name, steps: keep.steps) }
            s.configure?(ui)
            let actions = WidgetActions(
                openComposer: {}, openVoice: {}, acknowledge: {}, hide: {},
                resize: { _ in }, focusPanel: {}, releaseFocus: {}
            )
            let view = WidgetView(store: store, settings: settings, ui: ui, schedule: schedule, actions: actions)
            await render(view, name: s.name, dark: s.dark)
            // The menu bar's break panel, for the same break.
            let panels = ["80-break-move": "88-menu-break-move", "80b-break-workout": "88b-menu-break-workout",
                          "81-break-hydrate-dark": "88c-menu-break-hydrate-dark",
                          "80d-break-breathe-dark": "88d-menu-break-breathe-dark", "80i-break-move-dark": "88e-menu-break-move-dark",
                          "80j-break-workout-dark": "88f-menu-break-workout-dark", "80k-break-walk-dark": "88g-menu-break-walk-dark",
                          "80l-break-snack-dark": "88h-menu-break-snack-dark"]
            if let panelName = panels[s.name] {
                let panel = BreakMenuPanel(store: store, settings: settings, width: 300)
                    .background(Color(nsColor: .windowBackgroundColor))
                await render(panel, name: panelName, dark: s.dark)
            }
        }

        for old in settings.savedSessions { settings.unsave(session: old.name) }

        // The real path, end to end: typed text → parser → startSession. The
        // scenes above build timers directly, which once hid a bug where
        // starting a session dropped every block's break.
        store.replaceAll([], primary: nil)
        schedule.replaceAll([], prompt: nil)
        if let spec = SessionParser.parse("move 3m, writing 25m") {
            let started = store.startSession(name: "Real path", steps: spec.steps, remember: false)
            store.replaceAll(store.timers, primary: started.id)
            guard let live = store.primary, settings.breakNow(live) != nil else {
                FileHandle.standardError.write("Snapshot check failed: a typed \"move 3m\" session started without its break.\n".data(using: .utf8)!)
                exit(1)
            }
            let ui = WidgetUIState()
            let actions = WidgetActions(
                openComposer: {}, openVoice: {}, acknowledge: {}, hide: {},
                resize: { _ in }, focusPanel: {}, releaseFocus: {}
            )
            await render(WidgetView(store: store, settings: settings, ui: ui, schedule: schedule, actions: actions),
                         name: "89-break-real-path", dark: false)
            // Folded down to the slim row, in light and dark.
            ui.collapsedBreak = "\(live.id).\(TimerStore.breakKey(live))"
            await render(WidgetView(store: store, settings: settings, ui: ui, schedule: schedule, actions: actions),
                         name: "89c-break-collapsed", dark: false)
            await render(WidgetView(store: store, settings: settings, ui: ui, schedule: schedule, actions: actions),
                         name: "89d-break-collapsed-dark", dark: true)
            ui.collapsedBreak = nil
            await render(BreakMenuPanel(store: store, settings: settings, width: 300)
                            .background(Color(nsColor: .windowBackgroundColor)),
                         name: "89b-menu-break-real-path", dark: true)
        } else {
            FileHandle.standardError.write("Snapshot check failed: \"move 3m, writing 25m\" didn't parse.\n".data(using: .utf8)!)
            exit(1)
        }

        // Contact sheets: every break at each of its steps, drawn by the app.
        for kind in BreakKind.allCases {
            let list = BreakCatalog.all.filter { $0.kind == kind }
            let sheet = VStack(alignment: .leading, spacing: 8) {
                ForEach(list, id: \.id) { ex in
                    HStack(alignment: .top, spacing: 6) {
                        Text(ex.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.black)
                            .frame(width: 120, alignment: .leading)
                        ForEach(Array(sheetTimes(ex).enumerated()), id: \.offset) { _, t in
                            VStack(spacing: 2) {
                                BreakPicture(exercise: ex, color: kind.color, elapsed: { _ in t })
                                    .frame(width: 64, height: 80)
                                    .background(kind.color.opacity(0.08))
                                Text(breakCue(ex, at: t)?.cue.text ?? "")
                                    .font(.system(size: 7))
                                    .foregroundStyle(Color.black)
                                    .lineLimit(2)
                                    .frame(width: 64, height: 18, alignment: .top)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .background(Color.white)
            await render(sheet, name: "90-sheet-\(kind.rawValue)", dark: false)
        }

        // Launcher states.
        let runner = CommandRunner(store: store, settings: settings)
        let launcher: [(String, String, Bool, Bool)] = [
            ("20-launcher-first-run", "", false, false),
            ("21-launcher-task-only", "Draft proposal", false, false),
            ("22-launcher-task-and-time", "Draft proposal 45m", false, false),
            ("22d-launcher-task-and-time-dark", "Draft proposal 45m", false, true),
            ("23-launcher-number", "25", false, false),
            ("24-launcher-recents", "", true, false),
            ("25-launcher-dark-words", "Code review for an hour and a half", true, true),
            ("26-launcher-schedule", "Deep work 9-10:30 weekdays", true, false),
            ("26d-launcher-schedule-dark", "Deep work 9-10:30 weekdays", true, true),
            ("27-launcher-schedule-at", "Client call at 2pm for 30m", true, true),
            ("28-launcher-session", "Morning startup: inbox 10m, plan the day 10m, review calendar 5m", true, false),
            ("28d-launcher-session-dark", "Morning startup: inbox 10m, plan the day 10m, review calendar 5m", true, true),
            ("29-launcher-session-later", "10m writing, 20m editing, 30m reading, 15m email triage, starting at 11:30pm today", true, false),
            ("29b-launcher-session-dark", "10m writing, 20m editing, 30m reading", true, true),
            ("29c-launcher-routine", "Weekly planning 30m fri at 4pm", true, false),
            ("29d-launcher-routine-session", "Morning startup: inbox 10m, plan the day 10m, weekdays at 8:30am", true, false),
            // Typing "pomodoro" shows which breaks it will use (Move by default).
            ("29e-launcher-pomodoro-breaks", "pomodoro", true, false),
            ("29f-launcher-compact", "", true, false),
        ]
        for (name, text, returning, dark) in launcher {
            settings.forgetRecents()
            settings.hasWrittenTask = false
            if returning {
                settings.remember(task: "Reply to emails", seconds: 1_500)
                settings.remember(task: "Draft proposal", seconds: 2_700)
            }
            settings.launcherCompact = name == "29f-launcher-compact"
            let model = ComposerModel()
            model.text = text
            let view = ComposerView(
                model: model, settings: settings, voice: voice,
                preview: { runner.preview($0) },
                plan: { runner.plan($0) },
                submit: {}, startPreset: { _ in }, startRecent: { _ in }, startPomodoro: {}, planSession: {}, newRoutine: {},
                toggleVoice: {}, close: {}, resize: { _ in }
            )
            await render(view, name: name, dark: dark)
        }
        settings.launcherCompact = false

        // Settings: Quick starts chips, Open at Login, the rest.
        await render(SettingsView(settings: settings, onRecordingChanged: { _ in }, resetWidgetPosition: {})
                        .frame(width: 460, height: 900)
                        .background(Color(nsColor: .windowBackgroundColor)),
                     name: "52-settings", dark: false)

        // The menu bar icon: idle, running, paused and done, actual size and large.
        let icons: [(Double, String)] = [(0, "idle"), (0.6, "run"), (0.4, "pause"), (0, "done")]
        for dark in [false, true] {
            let strip = VStack(alignment: .leading, spacing: 14) {
                ForEach([18.0, 54.0], id: \.self) { size in
                    HStack(spacing: 18) {
                        ForEach(Array(icons.enumerated()), id: \.offset) { _, icon in
                            Image(nsImage: MenuBarIcon.image(remainingFraction: icon.0, mode: icon.1))
                                .renderingMode(.template)
                                .resizable()
                                .frame(width: size, height: size)
                                .foregroundStyle(dark ? Color.white : Color.black)
                        }
                    }
                }
            }
            .padding(16)
            .background(dark ? Color(white: 0.16) : Color(white: 0.93))
            await render(strip, name: dark ? "53b-menubar-icon-dark" : "53-menubar-icon", dark: dark)
        }

        // First-launch guide.
        settings.hasSeenWelcome = false
        await render(WelcomeView(settings: settings, tryIt: {}, close: {}).background(Color(nsColor: .windowBackgroundColor)), name: "40-welcome", dark: false)
        await render(WelcomeView(settings: settings, tryIt: {}, close: {}).background(Color(nsColor: .windowBackgroundColor)), name: "41-welcome-dark", dark: true)
        await render(WelcomeView(settings: settings, page: 1, tryIt: {}, close: {}).background(Color(nsColor: .windowBackgroundColor)), name: "42-welcome-hide", dark: false)
        await render(WelcomeView(settings: settings, page: 2, tryIt: {}, close: {}).background(Color(nsColor: .windowBackgroundColor)), name: "43-welcome-breaks", dark: false)
        await render(WelcomeView(settings: settings, page: 3, tryIt: {}, close: {}).background(Color(nsColor: .windowBackgroundColor)), name: "44b-welcome-help", dark: false)
        await render(WelcomeView(settings: settings, page: 4, tryIt: {}, close: {}).background(Color(nsColor: .windowBackgroundColor)), name: "44-welcome-login", dark: true)

        // Help: answered on this Mac from the bundled help center.
        let help = HelpEngine()
        for (name, question, dark) in [
            ("45-help-start", "", false),
            ("46-help-howto", "how do i hide the widget", false),
            ("46d-help-howto-dark", "how do i hide the widget", true),
            ("47-help-fix", "voice isn't hearing me", false),
            ("48-help-none", "write me a poem", false),
            ("49-help-dark", "can pomodoro breaks be stretches", true),
        ] {
            await render(HelpView(engine: help, question: question).background(Color(nsColor: .windowBackgroundColor)), name: name, dark: dark)
        }

        // "Show me": the step card, with and without keys to press.
        if let engine = help {
            let guide = GuideController()
            guide.targets = engine.targets
            let adjust = engine.topic("Change the time on a timer")
            let steps = zip(adjust.steps, adjust.targets).map { GuideStep(instruction: $0.0, target: $0.1) }
            guide.preview(title: adjust.title ?? "", steps: steps, index: 0)
            await render(GuideCard(guide: guide), name: "49b-guide-card", dark: false)
            // The demonstration: the pointer clicks the circled control, then it's your turn.
            let adjustStep = steps.firstIndex { $0.target == "widget.adjust" } ?? 0
            guide.preview(title: adjust.title ?? "", steps: steps, index: adjustStep)
            await render(VStack(alignment: .leading, spacing: 14) {
                ZStack(alignment: .topLeading) {
                    Button("Adjust time…") {}
                        .buttonStyle(QuietButtonStyle(prominent: true))
                        .padding(.horizontal, 16).padding(.vertical, 15)
                    GuideRing().frame(width: 124, height: 52)
                    GuidePointerView(model: GuidePointerModel()).offset(x: 34, y: 6)
                }
                GuideCard(guide: guide)
            }, name: "49b2-guide-watch", dark: false)
            guide.preview(title: adjust.title ?? "", steps: steps, index: adjustStep, phase: .yourTurn)
            await render(GuideCard(guide: guide), name: "49b3-guide-your-turn", dark: false)
            let hide = engine.topic("Hide the widget")
            guide.preview(title: hide.title ?? "", steps: zip(hide.steps, hide.targets).map { GuideStep(instruction: $0.0, target: $0.1) }, index: 0,
                          pressing: true)
            await render(GuideCard(guide: guide), name: "49c-guide-card-keys", dark: true)
            guide.preview(title: "Change a break while it's on", steps: [GuideStep(instruction: "Click Swap to get a different one.", target: "break.swap")],
                          index: 0, note: engine.targets["break.swap"]?.needs)
            await render(GuideCard(guide: guide), name: "49d-guide-card-note", dark: false)
            await render(HelpView(engine: engine, group: "Sessions").background(Color(nsColor: .windowBackgroundColor)), name: "49e-help-group", dark: false)
            // Report a bug: empty, then filled in with the email preview.
            await render(HelpView(engine: engine, report: BugReport()).background(Color(nsColor: .windowBackgroundColor)),
                         name: "49f-bug-report", dark: false)
            let filled = BugReport(area: .widget, happened: "I paused a timer and the clock kept counting down",
                                   expected: "The clock stops until I press play", frequency: .sometimes,
                                   screenshotName: "Screenshot 2026-12-28 at 2.41 PM.png")
            await render(HelpView(engine: engine, report: filled).background(Color(nsColor: .windowBackgroundColor)),
                         name: "49g-bug-report-filled", dark: false)
            await render(HelpView(engine: engine, report: filled).background(Color(nsColor: .windowBackgroundColor)),
                         name: "49h-bug-report-dark", dark: true)
            let whole = HelpModel()
            whole.report = filled
            await render(BugReportPage(model: whole).padding(20).frame(width: 480)
                            .background(Color(nsColor: .windowBackgroundColor)),
                         name: "49g2-bug-report-whole-form", dark: false)
            await render(HelpView(engine: engine, question: "I found a bug").background(Color(nsColor: .windowBackgroundColor)),
                         name: "49i-help-found-a-bug", dark: false)
        }

        // Every control Help can point at, seen on screen in some scene above.
        // Report-only for now: listed in feature-checks.txt.
        if let engine = help {
            let notSeen = engine.targets.filter { $0.value.place != "keys" && !GuideAnchors.shared.seen.contains($0.key) }.keys.sorted()
            let line = "Help pointer targets: \(engine.targets.count - notSeen.count - engine.targets.values.filter { $0.place == "keys" }.count) seen on screen, \(notSeen.count) not seen in these scenes: \(notSeen.joined(separator: ", "))\n"
            let file = directory.appendingPathComponent("feature-checks.txt")
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                handle.write(line.data(using: .utf8)!)
                try? handle.close()
            }
            print(line)
        }

        await renderStoreShots(runner: runner)
    }

    // MARK: - App Store screenshots

    private enum ShotLayout { case stacked, side }

    /// Marketing screenshots at 2880×1800 (Apple's largest Mac size): a headline
    /// beside the real UI, scaled up, on a dark ember backdrop.
    /// Snapshots show a mid-morning day whatever the build machine's clock
    /// says: shift the time zone so it's about 10am. Runs before any store
    /// (which keeps its own calendar) is created.
    static func useMidMorningClock() {
        let utc = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: Date())
        var offset = 10 * 3_600 - ((utc.hour ?? 0) * 3_600 + (utc.minute ?? 0) * 60)
        if offset > 14 * 3_600 { offset -= 86_400 }
        if offset < -12 * 3_600 { offset += 86_400 }
        if let zone = TimeZone(secondsFromGMT: offset / 900 * 900) { NSTimeZone.default = zone }
    }

    private func renderStoreShots(runner: CommandRunner) async {

        let writing = running("Draft proposal", total: 2_700, left: 1_920.4)
        let morning = session("Morning startup", step: 1, left: 371.4)
        var cycle = PomodoroCycle()
        cycle.round = 2
        let pomo = running(nil, total: 1_500, left: 931.4, pomodoro: cycle)
        let today = Schedule.dayKey(Date())
        var sprint = ScheduledBlock(name: "Writing sprint", startMinute: 14 * 60, duration: 3_600, days: nil, date: today)
        sprint.steps = [TimeBlock(name: "Writing", seconds: 1_200), TimeBlock(name: "Editing", seconds: 1_500),
                        TimeBlock(name: "Reading", seconds: 900)]
        let plan = [
            ScheduledBlock(name: "Deep work", startMinute: 9 * 60, duration: 5_400, days: Array(0...6), date: nil),
            ScheduledBlock(name: "Client call", startMinute: 11 * 60 + 30, duration: 1_800, days: nil, date: today),
            sprint,
            ScheduledBlock(name: "Inbox zero", startMinute: 16 * 60 + 30, duration: 1_200, days: Array(0...6), date: nil),
        ]

        func widget(_ timers: [DriftTimer], primary: UUID?, blocks: [ScheduledBlock] = [], focus: Bool = false,
                    configure: (WidgetUIState) -> Void = { _ in }) -> WidgetView {
            store.replaceAll(timers, primary: primary)
            settings.focusSoundEnabled = focus
            schedule.replaceAll(blocks, prompt: nil)
            let ui = WidgetUIState()
            configure(ui)
            let actions = WidgetActions(openComposer: {}, openVoice: {}, acknowledge: {}, hide: {},
                                        resize: { _ in }, focusPanel: {}, releaseFocus: {})
            return WidgetView(store: store, settings: settings, ui: ui, schedule: schedule, actions: actions)
        }

        // 1. The launcher: a whole session in one line.
        settings.forgetRecents()
        settings.hasWrittenTask = true
        let model = ComposerModel()
        model.text = "Morning startup: inbox 10m, plan the day 10m, review calendar 5m"
        let launcher = ComposerView(
            model: model, settings: settings, voice: voice,
            preview: { runner.preview($0) }, plan: { runner.plan($0) },
            submit: {}, startPreset: { _ in }, startRecent: { _ in }, startPomodoro: {}, planSession: {}, newRoutine: {},
            toggleVoice: {}, close: {}, resize: { _ in }, autofocus: false
        )
        await renderShot(
            name: "store-1-launcher",
            headline: "Type your plan.\n\(AppInfo.name) keeps the time.",
            sub: "Press ⌥ Space in any app. One line for a task, or a whole session of time blocks.",
            layout: .stacked
        ) {
            launcher.fixedSize().scaleEffect(1.7).position(x: 720, y: 560)
        }

        // 2. A session running, block by block.
        let w2 = widget([morning], primary: morning.id) { ui in ui.expanded = true }
        await renderShot(name: "store-2-session", headline: "Time blocks that\nhand off on their own.",
                         sub: "Inbox, then planning, then your calendar: each block starts as the last one ends, with a moment to breathe between.",
                         layout: .side) {
            w2.fixedSize().scaleEffect(1.9).position(x: 1_060, y: 450)
        }

        // 3. The planner timeline.
        let w3 = widget([], primary: nil, blocks: plan) { ui in
            ui.editBlock(sprint.id, schedule: self.schedule, routine: false)
        }
        await renderShot(name: "store-3-planner", headline: "Plan a session.\nDrag it into place.",
                         sub: "Pull either end to resize, drag the middle to move, and click + to add a block. It starts on time.",
                         layout: .side) {
            // The editor is tall: keep it whole inside the frame.
            w3.fixedSize().scaleEffect(0.98).position(x: 1_060, y: 450)
        }

        // 4. Today and routines.
        let w4 = widget([writing], primary: writing.id, blocks: plan) { ui in ui.expanded = true }
        await renderShot(name: "store-4-today", headline: "Today at a glance.\nRoutines repeat.",
                         sub: "Type “Deep work 9–10:30 weekdays” once. When it's time, \(AppInfo.name) asks, then starts it.",
                         layout: .side) {
            w4.fixedSize().scaleEffect(1.8).position(x: 1_060, y: 450)
        }

        // 5. The dial.
        let w5 = widget([writing], primary: writing.id) { ui in
            ui.dialID = writing.id
            ui.dialValue = 1_920
        }
        await renderShot(name: "store-5-dial", headline: "Click the time.\nTurn the dial.",
                         sub: "Drag a minute at a time, or double-click and type it. Quick lengths are one tap away.",
                         layout: .side) {
            w5.fixedSize().scaleEffect(1.75).position(x: 1_060, y: 455)
        }

        // 6. Pomodoro with focus sound.
        let w6 = widget([pomo], primary: pomo.id, focus: true) { ui in ui.expanded = true }
        await renderShot(name: "store-6-pomodoro", headline: "Pomodoro and soft\nfocus sounds.",
                         sub: "25/5, 50/10 or 90/15 cycles. Rain, ocean, fireplace, lo-fi and more, made on your Mac.",
                         layout: .side) {
            w6.fixedSize().scaleEffect(1.95).position(x: 1_060, y: 450)
        }
        settings.focusSoundEnabled = false

        // The paywall, for App Review's in-app purchase screenshot.
        var selected = Purchases.ID.lifetime
        let binding = Binding(get: { selected }, set: { selected = $0 })
        for (name, dark) in [("50-paywall", false), ("51-paywall-dark", true)] {
            let plans = Purchases.ID.plans.map { Purchases.plan($0, price: nil) }
            let view = PaywallView(plans: plans, selected: binding, busy: nil,
                                   message: nil, buy: { _ in }, restore: {}, close: {})
                .background(Color(nsColor: .windowBackgroundColor))
            await render(view, name: name, dark: dark)
        }

        // Settings › Breaks, with Move opened.
        let breaks = Form { BreakSettingsSection(settings: settings) }
            .formStyle(.grouped)
            .frame(width: 460)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
        await render(breaks, name: "85-settings-breaks", dark: false)
        let home = BreaksHomeView(settings: settings, start: { _, _, _ in })
            .background(Color(nsColor: .windowBackgroundColor))
        await render(home, name: "86-breaks-home", dark: false)
        await render(home, name: "86b-breaks-home-dark", dark: true)
    }

    /// The embers on the store backdrop: the same 70 every time, scattered low on a 1440x900 canvas.
    private static let storeEmbers: [(x: Double, y: Double, r: Double, a: Double)] = {
        var seed: UInt64 = 0x7E3A_51C9
        func rnd() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(UInt64(1) << 53)
        }
        return (0..<70).map { _ in
            let x = rnd() * 1_440
            let y = 900 * (0.35 + 0.65 * pow(rnd(), 0.6))
            let r = 1.0 + rnd() * 2.2
            return (x: x, y: y, r: r, a: 0.2 + 0.6 * rnd() * (y / 900))
        }
    }()

    private func renderShot<Content: View>(name: String, headline: String, sub: String, layout: ShotLayout,
                                           @ViewBuilder content: () -> Content) async {
        let cream = Color(red: 0.96, green: 0.93, blue: 0.90)
        let canvas = ZStack(alignment: .topLeading) {
            // The site's hearth: near-black, a glow rising from the base, a few embers.
            Color(red: 0.047, green: 0.039, blue: 0.031)
            RadialGradient(colors: [Color(red: 1.0, green: 0.55, blue: 0.25).opacity(0.5),
                                    Color(red: 0.80, green: 0.28, blue: 0.10).opacity(0.16), .clear],
                           center: UnitPoint(x: 0.5, y: 1.15), startRadius: 20, endRadius: 820)
            // Plain shapes, not Canvas: Canvas crashed the snapshot run on CI's Macs (Metal).
            ForEach(Self.storeEmbers.indices, id: \.self) { i in
                let e = Self.storeEmbers[i]
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 1, green: 0.9, blue: 0.75).opacity(e.a),
                                                  Color(red: 1, green: 0.55, blue: 0.2).opacity(e.a * 0.6), .clear],
                                         center: .center, startRadius: 0, endRadius: e.r * 4))
                    .frame(width: e.r * 8, height: e.r * 8)
                    .position(x: e.x, y: e.y)
            }
            }
            switch layout {
            case .stacked:
                VStack(spacing: 14) {
                    Text(headline.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 58, weight: .semibold))
                        .foregroundStyle(cream)
                    Text(sub)
                        .font(.system(size: 24))
                        .foregroundStyle(cream.opacity(0.62))
                }
                .multilineTextAlignment(.center)
                .frame(width: 1_200)
                .position(x: 720, y: 150)
            case .side:
                VStack(alignment: .leading, spacing: 20) {
                    Text(headline)
                        .font(.system(size: 60, weight: .semibold))
                        .foregroundStyle(cream)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(sub)
                        .font(.system(size: 24))
                        .foregroundStyle(cream.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 560, alignment: .leading)
                .position(x: 96 + 280, y: 450)
            }
            content()
        }
        .frame(width: 1_440, height: 900)
        .environment(\.colorScheme, .dark)

        let hosting = NSHostingView(rootView: canvas)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.frame = NSRect(x: 0, y: 0, width: 1_440, height: 900)
        let window = SnapshotWindow(contentRect: NSRect(x: -5_000, y: -5_000, width: 1_440, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.orderFrontRegardless()
        self.window = window
        try? await Task.sleep(nanoseconds: 900_000_000)
        hosting.layoutSubtreeIfNeeded()

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2_880, pixelsHigh: 1_800,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = NSSize(width: 1_440, height: 900)
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        // App Store screenshots must not have an alpha channel.
        guard let cg = rep.cgImage,
              let ctx = CGContext(data: nil, width: 2_880, height: 1_800, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 2_880, height: 1_800))
        guard let flat = ctx.makeImage() else { return }
        let out = NSBitmapImageRep(cgImage: flat)
        if let png = out.representation(using: .png, properties: [:]) {
            try? png.write(to: directory.appendingPathComponent("\(name).png"))
            print("snapshot \(name) 2880x1800")
        }
        window.orderOut(nil)
    }

    private func render<V: View>(_ content: V, name: String, dark: Bool) async {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let backdrop = dark ? Color(red: 0.13, green: 0.12, blue: 0.11) : Color(red: 0.86, green: 0.85, blue: 0.83)
        let framed = content
            .padding(28)
            .background(backdrop)
            .environment(\.colorScheme, dark ? .dark : .light)

        let hosting = NSHostingView(rootView: framed)
        hosting.appearance = appearance
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = SnapshotWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = hosting
        window.orderFrontRegardless()
        self.window = window

        // Let SwiftUI lay out, settle animations and resize.
        try? await Task.sleep(nanoseconds: 700_000_000)
        let finalSize = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: finalSize)
        window.setContentSize(finalSize)
        hosting.layoutSubtreeIfNeeded()
        try? await Task.sleep(nanoseconds: 200_000_000)

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: directory.appendingPathComponent("\(name).png"))
            print("snapshot \(name) \(Int(finalSize.width))x\(Int(finalSize.height))")
        }
        window.orderOut(nil)
    }
}

/// GitHub's Macs have standard-resolution screens, so views there draw at 1x and
/// enlarged widgets come out soft. This window says it's on a high-resolution
/// screen, so every layer draws with enough pixels for a sharp 2880x1800 shot.
final class SnapshotWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 4 }
}
#endif

/// Moments to draw for a break on its contact sheet: partway into each new
/// pose for movements; evenly through the break for snacks and drinks.
@MainActor
private func sheetTimes(_ ex: BreakExercise) -> [Double] {
    if ex.kind == .snack || ex.kind == .hydrate {
        return [0, 0.2, 0.4, 0.6, 0.8, 0.999].map { ex.pictureTime(elapsed: $0 * 300, length: 300) }
    }
    var out: [Double] = [], t = 0.0, last = ""
    for step in ex.steps {
        if step.cue.pose != last, out.count < 7 { out.append(t + step.cue.secs * 0.7) }
        last = step.cue.pose
        t += step.cue.secs
    }
    return out
}
