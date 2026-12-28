#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore

/// One answer from Temro's offline help.
public struct HelpAnswer: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case workflow, answer, troubleshooting, unresolved
    }

    public let kind: Kind
    /// What the question matched, like "Hide the widget" or "Troubleshooting: …".
    public let topic: String
    /// How it matched: workflow, error, term, limit, concept, chunk, handoff or none.
    public let match: String
    /// The how-to's title, when the answer is a how-to.
    public let title: String?
    public let text: String
    public let steps: [String]
    /// For each step, the control Help points at (an id in help/temro-targets.json).
    public let targets: [String]
    /// Close questions to offer when nothing matched.
    public let suggestions: [String]
    public let supportURL: URL?
    /// The question needs a person (a bug, a refund).
    public let isHandoff: Bool

    public init(kind: Kind, topic: String, match: String, title: String?, text: String,
                steps: [String], targets: [String] = [], suggestions: [String], supportURL: URL?, isHandoff: Bool) {
        self.kind = kind
        self.topic = topic
        self.match = match
        self.title = title
        self.text = text
        self.steps = steps
        self.targets = targets
        self.suggestions = suggestions
        self.supportURL = supportURL
        self.isHandoff = isHandoff
    }

    /// True when help found something specific to show.
    public var isAnswered: Bool { kind != .unresolved && match != "none" }

    /// Every step names a control Help can point at, so "Show me" works.
    public var canShow: Bool { kind == .workflow && !steps.isEmpty && targets.count == steps.count && !targets.contains("") }

    /// The topic without its section prefix: "Troubleshooting: Voice doesn't hear me" → "Voice doesn't hear me".
    public var plainTopic: String {
        let prefixes = ["How to ", "Troubleshooting: ", "Feature: ", "Overview: ", "Not available: "]
        var t = topic
        for prefix in prefixes where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
            break
        }
        guard let first = t.first else { return t }
        return first.uppercased() + t.dropFirst()
    }
}

/// Where a step's control lives, from help/temro-targets.json.
public struct HelpTarget: Decodable, Equatable, Sendable {
    /// keys, menubar, widget, widgetHover, widgetOpen, dial, break, launcher, planner, settings, breaks, help
    public let place: String
    /// What it's called, or the keys to press ("⌥ T").
    public let say: String
    /// What has to happen first for it to show.
    public let needs: String?
    /// What you'll see once you've done it; Show me demonstrates, then says this.
    public let shows: String?

    public init(place: String, say: String, needs: String?, shows: String? = nil) {
        self.place = place
        self.say = say
        self.needs = needs
        self.shows = shows
    }
}

/// Help's home: common questions and features to browse.
public struct HelpBrowse: Decodable, Equatable, Sendable {
    public struct Group: Decodable, Equatable, Sendable, Identifiable {
        public let name: String
        public let symbol: String
        /// How-to titles.
        public let items: [String]
        /// Problem titles.
        public let problems: [String]
        public var id: String { name }
        public var count: Int { items.count + problems.count }
    }

    public let popular: [String]
    public let groups: [Group]

    public static let empty = HelpBrowse(popular: [], groups: [])

    public init(popular: [String], groups: [Group]) {
        self.popular = popular
        self.groups = groups
    }
}

/// Temro's help center, answered on this Mac: the Navoro engine running in
/// JavaScriptCore over a knowledge pack built from help/temro-help.md.
/// Nothing is sent anywhere. Use one instance from one thread (the main thread).
public final class HelpEngine {
    public let greeting: String
    /// Questions to offer before anything is typed.
    public let starters: [String]
    public let supportURL: URL?
    public let browse: HelpBrowse
    public let targets: [String: HelpTarget]

    private let context: JSContext
    private let askFunction: JSValue
    private let topicFunction: JSValue

    private struct Meta: Decodable {
        let greeting: String
        let suggestions: [String]
        let supportUrl: String?
        let browse: HelpBrowse?
        let targets: [String: HelpTarget]?
    }

    private struct Raw: Decodable {
        let kind: String
        let topic: String
        let match: String
        let title: String?
        let text: String
        let steps: [String]
        let targets: [String]?
        let suggestions: [String]
        let supportUrl: String?
        let handoff: Bool
    }

    /// Nil only if the bundled engine or pack can't load, which the tests rule out.
    public init?() {
        guard let engineData = Data(base64Encoded: HelpBundle.engine),
              let engine = String(data: engineData, encoding: .utf8),
              let packData = Data(base64Encoded: HelpBundle.pack),
              let pack = String(data: packData, encoding: .utf8),
              let context = JSContext() else { return nil }
        context.name = "Temro Help"
        _ = context.evaluateScript(engine)
        guard context.exception == nil,
              let help = context.objectForKeyedSubscript("TemroHelp"),
              help.isObject,
              let load = help.objectForKeyedSubscript("load"),
              let ask = help.objectForKeyedSubscript("ask"),
              let topic = help.objectForKeyedSubscript("topic"), topic.isObject,
              let info = load.call(withArguments: [pack])?.toString(),
              context.exception == nil,
              let infoData = info.data(using: .utf8),
              let meta = try? JSONDecoder().decode(Meta.self, from: infoData) else { return nil }
        self.context = context
        self.askFunction = ask
        self.topicFunction = topic
        self.browse = meta.browse ?? .empty
        self.targets = meta.targets ?? [:]
        self.greeting = meta.greeting
        self.starters = meta.suggestions
        self.supportURL = meta.supportUrl.flatMap { URL(string: $0) }
    }

    /// Answers a typed question. Never throws: anything unexpected comes back unresolved.
    public func answer(_ question: String) -> HelpAnswer {
        run(askFunction, question)
    }

    /// A how-to or problem by its exact title, from Browse.
    public func topic(_ title: String) -> HelpAnswer {
        run(topicFunction, title)
    }

    private func run(_ function: JSValue, _ question: String) -> HelpAnswer {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        context.exception = nil
        guard !trimmed.isEmpty,
              let json = function.call(withArguments: [String(trimmed.prefix(500))])?.toString(),
              context.exception == nil,
              let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode(Raw.self, from: data) else {
            return HelpAnswer(
                kind: .unresolved, topic: "", match: "none", title: nil,
                text: "Ask about any part of Temro, in your own words.",
                steps: [], suggestions: starters, supportURL: supportURL, isHandoff: false
            )
        }
        return HelpAnswer(
            kind: HelpAnswer.Kind(rawValue: raw.kind) ?? .unresolved,
            topic: raw.topic,
            match: raw.match,
            title: raw.title,
            text: raw.text,
            steps: raw.steps,
            targets: raw.targets ?? [],
            suggestions: raw.suggestions,
            supportURL: raw.supportUrl.flatMap { URL(string: $0) } ?? supportURL,
            isHandoff: raw.handoff
        )
    }
}
#endif
