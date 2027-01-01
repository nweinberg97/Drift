import AppKit
import DriftCore
import SwiftUI

// MARK: - Idle (no timers)

/// Nothing running: a clear Start, a few one-tap lengths, and the launcher one
/// click away. No frozen 25:00 to fiddle with.
struct IdleRow: View {
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let scale: CGFloat
    let actions: WidgetActions

    private var hasPlan: Bool { settings.featurePlan && !schedule.blocks.isEmpty }

    /// Something else is open under it (the planner, a saved session, the dial).
    private var busy: Bool { ui.blockDraft != nil || ui.idleDial || ui.savedDraft != nil }
    /// The start options show when it's open and nothing else is.
    private var showOptions: Bool { ui.idleOpen && !busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Two honest doors: the launcher (say or type the quick things)
            // and the planner (lay out sessions and routines by hand).
            HStack(spacing: 6 * scale) {
                Button { actions.openComposer() } label: {
                    HStack(spacing: 7 * scale) {
                        Image(systemName: ui.voiceEnabled ? "mic.fill" : "keyboard")
                            .font(.system(size: 11 * scale, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        Text(ui.voiceEnabled ? "Say or type a task" : "Type a task")
                            .font(.system(size: 13 * scale, weight: .medium))
                            .foregroundStyle(Theme.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        if let shortcut = settings.shortcuts[.newTimer] { KeyCaps(text: shortcut.display) }
                    }
                    .padding(.horizontal, 10 * scale)
                    .frame(height: 30 * scale)
                    .background(RoundedRectangle(cornerRadius: 9 * scale, style: .continuous).fill(Theme.control))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Opens the launcher: say or type it, like “Emails 25m”")
                .accessibilityLabel("Say or type a task. Opens the launcher")
                .guideAnchor("widget.launch")
                Button {
                    ui.editBlock(nil, schedule: schedule)
                    actions.focusPanel()
                } label: {
                    Image(systemName: "calendar").font(.system(size: 12 * scale, weight: .semibold))
                }
                .buttonStyle(IconButtonStyle(size: 30 * scale))
                .help("Plan a session or routine: blocks, breaks and days")
                .accessibilityLabel("Plan")
                .guideAnchor("widget.planIdle")
                Button {
                    if busy {
                        ui.blockDraft = nil
                        ui.savedDraft = nil
                        ui.idleDial = false
                        actions.releaseFocus()
                    } else {
                        ui.idleOpen.toggle()
                        if hasPlan { ui.expanded = ui.idleOpen }
                    }
                } label: {
                    Image(systemName: ui.idleOpen || busy ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10 * scale, weight: .bold))
                }
                .buttonStyle(ExpandButtonStyle(scale: scale, highlighted: false))
                .help(ui.idleOpen || busy ? "Fold it to one line" : "Show ways to start")
                .accessibilityLabel(ui.idleOpen || busy ? "Collapse" : "Expand")
                .guideAnchor("widget.arrow")
            }
            .padding(.leading, 8 * scale)
            .padding(.trailing, 8 * scale)
            .padding(.vertical, 8 * scale)

            if showOptions {
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                VStack(alignment: .leading, spacing: 6 * scale) {
                    Text("Start one now")
                        .font(.system(size: 11 * scale, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryText)
                    startRow
                    kindsRow
                }
                .padding(.horizontal, 10 * scale)
                .padding(.top, 9 * scale)
                .padding(.bottom, 6 * scale)
                HStack(spacing: 6) {
                    // Help lives here only while nothing runs; the open widget's
                    // footer has it otherwise, so there's never two.
                    if !ui.expanded { Button { actions.openHelp() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "questionmark.circle").font(.system(size: 10.5, weight: .semibold))
                            Text("Help")
                        }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .help("Ask how to do anything, in your own words")
                    .guideAnchor("widget.help") }
                    Spacer(minLength: 4)
                    Text("drag to move")
                        .font(.system(size: 10.5 * scale))
                        .foregroundStyle(Theme.tertiaryText)
                }
                .padding(.leading, 5 * scale)
                .padding(.trailing, 12 * scale)
                .padding(.bottom, 7 * scale)
            }

            if hasPlan, !ui.expanded, ui.confirmation == nil, !busy, let next = schedule.next() {
                NextBlockLine(entry: next.entry, tomorrow: next.tomorrow, ui: ui, schedule: schedule, actions: actions, scale: scale)
                    .padding(.leading, -20 * scale)
                    .padding(.top, -2)
            }
        }
    }

    /// A few lengths, one tap each, and the dial for any other.
    private var startRow: some View {
        let lengths: [TimeInterval] = [300, 900, 1_500, 2_700, 3_600]
        return HStack(spacing: 5 * scale) {
            ForEach(lengths, id: \.self) { seconds in
                Button(TimeFormatter.compact(seconds)) { store.create(seconds: seconds) }
                    .buttonStyle(LauncherChipStyle(scale: scale))
                    .help("Start \(TimeFormatter.compact(seconds)) now")
                    .accessibilityLabel("Start \(TimeFormatter.spoken(seconds))")
            }
            Button {
                ui.blockDraft = nil
                ui.openIdleDial(settings.defaultDuration)
                actions.focusPanel()
            } label: {
                Image(systemName: "timer").font(.system(size: 11.5 * scale, weight: .semibold))
            }
            .buttonStyle(LauncherChipStyle(scale: scale))
            .help("Pick any length on the dial")
            .accessibilityLabel("Pick any length")
        }
    }

    /// Pomodoro, a session of blocks, or a routine.
    private var kindsRow: some View {
        HStack(spacing: 5 * scale) {
            if settings.featurePomodoro {
                Menu {
                    Button("25 / 5") { store.startPomodoro(focus: 1_500, rest: 300) }
                    Button("50 / 10") { store.startPomodoro(focus: 3_000, rest: 600) }
                    Button("90 / 15") { store.startPomodoro(focus: 5_400, rest: 900) }
                } label: {
                    kindLabel("arrow.triangle.2.circlepath", "Pomodoro")
                } primaryAction: {
                    store.startPomodoro(focus: 1_500, rest: 300)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("25 min focus, 5 min break, on repeat. Hold for 50 / 10 or 90 / 15.")
                .accessibilityLabel("Start a Pomodoro")
            }
            if settings.featurePlan {
                Button { openEditor(routine: false, start: nil, days: nil) } label: { kindLabel("list.bullet", "Session") }
                    .buttonStyle(.plain)
                    .help("Plan blocks that run back to back, later today")
                    .guideAnchor("widget.plan")
                Button { openEditor(routine: true, start: 9 * 60, days: [1, 2, 3, 4, 5]) } label: { kindLabel("repeat", "Routine") }
                    .buttonStyle(.plain)
                    .help("Something that repeats on set days, like weekdays at 9")
            }
        }
    }

    private func kindLabel(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10 * scale, weight: .semibold))
            Text(title)
        }
        .font(.system(size: 12 * scale, weight: .medium))
        .foregroundStyle(Theme.secondaryText)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .frame(height: 26 * scale)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.control))
        .contentShape(Rectangle())
    }

    private func openEditor(routine: Bool, start: Int?, days: [Int]?) {
        ui.idleDial = false
        ui.editBlock(nil, schedule: schedule, routine: routine, start: start, days: days)
        actions.focusPanel()
    }
}

