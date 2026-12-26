//
// PlayerBackdrop (iOS)
//
// Samples a 3x3 color mesh from the track's cover, blurred and exposure-
// normalized so pale and near-black sleeves both land in Apple Music's calm
// mid-dark band without boosting saturation. `PlayerBackground` drives a
// single GPU `MeshGradient` from these 9 colors instead of rotating oversized
// bitmaps on the CPU.
//

import CoreImage
import ImageIO
import SwiftUI
import UIKit

struct BackdropMesh: Equatable, Sendable {
    struct RGBColor: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double

        var color: Color {
            Color(red: red, green: green, blue: blue)
        }
    }

    /// Nine colors in row-major top-to-bottom order for a 3x3 `MeshGradient`.
    let colors: [RGBColor]

    var swiftUIColors: [Color] {
        colors.map(\.color)
    }
}

enum PlayerBackdrop {
    private final class MeshBox: NSObject {
        let mesh: BackdropMesh
        init(_ mesh: BackdropMesh) { self.mesh = mesh }
    }

    @MainActor private static let cache = NSCache<NSString, MeshBox>()

    /// Shared thread-safe Core Image context: Apple documents `CIContext`
    /// creation as expensive and recommends reusing one instance across renders.
    nonisolated private static let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

    @MainActor
    static func cached(for track: Track) -> BackdropMesh? {
        guard let key = cacheKey(for: track) else { return nil }
        return cache.object(forKey: key)?.mesh
    }

    @MainActor
    static func load(for track: Track) async -> BackdropMesh? {
        guard let key = cacheKey(for: track), let data = track.displayArtwork else { return nil }
        if let cached = cache.object(forKey: key)?.mesh { return cached }
        let mesh = await Task.detached(priority: .userInitiated) {
            render(from: data)
        }.value
        guard let mesh else { return nil }
        cache.setObject(MeshBox(mesh), forKey: key)
        return mesh
    }

    /// Keyed on thumbnail size so full-size artwork arriving moments later
    /// does not trigger a redundant re-sample of the same cover.
    @MainActor
    private static func cacheKey(for track: Track) -> NSString? {
        guard let data = track.displayArtwork else { return nil }
        return "\(track.albumId ?? -1)|\(track.id)|\(data.count)" as NSString
    }

    /// Average luminance the wash may have. Apple Music keeps a dark cover's
    /// surface as dark as the cover: a near-black one is lifted only to 0.13,
    /// a bright one is held at 0.36 so white text stays legible.
    private static let luminanceRange = 0.13...0.36

    nonisolated static func render(from data: Data) -> BackdropMesh? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let input = CIImage(cgImage: thumbnail)
        let extent = input.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let blurred = input
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(extent.width) / 4)
            .cropped(to: extent)

        let luminance = averageLuminance(of: blurred)
        let target = min(max(luminance, luminanceRange.lowerBound), luminanceRange.upperBound)
        let exposure = log2(target / max(luminance, 0.02))
        let exposed = blurred.applyingFilter(
            "CIExposureAdjust",
            parameters: [kCIInputEVKey: min(max(exposure, -2.0), 1.4)]
        )

        return sampleGrid(from: exposed)
    }

    /// Downscales the blurred, exposure-adjusted cover directly to a 3x3 RGBA8
    /// buffer in a single GPU/Core Image pass.
    nonisolated private static func sampleGrid(from image: CIImage) -> BackdropMesh? {
        let extent = image.extent
        let scaleX = 3.0 / extent.width
        let scaleY = 3.0 / extent.height
        let scaled = image
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        var pixels = [UInt8](repeating: 0, count: 3 * 3 * 4)
        ciContext.render(
            scaled,
            toBitmap: &pixels,
            rowBytes: 3 * 4,
            bounds: CGRect(x: 0, y: 0, width: 3, height: 3),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var colors: [BackdropMesh.RGBColor] = []
        colors.reserveCapacity(9)
        // Core Image renders bottom-to-top in bitmap memory; read rows 2→0 so
        // the top of the artwork stays at the top of the player surface.
        for row in stride(from: 2, through: 0, by: -1) {
            for col in 0..<3 {
                let offset = (row * 3 + col) * 4
                colors.append(
                    BackdropMesh.RGBColor(
                        red: Double(pixels[offset]) / 255.0,
                        green: Double(pixels[offset + 1]) / 255.0,
                        blue: Double(pixels[offset + 2]) / 255.0
                    )
                )
            }
        }
        return BackdropMesh(colors: colors)
    }

    nonisolated private static func averageLuminance(of image: CIImage) -> Double {
        let average = image.applyingFilter(
            "CIAreaAverage",
            parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)]
        )
        var pixel = [UInt8](repeating: 0, count: 4)
        ciContext.render(
            average,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255
    }
}
