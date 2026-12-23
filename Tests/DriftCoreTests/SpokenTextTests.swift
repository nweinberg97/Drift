import XCTest
@testable import DriftCore

final class SpokenTextTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Vancouver")!
        return c
    }

    /// Monday, 26 Oct 2026, 1:00 PM.
    private var monday1pm: Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 13, minute: 0))!
    }

    func testFillerAndOpeners() {
        XCTAssertEqual(SpokenText.clean("Um, can you do email for like 15 minutes."), "email for 15 minutes")
        XCTAssertEqual(SpokenText.clean("I'd like to do writing for 20 minutes"), "writing for 20 minutes")
        XCTAssertEqual(SpokenText.clean("Hey Temro, uh, pomodoro"), "pomodoro")
        XCTAssertEqual(SpokenText.clean("Writing for 25 minutes."), "Writing for 25 minutes")
    }

    func testLeavesPlainTextAlone() {
        XCTAssertEqual(SpokenText.clean("Reply to emails 25m"), "Reply to emails 25m")
        XCTAssertEqual(SpokenText.clean("  "), "")
    }

    func testSpokenSessionStillParses() throws {
        let text = SpokenText.clean("Emails for 10 minutes, then planning for 20 minutes.")
        let s = try XCTUnwrap(SessionParser.parse(text, now: monday1pm, calendar: calendar))
        XCTAssertEqual(s.steps.map(\.seconds), [600, 1200])
    }

    func testSpokenSessionWithAndThen() throws {
        let text = SpokenText.clean("um inbox for ten minutes and then plan the day for twenty minutes")
        let s = try XCTUnwrap(SessionParser.parse(text, now: monday1pm, calendar: calendar))
        XCTAssertEqual(s.steps.count, 2)
    }

    func testSpokenScheduledBlock() throws {
        let text = SpokenText.clean("Deep work for an hour at 2 pm.")
        let spec = try XCTUnwrap(ScheduleParser.parse(text, now: monday1pm, calendar: calendar))
        XCTAssertEqual(spec.duration, 3600)
    }

    func testDonePhrases() {
        XCTAssertTrue(SpokenText.saysDone("emails for 10 minutes then planning for 20 minutes that's it"))
        XCTAssertTrue(SpokenText.saysDone("writing for 25 minutes, go"))
        XCTAssertFalse(SpokenText.saysDone("emails for 10 minutes then"))
        XCTAssertFalse(SpokenText.saysDone("walk to the dojo for 10 minutes"))
        XCTAssertEqual(SpokenText.clean("Emails for 10 minutes then planning for 20 minutes, that's it."), "Emails for 10 minutes then planning for 20 minutes")
    }

    func testWaitsLongerWhenUnfinished() {
        XCTAssertEqual(SpokenText.pauseAllowance(after: "inbox for ten minutes then"), 4.5)
        XCTAssertEqual(SpokenText.pauseAllowance(after: "inbox for ten minutes,"), 4.5)
        XCTAssertEqual(SpokenText.pauseAllowance(after: "deep work for"), 4.5)
        XCTAssertEqual(SpokenText.pauseAllowance(after: "inbox for ten minutes then plan the day for twenty minutes"), 3)
        XCTAssertEqual(SpokenText.pauseAllowance(after: "writing for 25 minutes"), 1.8)
    }
}