/// A tab of the idle widget's Start now · Later today · Routine switch.
struct IdleTabStyle: ButtonStyle {
    let selected: Bool
    let scale: CGFloat
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5 * scale, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected || hovering ? Theme.primaryText : Theme.secondaryText)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 22 * scale)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Theme.surface : Color.clear)
                    .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1, y: 0.5)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// The launcher's chip, for the idle widget: soft fill, darker on hover.
struct LauncherChipStyle: ButtonStyle {
    let scale: CGFloat
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12 * scale, weight: .medium).monospacedDigit())
            .foregroundStyle(hovering ? Theme.primaryText : Theme.secondaryText)
            .lineLimit(1)
            .fixedSize()
            .frame(maxWidth: .infinity)
            .frame(height: 26 * scale)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed || hovering ? Theme.controlHover : Theme.control)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A one-tap length in the idle widget.
struct StartChipStyle: ButtonStyle {
    let scale: CGFloat
    var prominent = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12 * scale, weight: .semibold).monospacedDigit())
            .foregroundStyle(prominent ? Color.white : Theme.primaryText)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, (prominent ? 12 : 6) * scale)
            .frame(maxWidth: prominent ? nil : .infinity)
            .frame(height: 28 * scale)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? Theme.accent : (configuration.isPressed || hovering ? Theme.controlHover : Theme.control))
            )
            .brightness(prominent && hovering ? 0.05 : 0)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

