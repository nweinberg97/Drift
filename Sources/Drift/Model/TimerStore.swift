import AppKit
import Combine
import DriftCore
import Foundation

@MainActor
protocol TimerStoreDelegate: AnyObject {
    /// A timer reached zero. `late` is true when it ended well before Drift
    /// noticed (the Mac was asleep, or Drift wasn't running) — in that case
    /// we stay silent rather than chime about something long past.
    func timerStore(_ store: TimerStore, didFinish timer: DriftTimer, late: Bool)
    /// A timer was created by the user.
    func timerStore(_ store: TimerStore, didStart timer: DriftTimer)
    /// Running timers or their end times changed (start, pause, adjust,
    /// cancel…). Notifications and focus sound resync on this.
    func timerStoreScheduleDidChange(_ store: TimerStore)
    /// A session's time block ended and the next one is up (now, or after a hand-off).
    func timerStore(_ store: TimerStore, didFinishBlock finished: String, in timer: DriftTimer, late: Bool)
}

/// Owns every timer. All timing is timestamp-based (see `DriftTimer`), so the
/// store only needs to wake up when something visible changes.
@MainActor
final class TimerStore: ObservableObject {
    @Published private(set) var timers: [DriftTimer] = []
    /// The clock the UI renders against. Updated once per visible second.
    @Published private(set) var now = Date()
    @Published private(set) var primaryID: UUID?

    weak var delegate: TimerStoreDelegate?

    private let settings: AppSettings
    private var ticker: Timer?
    private let fileURL: URL
    private var observers: [NSObjectProtocol] = []

