import AppKit
import SwiftUI

/// A borderless, non-activating panel that floats above normal windows,
/// follows the user across Spaces, and appears over full-screen apps.
///
/// Non-activating is the key property: clicking the widget never pulls focus
/// away from the app you're working in. The panel only becomes key when a
/// text field inside it genuinely needs the keyboard.
class FloatingPanel: NSPanel {
    /// Return true to consume a key press while the panel is key.
    var keyHandler: ((NSEvent) -> Bool)?
    var onEscape: (() -> Void)?
    var draggable = true
    /// False where a press shouldn't move the window (a timeline or dial that
    /// has its own drag). Takes the point in window coordinates.
    var canStartDrag: ((NSPoint) -> Bool)?
    /// True while the widget is showing something to type into (renaming a
    /// timer, editing a session), so any click in it should take the keyboard.
    var wantsKeyboard: (() -> Bool)?
    /// The app that had the keyboard before Temro had to make itself active.
    private var handBackTo: NSRunningApplication?
    var onDragEnded: (() -> Void)?

    private var mouseDownEvent: NSEvent?

    init(contentRect: NSRect = NSRect(x: 0, y: 0, width: 200, height: 60)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        isMovable = true
        isMovableByWindowBackground = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    /// Click-vs-drag discrimination: a click goes to SwiftUI as usual; once
    /// the pointer moves a few points with the button down, the window server
    /// takes over and moves the panel natively.
    override func sendEvent(_ event: NSEvent) {
        guard draggable else { return super.sendEvent(event) }
        switch event.type {
        case .leftMouseDown:
            // A click on a text field (a block name, a session name) must give
            // it the keyboard. A non-activating panel that hasn't been key since
            // launch, or for a while, otherwise swallows that first click and
            // the field can't be edited. Clicks anywhere else still leave the
            // keyboard with the app you're working in.
            if !isKeyWindow, hitsEditableText(event) || wantsKeyboard?() == true { takeKeyboard() }
            if hitsEditableText(event) {
                // Pressing in text selects it; it never moves the window.
                mouseDownEvent = nil
            } else if let canStartDrag, !canStartDrag(event.locationInWindow) {
                mouseDownEvent = nil
            } else {
                mouseDownEvent = event
            }
            super.sendEvent(event)
        case .leftMouseDragged:
            if let down = mouseDownEvent {
                let a = down.locationInWindow, b = event.locationInWindow
                if hypot(a.x - b.x, a.y - b.y) > 3 {
                    mouseDownEvent = nil
                    performDrag(with: down)
                    onDragEnded?()
                    return
                }
            }
            super.sendEvent(event)
        case .leftMouseUp:
            mouseDownEvent = nil
            super.sendEvent(event)
        default:
            super.sendEvent(event)
        }
    }

    /// True when the press lands on something you can type into.
    private func hitsEditableText(_ event: NSEvent) -> Bool {
        guard let content = contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = content.hitTest(point)
        while let v = view {
            if let field = v as? NSTextField, field.isEditable { return true }
            if let text = v as? NSTextView, text.isEditable { return true }
            view = v.superview
        }
        return false
    }

    /// Makes the widget the window that gets typing. Right after launch (or
    /// after a long idle), macOS can refuse to make a non-activating panel key
    /// until its app has been active once. If that happens, Temro activates
    /// itself for the edit and hands the keyboard back afterwards.
    func takeKeyboard() {
        makeKey()
        if isKeyWindow { return }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { handBackTo = front }
        // macOS 14 and later can quietly ignore the older call.
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        makeKeyAndOrderFront(nil)
        // Activation lands a moment later; try again once it has.
        for delay in [0.05, 0.2, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isVisible, !self.isKeyWindow else { return }
                self.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// Gives the keyboard back to the app you were working in.
    func returnKeyboard() {
        if let app = handBackTo {
            handBackTo = nil
            app.activate(options: [])
        }
    }

    /// True while a text field has the keyboard, so typing goes to it.
    var isEditingText: Bool {
        if let text = firstResponder as? NSTextView, text.isEditable { return true }
        return false
    }
}

/// Hosts SwiftUI content in a panel whose frame tracks the content's ideal
/// size, keeping a chosen corner fixed so the widget grows *down* from its
/// top-left corner instead of jumping around.
final class PanelHostingView<Content: View>: NSHostingView<Content> {
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Reports a view's size up to AppKit.
struct SizeReporter: ViewModifier {
    let onChange: (CGSize) -> Void

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onChange(proxy.size) }
                    .onChange(of: proxy.size) { onChange($0) }
            }
        )
    }
}

extension View {
    func reportSize(_ onChange: @escaping (CGSize) -> Void) -> some View {
        modifier(SizeReporter(onChange: onChange))
    }
}