// MARK: - Time's up

/// What finished, with one big button. Replaces the small ×.
struct TimesUpCard: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let scale: CGFloat
    let actions: WidgetActions

    private var name: String { timer.name ?? "\(TimeFormatter.compact(timer.duration)) timer" }

    private var detail: String {
        var s = timer.isSession
            ? "\(timer.steps?.count ?? 0) time blocks · \(TimeFormatter.spoken(timer.sessionTotal))"
            : "\(TimeFormatter.spoken(timer.duration)) complete"
        if settings.featurePlan, let next = schedule.next(), !next.tomorrow, next.entry.state == .next,
           next.entry.occurrence.start.timeIntervalSince(schedule.now) < 3_600 {
            s += " · Next: \(next.entry.occurrence.name) at \(Schedule.time(next.entry.occurrence.startMinute))"
        }
        return s
    }

    /// Pointer over the card: the nudge stops so Done holds still.
    @State private var hovering = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !ui.shaking || hovering)) { context in
            let n = ui.shaking && !hovering ? Self.nudge(context.date) : (dx: 0, angle: 0)
            card(bell: n.angle)
                .offset(x: n.dx)
        }
        .onHover { hovering = $0 }
    }

    /// Every four seconds: a short, damped nudge of at most 3 points, and the
    /// bell swings. Stays inside the widget's own padding.
    static func nudge(_ date: Date) -> (dx: CGFloat, angle: Double) {
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4)
        guard t < 0.6 else { return (0, 0) }
        let p = t / 0.6
        let wave = sin(p * .pi * 6) * (1 - p)
        return (CGFloat(wave * 3), wave * 16)
    }

    @ViewBuilder
    private func card(bell: Double) -> some View {
        let room = store.extraLeft(timer)
        let canAdd = !timer.isSession || settings.extraInSessions
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: timer.isSession ? "checkmark" : "bell.fill")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(bell), anchor: .top)
                Text(timer.isSession ? "SESSION COMPLETE" : "TIME’S UP")
                    .font(.system(size: 11, weight: .semibold))
                    .kerning(0.4)
                Spacer(minLength: 6)
                if let at = timer.finishedAt {
                    Text(at, style: .time)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.tertiaryText)
                }
                Button { actions.acknowledge(); ui.expanded.toggle() } label: {
                    Image(systemName: ui.expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10 * scale, weight: .bold))
                }
                .buttonStyle(ExpandButtonStyle(scale: scale, highlighted: false))
                .help(ui.expanded ? "Collapse" : "Show all timers")
                .accessibilityLabel(ui.expanded ? "Collapse" : "Show all timers")
            }
            .foregroundStyle(Theme.accent)

            Text(name)
                .font(.system(size: 17 * scale, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .padding(.top, 3)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            HStack(spacing: 6) {
                Button { actions.acknowledge(); store.remove(timer.id) } label: {
                    Text("Done").frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(scale: scale, prominent: true))
                .keyboardShortcut(.defaultAction)
                .help("Clear it")
                if canAdd {
                    Button(room.isInfinite || room >= 300 ? "+5 min" : "+\(TimeFormatter.compact(max(60, room)))") {
                        actions.acknowledge()
                        store.adjust(timer.id, by: 300)
                    }
                    .buttonStyle(CardButtonStyle(scale: scale))
                    .disabled(room < 1)
                    .help(room < 1 ? "Grace period used" : "A little more time")
                }
                Button(timer.isSession ? "Run again" : "Restart") {
                    actions.acknowledge()
                    if timer.isSession, let steps = timer.steps {
                        let name = timer.name
                        store.remove(timer.id)
                        store.startSession(name: name, steps: steps, remember: false)
                    } else {
                        store.resume(timer.id)
                    }
                }
                .buttonStyle(CardButtonStyle(scale: scale))
            }
            .padding(.top, 11)
            saveLine
        }
        .padding(.leading, 13 * scale)
        .padding(.trailing, 8 * scale)
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(timer.isSession ? "Session complete" : "Time's up"): \(name)")
    }

    /// A session's name, when it can be saved: more than one block, and
    /// a name to save it under.
    private var sessionName: String? {
        guard timer.isSession, (timer.steps?.count ?? 0) > 1,
              let name = timer.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    /// Changes to a saved session still waiting on "Save these changes?";
    /// or, for a session that isn't saved, Save session. Planned sessions
    /// already come back on their own, so they aren't offered it.
    @ViewBuilder
    private var saveLine: some View {
        if let name = sessionName, let steps = timer.steps {
            if ui.askSave == timer.id {
                SaveChangesRow(name: name, scale: scale,
                               keep: { actions.acknowledge(); ui.answerSave(timer, keep: true, store: store) },
                               skip: { actions.acknowledge(); ui.answerSave(timer, keep: false, store: store) })
                    .padding(.top, 10)
                    .padding(.trailing, 5 * scale)
            } else if ui.justSaved.contains(timer.id), settings.isSaved(session: name) {
                SaveOfferRow(saved: true, scale: scale, save: {}, edit: {
                    actions.acknowledge()
                    if let session = settings.savedSessions.first(where: { $0.id == name.lowercased() }) {
                        ui.editSaved(session)
                        actions.focusPanel()
                    }
                })
                .padding(.top, 10)
                .padding(.trailing, 5 * scale)
            } else if timer.blockID == nil, !settings.isSaved(session: name) {
                SaveOfferRow(saved: false, scale: scale, save: {
                    actions.acknowledge()
                    store.save(session: name, steps: steps)
                    ui.justSaved.insert(timer.id)
                }, edit: {})
                .padding(.top, 10)
                .padding(.trailing, 5 * scale)
            }
        }
    }
}

