import Foundation
import AudioToolbox

public enum AudioCodecError: Error, Equatable { case status(OSStatus, String) }

func check(_ st: OSStatus, _ what: String) throws { if st != noErr { throw AudioCodecError.status(st, what) } }

/// Decodes raw AAC-ELD access units (one per RTP packet) to interleaved Float32 PCM with AudioToolbox.
/// `audioSpecificConfig` is the MPEG-4 AudioSpecificConfig (for example `f8e65132e000`, ELD with SBR,
/// or `f8e65000`, plain ELD).
public final class AACELDDecoder {
    public let sampleRate: Double
    public let channels: UInt32
    public let framesPerPacket: UInt32
    private var converter: AudioConverterRef?
    private let inBuffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 16, alignment: 16)
    private var pendingCount = 0
    private let pendingDesc = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)

    public init(audioSpecificConfig asc: [UInt8], sampleRate: Double = 48000, channels: UInt32 = 2,
                framesPerPacket: UInt32 = 480, sbr: Bool = true) throws {
        self.sampleRate = sampleRate
        self.channels = channels
        self.framesPerPacket = framesPerPacket
        var input = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: sbr ? kAudioFormatMPEG4AAC_ELD_SBR : kAudioFormatMPEG4AAC_ELD,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: framesPerPacket, mBytesPerFrame: 0,
            mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        var output = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4 * channels,
            mFramesPerPacket: 1, mBytesPerFrame: 4 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        try check(AudioConverterNew(&input, &output, &converter), "AudioConverterNew")
        var cookie = asc.first == 0x03 ? asc : esdsCookie(audioSpecificConfig: asc)
        try check(AudioConverterSetProperty(converter!, kAudioConverterDecompressionMagicCookie, UInt32(cookie.count), &cookie),
                  "magic cookie")
    }

    deinit {
        if let c = converter { AudioConverterDispose(c) }
        inBuffer.deallocate(); pendingDesc.deallocate()
    }

    /// Decodes one access unit; returns interleaved samples (framesPerPacket * channels, or fewer while priming).
    public func decode(_ accessUnit: [UInt8]) throws -> [Float] {
        precondition(accessUnit.count <= 1 << 16)
        accessUnit.withUnsafeBytes { inBuffer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        pendingCount = accessUnit.count
        pendingDesc.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(accessUnit.count))
        var out = [Float](repeating: 0, count: Int(framesPerPacket * channels) * 2)
        var frames = framesPerPacket * 2
        let st: OSStatus = out.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: channels, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            return AudioConverterFillComplexBuffer(converter!, Self.inputProc, Unmanaged.passUnretained(self).toOpaque(),
                                                   &frames, &list, nil)
        }
        // 1 = "no more input for now", returned by our callback after it has handed over the packet.
        guard st == noErr || st == 1 else { throw AudioCodecError.status(st, "decode") }
        return Array(out.prefix(Int(frames * channels)))
    }

    private static let inputProc: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, outDesc, user in
        let me = Unmanaged<AACELDDecoder>.fromOpaque(user!).takeUnretainedValue()
        if me.pendingCount == 0 { ioPackets.pointee = 0; return 1 }
        ioPackets.pointee = 1
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mData = me.inBuffer
        ioData.pointee.mBuffers.mDataByteSize = UInt32(me.pendingCount)
        ioData.pointee.mBuffers.mNumberChannels = me.channels
        outDesc?.pointee = me.pendingDesc
        me.pendingCount = 0
        return noErr
    }
}

/// Encodes interleaved Float32 PCM to AAC-ELD access units (tests only: makes known input for the decoder).
public final class AACELDEncoder {
    private var converter: AudioConverterRef?
    let channels: UInt32
    public let framesPerPacket: UInt32
    private var pcm = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var pcmCount = 0
    private var pcmOffset = 0

