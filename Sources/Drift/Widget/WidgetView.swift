import AppKit
import DriftCore
import SwiftUI

@MainActor
final class WidgetUIState: ObservableObject {
    /// Dictation for "Name it": its own listener, so it never collides with
    /// the launcher's voice command.
    let nameVoice = VoiceController()
    /// Off when voice is switched off in Settings.
    @Published var voiceEnabled = true
    @Published var expanded = false
    /// The break the person folded down to a slim row (timer and break key);
    /// a new break opens in full again.
    @Published var collapsedBreak: String?
    /// The running session whose blocks are being edited in the expanded widget.
    @Published var editingSession: UUID?
    /// The timer whose label is being edited in place.
    @Published var renamingID: UUID?
    @Published var draft = ""
    /// The timer whose time is on the dial, and the dial's value.
    @Published var dialID: UUID?
    @Published var dialValue: TimeInterval = 0
    var dialOriginal: TimeInterval = 0
    /// A scheduled block open in the editor.
    @Published var blockDraft: BlockDraft?
    /// Shown for a moment after hiding, so the widget never just vanishes.
    @Published var hideHint = false
    /// A finished timer is chiming; the widget pulses until it's handled.
    @Published var alerting = false
    /// Time's up: the widget shakes until it's touched.
    @Published var shaking = false
    /// The "Scheduled" card at the top, after planning something.
    @Published var confirmation: Confirmation?
    /// Just deleted: a bar with Undo shows for a few seconds.
    @Published var deleted: ScheduledBlock?
    /// A saved session open in its editor (rename, change blocks, delete).
    @Published var savedDraft: SavedDraft?
    /// A saved session just deleted: Undo shows for a few seconds.
    @Published var deletedSaved: DeletedSaved?
    /// A saved session you changed while it ran: "Save these changes?" waits
    /// for an answer, in the session list or on the Session complete card.
    @Published var askSave: UUID?
    /// Sessions saved (or updated) from one of those questions, so the
    /// Session complete card can say so.
    @Published var justSaved: Set<UUID> = []
    /// The blocks a running session had when Edit was pressed.
    var editSnapshot: [TimeBlock]?
    /// The idle widget's tab: 0 Start now, 1 Later today, 2 Routine.
    @Published var idleMode = 0
    /// With nothing running, the widget opens to its ways to start; its
    /// arrow folds it to one line. Open when Temro starts.
    @Published var idleOpen = true
    /// The dial is open with no timer yet: Start begins one.
    @Published var idleDial = false
    /// The timer whose time is being typed in place (double-click the time).
    @Published var typingID: UUID?
    /// How far −, +, scrolling and dragging move a work session: 1, 5 or 10 minutes.
    @Published var nudgeStep = 5
    /// Typing a value into the dial's centre (double-click it).
    @Published var dialTyping = false
    /// Where pressing shouldn't drag the widget, in window coordinates (top-left origin).
    var noDragZones: [String: CGRect] = [:]
    /// The dial's limit when a grace period (or a session) caps extra time.
    var dialMax: TimeInterval = WidgetUIState.dialMaximum
    var dialBaseExtra: TimeInterval = 0

    struct Confirmation: Equatable {
        var blockID: UUID
        var updated: Bool
        var until: Date
    }

    /// A saved session in its editor: the name it's saved under, and the
    /// name and blocks as you change them.
    struct SavedDraft: Equatable {
        var original: String
        var name: String
        var steps: [TimeBlock]
        var total: TimeInterval { steps.reduce(0) { $0 + $1.seconds } }
    }

    struct DeletedSaved: Equatable {
        var session: AppSettings.SavedSession
        var index: Int
    }
}

extension WidgetUIState {
    static let dialMaximum: TimeInterval = 12 * 3_600

    /// Deletes a planned session or routine, with Undo.
    func delete(_ id: UUID, schedule: ScheduleStore) {
        guard let block = schedule.block(id) else { return }
        schedule.delete(id)
        if confirmation?.blockID == id { confirmation = nil }
        if blockDraft?.id == id { blockDraft = nil }
        deleted = block
    }

    /// Opens a saved session in its editor. The planner, if it's open, waits
    /// underneath and comes back when this closes.
    func editSaved(_ session: AppSettings.SavedSession) {
        closeDial(commit: true, store: nil)
        renamingID = nil
        idleDial = false
        savedDraft = SavedDraft(original: session.name, name: session.name, steps: session.steps)
    }

    /// Deletes a saved session, with Undo.
    func deleteSaved(_ name: String, settings: AppSettings) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let session = settings.savedSessions.first(where: { $0.id == key }),
              let index = settings.unsave(session: name) else { return }
        if savedDraft?.original.lowercased() == key { savedDraft = nil }
        deletedSaved = DeletedSaved(session: session, index: index)
    }

    /// Saves the editor's changes. A planner that was filled in from this
    /// session picks up the new version.
    func saveSavedDraft(settings: AppSettings) {
        guard let d = savedDraft else { return }
        settings.update(saved: d.original, name: d.name, steps: d.steps)
        if var plan = blockDraft, plan.name.trimmingCharacters(in: .whitespaces).lowercased() == d.original.lowercased() {
            plan.name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
            plan.steps = d.steps
            plan.duration = d.total
            blockDraft = plan
        }
        savedDraft = nil
    }

    /// Edit mode opened on a running session: remember its blocks, to tell
    /// later whether anything changed.
    func beginEditing(_ t: DriftTimer) {
        editSnapshot = t.steps
        if askSave == t.id { askSave = nil }
        editingSession = t.id
    }

    /// Edit mode closed (Done, or the list folded away). If this is a saved
    /// session and its blocks changed, ask whether to keep the changes.
    func endEditing(_ t: DriftTimer, store: TimerStore) {
        let before = editSnapshot
        editSnapshot = nil
        editingSession = nil
        guard let before, let name = t.name, let steps = t.steps, store.isSaved(session: name),
              !TimeBlock.samePlan(before, steps), !store.savedMatches(session: name, steps: steps) else { return }
        askSave = t.id
    }

    /// Answers "Save these changes?".
    func answerSave(_ t: DriftTimer, keep: Bool, store: TimerStore) {
        if keep, let name = t.name, let steps = t.steps {
            store.updateSaved(session: name, steps: steps)
            justSaved.insert(t.id)
        }
        if askSave == t.id { askSave = nil }
    }

    /// Opens the editor on an existing block (as it runs today) or a new one:
    /// later today, or a routine.
    func editBlock(_ id: UUID?, schedule: ScheduleStore, routine: Bool = false, start: Int? = nil, days: [Int]? = nil,
                   name: String = "", duration: TimeInterval? = nil) {
        closeDial(commit: true, store: nil)
        renamingID = nil
        let now = schedule.now
        let cal = Calendar.current
        let nowMinute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        var draft: BlockDraft
        if let id, let block = schedule.block(id) {
            let e = schedule.occurrenceToday(id)
            let name = e?.name ?? block.name, start = e?.startMinute ?? block.startMinute, dur = e?.duration ?? block.duration
            draft = BlockDraft(id: id, name: name, startMinute: start, duration: dur, days: block.days,
                               date: block.date ?? schedule.dayKey,
                               original: .init(name: name, startMinute: start, duration: dur, days: block.days),
                               windowStart: 0, steps: block.steps)
        } else {
            let start = start ?? (routine ? 9 * 60 : min(23 * 60 + 30, (nowMinute / 15 + 1) * 15 + 15))
            var date = schedule.dayKey
            if !routine, start <= nowMinute, let t = cal.date(byAdding: .day, value: 1, to: now) { date = Schedule.dayKey(t) }
            draft = BlockDraft(id: nil, name: name, startMinute: start, duration: duration ?? 3_600, days: routine ? (days ?? [1, 2, 3, 4, 5]) : nil,
                               date: date, original: nil, windowStart: 0)
        }
        BlockTimeline.frame(&draft, force: true)
        blockDraft = draft
    }

    /// Moves a work session's start, or changes its length, by whole steps.
    func nudge(_ steps: Int, length: Bool) {
        guard let d = blockDraft else { return }
        let delta = steps * nudgeStep
        if length {
            let m = max(5, min(16 * 60, Int(d.duration / 60) + delta))
            var next = d
            if var st = d.steps, !st.isEmpty {
                let others = Int(st.dropLast().reduce(0) { $0 + $1.seconds } / 60)
                st[st.count - 1].seconds = TimeInterval(max(1, m - others) * 60)
                next.steps = st
                next.duration = TimeInterval((others + max(1, m - others)) * 60)
            } else {
                next.duration = TimeInterval(m * 60)
            }
            BlockTimeline.frame(&next)
            blockDraft = next
        } else {
            let m = max(0, min(1_439, d.startMinute + delta))
            blockDraft?.startMinute = m
            if var next = blockDraft { BlockTimeline.frame(&next); blockDraft = next }
        }
    }

    func beginRename(_ t: DriftTimer) {
        guard t.pomodoro == nil else { return }
        closeDial(commit: true, store: nil)
        draft = (t.isSession ? t.currentBlock?.name : t.name) ?? ""
        renamingID = t.id
    }

    /// `room`: how much extra time the timer may still get (grace period).
    func openDial(_ t: DriftTimer, now: Date, room: TimeInterval = .infinity) {
        guard !t.isFinished else { return }
        renamingID = nil
        dialOriginal = t.remaining(at: now)
        dialValue = max(60, (dialOriginal / 60).rounded() * 60)
        dialBaseExtra = t.extraSoFar
        dialMax = room.isInfinite ? Self.dialMaximum : max(dialValue, ((dialOriginal + room) / 60).rounded(.down) * 60)
        dialID = t.id
    }

    var dialLimited: Bool { dialMax < Self.dialMaximum }

    /// The dial for a new timer: pick a length, then Start.
    func openIdleDial(_ value: TimeInterval) {
        renamingID = nil
        typingID = nil
        blockDraft = nil
        dialMax = Self.dialMaximum
        dialValue = max(60, (value / 60).rounded() * 60)
        idleDial = true
    }

    /// Moves the dial; the timer follows live, a minute at a time.
    func setDial(_ value: TimeInterval, store: TimerStore) {
        if idleDial && dialID == nil {
            let next = min(Self.dialMaximum, max(60, (value / 60).rounded() * 60))
            guard next != dialValue else { return }
            dialValue = next
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            return
        }
        guard let id = dialID else { return }
        let next = min(dialMax, max(60, (value / 60).rounded() * 60))
        guard next != dialValue else { return }
        dialValue = next
        store.setRemaining(id, seconds: next, extra: dialLimited ? dialBaseExtra + max(0, next - dialOriginal) : nil)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Done keeps the new time; Cancel puts the old one back.
    func closeDial(commit: Bool, store: TimerStore?) {
        dialTyping = false
        if idleDial { idleDial = false }
        guard let id = dialID else { return }
        if !commit, let store, store.timer(id) != nil {
            store.setRemaining(id, seconds: dialOriginal, extra: dialBaseExtra)
        }
        dialID = nil
    }
}

struct WidgetActions {
    var openComposer: () -> Void
    var openVoice: () -> Void
    /// Any deliberate interaction with a finished timer stops the chime.
    var acknowledge: () -> Void
    var hide: () -> Void
    var resize: (CGSize) -> Void
    var focusPanel: () -> Void
    var releaseFocus: () -> Void
    var openHelp: () -> Void = {}
}

/// The floating widget. Collapsed, it's one line: what's happening, how much
/// time is left, and a way to pause. Click the time to reveal everything else.
struct WidgetView: View {
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let actions: WidgetActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Pointing at the folded widget shows its controls; otherwise it's one quiet line.
    @State private var hovering = false
    /// Leaving waits a moment, so brushing past an edge doesn't flicker it.
    @State private var hoverOut: Task<Void, Never>?
    private var scale: CGFloat { settings.widgetSize.scale }
    private var expandedWidth: CGFloat { 272 * scale }
    private var editorWidth: CGFloat { 344 }

    private var cardWidth: CGFloat { 296 * scale }

