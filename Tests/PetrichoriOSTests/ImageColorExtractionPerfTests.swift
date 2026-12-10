import CoreGraphics
import Foundation
import Testing
@testable import Petrichor

private enum ColorExtractionTestError: Error {
    case imageEncodingFailed
}

@Suite("Artwork Color Extraction & Downsampling")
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

    private static func makeTopRedBottomBlueJPEG() throws -> Data {
        let size = 64
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw ColorExtractionTestError.imageEncodingFailed }
        // In CGContext coordinates, y=0 is bottom and y=size/2 is top.
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size / 2))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: size / 2, width: size, height: size / 2))
        guard let image = ctx.makeImage(), let data = ImageUtils.encodeJPEG(image, quality: 0.95) else {
            throw ColorExtractionTestError.imageEncodingFailed
        }
        return data
    }

    @Test func downsampleCGImageRespectsTargetMaxPixelSize() throws {
        let jpeg = try Self.makeSyntheticJPEG(width: 960, height: 960, seed: 42)
        let small = ImageUtils.downsampleCGImage(from: jpeg, maxPixelSize: 64)
        #expect(small != nil)
        #expect((small?.width ?? 0) <= 64)
        #expect((small?.height ?? 0) <= 64)
    }

    @MainActor
    @Test func dominantAndAverageColorExtractionAreDeterministicAndPreserveBottomLeftOrder() async throws {
        let jpegs = try (0..<10).map { try Self.makeSyntheticJPEG(width: 960, height: 960, seed: $0 + 500) }
        for (index, jpeg) in jpegs.enumerated() {
            let first = await ImageUtils.extractDominantColors(from: jpeg)
            let second = await ImageUtils.extractDominantColors(from: jpeg)
            #expect(first.count == 6)
            #expect(first == second)
            let avg = await ImageUtils.cachedAverageColor(id: "det-avg-\(UUID().uuidString)-\(index)", imageData: jpeg)
            #expect(avg.count == 1)
        }

        // Bottom-left origin parity with CoreImage: on equal saturation, bottom blue wins first.
        let split = try Self.makeTopRedBottomBlueJPEG()
        let splitColors = await ImageUtils.extractDominantColors(from: split)
        #expect(splitColors.count == 6)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        #if os(macOS)
        let resolved = splitColors[0].usingColorSpace(.deviceRGB)
        resolved?.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #else
        splitColors[0].getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #endif
        #expect(blue > red)
    }
}
