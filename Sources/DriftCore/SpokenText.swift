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

    public static func clean(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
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
