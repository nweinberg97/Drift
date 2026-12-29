import AppKit
import DriftCore
import SwiftUI

// MARK: - Editing a saved session

/// A saved session's editor: rename it, change its blocks, or delete it.
/// Opens from the menu bar (Saved Sessions › a session › Edit…), from the
/// planner's saved-session menu, and from the Session complete card.
struct SavedSessionEditor: View {
    @ObservedObject var ui: WidgetUIState
    @ObservedObject var settings: AppSettings
    let actions: WidgetActions
    @FocusState private var nameFocused: Bool
    @State private var rowDrag: RowDrag?

    var body: some View {
        if let draft = ui.savedDraft {
            content(draft)
        }
    }

    private func content(_ d: WidgetUIState.SavedDraft) -> some View {
        let name = d.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let canSave = !name.isEmpty && d.steps.count >= 2
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("EDIT SAVED SESSION")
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

            TextField("Name", text: Binding(get: { ui.savedDraft?.name ?? "" }, set: { ui.savedDraft?.name = $0 }))
                .noWindowDrag("saved-name", ui)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))
                .focused($nameFocused)
                .onSubmit { if canSave { save() } }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(nameFocused ? Theme.accent : Color.clear, lineWidth: 1))
                .accessibilityLabel("Session name")

            // How many blocks and how long; − and + below move by the step.
            HStack(spacing: 5) {
                Text("\(d.steps.count) time blocks · \(TimeFormatter.compact(d.total))")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 4)
                Text("Step").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                HStack(spacing: 2) {
                    ForEach([1, 5, 10], id: \.self) { m in
                        Button("\(m) min") { ui.nudgeStep = m }
                            .buttonStyle(StepTabStyle(selected: ui.nudgeStep == m))
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.control))
                .help("How far − and + change a block")
            }
            .padding(.top, 12)

            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(d.steps.enumerated()), id: \.offset) { item in
                    row(item.offset, item.element, count: d.steps.count)
                }
            }
            .padding(.top, 8)

            HStack(spacing: 14) {
                Button {
                    withAnimation(Theme.quick) { edit { steps in steps.append(TimeBlock(name: "Block \(steps.count + 1)", seconds: 900)) } }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        Text("Add a block")
                    }
                }
                .buttonStyle(QuietButtonStyle(prominent: true))
                .help("Adds 15 minutes at the end")
                AddBreakMenu(add: { kind in
                    withAnimation(Theme.quick) { edit { $0.addBreaks(kind) } }
                }, atEnd: { kind in
                    withAnimation(Theme.quick) { edit { $0.append(.rest(kind, seconds: TimeBlock.breakLength(kind))) } }
                })
            }
            .padding(.top, 8)

            Text(hint(d, canSave: canSave))
                .font(.system(size: 11))
                .foregroundStyle(canSave && clash(d) == nil ? Theme.tertiaryText : Theme.accent)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)

            HStack(spacing: 6) {
                Button("Delete") {
                    ui.deleteSaved(d.original, settings: settings)
                    if ui.blockDraft == nil { actions.releaseFocus() }
                }
                .buttonStyle(PillButtonStyle(destructive: true))
                .help("Delete this saved session. You can undo it for a few seconds.")
                Spacer()
                Button("Cancel") { close() }
                    .buttonStyle(PillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Save changes") { save() }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .opacity(canSave ? 1 : 0.45)
                    .guideAnchor("saved.save")
            }
            .padding(.top, 12)
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
        .guideAnchor("saved.editor")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Edit saved session \(d.original)")
    }

    /// One time block: drag to reorder, a name you can type over (or the
    /// break's kind), − / + length, and the ⋯ menu.
    private func row(_ i: Int, _ step: TimeBlock, count: Int) -> some View {
        HStack(spacing: 5) {
            ReorderGrip(index: i, pitch: 25, range: 0...max(0, count - 1), drag: $rowDrag, ui: ui,
                        zone: "saved-grip-\(i)") { from, to in
                edit { $0.moveBlock(from: from, to: to) }
            }
            if step.isBreak {
                BreakKindMenu(kind: step.breakKind,
                              pick: { kind in edit { if $0.indices.contains(i) { $0[i] = .rest(kind, seconds: $0[i].seconds) } } },
                              makeWork: { edit { $0.apply(.makeWork, at: i) } })
                Spacer(minLength: 0)
            } else {
                TextField("Name", text: Binding(
                    get: { ui.savedDraft.flatMap { $0.steps.indices.contains(i) ? $0.steps[i].name : nil } ?? "" },
                    set: { v in if ui.savedDraft?.steps.indices.contains(i) == true { ui.savedDraft?.steps[i].name = v } }
                ))
                .noWindowDrag("saved-step-\(i)", ui)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.control))
            }
            Button("−") { resize(i, by: -ui.nudgeStep) }
                .buttonStyle(PillButtonStyle(square: true))
                .help("\(ui.nudgeStep) min shorter")
                .accessibilityLabel("\(ui.nudgeStep) minutes shorter")
            Text(TimeFormatter.compact(step.seconds))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.secondaryText)
                .frame(minWidth: 40)
            Button("+") { resize(i, by: ui.nudgeStep) }
                .buttonStyle(PillButtonStyle(square: true))
                .help("\(ui.nudgeStep) min longer")
                .accessibilityLabel("\(ui.nudgeStep) minutes longer")
            BlockRowMenu(canMoveUp: i > 0, canMoveDown: i < count - 1, isBreak: step.isBreak) { e in
                withAnimation(Theme.quick) { edit { $0.apply(e, at: i) } }
            }
        }
        .frame(height: 22)
        .dragLift(i, rowDrag)
    }

    /// Another saved session already has the new name: saving replaces it.
    private func clash(_ d: WidgetUIState.SavedDraft) -> String? {
        let key = d.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, key != d.original.lowercased() else { return nil }
        return settings.savedSessions.first { $0.id == key }?.name
    }

    private func hint(_ d: WidgetUIState.SavedDraft, canSave: Bool) -> String {
        if d.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give it a name to save it." }
        if d.steps.count < 2 { return "A saved session needs at least two blocks." }
        if let other = clash(d) { return "You already have a saved session called “\(other)”. Saving replaces it." }
        return "Changes apply the next time you start it. A session that's running now keeps its blocks."
    }

    private func edit(_ body: (inout [TimeBlock]) -> Void) {
        guard var d = ui.savedDraft else { return }
        body(&d.steps)
        ui.savedDraft = d
    }

    private func resize(_ i: Int, by minutes: Int) {
        edit { steps in
            guard steps.indices.contains(i) else { return }
            steps[i].seconds = max(60, steps[i].seconds + TimeInterval(minutes * 60))
        }
    }

    private func save() {
        ui.saveSavedDraft(settings: settings)
        if ui.blockDraft == nil { actions.releaseFocus() }
    }

    private func close() {
        ui.savedDraft = nil
        if ui.blockDraft == nil { actions.releaseFocus() }
    }
}

