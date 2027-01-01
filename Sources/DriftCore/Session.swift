import Foundation

/// One piece of a session: "Inbox, 10 minutes".
public struct TimeBlock: Codable, Equatable, Sendable {
    public var name: String
    public var seconds: TimeInterval
    /// Extra time added to this block so far (for the grace period).
    public var extra: TimeInterval
    /// A break rather than work ("move 3m", "break 5m").
    public var isBreak: Bool
    /// The kind of break, when you said one; nil lets Temro pick from your plan.
    public var breakKind: BreakKind?
    /// The activity chosen for this break once it starts ("Side bends").
    public var activity: String?

    public init(name: String, seconds: TimeInterval, extra: TimeInterval = 0,
                isBreak: Bool = false, breakKind: BreakKind? = nil, activity: String? = nil) {
        self.name = name
        self.seconds = seconds
        self.extra = extra
        self.isBreak = isBreak || breakKind != nil
        self.breakKind = breakKind
        self.activity = activity
    }

    /// Sessions saved before breaks existed have none of the break fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        seconds = try c.decode(TimeInterval.self, forKey: .seconds)
        extra = try c.decodeIfPresent(TimeInterval.self, forKey: .extra) ?? 0
        breakKind = try c.decodeIfPresent(BreakKind.self, forKey: .breakKind)
        isBreak = try c.decodeIfPresent(Bool.self, forKey: .isBreak) ?? (breakKind != nil)
        activity = try c.decodeIfPresent(String.self, forKey: .activity)
    }

    /// The same plan: names, lengths and breaks, in the same order. Extra time
    /// and the activity picked on the day don't count.
    public static func samePlan(_ a: [TimeBlock], _ b: [TimeBlock]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy {
            $0.name == $1.name && $0.seconds == $1.seconds && $0.isBreak == $1.isBreak && $0.breakKind == $1.breakKind
        }
    }

    /// A break of `kind` (or one Temro picks, when nil).
    public static func rest(_ kind: BreakKind?, seconds: TimeInterval) -> TimeBlock {
        TimeBlock(name: kind.map { "\($0.title) break" } ?? "Break", seconds: seconds, isBreak: true, breakKind: kind)
    }

    /// How long a break added with one click lasts: a minute. Change it on the break with −1 / +1.
    public static func breakLength(_ kind: BreakKind?) -> TimeInterval { 60 }
}

/// What a time block's ⋯ menu can do, in the planner and in a running session.
public enum BlockEdit: Equatable, Sendable {
    case breakAfter(BreakKind?)
    case blockAfter
    case moveUp
    case moveDown
    case makeWork
    case delete
}

extension Array where Element == TimeBlock {
    /// Applies a ⋯ menu choice to the block at `i`.
    public mutating func apply(_ edit: BlockEdit, at i: Int) {
        guard indices.contains(i) else { return }
        switch edit {
        case let .breakAfter(kind):
            insert(.rest(kind, seconds: TimeBlock.breakLength(kind)), at: i + 1)
        case .blockAfter:
            insert(TimeBlock(name: "New block", seconds: 900), at: i + 1)
        case .moveUp:
            moveBlock(at: i, by: -1)
        case .moveDown:
            moveBlock(at: i, by: 1)
        case .makeWork:
            self[i] = TimeBlock(name: "New block", seconds: self[i].seconds)
        case .delete:
            remove(at: i)
        }
    }

    /// Puts a break of `kind` in every gap between two work blocks, from the
    /// gap after index `start` on. Gaps that already hold a break are left alone.
    /// Returns how many breaks went in.
    @discardableResult
    public mutating func insertBreaksBetween(_ kind: BreakKind?, after start: Int = 0) -> Int {
        guard count > 1 else { return 0 }
        var added = 0
        var i = count - 2
        while i >= Swift.max(0, start) {
            if !self[i].isBreak, !self[i + 1].isBreak {
                insert(.rest(kind, seconds: TimeBlock.breakLength(kind)), at: i + 1)
                added += 1
            }
            i -= 1
        }
        return added
    }

    /// "+ Add a break": one in every gap between work blocks from `start` on;
    /// when there are no gaps left, one at the end. Returns how many went in.
    @discardableResult
    public mutating func addBreaks(_ kind: BreakKind?, after start: Int = 0) -> Int {
        let added = insertBreaksBetween(kind, after: start)
        if added > 0 { return added }
        append(.rest(kind, seconds: TimeBlock.breakLength(kind)))
        return 1
    }

