import AppKit
import DriftCore
import SwiftUI

// MARK: - Look

extension BreakKind {
    /// One calm colour per kind, tuned for light and dark.
    var color: Color {
        switch self {
        // One fire, different heats: every kind is a warm tone from the ember palette.
        case .move: return Theme.accent
        case .workout: return Self.dynamic(0xB4502A, 0xEE7A45)
        case .walk: return Self.dynamic(0x9A6420, 0xE9B56E)
        case .hydrate: return Self.dynamic(0x96603A, 0xF4D2AA)
        case .snack: return Self.dynamic(0x9C3F22, 0xD98A5C)
        case .breathe: return Self.dynamic(0xA8593A, 0xF7BE96)
        }
    }

    /// A quiet colour per kind for its icon in plans, lists and menus, so a
    /// plan reads at a glance: water is blue, a walk is green. Pictures, break
    /// cards and embers keep the warm palette (`color`). Muted to sit in it.
    var tint: Color {
        switch self {
        case .move: return Self.dynamic(0xB86A1E, 0xF0A35E)
        case .workout: return Self.dynamic(0xB4452E, 0xEF7B62)
        case .walk: return Self.dynamic(0x4F7D3A, 0x93C47D)
        case .hydrate: return Self.dynamic(0x2F6FA8, 0x7DB7E8)
        case .snack: return Self.dynamic(0x9A7418, 0xE2BE62)
        case .breathe: return Self.dynamic(0x6B5BB0, 0xB3A6EC)
        }
    }

    var symbol: String {
        switch self {
        case .move: return "figure.flexibility"
        case .workout: return "dumbbell.fill"
        case .walk: return "figure.walk"
        case .hydrate: return "drop.fill"
        case .snack: return "fork.knife"
        case .breathe: return "wind"
        }
    }

    private static func dynamic(_ light: Int, _ dark: Int) -> Color {
        func ns(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light)
        })
    }
}

/// "Move", in its colour with its icon.
struct BreakChip: View {
    let kind: BreakKind
    var suffix: String?
    var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: kind.symbol).font(.system(size: 9.5 * scale, weight: .semibold))
            Text(suffix.map { "\(kind.title) \($0)" } ?? kind.title)
                .font(.system(size: 11 * scale, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(kind.tint)
        .padding(.horizontal, 7 * scale)
        .frame(height: 20 * scale)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(kind.tint.opacity(0.14)))
        .fixedSize()
    }
}

// MARK: - Block rows (planner and running session)

/// A break row's chip: click it to change the kind.
struct BreakKindMenu: View {
    let kind: BreakKind?
    /// "Hydrate" rather than "Hydrate break", for tight rows.
    var compact = false
    let pick: (BreakKind?) -> Void
    let makeWork: () -> Void

    var body: some View {
        Menu {
            ForEach(BreakKind.allCases) { k in
                Button { pick(k) } label: { Label(k.title, systemImage: k.symbol) }
            }
            Button("Pick one for me") { pick(nil) }
            Divider()
            Button("Make it a work block", action: makeWork)
        } label: {
            if let kind {
                BreakChip(kind: kind, suffix: compact ? nil : "break")
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles").font(.system(size: 9.5, weight: .semibold))
                    Text("Any break").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.control))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointer(.pointingHand)
        .help(kind == nil ? "Temro picks the kind when it starts. Click to choose one." : "Change the kind of break")
    }
}

/// A time block's ⋯ menu: add a break or block after it, move it, delete it.
struct BlockRowMenu: View {
    let canMoveUp: Bool
    let canMoveDown: Bool
    let isBreak: Bool
    let edit: (BlockEdit) -> Void

