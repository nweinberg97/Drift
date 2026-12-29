import Foundation

/// A bug report, written up as a clean email for the person who reads it.
/// It lives only while Help is open: nothing is saved, and nothing is sent
/// until the person presses Send in their own mail app.
public struct BugReport: Equatable, Sendable {
    /// The part of Temro that isn't working.
    public enum Area: String, CaseIterable, Identifiable, Sendable {
        case timers, launcher, widget, sessions, planning, breaks, pomodoro
        case focusSounds, voice, shortcuts, settings, help, purchase, other

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .timers: return "Timers"
            case .launcher: return "Launcher"
            case .widget: return "The widget"
            case .sessions: return "Sessions"
            case .planning: return "Planning and routines"
            case .breaks: return "Breaks"
            case .pomodoro: return "Pomodoro"
            case .focusSounds: return "Focus sounds"
            case .voice: return "Voice"
            case .shortcuts: return "Shortcuts"
            case .settings: return "Settings"
            case .help: return "Help"
            case .purchase: return "Purchase"
            case .other: return "Something else"
            }
        }

        /// An SF Symbol for the picker.
        public var symbol: String {
            switch self {
            case .timers: return "timer"
            case .launcher: return "command"
            case .widget: return "rectangle.topthird.inset.filled"
            case .sessions: return "list.bullet.rectangle"
            case .planning: return "calendar"
            case .breaks: return "figure.walk"
            case .pomodoro: return "arrow.triangle.2.circlepath"
            case .focusSounds: return "headphones"
            case .voice: return "mic"
            case .shortcuts: return "keyboard"
            case .settings: return "gearshape"
            case .help: return "questionmark.bubble"
            case .purchase: return "creditcard"
            case .other: return "ellipsis.circle"
            }
        }
    }

    public enum Frequency: String, CaseIterable, Identifiable, Sendable {
        case always, sometimes, once
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .always: return "Every time"
            case .sometimes: return "Sometimes"
            case .once: return "Once"
            }
        }
    }

    /// Where reports go, filled into the draft's To line. You still press Send.
    public static let recipient: String? = "team@forthventures.ca"
    public static let recipientPlaceholder = "[email will be added shortly]"

    public var area: Area?
    public var happened = ""
    public var expected = ""
    public var frequency: Frequency = .always
    /// The screenshot's file name, if one is attached.
    public var screenshotName: String?

    public init(area: Area? = nil, happened: String = "", expected: String = "",
                frequency: Frequency = .always, screenshotName: String? = nil) {
        self.area = area
        self.happened = happened
        self.expected = expected
        self.frequency = frequency
        self.screenshotName = screenshotName
    }

    /// Enough to send: a part of Temro and a few words about what happened.
    public var isReady: Bool { area != nil && !Self.clean(happened).isEmpty }

    /// "Temro bug: The widget, the clock froze after I paused it"
    public func subject(app: String = "Temro") -> String {
        let part = area?.title ?? "Something"
        let gist = Self.clean(happened).components(separatedBy: .newlines).first ?? ""
        guard !gist.isEmpty else { return "\(app) bug: \(part)" }
        let short = gist.count > 60 ? String(gist.prefix(57)).trimmingCharacters(in: .whitespaces) + "…" : gist
        return "\(app) bug: \(part), \(Self.lowerFirst(short))"
    }

    /// The email, laid out so it reads at a glance.
    public func body(app: String = "Temro", version: String, system: String) -> String {
        let expectedText = Self.clean(expected)
        var lines = [
            "Part of \(app): \(area?.title ?? "Not chosen")",
            "How often: \(frequency.title)",
            "",
            "What happened:",
            Self.clean(happened).isEmpty ? "Not described" : Self.clean(happened),
            "",
            "What I expected:",
            expectedText.isEmpty ? "Not given" : expectedText,
            "",
            "Screenshot: \(screenshotName.map { "attached (\($0))" } ?? "none")",
            "",
            "\(app) version: \(version)",
            "Mac: \(system)",
        ]
        lines.append("")
        lines.append("Sent from \(app) Help. Nothing else about this Mac is included.")
        return lines.joined(separator: "\n")
    }

    /// A mailto: link, for when the mail app can't take an attachment.
    public func mailto(app: String = "Temro", version: String, system: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = Self.recipient ?? ""
        parts.queryItems = [
            URLQueryItem(name: "subject", value: subject(app: app)),
            URLQueryItem(name: "body", value: body(app: app, version: version, system: system)),
        ]
        // URLComponents leaves "+" alone, which mail apps read as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func lowerFirst(_ s: String) -> String {
        guard let first = s.first else { return s }
        // Keep "I" and words in capitals ("UI", "Pomodoro" stays as typed after the first letter).
        if s.hasPrefix("I ") || s == "I" { return s }
        let second = s.dropFirst().first
        if let second, second.isUppercase { return s }
        return first.lowercased() + s.dropFirst()
    }
}