// MARK: - Save prompts

/// "Save these changes to “Morning startup”?": after you change a saved
/// session while it runs. In the session list, and on the Session complete
/// card if it's still waiting for an answer.
struct SaveChangesRow: View {
    let name: String
    let scale: CGFloat
    let keep: () -> Void
    let skip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("Save these changes to “\(name)”?")
                    .font(.system(size: 12 * min(scale, 1.15), weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 5) {
                Button("Save changes", action: keep)
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .help("Next time, “\(name)” starts with these blocks")
                Button("Just this time", action: skip)
                    .buttonStyle(PillButtonStyle())
                    .help("Keep the saved version as it was")
            }
            .padding(.leading, 16)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.13)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Save these changes to \(name)?")
    }
}

/// The Session complete card's last line: offer to save a session you typed
/// or planned, or say where it went once saved.
struct SaveOfferRow: View {
    let saved: Bool
    let scale: CGFloat
    let save: () -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text(saved ? "Saved. It's in the menu under Saved Sessions." : "Keep it for next time?")
                .font(.system(size: 11.5 * min(scale, 1.15)))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if saved {
                Button("Edit", action: edit)
                    .buttonStyle(PillButtonStyle())
                    .help("Rename it or change its blocks")
            } else {
                Button("Save session", action: save)
                    .buttonStyle(PillButtonStyle())
                    .help("Keep it under Saved Sessions, to start in one click or use for a routine")
                    .guideAnchor("card.saveSession")
            }
        }
        .padding(.top, 10)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}