    private var width: CGFloat? {
        if ui.hideHint { return nil }
        if ui.blockDraft != nil || ui.savedDraft != nil { return max(editorWidth, cardWidth) }
        // The idle row, cards and sessions need room; a single timer hugs its content.
        if let p = store.primary, settings.breakNow(p) != nil { return cardWidth }
        if store.primary == nil || store.primary?.isFinished == true || store.primary?.isWaiting == true
            || store.primary?.isSession == true || ui.confirmation != nil || ui.deleted != nil
            || ui.deletedSaved != nil { return cardWidth }
        if ui.expanded || ui.dialID != nil || schedule.prompt != nil { return cardWidth }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !ui.hideHint, let prompt = schedule.prompt, let occ = schedule.occurrenceToday(prompt.blockID) {
                BlockPrompt(occurrence: occ, prompt: prompt, schedule: schedule, actions: actions)
                    .transition(.opacity)
            }
            if !ui.hideHint, let gone = ui.deleted {
                UndoBar(name: gone.name, id: gone.id.uuidString,
                        undo: { schedule.restore(gone); ui.deleted = nil },
                        expire: { if ui.deleted?.id == gone.id { ui.deleted = nil } })
                    .transition(.opacity)
            }
            if !ui.hideHint, let gone = ui.deletedSaved {
                UndoBar(name: gone.session.name, id: "saved." + gone.session.id,
                        undo: { settings.restore(saved: gone.session, at: gone.index); ui.deletedSaved = nil },
                        expire: { if ui.deletedSaved == gone { ui.deletedSaved = nil } })
                    .guideAnchor("saved.undo")
                    .transition(.opacity)
            }
            if !ui.hideHint, let c = ui.confirmation, let block = schedule.block(c.blockID) {
                ScheduledCard(block: block, updated: c.updated, ui: ui, schedule: schedule, actions: actions)
                    .transition(.opacity)
            }
            if ui.hideHint {
                HideHint(settings: settings, scale: scale)
            } else if let primary = store.primary, primary.isFinished {
                TimesUpCard(timer: primary, store: store, settings: settings, ui: ui, schedule: schedule, scale: scale, actions: actions)
            } else if let primary = store.primary {
                if primary.isWaiting {
                    HandoffCard(timer: primary, store: store)
                        .transition(.opacity)
                }
                if let now = settings.breakNow(primary), ui.dialID == nil, ui.renamingID != primary.id {
                    let key = "\(primary.id).\(TimerStore.breakKey(primary))"
                    if ui.collapsedBreak == key {
                        BreakRow(timer: primary, now: now, store: store, scale: scale,
                                 expand: { ui.collapsedBreak = nil })
                            .transition(.opacity)
                    } else {
                        BreakCard(timer: primary, now: now, store: store, settings: settings, scale: scale,
                                  collapse: { ui.collapsedBreak = key },
                                  showTimeRow: ui.expanded || hovering,
                                  adjustTime: {
                                      // Breaks aren't capped by the extra-time setting.
                                      ui.openDial(primary, now: Date(), room: .infinity)
                                      actions.focusPanel()
                                  })
                            .transition(.opacity)
                    }
                } else {
                    PrimaryRow(timer: primary, store: store, ui: ui, scale: scale,
                               othersCount: store.others.count, actions: actions, embers: settings.embers, settings: settings)
                    if !ui.expanded, ui.dialID == nil, ui.renamingID == nil, ui.typingID == nil,
                       !primary.isFinished, !primary.isWaiting {
                        // Always laid out, folded to no height until you point
                        // at the widget: its width is already counted, so the
                        // widget only grows down, never sideways.
                        QuickControls(timer: primary, store: store, ui: ui, actions: actions, showPause: true)
                            .padding(.horizontal, 7 * scale)
                            .padding(.top, 2)
                            .padding(.bottom, 6)
                            .frame(height: hovering ? nil : 0, alignment: .top)
                            .clipped()
                            .opacity(hovering ? 1 : 0)
                            .allowsHitTesting(hovering)
                            .accessibilityHidden(!hovering)
                    }
                }
                if settings.guidedBreaks, !ui.expanded, ui.dialID == nil, let cycle = primary.pomodoro,
                   !cycle.isBreak, let kind = cycle.breakKind, !primary.isFinished {
                    NextBreakLine(kind: kind, duration: cycle.upNext.duration, scale: scale)
                }
                if primary.isSession, !ui.expanded, ui.dialID == nil, let steps = primary.steps {
                    SessionBar(timer: primary, steps: steps, now: store.now, width: cardWidth - 46 * scale)
                        .padding(.leading, 33 * scale)
                        .padding(.bottom, 8)
                }
                if settings.featurePlan, !ui.expanded, ui.dialID == nil, ui.blockDraft == nil, schedule.prompt == nil,
                   ui.confirmation == nil, let next = schedule.next(), !next.tomorrow,
                   primary.blockID != next.entry.block.id {
                    NextBlockLine(entry: next.entry, tomorrow: false, ui: ui, schedule: schedule, actions: actions, scale: scale)
                }
            } else {
                IdleRow(store: store, settings: settings, ui: ui, schedule: schedule, scale: scale, actions: actions)
            }

            if ui.savedDraft != nil, !ui.hideHint {
                SavedSessionEditor(ui: ui, settings: settings, actions: actions)
                    .transition(.opacity)
            } else if ui.blockDraft != nil, !ui.hideHint {
                BlockEditor(ui: ui, schedule: schedule, store: store, actions: actions)
                    .transition(.opacity)
            } else if let id = ui.dialID, let t = store.timer(id), !ui.hideHint {
                DialSection(timer: t, store: store, settings: settings, ui: ui, actions: actions)
                    .transition(.opacity)
            } else if ui.idleDial, !ui.hideHint {
                DialSection(timer: nil, store: store, settings: settings, ui: ui, actions: actions)
                    .transition(.opacity)
            } else if ui.expanded && !ui.hideHint {
                ExpandedSection(store: store, settings: settings, ui: ui, schedule: schedule, scale: scale, actions: actions)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: width, alignment: .leading)
        .guideAnchor("widget.body")
        .driftSurface(cornerRadius: Theme.widgetCornerRadius * min(scale, 1.15), opacity: settings.widgetOpacity)
        .overlay {
            if settings.embers, let p = store.primary {
                EmberWarmth(remaining: p.remaining(at: store.now), running: p.isRunning)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.widgetCornerRadius * min(scale, 1.15), style: .continuous))
            }
        }
        .overlay {
            if settings.embers {
                EmberFrame(active: ui.alerting || ui.shaking, cornerRadius: Theme.widgetCornerRadius * min(scale, 1.15))
            } else {
                AlertPulse(active: ui.alerting || ui.shaking, cornerRadius: Theme.widgetCornerRadius * min(scale, 1.15))
            }
        }
        .onReceive(settings.$featureVoice) { ui.voiceEnabled = $0 }
        .onHover { inside in
            hoverOut?.cancel()
            if inside {
                hovering = true
            } else {
                hoverOut = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    if !Task.isCancelled { hovering = false }
                }
            }
        }
        .contextMenu { contextMenu }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: hovering)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.expanded)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.collapsedBreak)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.hideHint)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.dialID)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.idleDial)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.blockDraft == nil)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.savedDraft == nil)
        .animation(reduceMotion ? nil : Theme.quick, value: schedule.prompt)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.confirmation)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.deleted)
        .animation(reduceMotion ? nil : Theme.quick, value: ui.deletedSaved)
        .animation(reduceMotion ? nil : Theme.quick, value: store.primary?.isWaiting)
        .animation(reduceMotion ? nil : Theme.quick, value: store.timers.map(\.id))
        .fixedSize()
        .reportSize(actions.resize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(AppInfo.name) timer")
    }

    @ViewBuilder
    private var contextMenu: some View {
        if let t = store.primary {
            if t.isFinished {
                Button("Add 5 Minutes") { actions.acknowledge(); store.adjust(t.id, by: 300) }
                Button("Dismiss") { actions.acknowledge(); store.remove(t.id) }
            } else {
                Button(t.isRunning ? "Pause" : "Resume") { store.toggle(t.id) }
                if t.isSession {
                    Button(t.nextBlock.map { "Next: \($0.name)" } ?? "Finish") { store.nextBlock(t.id) }
                }
                Button("Add 5 Minutes") { store.adjust(t.id, by: 300) }
                    .disabled(store.extraLeft(t) < 1)
                Button("Remove 5 Minutes") { store.adjust(t.id, by: -300) }
                    .disabled(t.remaining(at: store.now) <= 300)
                Button("Change Time…") { ui.openDial(t, now: Date(), room: store.extraLeft(t)); actions.focusPanel() }
                if t.pomodoro == nil { Button(t.name == nil ? "Add Task…" : "Rename…") { ui.beginRename(t); actions.focusPanel() } }
                if let cycle = t.pomodoro {
                    Button("Skip to \(cycle.upNext.name)") { store.skipPhase(t.id) }
                }
                if !t.isSession { Button("Duplicate") { store.duplicate(t.id) } }
                Divider()
                Button(t.pomodoro != nil ? "End Pomodoro" : t.isSession ? "End Session" : "Cancel Timer") { store.remove(t.id) }
            }
            Divider()
        }
        Button("New Timer…") { actions.openComposer() }
        Button(ui.expanded ? "Collapse" : "Show All Timers") { ui.expanded.toggle() }
        Button("Hide Widget") { actions.hide() }
    }

}

// MARK: - Primary row

private struct PrimaryRow: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore
    @ObservedObject var ui: WidgetUIState
    let scale: CGFloat
    let othersCount: Int
    let actions: WidgetActions
    var embers = true
    /// For the focus sound beside the time, when the widget is open.
    var settings: AppSettings?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var timeHover = false

    private var remaining: TimeInterval { timer.remaining(at: store.now) }

    private func beginTyping() {
        actions.acknowledge()
        ui.closeDial(commit: true, store: store)
        ui.renamingID = nil
        ui.typingID = timer.id
        actions.focusPanel()
    }
    private var isWarning: Bool { timer.isRunning && remaining <= 60 && timer.duration > 90 }

    private var timeColor: Color {
        if timer.isFinished || isWarning { return Theme.accent }
        if timer.isPaused { return Theme.secondaryText }
        return Theme.primaryText
    }

    var body: some View {
        HStack(spacing: 9 * scale) {
            StatusDot(timer: timer, size: 7 * scale)

            // Dot, name and clock on one centre line.
            HStack(alignment: .center, spacing: 7 * scale) {
                TaskLabel(timer: timer, store: store, ui: ui, actions: actions,
                          size: 13 * scale, maxWidth: 104 * scale, fieldWidth: 120 * scale)
                    .guideAnchor("widget.name")
                if timer.isFinished {
                    Text("Done")
                        .font(Theme.digits(22 * scale))
                        .foregroundStyle(Theme.accent)
                        .contentShape(Rectangle())
                        .onTapGesture { actions.acknowledge(); ui.expanded.toggle() }
                        .accessibilityLabel(accessibilityText)
                        .accessibilityAddTraits(.isButton)
                } else if ui.typingID == timer.id {
                    TimeTypeField(timer: timer, store: store, ui: ui, scale: scale, actions: actions)
                } else {
                    // Click: the dial. Double-click: type the time right here.
                    TimeText(remaining: remaining, size: 27 * scale, color: timeColor, weight: .light)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(ui.dialID == timer.id ? Theme.accent.opacity(0.14) : (timeHover ? Theme.control : Color.clear))
                        )
                        .padding(.horizontal, -3)
                        .padding(.vertical, -1)
                        .contentShape(Rectangle())
                        .onHover { timeHover = $0 }
                        .gesture(
                            TapGesture(count: 2).onEnded { beginTyping() }
                                .exclusively(before: TapGesture(count: 1).onEnded { toggleDial() })
                        )
                        .help("Click to turn the dial. Double-click to type a time.")
                        .accessibilityLabel(accessibilityText)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("Opens a dial to change the time")
                        .accessibilityAction { toggleDial() }
                        .accessibilityAction(named: "Type a time") { beginTyping() }
                }
            }

            Spacer(minLength: 2)

            HStack(spacing: 2) {
                if timer.isFinished {
                    Button { actions.acknowledge(); store.remove(timer.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(size: 26 * scale, tint: Theme.accent))
                        .help("Dismiss")
                        .accessibilityLabel("Dismiss finished timer")
                } else if ui.expanded || timer.isPaused {
                    // Open, the focus sound sits right beside the timer it plays for.
                    if ui.expanded, let settings, settings.featureSounds {
                        FocusSoundChip(settings: settings, compact: true, size: 26 * scale)
                            .guideAnchor("widget.focusSound")
                    }
                    // Folded, the header is one quiet line: pause lives in the
                    // controls that show when you point at the widget.
                    Button { store.toggle(timer.id) } label: {
                        Image(systemName: timer.isRunning ? "pause.fill" : "play.fill")
                            .offset(x: timer.isRunning ? 0 : 0.5)
                    }
                    .buttonStyle(IconButtonStyle(size: 26 * scale, tint: timer.isRunning ? Theme.secondaryText : Theme.accent))
                    .help(timer.isRunning ? "Pause" : "Resume")
                    .guideAnchor("widget.pause")
                    .accessibilityLabel(timer.isRunning ? "Pause" : "Resume")

                    if ui.expanded {
                        Button { store.remove(timer.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(IconButtonStyle(size: 26 * scale, tint: Theme.secondaryText))
                            .help(timer.pomodoro != nil ? "End Pomodoro" : timer.isSession ? "End this session" : "Cancel this timer")
                            .accessibilityLabel(timer.pomodoro != nil ? "End Pomodoro" : timer.isSession ? "End session" : "Cancel timer")
                            .guideAnchor("widget.close")
                            .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    }
                }

                // Always visible: opens the full widget — every timer, + New
                // timer, focus sound. Shows "+N" when other timers exist.
                Button { actions.acknowledge(); ui.expanded.toggle() } label: {
                    if othersCount > 0 && !ui.expanded {
                        HStack(spacing: 2) {
                            Text("+\(othersCount)")
                                .font(.system(size: 10.5 * scale, weight: .semibold).monospacedDigit())
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8 * scale, weight: .bold))
                        }
                        .padding(.horizontal, 2)
                    } else {
                        Image(systemName: ui.expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10 * scale, weight: .bold))
                    }
                }
                .buttonStyle(ExpandButtonStyle(scale: scale, highlighted: !ui.expanded))
                .help(ui.expanded ? "Collapse" : "Show all timers, add a timer, focus sound")
                .guideAnchor("widget.arrow")
                .accessibilityLabel(ui.expanded ? "Collapse" : (othersCount > 0 ? "Show \(othersCount) more \(othersCount == 1 ? "timer" : "timers")" : "Show timer controls"))
            }
        }
        .padding(.leading, 13 * scale)
        .padding(.trailing, 7 * scale)
        .padding(.vertical, 7 * scale)
        // Folded: a thin line along the bottom shows how much is left.
        .overlay(alignment: .bottom) {
            if !ui.expanded && !timer.isSession && !timer.isFinished {
                if embers {
                    EmberFuse(progress: timer.progress(at: store.now), remaining: timer.remaining(at: store.now), running: timer.isRunning)
                } else {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Theme.control)
                            Rectangle()
                                .fill(timer.isRunning ? Theme.accent : Theme.tertiaryText)
                                .frame(width: max(2, geo.size.width * timer.progress(at: store.now)))
                        }
                    }
                    .frame(height: 2.5)
                    .accessibilityHidden(true)
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.gentle, value: isWarning)
        .animation(reduceMotion ? nil : Theme.quick, value: timer.state)
    }

    private func toggleDial() {
        actions.acknowledge()
        if ui.dialID == timer.id {
            ui.closeDial(commit: true, store: store)
            actions.releaseFocus()
        } else {
            ui.openDial(timer, now: Date(), room: store.extraLeft(timer))
            actions.focusPanel()
        }
    }

    private var accessibilityText: String {
        let name = timer.displayName ?? "Timer"
        if timer.isFinished { return "\(name) finished" }
        let state = timer.isRunning ? "running" : "paused"
        return "\(name), \(TimeFormatter.spoken(remaining.rounded(.up))) remaining, \(state)"
    }
}

