import Foundation

/// What the current connection holds down on the Mac: the one record of held input. `SessionController`
/// owns it, the UI asks the controller.
///
/// Kept twice over, because the pacer delays input: `queued` is what will be held once the queue is
/// delivered (locking releases that, through the queue), `delivered` is what the Mac holds now
/// (closing on purpose releases that, since the queue is dropped). `hardwareKeys` remembers which
/// keysyms a hardware key's press sent, so its release sends the same ones.
struct HeldInput: Equatable, Sendable {
    /// Buttons and keys down after a sequence of input messages.
    struct Pressed: Equatable, Sendable {
        private(set) var lastPointer: (x: Int, y: Int, buttons: UInt8)?
        /// In the order they went down.
        private(set) var keysDown: [UInt32] = []

        mutating func record(_ input: PacedInput) {
            switch input {
            case .pointer(let x, let y, let buttons):
                lastPointer = (x, y, buttons)
            case .key(let keysym, let down):
                if down {
                    keysDown.append(keysym)
                } else if let i = keysDown.lastIndex(of: keysym) {
                    keysDown.remove(at: i)
                }
            case .scroll:
                break
            }
        }

        /// The messages that let go of everything: a pointer message with no buttons at the last
        /// position, then the release of every key still down, last pressed first.
        var releases: [PacedInput] {
            var out: [PacedInput] = []
            if let p = lastPointer, p.buttons != 0 {
                out.append(.pointer(x: p.x, y: p.y, buttons: 0))
            }
            for keysym in keysDown.reversed() { out.append(.key(keysym: keysym, down: false)) }
            return out
        }

        static func == (a: Pressed, b: Pressed) -> Bool {
            a.keysDown == b.keysDown && a.lastPointer?.x == b.lastPointer?.x
                && a.lastPointer?.y == b.lastPointer?.y && a.lastPointer?.buttons == b.lastPointer?.buttons
        }
    }

    var queued = Pressed()
    var delivered = Pressed()
    /// Hardware keys (HID usage) whose press went to the Mac, with the keysyms it sent.
    private(set) var hardwareKeys: [Int: [UInt32]] = [:]

    mutating func hardwareKeyDown(usage: Int, keysyms: [UInt32]) {
        hardwareKeys[usage] = keysyms
    }

    /// The keysyms the hardware key `usage` sent when it went down, forgotten; nil if it sent none.
    mutating func hardwareKeyUp(usage: Int) -> [UInt32]? {
        hardwareKeys.removeValue(forKey: usage)
    }

    /// Hardware keys are released along with everything else (a lock), so later key-ups send nothing.
    mutating func forgetHardwareKeys() {
        hardwareKeys.removeAll()
    }

    /// The connection that held all this is gone.
    mutating func clear() {
        self = HeldInput()
    }
}
