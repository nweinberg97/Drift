import AppKit
import SwiftUI

/// Where Help can point. Views tag their controls with `.guideAnchor("widget.adjust")`
/// (ids from help/temro-targets.json); Help asks for the control's frame on screen.
@MainActor
final class GuideAnchors {
    static let shared = GuideAnchors()

    private final class Weak {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private var views: [String: [Weak]] = [:]
    /// Every id that has ever been on screen, for the feature checks.
    private(set) var seen: Set<String> = []

    func register(_ id: String, view: NSView) {
        var list = (views[id] ?? []).filter { $0.view != nil && $0.view !== view }
        list.append(Weak(view))
        views[id] = list
        seen.insert(id)
    }

    func unregister(_ id: String, view: NSView) {
        views[id] = (views[id] ?? []).filter { $0.view != nil && $0.view !== view }
    }

    /// The control's frame in screen coordinates, if it's visible now.
    func frame(_ id: String) -> NSRect? {
        for box in (views[id] ?? []).reversed() {
            guard let view = box.view, let window = view.window, window.isVisible,
                  !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 1, view.bounds.height > 1 else { continue }
            let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
            if rect.width > 1, rect.height > 1 { return rect }
        }
        return nil
    }

    /// Scrolls the control into view (Settings is a long form).
    func reveal(_ id: String) {
        guard let view = (views[id] ?? []).reversed().compactMap({ $0.view }).first(where: { $0.window?.isVisible == true }) else { return }
        view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -40))
    }
}

/// An invisible view behind a control that tells GuideAnchors where it is.
private struct GuideAnchorView: NSViewRepresentable {
    let id: String

    final class Marker: NSView {
        var id = ""
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                GuideAnchors.shared.register(id, view: self)
            } else {
                GuideAnchors.shared.unregister(id, view: self)
            }
        }
    }

    func makeNSView(context: Context) -> Marker {
        let view = Marker()
        view.id = id
        return view
    }

    func updateNSView(_ view: Marker, context: Context) {
        if view.id != id {
            GuideAnchors.shared.unregister(view.id, view: view)
            view.id = id
            if view.window != nil { GuideAnchors.shared.register(id, view: view) }
        }
    }
}

extension View {
    /// Lets Help point at this control. `id` must be in help/temro-targets.json.
    func guideAnchor(_ id: String) -> some View {
        background(GuideAnchorView(id: id).allowsHitTesting(false))
    }
}
