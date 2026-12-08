import AppKit
import SwiftUI

extension ActivityAnimationRepresentable {
    func makeArcShapeLayer() -> CAShapeLayer {
        let progressLayer = CAShapeLayer()
        progressLayer.frame = CGRect(x: 0, y: 0, width: size.dimensions, height: size.dimensions)
        let center = CGPoint(x: size.dimensions / 2, y: size.dimensions / 2)
        let radius = (size.dimensions - size.lineWidth) / 2
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360 * 0.7, clockwise: true)
        progressLayer.path = path.cgPath
        progressLayer.strokeColor = NSColor.controlAccentColor.cgColor
        progressLayer.fillColor = NSColor.clear.cgColor
        progressLayer.lineWidth = size.lineWidth
        progressLayer.lineCap = .round
        progressLayer.strokeStart = 0
        progressLayer.strokeEnd = 1
        return progressLayer
    }

    func wrapWithAccentGradient(_ progressLayer: CAShapeLayer) -> CAShapeLayer {
        let gradientLayer = CAGradientLayer()
        gradientLayer.frame = progressLayer.bounds
        gradientLayer.colors = [
            NSColor.controlAccentColor.cgColor,
            NSColor.controlAccentColor.withAlphaComponent(0.5).cgColor
        ]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gradientLayer.mask = progressLayer

        let containerLayer = CAShapeLayer()
        containerLayer.frame = progressLayer.frame
        containerLayer.addSublayer(gradientLayer)
        return containerLayer
    }

    func makeSystemIcon(size iconSize: CGFloat) -> NSImage? {
        guard let sfImage = NSImage(systemSymbolName: Icons.musicNote, accessibilityDescription: nil) else {
            return nil
        }
        let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .bold)
            .applying(.init(hierarchicalColor: NSColor.controlAccentColor))
        return sfImage.withSymbolConfiguration(config)
    }

    func makeCustomIcon(size iconSize: CGFloat) -> NSImage? {
        guard let image = NSImage(named: "custom.music") else { return nil }
        let tintedImage = NSImage(size: NSSize(width: iconSize, height: iconSize))
        tintedImage.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSColor.controlAccentColor.set()
        let rect = NSRect(x: 0, y: 0, width: iconSize, height: iconSize)
        image.draw(in: rect)
        rect.fill(using: .sourceIn)
        tintedImage.unlockFocus()
        return tintedImage
    }
}

extension NSBezierPath {
    var cgPath: CGPath {
        let path = CGMutablePath()
        var points = [CGPoint](repeating: .zero, count: 3)

        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &points) {
            case .moveTo:
                path.move(to: points[0])
            case .lineTo:
                path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo:
                path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closePath:
                path.closeSubpath()
            case .quadraticCurveTo:
                path.addQuadCurve(to: points[1], control: points[0])
            @unknown default:
                break
            }
        }
        return path
    }
}
