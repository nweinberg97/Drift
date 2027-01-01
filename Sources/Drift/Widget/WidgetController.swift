import AppKit
import DriftCore
import Combine
import SwiftUI

/// Owns the floating widget panel: where it lives, how it appears and hides,
/// and how it survives display changes.
@MainActor
final class WidgetController: NSObject, NSWindowDelegate {
    private let panel = FloatingPanel()
    private let store: TimerStore
    private let settings: AppSettings
    private let schedule: ScheduleStore
    let ui = WidgetUIState()
    private var hosting: PanelHostingView<WidgetView>?
    private var cancellables = Set<AnyCancellable>()
    private var contentSize: CGSize = .zero
    private var isAnimatingVisibility = false

    var openComposer: () -> Void = {}
    var openVoice: () -> Void = {}
    var openHelp: () -> Void = {}
    var acknowledge: () -> Void = {}
    private var hideWork: DispatchWorkItem?

    private static let placementKey = "widgetPlacement"
    private static let inset: CGFloat = 14

    init(store: TimerStore, settings: AppSettings, schedule: ScheduleStore) {
        self.store = store
        self.settings = settings
        self.schedule = schedule
        super.init()

        panel.delegate = self
        panel.setAccessibilityTitle(AppInfo.name)
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        panel.wantsKeyboard = { [weak self] in
            guard let ui = self?.ui else { return false }
            return ui.typingID != nil || ui.renamingID != nil || ui.editingSession != nil || ui.blockDraft != nil
                || ui.savedDraft != nil
        }
        panel.onDragEnded = { [weak self] in self?.savePlacement() }

        // The moment the widget opens something to type into (the planner, a
        // session's blocks, a rename), give it the keyboard. Waiting for the
        // next click left fields dead right after launch, when macOS doesn't
        // make the widget key by itself.
        let opened: [AnyPublisher<Bool, Never>] = [
            ui.$typingID.map { (id: UUID?) -> Bool in id != nil }.eraseToAnyPublisher(),
            ui.$renamingID.map { (id: UUID?) -> Bool in id != nil }.eraseToAnyPublisher(),
            ui.$editingSession.map { (id: UUID?) -> Bool in id != nil }.eraseToAnyPublisher(),
            ui.$blockDraft.map { (draft: BlockDraft?) -> Bool in draft != nil }.eraseToAnyPublisher(),
            ui.$savedDraft.map { (draft: WidgetUIState.SavedDraft?) -> Bool in draft != nil }.eraseToAnyPublisher(),
        ]
        for publisher in opened {
            publisher
                .removeDuplicates()
                .filter { (isOpen: Bool) -> Bool in isOpen }
                .receive(on: RunLoop.main)
                .sink { [weak self] (_: Bool) in
                    guard let self, self.panel.isVisible, !self.panel.isKeyWindow else { return }
                    self.panel.takeKeyboard()
                }
                .store(in: &cancellables)
        }

        let actions = WidgetActions(
            openComposer: { [weak self] in
                self?.ui.blockDraft = nil
                self?.ui.savedDraft = nil
                self?.ui.idleDial = false
                self?.openComposer()
            },
            openVoice: { [weak self] in self?.openVoice() },
            acknowledge: { [weak self] in self?.acknowledge() },
            hide: { [weak self] in self?.hide() },
            resize: { [weak self] size in self?.resize(to: size) },
            focusPanel: { [weak self] in self?.focus() },
            releaseFocus: { [weak self] in self?.releaseFocus() },
            openHelp: { [weak self] in self?.openHelp() }
        )
        let view = WidgetView(store: store, settings: settings, ui: ui, schedule: schedule, actions: actions)
        let hosting = PanelHostingView(rootView: view)
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.hosting = hosting
        // Shown where nothing else has a tip: the widget moves, and how to hide it.
        hosting.toolTip = "Drag to move the widget anywhere. ⌥T hides and shows it."

        restorePlacement()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.screensChanged() }
            .store(in: &cancellables)