    var body: some View {
        Menu {
            Menu("Add a break after") {
                ForEach(BreakKind.allCases) { k in
                    Button { edit(.breakAfter(k)) } label: { Label(k.title, systemImage: k.symbol) }
                }
                Divider()
                Button("Pick one for me") { edit(.breakAfter(nil)) }
            }
            Button("Add a block after") { edit(.blockAfter) }
            Divider()
            Button("Move up") { edit(.moveUp) }.disabled(!canMoveUp)
            Button("Move down") { edit(.moveDown) }.disabled(!canMoveDown)
            if isBreak { Button("Make it a work block") { edit(.makeWork) } }
            Divider()
            Button("Delete") { edit(.delete) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointer(.pointingHand)
        .help("Add a break after this, move it, or delete it")
        .accessibilityLabel("More")
    }
}

/// "+ Add a break": pick a kind and a break goes in every gap between work
/// blocks (or at the end, once every gap has one). One at the end is a
/// submenu away.
struct AddBreakMenu: View {
    let add: (BreakKind?) -> Void
    let atEnd: (BreakKind?) -> Void

    var body: some View {
        Menu {
            ForEach(BreakKind.allCases) { k in
                Button { add(k) } label: { Label(k.title, systemImage: k.symbol) }
            }
            Button("Pick for me each time") { add(nil) }
            Divider()
            Menu("Just one, at the end") {
                ForEach(BreakKind.allCases) { k in
                    Button { atEnd(k) } label: { Label(k.title, systemImage: k.symbol) }
                }
                Divider()
                Button("Pick one for me") { atEnd(nil) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                Text("Add a break")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.accent)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointer(.pointingHand)
        .help("Puts a break between your blocks. Drag the ⠿ handles to reorder.")
    }
}

// MARK: - Drag to reorder

/// A row being dragged by its grip: where it is now, and how far it's drawn
/// from that slot.
struct RowDrag: Equatable {
    var index: Int
    var offset: CGFloat = 0
    /// Drag distance already turned into moves.
    var spent: CGFloat = 0
}

/// The ⠿ handle on a time block row. Dragging it moves the block live: each
/// time it passes half a row, it swaps with its neighbour.
struct ReorderGrip: View {
    let index: Int
    /// Row height plus spacing.
    let pitch: CGFloat
    /// Where the block may go.
    let range: ClosedRange<Int>
    @Binding var drag: RowDrag?
    @ObservedObject var ui: WidgetUIState
    var zone: String
    let move: (_ from: Int, _ to: Int) -> Void

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(drag?.index == index ? Theme.accent : Theme.tertiaryText)
            .frame(width: 14, height: 22)
            .contentShape(Rectangle())
            .pointer(.openHand)
            .noWindowDrag(zone, ui)
            .help("Drag to reorder")
            .accessibilityHidden(true)
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { v in
                        var d = drag ?? RowDrag(index: index)
                        var off = v.translation.height - d.spent
                        while off > pitch / 2, d.index < range.upperBound {
                            move(d.index, d.index + 1)
                            d.index += 1; d.spent += pitch; off -= pitch
                        }
                        while off < -pitch / 2, d.index > range.lowerBound {
                            move(d.index, d.index - 1)
                            d.index -= 1; d.spent -= pitch; off += pitch
                        }
                        // Past the ends it only stretches a little.
                        if d.index == range.upperBound, off > 0 { off = min(off, pitch * 0.4) }
                        if d.index == range.lowerBound, off < 0 { off = max(off, -pitch * 0.4) }
                        d.offset = off
                        drag = d
                    }
                    .onEnded { _ in
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { drag = nil }
                    }
            )
    }
}

extension View {
    /// Lifts the row being dragged and draws it where the pointer is.
    func dragLift(_ i: Int, _ drag: RowDrag?) -> some View {
        let lifted = drag?.index == i
        return self
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(lifted ? Theme.control : Color.clear))
            .shadow(color: .black.opacity(lifted ? 0.18 : 0), radius: 6, y: 2)
            .offset(y: lifted ? (drag?.offset ?? 0) : 0)
            .zIndex(lifted ? 1 : 0)
    }
}

// MARK: - The break card

/// Shown in place of the timer row while a guided break runs: what to do,
/// how long is left, and Done / Swap / Skip.
struct BreakCard: View {
    let timer: DriftTimer
    let now: BreakNow
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    let scale: CGFloat
    /// Folds the card down to a slim row with the clock and a small picture.
    var collapse: () -> Void = {}
    /// The small −1 / +1 / Adjust time row: only on the open widget, or while
    /// you point at the folded one, so the folded card stays simple.
    var showTimeRow = true
    /// Opens the dial for this break (the widget passes it; the menu panel doesn't).
    var adjustTime: (() -> Void)? = nil

    private var s: CGFloat { min(scale, 1.15) }

