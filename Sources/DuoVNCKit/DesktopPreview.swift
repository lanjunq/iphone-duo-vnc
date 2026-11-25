import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// A small picture of a Mac's desktop for the home screen: big enough to tell the Macs apart, too
/// small to read text on. Tightly packed B, G, R, A pixels (alpha 255), like `Framebuffer`.
public struct DesktopPreview: Equatable, Sendable {
    /// The long side in pixels. A 1440-point-wide Mac shrinks about 4.5 times, a 4K screen 12 times:
    /// menu-bar and window text become a smear, the wallpaper and window layout stay recognizable.
    public static let longSide: Int = 320

    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    /// The preview size for a screen of `width` x `height`: long side `longSide`, never enlarged.
    public static func size(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (0, 0) }
        let scale: Double = min(1, Double(longSide) / Double(max(width, height)))
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// Shrinks a B, G, R, A screen (`width * 4` bytes per row) to `size(width:height:)`. Each preview pixel
    /// is the average of up to 4 x 4 samples spread over the screen pixels it covers. Nil for an empty
    /// screen or a buffer that is too short.
    public static func downscale(bgra: UnsafeRawBufferPointer, width: Int, height: Int) -> DesktopPreview? {
        let (w, h) = size(width: width, height: height)
        guard w > 0, h > 0, bgra.count >= width * height * 4 else { return nil }
        let src = bgra.bindMemory(to: UInt8.self)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for oy in 0..<h {
            let y0 = oy * height / h, y1 = max(y0 + 1, (oy + 1) * height / h)
            let ys = sampleOffsets(from: y0, to: y1)
            for ox in 0..<w {
                let x0 = ox * width / w, x1 = max(x0 + 1, (ox + 1) * width / w)
                let xs = sampleOffsets(from: x0, to: x1)
                var b = 0, g = 0, r = 0
                for y in ys {
                    let row = y * width
                    for x in xs {
                        let i = (row + x) * 4
                        b += Int(src[i]); g += Int(src[i + 1]); r += Int(src[i + 2])
                    }
                }
                let n = ys.count * xs.count
                let o = (oy * w + ox) * 4
                out[o] = UInt8(b / n); out[o + 1] = UInt8(g / n); out[o + 2] = UInt8(r / n)
            }
        }
        return DesktopPreview(width: w, height: h, pixels: out)
    }

    /// Up to 4 evenly spread positions in `lo..<hi`.
    private static func sampleOffsets(from lo: Int, to hi: Int) -> [Int] {
        let span = hi - lo
        let count = min(4, span)
        return (0..<count).map { lo + ($0 * 2 + 1) * span / (count * 2) }
    }

    /// JPEG bytes with no metadata: only the JFIF header and the sRGB color profile besides the picture
    /// (the small EXIF block ImageIO always writes is removed, see `removingMetadataSegments`).
    public func jpegData(quality: Double = 0.7) -> Data? {
        guard width > 0, height > 0, pixels.count == width * height * 4,
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Self.removingMetadataSegments(data as Data)
    }

    /// `jpeg` without its APP1 (EXIF, XMP) and APP13 (IPTC) segments; everything else is kept as is.
    /// Nil if the bytes are not a well-formed JPEG header.
    static func removingMetadataSegments(_ jpeg: Data) -> Data? {
        let b = [UInt8](jpeg)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var out: [UInt8] = [0xFF, 0xD8]
        var i = 2
        while i + 4 <= b.count {
            guard b[i] == 0xFF else { return nil }
            let marker = b[i + 1]
            if marker == 0xDA {                      // start of scan: the compressed picture follows
                out.append(contentsOf: b[i...])
                return Data(out)
            }
            let end = i + 2 + (Int(b[i + 2]) << 8 | Int(b[i + 3]))
            guard end <= b.count else { return nil }
            if marker != 0xE1 && marker != 0xED {
                out.append(contentsOf: b[i..<end])
            }
            i = end
        }
        return nil
    }
}

/// Stores one `DesktopPreview` per saved host as `<host id>.jpg` in one directory; the file holds the
/// picture only, and its name is the host's id. Meant for a directory that is not backed up (the
/// app passes its Caches folder, which the system may also empty: a lost preview just shows the
/// placeholder). Files are written with complete file protection, so they cannot be read while the
/// device is locked. Thread-safe (internally locked).
public final class PreviewStore: @unchecked Sendable {
    public let directory: URL
    private let lock = NSLock()

    /// How preview files are written: atomically, readable only while the device is unlocked.
    public static let writingOptions: Data.WritingOptions = [.atomic, .completeFileProtection]

    public init(directory: URL) {
        self.directory = directory
    }

    public func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".jpg")
    }

    /// Replaces the preview of `id`. The directory is created on first use and excluded from backups.
    public func save(_ preview: DesktopPreview, for id: UUID) throws {
        guard let data = preview.jpegData() else { throw HostStoreError.ioFailed("cannot encode the preview") }
        try lock.withLock {
            do {
                if !FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    var dir = directory
                    try dir.setResourceValues(values)
                }
                try data.write(to: fileURL(for: id), options: Self.writingOptions)
            } catch {
                throw HostStoreError.ioFailed(error.localizedDescription)
            }
        }
    }

    /// The stored JPEG of `id`, or nil (none, or unreadable).
    public func data(for id: UUID) -> Data? {
        lock.withLock { try? Data(contentsOf: fileURL(for: id)) }
    }

    /// Ids that have a stored preview.
    public func storedIDs() -> Set<UUID> {
        lock.withLock { idsUnlocked() }
    }

    /// Deletes the preview of `id` (no error if absent).
    public func remove(id: UUID) throws {
        try lock.withLock { try removeUnlocked(id) }
    }

    /// Deletes every preview whose host is not in `ids` (all of them for an empty set).
    public func removeAll(except ids: Set<UUID> = []) throws {
        try lock.withLock {
            for id in idsUnlocked() where !ids.contains(id) {
                try removeUnlocked(id)
            }
        }
    }

    private func idsUnlocked() -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.compactMap { (name: String) -> UUID? in
            name.hasSuffix(".jpg") ? UUID(uuidString: String(name.dropLast(4))) : nil
        })
    }

    private func removeUnlocked(_ id: UUID) throws {
        let url = fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw HostStoreError.ioFailed(error.localizedDescription)
        }
    }

    /// Whether a host's preview still shows the right Mac after an edit: not once the address or the
    /// port points somewhere else.
    public static func keepsPreview(from old: SavedHost, to new: SavedHost) -> Bool {
        old.host == new.host && old.port == new.port
    }
}