        // After sleep, lid open, login or a fast user switch, displays come
        // back in stages. Check the widget is really on screen once they've
        // settled, and again a little later.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.publisher(for: name)
                .sink { [weak self] _ in self?.reassertSoon() }
                .store(in: &cancellables)
        }
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.reassert() }
            .store(in: &cancellables)
        // Launched at login: the displays may not be ready yet.
        reassertSoon()

        // A card saved in the block editor: keep it on screen for a moment, then let it go.
        ui.$confirmation
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] showing in if showing { self?.scheduleConfirmationCheck() } }
            .store(in: &cancellables)

        // Starting something else puts away an open planner or dial.
        store.$timers
            .map(\.count)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.ui.blockDraft = nil
                self?.ui.idleDial = false
            }
            .store(in: &cancellables)

        // Collapse back to one line once nothing needs the extra room.
        store.$timers
            .map(\.isEmpty)
            .removeDuplicates()
            .sink { [weak self] empty in
                guard let self else { return }
                if empty && self.schedule.blocks.isEmpty { self.ui.expanded = false }
            }
            .store(in: &cancellables)

        // Dragging on the dial turns it; it mustn't move the widget.
        // The widget can always be dragged out of the way, except from parts
        // with a drag of their own (the planner's timeline, the dial, text boxes).
        panel.draggable = true
        panel.canStartDrag = { [weak self] location in
            guard let self, let height = self.panel.contentView?.bounds.height else { return true }
            let point = CGPoint(x: location.x, y: height - location.y)
            return !self.ui.noDragZones.values.contains { $0.contains(point) }
        }

        // Touching the widget stops the shake and the chime; the card stays until Done.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, event.window === self.panel, self.ui.alerting || self.ui.shaking else { return event }
            self.acknowledge()
            return event
        }

        // Scrolling over the open dial turns it too.
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if self.ui.savedDraft != nil { return event }
            if self.ui.blockDraft != nil {
                self.scrollPlanner(event)
                return nil
            }
            guard self.ui.dialID != nil || self.ui.idleDial else { return event }
            self.scrollDial(event)
            return nil
        }
    }

    private var scrollMonitor: Any?
    private var mouseMonitor: Any?
    private var scrollAccumulated: CGFloat = 0
    private var shakeTimer: Timer?
    private var confirmationCheck: DispatchWorkItem?

    // MARK: - Shake

    /// Time's up: the card nudges itself a few points every four seconds and
    /// its border glows, for up to a minute (see TimesUpCard). The window
    /// itself never moves, so Done stays under the pointer. Any touch stops it.
    func startShake() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        ui.shaking = true
        shakeTimer?.invalidate()
        let t = Timer(timeInterval: 60, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.stopShake() }
        }
        RunLoop.main.add(t, forMode: .common)
        shakeTimer = t
    }

    func stopShake() {
        ui.shaking = false
        shakeTimer?.invalidate()
        shakeTimer = nil
    }

    // MARK: - Scheduled confirmation

    /// Shows the "Scheduled" card at the top. It goes after 15 seconds,
    /// but stays while the pointer is over the widget.
    func confirm(_ blockID: UUID, updated: Bool) {
        show()
        ui.expanded = false
        ui.confirmation = .init(blockID: blockID, updated: updated, until: Date().addingTimeInterval(15))
        scheduleConfirmationCheck()
    }

    private func scheduleConfirmationCheck() {
        confirmationCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let c = self.ui.confirmation else { return }
            if Date() >= c.until {
                if NSMouseInRect(NSEvent.mouseLocation, self.panel.frame, false) {
                    self.ui.confirmation?.until = Date().addingTimeInterval(3)
                } else {
                    self.ui.confirmation = nil
                    return
                }
            }
            self.scheduleConfirmationCheck()
        }
        confirmationCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Hover the planner and scroll: the start moves by the step; ⇧ (or a
    /// sideways swipe) changes the length.
    private func scrollPlanner(_ event: NSEvent) {
        let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let length = event.modifierFlags.contains(.shift) || sideways
        let delta = sideways ? -event.scrollingDeltaX : event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            scrollAccumulated += delta
            let steps = (scrollAccumulated / 14).rounded(.towardZero)
            guard steps != 0 else { return }
            scrollAccumulated -= steps * 14
            ui.nudge(Int(-steps), length: length)
        } else if delta != 0 {
            ui.nudge(delta > 0 ? -1 : 1, length: length)
        }
    }

    private func scrollDial(_ event: NSEvent) {
        let dy = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            scrollAccumulated += dy
            let steps = (scrollAccumulated / 8).rounded(.towardZero)
            guard steps != 0 else { return }
            scrollAccumulated -= steps * 8
            ui.setDial(ui.dialValue + Double(steps) * 60, store: store)
        } else if dy != 0 {
            ui.setDial(ui.dialValue + (dy > 0 ? 60 : -60), store: store)
        }
    }

    /// Opens a timer's label for editing, right in the widget.
    func beginRename(_ id: UUID) {
        guard let t = store.timer(id) else { return }
        show()
        ui.beginRename(t)
        focus()
    }

    /// Opens the editor: an existing block, or a new one when `id` is nil
    /// (later today, or a routine).
    func editBlock(_ id: UUID?, routine: Bool = false) {
        show()
        ui.editBlock(id, schedule: schedule, routine: routine)
        focus()
    }

    /// A routine said in the launcher without a time: the planner opens with
    /// its name, days and length filled in, and only the time left to pick.
    func planRoutine(_ intent: RoutineIntent) {
        steppedAside = false
        show()
        ui.editBlock(nil, schedule: schedule, routine: true, days: intent.days, name: intent.name, duration: intent.duration)
        focus()
    }

    /// The launcher's "Plan it in the planner": a new plan with what was typed.
    func planNew(name: String, duration: TimeInterval?) {
        steppedAside = false
        show()
        ui.editBlock(nil, schedule: schedule, name: name, duration: duration)
        focus()
    }

    /// Opening Temro: the launcher comes up by itself, and the widget waits
    /// until it closes, so there's only ever one thing on screen.
    func waitForLauncher() {
        steppedAside = true
    }

    /// Deletes a planned session or routine, with Undo in the widget.
    func deleteBlock(_ id: UUID) {
        show()
        ui.delete(id, schedule: schedule)
    }

    /// Opens a saved session in the widget's editor (the menu's Edit…).
    func editSaved(_ name: String) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let session = settings.savedSessions.first(where: { $0.id == key }) else { return }
        show()
        ui.editSaved(session)
        focus()
    }

    /// Deletes a saved session, with Undo in the widget (the menu's Delete).
    func deleteSaved(_ name: String) {
        show()
        ui.deleteSaved(name, settings: settings)
    }

    /// Opens the dial for a timer.
    /// Help's "Show me": the widget opened up, so its controls are on screen.
    func openForGuide() {
        show()
        ui.expanded = true
    }

    /// Help's "Show me" for the dial: needs a running timer.
    func openDialForGuide() -> Bool {
        guard let primary = store.primary, !primary.isFinished else { return false }
        openDial(primary.id)
        return true
    }

    func openDial(_ id: UUID) {
        guard let t = store.timer(id) else { return }
        show()
        ui.openDial(t, now: Date(), room: store.extraLeft(t))
        focus()
    }

    var isVisible: Bool { panel.isVisible && !settings.widgetHidden }

    // MARK: - Visibility

    func show() {
        settings.widgetHidden = false
        hideWork?.cancel()
        hideWork = nil
        ui.hideHint = false
        guard !panel.isVisible || panel.alphaValue < 1 else { return }
        ensureOnScreen()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        animateAlpha(to: 1)
    }

    /// While the launcher is open with nothing running, the widget steps aside
    /// so there's one place to type. When the launcher closes it comes back as
    /// one line ("What are you working on?"), or as the timer you just started.
    /// This doesn't change whether you've hidden the widget (⌥T).
    private(set) var steppedAside = false
    func stepAside(_ away: Bool) {
        if away {
            guard !steppedAside, panel.isVisible, store.timers.isEmpty, ui.blockDraft == nil, ui.savedDraft == nil else { return }
            steppedAside = true
            animateAlpha(to: 0) { [weak self] in
                guard let self, self.steppedAside else { return }
                self.panel.orderOut(nil)
            }
        } else {
            guard steppedAside else { return }
            steppedAside = false
            if store.timers.isEmpty { ui.idleOpen = false }
            guard !settings.widgetHidden else { return }
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            animateAlpha(to: 1)
        }
    }

    /// Hides the widget. With `hint`, it first says where it went and how to
    /// get it back, so it never just disappears.
    func hide(hint: Bool = true) {
        settings.widgetHidden = true
        ui.renamingID = nil
        ui.closeDial(commit: true, store: store)
        guard panel.isVisible else { return }
        hideWork?.cancel()
        let finish = DispatchWorkItem { [weak self] in
            guard let self, self.settings.widgetHidden else { return }
            self.animateAlpha(to: 0) { [weak self] in
                guard let self, self.settings.widgetHidden else { return }
                self.panel.orderOut(nil)
                self.ui.hideHint = false
                self.ui.expanded = false
            }
        }
        hideWork = finish
        if hint {
            ui.expanded = false
            ui.hideHint = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: finish)
        } else {
            ui.expanded = false
            finish.perform()
        }
    }

    func toggle() {
        isVisible ? hide(hint: false) : show()
    }

    /// A timer finished: make sure it's seen. The Time's up card has the controls.
    func presentFinished(_ id: UUID, alerting: Bool, shake: Bool) {
        store.makePrimary(id)
        show()
        ui.renamingID = nil
        ui.closeDial(commit: true, store: store)
        ui.blockDraft = nil
        ui.alerting = alerting
        if shake { startShake() }
    }

    /// Shows the widget expanded — "show my timers".
    func reveal() {
        show()
        if !store.timers.isEmpty { ui.expanded = true }
    }

    private func animateAlpha(to value: CGFloat, completion: (() -> Void)? = nil) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = value
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = value > 0 ? 0.18 : 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = value
        }, completionHandler: {
            Task { @MainActor in completion?() }
        })
    }

    // MARK: - Focus & keys

    func focus() {
        panel.takeKeyboard()
    }

    /// Hands the keyboard back to whatever the user was working in. Ordering a
    /// non-activating panel out and straight back in makes the window server
    /// return key status to the frontmost app's window.
    private func releaseFocus() {
        panel.returnKeyboard()
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        if !settings.widgetHidden, !steppedAside { panel.orderFrontRegardless() }
    }

    private func handleEscape() {
        if ui.typingID != nil {
            ui.typingID = nil
        } else if ui.savedDraft != nil {
            ui.savedDraft = nil
            // The planner it opened over is still there, and still typing.
            if ui.blockDraft != nil { return }
        } else if ui.blockDraft != nil {
            ui.blockDraft = nil
        } else if ui.idleDial {
            ui.idleDial = false
        } else if ui.dialID != nil {
            ui.closeDial(commit: false, store: store)
        } else if ui.renamingID != nil {
            ui.renamingID = nil
        } else if ui.expanded {
            ui.expanded = false
        } else {
            hide()
            return
        }
        releaseFocus()
    }

    /// Keyboard control when the widget has focus:
    /// space pause/resume · +/− adjust 5 min · return expand · esc collapse/hide
    private func handleKey(_ event: NSEvent) -> Bool {
        // ⌘T is easy to press instead of ⌥T: while the widget has the keyboard,
        // treat it the same and hide the widget.
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "t", !panel.isEditingText {
            toggle()
            return true
        }
        // Typing into a block or session name: Space, + and - are letters there,
        // not pause or ±5 min.
        if ui.typingID != nil || panel.isEditingText || ui.editingSession != nil { return false }
        if ui.dialID != nil || ui.idleDial {
            let step: TimeInterval = event.modifierFlags.contains(.shift) ? 300 : 60
            switch event.keyCode {
            case 126, 124: ui.setDial(ui.dialValue + step, store: store); return true   // ↑ →
            case 125, 123: ui.setDial(ui.dialValue - step, store: store); return true   // ↓ ←
            case 36, 76:
                if ui.idleDial {
                    let value = ui.dialValue
                    ui.idleDial = false
                    store.create(seconds: value)
                } else {
                    ui.closeDial(commit: true, store: store)
                }
                releaseFocus()
                return true
            default: return false
            }
        }
        guard ui.renamingID == nil, ui.blockDraft == nil, ui.savedDraft == nil, let primary = store.primary else { return false }
        switch event.charactersIgnoringModifiers {
        case " ":
            if primary.isFinished { acknowledge(); store.remove(primary.id) }
            else if primary.isWaiting { store.startWaiting(primary.id) }
            else { store.toggle(primary.id) }
            return true
        case "+", "=":
            store.adjust(primary.id, by: 300)
            return true
        case "-", "_":
            store.adjust(primary.id, by: -300)
            return true
        case "\r":
            ui.expanded.toggle()
            return true
        default:
            return false
        }
    }

    // MARK: - Size & position

    /// Keeps the top corner pinned as the content grows or shrinks: the left
    /// one on the left half of the screen, the right one on the right half.
    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let rounded = CGSize(width: ceil(size.width), height: ceil(size.height))
        guard rounded != contentSize else { return }
        contentSize = rounded
        let frame = panel.frame
        let top = frame.maxY
        // On the right half of the screen the right edge stays put, so a
        // widget near the right edge grows to the left instead of creeping.
        let screen = panel.screen ?? NSScreen.screens.first { $0.frame.intersects(frame) }
        let rightSide = screen.map { frame.midX > $0.visibleFrame.midX } ?? false
        let x = rightSide ? frame.maxX - rounded.width : frame.minX
        var newFrame = NSRect(x: x, y: top - rounded.height, width: rounded.width, height: rounded.height)
        newFrame = clamped(newFrame)
        panel.setFrame(newFrame, display: true, animate: false)
    }

    private struct Placement: Codable {
        var screenID: UInt32?
        /// Top-left corner, in global screen coordinates.
        var x: CGFloat
        var top: CGFloat
    }

    private func savePlacement() {
        let frame = panel.frame
        let screen = panel.screen ?? NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }
        let placement = Placement(screenID: screen?.displayID, x: frame.minX, top: frame.maxY)
        if let data = try? JSONEncoder().encode(placement) {
            UserDefaults.standard.set(data, forKey: Self.placementKey)
        }
    }

    private func restorePlacement() {
        let size = panel.frame.size
        // The home spot moved to the top right (Dec 2026): move there once,
        // then wherever you drag it is remembered as before.
        if !UserDefaults.standard.bool(forKey: "widgetMovedTopRight") {
            UserDefaults.standard.set(true, forKey: "widgetMovedTopRight")
            moveToDefaultPosition()
            return
        }
        if let data = UserDefaults.standard.data(forKey: Self.placementKey),
           let placement = try? JSONDecoder().decode(Placement.self, from: data),
           NSScreen.screens.contains(where: { $0.displayID == placement.screenID }) {
            panel.setFrame(clamped(NSRect(x: placement.x, y: placement.top - size.height, width: size.width, height: size.height)), display: false)
        } else {
            moveToDefaultPosition()
        }
    }

    /// Top-right of the main display, just under the menu bar. `remember` is
    /// false when we're only moving it because its own display is missing,
    /// so it goes back there when that display returns.
    func moveToDefaultPosition(remember: Bool = true) {
        guard let screen = NSScreen.screens.first ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        repositioning = true
        panel.setFrameOrigin(NSPoint(x: visible.maxX - Self.inset - max(size.width, 296), y: visible.maxY - Self.inset * 0.7 - size.height))
        repositioning = false
        if remember { savePlacement() }
    }

    /// True while Drift moves the panel itself, so the move isn't saved as
    /// where you want it.
    private var repositioning = false
    private var reassertWork: [DispatchWorkItem] = []

    /// A display came, went or changed size.
    private func screensChanged() {
        reassert()
        reassertSoon()
    }

    private func reassertSoon() {
        reassertWork.forEach { $0.cancel() }
        reassertWork = [1.0, 4.0].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.reassert() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    /// Makes sure a widget that should be showing really is: on a display
    /// that exists (back on its own display if that one has returned), mostly
    /// inside the visible area, fully opaque and in front.
    func reassert() {
        // Not while it's stepped aside for the launcher: that's on purpose.
        guard !settings.widgetHidden, hideWork == nil, !steppedAside else { return }
        guard !NSScreen.screens.isEmpty else { return }
        let size = panel.frame.size
        repositioning = true
        if let data = UserDefaults.standard.data(forKey: Self.placementKey),
           let placement = try? JSONDecoder().decode(Placement.self, from: data),
           let home = NSScreen.screens.first(where: { $0.displayID == placement.screenID }),
           panel.screen?.displayID != home.displayID {
            panel.setFrame(clamped(NSRect(x: placement.x, y: placement.top - size.height, width: size.width, height: size.height)), display: true)
        }
        repositioning = false
        if visibleShare(panel.frame) < 0.6 {
            moveToDefaultPosition(remember: false)
        } else {
            repositioning = true
            panel.setFrame(clamped(panel.frame), display: true)
            repositioning = false
        }
        panel.level = .floating
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    /// How much of `frame` (0…1) is inside some display's visible area.
    private func visibleShare(_ frame: NSRect) -> CGFloat {
        let area = frame.width * frame.height
        guard area > 0 else { return 1 }
        let best = NSScreen.screens.map { s -> CGFloat in
            let i = s.visibleFrame.intersection(frame)
            return i.isNull ? 0 : i.width * i.height
        }.max() ?? 0
        return best / area
    }

    private func ensureOnScreen() {
        if visibleShare(panel.frame) < 0.6 {
            moveToDefaultPosition(remember: false)
        }
    }

    /// Keeps the frame within the visible area of whichever screen holds it.
    private func clamped(_ frame: NSRect) -> NSRect {
        let center = NSPoint(x: frame.minX + 20, y: frame.maxY - 10)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.screens.first(where: { $0.frame.intersects(frame) }) else {
            return frame
        }
        let v = screen.visibleFrame
        var f = frame
        if f.maxX > v.maxX { f.origin.x = v.maxX - f.width }
        if f.minX < v.minX { f.origin.x = v.minX }
        if f.maxY > v.maxY { f.origin.y = v.maxY - f.height }
        if f.minY < v.minY { f.origin.y = v.minY }
        return f
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Clicking away keeps what you changed.
        if ui.dialID != nil { ui.closeDial(commit: true, store: store) }
        if ui.idleDial { ui.idleDial = false }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        // Only remember moves you made, not ones Drift or macOS made for you.
        guard !repositioning, panel.isVisible, NSEvent.pressedMouseButtons != 0 else { return }
        savePlacement()
    }
}

extension NSScreen {
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