    /// "MOVE BREAK ⌄": pick another kind of break, right on the card.
    private func kindMenu(_ kind: BreakKind) -> some View {
        Menu {
            ForEach(BreakKind.allCases) { k in
                Button {
                    withAnimation(Theme.quick) { store.setBreak(timer.id, kind: k, activity: nil) }
                } label: {
                    Label(k == kind ? "\(k.title) break  ✓" : "\(k.title) break", systemImage: k.symbol)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("\(kind.title) break".uppercased())
                    .font(.system(size: 10.5 * s, weight: .bold))
                    .tracking(0.4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8 * s, weight: .bold))
            }
            .foregroundStyle(kind.color)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Change the kind of break")
        .accessibilityLabel("Kind of break: \(kind.title). Change")
    }

    /// The activity's name with ⌄: pick another break of the same kind.
    private func activityMenu(_ kind: BreakKind, name: String, size: CGFloat) -> some View {
        Menu {
            ForEach(settings.activities(kind).filter(\.enabled)) { a in
                Button {
                    withAnimation(Theme.quick) { store.setBreak(timer.id, kind: kind, activity: a.name) }
                } label: {
                    Text(a.name == name ? "\(a.name)  ✓" : a.name)
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(name)
                    .font(.system(size: size * s, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9 * s, weight: .bold))
                    .foregroundStyle(Theme.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Pick another \(kind.title.lowercased()) break")
        .accessibilityLabel("\(name). Pick another \(kind.title.lowercased()) break")
        .guideAnchor("break.name")
    }

    var body: some View {
        let left = timer.remaining(at: store.now)
        let progress = timer.duration > 0 ? max(0, min(1, 1 - left / timer.duration)) : 0
        let kind = now.kind
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 10 * s, weight: .semibold))
                    .foregroundStyle(kind.tint)
                    .frame(width: 20 * s, height: 20 * s)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(kind.tint.opacity(0.16)))
                kindMenu(kind)
                    .guideAnchor("break.kind")
                Spacer(minLength: 6)
                Text(TimeFormatter.clock(left))
                    .font(.system(size: 20 * s, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.primaryText)
                Button(action: collapse) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10 * scale, weight: .bold))
                }
                .buttonStyle(ExpandButtonStyle(scale: scale, highlighted: false))
                .help("Collapse to the clock")
                .accessibilityLabel("Collapse the break")
                .guideAnchor("break.fold")
            }
            .foregroundStyle(kind.color)