/// The expand arrow: a soft filled pill so it reads as "there's more here".
struct ExpandButtonStyle: ButtonStyle {
    let scale: CGFloat
    let highlighted: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering ? Theme.primaryText : Theme.secondaryText)
            .frame(minWidth: 26 * scale, minHeight: 24 * scale)
            .background(
                Capsule().fill(configuration.isPressed || hovering ? Theme.controlHover : (highlighted ? Theme.control : Color.clear))
            )
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

/// A gentle ember ring that breathes while a finished timer is chiming.
private struct AlertPulse: View {
    let active: Bool
    let cornerRadius: CGFloat
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(Theme.accent, lineWidth: 2)
            .opacity(active ? (reduceMotion ? 0.9 : (on ? 1 : 0.25)) : 0)
            .allowsHitTesting(false)
            .onChange(of: active) { start($0) }
            .onAppear { start(active) }
    }

    private func start(_ isActive: Bool) {
        guard isActive, !reduceMotion else { on = false; return }
        withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { on = true }
    }
}

/// Briefly replaces the widget after hiding: tells you where it went.
private struct HideHint: View {
    @ObservedObject var settings: AppSettings
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            Text("Hidden. Timers keep running.")
                .font(.system(size: 12 * scale, weight: .medium))
                .foregroundStyle(Theme.primaryText)
            if let s = settings.shortcuts[.toggleWidget] {
                KeyCaps(text: s.display)
                Text("brings it back")
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 13 * scale)
        .frame(height: 42 * scale)
        .accessibilityElement(children: .combine)
    }
}

/// Tabular digits in a width that only changes when the *format* changes
/// (e.g. 10:00 → 9:59), never as seconds tick.
struct TimeText: View {
    let remaining: TimeInterval
    let size: CGFloat
    let color: Color
    /// Light in the widget's header, like the launcher's large type.
    var weight: Font.Weight = .medium

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let text = TimeFormatter.clock(remaining)
        let template = String(text.map { $0.isNumber ? "0" : $0 })
        ZStack(alignment: .leading) {
            Text(template.count < 5 ? "00:00" : template).hidden()
            Text(text)
                .foregroundStyle(color)
                .numericTransition()
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: text)
        }
        .font(.system(size: size, weight: weight).monospacedDigit())
        .kerning(-0.3)
        .lineLimit(1)
        // Never truncate the time: the name gives way instead.
        .fixedSize()
        .layoutPriority(2)
    }
}

/// Filled ember = running. Hollow = paused. Check = done.
struct StatusDot: View {
    let timer: DriftTimer
    let size: CGFloat

    var body: some View {
        ZStack {
            if timer.isFinished {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 1.3, weight: .bold))
                    .foregroundStyle(Theme.accent)
            } else if timer.isRunning {
                Circle().fill(Theme.accent).frame(width: size, height: size)
            } else {
                Circle().strokeBorder(Theme.tertiaryText, lineWidth: 1.25).frame(width: size, height: size)
            }
        }
        .frame(width: size * 1.6, height: size * 1.6)
        .accessibilityHidden(true)
    }
}

// MARK: - Expanded

private struct ExpandedSection: View {
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let scale: CGFloat
    let actions: WidgetActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let t = store.primary, !t.isFinished {
                Group {
                    if settings.embers {
                        EmberFuse(progress: t.progress(at: store.now), remaining: t.remaining(at: store.now), running: t.isRunning, height: 2)
                            .padding(.bottom, 4)
                    } else {
                        ProgressLine(progress: t.progress(at: store.now), active: t.isRunning)
                    }
                }
                .padding(.horizontal, 13 * scale)
                // Sessions and Pomodoro say what they are below; a plain timer
                // or a planned one says so here.
                if !t.isSession, t.pomodoro == nil, other(store.others) {
                    TimerKindLine(kind: TimerKind(t, schedule: schedule), scale: scale)
                        .padding(.leading, 13 * scale)
                        .padding(.bottom, 2)
                }

                if let cycle = t.pomodoro {
                    PomodoroStrip(cycle: cycle, scale: scale)
                    if settings.guidedBreaks {
                        PomodoroBreakKinds(settings: settings, scale: scale) { store.rechooseNextBreak(t.id) }
                    }
                }
                if t.isSession, let steps = t.steps {
                    SessionList(timer: t, steps: steps, store: store, settings: settings, ui: ui, scale: scale,
                                takeKeyboard: actions.focusPanel, returnKeyboard: actions.releaseFocus)
                        .guideAnchor("widget.sessionList")
                }
                controls(for: t)
                if t.isSession {
                    // Ending a session shouldn't be a guess: say it plainly.
                    HStack(spacing: 4) {
                        Spacer()
                        Button("End session") { store.remove(t.id) }
                            .buttonStyle(QuietButtonStyle())
                            .help("Stop the whole session. To move on early instead, click Next block.")
                            .accessibilityLabel("End session")
                            .guideAnchor("widget.endSession")
                    }
                    .padding(.horizontal, 7 * scale)
                    .padding(.top, -4)
                    .padding(.bottom, 4)
                }
                if let note = graceNote(t) {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiaryText)
                        .padding(.horizontal, 13 * scale)
                        .padding(.bottom, 6)
                }
            }

            let others = store.others
            if !others.isEmpty {
                Hairline()
                VStack(spacing: 0) {
                    ForEach(others) { other in
                        OtherTimerRow(timer: other, store: store, ui: ui, schedule: schedule, actions: actions, scale: scale)
                    }
                }
                .padding(.vertical, 4)
                .guideAnchor("widget.timerList")
            }

            if settings.featurePlan && !schedule.blocks.isEmpty {
                Hairline()
                TodaySection(ui: ui, schedule: schedule, actions: actions, scale: scale)
                    .guideAnchor("widget.today")
            }


            Hairline()
            HStack(spacing: 4) {
                // New timer opens the dial: turn it, or tap one of your lengths.
                Button {
                    ui.openIdleDial(settings.presets.contains(1_500) ? 1_500 : (settings.presets.first ?? 1_500))
                    actions.focusPanel()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                        Text("New timer")
                    }
                    .font(Theme.small)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("Pick a length on the dial, or tap one of your lengths")
                .fixedSize()
                .layoutPriority(1)
                if settings.featurePlan && schedule.blocks.isEmpty {
                    Button {
                        ui.editBlock(nil, schedule: schedule)
                        actions.focusPanel()
                    } label: {
                        Image(systemName: "calendar")
                    }
                    .buttonStyle(IconButtonStyle(size: 26, tint: Theme.secondaryText))
                    .help("Plan something for later today, or a routine")
                    .accessibilityLabel("Plan")
                    .guideAnchor("widget.plan")
                }
                // Help lives under Today when there's a plan; otherwise here,
                // next to Plan. Never two.
                if !(settings.featurePlan && !schedule.blocks.isEmpty) {
                    Button { actions.openHelp() } label: {
                        Image(systemName: "questionmark.circle")
                    }
                    .buttonStyle(IconButtonStyle(size: 26, tint: Theme.secondaryText))
                    .help("Help: ask how to do anything, in your own words")
                    .accessibilityLabel("Help")
                    .guideAnchor("widget.help")
                }
                // Hide stays alone on the far right. The focus sound moved up,
                // next to the timer it plays for.
                Spacer(minLength: 24)
                Button { actions.hide() } label: {
                    Text("Hide \(settings.shortcuts[.toggleWidget]?.display ?? "⌥T")")
                }
                .buttonStyle(QuietButtonStyle())
                .help("Hide the widget. Timers keep running; the time shows in the menu bar.")
                .accessibilityLabel("Hide widget")
                .guideAnchor("widget.hide")
            }
            .padding(.horizontal, 7 * scale)
            .padding(.vertical, 5)
        }
    }

    /// Only worth saying when other timers are in the list to tell it from.
    private func other(_ list: [DriftTimer]) -> Bool { !list.isEmpty }

    /// Shown once extra time has been used under a grace period.
    private func graceNote(_ t: DriftTimer) -> String? {
        guard settings.gracePeriod > 0, t.extraSoFar > 0, t.pomodoro == nil else { return nil }
        let room = store.extraLeft(t)
        return room >= 60 ? "Grace period: \(TimeFormatter.compact(room)) of extra time left" : "Grace period used. Time to wrap up."
    }

    @ViewBuilder
    private func controls(for t: DriftTimer) -> some View {
        let room = store.extraLeft(t)
        HStack(spacing: 2) {
            if t.isSession {
                Button(t.nextBlock == nil ? "Finish" : "Next block") { store.nextBlock(t.id) }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                    .lineLimit(1)
                    .fixedSize()
                    .help(t.nextBlock.map { "Done early? Start “\($0.name)” now." } ?? "Done early? Finish the session.")
                    .guideAnchor("widget.next")
                TimeStepper(timer: t, store: store)
                Button("Adjust time…") { ui.openDial(t, now: Date(), room: room); actions.focusPanel() }
                    .buttonStyle(QuietButtonStyle())
                    .guideAnchor("widget.adjust")
                Spacer()
            } else if let cycle = t.pomodoro {
                Button("Skip to \(cycle.upNext.name.lowercased())") { store.skipPhase(t.id) }
                    .buttonStyle(QuietButtonStyle())
                    .help("End this \(cycle.phaseName.lowercased()) now and start the \(cycle.upNext.name.lowercased())")
                TimeStepper(timer: t, store: store)
                Spacer()
            } else {
                QuickControls(timer: t, store: store, ui: ui, actions: actions, showPause: false)
                Spacer()
            }
        }
        .padding(.horizontal, 7 * scale)
        .padding(.vertical, 5)
    }
}

/// Pause, −5 / +5 min (each with a menu of other amounts) and Adjust time…:
/// in the open widget, and on their own when you point at the folded one.
private struct QuickControls: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore
    @ObservedObject var ui: WidgetUIState
    let actions: WidgetActions
    let showPause: Bool

    var body: some View {
        let room = store.extraLeft(timer)
        HStack(spacing: 2) {
            if showPause {
                Button { store.toggle(timer.id) } label: {
                    Image(systemName: timer.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 18)
                }
                .buttonStyle(QuietButtonStyle())
                .help(timer.isRunning ? "Pause (Space)" : "Resume (Space)")
                .accessibilityLabel(timer.isRunning ? "Pause" : "Resume")
                .guideAnchor("widget.pause")
            }
            TimeStepper(timer: timer, store: store)
            Button("Adjust time…") { ui.openDial(timer, now: Date(), room: room); actions.focusPanel() }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .help("Turn a dial or pick 5, 10, 15, 20, 25, 30, 45 min, 1 h or 2 h")
                .guideAnchor("widget.adjust")
        }
    }


}