    init(settings: AppSettings, fileURL: URL? = nil) {
        self.settings = settings
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let dir = support.appendingPathComponent("Drift", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("timers.json")
        }
        load()

        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.tick() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.tick() }
        })
    }

    // MARK: - Derived

    /// The timer the widget features: the user's explicit pick if it's still
    /// around, else the most recently started running timer, else whatever
    /// is left.
    var primary: DriftTimer? {
        if let id = primaryID, let t = timers.first(where: { $0.id == id }) { return t }
        return timers.filter(\.isRunning).max(by: { ($0.startedAt ?? $0.createdAt) < ($1.startedAt ?? $1.createdAt) })
            ?? timers.first(where: \.isPaused)
            ?? timers.last
    }

    /// Everything except the primary, soonest-ending first.
    var others: [DriftTimer] {
        let primaryID = primary?.id
        return timers
            .filter { $0.id != primaryID }
            .sorted { lhs, rhs in
                let l = sortKey(lhs), r = sortKey(rhs)
                return l.0 != r.0 ? l.0 < r.0 : l.1 < r.1
            }
    }

    private func sortKey(_ t: DriftTimer) -> (Int, TimeInterval) {
        if t.isFinished { return (0, -(t.finishedAt?.timeIntervalSinceReferenceDate ?? 0)) }
        if t.isRunning { return (1, t.remaining(at: now)) }
        return (2, t.remaining(at: now))
    }

    var hasRunning: Bool { timers.contains(where: \.isRunning) }

    func timer(_ id: UUID) -> DriftTimer? { timers.first { $0.id == id } }

    // MARK: - Commands

    @discardableResult
    func create(seconds: TimeInterval, name: String? = nil, pomodoro: PomodoroCycle? = nil) -> DriftTimer {
        let current = Date()
        var timer = DriftTimer(name: name, duration: pomodoro?.currentDuration ?? seconds, createdAt: current, pomodoro: pomodoro)
        timer.start(at: current)
        timers.append(timer)
        primaryID = timer.id
        if let name, pomodoro == nil { settings.remember(task: name, seconds: seconds) }
        delegate?.timerStore(self, didStart: timer)
        commit()
        return timer
    }

    // Saved sessions, for the widget's Save button and its save prompts.
    func isSaved(session name: String) -> Bool { settings.isSaved(session: name) }
    func savedMatches(session name: String, steps: [TimeBlock]) -> Bool { settings.savedMatches(session: name, steps: steps) }
    func save(session name: String, steps: [TimeBlock]) { objectWillChange.send(); settings.save(session: name, steps: steps) }
    func unsave(session name: String) { objectWillChange.send(); settings.unsave(session: name) }
    /// Keeps a running session's changed blocks in its saved version, in its place in the list.
    func updateSaved(session name: String, steps: [TimeBlock]) {
        objectWillChange.send()
        settings.update(saved: name, name: name, steps: steps)
    }

    /// Starts a session: time blocks that run back to back, one timer.
    @discardableResult
    func startSession(name: String?, steps: [TimeBlock], remember: Bool = true) -> DriftTimer {
        let current = Date()
        // Keep each block's break kind and activity: dropping them turned
        // "move 3m" into a plain timer, with no picture and no break card.
        let blocks = steps.map {
            TimeBlock(name: $0.name, seconds: max(60, $0.seconds),
                      isBreak: $0.isBreak, breakKind: $0.breakKind, activity: $0.activity)
        }
        var timer = DriftTimer(name: name, duration: blocks.first?.seconds ?? settings.defaultDuration, createdAt: current)
        timer.steps = blocks
        timer.stepIndex = 0
        timer.start(at: current)
        timers.append(timer)
        primaryID = timer.id
        if remember, let name { settings.remember(session: name, steps: blocks) }
        delegate?.timerStore(self, didStart: timer)
        commit()
        return timer
    }

    /// Done early: on to the next time block now (or finish on the last one).
    func nextBlock(_ id: UUID) {
        guard let t = timer(id) else { return }
        if t.nextBlock == nil {
            // Finished on purpose: the Time's up card shows, without the chime.
            mutate(id) { $0.finish(at: Date()) }
            primaryID = id
            return
        }
        mutate(id) { $0.advanceStep(at: Date(), fromEnd: false) }
    }

    // MARK: Editing a running session

    /// Changes the time blocks still to come. The timer keeps running.
    func editUpcoming(_ id: UUID, _ transform: (inout [TimeBlock]) -> Void) {
        mutate(id) { $0.editUpcoming(transform) }
    }

    /// Edit mode's − / + on the current block: a change to the plan, so the
    /// extra-time limit doesn't apply. Returns false when it would leave
    /// less than a minute.
    @discardableResult
    func resizeCurrentBlock(_ id: UUID, by delta: TimeInterval) -> Bool {
        var ok = false
        mutate(id) { ok = $0.resizeCurrentBlock(by: delta, at: Date()) }
        return ok
    }

    /// −/+ on a session's current block: a change to the plan, not extra time,
    /// so the grace period doesn't limit it. A planned session keeps its end
    /// time when it can: its last block gives or takes the difference.
    @discardableResult
    func nudgeBlock(_ id: UUID, by delta: TimeInterval) -> Bool {
        var ok = false
        mutate(id) { t in
            guard t.resizeCurrentBlock(by: delta, at: Date()) else { return }
            ok = true
            if t.blockID != nil, var s = t.steps {
                let last = s.count - 1
                if last > t.step, s[last].seconds - delta >= 60 {
                    s[last].seconds -= delta
                    t.steps = s
                }
            }
        }
        return ok
    }

    /// A planned session's time changed in the planner while it runs: what's
    /// left (this block and the ones after it) is fitted to the new end. Before,
    /// the current block took all of the time and the rest ran past the end.
    func refit(_ id: UUID, toEnd end: Date) {
        let now = Date()
        mutate(id) { t in
            guard let s = t.steps, s.indices.contains(t.step), !t.isFinished else { return }
            let left = t.remaining(at: now)
            let rest = [TimeBlock(name: s[t.step].name, seconds: left)] + Array(s[(t.step + 1)...])
            let fitted = ScheduleStore.fit(rest, to: max(60, end.timeIntervalSince(now)))
            t.setRemaining(max(60, fitted[0].seconds), at: now)
            if var after = t.steps {
                after.replaceSubrange((t.step + 1)..., with: fitted.dropFirst())
                t.steps = after
            }
        }
    }

    func renameCurrentBlock(_ id: UUID, to name: String) {
        mutate(id) { $0.renameCurrentBlock(name) }
    }

    /// Edits the block at session index `i`, if it's still to come. The index
    /// is checked against the session as it is now, so a hand-off mid-edit
    /// can't change the wrong block.
    func editBlock(_ id: UUID, at i: Int, _ body: (inout [TimeBlock], Int) -> Void) {
        guard let t = timer(id), i > t.step else { return }
        let k = i - t.step - 1
        editUpcoming(id) { up in
            guard up.indices.contains(k) else { return }
            body(&up, k)
        }
    }

    func applyEdit(_ id: UUID, _ edit: BlockEdit, at i: Int) {
        editBlock(id, at: i) { up, k in up.apply(edit, at: k) }
    }

    /// "+ Add a break" while running: one in every gap from the current block
    /// on (including right after it), or one at the end when there's no gap.
    func addBreaks(_ id: UUID, _ kind: BreakKind?) {
        mutate(id) { t in
            guard var s = t.steps else { return }
            s.addBreaks(kind, after: t.step)
            t.steps = s
        }
    }

    /// Dragging an upcoming block to a new place. Both indices are session
    /// indices and must be after the current block.
    func moveBlock(_ id: UUID, from: Int, to: Int) {
        guard let t = timer(id), from > t.step, to > t.step else { return }
        mutate(id) { t in
            guard var s = t.steps else { return }
            s.moveBlock(from: from, to: to)
            t.steps = s
        }
    }

    /// Edit mode's Done: blocks you cleared get a name back.
    func finishEditing(_ id: UUID) {
        mutate(id) { $0.nameEmptyBlocks() }
    }

    /// The hand-off card's Start now.
    func startWaiting(_ id: UUID) { mutate(id) { $0.startWaiting(at: Date()) } }

    /// The hand-off card's Pause: wait for Start instead of counting down.
    func holdWaiting(_ id: UUID) { mutate(id) { if $0.waitUntil != nil { $0.waitUntil = .distantFuture } } }

    /// How much more time this timer (or time block) may get. `.infinity` without a grace period.
    func extraLeft(_ t: DriftTimer) -> TimeInterval {
        if t.isSession && !settings.extraInSessions { return 0 }
        guard settings.gracePeriod > 0 else { return .infinity }
        return max(0, settings.gracePeriod - t.extraSoFar)
    }

    func startPomodoro(focus: TimeInterval, rest: TimeInterval) {
        create(seconds: focus, pomodoro: PomodoroCycle(focus: focus, rest: rest))
    }

    /// Pomodoro: end the current phase now and start the next one.
    func skipPhase(_ id: UUID) { mutate(id) { $0.advancePomodoro(from: Date()) } }

    /// Guided breaks: a different activity of the same kind.
    /// Where each break's current activity began, in seconds into the break,
    /// so a picture swapped in starts at its first step instead of part way.
    private(set) var activityStarts: [UUID: (block: String, activity: String, at: TimeInterval)] = [:]

    /// Identifies the break a timer is on now (step or Pomodoro round).
    static func breakKey(_ t: DriftTimer) -> String {
        "\(t.stepIndex ?? -1).\(t.pomodoro?.round ?? 0).\(t.pomodoro?.isBreak == true ? 1 : 0)"
    }

    private func markActivityStart(_ id: UUID) {
        guard let t = timers.first(where: { $0.id == id }), let now = settings.breakNow(t) else { return }
        activityStarts[id] = (Self.breakKey(t), now.activity.name, max(0, t.duration - t.remaining(at: Date())))
    }

    /// Seconds into the current activity, and how long it has until the break ends.
    func activityClock(_ t: DriftTimer, activity: String, at date: Date) -> (elapsed: Double, length: Double) {
        let inBreak = max(0, t.duration - t.remaining(at: date))
        var start = 0.0
        if let s = activityStarts[t.id], s.block == Self.breakKey(t), s.activity == activity { start = min(s.at, inBreak) }
        return (inBreak - start, max(1, t.duration - start))
    }

    func swapBreak(_ id: UUID) {
        defer { markActivityStart(id) }
        mutate(id) { t in
            if var c = t.pomodoro, c.isBreak, let kind = c.breakKind {
                c.activity = settings.pickActivity(kind, avoiding: c.activity).name
                t.pomodoro = c
            } else if var steps = t.steps, let i = t.stepIndex, steps.indices.contains(i), steps[i].isBreak, let kind = steps[i].breakKind {
                steps[i].activity = settings.pickActivity(kind, avoiding: steps[i].activity).name
                t.steps = steps
            }
        }
    }

    /// Guided breaks: change the running break to another kind or activity,
    /// from the break card. The clock keeps running.
    func setBreak(_ id: UUID, kind: BreakKind, activity: String?) {
        defer { markActivityStart(id) }
        mutate(id) { t in
            let pick = activity ?? settings.pickActivity(kind).name
            if var c = t.pomodoro, c.isBreak {
                c.breakKind = kind
                c.activity = pick
                t.pomodoro = c
            } else if var steps = t.steps, let i = t.stepIndex, steps.indices.contains(i), steps[i].isBreak {
                steps[i].breakKind = kind
                steps[i].activity = pick
                if BreakKind.read(steps[i].name) != nil || steps[i].name == "Break" { steps[i].name = "\(kind.title) break" }
                t.steps = steps
            }
        }
    }

    /// Pomodoro: your break kinds changed while it runs. The break coming up
    /// (not one already under way) is chosen again from the new set.
    func rechooseNextBreak(_ id: UUID) {
        mutate(id) { t in
            if var c = t.pomodoro, !c.isBreak { c.breakKind = nil; c.activity = nil; t.pomodoro = c }
        }
    }

    /// Guided breaks: end the break now and go back to work.
    func endBreak(_ id: UUID) {
        guard let t = timer(id) else { return }
        if t.pomodoro?.isBreak == true { skipPhase(id) } else if t.currentBlock?.isBreak == true { nextBlock(id) }
    }

    var hasFinished: Bool { timers.contains(where: \.isFinished) }

    func toggle(_ id: UUID) { mutate(id) { $0.toggle(at: Date()) } }
    func pause(_ id: UUID) { mutate(id) { $0.pause(at: Date()) } }
    func resume(_ id: UUID) { mutate(id) { $0.start(at: Date()) } }

    /// Adds or removes time. Adding respects "Extra time in sessions" and the
    /// grace period; returns false when nothing could be added.
    @discardableResult
    func adjust(_ id: UUID, by delta: TimeInterval) -> Bool {
        guard let t = timer(id) else { return false }
        var d = delta
        if d > 0 {
            d = min(d, extraLeft(t))
            guard d >= 1 else { return false }
        }
        var ok = false
        mutate(id) { timer in
            ok = timer.adjust(by: d, at: Date())
            guard ok else { return }
            if d > 0 { timer.recordExtra(d) }
            if var steps = timer.steps, steps.indices.contains(timer.step), !timer.isFinished {
                steps[timer.step].seconds = max(60, steps[timer.step].seconds + d)
                // A scheduled session keeps its end time: extra comes out of the last block.
                let last = steps.count - 1
                if timer.blockID != nil, d > 0, last > timer.step, steps[last].seconds - d >= 60 { steps[last].seconds -= d }
                timer.steps = steps
            }
        }
        return ok
    }

    /// A break is yours to stretch or shorten a minute at a time, whatever the
    /// extra-time and grace settings say about work blocks.
    @discardableResult
    func adjustBreak(_ id: UUID, by delta: TimeInterval) -> Bool {
        var ok = false
        mutate(id) { timer in
            ok = timer.adjust(by: delta, at: Date())
            guard ok else { return }
            if var steps = timer.steps, steps.indices.contains(timer.step), !timer.isFinished {
                steps[timer.step].seconds = max(60, steps[timer.step].seconds + delta)
                timer.steps = steps
            }
        }
        return ok
    }

    /// `extra`: the extra time this change brings the timer to in total (the dial).
    func setRemaining(_ id: UUID, seconds: TimeInterval, extra: TimeInterval? = nil) {
        mutate(id) {
            $0.setRemaining(seconds, at: Date())
            if let extra { $0.setExtra(extra) }
        }
    }

    func rename(_ id: UUID, to name: String?) {
        var trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        trimmed = trimmed.prefix(1).uppercased() + trimmed.dropFirst()
        let value: String? = trimmed.isEmpty ? nil : trimmed
        // In a session, the label is the current time block.
        if let t = timer(id), t.isSession {
            guard let value else { return }
            mutate(id) { timer in
                if var steps = timer.steps, steps.indices.contains(timer.step) {
                    steps[timer.step].name = value
                    timer.steps = steps
                }
            }
            return
        }
        mutate(id) { $0.name = value }
        if let value, let t = timer(id), t.pomodoro == nil { settings.remember(task: value, seconds: t.duration) }
    }

    /// Marks a timer as the run of a scheduled block on a given day.
    func attachBlock(_ id: UUID, block: UUID, day: String) {
        mutate(id) {
            $0.blockID = block
            $0.blockDay = day
        }
    }

    func duplicate(_ id: UUID) {
        guard let t = timer(id) else { return }
        let copy = t.duplicated(at: Date())
        timers.append(copy)
        delegate?.timerStore(self, didStart: copy)
        commit()
    }

    /// Cancel, delete and dismiss are the same gesture: the timer goes away.
    func remove(_ id: UUID) {
        timers.removeAll { $0.id == id }
        if primaryID == id { primaryID = nil }
        commit()
    }

    func removeAllFinished() {
        timers.removeAll(where: \.isFinished)
        commit()
    }

    func makePrimary(_ id: UUID) {
        primaryID = id
    }

    /// Snapshot rendering only: replace every timer at once.
    func replaceAll(_ newTimers: [DriftTimer], primary: UUID?) {
        timers = newTimers
        primaryID = primary
        now = Date()
    }

    // MARK: - Ticking

    /// Re-evaluates the clock: completes due timers, expires finished ones,
    /// and schedules the next wake-up.
    func tick() {
        let current = Date()
        now = current
        var changed = false
        var finished: [(DriftTimer, Bool)] = []
        var handedOff: [(String, DriftTimer, Bool)] = []

        // Hand-off cards whose countdown ran out: the next block starts.
        for index in timers.indices where timers[index].waitIsOver(at: current) {
            timers[index].startWaiting(at: current)
            changed = true
        }

        for index in timers.indices where timers[index].shouldFinish(at: current) {
            let end = timers[index].endDate ?? current
            let late = current.timeIntervalSince(end) > 60
            if let block = timers[index].currentBlock, timers[index].nextBlock != nil {
                // A session moves on to its next time block.
                timers[index].advanceStep(at: late ? current : end, fromEnd: true, delay: late ? 0 : settings.betweenBlocks.delay)
                handedOff.append((block.name, timers[index], late))
            } else if timers[index].pomodoro != nil {
                finished.append((timers[index], late))
                // Roll into the next phase from now, so a long sleep doesn't
                // leave a half-elapsed break behind.
                timers[index].advancePomodoro(from: late ? current : end)
            } else {
                timers[index].finish(at: current)
                finished.append((timers[index], late))
            }
            changed = true
        }

        if let retention = settings.finishedRetention.interval {
            let before = timers.count
            timers.removeAll { t in
                guard let at = t.finishedAt else { return false }
                return current.timeIntervalSince(at) >= retention
            }
            if timers.count != before { changed = true }
        }

        if changed || !handedOff.isEmpty { commit(scheduleOnly: false) }
        for (name, timer, late) in handedOff {
            delegate?.timerStore(self, didFinishBlock: name, in: timer, late: late)
        }
        for (timer, late) in finished {
            delegate?.timerStore(self, didFinish: timer, late: late)
        }
        scheduleNextTick()
    }

    /// Wakes exactly when the primary display would change, or when any timer
    /// ends — never on a busy 10 Hz loop.
    private func scheduleNextTick() {
        ticker?.invalidate()
        ticker = nil
        let current = Date()
        var delays: [TimeInterval] = []

        for t in timers {
            if let end = t.endDate {
                let remaining = end.timeIntervalSince(current)
                delays.append(remaining)
                // Next whole-second boundary of this timer's countdown.
                let fraction = remaining - remaining.rounded(.down)
                delays.append(fraction > 0.001 ? fraction : 1)
            }
            if let wait = t.waitUntil, wait != .distantFuture {
                delays.append(wait.timeIntervalSince(current))
            }
            if let at = t.finishedAt, let retention = settings.finishedRetention.interval {
                delays.append(at.addingTimeInterval(retention).timeIntervalSince(current))
            }
        }
        guard let next = delays.filter({ $0 > -1 }).min() else { return }

        let timer = Timer(timeInterval: max(0.02, next + 0.005), repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.tick() }
        }
        timer.tolerance = 0.02
        // .common so the clock keeps moving while menus are open.
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    // MARK: - Persistence

    private func mutate(_ id: UUID, _ body: (inout DriftTimer) -> Void) {
        guard let index = timers.firstIndex(where: { $0.id == id }) else { return }
        body(&timers[index])
        commit()
    }

    private func commit(scheduleOnly: Bool = false) {
        // Guided breaks: fill in the break kind and activity where one's due.
        for index in timers.indices { settings.guide(&timers[index]) }
        now = Date()
        save()
        delegate?.timerStoreScheduleDidChange(self)
        if !scheduleOnly { scheduleNextTick() }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode([DriftTimer].self, from: data)
        else { return }
        timers = saved
        // Anything that ended while Drift wasn't running is finished, quietly.
        let current = Date()
        for index in timers.indices where timers[index].shouldFinish(at: current) {
            if timers[index].pomodoro != nil {
                timers[index].advancePomodoro(from: current)
            } else if timers[index].nextBlock != nil {
                timers[index].advanceStep(at: current, fromEnd: true, delay: .infinity)
            } else {
                timers[index].finish(at: current)
            }
        }
        scheduleNextTick()
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(timers)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Drift: failed to save timers: \(error.localizedDescription)")
        }
    }
}