struct CardButtonStyle: ButtonStyle {
    let scale: CGFloat
    var prominent = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5 * min(scale, 1.15), weight: .semibold))
            .foregroundStyle(prominent ? Color.white : Theme.primaryText)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 30 * min(scale, 1.15))
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? Theme.accent : (configuration.isPressed || hovering ? Theme.controlHover : Theme.control))
            )
            .brightness(prominent && hovering ? 0.05 : 0)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

// MARK: - Sessions

/// Between time blocks: "✓ Inbox done · Next: Plan the day, 10m · starts in 8s".
struct HandoffCard: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let wait = timer.waitUntil ?? .distantFuture
            let manual = wait == .distantFuture
            let left = max(0, wait.timeIntervalSince(context.date))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text("\(timer.handoff ?? "Time block") done")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                }
                Text("Next: \(timer.currentBlock?.name ?? ""), \(TimeFormatter.compact(timer.duration))\(manual ? "" : " · starts in \(Int(left.rounded(.up)))s")")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .padding(.leading, 18)
                HStack(spacing: 5) {
                    Button("Start now") { store.startWaiting(timer.id) }
                        .buttonStyle(PillButtonStyle(prominent: true))
                    if !manual {
                        Button("Pause") { store.holdWaiting(timer.id) }
                            .buttonStyle(PillButtonStyle())
                    }
                }
                .padding(.leading, 18)
                .padding(.top, 6)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.13)))
            .padding(6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(timer.handoff ?? "Time block") done. Next: \(timer.currentBlock?.name ?? "")")
    }
}

/// A thin bar for the whole session, one segment per time block.
struct SessionBar: View {
    let timer: DriftTimer
    let steps: [TimeBlock]
    let now: Date
    let width: CGFloat

