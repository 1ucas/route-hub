import QuartzCore
import SwiftUI

/// Three soft lights that drift behind everything.
///
/// Core Animation moves them, as it does everything that never stops moving in this app: SwiftUI
/// would draw each frame itself, for as long as the window is open.
struct AuroraBackground: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> AuroraView { AuroraView() }
    func updateNSView(_ view: AuroraView, context: Context) { view.isAnimated = !reduceMotion }
}

final class AuroraView: LayerView {
    /// Positions and sizes are fractions of the width, except where the light hangs on the bottom.
    private struct Light {
        let color: Color
        let opacity: Double
        let x: CGFloat
        let y: CGFloat
        var hangsOnBottom = false
        let duration: CFTimeInterval
        var isReversed = false
    }

    private static let lights = [
        Light(color: .violet, opacity: 0.085, x: 0.135, y: 0.055, duration: 26),
        Light(color: .cyan, opacity: 0.055, x: 0.925, y: 0.155, duration: 32, isReversed: true),
        Light(color: .mint, opacity: 0.034, x: 0.495, y: 0.025, hangsOnBottom: true, duration: 38),
    ]
    /// The width of the falloff, and close to a bell curve.
    private static let radius: CGFloat = 0.42
    private static let falloff: [(location: Double, strength: Double)] = [
        (0, 1), (0.2, 0.88), (0.4, 0.58), (0.6, 0.27), (0.8, 0.07), (1, 0),
    ]

    override func draw(into root: CALayer) {
        let size = bounds.size
        for light in Self.lights {
            let layer = CAGradientLayer()
            layer.type = .radial
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
            layer.colors = Self.falloff.map { light.color.opacity(light.opacity * $0.strength).layerColor }
            layer.locations = Self.falloff.map { NSNumber(value: $0.location) }
            let side = size.width * Self.radius * 2
            layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            layer.position = CGPoint(
                x: size.width * light.x, y: size.width * light.y + (light.hangsOnBottom ? size.height : 0))
            root.addSublayer(layer)
            if isAnimated { layer.add(drift(light, width: size.width), forKey: "drift") }
        }
    }

    private func drift(_ light: Light, width: CGFloat) -> CAAnimation {
        let stops: [(x: CGFloat, y: CGFloat, scale: CGFloat)] = [
            (0, 0, 1), (0.04, 0.02, 1.06), (-0.03, -0.02, 0.97), (0, 0, 1),
        ]
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = (light.isReversed ? stops.reversed() : stops).map {
            CATransform3DScale(
                CATransform3DMakeTranslation($0.x * width, $0.y * width, 0), $0.scale, $0.scale, 1)
        }
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
        animation.duration = light.duration
        // Too slow to need more, and it draws the whole window.
        return animation.forever(framesPerSecond: 10)
    }
}