    /// The planner's "+ Add a break": the breaks go in, and the session stays
    /// as long as you set it. Their minutes come out of the work blocks, a
    /// minute at a time from the longest, never leaving one under a minute.
    @discardableResult
    public mutating func addBreaksKeepingLength(_ kind: BreakKind?, atEnd: Bool = false) -> Int {
        let total = reduce(0) { $0 + $1.seconds }
        let added: Int
        if atEnd {
            append(.rest(kind, seconds: TimeBlock.breakLength(kind)))
            added = 1
        } else {
            added = addBreaks(kind)
        }
        fit(to: total)
        return added
    }

    /// Trims work blocks, a minute at a time from the longest, until the whole
    /// session fits `total` again (or nothing more can give).
    public mutating func fit(to total: TimeInterval) {
        var excess = reduce(0) { $0 + $1.seconds } - total
        while excess > 0 {
            guard let i = indices.filter({ !self[$0].isBreak && self[$0].seconds > 60 })
                .max(by: { self[$0].seconds < self[$1].seconds }) else { break }
            let take = Swift.min(excess, 60, self[i].seconds - 60)
            self[i].seconds -= take
            excess -= take
        }
    }

    /// Moves the block at `from` to `to`, shifting the ones in between.
    public mutating func moveBlock(from: Int, to: Int) {
        guard indices.contains(from), indices.contains(to), from != to else { return }
        let block = remove(at: from)
        insert(block, at: to)
    }

    /// Swaps a block with its neighbour (`offset` -1 is up, +1 is down).
    /// Returns false when there's nowhere to go.
    @discardableResult
    public mutating func moveBlock(at i: Int, by offset: Int) -> Bool {
        let j = i + offset
        guard indices.contains(i), indices.contains(j), i != j else { return false }
        swapAt(i, j)
        return true
    }
}

/// The six kinds of guided break.
public enum BreakKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case move, workout, walk, hydrate, snack, breathe

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .move: return "Move"
        case .workout: return "Workout"
        case .walk: return "Walk"
        case .hydrate: return "Hydrate"
        case .snack: return "Snack"
        case .breathe: return "Breathe"
        }
    }

    /// Words that name this kind in typed text.
    static let words: [String: BreakKind] = [
        "move": .move, "movement": .move, "stretch": .move, "stretching": .move, "stretches": .move,
        "workout": .workout, "exercise": .workout, "exercises": .workout, "squats": .workout, "training": .workout,
        "walk": .walk, "walking": .walk, "stroll": .walk,
        "water": .hydrate, "hydrate": .hydrate, "hydration": .hydrate, "drink": .hydrate,
        "electrolyte": .hydrate, "electrolytes": .hydrate,
        "snack": .snack, "food": .snack, "eat": .snack,
        "breathe": .breathe, "breathing": .breathe, "breath": .breathe, "breathwork": .breathe,
    ]

    /// Reads a block's name: "move", "water break", "breathing" are breaks of
    /// a kind; "break", "rest", "coffee break" are breaks Temro fills in.
    /// Returns nil for ordinary work.
    public static func read(_ name: String) -> (kind: BreakKind?, name: String)? {
        var words = name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard !words.isEmpty else { return nil }
        let endsInBreak = ["break", "rest", "pause"].contains(words.last!)
        if endsInBreak { words.removeLast() }
        let filler: Set<String> = ["a", "an", "the", "short", "quick", "little", "of", "some", "glass", "get", "go", "for", "take", "grab", "have"]
        let meaningful = words.filter { !filler.contains($0) }
        let kinds = Set(meaningful.compactMap { Self.words[$0] })
        let allKnown = !meaningful.isEmpty && meaningful.allSatisfy { Self.words[$0] != nil }
        if allKnown && kinds.count == 1 {
            let kind = kinds.first!
            return (kind, "\(kind.title) break")
        }
        if endsInBreak {
            return (kinds.count == 1 ? kinds.first : nil, meaningful.isEmpty ? "Break" : name)
        }
        return nil
    }
}

/// What "Morning startup: inbox 10m, plan the day 10m, review calendar 5m"
/// means: a session of time blocks that run back to back, maybe at a set time.
public struct SessionSpec: Equatable {
    public var name: String
    public var steps: [TimeBlock]
    /// A length given for the whole session ("Morning startup 30m: …"), to check the blocks against.
    public var declared: TimeInterval?
    /// Set when it has a start time ("starting at 2pm"): plan it rather than start it.
    public var schedule: ScheduleSpec?
    /// Lengths and times of day in the text, for highlighting.
    public var lengthRanges: [Range<String.Index>]
    public var whenRanges: [Range<String.Index>]

