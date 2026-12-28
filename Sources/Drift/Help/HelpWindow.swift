import AppKit
import DriftCore
import SwiftUI

/// Where you are in Help, so Back always works (and survives a walkthrough).
/// Used only from the main thread (SwiftUI and the Help window).
final class HelpModel: ObservableObject {
    enum Page: Equatable {
        case home
        case group(String)
        case answer(HelpAnswer)
        case report
    }

    @Published private(set) var stack: [Page] = [.home]
    @Published var query = ""
    /// The bug report being written. Only in memory, and cleared once the
    /// draft opens or you leave Help's home.
    @Published var report = BugReport()
    @Published private(set) var screenshot: URL?
    @Published private(set) var reportOpened = false

    var page: Page { stack.last ?? .home }
    var canGoBack: Bool { stack.count > 1 }

    func push(_ page: Page) {
        if stack.last != page { stack.append(page) }
    }

    func back() {
        if stack.count > 1 { stack.removeLast() }
    }

    func home() {
        stack = [.home]
        query = ""
        clearReport()
    }

    func startReport() {
        reportOpened = false
        push(.report)
    }

    func setScreenshot(_ url: URL?) {
        screenshot = url
        report.screenshotName = url?.lastPathComponent
    }

    /// The draft is in the mail app: forget everything.
    func finishReport() {
        clearReport()
        reportOpened = true
    }

    func clearReport() {
        report = BugReport()
        screenshot = nil
        reportOpened = false
    }
}

/// Help: ask in your own words or browse by feature, then "Show me" circles
/// each control on screen. Answered on this Mac; nothing is sent anywhere.
@MainActor
final class HelpWindowController {
    private var window: NSWindow?
    private var engine: HelpEngine?
    private var loaded = false
    private let model = HelpModel()
    let guide = GuideController()

    /// Loads the help center once; the walkthrough needs its targets too.
    func load() -> HelpEngine? {
        if !loaded {
            engine = HelpEngine()
            guide.targets = engine?.targets ?? [:]
            loaded = true
        }
        return engine
    }

    func show() {
        let engine = load()
        if window == nil {
            let view = HelpView(engine: engine, model: model, guide: guide, close: { [weak self] in self?.window?.close() })
            let hosting = NSHostingController(rootView: view)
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

    /// Out of the way while "Show me" points at things; back when it's done.
    func hide() {
        window?.orderOut(nil)
    }
}

struct HelpView: View {
    let engine: HelpEngine?
    @ObservedObject var model: HelpModel
    let guide: GuideController?
    let close: () -> Void
    @FocusState private var fieldFocused: Bool

    /// `question` or `group` opens straight onto that page (for snapshots).
    init(engine: HelpEngine?, model: HelpModel? = nil, guide: GuideController? = nil,
         question: String = "", group: String? = nil, report: BugReport? = nil,
         close: @escaping () -> Void = {}) {
        self.engine = engine
        let m = model ?? HelpModel()
        if model == nil {
            if let report { m.report = report; m.push(.report) }
            if let group { m.push(.group(group)) }
            let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty, let engine { m.query = question; m.push(.answer(engine.answer(q))) }
        }
        self.model = m
        self.guide = guide
        self.close = close
    }

    private var supportURL: URL { engine?.supportURL ?? AppInfo.supportURL }
    private var browse: HelpBrowse { engine?.browse ?? .empty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
                .padding(.horizontal, 20)
                .padding(.top, 30)
                .padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch model.page {
                    case .home: home
                    case .group(let name): groupPage(name)
                    case .answer(let answer): answerPage(answer)
                    case .report: BugReportPage(model: model)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 340, maxHeight: 520)
            Divider()
            askBar
                .padding(.horizontal, 20)
                .padding(.top, 12)
            footer
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 14)
        }
        .frame(width: 480)
        .onExitCommand(perform: close)
    }

    // MARK: Top bar: Back, where you are, Home

