#if DEBUG
import Foundation

/// Countdown, retry and caption line logic. Needs nothing but Foundation.
enum TimingSelfTests {
    static func run() throws {
        try testCountdownClock()
        try testRetryPacer()
        try testCaptionLines()
        try testCaptionLinesStayPut()
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTestError.failure("Timing: " + message) }
    }

    private static func testCountdownClock() throws {
        for start in [0.0, 12.3456789, 804_325_990.123_456] {
            let clock = CountdownClock(seconds: 600, now: start)
            try expect(clock.remaining(at: start) == 600, "A countdown starts at its full length, got \(clock.remaining(at: start))")
            try expect(clock.remaining(at: start + 0.5) == 600 && clock.remaining(at: start + 1.01) == 599, "It drops once a second")
            try expect(clock.remaining(at: start + 599.5) == 1 && clock.remaining(at: start + 600.01) == 0, "0 appears at the end")
            try expect(clock.remaining(at: start + 675.5) == -75, "Overtime counts on, got \(clock.remaining(at: start + 675.5))")
        }
        // A Mac that was busy for a minute still shows the right time.
        try expect(CountdownClock(seconds: 300, now: 0).remaining(at: 65.5) == 235, "Missed ticks must not add time")
    }

    private static func testRetryPacer() throws {
        var pacer = RetryPacer()
        var delays: [TimeInterval] = []
        for _ in 0..<8 { delays.append(pacer.failed(after: 0.1)) }
        try expect(delays == [0.25, 0.5, 1, 2, 4, 8, 8, 8], "Quick failures should wait longer and longer, got \(delays)")
        try expect(pacer.isTroubled, "Repeated failures should be reported")
        try expect(pacer.failed(after: 30) == 0 && !pacer.isTroubled, "A failure after a healthy run restarts at once")
        _ = pacer.failed(after: 0)
        pacer.succeeded()
        try expect(pacer.failures == 0, "Success starts over")
    }

    /// Ten points per wide character, five per narrow one.
    private static func width(_ text: String) -> CGFloat {
        text.reduce(0) { $0 + (($1.unicodeScalars.first?.value ?? 0) > 0x2E80 ? 10 : 5) }
    }

    private static func testCaptionLines() throws {
        let captions = CaptionLines(maximumWidth: 100, width: width)
        let chinese = "今天我們要學習的是如何使用這個軟體來錄製課程影片，並且加上字幕。"
        let lines = captions.lines(chinese)
        try expect(lines.joined() == chinese, "No character may be lost: \(lines)")
        try expect(lines.allSatisfy { width($0) <= 100 }, "Every line should fit: \(lines)")
        try expect(!lines.contains { "，。".contains($0.first ?? " ") }, "A line should not start with punctuation: \(lines)")
        try expect(captions.last(2, of: chinese).filter { $0 != "\n" }.hasSuffix("加上字幕。"), "The newest words are always shown")

        let english = "Today we are going to learn how to record a lesson with captions."
        let words = captions.lines(english)
        try expect(words.joined(separator: " ") == english, "Words stay whole: \(words)")
        try expect(words.allSatisfy { width($0) <= 100 }, "Every line should fit: \(words)")

        let mixed = captions.lines("請打開 Keynote 的「簡報者模式」再按 Command 鍵")
        try expect(mixed.joined(separator: "").filter { $0 != " " } == "請打開Keynote的「簡報者模式」再按Command鍵", "Mixed text keeps everything: \(mixed)")
        try expect(!mixed.contains { $0.hasSuffix("「") }, "A line should not end with an opening bracket: \(mixed)")

        let long = captions.lines(String(repeating: "a", count: 50))
        try expect(long.map(\.count) == [20, 20, 10], "A word wider than the line is broken: \(long)")
        try expect(captions.lines("").isEmpty && captions.last(2, of: "  ") == "", "Nothing stays nothing")
    }

    private static func testCaptionLinesStayPut() throws {
        let captions = CaptionLines(maximumWidth: 100, width: width)
        let text = "今天我們要學習的是如何使用 TeachLens 來錄製課程影片並且加上字幕讓學生容易理解"
        var before: [String] = []
        for end in 1...text.count {
            let now = captions.lines(String(text.prefix(end)))
            if before.count > 1 {
                let settled = before.count - 1
                try expect(Array(now.prefix(settled - 1)) == Array(before.prefix(settled - 1)), "Finished lines should not change")
            }
            before = now
        }
    }
}
#endif
