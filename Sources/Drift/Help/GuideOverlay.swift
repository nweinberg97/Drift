import AppKit
import DriftCore
import QuartzCore
import SwiftUI

/// One "Show me" walkthrough: Temro opens the right place, circles the control,
/// demonstrates it (a pointer glides over and clicks, or the keys press
/// themselves) and says what you'll see. Then it's your turn: clicking the
/// circled control moves on.
struct GuideStep: Equatable {
    let instruction: String
    /// An id from help/temro-targets.json, like "widget.adjust".
    let target: String
}

/// Opens the part of Temro a step needs. The app delegate fills these in.
struct GuideReveal {
    var showWidget: () -> Void = {}
    var showWidgetControls: () -> Void = {}
    var openWidget: () -> Void = {}
    var openDial: () -> Bool = { false }
    var openLauncher: () -> Void = {}
    var openPlanner: () -> Void = {}
    var openSettings: () -> Void = {}
    var openBreaks: () -> Void = {}
    var showHelp: () -> Void = {}
    var hideHelp: () -> Void = {}
}

/// Each step is shown first, then tried.
enum GuidePhase: Equatable {
    case watch
    case yourTurn
}

@MainActor
final class GuideController: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var steps: [GuideStep] = []
    @Published private(set) var index = 0
    /// Shown when the control isn't on screen yet (no timer, no break…).
    @Published private(set) var note: String?
    @Published private(set) var keys: String?
    /// What you'll see once it's done (from the target's "shows").
    @Published private(set) var shows: String?
    @Published private(set) var phase: GuidePhase = .watch
    /// The keycaps look pressed for a moment while the keys are demonstrated.
    @Published private(set) var pressing = false

    var targets: [String: HelpTarget] = [:]
    var reveal = GuideReveal()
    var isRunning: Bool { !steps.isEmpty }

    private var ring: NSPanel?
    private var card: NSPanel?
    private var follow: Timer?
    private var clicks: Any?
    private var currentFrame: NSRect?
    private var pointer: NSPanel?
    private let pointerModel = GuidePointerModel()
    /// Bumped whenever a step changes, so a demonstration left over from the
    /// last step does nothing.
    private var demo = 0

    func start(title: String, steps: [GuideStep]) {
        guard !steps.isEmpty else { return }
        stop(returnToHelp: false)
        self.title = title
        self.steps = steps
        index = 0
        reveal.hideHelp()
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            self?.clicked(event)
            return event
        }
        follow = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            // Swift 5.10 (Command Line Tools 15) rejects `self?` inside the
            // Task; unwrap first, like every other timer in the app.
            guard let self else { return }
            Task { @MainActor in self.place() }
        }
        show(0)
    }

    /// For snapshots: the card's state without opening any windows.
    func preview(title: String, steps: [GuideStep], index: Int, note: String? = nil,
                 phase: GuidePhase = .watch, pressing: Bool = false) {
        self.title = title
        self.steps = steps
        self.index = min(max(0, index), max(0, steps.count - 1))
        let target = steps.isEmpty ? nil : targets[steps[self.index].target]
        keys = target?.place == "keys" ? target?.say : nil
        shows = target?.shows
        self.note = note
        self.phase = phase
        self.pressing = pressing
    }

    /// Plays this step's demonstration again.
    func watchAgain() {
        guard isRunning else { return }
        demonstrate(index)
    }

    func next() {
        if index + 1 < steps.count { show(index + 1) } else { stop(returnToHelp: true) }
    }

    func back() {
        if index > 0 { show(index - 1) }
    }

    func stop(returnToHelp: Bool) {
        follow?.invalidate()
        follow = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        ring?.orderOut(nil)
        card?.orderOut(nil)
        pointer?.orderOut(nil)
        demo += 1
        pressing = false
        let wasRunning = isRunning
        steps = []
        currentFrame = nil
        if wasRunning && returnToHelp { reveal.showHelp() }
    }

    // MARK: Steps

    private func show(_ i: Int) {
        index = i
        let step = steps[i]
        let target = targets[step.target]
        keys = target?.place == "keys" ? target?.say : nil
        shows = target?.shows
        note = nil
        demo += 1
        phase = .watch
        pressing = false
        pointer?.orderOut(nil)
        open(target?.place ?? "")
        // Give the opened window a moment to lay out before measuring.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isRunning, self.index == i else { return }
            if target?.place == "settings" { GuideAnchors.shared.reveal(step.target) }
            self.place()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.isRunning, self.index == i else { return }
            self.demonstrate(i)
        }
        place()
    }

    // MARK: Demonstration

    /// Shows the step being done: the keys press, or a pointer glides to the
    /// circled control and clicks. Nothing is really clicked. Then it's your turn.
    private func demonstrate(_ i: Int) {
        demo += 1
        let run = demo
        phase = .watch
        pressing = false
        pointer?.orderOut(nil)
        let target = targets[steps[i].target]
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if target?.place == "keys" {
            beat(.press, after: 0.5, run: run, step: i)
            beat(.release, after: 0.95, run: run, step: i)
            beat(.yourTurn, after: 1.6, run: run, step: i)
            return
        }
        // Not on screen yet (no timer, no break…): nothing to show, so say what's needed.
        guard let frame = currentFrame else {
            phase = .yourTurn
            return
        }
        if reduceMotion {
            beat(.yourTurn, after: 1.2, run: run, step: i)
            return
        }
        let end = NSPoint(x: frame.midX, y: frame.midY)
        var start = NSPoint(x: end.x - 150, y: end.y - 110)
        if let card, card.isVisible { start = NSPoint(x: card.frame.midX, y: card.frame.midY) }
        let panel = pointerPanel()
        panel.setFrame(GuidePointerView.frame(tipAt: start), display: true)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.9
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(GuidePointerView.frame(tipAt: end), display: true)
        })
        beat(.click, after: 1.0, run: run, step: i)
        beat(.yourTurn, after: 1.9, run: run, step: i)
    }

    private enum Beat {
        case press, release, click, yourTurn
    }

    /// One moment of a demonstration, skipped if the step has changed since.
    private func beat(_ beat: Beat, after seconds: Double, run: Int, step: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.isRunning, self.index == step, self.demo == run else { return }
            switch beat {
            case .press: self.pressing = true
            case .release: self.pressing = false
            case .click: self.pointerModel.clicks += 1
            case .yourTurn:
                self.pointer?.orderOut(nil)
                self.phase = .yourTurn
            }
        }
    }

    private func pointerPanel() -> NSPanel {
        if let pointer { return pointer }
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: GuidePointerView.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // Above the ring and the card, which bring themselves forward as they follow.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: GuidePointerView(model: pointerModel))
        pointer = panel
        return panel
    }

    private func open(_ place: String) {
        switch place {
        case "widget": reveal.showWidget()
        case "widgetHover": reveal.showWidgetControls()
        case "widgetOpen", "break": reveal.openWidget()
        case "dial": _ = reveal.openDial()
        case "launcher": reveal.openLauncher()
        case "planner": reveal.openPlanner()
        case "settings": reveal.openSettings()
        case "breaks": reveal.openBreaks()
        case "help": reveal.showHelp()
        default: break
        }
    }

    /// Puts the ring on the control and the card beside it; follows it if it moves.
    private func place() {
        guard isRunning else { return }
        let step = steps[index]
        let target = targets[step.target]
        let frame = target?.place == "keys" ? nil : GuideAnchors.shared.frame(step.target)
        if frame == nil, target?.place != "keys" {
            note = target?.needs ?? "This isn't on screen right now."
        } else if note != nil, frame != nil {
            note = nil
        }
        currentFrame = frame
        showRing(around: frame)
        showCard(near: frame)
    }

    private func clicked(_ event: NSEvent) {
        guard isRunning, let frame = currentFrame, let window = event.window else { return }
        // A click on the circled control: move on once it has done its thing.
        if window === card { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        if frame.insetBy(dx: -6, dy: -6).contains(point) {
            let at = index
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.isRunning, self.index == at else { return }
                self.next()
            }
        }
    }

    // MARK: Windows

    private func showRing(around frame: NSRect?) {
        guard let frame else { ring?.orderOut(nil); return }
        let pad: CGFloat = 7
        let rect = frame.insetBy(dx: -pad, dy: -pad).insetBy(dx: -8, dy: -8)
        if ring == nil {
            let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.contentView = NSHostingView(rootView: GuideRing())
            ring = panel
        }
        if ring?.frame != rect { ring?.setFrame(rect, display: true) }
        ring?.orderFrontRegardless()
    }

    private func showCard(near frame: NSRect?) {
        if card == nil {
            let panel = GuideCardPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let hosting = NSHostingView(rootView: GuideCard(guide: self))
            panel.contentView = hosting
            card = panel
        }
        guard let card, let view = card.contentView else { return }
        let size = view.fittingSize
        let screen = frame.flatMap { f in NSScreen.screens.first { $0.frame.intersects(f) } } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        var origin: NSPoint
        if let frame {
            // Below the control if there's room, else above; kept on screen.
            origin = NSPoint(x: frame.midX - size.width / 2, y: frame.minY - 16 - size.height)
            if origin.y < visible.minY + 8 { origin.y = frame.maxY + 16 }
        } else {
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 120)
        }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        let rect = NSRect(origin: origin, size: size)
        if card.frame != rect { card.setFrame(rect, display: true) }
        card.orderFrontRegardless()
    }
}

