import XCTest
@testable import DriftCore

final class BugReportTests: XCTestCase {
    func testNotReadyUntilAreaAndDescription() {
        var r = BugReport()
        XCTAssertFalse(r.isReady)
        r.area = .widget
        XCTAssertFalse(r.isReady, "needs a few words about what happened")
        r.happened = "   \n "
        XCTAssertFalse(r.isReady)
        r.happened = "The clock froze after I paused it"
        XCTAssertTrue(r.isReady)
    }

    func testSubjectNamesThePartAndTheGist() {
        let r = BugReport(area: .widget, happened: "The clock froze after I paused it\nThen it jumped ahead")
        XCTAssertEqual(r.subject(), "Temro bug: The widget, the clock froze after I paused it")
        XCTAssertEqual(BugReport(area: .voice).subject(), "Temro bug: Voice")
        let long = BugReport(area: .breaks, happened: String(repeating: "word ", count: 30))
        XCTAssertLessThanOrEqual(long.subject().count, "Temro bug: Breaks, ".count + 58)
        XCTAssertTrue(long.subject().hasSuffix("…"))
        XCTAssertEqual(BugReport(area: .help, happened: "I can't scroll").subject(), "Temro bug: Help, I can't scroll")
    }

    func testBodyIsCleanAndComplete() {
        let r = BugReport(area: .breaks, happened: "  Swap shows the same break  ", expected: "",
                          frequency: .sometimes, screenshotName: "Screenshot 2026-12-28.png")
        let body = r.body(version: "1.2 (34)", system: "macOS 14.5")
        XCTAssertTrue(body.hasPrefix("Part of Temro: Breaks\nHow often: Sometimes\n"))
        XCTAssertTrue(body.contains("What happened:\nSwap shows the same break\n"))
        XCTAssertTrue(body.contains("What I expected:\nNot given\n"))
        XCTAssertTrue(body.contains("Screenshot: attached (Screenshot 2026-12-28.png)"))
        XCTAssertTrue(body.contains("Temro version: 1.2 (34)\nMac: macOS 14.5"))
        XCTAssertTrue(BugReport(area: .other, happened: "x").body(version: "1", system: "m").contains("Screenshot: none"))
    }

    func testMailtoCarriesSubjectAndBody() throws {
        let r = BugReport(area: .launcher, happened: "C++ & 50% + more")
        let url = try XCTUnwrap(r.mailto(version: "1.0", system: "macOS 15"))
        XCTAssertEqual(url.scheme, "mailto")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "subject" }?.value, r.subject())
        XCTAssertEqual(items.first { $0.name == "body" }?.value, r.body(version: "1.0", system: "macOS 15"))
        XCTAssertFalse(url.absoluteString.contains("+ more"), "plus signs are encoded")
    }

    func testReportsGoToTheTeam() throws {
        XCTAssertEqual(BugReport.recipient, "team@forthventures.ca")
        let url = try XCTUnwrap(BugReport().mailto(version: "1.0", system: "macOS 15"))
        XCTAssertTrue(url.absoluteString.hasPrefix("mailto:team@forthventures.ca"), url.absoluteString)
    }
}