    var body: some View {
        let total = max(1, steps.reduce(0) { $0 + $1.seconds })
        let gaps = CGFloat(max(0, steps.count - 1)) * 2
        HStack(spacing: 2) {
            ForEach(Array(steps.enumerated()), id: \.offset) { item in
                let w = max(3, (width - gaps) * CGFloat(item.element.seconds / total))
                // Breaks show in their kind's colour.
                let tint = item.element.isBreak ? (item.element.breakKind?.color ?? Theme.secondaryText) : Theme.accent
                ZStack(alignment: .leading) {
                    Capsule().fill(item.offset < timer.step ? tint.opacity(0.45)
                                   : item.element.isBreak ? tint.opacity(0.22) : Theme.control)
                    if item.offset == timer.step {
                        Capsule().fill(tint).frame(width: max(2, w * CGFloat(timer.progress(at: now))))
                    }
                }
                .frame(width: w, height: 3)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Every time block in the session with its clock time. Edit turns it into
/// an editor while the timer keeps running: the current block can get more
/// or less time, and anything still to come can be renamed, resized,
/// reordered, deleted, or joined by new blocks and breaks.
struct SessionList: View {
    let timer: DriftTimer
    let steps: [TimeBlock]
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var ui: WidgetUIState
    let scale: CGFloat
    /// Gives the widget the keyboard when editing starts, and hands it back after.
    var takeKeyboard: () -> Void = {}
    var returnKeyboard: () -> Void = {}
    private var editing: Bool { ui.editingSession == timer.id }
    @State private var rowDrag: RowDrag?

    private static let nudge: TimeInterval = 300

    var body: some View {
        let times = starts()
        let end = (times.last ?? store.now).addingTimeInterval(steps.last?.seconds ?? 0)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(timer.name ?? "Session")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                    Text(editing ? "Ends \(clock(end))" : "Block \(timer.step + 1) of \(steps.count) · ends \(clock(end))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiaryText)
                }
                Spacer(minLength: 6)
                if !editing, let name = timer.name, !name.isEmpty {
                    if settings.isSaved(session: name) {
                        // Saved: say so, and keep its options one click away.
                        Menu {
                            Button("Edit Saved Session…") {
                                if let session = settings.savedSessions.first(where: { $0.id == name.lowercased() }) {
                                    ui.editSaved(session)
                                    takeKeyboard()
                                }
                            }
                            Divider()
                            Button("Remove from Saved Sessions") { ui.deleteSaved(name, settings: settings) }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold))
                                Text("Saved")
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accent.opacity(0.13)))
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("In Saved Sessions, to start again from the menu or the launcher. Click to edit or remove it.")
                        .accessibilityLabel("Saved. Edit or remove")
                        .guideAnchor("widget.bookmark")
                    } else {
                        Button {
                            store.save(session: name, steps: steps)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "bookmark").font(.system(size: 9.5, weight: .semibold))
                                Text("Save")
                            }
                        }
                        .buttonStyle(PillButtonStyle())
                        .help("Save this session to start it again in one click, or make it a routine")
                        .accessibilityLabel("Save this session")
                        .guideAnchor("widget.bookmark")
                    }
                }
                Button(editing ? "Done" : "Edit") {
                    if editing {
                        store.finishEditing(timer.id)
                        returnKeyboard()
                        withAnimation(Theme.quick) { ui.endEditing(store.timer(timer.id) ?? timer, store: store) }
                    } else {
                        takeKeyboard()
                        withAnimation(Theme.quick) { ui.beginEditing(timer) }
                    }
                }
                .buttonStyle(PillButtonStyle(prominent: editing))
                .help(editing ? "Close the editor. This run uses your changes right away." : "Change the blocks without stopping the timer")
                .guideAnchor("widget.edit")
            }
            .lineLimit(1)
            .padding(.horizontal, 13 * scale)
            .padding(.bottom, 4)
            if !editing, ui.askSave == timer.id, let name = timer.name {
                SaveChangesRow(name: name, scale: scale,
                               keep: { withAnimation(Theme.quick) { ui.answerSave(timer, keep: true, store: store) } },
                               skip: { withAnimation(Theme.quick) { ui.answerSave(timer, keep: false, store: store) } })
                    .padding(.horizontal, 8 * scale)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { item in
                if editing {
                    editRow(item.offset, item.element, start: times[item.offset])
                } else {
                    row(item.offset, item.element, start: times[item.offset])
                }
            }
            if editing { editFooter }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: editing ? .contain : .combine)
        .onDisappear {
            if editing {
                store.finishEditing(timer.id)
                ui.endEditing(store.timer(timer.id) ?? timer, store: store)
            }
        }
    }

    private func row(_ i: Int, _ block: TimeBlock, start: Date) -> some View {
        let done = i < timer.step, current = i == timer.step
        return HStack(spacing: 8) {
            Text(done ? "✓" : "")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 10)
            Text(done ? "" : clock(start, suffix: false))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.tertiaryText)
                .frame(width: 36, alignment: .leading)
            if block.isBreak, let kind = block.breakKind, !done {
                BreakChip(kind: kind, suffix: "break", scale: min(scale, 1.1))
            } else {
                Text(block.name)
                    .font(.system(size: 12, weight: current ? .semibold : .regular))
                    .foregroundStyle(done ? Theme.tertiaryText : (current ? Theme.primaryText : Theme.secondaryText))
                    .strikethrough(done)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(current ? TimeFormatter.clock(timer.remaining(at: store.now)) : TimeFormatter.compact(block.seconds))
                .font(.system(size: 11.5, weight: current ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(current ? Theme.accent : Theme.tertiaryText)
        }
        .padding(.horizontal, 13 * scale)
        .frame(height: 24)
        .background(current ? Theme.accent.opacity(0.12) : Color.clear)
    }

    // MARK: Editing

    @ViewBuilder
    private func editRow(_ i: Int, _ block: TimeBlock, start: Date) -> some View {
        let done = i < timer.step, current = i == timer.step
        if done {
            row(i, block, start: start).opacity(0.6)
        } else {
            HStack(spacing: 5) {
                if current {
                    Color.clear.frame(width: 14, height: 22)
                } else {
                    ReorderGrip(index: i, pitch: 28, range: (timer.step + 1)...max(timer.step + 1, steps.count - 1),
                                drag: $rowDrag, ui: ui, zone: "session-grip-\(i)") { from, to in
                        store.moveBlock(timer.id, from: from, to: to)
                    }
                }
                Text(clock(start, suffix: false))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.tertiaryText)
                    .frame(width: 36, alignment: .leading)
                if block.isBreak {
                    if current {
                        if let kind = block.breakKind { BreakChip(kind: kind) }
                    } else {
                        BreakKindMenu(kind: block.breakKind, compact: true,
                                      pick: { kind in store.editBlock(timer.id, at: i) { up, k in
                                          up[k] = .rest(kind, seconds: up[k].seconds) } },
                                      makeWork: { store.applyEdit(timer.id, .makeWork, at: i) })
                    }
                    Spacer(minLength: 0)
                } else {
                    nameField(i, current: current)
                }
                Button("−") { change(i, current: current, by: -Self.nudge) }
                    .buttonStyle(PillButtonStyle(square: true))
                    .help("5 min shorter")
                Text(current ? "\(Int((timer.remaining(at: store.now) / 60).rounded(.up)))m" : TimeFormatter.compact(block.seconds))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(current ? Theme.accent : Theme.secondaryText)
                    .frame(minWidth: 36)
                Button("+") { change(i, current: current, by: Self.nudge) }
                    .buttonStyle(PillButtonStyle(square: true))
                    .help("5 min longer")
                if current {
                    Color.clear.frame(width: 20, height: 20)
                } else {
                    BlockRowMenu(canMoveUp: i > timer.step + 1, canMoveDown: i < steps.count - 1, isBreak: block.isBreak) { edit in
                        withAnimation(Theme.quick) { store.applyEdit(timer.id, edit, at: i) }
                    }
                }
            }
            .padding(.horizontal, 8 * scale)
            .frame(height: 28)
            .background(current ? Theme.accent.opacity(0.12) : Color.clear)
            .dragLift(i, rowDrag)
        }
    }

    private func nameField(_ i: Int, current: Bool) -> some View {
        TextField("Name", text: Binding(
            get: { steps.indices.contains(i) ? steps[i].name : "" },
            set: { v in
                if current {
                    store.renameCurrentBlock(timer.id, to: v)
                } else {
                    store.editBlock(timer.id, at: i) { up, k in up[k].name = v }
                }
            }
        ))
        .noWindowDrag("session-edit-\(i)", ui)
        .textFieldStyle(.plain)
        .font(.system(size: 12, weight: current ? .semibold : .regular))
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.control))
    }

    private func change(_ i: Int, current: Bool, by delta: TimeInterval) {
        if current {
            if !store.resizeCurrentBlock(timer.id, by: delta) { NSSound.beep() }
        } else {
            store.editBlock(timer.id, at: i) { up, k in up[k].seconds = max(60, up[k].seconds + delta) }
        }
    }

    private var editFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                Button {
                    withAnimation(Theme.quick) {
                        store.editUpcoming(timer.id) { $0.append(TimeBlock(name: "New block", seconds: 900)) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        Text("Add a block")
                    }
                }
                .buttonStyle(QuietButtonStyle(prominent: true))
                AddBreakMenu(add: { kind in
                    withAnimation(Theme.quick) { store.addBreaks(timer.id, kind) }
                }, atEnd: { kind in
                    withAnimation(Theme.quick) {
                        store.editUpcoming(timer.id) { $0.append(.rest(kind, seconds: TimeBlock.breakLength(kind))) }
                    }
                })
            }
            Text("Drag ⠿ to reorder. The timer keeps running; finished blocks are locked.")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.tertiaryText)
        }
        .padding(.horizontal, 13 * scale)
        .padding(.top, 4)
    }

    /// When each block starts, from where the session is now.
    private func starts() -> [Date] {
        let now = store.now
        var at = timer.endDate ?? now.addingTimeInterval(timer.remaining(at: now))
        let currentLength = steps.indices.contains(timer.step) ? steps[timer.step].seconds : 0
        let currentStart = at.addingTimeInterval(-currentLength)
        var out: [Date] = []
        for i in steps.indices {
            if i < timer.step {
                out.append(now)
            } else if i == timer.step {
                out.append(currentStart)
            } else {
                out.append(at)
                at = at.addingTimeInterval(steps[i].seconds)
            }
        }
        return out
    }

    private func clock(_ date: Date, suffix: Bool = true) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return Schedule.time((c.hour ?? 0) * 60 + (c.minute ?? 0), suffix: suffix)
    }
}

