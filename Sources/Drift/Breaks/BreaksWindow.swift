import AppKit
import DriftCore
import SwiftUI

extension Notification.Name {
    /// Asks the app to open the Breaks window (from Settings).
    static let showBreaks = Notification.Name("TemroShowBreaks")
}

/// The home for guided breaks: every kind and every activity, with its moving
/// picture, so you can see what a break looks like, try one, or start one now.
@MainActor
final class BreaksWindowController {
    private var window: NSWindow?
    private let settings: AppSettings
    /// Starts a break of this kind and activity, for this long.
    var startBreak: (BreakKind, String, TimeInterval) -> Void = { _, _, _ in }

    init(settings: AppSettings) {
        self.settings = settings
    }

    func show() {
        if window == nil {
            let view = BreaksHomeView(settings: settings) { [weak self] kind, name, seconds in
                self?.window?.close()
                self?.startBreak(kind, name, seconds)
            }
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Breaks"
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct BreaksHomeView: View {
    @ObservedObject var settings: AppSettings
    let start: (BreakKind, String, TimeInterval) -> Void

    @State private var kind: BreakKind = .move
    @State private var index = 0
    @State private var started = Date()

    private var list: [BreakExercise] { BreakCatalog.all.filter { $0.kind == kind } }
    private var exercise: BreakExercise { list[min(index, list.count - 1)] }
    private var length: TimeInterval { BreakCatalog.length[kind] ?? 60 }

    private static let blurbs: [BreakKind: String] = [
        .move: "Stretches for your desk",
        .workout: "Office-friendly: wall push-ups, chair squats",
        .walk: "Get outside for a bit",
        .hydrate: "Water, tea, electrolytes",
        .snack: "Fruit, nuts, something light",
        .breathe: "Slow, guided breaths",
    ]

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 244)
                .guideAnchor("breaks.sidebar")
                .background(Theme.control.opacity(0.5))
            Rectangle().fill(Theme.hairline).frame(width: 0.5)
            detail
        }
        .frame(width: 800, height: 560)
    }

    // MARK: Kinds

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Breaks")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.primaryText)
                .padding(.top, 34)
            Text("Something specific to do, with a picture to follow.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            ForEach(BreakKind.allCases) { k in
                Button { select(k) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: k.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(k.color)
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(k.color.opacity(0.15)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(k.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.primaryText)
                            Text(Self.blurbs[k] ?? "")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.secondaryText)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(k == kind ? k.color.opacity(0.13) : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(k == kind ? k.color.opacity(0.35) : Color.clear, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(k.title) breaks")
                .accessibilityAddTraits(k == kind ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }

    // MARK: The card and the list

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 22) {
                BreakPicture(exercise: exercise, color: kind.color,
                             elapsed: { [started] date in date.timeIntervalSince(started) })
                    .frame(width: 156, height: 192)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(kind.color.opacity(0.09)))
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(kind.title) · \(exercise.area)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(kind.color)
                    Text(exercise.name)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(exercise.why)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    TimelineView(.periodic(from: .now, by: 0.25)) { tl in
                        Text(breakCue(exercise, at: tl.date.timeIntervalSince(started))?.cue.text ?? "")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(kind.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 8)
                    HStack(spacing: 8) {
                        Button("Start a \(Int(length / 60)) min break") { start(kind, exercise.name, length) }
                            .buttonStyle(PillButtonStyle(prominent: true))
                            .guideAnchor("breaks.start")
                        Button {
                            show(index + 1)
                        } label: {
                            Label("Swap", systemImage: "arrow.left.arrow.right")
                        }
                        .buttonStyle(PillButtonStyle())
                        .help("Show another \(kind.title.lowercased()) break")
                        .guideAnchor("breaks.swap")
                    }
                    .padding(.top, 14)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if BreakCatalog.isExercise(kind) {
                Text("Ideas, not medical advice. Go at your own pace and stop if it hurts.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiaryText)
                    .padding(.top, 12)
            }

            Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.vertical, 20)

            Text("All \(kind.title.lowercased()) breaks")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .padding(.bottom, 10)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, ex in
                        Button { show(i) } label: {
                            Text(ex.name)
                                .font(.system(size: 12.5, weight: i == index ? .semibold : .regular))
                                .foregroundStyle(i == index ? kind.color : Theme.primaryText)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 11)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(i == index ? kind.color.opacity(0.13) : Theme.control))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                yourOwn.padding(.top, 18)
            }
        }
        .padding(.horizontal, 30)
        .padding(.top, 40)
        .padding(.bottom, 24)
    }

    // MARK: Your own

    @State private var newName = ""

    /// Your own breaks of this kind: add one, or remove one you added. They
    /// come up on breaks like the rest (shown with the kind's picture).
    private var yourOwn: some View {
        let mine = settings.activities(kind).filter(\.custom)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Your own \(kind.title.lowercased()) breaks")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            if !mine.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(mine) { a in
                        HStack(spacing: 6) {
                            Text(a.name).font(.system(size: 12.5)).lineLimit(1)
                            Spacer(minLength: 4)
                            Button { settings.removeActivity(a.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.secondaryText)
                            .help("Remove “\(a.name)”")
                            .accessibilityLabel("Remove \(a.name)")
                        }
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.control))
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("", text: $newName, prompt: Text(Self.addPrompt[kind] ?? "Add your own…"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addOwn)
                Button("Add", action: addOwn)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: 360)
        }
        .guideAnchor("breaks.yourOwn")
    }

    private static let addPrompt: [BreakKind: String] = [
        .move: "Add a stretch, like “Neck rolls”",
        .workout: "Add an exercise, like “Lunges”",
        .walk: "Add a walk, like “Round the park”",
        .hydrate: "Add a drink, like “Coconut water”",
        .snack: "Add a snack, like “Yogurt”",
        .breathe: "Add a breath, like “4-7-8 breathing”",
    ]

    private func addOwn() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        settings.addActivity(kind, name: name)
        newName = ""
    }

    private func select(_ k: BreakKind) {
        kind = k
        index = 0
        started = Date()
    }

    private func show(_ i: Int) {
        index = (i % max(1, list.count) + list.count) % max(1, list.count)
        started = Date()
    }
}
