import Foundation
import Testing
@testable import DuoVNCSession
import RFBCore

/// An update whose first byte arrived at `at`, decoded `transfer + decode` later.
func timing(at: TimeInterval, transfer: TimeInterval = 0.001, decode: TimeInterval = 0.001,
            requested: TimeInterval? = nil, pixels: Int = 100, bytes: Int = 1000,
            encoding: Int32? = RFBEncoding.zrle) -> RFBUpdateTiming {
    RFBUpdateTiming(requestedAt: requested, firstByteAt: at, decodedAt: at + transfer + decode,
                    transferTime: transfer, bytes: bytes, pixels: pixels, encoding: pixels > 0 ? encoding : nil)
}

extension SessionStats {
    /// Records `t` and draws it `drawAfter` seconds after it was decoded (committed half-way).
    mutating func recordDrawn(_ t: RFBUpdateTiming, drawAfter: TimeInterval = 0.002) {
        record(t)
        frameDrawn(committedAt: t.decodedAt + drawAfter / 2, completedAt: t.decodedAt + drawAfter, drawDuration: 0.0005)
    }

    func summary(at now: TimeInterval) -> Summary { summary(now: now, remoteWidth: 3840, remoteHeight: 2160) }
}

@Suite struct SessionStatsTests {
    @Test func nothingRecordedIsIdle() {
        let s = SessionStats(startedAt: 0).summary(at: 10)
        #expect(s.verdict == .idle)
        #expect(s.framesPerSecond == 0 && s.updatesPerSecond == 0 && s.bytesPerSecond == 0)
        #expect(s.decode == nil && s.inputToFrame == nil && s.encoding == nil)
    }

    @Test func ratesCoverTheWindowOnly() {
        var stats = SessionStats(startedAt: 0)
        // Old samples, outside the 2 s window ending at t = 10.
        for i in 0..<5 { stats.recordDrawn(timing(at: 5 + Double(i) * 0.1)) }
        for i in 0..<10 { stats.recordDrawn(timing(at: 8.5 + Double(i) * 0.1, bytes: 2000)) }
        let s = stats.summary(at: 10)
        #expect(s.updatesPerSecond == 5)
        #expect(s.framesPerSecond == 5)
        #expect(s.bytesPerSecond == 10_000)
    }

    @Test func ratesRightAfterTheStartUseTheTimeSoFar() {
        var stats = SessionStats(startedAt: 10)
        stats.recordDrawn(timing(at: 10.1))
        stats.recordDrawn(timing(at: 10.2))
        #expect(stats.summary(at: 10.5).updatesPerSecond == 4)
    }

    @Test func cursorOnlyUpdatesCountButDoNotMakeAPicture() {
        var stats = SessionStats(startedAt: 0)
        stats.record(timing(at: 9, pixels: 0))
        let s = stats.summary(at: 10)
        #expect(s.updatesPerSecond == 0.5)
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
        #expect(s.lines.last == "主要耗时：等数据（网络或服务端）")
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
        #expect(abs((s.decodedToDrawn ?? 0) - 0.08) < 1e-9)
        #expect(abs((s.gpu ?? 0) - 0.04) < 1e-9)
    }

    @Test func quickStagesAreFine() {
        var stats = SessionStats(startedAt: 0)
        stats.recordDrawn(timing(at: 9, transfer: 0.003, decode: 0.008), drawAfter: 0.01)
        #expect(stats.summary(at: 10).verdict == .fine(largest: .draw))
        #expect(stats.summary(at: 10).lines.last == "各段都快，最大：绘制")
    }

    @Test func idleWaitForAnIncrementalUpdateIsNotSlowness() {
        // The request waited a second because nothing changed on the Mac; no input was sent.
        var stats = SessionStats(startedAt: 0)
        stats.recordDrawn(timing(at: 9.5, requested: 8.5))
        let s = stats.summary(at: 10)
        #expect(abs((s.requestToUpdate ?? 0) - 1) < 1e-9)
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

    @Test func anUpdateIsDrawnOnlyByAFrameCommittedAfterIt() {
        var stats = SessionStats(startedAt: 0)
        let t = timing(at: 9)
        stats.record(t)
        stats.frameDrawn(committedAt: t.decodedAt - 0.001, completedAt: t.decodedAt + 0.001, drawDuration: 0.001)
        #expect(stats.summary(at: 10).decodedToDrawn == nil)
        stats.frameDrawn(committedAt: t.decodedAt + 0.01, completedAt: t.decodedAt + 0.02, drawDuration: 0.001)
        #expect(abs((stats.summary(at: 10).decodedToDrawn ?? 0) - 0.02) < 1e-9)
        #expect(stats.summary(at: 10).framesPerSecond == 1)
    }

    @Test func linesShowEveryNumber() {
        var stats = SessionStats(startedAt: 0)
        stats.inputSent(.pointer(x: 1, y: 1, buttons: 1), at: 9.0)
        stats.uploaded(at: 9.05, duration: 0.0012)
        stats.recordDrawn(timing(at: 9.04, transfer: 0.0031, decode: 0.0042, requested: 9.0, bytes: 2_400_000), drawAfter: 0.006)
        let lines = stats.summary(now: 10, remoteWidth: 3840, remoteHeight: 2160).lines
        #expect(lines == [
            "0 fps · 更新 0/s · 1.2 MB/s",
            "请求→更新 40 · 传输 3.1 · 解码 4.2 ms",
            "上传 1.2 · 绘制 0.5 · GPU 3.0 ms",
            "解码→画出 6.0 · 输入→画面 53 ms",
            "3840×2160 · ZRLE",
            "主要耗时：等数据（网络或服务端）",
        ])
    }

    @Test func missingNumbersShowADash() {
        let lines = SessionStats(startedAt: 0).summary(now: 10, remoteWidth: 0, remoteHeight: 0).lines
        #expect(lines == [
            "0 fps · 更新 0/s · 0 KB/s",
            "请求→更新 — · 传输 — · 解码 — ms",
            "上传 — · 绘制 — · GPU — ms",
            "解码→画出 — · 输入→画面 — ms",
            "— · —",
            "画面没有变化",
        ])
    }

    @Test func medianOfOddAndEvenCounts() {
        #expect(SessionStats.median([]) == nil)
        #expect(SessionStats.median([3, 1, 2]) == 2)
        #expect(SessionStats.median([4, 1, 3, 2]) == 2.5)
    }
}
