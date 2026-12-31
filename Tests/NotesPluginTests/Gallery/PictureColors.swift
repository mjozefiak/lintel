#if DEBUG
import AppKit
import Testing

/// A picture's colours as 8-bit sRGB, for the tests that scan pictures (LIN-144). The bytes are copied once and each
/// distinct colour is converted once, by `colorAt(x:y:)?.usingColorSpace(.sRGB)`: that call for every pixel holds the
/// main actor for seconds, and Core Graphics, converting the whole picture, rounds some colours to the next value.
@MainActor final class PictureColors {
    let width: Int
    let height: Int
    /// Pixels in a point.
    let scale: CGFloat
    private let bitmap: NSBitmapImageRep
    private let bytes: Data
    private let bytesPerRow: Int
    private var known: [UInt32: [Int]] = [:]

    init(_ bitmap: NSBitmapImageRep) throws {
        // A pixel's four bytes are its key.
        try #require(bitmap.bitsPerPixel == 32 && !bitmap.isPlanar)
        let data = try #require(bitmap.bitmapData)
        self.bitmap = bitmap
        width = bitmap.pixelsWide
        height = bitmap.pixelsHigh
        scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        bytesPerRow = bitmap.bytesPerRow
        bytes = Data(bytes: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// Red, green and blue of one pixel, `y` counted from the top; `nil` outside the picture.
    func rgb(_ x: Int, _ y: Int) -> [Int]? {
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        let key = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: y * bytesPerRow + x * 4, as: UInt32.self) }
        if let rgb = known[key] { return rgb }
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
        let rgb = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        known[key] = rgb
        return rgb
    }
}

@MainActor
@Suite
struct PictureColorsTests {
    @Test("reads every pixel as colorAt does: rows from the top, its own channels, the colour space converted")
    func readsAsColorAt() throws {
        let (width, height) = (5, 3)
        // Rows padded past their pixels, as a bitmap may be.
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: width * 4 + 12,
                bitsPerPixel: 32))
        let data = try #require(bitmap.bitmapData)
        for y in 0..<height {
            for x in 0..<width {
                // Each pixel its own colour, premultiplied; the last column is half transparent.
                let alpha = x == width - 1 ? 128 : 255
                let pixel = data + y * bitmap.bytesPerRow + x * 4
                for (channel, value) in [20 + 50 * x, 30 + 90 * y, 200 - 40 * x, alpha].enumerated() {
                    pixel[channel] = UInt8(min(value, alpha))
                }
            }
        }
        let colors = try PictureColors(bitmap)
        var seen = Set<[Int]>()
        // Twice: the second time every colour is one already converted.
        for _ in 0..<2 {
            for y in 0..<height {
                for x in 0..<width {
                    let color = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let expected = [color.redComponent, color.greenComponent, color.blueComponent]
                        .map { Int(($0 * 255).rounded()) }
                    #expect(colors.rgb(x, y) == expected, "at \(x), \(y)")
                    seen.insert(expected)
                }
            }
        }
        #expect(seen.count == width * height, "\(seen)")
        #expect(colors.rgb(width, 0) == nil && colors.rgb(0, height) == nil && colors.rgb(-1, 0) == nil)
    }
}
#endif