            if let exercise = BreakCatalog.find(kind: kind, name: now.activity.name) {
                // The library's activities: a picture to follow and the cue in big type.
                // Timed from when this activity appeared, so a swap starts at step one.
                let activityName = now.activity.name
                let elapsed: (Date) -> Double = { [store] date in
                    let clock = store.activityClock(timer, activity: activityName, at: date)
                    return exercise.pictureTime(elapsed: clock.elapsed, length: clock.length)
                }
                HStack(alignment: .center, spacing: 12 * s) {
                    BreakPicture(exercise: exercise, color: kind.color, elapsed: elapsed)
                        .frame(width: 84 * s, height: 104 * s)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(kind.color.opacity(0.09)))
                    VStack(alignment: .leading, spacing: 2) {
                        activityMenu(kind, name: exercise.name, size: 16)
                        Text(exercise.why)
                            .font(.system(size: 11.5 * s))
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        TimelineView(.periodic(from: .now, by: 0.25)) { tl in
                            Text(breakCue(exercise, at: elapsed(tl.date))?.cue.text ?? "")
                                .font(.system(size: 15 * s, weight: .semibold))
                                .foregroundStyle(kind.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 9)
                .id(now.activity.name)
                .transition(.opacity)
            } else {
                activityMenu(kind, name: now.activity.name, size: 17)
                    .padding(.top, 7)
                    .id(now.activity.name)
                    .transition(.opacity)
                Text(now.activity.detail)
                    .font(.system(size: 12 * s))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                if !now.activity.steps.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(now.activity.steps.enumerated()), id: \.offset) { i, step in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text("\(i + 1)")
                                    .font(.system(size: 9.5 * s, weight: .bold))
                                    .foregroundStyle(kind.color)
                                    .frame(width: 15 * s, height: 15 * s)
                                    .background(Circle().fill(kind.color.opacity(0.16)))
                                Text(step)
                                    .font(.system(size: 12 * s))
                                    .foregroundStyle(Theme.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.control)
                    Capsule().fill(kind.color).frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 3)
            .padding(.top, 11)

            if showTimeRow {
                // A minute more or less, or any length on the dial: small and quiet,
                // under the bar, so Done / Swap / Skip stay the main buttons.
                HStack(spacing: 0) {
                    Button("−1 min") { withAnimation(Theme.quick) { _ = store.adjustBreak(timer.id, by: -60) } }
                        .buttonStyle(QuietButtonStyle())
                        .disabled(timer.remaining(at: store.now) <= 61)
                        .help("Take a minute off this break")
                        .accessibilityLabel("One minute less")
                    Button("+1 min") { withAnimation(Theme.quick) { _ = store.adjustBreak(timer.id, by: 60) } }
                        .buttonStyle(QuietButtonStyle())
                        .help("Add a minute to this break")
                        .accessibilityLabel("One minute more")
                    Spacer(minLength: 4)
                    if let adjustTime {
                        Button("Adjust time…", action: adjustTime)
                            .buttonStyle(QuietButtonStyle(prominent: true))
                            .help("Set this break to any length")
                            .guideAnchor("break.adjust")
                    }
                }
                .padding(.top, 4)
                .padding(.horizontal, -8)
                .transition(.opacity)
            }

            HStack(spacing: 6) {
                Button { withAnimation(Theme.quick) { store.endBreak(timer.id) } } label: {
                    Text("Done").frame(maxWidth: .infinity)
                }
                .buttonStyle(BreakButtonStyle(scale: scale, tint: kind.color))
                .help("End the break and get back to it")
                .guideAnchor("break.done")
                Button { withAnimation(Theme.quick) { store.swapBreak(timer.id) } } label: {
                    Label("Swap", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(CardButtonStyle(scale: scale))
                .help("Something else to do")
                .guideAnchor("break.swap")
                Button { withAnimation(Theme.quick) { store.endBreak(timer.id) } } label: { Text("Skip") }
                    .buttonStyle(CardButtonStyle(scale: scale))
                    .help("Skip this break")
                    .guideAnchor("break.skip")
            }
            .padding(.top, 11)
            if BreakCatalog.isExercise(kind) {
                Text("Ideas, not medical advice. Go at your own pace and stop if it hurts.")
                    .font(.system(size: 10.5 * s))
                    .foregroundStyle(Theme.tertiaryText)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
        }
        .padding(.horizontal, 14 * scale)
        .padding(.vertical, 12 * scale)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kind.title) break: \(now.activity.name). \(TimeFormatter.spoken(left)) left.")
    }
}

/// The wide Done button, in the break's colour.
struct BreakButtonStyle: ButtonStyle {
    /// White on the deep light-mode colours; near-black on the pale dark-mode ones.
    static let ink = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.11, green: 0.09, blue: 0.08, alpha: 1) : .white
    })

    let scale: CGFloat
    let tint: Color
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5 * min(scale, 1.15), weight: .semibold))
            .foregroundStyle(Self.ink)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 30 * min(scale, 1.15))
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint))
            .brightness(hovering ? 0.05 : 0)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Under a running focus round: "Next · [Move] 5 min break".
struct NextBreakLine: View {
    let kind: BreakKind
    let duration: TimeInterval
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            Text("Next").font(.system(size: 11 * scale)).foregroundStyle(Theme.secondaryText)
            BreakChip(kind: kind, scale: min(scale, 1.15))
            Text("\(TimeFormatter.compact(duration)) break").font(.system(size: 11 * scale)).foregroundStyle(Theme.secondaryText)
        }
        .padding(.leading, 33 * scale)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Settings › Breaks

struct BreakSettingsSection: View {
    @ObservedObject var settings: AppSettings
    @State private var open: BreakKind? = .move
    @State private var newName = ""

