import Foundation
import Testing
@testable import RFBMedia

private func items(_ list: [PacketOrder.Item]) -> [String] {
    list.map { if case .audio(let p) = $0 { return String(p[0]) } else { return "-" } }
}

@Test func packetOrderInOrderAndReordered() {
    var o = PacketOrder()
    #expect(items(o.push(sequence: 10, payload: [10], at: 0)) == ["10"])
    #expect(items(o.push(sequence: 12, payload: [12], at: 0.010)) == [])          // 11 missing for now
    #expect(items(o.push(sequence: 11, payload: [11], at: 0.015)) == ["11", "12"])  // arrived in time
    #expect(o.reordered == 1 && o.lost == 0)
    #expect(items(o.push(sequence: 11, payload: [11], at: 0.020)) == [])          // duplicate / late
    #expect(o.late == 1)
}

@Test func packetOrderDeclaresLossAfterTheWindow() {
    var o = PacketOrder()
    _ = o.push(sequence: 65534, payload: [1], at: 0)
    #expect(items(o.push(sequence: 0, payload: [3], at: 0.01)) == [])               // 65535 missing, wraps
    #expect(items(o.expire(at: 0.039)) == [])
    #expect(items(o.expire(at: 0.04)) == ["-", "3"])
    #expect(o.lost == 1)
    #expect(items(o.push(sequence: 65535, payload: [2], at: 0.05)) == [])           // too late now
    #expect(o.late == 1)
    // A big jump is a new stream, not 5000 lost packets.
    #expect(items(o.push(sequence: 5000, payload: [9], at: 0.06)) == ["9"])
    #expect(o.lost == 1)
}

@Test func jitterOfEvenPacketsIsZero() {
    var j = JitterEstimate()
    for i in 0..<50 { j.add(arrival: Double(i) * 0.01, timestamp: UInt32(i * 480)) }
    #expect(j.jitter < 0.0001)
    var k = JitterEstimate()
    for i in 0..<200 { k.add(arrival: Double(i) * 0.01 + (i % 2 == 0 ? 0 : 0.004), timestamp: UInt32(i * 480)) }
    #expect(k.jitter > 0.003 && k.jitter < 0.0045)
}

@Test func playoutWaitsForTargetThenPlaysAndCountsUnderruns() {
    let b = PlayoutBuffer(minTarget: 960, maxTarget: 4800, initialTarget: 960)
    var left = [Float](repeating: 1, count: 480), right = [Float](repeating: 1, count: 480)
    func read() { left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in
        b.read(frames: 480, left: l.baseAddress!, right: r.baseAddress!) } } }
    let packet = (0..<960).map { Float($0 % 2 == 0 ? 0.25 : -0.25) }   // 480 frames, L = 0.25, R = -0.25
    b.write(packet)
    read()
    #expect(left.allSatisfy { $0 == 0 })                // below target: silence, not started
    b.write(packet)
    read()
    #expect(left.allSatisfy { $0 == 0.25 } && right.allSatisfy { $0 == -0.25 })
    read()
    #expect(left.allSatisfy { $0 == 0.25 })
    read()                                              // empty: underrun, silence
    #expect(left.allSatisfy { $0 == 0 } && b.stats.underruns == 1)
    b.write(packet)
    read()
    #expect(left.allSatisfy { $0 == 0 })                // restarts only at the target again
    #expect(b.stats.depthFrames == 480)
}

@Test func playoutDropsWhenTooMuchWaitsAndFollowsJitter() {
    let b = PlayoutBuffer()
    b.setJitter(0)
    #expect(b.stats.targetFrames == 1920)               // 20 ms floor -> 40 ms minimum
    b.setJitter(0.02)
    #expect(b.stats.targetFrames == 3840)               // 3 x 20 ms + 20 ms
    b.setJitter(1)
    #expect(b.stats.targetFrames == 5760)               // 120 ms maximum
    b.setJitter(0.02)
    b.write([Float](repeating: 0.1, count: 2 * 48000 / 5))   // 200 ms at once
    #expect(b.stats.depthFrames == 3840 && b.stats.droppedFrames == 9600 - 3840)
}
