//
//  ImageColorExtraction.swift
//  Petrichor
//
//  Dominant/average artwork color extraction and bounded MainActor color cache.
//

import CoreGraphics
import ImageIO
import SwiftUI

extension ImageUtils {
    private struct DominantColorSample: Sendable {
        let hue: Double
        let saturation: Double
        let brightness: Double
    }

    private struct ArtworkColorCacheKey: Hashable {
        enum Variant: Int {
            case dominant
            case lightGradient
            case darkGradient
            case average
        }

        let id: String
        let variant: Variant
        let fingerprint: String

        init(id: String, variant: Variant, imageData: Data) {
            self.id = id
            self.variant = variant
            self.fingerprint = ArtworkCacheKey.data(imageData)
        }
    }

    @MainActor private static var colorCache: [ArtworkColorCacheKey: [PlatformColor]] = [:]
    @MainActor private static var colorCacheOrder: [ArtworkColorCacheKey] = []
    private static let colorCacheLimit = 256

    @MainActor
    private static func storeCachedColors(_ colors: [PlatformColor], for key: ArtworkColorCacheKey) {
        if colorCache[key] == nil {
            colorCacheOrder.append(key)
        }
        colorCache[key] = colors
        while colorCacheOrder.count > colorCacheLimit {
            let evicted = colorCacheOrder.removeFirst()
            colorCache.removeValue(forKey: evicted)
        }
    }

    /// Extract dominant colors from image data using grid-based sampling with diversity selection.
    @MainActor
    static func extractDominantColors(
        from imageData: Data,
        colorCount: Int = 6
    ) async -> [PlatformColor] {
        let samples = await Task.detached(priority: .userInitiated) {
            extractDominantColorSamples(from: imageData, colorCount: colorCount)
        }.value
        return samples.map {
            PlatformColor(
                hue: CGFloat($0.hue),
                saturation: CGFloat($0.saturation),
                brightness: CGFloat($0.brightness),
                alpha: 1
            )
        }
    }

    /// Downsamples encoded image bytes directly through ImageIO without decoding
    /// the full-resolution source bitmap into memory.
    nonisolated static func downsampleCGImage(from imageData: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated private static func extractDominantColorSamples(
        from imageData: Data,
        colorCount: Int
    ) -> [DominantColorSample] {
        guard let thumbnail = downsampleCGImage(from: imageData, maxPixelSize: 64) else { return [] }
        let candidates = sampleColorGrid(cgImage: thumbnail, gridSize: 4)
        guard !candidates.isEmpty else { return [] }
        return selectDiverseSamples(from: candidates, count: colorCount)
    }

    /// Downscales the thumbnail directly into a `gridSize × gridSize` RGBA8 bitmap
    /// in a single CPU pass instead of creating a `CIContext` and running 16 full-res
    /// `CIAreaAverage` filters.
    nonisolated private static func sampleColorGrid(cgImage: CGImage, gridSize: Int) -> [DominantColorSample] {
        var pixels = [UInt8](repeating: 0, count: gridSize * gridSize * 4)
        guard let context = CGContext(
            data: &pixels,
            width: gridSize,
            height: gridSize,
            bitsPerComponent: 8,
            bytesPerRow: gridSize * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return [] }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: gridSize, height: gridSize))

