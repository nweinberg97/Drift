import AppKit
import DriftCore
import SwiftUI

/// One "Show me" walkthrough: Temro opens the right place, circles the control
/// and says what to do, step by step. Clicking the circled control moves on.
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

@MainActor
final class GuideController: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var steps: [GuideStep] = []
    @Published private(set) var index = 0
    /// Shown when the control isn't on screen yet (no timer, no break…).
    @Published private(set) var note: String?
    @Published private(set) var keys: String?

    var targets: [String: HelpTarget] = [:]
    var reveal = GuideReveal()
    var isRunning: Bool { !steps.isEmpty }

    private var ring: NSPanel?
    private var card: NSPanel?
    private var follow: Timer?
    private var clicks: Any?
    private var currentFrame: NSRect?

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
            Task { @MainActor in self?.place() }
        }
        show(0)
    }

    /// For snapshots: the card's state without opening any windows.
    func preview(title: String, steps: [GuideStep], index: Int, note: String? = nil) {
        self.title = title
        self.steps = steps
        self.index = min(max(0, index), max(0, steps.count - 1))
        let target = steps.isEmpty ? nil : targets[steps[self.index].target]
        keys = target?.place == "keys" ? target?.say : nil
        self.note = note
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
        note = nil
        open(target?.place ?? "")
        // Give the opened window a moment to lay out before measuring.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isRunning, self.index == i else { return }
            if target?.place == "settings" { GuideAnchors.shared.reveal(step.target) }
            self.place()
        }
        place()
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

/// A soft pulsing ring around the control.
private struct GuideRing: View {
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
            if let keys = guide.keys {
                HStack(spacing: 6) {
                    ForEach(Array(keys.split(separator: " ").enumerated()), id: \.offset) { _, key in
                        Text(String(key))
                            .font(.system(size: 17, weight: .medium, design: .rounded))
                            .padding(.horizontal, key.count > 1 ? 12 : 0)
                            .frame(minWidth: 36, minHeight: 34)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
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
