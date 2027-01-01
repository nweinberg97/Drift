import DriftCore
import Foundation

/// Every feature we agreed on, driven through the app's real objects the way
/// the launcher, widget and menu drive them. Runs in CI before the snapshots;
/// any failure fails the build and is listed by name.
@MainActor
enum FeatureChecks {
    struct Report {
        var passed: [String] = []
        var failed: [String] = []
        var text: String {
            (passed.map { "PASS  \($0)" } + failed.map { "FAIL  \($0)" }).joined(separator: "\n")
        }
    }

    static func run(settings: AppSettings, store: TimerStore) -> Report {
        var report = Report()
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok {
                report.passed.append(name)
            } else {
                let d = detail()
                report.failed.append(d.isEmpty ? name : "\(name): \(d)")
            }
        }
        func reset() {
            store.replaceAll([], primary: nil)
        }
        let runner = CommandRunner(store: store, settings: settings)

        // MARK: Defaults
        check("Shortcuts default to ⌥Space, ⌥T and ⌥V",
              settings.shortcuts[.newTimer]?.display == "⌥ Space"
                && settings.shortcuts[.toggleWidget]?.display == "⌥T"
                && settings.shortcuts[.voice]?.display == "⌥V",
              "got \(settings.shortcuts[.newTimer]?.display ?? "-"), \(settings.shortcuts[.toggleWidget]?.display ?? "-"), \(settings.shortcuts[.voice]?.display ?? "-")")
        check("Pomodoro short breaks default to Move, Hydrate and Breathe, mixed", Set(settings.breakShortKinds) == [.move, .hydrate, .breathe] && settings.breakMix, "\(settings.breakShortKinds) mix \(settings.breakMix)")
        check("Launcher starts showing everything (compact is opt-in)", settings.launcherCompact == false)
        check("Guided breaks are on by default", settings.guidedBreaks)
        check("Embers are on by default", settings.embers)

        // MARK: Timers from the launcher
        reset()
        _ = runner.run("Write the intro 25m")
        if let t = store.timers.first {
            check("“Write the intro 25m” starts a 25-minute timer for the intro",
                  store.timers.count == 1 && (t.name ?? "").lowercased().contains("intro") && t.duration == 1_500 && t.isRunning,
                  "count \(store.timers.count), name \(t.name ?? "nil"), \(t.duration)s, running \(t.isRunning)")
        } else {
            check("“Write the intro 25m” starts a timer", false, "no timer")
        }
        check("A timer you start goes to Recents", settings.recents.contains { $0.name.lowercased().contains("intro") })

        reset()
        _ = runner.run("45m")
        check("A bare length (“45m”) starts a 45-minute timer", store.timers.first?.duration == 2_700,
              "\(store.timers.first?.duration ?? -1)")

        // MARK: Pause, adjust, rename, cancel, more than one
        reset()
        let t1 = store.create(seconds: 600, name: "Adjust me")
        store.pause(t1.id)
        check("Pause stops the clock", store.timer(t1.id)?.isPaused == true)
        store.resume(t1.id)
        check("Resume starts it again", store.timer(t1.id)?.isRunning == true)
        let before = store.timer(t1.id)?.remaining(at: Date()) ?? 0
        let added = store.adjust(t1.id, by: 300)
        let afterAdd = store.timer(t1.id)?.remaining(at: Date()) ?? 0
        check("+5 min adds five minutes", added && abs(afterAdd - before - 300) < 3, "before \(before), after \(afterAdd)")
        _ = store.adjust(t1.id, by: -300)
        let afterTake = store.timer(t1.id)?.remaining(at: Date()) ?? 0
        check("−5 min takes five minutes off", abs(afterTake - before) < 3, "before \(before), after \(afterTake)")
        store.setRemaining(t1.id, seconds: 1_200)
        let set = store.timer(t1.id)?.remaining(at: Date()) ?? 0
        check("Adjust time… sets the time left exactly", abs(set - 1_200) < 3, "\(set)")
        store.rename(t1.id, to: "renamed task")
        check("Rename changes the name (first letter capitalised)", store.timer(t1.id)?.name == "Renamed task",
              store.timer(t1.id)?.name ?? "nil")
        let t2 = store.create(seconds: 300, name: "Laundry")
        check("Two timers can run at once", store.timers.filter(\.isRunning).count == 2)
        store.remove(t2.id)
        check("Cancel removes just that timer", store.timer(t2.id) == nil && store.timer(t1.id) != nil)

