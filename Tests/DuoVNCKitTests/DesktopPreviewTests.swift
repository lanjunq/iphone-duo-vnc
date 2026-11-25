import Foundation
import ImageIO
import Testing
@testable import DuoVNCKit

/// A B, G, R, A screen of one color.
private func solid(width: Int, height: Int, blue: UInt8, green: UInt8, red: UInt8) -> [UInt8] {
    var p = [UInt8](repeating: 255, count: width * height * 4)
    for i in stride(from: 0, to: p.count, by: 4) { p[i] = blue; p[i + 1] = green; p[i + 2] = red }
    return p
}

private func downscale(_ pixels: [UInt8], _ width: Int, _ height: Int) -> DesktopPreview? {
    pixels.withUnsafeBytes { DesktopPreview.downscale(bgra: $0, width: width, height: height) }
}

@Suite struct DesktopPreviewTests {
    @Test func sizeKeepsTheAspectAndNeverEnlarges() {
        #expect(DesktopPreview.size(width: 3840, height: 2160) == (320, 180))
        #expect(DesktopPreview.size(width: 2880, height: 1800) == (320, 200))
        #expect(DesktopPreview.size(width: 1080, height: 1920) == (180, 320))   // portrait screen
        #expect(DesktopPreview.size(width: 200, height: 100) == (200, 100))     // small: kept
        #expect(DesktopPreview.size(width: 0, height: 100) == (0, 0))
    }

    @Test func downscaleAveragesTheCoveredPixels() throws {
        // Fine black-and-white vertical stripes (one pixel each): text-sized detail averages to gray.
        let w = 1280, h = 800
        var p = solid(width: w, height: h, blue: 0, green: 0, red: 0)
        for y in 0..<h { for x in stride(from: 0, to: w, by: 2) { let i = (y * w + x) * 4; p[i] = 255; p[i + 1] = 255; p[i + 2] = 255 } }
        let preview = try #require(downscale(p, w, h))
        #expect(preview.width == 320 && preview.height == 200)
        #expect(preview.pixels.count == 320 * 200 * 4)
        for i in stride(from: 0, to: preview.pixels.count, by: 4) {
            #expect((96...160).contains(preview.pixels[i]))     // no stripe survives
            #expect(preview.pixels[i + 3] == 255)
        }
        // Large areas keep their color and position (left half red, right half blue).
        var halves = solid(width: w, height: h, blue: 0, green: 0, red: 200)
        for y in 0..<h { for x in (w / 2)..<w { let i = (y * w + x) * 4; halves[i] = 200; halves[i + 2] = 0 } }
        let split = try #require(downscale(halves, w, h))
        #expect(split.pixels[0] == 0 && split.pixels[2] == 200)
        let last = (split.width * split.height - 1) * 4
        #expect(split.pixels[last] == 200 && split.pixels[last + 2] == 0)
    }

    @Test func downscaleRejectsEmptyOrShortBuffers() {
        #expect(downscale([], 0, 0) == nil)
        #expect(downscale([0, 0, 0, 255], 10, 10) == nil)
    }

    @Test func jpegCarriesNoMetadata() throws {
        let preview = try #require(downscale(solid(width: 640, height: 400, blue: 40, green: 90, red: 160), 640, 400))
        let data = try #require(preview.jpegData())
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        #expect(props[kCGImagePropertyPixelWidth as String] as? Int == 320)
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary,
                    kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] {
            #expect(props[key as String] == nil)
        }
        #expect(data.count < 20_000)
    }
}

@Suite struct PreviewStoreTests {
    private func preview() throws -> DesktopPreview {
        try #require(downscale(solid(width: 64, height: 40, blue: 10, green: 20, red: 30), 64, 40))
    }

    @Test func saveReadRemove() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PreviewStore(directory: dir.appendingPathComponent("previews"))
        let a = UUID(), b = UUID()
        #expect(store.storedIDs().isEmpty)                 // no directory yet
        #expect(store.data(for: a) == nil)
        try store.save(try preview(), for: a)
        try store.save(try preview(), for: b)
        #expect(store.storedIDs() == [a, b])
        #expect(store.data(for: a) != nil)
        // The file name is the host id and nothing else.
        #expect(store.fileURL(for: a).lastPathComponent == a.uuidString + ".jpg")
        try store.remove(id: a)
        try store.remove(id: a)                            // absent: no error
        #expect(store.storedIDs() == [b])
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: a).path))
    }

    @Test func removeAllExceptKeepsOnlySavedHosts() throws {
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PreviewStore(directory: dir)
        let a = UUID(), b = UUID(), c = UUID()
        for id in [a, b, c] { try store.save(try preview(), for: id) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("notes.txt"))   // not a preview: left alone
        try store.removeAll(except: [b])
        #expect(store.storedIDs() == [b])
        try store.removeAll()
        #expect(store.storedIDs().isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.txt").path))
    }

    @Test func filesAreProtectedAndNotBackedUp() throws {
        #expect(PreviewStore.writingOptions.contains(.completeFileProtection))
        #expect(PreviewStore.writingOptions.contains(.atomic))
        let dir = try makeScratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let previews = dir.appendingPathComponent("previews")
        try PreviewStore(directory: previews).save(try preview(), for: UUID())
        #expect(try previews.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func previewSurvivesOnlyEditsThatKeepTheAddress() {
        let old = SavedHost(displayName: "Mac", host: "100.64.0.10", port: 5900)
        var renamed = old
        renamed.displayName = "Studio"
        renamed.lastConnectedAt = Date()
        #expect(PreviewStore.keepsPreview(from: old, to: renamed))
        var moved = old
        moved.host = "100.64.0.11"
        #expect(!PreviewStore.keepsPreview(from: old, to: moved))
        var otherPort = old
        otherPort.port = 5901
        #expect(!PreviewStore.keepsPreview(from: old, to: otherPort))
    }
}
