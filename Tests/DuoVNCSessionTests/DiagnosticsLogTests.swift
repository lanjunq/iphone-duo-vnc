import Foundation
import Testing
@testable import DuoVNCSession

@Suite struct DiagnosticsLogTests {
    static let fixed = Date(timeIntervalSince1970: 1_800_000_000)

    func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostics-\(UUID().uuidString)")
            .appendingPathComponent("picture.log")
    }

    @Test func linesAreTimestampedAndCarryNoFreeText() {
        let log = DiagnosticsLog(url: nil, clock: { Self.fixed })
        log.record(.connecting(connection: 3, attempt: 1, cause: .resume))
        log.record(.update(connection: 3, sequence: 1, pixels: 2_000, screen: 8_000, nextFull: false))
        log.record(.overlay(placement: .hint, about: "blank"))
        log.record(.screen(.drawSkipped(reason: "no drawable")))
        #expect(log.contents == [
            "2027-01-15T08:00:00.000Z c3 connecting attempt=1 cause=resume",
            "2027-01-15T08:00:00.000Z c3 update #1 pixels=2000 (25.0%) next=incremental",
            "2027-01-15T08:00:00.000Z overlay hint blank",
            "2027-01-15T08:00:00.000Z screen draw skipped: no drawable",
        ])
    }

    @Test func pictureInPictureEventsAreFixedWords() {
        let log = DiagnosticsLog(url: nil, clock: { Self.fixed })
        log.record(.pip(.available(supported: true, simulated: false)))
        log.record(.pip(.background(kept: true)))
        log.record(.pip(.failedToStart(code: -1001)))
        log.record(.pip(.holding(minutes: 3, active: true, frames: 120, convertMilliseconds: 4)))
        log.record(.pip(.fallback(.closed)))
        log.record(.pip(.returned(seconds: 95)))
        log.record(.pip(.fallback(.unsupported)))
        #expect(log.contents == [
            "2027-01-15T08:00:00.000Z pip supported=yes simulated=no",
            "2027-01-15T08:00:00.000Z pip background: session kept",
            "2027-01-15T08:00:00.000Z pip failed to start code=-1001",
            "2027-01-15T08:00:00.000Z pip holding 3 min active=yes frames=120 convert=4ms",
            "2027-01-15T08:00:00.000Z pip fallback to disconnect: closed",
            "2027-01-15T08:00:00.000Z pip returned after 95 s",
            "2027-01-15T08:00:00.000Z pip fallback to disconnect: unsupported",
        ])
    }

    @Test func keepsTheLastLinesAcrossLaunches() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = DiagnosticsLog(url: url, capacity: 5)
        for i in 1...12 { first.record(.app(i % 2 == 0 ? .active : .background)) }
        first.record(.connected(connection: 9, width: 4, height: 3))
        first.flush()
        #expect(first.contents.count == 5)
        #expect(first.contents.last?.hasSuffix("c9 connected 4x3") == true)
        // The file never grows past twice the capacity and holds the same last lines.
        let fileLines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(fileLines.count <= 10)
        #expect(fileLines.last.map(String.init) == first.contents.last)

        let second = DiagnosticsLog(url: url, capacity: 5)
        second.record(.app(.foreground))
        second.flush()
        #expect(second.contents.count == 5)
        #expect(second.contents[3].hasSuffix("c9 connected 4x3"))
        #expect(second.contents[4].hasSuffix("app foreground"))
    }

    @Test func busyDesktopsLogTheLeadingUpdatesAndThoseAfterAFullRequest() {
        var filter = UpdateLogFilter(leading: 2, afterFull: 1)
        var logged: [Bool] = []
        for seq in 1...3 { logged.append(filter.shouldLog(connection: 1, sequence: seq, nextFull: false)) }
        filter.requestedFull(connection: 1)
        logged.append(filter.shouldLog(connection: 1, sequence: 4, nextFull: false))
        logged.append(filter.shouldLog(connection: 1, sequence: 5, nextFull: false))
        // An update after which the client asks for the whole picture keeps the next one too.
        logged.append(filter.shouldLog(connection: 1, sequence: 6, nextFull: true))
        logged.append(filter.shouldLog(connection: 1, sequence: 7, nextFull: false))
        // A new connection starts over.
        logged.append(filter.shouldLog(connection: 2, sequence: 1, nextFull: false))
        #expect(logged == [true, true, false, true, false, false, true, true])
    }
}

@Test func soundEventTextsAreFixedWordsAndNumbers() {
    let e = PictureEvent.sound(connection: 3, .minute(packets: 6000, lost: 2, reordered: 1, late: 0, underruns: 0,
                                                      depthMilliseconds: 61, targetMilliseconds: 60, jitterMilliseconds: 3))
    #expect(e.text == "c3 sound minute packets=6000 lost=2 reordered=1 late=0 underruns=0 depth=61ms target=60ms jitter=3ms")
    #expect(PictureEvent.sound(connection: 1, .refused(type: 2, subCode: 0)).text == "c1 sound refused type=2 sub=0")
    #expect(PictureEvent.sound(connection: 1, .limited(reason: "too-many", waitSeconds: 412)).text == "c1 sound limited reason=too-many wait=412s")
}