/// − and + with the step between them. The menu only picks the step (1, 5,
/// 10, 15 or 30 min); − and + change the time by it. In a session, − and +
/// change the current block (a change to the plan, so the grace period
/// doesn't block it); a planned session keeps its end time when it can.
private struct TimeStepper: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore
    @AppStorage("adjustStepMinutes") private var minutes = 5

    var body: some View {
        let step = TimeInterval(minutes * 60)
        let left = timer.remaining(at: store.now)
        let room = timer.isSession ? .infinity : store.extraLeft(timer)
        HStack(spacing: 0) {
            Button { change(-step) } label: {
                Image(systemName: "minus").font(.system(size: 9.5, weight: .bold))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .disabled(left <= step + 59)
            .help("\(minutes) min less")
            .accessibilityLabel("\(minutes) minutes less")
            .guideAnchor("widget.minus5")
            Menu {
                ForEach([1, 5, 10, 15, 30], id: \.self) { m in
                    Button { minutes = m } label: {
                        if m == minutes { Label("\(m) min", systemImage: "checkmark") } else { Text("\(m) min") }
                    }
                }
            } label: {
                Text("\(minutes) min \(Image(systemName: "chevron.down"))")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("How much − and + change the time. Picking one doesn't change the time.")
            .accessibilityLabel("Step, \(minutes) minutes")
            .guideAnchor("widget.minusMenu")
            .guideAnchor("widget.plusMenu")
            Button { change(step) } label: {
                Image(systemName: "plus").font(.system(size: 9.5, weight: .bold))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .disabled(room < 1)
            .help(room < 1 ? "Grace period used" : "\(minutes) min more")
            .accessibilityLabel("\(minutes) minutes more")
            .guideAnchor("widget.plus5")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.primaryText)
        .padding(.trailing, 2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.control))
        .fixedSize()
    }

    private func change(_ delta: TimeInterval) {
        if timer.isSession {
            if !store.nudgeBlock(timer.id, by: delta) { NSSound.beep() }
        } else {
            let room = store.extraLeft(timer)
            store.adjust(timer.id, by: delta > 0 ? min(delta, room) : delta)
        }
    }
}

/// Shows where you are in a Pomodoro set and what's next:
///   ● ● ○ ○   Focus 2 of 4 · Break next, 5 min
private struct PomodoroStrip: View {
    let cycle: PomodoroCycle
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(1...max(1, cycle.roundsPerSet), id: \.self) { i in
                    Capsule()
                        .fill(dotColor(i))
                        .frame(width: i == cycle.roundInSet ? 14 : 6, height: 6)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(cycle.isBreak ? "\(cycle.phaseName) — step away" : "Focus \(cycle.roundInSet) of \(cycle.roundsPerSet)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(cycle.isBreak ? Theme.accent : Theme.primaryText)
                Text("\(!cycle.isBreak && cycle.breakKind != nil ? "\(cycle.breakKind!.title) break" : cycle.upNext.name) next, \(TimeFormatter.compact(cycle.upNext.duration)). Runs on its own.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 13 * scale)
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }

    private func dotColor(_ i: Int) -> Color {
        if i < cycle.roundInSet { return Theme.accent.opacity(0.55) }
        if i == cycle.roundInSet { return cycle.isBreak ? Theme.accent.opacity(0.55) : Theme.accent }
        return Theme.control
    }
}

/// Focus sound in one chip: what's playing (or Sound off); the menu turns it
/// on or off and picks the sound.
private struct FocusSoundChip: View {
    @ObservedObject var settings: AppSettings
    /// Just the headphones, glowing when a sound is on: for beside the time.
    var compact = false
    var size: CGFloat = 26

    var body: some View {
        Menu {
            Toggle("Play while a timer runs", isOn: $settings.focusSoundEnabled)
            Divider()
            ForEach(Soundscape.Category.allCases) { category in
                Section(category.title) {
                    ForEach(category.scapes) { scape in
                        Button {
                            settings.soundscape = scape
                            settings.focusSoundEnabled = true
                        } label: {
                            if settings.focusSoundEnabled && settings.soundscape == scape {
                                Label(scape.title, systemImage: "checkmark")
                            } else {
                                Text(scape.title)
                            }
                        }
                        .help(scape.subtitle)
                    }
                }
            }
        } label: {
            if compact {
                Image(systemName: "headphones")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(settings.focusSoundEnabled ? Theme.accent : Theme.secondaryText)
                    .frame(width: size, height: size)
                    .contentShape(Rectangle())
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "headphones").font(.system(size: 10, weight: .semibold))
                    Text(settings.focusSoundEnabled ? settings.soundscape.title : "Off")
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(settings.focusSoundEnabled ? Theme.accent : Theme.secondaryText)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(compact ? "Focus sound: \(settings.focusSoundEnabled ? settings.soundscape.title : "off"). Plays softly while a timer runs." : "Focus sound: plays softly while a timer runs and goes quiet on breaks")
        .accessibilityLabel(settings.focusSoundEnabled ? "Focus sound: \(settings.soundscape.title)" : "Focus sound off")
    }
}


private struct OtherTimerRow: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let actions: WidgetActions
    let scale: CGFloat
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(timer: timer, size: 6 * scale)
            // The task, and under it what kind of timer it is.
            VStack(alignment: .leading, spacing: 1) {
                TaskLabel(timer: timer, store: store, ui: ui, actions: actions,
                          size: 12 * scale, maxWidth: 150 * scale, fieldWidth: 130 * scale)
                TimerKindLine(kind: TimerKind(timer, schedule: schedule), scale: scale)
            }
            Spacer(minLength: 6)
            if timer.isFinished {
                Text("Done")
                    .font(Theme.digits(13 * scale))
                    .foregroundStyle(Theme.accent)
            } else {
                Button {
                    ui.openDial(timer, now: Date(), room: store.extraLeft(timer))
                    actions.focusPanel()
                } label: {
                    Text(TimeFormatter.clock(timer.remaining(at: store.now)))
                        .font(Theme.digits(13 * scale))
                        .foregroundStyle(timer.isPaused ? Theme.tertiaryText : Theme.primaryText)
                }
                .buttonStyle(EditableTextStyle(active: ui.dialID == timer.id))
                .help("Click to change the time")
            }
            if !timer.isFinished {
                Button { store.toggle(timer.id) } label: {
                    Image(systemName: timer.isRunning ? "pause.fill" : "play.fill")
                }
                .buttonStyle(IconButtonStyle(size: 22 * scale))
                .help(timer.isRunning ? "Pause" : "Resume")
                .accessibilityLabel(timer.isRunning ? "Pause" : "Resume")
            }
            Button { store.remove(timer.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(IconButtonStyle(size: 22 * scale))
                .help(timer.isFinished ? "Dismiss" : "Cancel")
                .accessibilityLabel(timer.isFinished ? "Dismiss" : "Cancel")
        }
        .frame(minHeight: 38 * scale)
        .padding(.leading, 13 * scale)
        .padding(.trailing, 7 * scale)
        .background(hovering ? Theme.control : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { store.makePrimary(timer.id) }
        .help("Click to show this timer at the top")
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Show at top") { store.makePrimary(timer.id) }
        .accessibilityAction(named: timer.isRunning ? "Pause" : "Resume") { store.toggle(timer.id) }
        .accessibilityAction(named: "Cancel") { store.remove(timer.id) }
    }
}

/// What kind of timer this is, for the list of all timers: a plain timer,
/// a session of blocks, Pomodoro, a routine or something planned for today.
struct TimerKind: Equatable {
    var symbol: String
    var title: String
    var detail: String

    @MainActor
    init(_ t: DriftTimer, schedule: ScheduleStore) {
        let planned = t.blockID.flatMap { schedule.block($0) }
        if let c = t.pomodoro {
            symbol = "arrow.triangle.2.circlepath"
            title = "Pomodoro"
            detail = c.isBreak ? c.phaseName.lowercased() : "\(c.roundInSet) of \(c.roundsPerSet)"
        } else if let block = planned, block.isRepeating {
            symbol = "repeat"
            title = "Routine"
            detail = schedule.describeDays(block)
        } else if planned != nil || t.blockID != nil {
            symbol = "calendar"
            title = "Planned"
            detail = t.isSession ? "block \(t.step + 1) of \(t.steps?.count ?? 0)" : "today"
        } else if t.isSession {
            symbol = "list.bullet"
            title = "Session"
            detail = t.name ?? "\(t.step + 1) of \(t.steps?.count ?? 0)"
        } else {
            symbol = "timer"
            title = "Timer"
            detail = TimeFormatter.compact(t.duration)
        }
    }
}

/// "↻ Pomodoro · focus 2 of 4", small and quiet under a timer's name.
struct TimerKindLine: View {
    let kind: TimerKind
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: kind.symbol)
                .font(.system(size: 8.5 * scale, weight: .semibold))
                .frame(width: 11 * scale)
            Text(kind.title).fontWeight(.semibold)
                .foregroundStyle(Theme.secondaryText)
            Text("· \(kind.detail)")
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 10.5 * scale))
        .foregroundStyle(Theme.tertiaryText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.title), \(kind.detail)")
    }
}

private struct ProgressLine: View {
    let progress: Double
    let active: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.control)
                Capsule()
                    .fill(active ? Theme.accent : Theme.tertiaryText)
                    .frame(width: max(2, proxy.size.width * progress))
            }
        }
        .frame(height: 2)
        .padding(.bottom, 4)
        .accessibilityHidden(true)
    }
}

private struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 0.5)
    }
}

// MARK: - Editing in place

/// A timer's task. Click to rename it right where it is; a timer without one
/// invites one with a faint "+ Add task".
private struct TaskLabel: View {
    let timer: DriftTimer
    @ObservedObject var store: TimerStore
    @ObservedObject var ui: WidgetUIState
    let actions: WidgetActions
    let size: CGFloat
    let maxWidth: CGFloat
    let fieldWidth: CGFloat

    @FocusState private var focused: Bool

    /// In a session, the label is the time block you're on.
    private var label: String? { timer.isSession ? timer.currentBlock?.name : timer.name }

    var body: some View {
        if ui.renamingID == timer.id {
            HStack(spacing: 2) {
                TextField(listening ? "Listening…" : "What is it for?", text: $ui.draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: size + 0.5, weight: .medium))
                    .foregroundStyle(Theme.primaryText)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand(perform: cancel)
                    .accessibilityLabel("Task name")
                if ui.voiceEnabled {
                    NameMic(voice: ui.nameVoice, size: size, start: startDictation)
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, ui.voiceEnabled ? 2 : 6)
            .frame(width: fieldWidth + (ui.voiceEnabled ? size + 8 : 0), height: size + 10)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.accent, lineWidth: listening ? 1.5 : 1))
            .onAppear { DispatchQueue.main.async { focused = true } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if note.object is FloatingPanel { focused = true }
            }
            .onChange(of: focused) { isFocused in
                // Clicking the mic shouldn't close the field.
                if !isFocused && ui.renamingID == timer.id && !dictating { commit() }
            }
            .onReceive(ui.nameVoice.$transcript) { text in
                if listening && !text.isEmpty { ui.draft = text }
            }
            .onDisappear { if dictating { ui.nameVoice.cancel() } }
        } else if timer.pomodoro != nil {
            Text(timer.displayName ?? "")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(timer.pomodoro?.isBreak == true ? Theme.accent : Theme.secondaryText)
                .lineLimit(1)
        } else if timer.isFinished && timer.name == nil {
            EmptyView()
        } else {
            Button {
                actions.acknowledge()
                ui.beginRename(timer)
                actions.focusPanel()
            } label: {
                if let name = label {
                    Text(name)
                        .font(.system(size: size, weight: .medium))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                } else {
                    // One Text, so it sits on the same baseline as the time.
                    (Text(Image(systemName: "pencil")).font(.system(size: size - 1, weight: .semibold))
                        + Text(" Name it").font(.system(size: size, weight: .medium)))
                    .foregroundStyle(Theme.tertiaryText)
                }
            }
            .buttonStyle(EditableTextStyle(active: false))
            .frame(maxWidth: maxWidth, alignment: .leading)
            .fixedSize(horizontal: label == nil, vertical: false)
            .help(label == nil ? "Add what this timer is for" : (timer.isSession ? "\(timer.name ?? "Session"): block \(timer.step + 1) of \(timer.steps?.count ?? 0). Click to rename" : "Click to rename"))
            .accessibilityLabel(label.map { "Task: \($0). Rename" } ?? "Add task")
        }
    }

    private var listening: Bool { ui.nameVoice.phase == .listening }
    private var dictating: Bool { ui.nameVoice.phase == .listening || ui.nameVoice.phase == .requesting }

    /// Click the mic, say it: the words fill the box as you speak, and the name
    /// is saved when you pause.
    private func startDictation() {
        actions.acknowledge()
        if dictating { ui.nameVoice.finish(); return }
        let state = ui
        ui.nameVoice.onFinish = { [weak state] text in
            guard let ui = state, ui.renamingID == timer.id else { return }
            ui.draft = text
            commit()
        }
        ui.nameVoice.start()
    }

    private func commit() {
        if dictating { ui.nameVoice.cancel() }
        guard ui.renamingID == timer.id else { return }
        store.rename(timer.id, to: ui.draft)
        ui.renamingID = nil
        ui.draft = ""
        actions.releaseFocus()
    }

    private func cancel() {
        if dictating { ui.nameVoice.cancel() }
        ui.renamingID = nil
        ui.draft = ""
        actions.releaseFocus()
    }
}