// MARK: - Scheduled

/// After scheduling: what, when, and that it starts on its own. Edit or Undo right here.
struct ScheduledCard: View {
    let block: ScheduledBlock
    let updated: Bool
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let actions: WidgetActions

    var body: some View {
        let next = schedule.nextOccurrence(of: block.id)
        let start = next?.occurrence.startMinute ?? block.startMinute
        let duration = next?.occurrence.duration ?? block.duration
        let split = (block.steps?.count ?? 0) > 1
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "calendar").font(.system(size: 10.5, weight: .semibold))
                Text(updated ? "UPDATED" : block.isRepeating ? "ROUTINE ADDED" : "PLANNED")
                    .font(.system(size: 11, weight: .semibold))
                    .kerning(0.4)
            }
            .foregroundStyle(Theme.accent)
            Text(next?.occurrence.name ?? block.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .padding(.top, 4)
            Text("\(schedule.describeDays(block)) · \(Schedule.range(startMinute: start, duration: duration))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.primaryText)
                .padding(.top, 2)
            if let steps = block.steps, split {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(stepStarts(steps, from: start).enumerated()), id: \.offset) { item in
                        HStack(spacing: 8) {
                            Text(Schedule.time(item.element.start, suffix: false))
                                .foregroundStyle(Theme.tertiaryText)
                                .frame(width: 34, alignment: .leading)
                            Text(item.element.block.name)
                                .foregroundStyle(Theme.secondaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(TimeFormatter.compact(item.element.block.seconds))
                                .foregroundStyle(Theme.tertiaryText)
                        }
                        .font(.system(size: 11.5).monospacedDigit())
                    }
                }
                .padding(.top, 7)
            }
            if let next {
                Text("\(next.label) at \(Schedule.time(start)), \(AppInfo.name) checks in and starts it for you.\(split ? " Each block starts when the one before it ends." : "")")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 7)
            }
            HStack(spacing: 5) {
                Button("Got it") { ui.confirmation = nil }
                    .buttonStyle(PillButtonStyle(prominent: true))
                Button("Edit") {
                    ui.confirmation = nil
                    ui.editBlock(block.id, schedule: schedule)
                    actions.focusPanel()
                }
                .buttonStyle(PillButtonStyle())
                if !updated {
                    Button("Undo") {
                        ui.confirmation = nil
                        schedule.delete(block.id)
                    }
                    .buttonStyle(PillButtonStyle())
                } else {
                    Button(block.isRepeating ? "Delete routine" : "Delete") { ui.delete(block.id, schedule: schedule) }
                        .buttonStyle(PillButtonStyle(destructive: true))
                }
            }
            .padding(.top, 9)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.13)))
        .padding(6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(updated ? "Updated" : block.isRepeating ? "Routine added" : "Planned"): \(block.name), \(schedule.describeDays(block))")
    }

    private func stepStarts(_ steps: [TimeBlock], from start: Int) -> [(start: Int, block: TimeBlock)] {
        var at = Double(start)
        var out: [(start: Int, block: TimeBlock)] = []
        for b in steps {
            out.append((Int(at.rounded()), b))
            at += b.seconds / 60
        }
        return out
    }
}

