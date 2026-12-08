import SwiftUI

// MARK: - Activity Animation Size
enum ActivityAnimationSize {
    case small   // For NotificationTray
    case medium  // For LibraryTabView refresh overlay
    case large   // For NoMusicEmptyStateView
    
    var dimensions: CGFloat {
        switch self {
        case .small: return 16
        case .medium: return 64
        case .large: return 88
        }
    }
    
    var lineWidth: CGFloat {
        switch self {
        case .small: return 2
        case .medium: return 4
        case .large: return 5
        }
    }
    
    var iconSize: CGFloat {
        switch self {
        case .small: return 8
        case .medium: return 24
        case .large: return 32
        }
    }
    
    var showIcon: Bool {
        switch self {
        case .small: return true
        case .medium, .large: return true
        }
    }
    
    var useSystemIcon: Bool {
        switch self {
        case .small: return true
        case .medium, .large: return false
        }
    }
}

#if os(macOS)

// MARK: - Activity Animation View
struct ActivityAnimation: View {
    let size: ActivityAnimationSize
    @Binding var isAnimating: Bool
    
    init(size: ActivityAnimationSize = .medium, isAnimating: Binding<Bool> = .constant(true)) {
        self.size = size
        self._isAnimating = isAnimating
    }
    
    var body: some View {
        ActivityAnimationRepresentable(size: size, isAnimating: $isAnimating)
            .frame(width: size.dimensions, height: size.dimensions)
    }
}

// MARK: - Internal NSViewRepresentable
struct ActivityAnimationRepresentable: NSViewRepresentable {
    let size: ActivityAnimationSize
    @Binding var isAnimating: Bool
    
    func makeNSView(context: Context) -> NSView {
        let containerView = NSView(frame: NSRect(x: 0, y: 0, width: size.dimensions, height: size.dimensions))
        containerView.wantsLayer = true
        containerView.layer?.masksToBounds = false
        
        // Create the progress arc layer
        let progressLayer = createProgressLayer()
        containerView.layer?.addSublayer(progressLayer)
        context.coordinator.progressLayer = progressLayer
        
        // Create the icon layer if needed
        if size.showIcon {
            let iconLayer = createIconLayer()
            containerView.layer?.addSublayer(iconLayer)
            context.coordinator.iconLayer = iconLayer
        }
        
        // Only start animations if actually animating
        if isAnimating {
            startAnimations(progressLayer: progressLayer, iconLayer: context.coordinator.iconLayer)
        }
        
        return containerView
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {
        guard let progressLayer = context.coordinator.progressLayer else { return }
        
        if isAnimating {
            if progressLayer.animation(forKey: "rotation") == nil {
                startAnimations(progressLayer: progressLayer, iconLayer: context.coordinator.iconLayer)
            }
        } else {
            stopAnimations(progressLayer: progressLayer, iconLayer: context.coordinator.iconLayer)
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    class Coordinator {
        var progressLayer: CAShapeLayer?
        var iconLayer: CALayer?
        
        deinit {
            progressLayer?.removeAllAnimations()
            iconLayer?.removeAllAnimations()
        }
    }
}

// MARK: - Helper Methods for ActivityAnimationRepresentable

private extension ActivityAnimationRepresentable {
    // MARK: - Layer Creation
    
    func createProgressLayer() -> CAShapeLayer {
        let progressLayer = makeArcShapeLayer()
        guard size != .small else { return progressLayer }
        return wrapWithAccentGradient(progressLayer)
    }

    func createIconLayer() -> CALayer {
        let iconLayer = CALayer()
        let iconSize = size.iconSize
        iconLayer.frame = CGRect(
            x: (size.dimensions - iconSize) / 2,
            y: (size.dimensions - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
        iconLayer.contents = size.useSystemIcon ? makeSystemIcon(size: iconSize) : makeCustomIcon(size: iconSize)
        if iconLayer.contents != nil {
            iconLayer.contentsGravity = .resizeAspect
            iconLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        }
        return iconLayer
    }
    
    // MARK: - Animations
    
    func startAnimations(progressLayer: CAShapeLayer, iconLayer: CALayer?) {
        progressLayer.removeAllAnimations()
        iconLayer?.removeAllAnimations()
        
        let rotationAnimation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotationAnimation.fromValue = 0
        rotationAnimation.toValue = 2 * Double.pi
        rotationAnimation.duration = 1.5
        rotationAnimation.repeatCount = .infinity
        rotationAnimation.isRemovedOnCompletion = false
        rotationAnimation.fillMode = .forwards
        rotationAnimation.timingFunction = CAMediaTimingFunction(name: .linear)
        
        progressLayer.add(rotationAnimation, forKey: "rotation")
        
        if let iconLayer = iconLayer, size != .small {
            let scaleAnimation = CAKeyframeAnimation(keyPath: "transform.scale")
            scaleAnimation.values = [1.0, 1.1, 1.0, 0.9, 1.0]
            scaleAnimation.keyTimes = [0, 0.25, 0.5, 0.75, 1.0]
            scaleAnimation.duration = 2.0
            scaleAnimation.repeatCount = .infinity
            scaleAnimation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scaleAnimation.isRemovedOnCompletion = false
            
            let opacityAnimation = CAKeyframeAnimation(keyPath: "opacity")
            opacityAnimation.values = [0.7, 1.0, 0.7]
            opacityAnimation.keyTimes = [0, 0.5, 1.0]
            opacityAnimation.duration = 1.5
            opacityAnimation.repeatCount = .infinity
            opacityAnimation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            opacityAnimation.isRemovedOnCompletion = false
            
            iconLayer.add(scaleAnimation, forKey: "scale")
            iconLayer.add(opacityAnimation, forKey: "opacity")
        }
    }
    
    func stopAnimations(progressLayer: CAShapeLayer, iconLayer: CALayer?) {
        progressLayer.removeAllAnimations()
        iconLayer?.removeAllAnimations()
        
        progressLayer.transform = CATransform3DIdentity
        iconLayer?.transform = CATransform3DIdentity
        iconLayer?.opacity = 1.0
    }
}

// MARK: - iOS Implementation

#else
import UIKit

struct ActivityAnimation: View {
    let size: ActivityAnimationSize
    @Binding var isAnimating: Bool
    
    init(size: ActivityAnimationSize = .medium, isAnimating: Binding<Bool> = .constant(true)) {
        self.size = size
        self._isAnimating = isAnimating
    }
    
    @State private var isRotating = false
    
    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [.accentColor, .accentColor.opacity(0.4)]),
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: size.lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(isRotating ? 360 : 0))
                .frame(width: size.dimensions, height: size.dimensions)
                .onAppear {
                    guard isAnimating else { return }
                    isRotating = true
                }
                .onChange(of: isAnimating) { _, animating in
                    withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                        isRotating = animating
                    }
                }
            
            if size.showIcon {
                Image(systemName: Icons.musicNote)
                    .font(.system(size: size.iconSize, weight: .bold))
                    .foregroundColor(.accentColor)
            }
        }
        .animation(.linear(duration: 1.5).repeatForever(autoreverses: false), value: isRotating)
        .frame(width: size.dimensions, height: size.dimensions)
    }
}
#endif