/// Text you can click to edit: a dotted underline on hover says so.
struct EditableTextStyle: ButtonStyle {
    let active: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(active ? Theme.accent.opacity(0.14) : (hovering || configuration.isPressed ? Theme.control : Color.clear))
            )
            .padding(.horizontal, -3)
            .padding(.vertical, -1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

// MARK: - Dial

/// Change a timer's time by turning a dial: a minute per notch, a full turn
/// is an hour. Presets and ±5 sit underneath. The timer follows live; Cancel
/// puts it back.
private struct DialSection: View {
    /// nil: a new timer, started with Start.
    let timer: DriftTimer?
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var ui: WidgetUIState
    let actions: WidgetActions

    @State private var lastAngle: Double?
    @State private var accumulated: Double = 0

    private static let diameter: CGFloat = 184

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(timer.map { $0.displayName ?? "Timer" } ?? "New timer")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(timer == nil ? "turn, or tap a length" : "drag, scroll or use arrows")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 8)

            if ui.dialLimited {
                Text(timer?.isSession == true && !settings.extraInSessions ? "Time blocks can be shortened, not stretched" : "Up to \(TimeFormatter.compact(ui.dialMax)) with your grace period")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiaryText)
                    .padding(.bottom, 6)
            }
            DialFace(value: ui.dialValue, typing: ui.dialTyping)
                .guideAnchor("dial.face")
                .frame(width: Self.diameter, height: Self.diameter)
                .noWindowDrag("dial", ui)
                .contentShape(Circle())
                .gesture(turn)
                .overlay {
                    // The number in the middle: double-click to type a time.
                    if ui.dialTyping {
                        DialTypeField(ui: ui, store: store)
                    } else {
                        Color.clear
                            .frame(width: 110, height: 56)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { ui.dialTyping = true }
                            .help("Double-click to type a time")
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Time left")
                .accessibilityValue(TimeFormatter.spoken(ui.dialValue))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: ui.setDial(ui.dialValue + 60, store: store)
                    case .decrement: ui.setDial(ui.dialValue - 60, store: store)
                    @unknown default: break
                    }
                }

            HStack(spacing: 8) {
                step("−5 min", -300)
                step("−1", -60)
                step("+1", 60)
                step("+5 min", 300)
            }
            .padding(.top, 10)
            .padding(.bottom, 10)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 5), spacing: 5) {
                ForEach(Array(settings.presets.prefix(10).enumerated()), id: \.offset) { item in
                    let seconds = item.element
                    Button(TimeFormatter.compact(seconds)) {
                        ui.setDial(seconds, store: store)
                        finish(commit: true)
                    }
                    .buttonStyle(PresetChipStyle(selected: ui.dialValue == seconds))
                    .accessibilityLabel("Set to \(TimeFormatter.spoken(seconds))")
                }
            }

            HStack(spacing: 6) {
                Spacer()
                if timer == nil {
                    Button("Type a task…") {
                        ui.idleDial = false
                        actions.openComposer()
                    }
                    .buttonStyle(QuietButtonStyle())
                    .help("Name it and set the time in the launcher")
                }
                Button("Cancel") { finish(commit: false) }
                    .buttonStyle(QuietButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(timer == nil ? "Start \(TimeFormatter.compact(ui.dialValue))" : "Done") { finish(commit: true) }
                    .buttonStyle(QuietButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .guideAnchor("dial.done")
            }
            .padding(.top, 10)
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }

    private func step(_ title: String, _ delta: TimeInterval) -> some View {
        Button(title) { ui.setDial(ui.dialValue + delta, store: store) }
            .buttonStyle(StepChipStyle())
            .accessibilityLabel(delta > 0 ? "Add \(TimeFormatter.spoken(delta))" : "Remove \(TimeFormatter.spoken(-delta))")
    }

    private func finish(commit: Bool) {
        if timer == nil {
            let value = ui.dialValue
            ui.idleDial = false
            if commit { store.create(seconds: value) }
        } else {
            ui.closeDial(commit: commit, store: store)
        }
        actions.releaseFocus()
    }

    /// Dragging around the ring: one minute per 6°.
    private var turn: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let c = Self.diameter / 2
                let angle = atan2(Double(g.location.y - c), Double(g.location.x - c)) * 180 / .pi
                if let last = lastAngle {
                    var d = angle - last
                    if d > 180 { d -= 360 }
                    if d < -180 { d += 360 }
                    accumulated += d / 6
                    let whole = accumulated.rounded(.towardZero)
                    if whole != 0 {
                        accumulated -= whole
                        ui.setDial(ui.dialValue + whole * 60, store: store)
                    }
                }
                lastAngle = angle
            }
            .onEnded { _ in
                lastAngle = nil
                accumulated = 0
            }
    }
}

private struct DialFace: View {
    let value: TimeInterval
    var typing = false

    var body: some View {
        let minutes = value.truncatingRemainder(dividingBy: 3_600) / 3_600
        let fullHour = value >= 3_600 && minutes == 0
        let fraction = fullHour ? 1 : minutes
        let hours = Int(value / 3_600)
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let ring = size / 2 - 16
            ZStack {
                ForEach(0..<60, id: \.self) { i in
                    Capsule()
                        .fill(Theme.tertiaryText.opacity(i % 5 == 0 ? 1 : 0.7))
                        .frame(width: i % 5 == 0 ? 1.6 : 1.1, height: i % 5 == 0 ? 6 : 4)
                        .offset(y: -(size / 2 - 4))
                        .rotationEffect(.degrees(Double(i) * 6))
                }
                Circle()
                    .stroke(Theme.control, lineWidth: 10)
                    .frame(width: ring * 2, height: ring * 2)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: ring * 2, height: ring * 2)
                Circle()
                    .fill(Theme.surface)
                    .overlay(Circle().strokeBorder(Theme.accent, lineWidth: 3))
                    .frame(width: 22, height: 22)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    .offset(y: -ring)
                    .rotationEffect(.degrees(fullHour ? 0 : minutes * 360))
                VStack(spacing: 6) {
                    Text(TimeFormatter.clock(value))
                        .font(Theme.digits(34))
                        .kerning(-0.5)
                        .foregroundStyle(Theme.primaryText)
                        .opacity(typing ? 0 : 1)
                    Text(typing ? "Return to set" : hours > 0 ? "\(hours) h + minutes on the ring" : "Double-click to type")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(width: size, height: size)
        }
    }
}

private struct StepChipStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.primaryText)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(configuration.isPressed || hovering ? Theme.controlHover : Theme.control))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

private struct PresetChipStyle: ButtonStyle {
    let selected: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(selected ? Color.white : (hovering ? Theme.primaryText : Theme.secondaryText))
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Theme.accent : (configuration.isPressed || hovering ? Theme.controlHover : Theme.control))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

// MARK: - Schedule

/// "Deep work starts now": start, push it five minutes, or skip today.
/// Left alone, the block starts by itself when the countdown runs out.
private struct BlockPrompt: View {
    let occurrence: BlockOccurrence
    let prompt: ScheduleStore.Prompt
    @ObservedObject var schedule: ScheduleStore
    let actions: WidgetActions

    var body: some View {
        let left = max(0, prompt.deadline.timeIntervalSince(schedule.now))
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Image(systemName: "calendar")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("\(occurrence.name) starts now")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
            }
            Text("\(Schedule.range(startMinute: occurrence.startMinute, duration: occurrence.duration)) · starts by itself in \(TimeFormatter.clock(left))")
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .padding(.leading, 18)
            HStack(spacing: 5) {
                Button("Start") { schedule.start(prompt.blockID) }
                    .buttonStyle(PillButtonStyle(prominent: true))
                Button("In 5 min") { schedule.snooze(prompt.blockID) }
                    .buttonStyle(PillButtonStyle())
                Button("Skip today") { schedule.skipToday(prompt.blockID) }
                    .buttonStyle(PillButtonStyle())
            }
            .padding(.leading, 18)
            .padding(.top, 6)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.13)))
        .padding(6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(occurrence.name) starts now")
    }
}

/// "Next: Email at 1:00 PM" under the timer.
struct NextBlockLine: View {
    let entry: ScheduleStore.Entry
    let tomorrow: Bool
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let actions: WidgetActions
    let scale: CGFloat

    var body: some View {
        Button {
            ui.editBlock(entry.block.id, schedule: schedule)
            actions.focusPanel()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar").font(.system(size: 10, weight: .semibold))
                Text("Next")
                Text(entry.occurrence.name).fontWeight(.semibold).foregroundStyle(Theme.primaryText).lineLimit(1)
                Text("\(tomorrow ? "tomorrow " : "")at \(Schedule.time(entry.occurrence.startMinute))").lineLimit(1)
            }
            .font(.system(size: 11.5 * min(scale, 1.15)))
            .foregroundStyle(Theme.secondaryText)
        }
        .buttonStyle(.plain)
        .padding(.leading, 33 * scale)
        .padding(.trailing, 10)
        .padding(.bottom, 7)
        .help("Click to change or skip it")
    }
}

/// Today's plan, in the expanded widget.
private struct TodaySection: View {
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let actions: WidgetActions
    let scale: CGFloat
    @State private var showEarlier = false

    var body: some View {
        // What's still ahead; earlier and skipped items fold away.
        let all = schedule.today()
        let finished: Set<ScheduleStore.EntryState> = [.done, .passed, .skipped]
        let earlier = all.filter { finished.contains($0.state) }
        let entries = showEarlier ? all : all.filter { !finished.contains($0.state) }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("TODAY")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.tertiaryText)
                Spacer()
                Button {
                    ui.editBlock(nil, schedule: schedule)
                    actions.focusPanel()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        Text("Plan")
                    }
                }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .help("Plan something for later today. Or type “Deep work weekdays at 9” for a routine.")
                .guideAnchor("widget.plan")
            }
            .padding(.leading, 13 * scale)
            .padding(.trailing, 7 * scale)
            .padding(.top, 2)

            if entries.isEmpty {
                Text(schedule.blocks.isEmpty ? "Plan from ⌥ Space: “Client call at 2pm for 30m”" : earlier.isEmpty ? "Nothing planned today" : "Nothing else today")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.tertiaryText)
                    .padding(.horizontal, 13 * scale)
                    .padding(.bottom, 7)
            }
            ForEach(entries) { entry in
                BlockRow(entry: entry, open: {
                    ui.editBlock(entry.block.id, schedule: schedule)
                    actions.focusPanel()
                }, skip: {
                    schedule.skipToday(entry.block.id, undo: entry.state == .skipped)
                }, remove: {
                    ui.delete(entry.block.id, schedule: schedule)
                })
            }
            HStack(spacing: 4) {
                if !earlier.isEmpty {
                    Button(showEarlier ? "Hide earlier" : "Show \(earlier.count) earlier") { showEarlier.toggle() }
                        .buttonStyle(QuietButtonStyle())
                }
                Spacer(minLength: 4)
                // Help sits with the planning things, bottom right.
                Button { actions.openHelp() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(IconButtonStyle(size: 24, tint: Theme.tertiaryText))
                    .help("Help: ask how to do anything, in your own words")
                    .accessibilityLabel("Help")
                    .guideAnchor("widget.help")
            }
            .padding(.leading, 6 * scale)
            .padding(.trailing, 7 * scale)
        }
        .padding(.bottom, 3)
    }
}

private struct BlockRow: View {
    let entry: ScheduleStore.Entry
    let open: () -> Void
    let skip: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    private var faded: Bool {
        let quiet: [ScheduleStore.EntryState] = [.done, .passed, .skipped]
        return quiet.contains(entry.state)
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                // Just the start: the name gets the room. The full range is in the tooltip.
                Text(Schedule.time(entry.occurrence.startMinute))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(faded ? Theme.tertiaryText : Theme.secondaryText)
                    .frame(width: 60, alignment: .leading)
                Text(entry.occurrence.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(faded ? Theme.tertiaryText : Theme.primaryText)
                    .strikethrough(entry.state == .skipped)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if entry.occurrence.edited {
                    Tag(text: "today", style: .plain).help("Changed for today only")
                } else if entry.block.isRepeating {
                    Image(systemName: "repeat").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                }
                // The status tag sits on the right edge, in line with + Plan and the
                // times above. Hovering swaps it for × (easy to remove; Undo shows at the top).
                ZStack(alignment: .trailing) {
                    stateTag
                        .opacity(hovering ? 0 : 1)
                    Button(action: remove) { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(size: 20))
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                        .help(entry.block.isRepeating ? "Delete this routine" : "Delete")
                        .accessibilityLabel("Delete \(entry.occurrence.name)")
                }
            }
            .padding(.leading, 13)
            .padding(.trailing, 13)
            .frame(height: 26)
            .background(hovering ? Theme.control : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(Schedule.range(startMinute: entry.occurrence.startMinute, duration: entry.occurrence.duration))\((entry.block.steps?.count ?? 0) > 1 ? " · \(entry.block.steps?.count ?? 0) time blocks" : ""). Click to change it.")
        .contextMenu {
            Button("Edit…", action: open)
            Button(entry.state == .skipped ? "Don’t Skip Today" : "Skip Today", action: skip)
            Divider()
            Button(entry.block.isRepeating ? "Delete Routine" : "Delete", action: remove)
        }
        .accessibilityAction(named: "Delete", remove)
        .accessibilityLabel("\(entry.occurrence.name), \(Schedule.range(startMinute: entry.occurrence.startMinute, duration: entry.occurrence.duration))")
    }
}

extension BlockRow {
    @ViewBuilder fileprivate var stateTag: some View {
        switch entry.state {
        case .running: Tag(text: "Now", style: .strong)
        case .next: Tag(text: "Next", style: .soft)
        case .due: Tag(text: "Starting", style: .soft)
        case .done: Tag(text: "Done", style: .plain)
        case .skipped: Tag(text: "Skipped", style: .plain)
        case .upcoming, .passed: EmptyView()
        }
    }
}

private struct Tag: View {
    enum Style { case strong, soft, plain }
    let text: String
    let style: Style

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(style == .strong ? Color.white : style == .soft ? Theme.accent : Theme.tertiaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(style == .strong ? Theme.accent : style == .soft ? Theme.accent.opacity(0.14) : Color.clear))
    }
}

/// Create or change a block: name, drag it on a timeline, length, repeat days.
/// For a repeating block that's on today, a change can be for today only.
private struct BlockEditor: View {
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    let store: TimerStore
    let actions: WidgetActions
    @FocusState private var nameFocused: Bool
    @State private var splitText = ""
    @State private var rowDrag: RowDrag?

    private static let lengths: [TimeInterval] = [900, 1_500, 1_800, 2_700, 3_600, 5_400, 7_200]

