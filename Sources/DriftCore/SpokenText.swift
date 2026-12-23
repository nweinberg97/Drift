import Foundation

/// Tidies dictated text before it's read as a command: drops filler words
/// ("um", "like", "you know"), polite openers ("can you", "I want to") and
/// the full stop dictation adds at the end.
///
///   "Um, can you do email for like 15 minutes."  → "email for 15 minutes"
///   "Emails for 10 minutes, then planning for 20 minutes." → unchanged but the "."
public enum SpokenText {
    private static let filler = try! NSRegularExpression(
        pattern: "\\b(?:um+|uh+|erm+|hmm+|you know|(?<!['’]d )(?<!would )like)\\b,?\\s*",
        options: [.caseInsensitive])
    private static let opener = try! NSRegularExpression(
        pattern: "^(?:(?:hey\\s+)?(?:temro|drift)[,\\s]+|okay[,\\s]+|ok[,\\s]+|so[,\\s]+)?(?:(?:can|could|would)\\s+you\\s+(?:please\\s+)?(?:do\\s+|set\\s+|put\\s+)?|i(?:\\s+(?:want|need|would\\s+like)|['’]d\\s+like)\\s+to\\s+(?:do\\s+|work\\s+on\\s+)?|please\\s+)?",
        options: [.caseInsensitive])
    private static let spaces = try! NSRegularExpression(pattern: "\\s{2,}")
    private static let trailing = try! NSRegularExpression(pattern: "[\\s.!?…]+$")
    private static let leadingComma = try! NSRegularExpression(pattern: "^[\\s,]+")
    private static let donePhrase = try! NSRegularExpression(
        pattern: "[\\s,]*\\b(?:that['’]?s it|that['’]?s all|i['’]?m done|let['’]?s go|start it|go)[\\s.!]*$",
        options: [.caseInsensitive])
    private static let unfinishedEnd = try! NSRegularExpression(
        pattern: "(?:,|\\b(?:then|and|and then|for|at|to|of|a|an|the|with|plus|from|until|till|called|named|followed by|after that|starting|about))\\s*$",
        options: [.caseInsensitive])

    /// True when the speaker ends with "that's it", "go" and the like: stop listening now.
    public static func saysDone(_ input: String) -> Bool {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return donePhrase.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// How long a pause should mean "I'm finished". Longer when the words so far
    /// sound unfinished ("inbox for ten minutes, then") or list several blocks.
    public static func pauseAllowance(after input: String) -> TimeInterval {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return 6 }
        if unfinishedEnd.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil { return 4.5 }
        if SessionParser.hasSeparator(s) { return 3 }
        return 1.8
    }

    public static func clean(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        s = replace(donePhrase, in: s, with: "")
        s = replace(opener, in: s, with: "")
        s = replace(filler, in: s, with: "")
        s = replace(spaces, in: s, with: " ")
        s = replace(leadingComma, in: s, with: "")
        s = replace(opener, in: s, with: "")
        s = replace(trailing, in: s, with: "")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? input.trimmingCharacters(in: .whitespacesAndNewlines) : s
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
    }
}
