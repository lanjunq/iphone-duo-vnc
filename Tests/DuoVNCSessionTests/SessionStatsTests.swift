import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore

/// An update whose first byte arrived at `at`, decoded `transfer + decode` later.
func timing(at: TimeInterval, transfer: TimeInterval = 0.001, decode: TimeInterval = 0.001,
            pixels: Int = 100, bytes: Int = 1000,
            encoding: Int32? = RFBEncoding.zrle) -> RFBUpdateTiming {
    RFBUpdateTiming(firstByteAt: at, decodedAt: at + transfer + decode,
                    transferTime: transfer, bytes: bytes, pixels: pixels, encoding: pixels > 0 ? encoding : nil)
}

extension SessionStats {
    /// Records `t` on connection 0, numbered by its first byte's millisecond unless it has a sequence.
    mutating func record(_ t: RFBUpdateTiming) {
        var t = t
        if t.sequence == 0 { t.sequence = Int((t.firstByteAt * 1000).rounded()) }
        record(t, connection: 0)
    }

    /// Records `t`, hands it to the screen and draws it `drawAfter` seconds after it was decoded.
    mutating func recordDrawn(_ t: RFBUpdateTiming, drawAfter: TimeInterval = 0.002) {
        var t = t
        if t.sequence == 0 { t.sequence = Int((t.firstByteAt * 1000).rounded()) }
        record(t, connection: 0)
        handedToScreen(UpdateID(connection: 0, sequence: t.sequence))
        frameDrawn(completedAt: t.decodedAt + drawAfter, shown: shown)
    }

    func summary(at now: TimeInterval) -> Summary { summary(now: now, remoteWidth: 3840, remoteHeight: 2160) }
}

@Suite struct SessionStatsTests {
    @Test func nothingRecordedIsIdle() {
        let s = SessionStats(startedAt: 0).summary(at: 10)
        #expect(s.verdict == .idle)
        #expect(s.framesPerSecond == 0 && s.bytesPerSecond == 0)
        #expect(s.data == nil && s.decode == nil && s.draw == nil && s.inputToFrame == nil && s.encoding == nil)
    }

    @Test func ratesCoverTheWindowOnly() {
        var stats = SessionStats(startedAt: 0)
        // Old samples, outside the 2 s window ending at t = 10.
        for i in 0..<5 { stats.recordDrawn(timing(at: 5 + Double(i) * 0.1)) }
        for i in 0..<10 { stats.recordDrawn(timing(at: 8.5 + Double(i) * 0.1, bytes: 2000)) }
        let s = stats.summary(at: 10)
        #expect(s.framesPerSecond == 5)
        #expect(s.bytesPerSecond == 10_000)
    }

    @Test func ratesRightAfterTheStartUseTheTimeSoFar() {
        var stats = SessionStats(startedAt: 10)
        stats.recordDrawn(timing(at: 10.1))
        stats.recordDrawn(timing(at: 10.2))
        #expect(stats.summary(at: 10.5).bytesPerSecond == 4000)
    }

    @Test func cursorOnlyUpdatesCountButDoNotMakeAPicture() {
        var stats = SessionStats(startedAt: 0)
        stats.record(timing(at: 9, pixels: 0))
        let s = stats.summary(at: 10)
        #expect(s.bytesPerSecond == 500)
        #expect(s.verdict == .idle)
        #expect(s.decode == nil)
    }

    @Test func waitForAnInputAnswerIsData() {
        var stats = SessionStats(startedAt: 0)
        stats.inputSent(.pointer(x: 1, y: 1, buttons: 1), at: 9.0)
        stats.recordDrawn(timing(at: 9.2, transfer: 0.01, decode: 0.002), drawAfter: 0.004)
        let s = stats.summary(at: 10)
        #expect(s.verdict == .slow(largest: .data))
        #expect(abs((s.inputToFrame ?? 0) - 0.216) < 1e-9)
        #expect(abs((s.inputAnsweredAt ?? 0) - 9.216) < 1e-9)
        // Input → first byte (0.2) plus the transfer (0.01).
        #expect(abs((s.data ?? 0) - 0.21) < 1e-9)
        #expect(s.rows.last == .init("Verdict", .text("Slowest: Data wait")))
    }

