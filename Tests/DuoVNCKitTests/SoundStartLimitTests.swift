import Foundation
import Testing
@testable import DuoVNCKit

private let t0 = Date(timeIntervalSince1970: 1_000_000)

@Test func soundStartAllowsThreeInTenMinutes() {
    let p = SoundStartPolicy.standard
    var r = SoundStartRecord()
    for i in 0..<3 {
        let now = t0.addingTimeInterval(Double(i) * 60)
        #expect(p.decide(r, now: now) == .allowed)
        r = p.recordingStart(r, now: now)
    }
    #expect(p.decide(r, now: t0.addingTimeInterval(180)) == .tooMany(until: t0.addingTimeInterval(600)))
    #expect(p.decide(r, now: t0.addingTimeInterval(599)) == .tooMany(until: t0.addingTimeInterval(600)))
    #expect(p.decide(r, now: t0.addingTimeInterval(600)) == .allowed)
    // Recording prunes starts that left the window.
    r = p.recordingStart(r, now: t0.addingTimeInterval(700))
    #expect(r.starts == [t0.addingTimeInterval(120), t0.addingTimeInterval(700)])
}

@Test func soundStartQuickReconnect() {
    let p = SoundStartPolicy.standard
    let r = SoundStartRecord(starts: [t0], lastEnd: t0.addingTimeInterval(30))
    #expect(p.decide(r, now: t0.addingTimeInterval(44)) == .quickReconnect)
    #expect(p.decide(r, now: t0.addingTimeInterval(45)) == .allowed)
    // A clock that went backwards does not block forever.
    #expect(p.decide(r, now: t0) == .allowed)
}

@Test func soundStartStorePersistsAcrossInstances() throws {
    let dir = try makeScratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("sound.json")
    let mac = UUID(), other = UUID()
    let a = SoundStartStore(fileURL: url)
    for i in 0..<3 { a.recordStart(host: mac, now: t0.addingTimeInterval(Double(i) * 30)) }
    a.recordEnd(host: mac, now: t0.addingTimeInterval(100))
    // A new store (an app restart) still enforces both rules, per Mac.
    let b = SoundStartStore(fileURL: url)
    #expect(b.decide(host: mac, now: t0.addingTimeInterval(105)) == .quickReconnect)
    #expect(b.decide(host: mac, now: t0.addingTimeInterval(200)) == .tooMany(until: t0.addingTimeInterval(600)))
    #expect(b.decide(host: other, now: t0.addingTimeInterval(200)) == .allowed)
    #expect(b.record(host: mac).starts.count == 3)
    // A corrupt file counts as no history.
    try Data("nope".utf8).write(to: url)
    #expect(SoundStartStore(fileURL: url).decide(host: mac, now: t0) == .allowed)
}

@Test func savedHostSoundSettingDefaultsOffAndPersists() throws {
    let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","host":"mac.example","displayName":"Mac"}"#
    let decoded = try JSONDecoder().decode(SavedHost.self, from: Data(old.utf8))
    #expect(decoded.playsMacSound == false)
    var on = decoded
    on.playsMacSound = true
    let back = try JSONDecoder().decode(SavedHost.self, from: try JSONEncoder().encode(on))
    #expect(back.playsMacSound == true)
}