    public var total: TimeInterval { steps.reduce(0) { $0 + $1.seconds } }
}

public enum SessionParser {
    public typealias Saved = (name: String, steps: [TimeBlock])

    private static let separator = try! NSRegularExpression(
        pattern: "\\s*(?:,|;|\\n|\\band then\\b|\\bthen\\b|\\bfollowed by\\b|\\bafter that\\b|\\+|→|->)\\s*",
        options: [.caseInsensitive])
    private static let preamble = try! NSRegularExpression(
        pattern: "^\\s*(?:and\\s+)?(?:then\\s+)?(?:after\\s+that\\s+)?(?:(?:i['’]?m|i\\s+am|i['’]?ll|i\\s+will|i\\s+want\\s+to|let['’]?s|we['’]?re)\\s+)?(?:(?:going\\s+to|gonna)\\s+)?(?:(?:do|doing|time\\s*box(?:ing)?|block(?:ing)?|spend|have|start(?:ing)?\\s+with)\\s+)?(?:my\\s+)?",
        options: [.caseInsensitive])
    private static let startWords = try! NSRegularExpression(
        pattern: "\\b(?:start(?:ing)?|begin(?:ning)?|kick off)\\s*(?=\\s*$|\\s{2,})",
        options: [.caseInsensitive])
    /// A colon that isn't part of a time like 1:30.
    private static let titleColon = try! NSRegularExpression(pattern: "(?<!\\d):(?!\\d)")
    private static let andSplit = try! NSRegularExpression(pattern: "\\s+and\\s+", options: [.caseInsensitive])
    private static let rangeWords = try! NSRegularExpression(pattern: "-|\\bto\\b|\\buntil\\b|\\btill\\b", options: [.caseInsensitive])

    /// True when the text lists more than one thing ("a, b", "a then b").
    public static func hasSeparator(_ text: String) -> Bool {
        separator.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// Reads a session. Needs at least two time blocks, or the name of a saved session.
    ///
    ///   "Morning startup: inbox 10m, plan the day 10m, review calendar 5m"
    ///   "10m writing, 20m editing, 30m reading"
    ///   "10m writing, 20m editing, starting at 2pm"
    ///   "morning startup, ten minutes of inbox, then ten minutes to plan the day"
    public static func parse(_ input: String, now: Date = Date(), calendar: Calendar = .current,
                             defaultDuration: TimeInterval = 1_500,
                             saved: (String) -> Saved? = { _ in nil }) -> SessionSpec? {
        let normalized = input.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "—", with: "-")
        let schedule = ScheduleParser.parse(input, now: now, calendar: calendar, defaultDuration: defaultDuration)
        let when = schedule?.whenRanges ?? []

        // Blank out the "when" words so they don't end up in block names.
        let masked = NSMutableString(string: normalized)
        if (normalized as NSString).length == (input as NSString).length {
            for r in when {
                let nr = NSRange(r, in: input)
                masked.replaceCharacters(in: nr, with: String(repeating: " ", count: nr.length))
            }
        }
        for m in startWords.matches(in: masked as String, range: NSRange(location: 0, length: masked.length)).reversed() {
            masked.replaceCharacters(in: m.range, with: String(repeating: " ", count: m.range.length))
        }
        let text = masked as String
        let lengths = LauncherText.timeRanges(in: input).filter { r in !when.contains { $0.overlaps(r) } }

        func spec(_ name: String, _ steps: [TimeBlock], declared: TimeInterval?) -> SessionSpec {
            var plan: ScheduleSpec?
            if let schedule, !when.isEmpty {
                plan = ScheduleSpec(name: name, startMinute: schedule.startMinute, duration: steps.reduce(0) { $0 + $1.seconds },
                                    days: schedule.days, date: schedule.date, whenRanges: when, lengthRanges: [], steps: steps)
            }
            return SessionSpec(name: name, steps: steps, declared: declared, schedule: plan, lengthRanges: lengths, whenRanges: when)
        }

        // A saved session by name, maybe with a time: "Morning startup at 8am".
        if !hasSeparator(text) {
            let bare = collapse(text)
            guard !bare.isEmpty, let s = saved(bare), s.steps.count > 1 else { return nil }
            return spec(s.name, s.steps, declared: nil)
        }

        // Title: before a colon.
        var title = ""
        var body = text
        let ns = text as NSString
        if let c = titleColon.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), c.range.location > 0 {
            title = ns.substring(to: c.range.location)
            body = ns.substring(from: c.range.location + 1)
        }
        var pieces = split(body).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var parsed = pieces.map(blocks(in:))