        // MARK: Sessions, breaks, saved and recent
        reset()
        settings.forgetRecents()
        _ = runner.run("email 15m, stretch 5m, deep work 50m")
        if let s = store.timers.first, let steps = s.steps {
            check("A typed session becomes one timer with its blocks in order",
                  s.isSession && steps.map(\.seconds) == [900, 300, 3_000], "\(steps.map(\.seconds))")
            check("“stretch 5m” in a session is a Move break",
                  steps.count == 3 && steps[1].isBreak && steps[1].breakKind == .move,
                  "isBreak \(steps.count == 3 && steps[1].isBreak), kind \(String(describing: steps.count == 3 ? steps[1].breakKind : nil))")
        } else {
            check("A typed session starts", false, "no session timer")
        }
        check("A session you run goes to Recent, not Saved",
              !settings.recentSessions.isEmpty && settings.savedSessions.isEmpty,
              "recent \(settings.recentSessions.count), saved \(settings.savedSessions.count)")

        let steps = [TimeBlock(name: "Plan", seconds: 600), TimeBlock(name: "Write", seconds: 1_800)]
        settings.save(session: "Morning", steps: steps)
        check("Save keeps a session under Saved", settings.isSaved(session: "morning"))
        if case .session = runner.plan("Morning") {
            check("Typing a saved session's name runs it", true)
        } else {
            check("Typing a saved session's name runs it", false, "launcher plan was \(runner.plan("Morning"))")
        }
        settings.forgetRecents()
        check("Clear all empties Recents but keeps Saved",
              settings.recents.isEmpty && settings.recentSessions.isEmpty && settings.isSaved(session: "Morning"))
        settings.remember(task: "Keep me", seconds: 600)
        settings.remember(task: "Drop me", seconds: 600)
        if let drop = settings.recents.first(where: { $0.name == "Drop me" }) {
            settings.forget(recent: drop.id)
        }
        check("× removes one recent and keeps the rest",
              settings.recents.map(\.name) == ["Keep me"], "\(settings.recents.map(\.name))")
        settings.unsave(session: "Morning")
        check("Unsave removes a saved session", !settings.isSaved(session: "Morning"))

        // MARK: Saved sessions: edit, rename, delete with Undo
        settings.save(session: "Alpha", steps: steps)
        settings.save(session: "Beta", steps: steps)
        settings.save(session: "Gamma", steps: steps)
        let longer = [TimeBlock(name: "Plan", seconds: 900), TimeBlock(name: "Write", seconds: 1_800), TimeBlock.rest(.walk, seconds: 300)]
        settings.update(saved: "Beta", name: "Beta two", steps: longer)
        check("Editing a saved session renames it and keeps its place",
              settings.savedSessions.map(\.name) == ["Gamma", "Beta two", "Alpha"] && settings.savedSessions[1].steps.count == 3,
              "\(settings.savedSessions.map(\.name))")
        settings.update(saved: "Beta two", name: "alpha", steps: steps)
        check("Renaming onto another saved session's name replaces that one",
              settings.savedSessions.map(\.name) == ["Gamma", "alpha"], "\(settings.savedSessions.map(\.name))")
        if let gamma = settings.savedSessions.first, let i = settings.unsave(session: "gamma") {
            check("Deleting a saved session says where it was, for Undo", i == 0 && !settings.isSaved(session: "Gamma"), "\(i)")
            settings.restore(saved: gamma, at: i)
            check("Undo puts a deleted saved session back where it was",
                  settings.savedSessions.map(\.name) == ["Gamma", "alpha"], "\(settings.savedSessions.map(\.name))")
        } else {
            check("Deleting a saved session", false, "nothing to delete")
        }
        var ran = steps
        ran[0].extra = 300
        ran[1].activity = "Anything"
        check("A run with extra time still matches its saved session", settings.savedMatches(session: "Alpha", steps: ran))
        ran[1].seconds += 300
        check("Longer blocks no longer match the saved session", !settings.savedMatches(session: "Alpha", steps: ran))