    var body: some View {
        if let draft = ui.blockDraft {
            content(draft)
        }
    }

    /// Fill this plan or routine from a saved session, or save its blocks as one.
    @ViewBuilder
    private func savedSessionRow(_ draft: BlockDraft) -> some View {
        let saved = schedule.savedSessions
        let steps = draft.steps ?? []
        let canSave = steps.count > 1 && !draft.name.trimmingCharacters(in: .whitespaces).isEmpty
        if !saved.isEmpty || canSave {
            HStack(spacing: 8) {
                if !saved.isEmpty {
                    Menu {
                        ForEach(saved) { session in
                            Button("\(session.name)  ·  \(session.steps.count) blocks, \(TimeFormatter.compact(session.total))") {
                                ui.blockDraft?.name = session.name
                                ui.blockDraft?.steps = session.steps
                                ui.blockDraft?.duration = session.total
                            }
                        }
                        Divider()
                        // Change one, or delete it. This plan waits underneath.
                        Menu("Edit or delete a saved session") {
                            ForEach(saved) { session in
                                Button(session.name) { ui.editSaved(session) }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "bookmark")
                            Text("Use a saved session")
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Fill this in from a session you saved")
                    .guideAnchor("planner.useSaved")
                }
                Spacer(minLength: 4)
                if canSave {
                    let isSaved = schedule.isSaved(session: draft.name)
                    Button {
                        schedule.save(session: draft.name, steps: steps)
                    } label: {
                        Label(isSaved ? "Saved" : "Save session", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isSaved ? Theme.secondaryText : Theme.accent)
                    .disabled(isSaved)
                    .help(isSaved ? "Already in Saved Sessions" : "Save these blocks to run again or use for a routine")
                    .guideAnchor("planner.saveSession")
                }
            }
            .padding(.top, 8)
        }
    }

    private func binding<T>(_ key: WritableKeyPath<BlockDraft, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { ui.blockDraft?[keyPath: key] ?? fallback },
                set: { ui.blockDraft?[keyPath: key] = $0 })
    }

    @ViewBuilder
    private func content(_ draft: BlockDraft) -> some View {
        let block = draft.id.flatMap { schedule.block($0) }
        let todayOcc = draft.id.flatMap { schedule.occurrenceToday($0) }
        let key = schedule.dayKey
        let skipped = block?.status[key] == .skipped
        let twoWay = block?.isRepeating == true && todayOcc != nil && draft.changedTime && !draft.changedRepeat
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(draft.id != nil ? (draft.days == nil ? "EDIT WORK SESSION" : "EDIT ROUTINE") : (draft.days == nil ? "PLAN A WORK SESSION" : "NEW ROUTINE"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .kerning(0.4)
                    .foregroundStyle(Theme.accent)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(IconButtonStyle(size: 22, tint: Theme.secondaryText))
                    .help("Close without saving (esc)")
                    .accessibilityLabel("Close")
            }
            .padding(.bottom, 4)
            TextField("What is it for?", text: binding(\.name, ""))
                .noWindowDrag("planner-name", ui)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))
                .focused($nameFocused)
                .onSubmit { nameFocused = false }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(nameFocused ? Theme.accent : Color.clear, lineWidth: 1))
                .onAppear { if draft.name.isEmpty { DispatchQueue.main.async { nameFocused = true } } }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                    if note.object is FloatingPanel, draft.name.isEmpty { nameFocused = true }
                }

            savedSessionRow(draft)

            // Click a time to type it exactly; drag on the timeline for rough moves.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                TimeEntry(minute: draft.startMinute, label: "Start time") { m in
                    ui.blockDraft?.startMinute = m
                    if var next = ui.blockDraft { BlockTimeline.frame(&next, force: true); ui.blockDraft = next }
                }
                Text("–").font(Theme.digits(19)).foregroundStyle(Theme.tertiaryText)
                TimeEntry(minute: (draft.startMinute + Int(draft.duration / 60)) % 1_440, label: "End time") { m in
                    var length = m - draft.startMinute
                    if length <= 0 { length += 1_440 }
                    ui.blockDraft?.duration = TimeInterval(max(5, min(16 * 60, length)) * 60)
                }
                Spacer()
                Text(TimeFormatter.compact(draft.duration))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(.top, 11)
            .padding(.bottom, 6)

            if passedToday(draft) {
                Text("That time has passed today, so it’ll be planned for tomorrow.")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.bottom, 6)
            }
            BlockTimeline(ui: ui, schedule: schedule)
                .guideAnchor("planner.timeline")

            // − and + move by the step; dragging and scrolling use it too.
            row("Step") {
                HStack(spacing: 2) {
                    ForEach([1, 5, 10], id: \.self) { m in
                        Button("\(m) min") { ui.nudgeStep = m }
                            .buttonStyle(StepTabStyle(selected: ui.nudgeStep == m))
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.control))
            }
            row("Start") {
                nudgeButton("−", "Earlier by \(ui.nudgeStep) min") { ui.nudge(-1, length: false) }
                Text(Schedule.time(draft.startMinute))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.primaryText)
                    .frame(minWidth: 64)
                nudgeButton("+", "Later by \(ui.nudgeStep) min") { ui.nudge(1, length: false) }
            }
            row("Length") {
                nudgeButton("−", "\(ui.nudgeStep) min shorter") { ui.nudge(-1, length: true) }
                Text(TimeFormatter.compact(draft.duration))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.primaryText)
                    .frame(minWidth: 64)
                nudgeButton("+", "\(ui.nudgeStep) min longer") { ui.nudge(1, length: true) }
                ForEach([1_500.0, 2_700, 3_600], id: \.self) { l in lengthChip(l, draft) }
            }
            row("Repeat") {
                Button(onceTitle(draft, key)) {
                    let cal = Calendar.current
                    let nowMinute = cal.component(.hour, from: schedule.now) * 60 + cal.component(.minute, from: schedule.now)
                    ui.blockDraft?.days = nil
                    if draft.startMinute <= nowMinute, let t = cal.date(byAdding: .day, value: 1, to: schedule.now) {
                        ui.blockDraft?.date = Schedule.dayKey(t)
                    } else {
                        ui.blockDraft?.date = key
                    }
                }
                .buttonStyle(PillButtonStyle(selected: draft.days == nil))
                Button("Weekdays") { ui.blockDraft?.days = [1, 2, 3, 4, 5] }
                    .buttonStyle(PillButtonStyle(selected: Set(draft.days ?? []) == Set(1...5)))
                Button("Every day") { ui.blockDraft?.days = Array(0...6) }
                    .buttonStyle(PillButtonStyle(selected: Set(draft.days ?? []) == Set(0...6)))
            }
            .guideAnchor("planner.routine")
            row("") {
                ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { d in
                    Button(String(Schedule.shortDayNames[d].prefix(1))) {
                        var set = Set(draft.days ?? [])
                        if set.contains(d) { set.remove(d) } else { set.insert(d) }
                        ui.blockDraft?.days = set.isEmpty ? nil : set.sorted()
                    }
                    .buttonStyle(PillButtonStyle(selected: draft.days?.contains(d) == true, square: true))
                    .help(Schedule.shortDayNames[d])
                }
            }
            .guideAnchor("planner.days")

            splitSection(draft)

            Text(hint(twoWay: twoWay, block: block))
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)

            HStack(spacing: 6) {
                if let id = draft.id {
                    Button(draft.days == nil ? "Delete" : "Delete routine") {
                        ui.delete(id, schedule: schedule)
                        actions.releaseFocus()
                    }
                    .buttonStyle(PillButtonStyle(destructive: true))
                }
                if let id = draft.id, todayOcc != nil, !twoWay {
                    Button(skipped ? "Don’t skip" : "Skip today") {
                        schedule.skipToday(id, undo: skipped)
                    }
                    .buttonStyle(PillButtonStyle())
                }
                if draft.id == nil {
                    Button("Start now") { startNow(draft) }
                        .buttonStyle(PillButtonStyle())
                        .help("Start it now instead of later")
                        .guideAnchor("planner.startNow")
                }
                Spacer()
                Button("Cancel") { close() }
                    .buttonStyle(PillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                if twoWay, let block {
                    Button("Just today") { save(todayOnly: true) }
                        .buttonStyle(PillButtonStyle())
                    Button(allLabel(block)) { save(todayOnly: false) }
                        .buttonStyle(PillButtonStyle(prominent: true))
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Save (⌘Return)")
                } else {
                    Button(draft.id != nil ? "Save" : draft.days == nil ? "Plan it" : "Add routine") { save(todayOnly: false) }
                        .buttonStyle(PillButtonStyle(prominent: true))
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Save (⌘Return). Return only finishes typing.")
                        .guideAnchor("planner.planIt")
                }
            }
            .padding(.top, 12)
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }

    /// Time blocks: the steps of this work session, run back to back.
    @ViewBuilder
    private func splitSection(_ draft: BlockDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(draft.steps.map { "\($0.count) time blocks" } ?? "Time blocks")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                if draft.steps != nil {
                    Button("Don’t split") { ui.blockDraft?.steps = nil }
                        .buttonStyle(PillButtonStyle())
                        .help("Run it as one timer")
                }
            }
            splitEvenlyRow(draft)
            Text("Split this work session into steps that run back to back, like inbox → plan → review.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let steps = draft.steps {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { item in
                        stepRow(item.offset, item.element, draft: draft, steps: steps)
                    }
                }
            }
            HStack(spacing: 14) {
                Button {
                    addStep(draft)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        Text(draft.steps == nil ? "Add a time block" : "Add another")
                    }
                }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .help("Adds 15 minutes at the end. Or hover the timeline and click +.")
                addBreakMenu(draft)
                    .guideAnchor("planner.addBreak")
            }
            TextField("Or type them: inbox 10m, plan 20m, review 10m", text: $splitText)
                .noWindowDrag("planner-split", ui)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.control))
                .onSubmit {
                    guard var d = ui.blockDraft else { return }
                    applySplit(&d)
                    ui.blockDraft = d
                }
        }
        .padding(.top, 12)
    }

    /// One time block: when it starts, a name you can type over, − / + length, and a ⋯ menu.
    private func stepRow(_ i: Int, _ step: TimeBlock, draft: BlockDraft, steps: [TimeBlock]) -> some View {
        let start = draft.startMinute + Int(steps.prefix(i).reduce(0) { $0 + $1.seconds } / 60)
        return HStack(spacing: 5) {
            ReorderGrip(index: i, pitch: 25, range: 0...(steps.count - 1), drag: $rowDrag, ui: ui,
                        zone: "planner-grip-\(i)") { from, to in
                editSteps { $0.moveBlock(from: from, to: to) }
            }
            Text(Schedule.time(start, suffix: false))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.tertiaryText)
                .frame(width: 34, alignment: .leading)
            if step.isBreak {
                BreakKindMenu(kind: step.breakKind, pick: { setBreak(i, $0) }, makeWork: { makeWork(i) })
                Spacer(minLength: 0)
            } else {
                TextField("Name", text: Binding(
                    get: { ui.blockDraft?.steps.flatMap { $0.indices.contains(i) ? $0[i].name : nil } ?? "" },
                    set: { v in if ui.blockDraft?.steps?.indices.contains(i) == true { ui.blockDraft?.steps?[i].name = v } }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.control))
            }
            Button("−") { resizeStep(i, by: -1) }
                .buttonStyle(PillButtonStyle(square: true))
                .help("1 min shorter")
            Text(TimeFormatter.compact(step.seconds))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .frame(minWidth: 40)
            Button("+") { resizeStep(i, by: 1) }
                .buttonStyle(PillButtonStyle(square: true))
                .help("1 min longer")
            BlockRowMenu(canMoveUp: i > 0, canMoveDown: i < steps.count - 1, isBreak: step.isBreak) { edit in
                if edit == .delete { removeStep(i) } else { editSteps { $0.apply(edit, at: i) } }
            }
        }
        .frame(height: 22)
        .dragLift(i, rowDrag)
    }

    private func setBreak(_ i: Int, _ kind: BreakKind?) {
        guard var steps = ui.blockDraft?.steps, steps.indices.contains(i) else { return }
        steps[i] = .rest(kind, seconds: steps[i].seconds)
        ui.blockDraft?.steps = steps
    }

    private func makeWork(_ i: Int) {
        guard var steps = ui.blockDraft?.steps, steps.indices.contains(i) else { return }
        steps[i] = TimeBlock(name: "Block \(i + 1)", seconds: steps[i].seconds)
        ui.blockDraft?.steps = steps
    }

    /// A time block's length changes; the session grows or shrinks with it.
    private func resizeStep(_ i: Int, by minutes: Int) {
        guard var steps = ui.blockDraft?.steps, steps.indices.contains(i) else { return }
        let next = max(60, steps[i].seconds + TimeInterval(minutes * 60))
        let change = next - steps[i].seconds
        steps[i].seconds = next
        ui.blockDraft?.steps = steps
        ui.blockDraft?.duration += change
        reframe()
    }

    /// A new length for the whole session; the last time block takes up the difference.
    private func setLength(_ seconds: TimeInterval) {
        guard var d = ui.blockDraft else { return }
        if var st = d.steps, !st.isEmpty {
            let others = st.dropLast().reduce(0) { $0 + $1.seconds }
            st[st.count - 1].seconds = max(60, seconds - others)
            d.steps = st
            d.duration = others + st[st.count - 1].seconds
        } else {
            d.duration = seconds
        }
        ui.blockDraft = d
    }

    /// A one-off for today that has already ended.
    private func passedToday(_ draft: BlockDraft) -> Bool {
        guard draft.days == nil, draft.date == schedule.dayKey else { return false }
        let cal = Calendar.current
        let nowMinute = cal.component(.hour, from: schedule.now) * 60 + cal.component(.minute, from: schedule.now)
        return draft.startMinute + Int(draft.duration / 60) <= nowMinute + 1
    }

    private func reframe() {
        if var d = ui.blockDraft { BlockTimeline.frame(&d); ui.blockDraft = d }
    }

    /// "+ Add a break": between every block, or one at the end.
    private func addBreakMenu(_ draft: BlockDraft) -> some View {
        AddBreakMenu(add: { kind in
            withAnimation(Theme.quick) { editSteps(draft) { $0.addBreaksKeepingLength(kind) } }
        }, atEnd: { addBreak($0, draft) })
    }

    /// Changes the planner's time blocks; the session's length follows.
    private func editSteps(_ draft: BlockDraft? = nil, _ body: (inout [TimeBlock]) -> Void) {
        guard let d = draft ?? ui.blockDraft else { return }
        var steps = d.steps ?? [TimeBlock(name: d.name.isEmpty ? "Part 1" : d.name, seconds: d.duration)]
        body(&steps)
        guard !steps.isEmpty else { return }
        ui.blockDraft?.steps = steps.count < 2 ? nil : steps
        ui.blockDraft?.duration = steps.reduce(0) { $0 + $1.seconds }
        reframe()
    }

    private func addBreak(_ kind: BreakKind?, _ draft: BlockDraft) {
        var steps = draft.steps ?? [TimeBlock(name: draft.name.isEmpty ? "Part 1" : draft.name, seconds: draft.duration)]
        steps.addBreaksKeepingLength(kind, atEnd: true)
        ui.blockDraft?.steps = steps
        ui.blockDraft?.duration = steps.reduce(0) { $0 + $1.seconds }
        reframe()
    }

    private func addStep(_ draft: BlockDraft) {
        var steps = draft.steps ?? [TimeBlock(name: draft.name.isEmpty ? "Part 1" : draft.name, seconds: draft.duration)]
        steps.append(TimeBlock(name: "Block \(steps.count + 1)", seconds: 900))
        ui.blockDraft?.steps = steps
        ui.blockDraft?.duration = draft.duration + 900
        reframe()
    }

    /// "Split evenly 2 3 4 +": past 4, the + becomes a − n + counter, up to
    /// 12 blocks and never shorter than 5 minutes each.
    @ViewBuilder
    private func splitEvenlyRow(_ draft: BlockDraft) -> some View {
        let count = draft.steps?.count ?? 0
        let most = Self.mostBlocks(draft.duration)
        // A number lights up only when the blocks really are even.
        let lengths = (draft.steps ?? []).map(\.seconds)
        let even = (lengths.max() ?? 0) - (lengths.min() ?? 0) <= 60
        HStack(spacing: 4) {
            Text("Split evenly").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
            ForEach([2, 3, 4], id: \.self) { n in
                Button("\(n)") { splitEvenly(n, draft) }
                    .buttonStyle(PillButtonStyle(selected: count == n && even, square: true))
                    .disabled(n > most)
                    .help("Split into \(n) equal parts")
            }
            if count > 4 {
                HStack(spacing: 0) {
                    Button { splitEvenly(count - 1, draft) } label: {
                        Image(systemName: "minus").font(.system(size: 9, weight: .bold)).frame(width: 22, height: 24).contentShape(Rectangle())
                    }
                    .help("One block fewer")
                    Text("\(count)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(minWidth: 16)
                    Button { splitEvenly(count + 1, draft) } label: {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold)).frame(width: 22, height: 24).contentShape(Rectangle())
                    }
                    .disabled(count >= most)
                    .help(count >= most ? "Blocks stay at least 5 minutes" : "One block more")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.white)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.accent))
            } else {
                Button { splitEvenly(max(5, count + 1), draft) } label: {
                    Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(PillButtonStyle(square: true))
                .disabled(most < 5)
                .help(most < 5 ? "Make the session longer to split it further" : "More blocks: 5 and up")
            }
            if count >= most && count > 0 {
                Text("max").font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText)
            }
        }
    }

    static func mostBlocks(_ duration: TimeInterval) -> Int {
        min(12, max(1, Int(duration / 300)))
    }

    /// Splits evenly into whole minutes; the last block takes what's left.
    /// Names you've already given the first blocks are kept.
    private func splitEvenly(_ n: Int, _ draft: BlockDraft) {
        let n = max(2, min(n, Self.mostBlocks(draft.duration)))
        guard n >= 2 else { return }
        let each = max(60, (draft.duration / Double(n) / 60).rounded(.down) * 60)
        let base = draft.name.isEmpty ? "Part" : draft.name
        let old = draft.steps ?? []
        let generated = { (i: Int, name: String) in name == "\(base) \(i + 1)" || name == "Block \(i + 1)" }
        ui.blockDraft?.steps = (0..<n).map { i in
            let keep = old.indices.contains(i) && !generated(i, old[i].name) ? old[i].name : "\(base) \(i + 1)"
            return TimeBlock(name: keep, seconds: i == n - 1 ? draft.duration - each * Double(n - 1) : each)
        }
    }

    /// Removing a time block takes its time with it.
    private func removeStep(_ i: Int) {
        guard var steps = ui.blockDraft?.steps, steps.indices.contains(i) else { return }
        let gone = steps.remove(at: i)
        ui.blockDraft?.duration = max(300, (ui.blockDraft?.duration ?? 0) - gone.seconds)
        ui.blockDraft?.steps = steps.count < 2 ? nil : steps
        reframe()
    }

    private func onceTitle(_ draft: BlockDraft, _ key: String) -> String {
        guard draft.days == nil else { return "Today" }
        if draft.date == key { return "Today" }
        if let t = Calendar.current.date(byAdding: .day, value: 1, to: schedule.now), draft.date == Schedule.dayKey(t) { return "Tomorrow" }
        return "Once"
    }

    private func nudgeButton(_ title: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(PillButtonStyle(square: true))
            .help(help)
            .accessibilityLabel(help)
    }

    private func stepTitle(_ d: Int) -> String { d > 0 ? "+\(d)" : "−\(-d)" }

    private func hint(twoWay: Bool, block: ScheduledBlock?) -> String {
        guard twoWay, let block else { return "Drag the session to move it, either end to resize it. Drag empty space or scroll to see more of the day; click a time to type it." }
        let all = allLabel(block)
        return "Save this change for today only, or for " + all.prefix(1).lowercased() + all.dropFirst() + "."
    }

    private func lengthChip(_ l: TimeInterval, _ draft: BlockDraft) -> some View {
        Button(TimeFormatter.compact(l)) {
            setLength(l)
            reframe()
        }
            .buttonStyle(PillButtonStyle(selected: draft.duration == l))
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 5) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 50, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
    }

    private func allLabel(_ block: ScheduledBlock) -> String {
        switch schedule.describeDays(block) {
        case "Every day": return "Every day"
        case "Weekdays": return "All weekdays"
        case "Weekends": return "All weekends"
        case let d: return "Every " + d.replacingOccurrences(of: ", ", with: "/")
        }
    }

    private func save(todayOnly: Bool) {
        guard var draft = ui.blockDraft else { return }
        if !splitText.trimmingCharacters(in: .whitespaces).isEmpty { applySplit(&draft) }
        let id = schedule.save(draft, todayOnly: todayOnly)
        close()
        if let id { ui.confirmation = .init(blockID: id, updated: draft.id != nil, until: Date().addingTimeInterval(15)) }
    }

    /// "outline 30m, write 1h": the session's time blocks. Unused time becomes a last block.
    private func applySplit(_ draft: inout BlockDraft) {
        var steps = SessionParser.steps(from: splitText)
        guard !steps.isEmpty else { return }
        let total = steps.reduce(0) { $0 + $1.seconds }
        if total < draft.duration - 59 {
            steps.append(TimeBlock(name: draft.name.isEmpty ? "More time" : draft.name, seconds: draft.duration - total))
        } else if total > draft.duration {
            draft.duration = total
        }
        draft.steps = steps.count > 1 ? steps : nil
        splitText = ""
    }

    private func close() {
        ui.blockDraft = nil
        actions.releaseFocus()
    }

    /// Runs what's in the planner right away: its blocks as a session, or one timer.
    private func startNow(_ draft: BlockDraft) {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        if let steps = draft.steps, steps.count > 1 {
            _ = store.startSession(name: name.isEmpty ? nil : name, steps: steps)
        } else {
            _ = store.create(seconds: draft.duration, name: name.isEmpty ? nil : name)
        }
        close()
    }
}

