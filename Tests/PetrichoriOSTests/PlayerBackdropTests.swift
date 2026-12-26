import Testing
import UIKit
@testable import Petrichor

/// The player surface keeps a dark cover dark, as Apple Music does, and holds
/// a bright one low enough for white text.
@Suite("Player backdrop brightness")
struct PlayerBackdropTests {
    private static func cover(white: CGFloat) throws -> Data {
        let size = CGSize(width: 96, height: 96)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(white: white, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return try #require(image.pngData())
    }

    @Test(arguments: [(0.05, 0.10...0.16), (0.20, 0.17...0.23), (0.50, 0.33...0.39), (1.0, 0.33...0.39)])
    func surfaceBrightnessFollowsTheCoverWithinItsRange(white: Double, expected: ClosedRange<Double>) throws {
        let mesh = try #require(PlayerBackdrop.render(from: Self.cover(white: white)))
        #expect(mesh.colors.count == 9)
        for color in mesh.colors {
            #expect(expected.contains(color.green), "cover \(white) painted \(color.green)")
        }
    }
}