        // Changing a saved session while it runs asks whether to keep the changes.
        reset()
        settings.save(session: "Deep work", steps: steps)
        let deep = store.startSession(name: "Deep work", steps: steps, remember: false)
        let ui = WidgetUIState()
        ui.beginEditing(deep)
        store.editBlock(deep.id, at: 1) { up, k in up[k].seconds += 600 }
        if let now = store.timer(deep.id) { ui.endEditing(now, store: store) }
        check("Changing a saved session while it runs asks to save the changes", ui.askSave == deep.id)
        if let now = store.timer(deep.id) { ui.answerSave(now, keep: true, store: store) }
        check("Save changes updates the saved session",
              settings.savedSessions.first { $0.id == "deep work" }?.steps.last?.seconds == 2_400 && ui.askSave == nil,
              "\(settings.savedSessions.first { $0.id == "deep work" }?.steps.map(\.seconds) ?? [])")
        if let now = store.timer(deep.id) {
            ui.beginEditing(now)
            ui.endEditing(now, store: store)
        }
        check("Closing the editor with no changes doesn't ask", ui.askSave == nil)
        for s in settings.savedSessions { settings.unsave(session: s.name) }
        reset()

        // MARK: Planned sessions: − / + and changing the plan while it runs
        let planned = store.startSession(name: "Planned", steps: [TimeBlock(name: "A", seconds: 1_200),
                                                                 TimeBlock(name: "B", seconds: 1_200)], remember: false)
        store.attachBlock(planned.id, block: UUID(), day: "today")
        store.nudgeBlock(planned.id, by: 300)
        let nudged = store.timer(planned.id)?.steps?.map(\.seconds) ?? []
        check("+ on a planned session changes its block and keeps the end", nudged == [1_500, 900], "\(nudged)")
        store.refit(planned.id, toEnd: Date().addingTimeInterval(3_600))
        if let t = store.timer(planned.id), let st = t.steps {
            let end = t.remaining(at: Date()) + st.dropFirst().reduce(0) { $0 + $1.seconds }
            check("A planned session moved in the planner ends at its new end", abs(end - 3_600) < 5,
                  "ends in \(Int(end))s, blocks \(st.map(\.seconds))")
        }
        let plain = store.startSession(name: "Plain", steps: [TimeBlock(name: "A", seconds: 600),
                                                              TimeBlock(name: "B", seconds: 600)], remember: false)
        store.nudgeBlock(plain.id, by: -300)
        check("− on a session shortens the block you're on",
              store.timer(plain.id)?.steps?.map(\.seconds) == [300, 600], "\(store.timer(plain.id)?.steps?.map(\.seconds) ?? [])")
        reset()

        // MARK: Pomodoro
        reset()
        _ = runner.run("pomodoro")
        if var p = store.timers.first, p.pomodoro != nil {
            settings.guide(&p)
            check("Pomodoro starts, and its first break is one of your kinds", p.pomodoro?.breakKind.map { settings.breakShortKinds.contains($0) } == true,
                  "\(String(describing: p.pomodoro?.breakKind))")
            store.rechooseNextBreak(p.id)
            check("Changing break kinds mid-Pomodoro chooses the coming break again", store.timer(p.id)?.pomodoro?.breakKind != nil,
                  "\(String(describing: store.timer(p.id)?.pomodoro?.breakKind))")
        } else {
            check("“pomodoro” starts a Pomodoro", false, "no pomodoro timer")
        }
        let defaultKinds = settings.breakShortKinds
        settings.toggleShortKind(.walk)
        check("Picking Walk adds it to the Pomodoro breaks", settings.breakShortKinds.contains(.walk), "\(settings.breakShortKinds)")
        settings.toggleShortKind(.walk)
        check("Unpicking Walk takes it out again", settings.breakShortKinds == defaultKinds, "\(settings.breakShortKinds)")
        settings.breakShortKinds = [.walk]
        settings.toggleShortKind(.walk)
        check("The last kind can't be unpicked", settings.breakShortKinds == [.walk], "\(settings.breakShortKinds)")
        settings.breakShortKinds = defaultKinds
        var lastAny: BreakKind?
        var anyRepeats = false
        var anyKinds = Set<BreakKind>()
        for _ in 0..<30 {
            let k = settings.anyKind()
            if k == lastAny { anyRepeats = true }
            lastAny = k
            anyKinds.insert(k)
        }
        check("“Pick one for me” mixes kinds and never repeats one twice in a row", !anyRepeats && anyKinds.count >= 3, "\(anyKinds)")
        reset()