/// The card takes clicks without taking the keyboard, so the launcher or
/// widget behind it stays open.
private final class GuideCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Counts the demonstration's clicks, so the pointer can show a ripple.
final class GuidePointerModel: ObservableObject {
    @Published var clicks = 0
}

/// The demonstration's pointer: an arrow with a ripple where it clicks.
struct GuidePointerView: View {
    @ObservedObject var model: GuidePointerModel
    @State private var ripple = false

    static let size = CGSize(width: 64, height: 64)
    /// Where the arrow's tip sits in the view, from its top-left corner.
    static let tip = CGPoint(x: 22, y: 22)

    /// The panel frame that puts the arrow's tip on a screen point.
    static func frame(tipAt point: NSPoint) -> NSRect {
        NSRect(x: point.x - tip.x, y: point.y - (size.height - tip.y), width: size.width, height: size.height)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .stroke(Theme.accent, lineWidth: 3)
                .frame(width: 36, height: 36)
                .scaleEffect(ripple ? 1.25 : 0.2)
                .opacity(ripple ? 0 : 0.9)
                .offset(x: Self.tip.x - 18, y: Self.tip.y - 18)
            Image(systemName: "cursorarrow")
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(Color.black)
                .shadow(color: .white, radius: 0.5)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .offset(x: Self.tip.x - 5, y: Self.tip.y - 3)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .onChange(of: model.clicks) { _ in
            ripple = false
            withAnimation(.easeOut(duration: 0.55)) { ripple = true }
        }
        .accessibilityHidden(true)
    }
}