        var candidates: [DominantColorSample] = []
        candidates.reserveCapacity(gridSize * gridSize)
        // Traverse rows bottom-to-top to match CoreImage's bottom-left origin so
        // tie-breaking in `selectDiverseSamples` picks identical cells.
        for row in (0..<gridSize).reversed() {
            for col in 0..<gridSize {
                let offset = (row * gridSize + col) * 4
                let red = min(max(Double(pixels[offset]) / 255.0, 0.05), 0.9)
                let green = min(max(Double(pixels[offset + 1]) / 255.0, 0.05), 0.9)
                let blue = min(max(Double(pixels[offset + 2]) / 255.0, 0.05), 0.9)
                candidates.append(hsv(red: red, green: green, blue: blue))
            }
        }
        return candidates
    }

    nonisolated private static func selectDiverseSamples(
        from candidates: [DominantColorSample],
        count: Int
    ) -> [DominantColorSample] {
        guard let mostSaturated = candidates.max(by: { $0.saturation < $1.saturation }) else { return [] }
        var selected = [mostSaturated]

        while selected.count < min(count, candidates.count) {
            var bestIdx = 0
            var bestDist: Double = -1

            for (index, candidate) in candidates.enumerated() {
                let minDist = selected
                    .map { sample in
                        let hueDelta = min(abs(candidate.hue - sample.hue), 1 - abs(candidate.hue - sample.hue))
                        return hueDelta * hueDelta * 4
                            + pow(candidate.saturation - sample.saturation, 2)
                            + pow(candidate.brightness - sample.brightness, 2)
                    }
                    .min() ?? 0
                if minDist > bestDist {
                    bestDist = minDist
                    bestIdx = index
                }
            }
            selected.append(candidates[bestIdx])
        }
        return selected
    }

    nonisolated private static func hsv(red: Double, green: Double, blue: Double) -> DominantColorSample {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        let saturation = maximum == 0 ? 0 : delta / maximum
        let hue: Double
        if delta == 0 {
            hue = 0
        } else if maximum == red {
            hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) / 6
        } else if maximum == green {
            hue = (((blue - red) / delta) + 2) / 6
        } else {
            hue = (((red - green) / delta) + 4) / 6
        }
        return DominantColorSample(hue: hue < 0 ? hue + 1 : hue, saturation: saturation, brightness: maximum)
    }

    static func backgroundGradientColors(from colors: [PlatformColor], isDark: Bool) -> [Color] {
        colors.map { color -> Color in
            guard let rgb = color.rgb() else { return Color(platformColor: color) }

            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            var alpha: CGFloat = 0
            rgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

            brightness = isDark ? min(brightness, 0.55) : max(brightness, 0.6)
            saturation = min(saturation, isDark ? 0.8 : 0.7)

            return Color(platformColor: PlatformColor(
                hue: hue,
                saturation: saturation,
                brightness: brightness,
                alpha: alpha
            ))
        }
    }

    // MARK: - Cached Color Lookups

    @MainActor
    static func cachedDominantColors(id: String, imageData: Data) async -> [PlatformColor] {
        let cacheKey = ArtworkColorCacheKey(id: id, variant: .dominant, imageData: imageData)
        if let cached = colorCache[cacheKey] { return cached }

        let colors = await extractDominantColors(from: imageData)
        if let cached = colorCache[cacheKey] { return cached }
        storeCachedColors(colors, for: cacheKey)
        return colors
    }

    @MainActor
    static func cachedAverageColor(id: String, imageData: Data) async -> [PlatformColor] {
        let cacheKey = ArtworkColorCacheKey(id: id, variant: .average, imageData: imageData)
        if let cached = colorCache[cacheKey] { return cached }
        let rgb = await Task.detached(priority: .userInitiated) {
            averageColorComponents(from: imageData)
        }.value
        let colors = rgb.map { [PlatformColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: 1)] } ?? []
        storeCachedColors(colors, for: cacheKey)
        return colors
    }

    @MainActor
    static func cachedAverageColorIfAvailable(id: String, imageData: Data) -> [PlatformColor]? {
        colorCache[ArtworkColorCacheKey(id: id, variant: .average, imageData: imageData)]
    }

    nonisolated private static func averageColorComponents(
        from imageData: Data
    ) -> (red: CGFloat, green: CGFloat, blue: CGFloat)? {
        guard let thumbnail = downsampleCGImage(from: imageData, maxPixelSize: 64) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (CGFloat(pixel[0]) / 255, CGFloat(pixel[1]) / 255, CGFloat(pixel[2]) / 255)
    }

    @MainActor
    static func cachedDominantColorsIfAvailable(id: String, imageData: Data) -> [PlatformColor]? {
        colorCache[ArtworkColorCacheKey(id: id, variant: .dominant, imageData: imageData)]
    }

    @MainActor
    static func headerDominantColor(id: String, imageData: Data) async -> PlatformColor? {
        if let cached = cachedDominantColorsIfAvailable(id: id, imageData: imageData)?.first {
            return cached
        }
        let dominant = await cachedDominantColors(id: id, imageData: imageData).first
        guard !Task.isCancelled else { return nil }
        return dominant
    }

    @MainActor
    static func cachedBackgroundGradientColors(
        id: String,
        imageData: Data,
        isDark: Bool
    ) async -> [Color] {
        let variant: ArtworkColorCacheKey.Variant = isDark ? .darkGradient : .lightGradient
        let cacheKey = ArtworkColorCacheKey(id: id, variant: variant, imageData: imageData)
        if let cached = colorCache[cacheKey] {
            return cached.map { Color(platformColor: $0) }
        }

        let dominant = await cachedDominantColors(id: id, imageData: imageData)
        let adjusted = backgroundGradientColors(from: dominant, isDark: isDark)
        if let cached = colorCache[cacheKey] {
            return cached.map { Color(platformColor: $0) }
        }
        storeCachedColors(adjusted.map { PlatformColor.from($0) }, for: cacheKey)
        return adjusted
    }
}