    @Test func slowDecodingWithoutInput() {
        var stats = SessionStats(startedAt: 0)
        for i in 0..<3 { stats.recordDrawn(timing(at: 9 + Double(i) * 0.2, transfer: 0.005, decode: 0.06)) }
        #expect(stats.summary(at: 10).verdict == .slow(largest: .decode))
    }

    @Test func slowDrawing() {
        var stats = SessionStats(startedAt: 0)
        for i in 0..<3 { stats.recordDrawn(timing(at: 9 + Double(i) * 0.2), drawAfter: 0.08) }
        let s = stats.summary(at: 10)
        #expect(s.verdict == .slow(largest: .draw))
        #expect(abs((s.draw ?? 0) - 0.08) < 1e-9)
    }

    @Test func quickStagesAreFine() {
        var stats = SessionStats(startedAt: 0)
        stats.recordDrawn(timing(at: 9, transfer: 0.003, decode: 0.008), drawAfter: 0.01)
        #expect(stats.summary(at: 10).verdict == .fine(largest: .draw))
        #expect(stats.summary(at: 10).verdict.text == "All fast, largest: Draw")
    }

    @Test func idleWaitForAnIncrementalUpdateIsNotSlowness() {
        // The request waited a second because nothing changed on the Mac; no input was sent.
        var stats = SessionStats(startedAt: 0)
        stats.recordDrawn(timing(at: 9.5, transfer: 0.001))
        let s = stats.summary(at: 10)
        #expect(abs((s.data ?? 0) - 0.001) < 1e-9)
        #expect(s.verdict == .fine(largest: .draw))
    }

    @Test func onlyPressesKeyDownsAndScrollsStartAWait() {
        var stats = SessionStats(startedAt: 0)
        stats.inputSent(.pointer(x: 1, y: 1, buttons: 0), at: 9.0)     // a move
        stats.recordDrawn(timing(at: 9.1))
        #expect(stats.summary(at: 10).inputToFrame == nil)
        stats.inputSent(.key(keysym: 0x61, down: false), at: 9.2)     // a release
        stats.recordDrawn(timing(at: 9.3))
        #expect(stats.summary(at: 10).inputToFrame == nil)
        stats.inputSent(.scroll(x: 1, y: 1, deltaX: 0, deltaY: 1, buttons: 0), at: 9.4)
        stats.recordDrawn(timing(at: 9.5), drawAfter: 0.002)
        #expect(abs((stats.summary(at: 10).inputToFrame ?? 0) - 0.104) < 1e-9)
    }

    @Test func aHeldButtonIsOnePressAndLaterInputsShareTheWait() {
        var stats = SessionStats(startedAt: 0)
        stats.inputSent(.pointer(x: 1, y: 1, buttons: 1), at: 9.0)
        stats.inputSent(.pointer(x: 2, y: 1, buttons: 1), at: 9.05)    // dragging: not a new press
        stats.inputSent(.key(keysym: 0x61, down: true), at: 9.1)       // within the same wait
        stats.recordDrawn(timing(at: 9.3), drawAfter: 0.002)
        #expect(abs((stats.summary(at: 10).inputToFrame ?? 0) - 0.304) < 1e-9)
    }

    @Test func anUpdateThatStartedBeforeTheInputDoesNotAnswerIt() {
        var stats = SessionStats(startedAt: 0)
        stats.inputSent(.key(keysym: 0x61, down: true), at: 9.0)
        stats.recordDrawn(timing(at: 8.99, transfer: 0.02))
        #expect(stats.summary(at: 10).inputToFrame == nil)
        stats.recordDrawn(timing(at: 9.2), drawAfter: 0.002)
        #expect(abs((stats.summary(at: 10).inputToFrame ?? 0) - 0.204) < 1e-9)
    }

    @Test func anInputNobodyAnsweredIsForgotten() {
        var stats = SessionStats(startedAt: 0)
        stats.inputSent(.key(keysym: 0x61, down: true), at: 5.0)
        stats.recordDrawn(timing(at: 9.0))
        #expect(stats.summary(at: 10).inputToFrame == nil)
    }