/// A soft pulsing ring around the control.
struct GuideRing: View {
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Theme.accent, lineWidth: 3)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.08)))
            .shadow(color: Theme.accent.opacity(0.45), radius: pulse ? 10 : 3)
            .padding(8)
            .scaleEffect(pulse ? 1.0 : 0.96)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
            }
            .accessibilityHidden(true)
    }
}

/// Step 2 of 3: what to do, with Back, Next and Close.
struct GuideCard: View {
    @ObservedObject var guide: GuideController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(guide.steps.isEmpty ? "" : "Step \(guide.index + 1) of \(guide.steps.count)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(guide.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Button { guide.stop(returnToHelp: true) } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle(size: 20))
                    .help("Stop showing me")
                    .accessibilityLabel("Close")
            }
            if !guide.steps.isEmpty, guide.note == nil {
                HStack(spacing: 5) {
                    Image(systemName: guide.phase == .watch ? "play.circle.fill" : "hand.point.up.left.fill")
                    Text(guide.phase == .watch ? "Watch" : "Your turn")
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(guide.phase == .watch ? Theme.secondaryText : Theme.accent)
                .accessibilityElement(children: .combine)
            }
            if let keys = guide.keys {
                HStack(spacing: 6) {
                    ForEach(Array(keys.split(separator: " ").enumerated()), id: \.offset) { _, key in
                        Text(String(key))
                            .font(.system(size: 17, weight: .medium, design: .rounded))
                            .foregroundStyle(guide.pressing ? Theme.accent : Theme.primaryText)
                            .padding(.horizontal, key.count > 1 ? 12 : 0)
                            .frame(minWidth: 36, minHeight: 34)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(guide.pressing ? Theme.accent.opacity(0.18) : Color(nsColor: .controlBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(guide.pressing ? Theme.accent : Theme.hairline, lineWidth: 1))
                            .scaleEffect(guide.pressing ? 0.92 : 1)
                            .animation(.easeOut(duration: 0.12), value: guide.pressing)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Press \(keys.replacingOccurrences(of: "⌥", with: "Option "))")
            }
            if !guide.steps.isEmpty {
                Text(guide.steps[guide.index].instruction)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let shows = guide.shows, guide.note == nil {
                (Text("You'll see: ").fontWeight(.semibold) + Text(shows))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if guide.phase == .yourTurn, guide.note == nil {
                Text(guide.keys != nil ? "Now you try: press the keys." : "Now you try: click the circled control.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            if let note = guide.note {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "info.circle").foregroundStyle(Theme.accent).accessibilityHidden(true)
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 8) {
                Button("Back") { guide.back() }
                    .buttonStyle(PillButtonStyle())
                    .disabled(guide.index == 0)
                    .opacity(guide.index == 0 ? 0.4 : 1)
                if guide.phase == .yourTurn, guide.note == nil {
                    Button("Watch again") { guide.watchAgain() }
                        .buttonStyle(QuietButtonStyle())
                        .help("Show this step again")
                }
                Spacer()
                Button(guide.index + 1 < guide.steps.count ? "Next" : "Done") { guide.next() }
                    .buttonStyle(PillButtonStyle(prominent: true))
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Help, step \(guide.index + 1) of \(guide.steps.count)")
    }
}
