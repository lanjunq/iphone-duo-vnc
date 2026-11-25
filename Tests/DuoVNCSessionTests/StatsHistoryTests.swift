import Foundation
import Testing
@testable import DuoVNCSession

private func summary(fps: Double = 60, bytes: Double = 1000, data: TimeInterval? = 0.01,
                     input: TimeInterval? = nil, answeredAt: TimeInterval? = nil) -> SessionStats.Summary {
    var s = SessionStats.Summary()
    s.framesPerSecond = fps
    s.bytesPerSecond = bytes
    s.data = data
    s.inputToFrame = input
    s.inputAnsweredAt = answeredAt
    return s
}

@Suite struct StatsHistoryTests {
    @Test func oneSampleASecondAtTwoRefreshesASecond() {
        var h = StatsHistory()
        for i in 0..<10 { h.sample(summary(fps: Double(i)), at: 100 + Double(i) * 0.5) }
        // Refreshes at 100, 100.5, ... 104.5: samples at 100, 101, 102, 103, 104.
        #expect(h.values(.framesPerSecond) == [0, 2, 4, 6, 8])
    }

    @Test func aSlightlyEarlyRefreshStillTakesTheSecond() {
        var h = StatsHistory()
        h.sample(summary(fps: 1), at: 0)
        h.sample(summary(fps: 2), at: 0.95)
        h.sample(summary(fps: 3), at: 1.5)
        h.sample(summary(fps: 4), at: 1.97)
        #expect(h.values(.framesPerSecond) == [1, 2, 4])
    }

    @Test func skippedSecondsAreGaps() {
        var h = StatsHistory()
        h.sample(summary(fps: 1), at: 0)
        h.sample(summary(fps: 2), at: 3.2)   // 1 and 2 were missed
        h.sample(summary(fps: 3), at: 3.6)   // 4 is next
        h.sample(summary(fps: 4), at: 4.0)
        #expect(h.values(.framesPerSecond) == [1, nil, nil, 2, 4])
    }

    @Test func keepsTheLastMinute() {
        var h = StatsHistory()
        for i in 0..<100 { h.sample(summary(fps: Double(i)), at: Double(i)) }
        let fps = h.values(.framesPerSecond)
        #expect(fps.count == StatsHistory.capacity)
        #expect(fps.first == 40 && fps.last == 99)
        // A long absence leaves at most a minute of gaps.
        h.sample(summary(fps: 7), at: 10_000)
        #expect(h.values(.framesPerSecond).compactMap { $0 } == [7])
    }

    @Test func anInputAnswerIsSampledOnlyInTheSecondItWasMeasured() {
        var h = StatsHistory()
        h.sample(summary(input: 0.2, answeredAt: 9.5), at: 10)   // within the second before the first sample
        h.sample(summary(input: 0.2, answeredAt: 9.5), at: 11)   // the same answer again: none
        h.sample(summary(input: 0.3, answeredAt: 11.4), at: 12)
        h.sample(summary(input: 0.3, answeredAt: 11.4), at: 13)
        #expect(h.values(.inputToFrame) == [0.2, nil, 0.3, nil])
    }

    @Test func dataAndTrafficFollowTheSummary() {
        var h = StatsHistory()
        h.sample(summary(bytes: 5, data: nil), at: 0)
        h.sample(summary(bytes: 6, data: 0.02), at: 1)
        #expect(h.values(.data) == [nil, 0.02])
        #expect(h.values(.bytesPerSecond) == [5, 6])
    }

    @Test func ceilingsHaveAFloorAndRoundUp() {
        var h = StatsHistory()
        #expect(h.ceiling(.framesPerSecond) == 60)
        #expect(h.ceiling(.data) == 0.05)
        #expect(h.ceiling(.bytesPerSecond) == 1_000_000)
        h.sample(summary(fps: 118, bytes: 3_300_000, data: 0.07), at: 0)
        #expect(h.ceiling(.framesPerSecond) == 120)
        #expect(abs(h.ceiling(.data) - 0.08) < 1e-12)
        #expect(h.ceiling(.bytesPerSecond) == 4_000_000)
    }

    @Test func roundUpPicksTheNextRoundNumber() {
        #expect(StatsHistory.roundUp(1) == 1)
        #expect(StatsHistory.roundUp(61) == 80)
        #expect(StatsHistory.roundUp(250) == 250)
        #expect(StatsHistory.roundUp(251) == 300)
        #expect(abs(StatsHistory.roundUp(0.013) - 0.015) < 1e-12)
        #expect(StatsHistory.roundUp(9_000) == 10_000)
    }
}