/// Eight hours around the block. Drag it to move; drag its right edge to resize.
/// Other blocks today show as grey shapes so you can see the gaps.
struct BlockTimeline: View {
    /// Zooms the timeline to about twice the session (2 to 8 hours), so the
    /// session and its time blocks are big enough to grab. Keeps the current view
    /// while the session still fits it comfortably, so it never jumps mid-edit.
    static func frame(_ d: inout BlockDraft, force: Bool = false) {
        let length = max(5, Int(d.duration / 60))
        let span = max(120, min(480, Int((Double(length * 2) / 60).rounded(.up)) * 60))
        let margin = min(15, max(0, (span - length) / 4))
        let fits = d.startMinute >= d.windowStart + margin && d.startMinute + length <= d.windowStart + d.windowSpan - margin
        let sizeOK = d.windowSpan >= length + 2 * margin && d.windowSpan <= max(span * 2, 240)
        guard force || !fits || !sizeOK else { return }
        d.windowSpan = span
        let ideal = d.startMinute - (span - length) / 2
        d.windowStart = max(0, min(1_440 - span, ideal / 15 * 15))
    }

    @ObservedObject var ui: WidgetUIState
    @ObservedObject var schedule: ScheduleStore
    @StateObject private var dragState = TimelineDragState()
    @State private var hoverSegment: Int?
    /// Where the view started when you began dragging empty space.
    @State private var panOrigin: Int?

    enum Handle: Equatable { case move, start, end, divider(Int) }

    /// The draft as it was when the drag began. Every change is worked out from
    /// here and the pointer's total travel, so the block never jitters.
    private var origin: BlockDraft? { dragState.origin }

    private let width: CGFloat = 320
    private let height: CGFloat = 54
    private let barHeight: CGFloat = 30