// MARK: - Undo

/// "Deleted “Deep work” · Undo", for a few seconds after deleting a planned
/// session, a routine or a saved session.
struct UndoBar: View {
    let name: String
    /// Restarts the countdown when something else is deleted.
    let id: String
    let undo: () -> Void
    /// The few seconds are up.
    let expire: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "trash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            Text("Deleted “\(name)”")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button("Undo", action: undo)
                .buttonStyle(PillButtonStyle(prominent: true))
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control))
        .padding(6)
        .task(id: id) {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            expire()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Deleted \(name)")
    }
}

// MARK: - Typing a time

/// A time you can click and type: "2:50", "250", "2:50pm", "14:50".
struct TimeEntry: View {
    let minute: Int
    let label: String
    let set: (Int) -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        if editing {
            TextField("2:50 PM", text: $text)
                .textFieldStyle(.plain)
                .font(Theme.digits(19))
                .foregroundStyle(Theme.primaryText)
                .frame(width: 104)
                .padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1))
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { editing = false }
                .onAppear {
                    text = Schedule.time(minute)
                    DispatchQueue.main.async { focused = true }
                }
                .onChange(of: focused) { isFocused in
                    if !isFocused && editing { commit() }
                }
                .accessibilityLabel(label)
        } else {
            Button { editing = true } label: {
                Text(Schedule.time(minute))
                    .font(Theme.digits(19))
                    .foregroundStyle(Theme.primaryText)
            }
            .buttonStyle(EditableTextStyle(active: false))
            .help("Click to type an exact time")
            .accessibilityLabel("\(label), \(Schedule.time(minute)). Change")
        }
    }

    private func commit() {
        if let m = Self.parse(text, near: minute) { set(m) }
        editing = false
    }

    private static let pattern = try! NSRegularExpression(
        pattern: "^\\s*(\\d{1,2})(?::?(\\d{2}))?\\s*(a|am|p|pm|a\\.m\\.|p\\.m\\.)?\\s*$", options: [.caseInsensitive])

    /// Without am/pm, picks whichever of the two is closer to the current time.
    static func parse(_ text: String, near: Int) -> Int? {
        let ns = text as NSString
        guard let m = pattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        guard var h = group(1).flatMap({ Int($0) }) else { return nil }
        let minute = group(2).flatMap { Int($0) } ?? 0
        guard h <= 23, minute <= 59 else { return nil }
        if let suffix = group(3)?.lowercased().first {
            guard h <= 12 else { return nil }
            h = h % 12 + (suffix == "p" ? 12 : 0)
        } else if h <= 12 {
            let am = (h % 12) * 60 + minute, pm = am + 720
            return abs(am - near) <= abs(pm - near) ? am : pm
        }
        return h * 60 + minute
    }
}