    private var topBar: some View {
        HStack(spacing: 10) {
            if model.canGoBack {
                Button { model.back() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        Text("Back")
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut("[", modifiers: .command)
                .help("Back (⌘[)")
                .guideAnchor("help.back")
            } else {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.accent.opacity(0.12)))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(pageTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Text("Ask or browse; it can show you how")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.canGoBack {
                Button { model.home() } label: { Image(systemName: "house") }
                    .buttonStyle(IconButtonStyle(size: 26))
                    .help("All help")
                    .accessibilityLabel("Help home")
            }
        }
    }

    private var pageTitle: String {
        switch model.page {
        case .home: return "\(AppInfo.name) Help"
        case .group(let name): return name
        case .answer(let a): return a.title ?? (a.isAnswered ? a.plainTopic : "Help")
        case .report: return "Report a bug"
        }
    }

    // MARK: Home: common questions, then every feature

    private var home: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stuck on something in \(AppInfo.name)? Ask, and I'll show you how.")
                .font(.system(size: 14))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(browse.popular, id: \.self) { question in
                    Button { ask(question) } label: { Text(question) }
                        .buttonStyle(HelpPillStyle())
                }
            }
            Text("Or browse by feature")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(browse.groups) { group in
                    Button { model.push(.group(group.name)) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: group.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 18)
                            Text(group.name)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(group.count)")
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.secondaryText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Theme.control))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HelpTileStyle())
                    .accessibilityLabel("\(group.name), \(group.count) answers")
                }
            }
            HelpAskingTips()
                .padding(.top, 14)
            Button { model.startReport() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "ladybug")
                        .foregroundStyle(Theme.accent)
                    Text("Something not working? ")
                        .foregroundColor(Theme.secondaryText)
                    + Text("Report a bug").foregroundColor(Theme.accent).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(HelpTileStyle())
            .padding(.top, 6)
        }
    }

    // MARK: One feature: its how-tos and common problems

    private func groupPage(_ name: String) -> some View {
        let group = browse.groups.first { $0.name == name }
        return VStack(alignment: .leading, spacing: 6) {
            if let group {
                Text("How to")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(group.items, id: \.self) { title in
                    HelpSuggestionRow(text: title) { open(title) }
                }
                if !group.problems.isEmpty {
                    Text("If something's not working")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 10)
                    ForEach(group.problems, id: \.self) { title in
                        HelpSuggestionRow(text: title) { open(title) }
                    }
                }
            }
        }
    }

    // MARK: An answer, with Show me

    @MainActor
    private func answerPage(_ answer: HelpAnswer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HelpAnswerCard(answer: answer, ask: ask)
            if answer.canShow {
                Button { showMe(answer) } label: {
                    Label("Show me on screen", systemImage: "hand.point.up.left.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .help("Temro opens the right place and circles each control, step by step")
                .guideAnchor("help.showMe")
            }
            if answer.title == "Report a bug" || answer.isHandoff || !answer.isAnswered {
                Button { model.startReport() } label: {
                    Label(answer.title == "Report a bug" ? "Start a bug report" : "Report a bug instead",
                          systemImage: "ladybug")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(prominent: answer.title == "Report a bug"))
            }
            if answer.isHandoff || !answer.isAnswered {
                Link(destination: supportURL) {
                    Label("Open the support page", systemImage: "arrow.up.right.square")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(Theme.accent)
            }
        }
    }

    // MARK: Ask

    private var askBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("", text: $model.query, prompt: Text("Ask how to do something…"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($fieldFocused)
                    .onSubmit { ask(model.query) }
                    .accessibilityLabel("Ask a question")
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(fieldFocused ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1)
            )
            .guideAnchor("help.ask")
            Button("Ask") { ask(model.query) }
                .buttonStyle(PillButtonStyle(prominent: true))
                .disabled(model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.system(size: 10))
                .accessibilityHidden(true)
            Text("Nothing you type leaves this Mac.")
                .lineLimit(1)
            Spacer()
            Button("Report a bug") { model.startReport() }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .guideAnchor("help.report")
            Link("Support page", destination: supportURL)
                .foregroundStyle(Theme.accent)
                .guideAnchor("help.support")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
    }

    // MARK: Actions

    private func ask(_ question: String) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.query = trimmed
        model.push(.answer(engine?.answer(trimmed) ?? HelpView.unavailable))
    }

    private func open(_ title: String) {
        model.push(.answer(engine?.topic(title) ?? HelpView.unavailable))
    }

    @MainActor
    private func showMe(_ answer: HelpAnswer) {
        guard let guide, answer.canShow else { return }
        let steps = zip(answer.steps, answer.targets).map { GuideStep(instruction: $0.0, target: $0.1) }
        guide.start(title: answer.title ?? answer.plainTopic, steps: steps)
    }

    static let unavailable = HelpAnswer(
        kind: .unresolved, topic: "", match: "none", title: nil,
        text: "Help couldn't load. The support page has every answer.",
        steps: [], suggestions: [], supportURL: AppInfo.supportURL, isHandoff: false
    )
}

/// A common question, as a rounded pill (like Sedi's).
private struct HelpPillStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(Theme.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(hovering || configuration.isPressed ? Theme.controlHover : Color.clear))
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

/// A feature tile in Browse.
private struct HelpTileStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovering || configuration.isPressed ? Theme.controlHover : Theme.control)
            )
            .onHover { hovering = $0 }
    }
}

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