        // "Morning startup, ten minutes of inbox, then …": a first piece with no length names it.
        if title.isEmpty, parsed.count > 2, parsed[0].isEmpty, parsed.dropFirst().allSatisfy({ !$0.isEmpty }) {
            title = pieces.removeFirst()
            parsed.removeFirst()
        }
        // "30 minutes of planning, 10 minutes of …": a first piece as long as all the rest names it.
        if title.isEmpty, parsed.count > 2, parsed[0].count == 1 {
            let rest = parsed.dropFirst().flatMap { $0 }.reduce(0) { $0 + $1.seconds }
            if parsed[0][0].seconds == rest {
                title = pieces.removeFirst()
                parsed.removeFirst()
            }
        }

        var steps = parsed.flatMap { $0 }
        for i in steps.indices where steps[i].name.isEmpty { steps[i].name = "Time block \(i + 1)" }

        var declared: TimeInterval?
        if !title.isEmpty {
            let body = strip(preamble, from: title)
            if let d = DurationParser.parse(body) {
                declared = d.seconds
                title = d.label ?? ""
            } else {
                title = DurationParser.cleanLabel(DurationParser.tokenize(body)) ?? ""
            }
            let words = DurationParser.tokenize(title)
            if words.count > 1 {
                title = DurationParser.cleanLabel(words.filter { $0 != "session" && $0 != "practice" }) ?? title
            }
        }

        if steps.count < 2 {
            guard let s = saved(title.isEmpty ? collapse(text) : title), s.steps.count > 1 else { return nil }
            return spec(s.name, s.steps, declared: nil)
        }

        // A range longer than the blocks ("Deep work 9-11: outline 30m, write 1h"): the rest is a last block.
        if let schedule, when.contains(where: { r in
            let w = String(input[r])
            return rangeWords.firstMatch(in: w, range: NSRange(location: 0, length: (w as NSString).length)) != nil
        }) {
            let total = steps.reduce(0) { $0 + $1.seconds }
            if schedule.duration > total + 59 {
                steps.append(TimeBlock(name: title.isEmpty ? "More time" : title, seconds: schedule.duration - total))
            }
        }

        let names = steps.map(\.name)
        let name = !title.isEmpty ? title
            : names.count <= 3 ? names.joined(separator: ", ")
            : "\(names.prefix(2).joined(separator: ", ")) +\(names.count - 2) more"
        return spec(name, steps, declared: declared)
    }

    /// Just the blocks from a list like "outline 30m, write 1h, edit 30m".
    public static func steps(from text: String) -> [TimeBlock] {
        var out = split(text).flatMap(blocks(in:))
        for i in out.indices where out[i].name.isEmpty { out[i].name = "Time block \(i + 1)" }
        return out
    }

    // MARK: Pieces

    static func split(_ text: String) -> [String] {
        let ns = text as NSString
        var out: [String] = []
        var at = 0
        for m in separator.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > at { out.append(ns.substring(with: NSRange(location: at, length: m.range.location - at))) }
            at = m.range.location + m.range.length
        }
        if at < ns.length { out.append(ns.substring(from: at)) }
        return out
    }

    /// "5 minutes prioritization and 5 minutes planning" → two blocks; "research and writing 30m" → one.
    static func blocks(in piece: String) -> [TimeBlock] {
        let ns = piece as NSString
        var halves: [String] = []
        var at = 0
        for m in andSplit.matches(in: piece, range: NSRange(location: 0, length: ns.length)) {
            halves.append(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
            at = m.range.location + m.range.length
        }
        halves.append(ns.substring(from: at))
        let parts = halves.count > 1 && halves.allSatisfy({ DurationParser.parse($0) != nil }) ? halves : [piece]
        return parts.compactMap(block(from:))
    }

    static func block(from text: String) -> TimeBlock? {
        let body = strip(preamble, from: text)
        guard let d = DurationParser.parse(body) else { return nil }
        let words = DurationParser.tokenize(d.label ?? "").filter { !["minute", "minutes", "min", "mins", "block", "blocks"].contains($0) }
        let name = DurationParser.cleanLabel(words) ?? ""
        if let rest = BreakKind.read(name) {
            return TimeBlock(name: rest.name, seconds: d.seconds, isBreak: true, breakKind: rest.kind)
        }
        return TimeBlock(name: name, seconds: d.seconds)
    }

    private static func strip(_ re: NSRegularExpression, from text: String) -> String {
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return text }
        return ns.substring(from: m.range.location + m.range.length)
    }

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