    @Test func aFrameCommittedBeforeTheUploadDoesNotDrawTheUpdate() {
        var stats = SessionStats(startedAt: 0)
        var first = timing(at: 8.9)
        first.sequence = 1
        stats.record(first, connection: 3)
        stats.handedToScreen(.init(connection: 3, sequence: 1))
        var t = timing(at: 9)
        t.sequence = 2
        stats.record(t, connection: 3)
        // The main thread was busy: a frame (of update 1) is committed after update 2 was decoded but
        // before it reached the screen. It does not draw update 2.
        stats.frameDrawn(completedAt: t.decodedAt + 0.008, shown: stats.shown)
        #expect(abs((stats.summary(at: 10).draw ?? 0) - 0.108) < 1e-9)   // update 1 only
        stats.handedToScreen(.init(connection: 3, sequence: 2))
        stats.frameDrawn(completedAt: t.decodedAt + 0.02, shown: stats.shown)
        let s = stats.summary(at: 10)
        #expect(s.framesPerSecond == 1)
        // Update 1: decoded at 8.902, drawn at 9.010; update 2: decoded at 9.002, drawn at 9.022.
        #expect(abs((s.draw ?? 0) - (0.108 + 0.020) / 2) < 1e-9)
    }

    @Test func aFrameOfAnotherConnectionDrawsNothingOfThisOne() {
        var stats = SessionStats(startedAt: 0)
        var t = timing(at: 9)
        t.sequence = 1
        stats.record(t, connection: 2)
        // Still showing the previous connection's update 5.
        stats.handedToScreen(.init(connection: 1, sequence: 5))
        stats.frameDrawn(completedAt: t.decodedAt + 0.02, shown: stats.shown)
        #expect(stats.summary(at: 10).draw == nil)
        // Before anything reached the screen, a frame shows nothing.
        stats.frameDrawn(completedAt: t.decodedAt + 0.04, shown: nil)
        #expect(stats.summary(at: 10).draw == nil)
    }

    @Test func rowsShowOneNumberEach() {
        var stats = SessionStats(startedAt: 0)
        stats.inputSent(.pointer(x: 1, y: 1, buttons: 1), at: 9.0)
        stats.recordDrawn(timing(at: 9.04, transfer: 0.0031, decode: 0.0042, bytes: 2_400_000), drawAfter: 0.006)
        let rows = stats.summary(now: 10, remoteWidth: 3840, remoteHeight: 2160).rows
        #expect(rows == [
            .init("Frame rate", .number("0", unit: "fps", trend: .framesPerSecond)),
            .init("Input→frame", .number("53", unit: "ms", trend: .inputToFrame)),
            .init("Data wait", .number("43", unit: "ms", trend: .data)),
            .init("Decode", .number("4.2", unit: "ms", trend: nil)),
            .init("Draw", .number("6.0", unit: "ms", trend: nil)),
            .init("Traffic", .number("1.20", unit: "MB/s", trend: .bytesPerSecond)),
            .init("Picture", .text("3840×2160 ZRLE")),
            .init("Verdict", .text("Slowest: Data wait")),
        ])
    }

    @Test func economyFormatIsNamedInThePictureRow() {
        var stats = SessionStats(startedAt: 0)
        stats.recordDrawn(timing(at: 9.04, transfer: 0.0031, decode: 0.0042, bytes: 2_400_000), drawAfter: 0.006)
        var summary = stats.summary(now: 10, remoteWidth: 3840, remoteHeight: 2160)
        summary.pixelFormat = .rgb565
        #expect(summary.rows.first { $0.label == "Picture" }?.value == .text("3840×2160 ZRLE 16-bit"))
    }

    @Test func missingNumbersShowADash() {
        let rows = SessionStats(startedAt: 0).summary(now: 10, remoteWidth: 0, remoteHeight: 0).rows
        #expect(rows.map(\.value) == [
            .number("0", unit: "fps", trend: .framesPerSecond),
            .number("—", unit: "ms", trend: .inputToFrame),
            .number("—", unit: "ms", trend: .data),
            .number("—", unit: "ms", trend: nil),
            .number("—", unit: "ms", trend: nil),
            .number("0.00", unit: "MB/s", trend: .bytesPerSecond),
            .text("— —"),
            .text("Nothing changed"),
        ])
    }

    @Test func trafficKeepsMegabytes() {
        #expect(SessionStats.Summary.megabytes(40_000) == "0.04")
        #expect(SessionStats.Summary.megabytes(12_345_678) == "12.3")
    }

    @Test func medianOfOddAndEvenCounts() {
        #expect(SessionStats.median([]) == nil)
        #expect(SessionStats.median([3, 1, 2]) == 2)
        #expect(SessionStats.median([4, 1, 3, 2]) == 2.5)
    }
}
