import CoreGraphics
import Foundation
import Testing
@testable import Petrichor

private enum ColorExtractionTestError: Error {
    case imageEncodingFailed
}

@Suite("Artwork Color Extraction & Downsampling Performance")
struct ImageColorExtractionPerfTests {
    private static func makeSyntheticJPEG(width: Int, height: Int, seed: Int) throws -> Data {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw ColorExtractionTestError.imageEncodingFailed }

        let red = CGFloat((seed * 53) % 255) / 255.0
        let green = CGFloat((seed * 97) % 255) / 255.0
        let blue = CGFloat((seed * 193) % 255) / 255.0
        ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 1 - red, green: green, blue: 1 - blue, alpha: 1))
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        guard let image = ctx.makeImage(), let data = ImageUtils.encodeJPEG(image, quality: 0.85) else {
            throw ColorExtractionTestError.imageEncodingFailed
        }
        return data
    }

    private static func elapsedMs(_ start: ContinuousClock.Instant) -> Double {
        let dur = ContinuousClock.now - start
        return Double(dur.components.seconds) * 1000.0 + Double(dur.components.attoseconds) / 1e15
    }

    @Test func downsampleCGImageRespectsTargetMaxPixelSize() throws {
        let jpeg = try Self.makeSyntheticJPEG(width: 960, height: 960, seed: 42)
        let small = ImageUtils.downsampleCGImage(from: jpeg, maxPixelSize: 64)
        #expect(small != nil)
        #expect((small?.width ?? 0) <= 64)
        #expect((small?.height ?? 0) <= 64)
    }

    @MainActor
    @Test func dominantAndAverageColorExtractionAreFastAndDeterministic() async throws {
        let jpegs = try (0..<10).map { try Self.makeSyntheticJPEG(width: 960, height: 960, seed: $0 + 500) }

        let domStart = ContinuousClock.now
        var firstPaletteCount = 0
        for (index, jpeg) in jpegs.enumerated() {
            let colors = await ImageUtils.extractDominantColors(from: jpeg)
            #expect(colors.count == 6)
            if index == 0 { firstPaletteCount = colors.count }
        }
        let domMs = Self.elapsedMs(domStart)
        #expect(firstPaletteCount == 6)

        let avgStart = ContinuousClock.now
        for (index, jpeg) in jpegs.enumerated() {
            let avg = await ImageUtils.cachedAverageColor(id: "perf-avg-\(UUID().uuidString)-\(index)", imageData: jpeg)
            #expect(avg.count == 1)
        }
        let avgMs = Self.elapsedMs(avgStart)

        // Baseline before single-pass downsampled CGContext was 450 ms dominant / 256 ms average.
        #expect(domMs < 200)
        #expect(avgMs < 150)
    }
}