    var body: some View {
        Section {
            Toggle(isOn: $settings.guidedBreaks) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Guided breaks")
                    Text("Breaks tell you what to do: a stretch, a quick workout, a walk, a drink, a snack or a breath, with a picture to follow.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .guideAnchor("settings.guidedBreaks")
            if settings.guidedBreaks {
                LabeledContent("See every break with its picture") {
                    Button("Open Breaks…") { NotificationCenter.default.post(name: .showBreaks, object: nil) }
                }
                Picker("Long Pomodoro break", selection: $settings.breakLongKind) {
                    ForEach(BreakKind.allCases) { Text($0.title).tag($0) }
                }
                Picker("Order", selection: $settings.breakMix) {
                    Text("Rotate").tag(false)
                    Text("Mix").tag(true)
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Short breaks use the ticked kinds. Open a kind to choose its activities or add your own.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.bottom, 6)
                    ForEach(BreakKind.allCases) { kind in kindRow(kind) }
                }
                .guideAnchor("settings.breakKinds")
            }
        } header: {
            Text("Breaks")
        }
    }

    @ViewBuilder
    private func kindRow(_ kind: BreakKind) -> some View {
        let list = settings.activities(kind)
        let on = list.filter(\.enabled).count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Toggle("", isOn: Binding(get: { settings.breakShortKinds.contains(kind) },
                                         set: { _ in settings.toggleShortKind(kind) }))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .help("Use \(kind.title) for short breaks")
                Image(systemName: kind.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(kind.tint)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(kind.tint.opacity(0.15)))
                Text(kind.title).fontWeight(.medium)
                Spacer()
                Button {
                    withAnimation(Theme.quick) { open = open == kind ? nil : kind }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(on) of \(list.count) · Edit or add").monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(open == kind ? 90 : 0))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 5)
            if open == kind {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(list) { a in
                        HStack {
                            Toggle(a.name, isOn: Binding(get: { a.enabled }, set: { settings.setActivity(a.id, enabled: $0) }))
                                .toggleStyle(.checkbox)
                            if a.custom {
                                Spacer()
                                Button { settings.removeActivity(a.id) } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                    .help("Remove")
                            }
                        }
                    }
                    HStack {
                        TextField("", text: $newName, prompt: Text("Add your own…"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { add(kind) }
                        Button("Add") { add(kind) }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(.top, 2)
                }
                .padding(.leading, 31)
                .padding(.bottom, 8)
            }
        }
    }

    private func add(_ kind: BreakKind) {
        settings.addActivity(kind, name: newName)
        newName = ""
    }
}

/// A break folded down: a small moving picture, the kind of break, what it
/// is, and the clock. Click anywhere (or the arrow) to open the full card.
struct BreakRow: View {
    let timer: DriftTimer
    let now: BreakNow
    @ObservedObject var store: TimerStore
    let scale: CGFloat
    let expand: () -> Void

    private var s: CGFloat { min(scale, 1.15) }

    var body: some View {
        let kind = now.kind
        let left = timer.remaining(at: store.now)
        HStack(spacing: 10 * s) {
            Group {
                if let exercise = BreakCatalog.find(kind: kind, name: now.activity.name) {
                    let activityName = now.activity.name
                    BreakPicture(exercise: exercise, color: kind.color, elapsed: { [store] date in
                        let clock = store.activityClock(timer, activity: activityName, at: date)
                        return exercise.pictureTime(elapsed: clock.elapsed, length: clock.length)
                    })
                } else {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 13 * s, weight: .semibold))
                        .foregroundStyle(kind.tint)
                }
            }
            .frame(width: 32 * s, height: 40 * s)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(kind.color.opacity(0.12)))

            VStack(alignment: .leading, spacing: 1) {
                Text("\(kind.title) break")
                    .font(.system(size: 13 * s, weight: .semibold))
                    .foregroundStyle(kind.color)
                Text(now.activity.name)
                    .font(.system(size: 11 * s))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(TimeFormatter.clock(left))
                .font(.system(size: 20 * s, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.primaryText)
            Button(action: expand) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10 * scale, weight: .bold))
            }
            .buttonStyle(ExpandButtonStyle(scale: scale, highlighted: true))
            .help("Show the break")
            .accessibilityLabel("Show the break")
        }
        .padding(.horizontal, 14 * s)
        .padding(.vertical, 9 * s)
        .contentShape(Rectangle())
        .onTapGesture(perform: expand)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kind.title) break, \(now.activity.name), \(TimeFormatter.spoken(left)) left")
    }
}