    var body: some View {
        if let draft = ui.blockDraft {
            let w0 = draft.windowStart
            let span = max(60, draft.windowSpan)
            let x: (Int) -> CGFloat = { CGFloat($0 - w0) / CGFloat(span) * width }
            let others = schedule.today().filter { $0.block.id != draft.id }
            let cal = Calendar.current
            let nowMinute = cal.component(.hour, from: schedule.now) * 60 + cal.component(.minute, from: schedule.now)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.control)
                    .contentShape(Rectangle())
                    .gesture(pan(draft))
                ForEach(Array(stride(from: (w0 + 29) / 30 * 30, through: w0 + span, by: span <= 180 ? 30 : 60)), id: \.self) { m in
                    Rectangle().fill(Theme.hairline).frame(width: 1, height: height).offset(x: x(m))
                        .allowsHitTesting(false)
                    Text(Schedule.time(m).replacingOccurrences(of: ":00", with: "").replacingOccurrences(of: " ", with: ""))
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.tertiaryText)
                        .offset(x: x(m) + 3, y: 3)
                        .allowsHitTesting(false)
                }
                ForEach(others) { o in
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Theme.controlHover)
                        .frame(width: max(4, CGFloat(o.occurrence.duration / 60) / CGFloat(span) * width), height: barHeight - 6)
                        .offset(x: x(o.occurrence.startMinute), y: 19)
                        .allowsHitTesting(false)
                }
                if nowMinute >= w0 && nowMinute <= w0 + span {
                    Rectangle().fill(Theme.accent.opacity(0.7)).frame(width: 1.5, height: height).offset(x: x(nowMinute))
                        .allowsHitTesting(false)
                }
                // Where it was before this drag, as a faint outline.
                if let o = origin {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .frame(width: max(26, CGFloat(o.duration / 60) / CGFloat(span) * width), height: barHeight)
                        .offset(x: x(o.startMinute), y: 18)
                        .allowsHitTesting(false)
                }
                block(draft, x: x(draft.startMinute))
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .coordinateSpace(name: "timeline")
            .noWindowDrag("timeline", ui)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Time")
            .accessibilityValue(Schedule.range(startMinute: draft.startMinute, duration: draft.duration))
            .accessibilityAdjustableAction { direction in
                ui.nudge(direction == .increment ? 1 : -1, length: false)
            }
        }
    }

    private func block(_ draft: BlockDraft, x: CGFloat) -> some View {
        let perMinute = width / CGFloat(max(60, draft.windowSpan))
        let w = max(26, CGFloat(draft.duration / 60) * perMinute)
        let steps = draft.steps ?? [TimeBlock(name: draft.name.isEmpty ? "Work session" : draft.name, seconds: draft.duration)]
        let total = max(1, steps.reduce(0) { $0 + $1.seconds })
        let dragging = origin != nil
        return ZStack(alignment: .topLeading) {
            // The session, one section per time block. Drag the middle to move it.
            HStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { item in
                    let sw = w * CGFloat(item.element.seconds / total)
                    ZStack(alignment: .trailing) {
                        Rectangle().fill(item.element.isBreak
                                         ? (item.element.breakKind?.tint ?? Theme.secondaryText)
                                         : Theme.accent.opacity(item.offset % 2 == 0 ? 1 : 0.8))
                        Text(item.element.name)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.leading, 8)
                            .padding(.trailing, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // Hover a section: + adds a time block right after it.
                        if hoverSegment == item.offset && !dragging && sw >= 34 {
                            Button { addBlock(after: item.offset) } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 8.5, weight: .heavy))
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 16, height: 16)
                                    .background(Circle().fill(Color.white))
                                    .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, 9)
                            .help("Add a time block after “\(item.element.name)”")
                            .accessibilityLabel("Add a time block after \(item.element.name)")
                        }
                    }
                    .frame(width: sw, height: barHeight)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hoverSegment = item.offset } else if hoverSegment == item.offset { hoverSegment = nil }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(dragging ? 0.35 : 0.2), radius: dragging ? 6 : 2, y: dragging ? 3 : 1)
            .offset(y: dragging ? -1 : 0)
            .pointer(dragging ? .closedHand : .openHand)
            .gesture(drag(.move))

            // Between two time blocks: drag to move time from one to the other.
            ForEach(0..<max(0, steps.count - 1), id: \.self) { i in
                let edge = w * CGFloat(steps.prefix(i + 1).reduce(0) { $0 + $1.seconds } / total)
                Capsule()
                    .fill(Color.white.opacity(0.95))
                    .frame(width: 2, height: 18)
                    .frame(width: 10, height: barHeight)
                    .contentShape(Rectangle())
                    .pointer(.resizeLeftRight)
                    .highPriorityGesture(drag(.divider(i)))
                    .offset(x: edge - 5)
                    .help("Drag to move time between “\(steps[i].name)” and “\(steps[i + 1].name)”")
            }

            // Both ends: drag to start earlier or later, or to end earlier or later.
            grip.highPriorityGesture(drag(.start))
                .help("Drag to change when it starts")
            grip.highPriorityGesture(drag(.end))
                .offset(x: w - 10)
                .help("Drag to change when it ends")
        }
        .frame(width: w, height: barHeight, alignment: .topLeading)
        .offset(x: x, y: 18)
    }

    private var grip: some View {
        HStack(spacing: 1.5) {
            Capsule().fill(Color.white.opacity(0.9)).frame(width: 1.5, height: 12)
            Capsule().fill(Color.white.opacity(0.9)).frame(width: 1.5, height: 12)
        }
        .frame(width: 10, height: barHeight)
        .contentShape(Rectangle())
        .pointer(.resizeLeftRight)
    }

    /// While you drag, the session follows the pointer minute by minute with
    /// no snapping; letting go settles it onto the nearest step. Near either
    /// side the day scrolls by itself, so a session can cross the whole day.
    private func drag(_ handle: Handle) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("timeline"))
            .onChanged { g in
                guard let current = ui.blockDraft else { return }
                if dragState.origin == nil {
                    dragState.begin(current, handle: handle) { tickScroll() }
                }
                dragState.translation = g.translation.width
                let zone: CGFloat = 30
                let x = g.location.x
                dragState.edgeSpeed = x < zone ? -Double(min(1, (zone - x) / zone))
                    : x > width - zone ? Double(min(1, (x - (width - zone)) / zone)) : 0
                follow()
            }
            .onEnded { _ in settle() }
    }

    /// The pointer's total travel in minutes, including any scrolling.
    private func travel(_ o: BlockDraft) -> Double {
        Double(dragState.translation / width) * Double(max(60, o.windowSpan)) + dragState.scrolled
    }

    private func follow() {
        guard let o = dragState.origin, let h = dragState.handle else { return }
        var d = Self.apply(h, to: o, minutes: travel(o), step: 1)
        d.windowStart = ui.blockDraft?.windowStart ?? o.windowStart
        ui.blockDraft = d
    }

    private func settle() {
        guard let o = dragState.origin, let h = dragState.handle else { dragState.end(); return }
        let step = NSEvent.modifierFlags.contains(.option) ? 1 : ui.nudgeStep
        var d = Self.apply(h, to: o, minutes: travel(o), step: step)
        d.windowStart = ui.blockDraft?.windowStart ?? o.windowStart
        dragState.end()
        BlockTimeline.frame(&d)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { ui.blockDraft = d }
    }

    /// 30 times a second while dragging: if the pointer is near a side,
    /// slide the day under it (up to an hour a second).
    private func tickScroll() {
        guard dragState.edgeSpeed != 0, var d = ui.blockDraft else { return }
        dragState.carry += dragState.edgeSpeed * 2
        let whole = Int(dragState.carry.rounded(.towardZero))
        guard whole != 0 else { return }
        dragState.carry -= Double(whole)
        let span = max(60, d.windowSpan)
        let newStart = max(0, min(1_440 - span, d.windowStart + whole))
        let moved = newStart - d.windowStart
        guard moved != 0 else { return }
        d.windowStart = newStart
        ui.blockDraft = d
        dragState.scrolled += Double(moved)
        follow()
    }

    /// Dragging empty space slides the day left or right.
    private func pan(_ draft: BlockDraft) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("timeline"))
            .onChanged { g in
                guard var d = ui.blockDraft else { return }
                if panOrigin == nil { panOrigin = d.windowStart }
                let span = max(60, d.windowSpan)
                let minutes = Int((Double(g.translation.width / width) * Double(span)).rounded())
                d.windowStart = max(0, min(1_440 - span, (panOrigin ?? d.windowStart) - minutes))
                ui.blockDraft = d
            }
            .onEnded { _ in panOrigin = nil }
    }

    /// The draft after dragging `handle` by `minutes`, snapped to `step`.
    private static func apply(_ handle: Handle, to o: BlockDraft, minutes: Double, step: Int) -> BlockDraft {
        let snap: (Int) -> Int = { v in step <= 1 ? v : Int((Double(v) / Double(step)).rounded()) * step }
        let move = Int(minutes.rounded())
        let length = Int(o.duration / 60)
        let end = o.startMinute + length
        var d = o
        switch handle {
        case .move:
            d.startMinute = max(0, min(1_435, snap(o.startMinute + move)))
        case .start:
            // The end stays put; the first time block gives or takes the minutes.
            var latest = end - 5
            if let first = o.steps?.first { latest = o.startMinute + Int(first.seconds / 60) - 1 }
            let start = max(0, min(latest, snap(o.startMinute + move)))
            d.startMinute = start
            d.duration = TimeInterval((end - start) * 60)
            if var st = o.steps, !st.isEmpty {
                st[0].seconds += TimeInterval((o.startMinute - start) * 60)
                d.steps = st
            }
        case .end:
            var shortest = 5
            if let st = o.steps, let last = st.last { shortest = length - Int(last.seconds / 60) + 1 }
            let newEnd = snap(end + move)
            let newLength = max(shortest, min(16 * 60, newEnd - o.startMinute))
            d.duration = TimeInterval(newLength * 60)
            if var st = o.steps, !st.isEmpty {
                st[st.count - 1].seconds += TimeInterval((newLength - length) * 60)
                d.steps = st
            }
        case let .divider(i):
            guard var st = o.steps, st.indices.contains(i + 1) else { return o }
            let a = Int(st[i].seconds / 60), b = Int(st[i + 1].seconds / 60)
            let boundary = o.startMinute + Int(st.prefix(i + 1).reduce(0) { $0 + $1.seconds } / 60)
            let delta = max(1 - a, min(b - 1, snap(boundary + move) - boundary))
            st[i].seconds = TimeInterval((a + delta) * 60)
            st[i + 1].seconds = TimeInterval((b - delta) * 60)
            d.steps = st
        }
        return d
    }

    /// A new 15-minute time block right after `index`; the session grows to fit.
    private func addBlock(after index: Int) {
        guard var d = ui.blockDraft else { return }
        var st = d.steps ?? [TimeBlock(name: d.name.isEmpty ? "Part 1" : d.name, seconds: d.duration)]
        st.insert(TimeBlock(name: "Block \(st.count + 1)", seconds: 900), at: min(st.count, index + 1))
        d.steps = st
        d.duration += 900
        BlockTimeline.frame(&d)
        ui.blockDraft = d
    }
}

/// The mic at the right of the "Name it" box.
private struct NameMic: View {
    @ObservedObject var voice: VoiceController
    let size: CGFloat
    let start: () -> Void

    private var failed: String? {
        if case let .failed(message) = voice.phase { return message }
        return nil
    }

    var body: some View {
        let on = voice.phase == .listening || voice.phase == .requesting
        Button(action: start) {
            Image(systemName: failed != nil ? "mic.slash" : (on ? "waveform" : "mic"))
                .font(.system(size: size - 1, weight: .semibold))
                .foregroundStyle(on ? Color.white : Theme.secondaryText)
                .frame(width: size + 6, height: size + 6)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? Theme.accent : Color.clear))
                .scaleEffect(on ? 1 + CGFloat(voice.level) * 0.15 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer(.pointingHand)
        .help(failed ?? (on ? "Stop listening" : "Say it"))
        .accessibilityLabel(on ? "Stop listening" : "Dictate the task name")
    }
}

/// What a drag on the planner timeline needs between pointer events: where
/// it started, how far the day has scrolled under it, and the scroll timer.
@MainActor
final class TimelineDragState: ObservableObject {
    @Published var origin: BlockDraft?
    var handle: BlockTimeline.Handle?
    var translation: CGFloat = 0
    var scrolled: Double = 0
    var edgeSpeed: Double = 0
    var carry: Double = 0
    private var timer: Timer?

    func begin(_ draft: BlockDraft, handle: BlockTimeline.Handle, tick: @escaping () -> Void) {
        origin = draft
        self.handle = handle
        translation = 0
        scrolled = 0
        edgeSpeed = 0
        carry = 0
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor in tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func end() {
        timer?.invalidate()
        timer = nil
        origin = nil
        handle = nil
        edgeSpeed = 0
    }
}

/// Marks a view as a place where pressing shouldn't drag the widget.
private struct NoWindowDrag: ViewModifier {
    let key: String
    let ui: WidgetUIState

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear { ui.noDragZones[key] = g.frame(in: .global) }
                        .onChange(of: g.frame(in: .global)) { ui.noDragZones[key] = $0 }
                }
            )
            .onDisappear { ui.noDragZones[key] = nil }
    }
}

extension View {
    func noWindowDrag(_ key: String, _ ui: WidgetUIState) -> some View {
        modifier(NoWindowDrag(key: key, ui: ui))
    }

    /// Shows this pointer while hovering: a hand to move, ⟷ to resize.
    func pointer(_ cursor: NSCursor) -> some View {
        onHover { inside in
            if inside { cursor.push() } else { NSCursor.pop() }
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    var prominent = false
    var selected = false
    var square = false
    var destructive = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let filled = prominent || selected
        configuration.label
            .font(.system(size: 11.5, weight: prominent ? .semibold : .medium).monospacedDigit())
            .foregroundStyle(filled ? Color.white : destructive ? Color.red : (hovering ? Theme.primaryText : Theme.secondaryText))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, square ? 0 : 9)
            .frame(minWidth: square ? 24 : nil)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(filled ? Theme.accent : destructive ? Color.clear : (configuration.isPressed || hovering ? Theme.controlHover : Theme.control))
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A part of the editor's 1 min · 5 min · 10 min step switch.
struct StepTabStyle: ButtonStyle {
    let selected: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: selected ? .semibold : .medium).monospacedDigit())
            .foregroundStyle(selected || hovering ? Theme.primaryText : Theme.secondaryText)
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? Theme.surface : Color.clear)
                    .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 1, y: 0.5)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Type a time into the dial: "30", "45m", "1:30".
private struct DialTypeField: View {
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var store: TimerStore
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(TimeFormatter.compact(ui.dialValue), text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(Theme.digits(30))
            .foregroundStyle(Theme.primaryText)
            .frame(width: 112)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1))
            .focused($focused)
            .onSubmit {
                if let d = DurationParser.parse(text) { ui.setDial(d.seconds, store: store) }
                ui.dialTyping = false
            }
            .onExitCommand { ui.dialTyping = false }
            .onAppear { DispatchQueue.main.async { focused = true } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if note.object is FloatingPanel { focused = true }
            }
            .onChange(of: focused) { f in if !f { ui.dialTyping = false } }
            .accessibilityLabel("Type a time")
    }
}

/// Inside a running Pomodoro: which kinds of break it takes turns between.
/// Changing them re-chooses the break coming up; one already under way stays.
struct PomodoroBreakKinds: View {
    @ObservedObject var settings: AppSettings
    let scale: CGFloat
    let changed: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text("Breaks")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiaryText)
                .padding(.trailing, 2)
            ForEach(BreakKind.allCases) { kind in
                let on = settings.breakShortKinds.contains(kind)
                Button {
                    settings.toggleShortKind(kind)
                    changed()
                } label: {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(on ? Color.white : Theme.secondaryText)
                        .frame(width: 24, height: 20)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? kind.tint : Theme.control))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(on ? "\(kind.title) breaks are on. Click to turn off." : "Add \(kind.title.lowercased()) breaks")
                .accessibilityLabel("\(kind.title) breaks")
                .accessibilityValue(on ? "On" : "Off")
            }
        }
        .padding(.horizontal, 13 * scale)
        .padding(.bottom, 4)
        .guideAnchor("widget.pomodoroBreaks")
    }
}