    public init(sampleRate: Double = 48000, channels: UInt32 = 2, framesPerPacket: UInt32 = 480, sbr: Bool = true,
                bitRate: UInt32 = 64000) throws {
        self.channels = channels
        self.framesPerPacket = framesPerPacket
        var input = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4 * channels,
            mFramesPerPacket: 1, mBytesPerFrame: 4 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        var output = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: sbr ? kAudioFormatMPEG4AAC_ELD_SBR : kAudioFormatMPEG4AAC_ELD,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: framesPerPacket, mBytesPerFrame: 0,
            mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)
        try check(AudioConverterNew(&input, &output, &converter), "AudioConverterNew(encoder)")
        var br = bitRate
        _ = AudioConverterSetProperty(converter!, kAudioConverterEncodeBitRate, 4, &br)
    }
    deinit { if let c = converter { AudioConverterDispose(c) }; pcm.deallocate() }

    public var magicCookie: [UInt8] {
        var size: UInt32 = 0
        guard AudioConverterGetPropertyInfo(converter!, kAudioConverterCompressionMagicCookie, &size, nil) == noErr, size > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: Int(size))
        _ = AudioConverterGetProperty(converter!, kAudioConverterCompressionMagicCookie, &size, &out)
        return Array(out.prefix(Int(size)))
    }

    /// Encodes all of `samples` (interleaved), returning the access units produced.
    public func encode(_ samples: [Float]) throws -> [[UInt8]] {
        pcm.deallocate()
        pcm = .allocate(capacity: max(1, samples.count))
        _ = UnsafeMutableBufferPointer(start: pcm, count: samples.count).initialize(from: samples)
        pcmCount = samples.count; pcmOffset = 0
        var units: [[UInt8]] = []
        while true {
            var buf = [UInt8](repeating: 0, count: 4096)
            var packets: UInt32 = 1
            var desc = AudioStreamPacketDescription()
            let st: OSStatus = buf.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: channels, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return AudioConverterFillComplexBuffer(converter!, Self.inputProc, Unmanaged.passUnretained(self).toOpaque(),
                                                       &packets, &list, &desc)
            }
            if packets == 0 { break }
            guard st == noErr || st == 1 else { throw AudioCodecError.status(st, "encode") }
            units.append(Array(buf.prefix(Int(desc.mDataByteSize))))
            if st == 1 { break }
        }
        return units
    }

    private static let inputProc: AudioConverterComplexInputDataProc = { _, ioPackets, ioData, _, user in
        let me = Unmanaged<AACELDEncoder>.fromOpaque(user!).takeUnretainedValue()
        let framesLeft = (me.pcmCount - me.pcmOffset) / Int(me.channels)
        if framesLeft <= 0 { ioPackets.pointee = 0; return 1 }
        let n = min(Int(ioPackets.pointee), framesLeft)
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(me.pcm + me.pcmOffset)
        ioData.pointee.mBuffers.mDataByteSize = UInt32(n * Int(me.channels) * 4)
        ioData.pointee.mBuffers.mNumberChannels = me.channels
        me.pcmOffset += n * Int(me.channels)
        ioPackets.pointee = UInt32(n)
        return noErr
    }
}

/// Writes 16-bit PCM WAV.
public func wavData(interleaved samples: [Float], sampleRate: Int, channels: Int) -> Data {
    var w = Data()
    func le32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    func le16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { w.append(contentsOf: $0) } }
    let dataBytes = UInt32(samples.count * 2)
    w.append(contentsOf: Array("RIFF".utf8)); le32(36 + dataBytes); w.append(contentsOf: Array("WAVE".utf8))
    w.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(UInt16(channels)); le32(UInt32(sampleRate))
    le32(UInt32(sampleRate * channels * 2)); le16(UInt16(channels * 2)); le16(16)
    w.append(contentsOf: Array("data".utf8)); le32(dataBytes)
    for s in samples {
        let v = Int16(max(-1, min(1, s)) * 32767)
        le16(UInt16(bitPattern: v))
    }
    return w
}

/// Wraps an AudioSpecificConfig in the MPEG-4 ES_Descriptor form AudioToolbox takes as the AAC
/// magic cookie (the same shape its own encoder returns): ES_Descriptor { DecoderConfigDescriptor
/// { objectType 0x40 (MPEG-4 audio), streamType audio, DecoderSpecificInfo = ASC }, SLConfig 2 }.
public func esdsCookie(audioSpecificConfig asc: [UInt8]) -> [UInt8] {
    func desc(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        let n = body.count
        return [tag, 0x80 | UInt8(n >> 21 & 0x7f), 0x80 | UInt8(n >> 14 & 0x7f), 0x80 | UInt8(n >> 7 & 0x7f), UInt8(n & 0x7f)] + body
    }
    let decoderSpecific = desc(0x05, asc)
    let decoderConfig = desc(0x04, [0x40, 0x14, 0x00, 0x18, 0x00, 0, 0, 0, 0, 0, 0, 0xfa, 0x00] + decoderSpecific)
    let sl = desc(0x06, [0x02])
    return desc(0x03, [0x00, 0x00, 0x00] + decoderConfig + sl)
}
