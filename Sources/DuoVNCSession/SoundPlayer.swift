import Foundation
import AVFoundation
import RFBMedia

/// Plays a `PlayoutBuffer` (the Mac's sound, 48 kHz stereo) through AVAudioEngine. On iOS the caller
/// activates the audio session first (the app's `AudioSessionOwner`); this type never touches it.
public final class SoundPlayer {
    private let buffer: PlayoutBuffer
    private var engine: AVAudioEngine?

    public init(buffer: PlayoutBuffer) { self.buffer = buffer }

    public var isPlaying: Bool { engine?.isRunning ?? false }

    public func start() throws {
        guard engine == nil else { return }
        let engine = AVAudioEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(PlayoutBuffer.sampleRate), channels: 2) else { return }
        let buffer = self.buffer
        let source = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList in
            let list = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard list.count >= 2, let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            buffer.read(frames: Int(frameCount), left: l, right: r)
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        try engine.start()
        self.engine = engine
    }

    public func stop() {
        engine?.stop()
        engine = nil
    }
}