// MARK: - Typing a length

/// Double-click the time and type a new one: "30", "45m", "1:30", "1h 15m".
struct TimeTypeField: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore
    @ObservedObject var ui: WidgetUIState
    let scale: CGFloat
    let actions: WidgetActions
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let left = timer.remaining(at: store.now)
        TextField(TimeFormatter.compact(max(60, (left / 60).rounded() * 60)), text: $text)
            .textFieldStyle(.plain)
            .font(Theme.digits(20 * scale))
            .foregroundStyle(Theme.primaryText)
            .frame(width: 86 * scale)
            .padding(.horizontal, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1))
            .focused($focused)
            .onSubmit(commit)
            .onExitCommand(perform: cancel)
            .onAppear { DispatchQueue.main.async { focused = true } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if note.object is FloatingPanel { focused = true }
            }
            .onChange(of: focused) { isFocused in
                if !isFocused && ui.typingID == timer.id { commit() }
            }
            .help("Type a time like 30, 45m, 1:30 or 1h 15m, then Return")
            .accessibilityLabel("Type a new time")
    }

    private func commit() {
        guard ui.typingID == timer.id else { return }
        if let d = DurationParser.parse(text) {
            let left = timer.remaining(at: Date())
            let room = store.extraLeft(timer)
            var value = d.seconds
            if !room.isInfinite { value = min(value, left + room) }
            store.setRemaining(timer.id, seconds: value,
                               extra: room.isInfinite ? nil : timer.extraSoFar + max(0, value - left))
        }
        ui.typingID = nil
        actions.releaseFocus()
    }

    private func cancel() {
        ui.typingID = nil
        actions.releaseFocus()
    }
}
