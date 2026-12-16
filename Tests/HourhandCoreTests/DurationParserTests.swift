import Foundation
import Testing
@testable import HourhandCore

@Suite("DurationParser Tests")
struct DurationParserTests {
    @Test("Parses colon notation (H:MM, HH:MM, :MM, H:MM:SS)")
    func testColonNotation() {
        #expect(DurationParser.parseSeconds("1:30") == 5400)
        #expect(DurationParser.parseSeconds("01:30") == 5400)
        #expect(DurationParser.parseSeconds("0:45") == 2700)
        #expect(DurationParser.parseSeconds(":45") == 2700)
        #expect(DurationParser.parseSeconds("00:01") == 60)
        #expect(DurationParser.parseSeconds("0:00") == 0)
        #expect(DurationParser.parseSeconds("10:05") == 36300)
        #expect(DurationParser.parseSeconds("1:30:30") == 5430)
        #expect(DurationParser.parseSeconds("  02:15  ") == 8100)
    }

    @Test("Parses decimal hours")
    func testDecimalHours() {
        #expect(DurationParser.parseSeconds("1.5") == 5400)
        #expect(DurationParser.parseSeconds("0.25") == 900)
        #expect(DurationParser.parseSeconds(".5") == 1800)
        #expect(DurationParser.parseSeconds("2.0") == 7200)
        #expect(DurationParser.parseSeconds("0.0") == 0)
        #expect(DurationParser.parseSeconds("1.75") == 6300)
    }

    @Test("Parses unit-tagged durations")
    func testUnitNotation() {
        #expect(DurationParser.parseSeconds("90m") == 5400)
        #expect(DurationParser.parseSeconds("45m") == 2700)
        #expect(DurationParser.parseSeconds("45 min") == 2700)
        #expect(DurationParser.parseSeconds("45 minutes") == 2700)
        #expect(DurationParser.parseSeconds("1h 30m") == 5400)
        #expect(DurationParser.parseSeconds("1h30m") == 5400)
        #expect(DurationParser.parseSeconds("1h 30") == 5400)
        #expect(DurationParser.parseSeconds("1H 30M") == 5400)
        #expect(DurationParser.parseSeconds("1 hr 15 mins") == 4500)
        #expect(DurationParser.parseSeconds("2h") == 7200)
        #expect(DurationParser.parseSeconds("2 hours") == 7200)
        #expect(DurationParser.parseSeconds("1.5h") == 5400)
        #expect(DurationParser.parseSeconds("1h 15m 30s") == 4530)
        #expect(DurationParser.parseSeconds("90s") == 90)
    }

    @Test("Parses plain integer minutes")
    func testPlainMinutes() {
        #expect(DurationParser.parseSeconds("45") == 2700)
        #expect(DurationParser.parseSeconds("90") == 5400)
        #expect(DurationParser.parseSeconds("15") == 900)
        #expect(DurationParser.parseSeconds("120") == 7200)
        #expect(DurationParser.parseSeconds("1") == 60)
        #expect(DurationParser.parseSeconds("0") == 0)
    }

    @Test("Rejects invalid, negative, and out-of-range inputs")
    func testInvalidInputs() {
        #expect(DurationParser.parseSeconds("") == nil)
        #expect(DurationParser.parseSeconds("   ") == nil)
        #expect(DurationParser.parseSeconds("-1:30") == nil)
        #expect(DurationParser.parseSeconds("-15m") == nil)
        #expect(DurationParser.parseSeconds("-1.5") == nil)
        #expect(DurationParser.parseSeconds("abc") == nil)
        #expect(DurationParser.parseSeconds("1h foo") == nil)
        #expect(DurationParser.parseSeconds("1h 2h") == nil)
        #expect(DurationParser.parseSeconds("1:2:3:4") == nil)
        #expect(DurationParser.parseSeconds("1.2.3") == nil)
        #expect(DurationParser.parseSeconds(":") == nil)
        #expect(DurationParser.parseSeconds("1:") == nil)
        #expect(DurationParser.parseSeconds("1d") == nil)
        #expect(DurationParser.parseSeconds("1001h") == nil)
    }

    @Test("Formats seconds as HH:MM")
    func testFormatHHMM() {
        #expect(DurationParser.formatHHMM(0) == "00:00")
        #expect(DurationParser.formatHHMM(-30) == "00:00")
        #expect(DurationParser.formatHHMM(60) == "00:01")
        #expect(DurationParser.formatHHMM(900) == "00:15")
        #expect(DurationParser.formatHHMM(5400) == "01:30")
        #expect(DurationParser.formatHHMM(36000) == "10:00")
        #expect(DurationParser.formatHHMM(89) == "00:01")
        #expect(DurationParser.formatHHMM(90) == "00:02")
    }

    @Test("Steps durations cleanly in 15-minute increments with floor clamping")
    func testSteppedSeconds() {
        // Off-grid increments snap to next 15-min boundary
        #expect(DurationParser.steppedSeconds(from: 60, direction: 1) == 900)    // 00:01 -> 00:15
        #expect(DurationParser.steppedSeconds(from: 840, direction: 1) == 900)   // 00:14 -> 00:15
        #expect(DurationParser.steppedSeconds(from: 1320, direction: 1) == 1800) // 00:22 -> 00:30

        // Exact multiples advance by full 15 minutes
        #expect(DurationParser.steppedSeconds(from: 0, direction: 1, minSeconds: 0) == 900)
        #expect(DurationParser.steppedSeconds(from: 900, direction: 1) == 1800)  // 00:15 -> 00:30
        #expect(DurationParser.steppedSeconds(from: 3600, direction: 1) == 4500) // 01:00 -> 01:15

        // Off-grid decrements snap to previous 15-min boundary
        #expect(DurationParser.steppedSeconds(from: 1320, direction: -1) == 900) // 00:22 -> 00:15

        // Exact multiples decrement by 15 minutes, clamped to minSeconds
        #expect(DurationParser.steppedSeconds(from: 3600, direction: -1) == 2700) // 01:00 -> 00:45
        #expect(DurationParser.steppedSeconds(from: 900, direction: -1, minSeconds: 60) == 60) // 00:15 -> 00:01
        #expect(DurationParser.steppedSeconds(from: 900, direction: -1, minSeconds: 0) == 0)   // 00:15 -> 00:00
        #expect(DurationParser.steppedSeconds(from: 60, direction: -1, minSeconds: 60) == 60)  // 00:01 -> 00:01
    }
}
