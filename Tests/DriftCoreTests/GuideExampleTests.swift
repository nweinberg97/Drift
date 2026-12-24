import XCTest
@testable import DriftCore

/// The launcher's Session and Routine guides suggest these exact phrases.
/// Each one must give the result it promises.
final class GuideExampleTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Vancouver")!
        return c
    }

    /// Monday, 26 Oct 2026, 1:00 PM.
    private var monday1pm: Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 13, minute: 0))!
    }

    private func session(_ s: String) -> SessionSpec? {
        SessionParser.parse(SpokenText.clean(s), now: monday1pm, calendar: calendar, saved: { _ in nil })
    }

    private func routine(_ s: String) -> ScheduleSpec? {
        ScheduleParser.parse(SpokenText.clean(s), now: monday1pm, calendar: calendar)
    }

    func testSessionExamples() throws {
        let a = try XCTUnwrap(session("Inbox 10 minutes, then plan the day 10 minutes"))
        XCTAssertEqual(a.steps.map(\.seconds), [600, 600])

        let b = try XCTUnwrap(session("Writing 25 minutes, then walk 5 minutes, then editing 25 minutes"))
        XCTAssertEqual(b.steps.map(\.seconds), [1500, 300, 1500])
        XCTAssertEqual(b.steps[1].breakKind, .walk)

        let c = try XCTUnwrap(session("Email 10 minutes, then planning 20 minutes, starting at 2 pm"))
        XCTAssertEqual(c.steps.map(\.seconds), [600, 1200])
        XCTAssertNotNil(c.schedule)
        XCTAssertEqual(c.schedule?.startMinute, 14 * 60)
    }

    func testRoutineExamples() throws {
        let a = try XCTUnwrap(routine("Deep work from 9 to 10:30 every weekday"))
        XCTAssertEqual(a.startMinute, 9 * 60)
        XCTAssertEqual(a.duration, 90 * 60)
        XCTAssertEqual(a.days, [1, 2, 3, 4, 5])

        let b = try XCTUnwrap(routine("Gym from 6 to 7 pm Monday, Wednesday and Friday"))
        XCTAssertEqual(b.startMinute, 18 * 60)
        XCTAssertEqual(b.duration, 3_600)
        XCTAssertEqual(b.days, [1, 3, 5])

        let c = try XCTUnwrap(routine("Reading at 9 pm for 30 minutes every day"))
        XCTAssertEqual(c.startMinute, 21 * 60)
        XCTAssertEqual(c.duration, 30 * 60)
        XCTAssertEqual(c.days, Array(0...6))
    }
}
