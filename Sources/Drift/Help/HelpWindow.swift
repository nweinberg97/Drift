import AppKit
import DriftCore
import SwiftUI

/// Help: type a question in your own words and get the exact steps.
/// Answered on this Mac from Temro's help center; nothing is sent anywhere.
@MainActor
final class HelpWindowController {
    private var window: NSWindow?
    /// Loaded the first time Help opens, then kept.
    private var engine: HelpEngine?
    private var loaded = false

    func show() {
        if !loaded {
            engine = HelpEngine()
            loaded = true
        }
        if window == nil {
            let hosting = NSHostingController(rootView: HelpView(engine: engine, close: { [weak self] in self?.window?.close() }))
            let window = NSWindow(contentViewController: hosting)
            window.title = "\(AppInfo.name) Help"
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

struct HelpView: View {
    let engine: HelpEngine?
    let close: () -> Void

    @State private var query: String
    @State private var answer: HelpAnswer?
    @State private var pending: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool

    /// `question` fills the field and answers it right away (used for snapshots).
    init(engine: HelpEngine?, question: String = "", close: @escaping () -> Void = {}) {
        self.engine = engine
        self.close = close
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        _query = State(initialValue: question)
        _answer = State(initialValue: trimmed.isEmpty ? nil : engine?.answer(trimmed))
    }

    private var supportURL: URL { engine?.supportURL ?? AppInfo.supportURL }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            searchField
                .padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let answer {
                        HelpAnswerCard(answer: answer, ask: pick)
                    } else {
                        starters
                    }
                }
                .padding(.top, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 260, maxHeight: 440)
            footer
        }
        .padding(.horizontal, 26)
        .padding(.top, 30)
        .padding(.bottom, 18)
        .frame(width: 540)
        .onAppear { fieldFocused = true }
        .onExitCommand(perform: close)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "questionmark.bubble.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.12)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(AppInfo.name) Help")
                    .font(.system(size: 18, weight: .semibold))
                Text(engine?.greeting ?? "Ask anything about \(AppInfo.name), in your own words.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("How do I…"))
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($fieldFocused)
                .onSubmit { answerNow(query) }
                .accessibilityLabel("Ask a question")
            if !query.isEmpty {
                Button {
                    query = ""
                    answer = nil
                    fieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .help("Clear")
                .accessibilityLabel("Clear the question")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(fieldFocused ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1)
        )
        .onChange(of: query) { value in
            // Answer as you type, once you pause.
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                answerNow(value)
            }
        }
    }

    private var starters: some View {
        VStack(alignment: .leading, spacing: 6) {
            HelpAskingTips()
                .padding(.bottom, 12)
            Text("Try asking")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)
            ForEach(HelpView.popular, id: \.self) { question in
                HelpSuggestionRow(text: question) { pick(question) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.system(size: 10))
                .accessibilityHidden(true)
            Text("Answered on this Mac. Nothing you type leaves it.")
            Spacer()
            Link("Support page", destination: supportURL)
                .foregroundStyle(Theme.accent)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.top, 14)
    }

    /// Questions people ask first, each one checked by the help tests.
    static let popular = [
        "How do I start a timer?",
        "How do I hide or show the widget?",
        "How do I add a break to a session?",
        "How do I save a session?",
        "How do I make a routine?",
        "Can Pomodoro breaks be stretches?",
        "How do I open Temro at login?",
    ]

    /// A tapped question: put it in the field and answer it.
    private func pick(_ question: String) {
        query = question
        answerNow(question)
    }

    private func answerNow(_ question: String) {
        pending?.cancel()
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            answer = nil
            return
        }
        answer = engine?.answer(trimmed) ?? HelpAnswer(
            kind: .unresolved, topic: "", match: "none", title: nil,
            text: "Help couldn't load. The support page has every answer.",
            steps: [], suggestions: [], supportURL: AppInfo.supportURL, isHandoff: false
        )
    }
}

/// One answer: a how-to with numbered steps, a fix, a plain answer, or close questions to try.
private struct HelpAnswerCard: View {
    let answer: HelpAnswer
    let ask: (String) -> Void

    private var symbol: String {
        switch answer.kind {
        case .workflow: return "list.number"
        case .troubleshooting: return "wrench.and.screwdriver"
        case .answer: return "info.circle"
        case .unresolved: return answer.isHandoff ? "person.crop.circle.badge.questionmark" : "magnifyingglass"
        }
    }

    private var heading: String {
        if let title = answer.title { return title }
        if answer.isAnswered { return answer.plainTopic }
        return answer.isHandoff ? "This one needs a person" : "Try asking it another way"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text(heading)
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if answer.kind == .workflow, !answer.steps.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(answer.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(Theme.accent.opacity(0.13)))
                                .accessibilityHidden(true)
                            Text(step)
                                .font(.system(size: 13.5))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Step \(index + 1): \(step)")
                    }
                }
            } else if !answer.isAnswered, !answer.isHandoff {
                // A miss: show how to ask so the next try lands.
                Text("Help knows \(AppInfo.name), so ask about something in it. Start with what you want to do, or say what went wrong.")
                    .font(.system(size: 13.5))
                    .fixedSize(horizontal: false, vertical: true)
                HelpAskingTips(compact: true)
            } else {
                Text(answer.text)
                    .font(.system(size: 13.5))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if answer.isHandoff, let url = answer.supportURL {
                Link(destination: url) {
                    Label("Open the support page", systemImage: "arrow.up.right.square")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(Theme.accent)
            }

            if !answer.isAnswered, !answer.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Did you mean")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    ForEach(answer.suggestions, id: \.self) { question in
                        HelpSuggestionRow(text: question) { ask(question) }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.control))
    }
}

private struct HelpSuggestionRow: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.left")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.accent : Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering ? Theme.controlHover : Theme.control)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// How to ask so Help finds the answer: a goal, a problem, or a part of the app.
private struct HelpAskingTips: View {
    var compact = false

    private struct Tip: Identifiable {
        let symbol: String
        let lead: String
        let example: String
        var id: String { lead }
    }

    private static let tips = [
        Tip(symbol: "hand.point.right", lead: "Say what you want to do", example: "How do I add a break to a session?"),
        Tip(symbol: "exclamationmark.bubble", lead: "Or what went wrong", example: "My routine didn't start"),
        Tip(symbol: "square.grid.2x2", lead: "Name the part", example: "timer, widget, launcher, session, break, routine"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            if !compact {
                Text("How to ask")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            ForEach(Self.tips) { tip in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: tip.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    (Text(tip.lead).fontWeight(.medium) + Text(": ") + Text(tip.example).foregroundColor(Theme.secondaryText))
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(compact ? 0 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(compact ? Color.clear : Theme.accent.opacity(0.06))
        )
    }
}