        // MARK: Planning
        if case let .schedule(spec) = runner.plan("Email at 1pm for 30m") {
            check("“Email at 1pm for 30m” plans it for later today", spec.startMinute == 13 * 60 && spec.days == nil,
                  "start \(spec.startMinute), days \(String(describing: spec.days))")
        } else {
            check("“Email at 1pm for 30m” plans it for later today", false, "\(runner.plan("Email at 1pm for 30m"))")
        }
        if case let .schedule(spec) = runner.plan("Deep work 9-10:30 weekdays") {
            check("“Deep work 9-10:30 weekdays” makes a weekday routine", spec.days == [1, 2, 3, 4, 5],
                  "days \(String(describing: spec.days))")
        } else {
            check("“Deep work 9-10:30 weekdays” makes a weekday routine", false, "\(runner.plan("Deep work 9-10:30 weekdays"))")
        }
        // A routine said without a time goes to the planner, filled in.
        do {
            var opened: RoutineIntent?
            runner.openRoutine = { opened = $0 }
            let r = runner.routine("Wednesdays record YouTube content")
            check("“Wednesdays record YouTube content” is a routine for Wednesdays", r?.days == [3] && r?.name == "Record YouTube content", "\(String(describing: r))")
            _ = runner.run("Mondays, actually Wednesdays record YouTube content for 2 hours")
            check("Saying it opens the planner with the days and length filled in", opened?.days == [3] && opened?.duration == 7_200, "\(String(describing: opened))")
            check("A plain timer is still a timer", runner.routine("Reply to emails 25m") == nil)
            runner.openRoutine = nil
        }

        // MARK: Break library: basic, safe, all drawable
        let move = BreakCatalog.all.filter { $0.kind == .move }
        let walk = BreakCatalog.all.filter { $0.kind == .walk }
        check("At least 14 Move and 12 Walk breaks", move.count >= 14 && walk.count >= 12, "move \(move.count), walk \(walk.count)")
        // What you're told to do: the name and every on-screen step. ("Step jacks" are
        // jacks without the jump, so the word "jack" alone isn't a problem.)
        let risky = ["jump", "burpee", "high knee", "lunge", "plank", "sprint", "run in place", "hamstring"]
        let flagged = BreakCatalog.all.filter { ex in
            let said = ([ex.name] + ex.steps.map(\.cue.text)).joined(separator: " ").lowercased()
            return risky.contains { said.contains($0) }
        }.map(\.name)
        check("No jumping or risky moves in the library", flagged.isEmpty, flagged.joined(separator: ", "))
        let slugs = BreakCatalog.all.map(\.slug)
        check("Every break has its own id", Set(slugs).count == slugs.count)

        // MARK: Help
        if let help = HelpEngine() {
            check("Help loads inside the app", true)
            let expected = [
                "How do I start a timer?": "Start a timer",
                "How do I hide or show the widget?": "Hide the widget|Show the widget again",
                "Where did my widget go?": "Show the widget again",
                "How do I add a break to a session?": "Add a break to a session",
                "How do I save a session?": "Save a session",
                "How do I make a routine?": "Make a routine",
                "Can Pomodoro breaks be stretches?": "Choose your Pomodoro breaks",
                "How do I open Temro at login?": "Open Temro at login",
                "My routine didn't start": "My plan didn't start",
            ]
            for question in help.browse.popular + ["How do I make a routine?", "Can Pomodoro breaks be stretches?", "How do I open Temro at login?", "How do I save a session?"] {
                let a = help.answer(question)
                let want = expected[question]?.split(separator: "|").map(String.init) ?? []
                check("Help answers “\(question)”", a.isAnswered && (want.isEmpty || want.contains(a.plainTopic)),
                      "got \(a.plainTopic)")
            }
            let tip = help.answer("My routine didn't start")
            check("Help's own example “My routine didn't start” gets its fix", tip.plainTopic == "My plan didn't start", tip.plainTopic)
            check("Help says no to things outside Temro", !help.answer("write me a poem").isAnswered)
        } else {
            check("Help loads inside the app", false, "HelpEngine() returned nil")
        }

        reset()
        settings.forgetRecents()
        return report
    }
}
