import CoreImage
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#else
import AppKit
#endif

enum ImageUtils {
    /// Compress image data to HEIC or JPEG format, downscaling to fit within maxDimension while preserving aspect ratio.
    static func compressImage(
        from imageData: Data,
        maxDimension: CGFloat = 960,
        quality: CGFloat = 0.8,
        source: String? = nil,
        forceJPEG: Bool = false
    ) -> Data? {
        guard let decoded = decodeSourceImage(from: imageData, source: source) else {
            return nil
        }

        let targetSize = scaledSize(
            width: decoded.width,
            height: decoded.height,
            maxDimension: maxDimension
        )

        if let encoded = renderAndEncode(
            decoded.cgImage,
            targetSize: targetSize,
            quality: quality,
            forceJPEG: forceJPEG,
            source: source
        ) {
            return encoded
        }
        return resizeImage(from: imageData, to: targetSize)
    }

    private static func decodeSourceImage(
        from imageData: Data,
        source: String?
    ) -> (cgImage: CGImage, width: CGFloat, height: CGFloat)? {
        let contextLabel = source.map { " from \($0)" } ?? ""
        guard let imageSource = CGImageSourceCreateWithData(imageData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let srcWidth = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let srcHeight = props[kCGImagePropertyPixelHeight] as? CGFloat else {
            Logger.warning("Failed to read image properties\(contextLabel) (\(imageData.count) bytes)")
            return nil
        }

        let pixelLimit = CGFloat(AlbumArtFormat.maxArtworkPixelDimension)
        guard srcWidth <= pixelLimit && srcHeight <= pixelLimit else {
            Logger.warning("Skipping oversized artwork \(Int(srcWidth))x\(Int(srcHeight))\(contextLabel)")
            return nil
        }

        guard let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            Logger.warning("Failed to decode image\(contextLabel) (\(imageData.count) bytes)")
            return nil
        }
        return (cgImage, srcWidth, srcHeight)
    }

    private static func scaledSize(width: CGFloat, height: CGFloat, maxDimension: CGFloat) -> CGSize {
        guard width > maxDimension || height > maxDimension else {
            return CGSize(width: width, height: height)
        }
        let scale = min(maxDimension / width, maxDimension / height)
        return CGSize(width: (width * scale).rounded(.down), height: (height * scale).rounded(.down))
    }

    private static func renderAndEncode(
        _ cgImage: CGImage,
        targetSize: CGSize,
        quality: CGFloat,
        forceJPEG: Bool,
        source: String?
    ) -> Data? {
        guard let context = CGContext(
            data: nil,
            width: Int(targetSize.width),
            height: Int(targetSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(origin: .zero, size: targetSize))
        guard let finalCGImage = context.makeImage() else { return nil }

        let encoded = forceJPEG
            ? encodeJPEG(finalCGImage, quality: quality)
            : encodeArtwork(finalCGImage, quality: quality)
        if encoded == nil {
            let logContext = source.map { " from \($0)" } ?? ""
            Logger.warning("HEIC encoding failed\(logContext), falling back to JPEG")
        }
        return encoded
    }

    /// Generate a display thumbnail from artwork data, downscaling to fit within
    /// maxDimension while preserving aspect ratio.
    static func makeThumbnail(
        from imageData: Data,
        maxDimension: CGFloat = 420,
        source: String? = nil
    ) -> Data? {
        compressImage(from: imageData, maxDimension: maxDimension, source: source, forceJPEG: true)
    }

    /// True when `data` starts with the JPEG SOI marker.
    static func isJPEG(_ data: Data) -> Bool {
        data.count > 2 && data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xD8
    }

    /// Encode artwork as HEIC on devices, JPEG where software HEVC can deadlock.
    static func encodeArtwork(_ cgImage: CGImage, quality: CGFloat = 0.8) -> Data? {
        // Software HEVC hangs in the simulator as well as on Intel, blocking
        // scan workers and subsequent artwork loads. Keep encoding in this seam.
        #if arch(x86_64) || targetEnvironment(simulator)
        return encodeJPEG(cgImage, quality: quality)
        #else
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, [
            kCGImageDestinationLossyCompressionQuality: quality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            Logger.warning("Failed to encode image as HEIC")
            return nil
        }
        return data as Data
        #endif
    }

    /// Encode a CGImage as JPEG data.
    static func encodeJPEG(_ cgImage: CGImage, quality: CGFloat = 0.8) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, [
            kCGImageDestinationLossyCompressionQuality: quality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            Logger.warning("Failed to encode image as JPEG")
            return nil
        }
        return data as Data
    }

    /// Resize an image from Data to specified size and return as JPEG Data.
    static func resizeImage(from imageData: Data, to size: CGSize, compressionFactor: Float = 0.8) -> Data? {
        guard let imageSource = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, [
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            return nil
        }

        let width = Int(size.width)
        let height = Int(size.height)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let resizedCG = context.makeImage() else { return nil }
        return encodeJPEG(resizedCG, quality: CGFloat(compressionFactor))
    }
}
