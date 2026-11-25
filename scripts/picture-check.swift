// Says whether a screenshot shows a remote desktop rather than a black or loading screen, for
// scripts/background-return.sh: the share of pixels with some channel above 80 must reach MIN_SHARE
// (the black screen and the dark loading screen have almost none; the demo desktop is mostly blue
// and white). Prints the share; exits 0 when it is enough, 1 when not, 2 when the file is unusable.
// usage: xcrun swift scripts/picture-check.swift SCREENSHOT.png [MIN_SHARE (default 0.2)]
import Foundation
import CoreGraphics
import ImageIO

let args: [String] = CommandLine.arguments
guard args.count >= 2,
      let source: CGImageSource = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image: CGImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    print("picture-check: cannot read \(args.dropFirst().first ?? "(no file)")")
    exit(2)
}
let minShare: Double = args.count >= 3 ? Double(args[2]) ?? 0.2 : 0.2
let width: Int = image.width, height: Int = image.height
var pixels: [UInt8] = [UInt8](repeating: 0, count: width * height * 4)
let drawn: Bool = pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
    guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return true
}
guard drawn else { print("picture-check: cannot decode \(args[1])"); exit(2) }
var lit: Int = 0
for i in stride(from: 0, to: pixels.count, by: 4) where max(pixels[i], pixels[i + 1], pixels[i + 2]) > 80 {
    lit += 1
}
let share: Double = Double(lit) / Double(max(1, width * height))
print(String(format: "%.3f", share))
exit(share >= minShare ? 0 : 1)
