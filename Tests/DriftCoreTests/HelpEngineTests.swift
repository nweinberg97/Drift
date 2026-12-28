#if canImport(JavaScriptCore)
import XCTest
@testable import DriftCore

/// Help answers on this Mac with the bundled engine. These run it in
/// JavaScriptCore, exactly as the app does.
final class HelpEngineTests: XCTestCase {
    private static let engine = HelpEngine()

    private func help() throws -> HelpEngine {
        try XCTUnwrap(Self.engine, "The bundled help engine or pack failed to load")
    }

    /// What the question bank calls an answer: the plain topic, or NONE.
    private func label(_ answer: HelpAnswer) -> String {
        answer.isAnswered ? answer.plainTopic : "NONE"
    }

    func testLoads() throws {
        let help = try help()
        XCTAssertFalse(help.greeting.isEmpty)
        XCTAssertFalse(help.starters.isEmpty)
        XCTAssertNotNil(help.supportURL)
    }

    func testEveryStarterQuestionIsAnswered() throws {
        let help = try help()
        for question in help.starters {
            XCTAssertTrue(help.answer(question).isAnswered, question)
        }
    }

    func testHowToComesWithSteps() throws {
        let answer = try help().answer("how do I hide the widget")
        XCTAssertEqual(answer.kind, .workflow)
        XCTAssertEqual(answer.title, "Hide the widget")
        XCTAssertFalse(answer.steps.isEmpty)
        XCTAssertTrue(answer.steps[0].contains("⌥T"), answer.steps[0])
    }

    /// Browse lists every how-to and problem; each opens, and every how-to
    /// step names a control Help can point at ("Show me").
    func testBrowseOpensEveryAnswerAndShowMeWorks() throws {
        let help = try help()
        XCTAssertGreaterThanOrEqual(help.browse.groups.count, 8)
        XCTAssertEqual(help.browse.popular.count, 3)
        var howTos = 0
        for group in help.browse.groups {
            XCTAssertFalse(group.items.isEmpty, group.name)
            for title in group.items {
                let answer = help.topic(title)
                XCTAssertEqual(answer.kind, .workflow, title)
                XCTAssertEqual(answer.title, title)
                XCTAssertTrue(answer.canShow, "\(title) can't be shown on screen")
                for target in answer.targets {
                    XCTAssertNotNil(help.targets[target], "\(title): unknown control \(target)")
                }
                howTos += 1
            }
            for title in group.problems {
                XCTAssertEqual(help.topic(title).kind, .troubleshooting, title)
            }
        }
        XCTAssertGreaterThanOrEqual(howTos, 49)
        for question in help.browse.popular {
            XCTAssertTrue(help.answer(question).canShow, question)
        }
    }

    func testTypedHowToCanBeShown() throws {
        let answer = try help().answer("how do i change the time on my timer")
        XCTAssertEqual(answer.targets, ["widget.adjust", "dial.face", "dial.done"])
        XCTAssertTrue(answer.canShow)
    }

    func testProblemsGetTheirFix() throws {
        let help = try help()
        XCTAssertEqual(label(help.answer("voice isn't hearing me")), "Voice doesn't hear me")
        XCTAssertEqual(label(help.answer("open at login doesn't work")), "Open at Login didn't stick")
        XCTAssertEqual(help.answer("my routine didn't start this morning").kind, .troubleshooting)
    }

    func testCommonMixUps() throws {
        let help = try help()
        // ⌘T vs ⌥T, the most common confusion.
        XCTAssertEqual(label(help.answer("cmd t does nothing")), "I pressed ⌘T and nothing happened")
        // A task name that sounds like a feature is still a new timer.
        XCTAssertEqual(label(help.answer("25 minutes for my weather report")), "Start a timer")
        XCTAssertEqual(label(help.answer("i accidentally hid the timer")), "Show the widget again")
        XCTAssertEqual(label(help.answer("give me five more")), "Add or take off time")
    }

    func testOutsideTemroSaysSo() throws {
        let help = try help()
        XCTAssertEqual(help.answer("write me a poem").kind, .unresolved)
        XCTAssertEqual(help.answer("what's the capital of france").kind, .unresolved)
        let iphone = help.answer("does it work on iphone")
        XCTAssertEqual(iphone.kind, .unresolved)
        XCTAssertTrue(iphone.text.contains("Mac app only"), iphone.text)
    }

    func testEmptyAndOddInputNeverFails() throws {
        let help = try help()
        XCTAssertEqual(help.answer("   ").kind, .unresolved)
        XCTAssertFalse(help.answer("   ").suggestions.isEmpty)
        _ = help.answer(String(repeating: "timer ", count: 400))
        _ = help.answer("\"'\\`${}<>⌘⌥🙂")
    }

    /// Every phrasing in help/questions: 2,295 of them, including six sets
    /// written without looking at the engine. Keeps accuracy from slipping.
    func testQuestionBank() throws {
        let help = try help()
        let data = try XCTUnwrap(Data(base64Encoded: HelpQuestions.all))
        let bank = try JSONDecoder().decode([[String]].self, from: data)
        XCTAssertGreaterThan(bank.count, 2000)
        var misses: [String] = []
        for row in bank where row.count == 2 {
            let got = label(help.answer(row[0]))
            if !row[1].split(separator: "|").map(String.init).contains(got) {
                misses.append("\(row[0]) → \(got) (want \(row[1]))")
            }
        }
        let accuracy = Double(bank.count - misses.count) / Double(bank.count)
        print("Help question bank: \(bank.count - misses.count)/\(bank.count) (\(String(format: "%.1f", accuracy * 100))%)")
        for miss in misses.prefix(40) { print("  miss: \(miss)") }
        XCTAssertGreaterThanOrEqual(accuracy, 0.98, "Help accuracy fell to \(accuracy)")
    }
}
#endif
