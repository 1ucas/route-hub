import SwiftUI

/// A line of the graph.
struct Beam: Equatable {
    enum Look: Equatable {
        /// Connected: the dashes move from the agent to the MCP.
        case flowing
        /// Set up, with nothing connected now.
        case idle
        /// Not set up, or off.
        case missing
        /// Something is wrong.
        case stopped(Tone)
    }

    let from: CGPoint
    let to: CGPoint
    let look: Look
}

/// The lines of the graph, and the rings around the hub.
struct HubBeams: NSViewRepresentable {
    let beams: [Beam]
    let core: CGPoint
    let isAnimated: Bool

    func makeNSView(context: Context) -> HubBeamsView { HubBeamsView() }

    func updateNSView(_ view: HubBeamsView, context: Context) {
        view.isAnimated = isAnimated
        view.show(beams, core: core)
    }
}

final class HubBeamsView: LayerView {
    private var beams: [Beam] = []
    private var core = CGPoint.zero

    func show(_ beams: [Beam], core: CGPoint) {
        guard beams != self.beams || core != self.core else { return }
        self.beams = beams
        self.core = core
        redraw()
    }

    override func draw(into root: CALayer) {
        drawRings(into: root)
        for look in beams.map(\.look).uniqued() {
            let path = CGMutablePath()
            for beam in beams where beam.look == look {
                path.move(to: beam.from)
                path.addLine(to: beam.to)
            }
            let line = CAShapeLayer()
            line.frame = bounds
            line.path = path
            line.fillColor = nil
            line.lineWidth = 2
            line.lineCap = .round
            switch look {
            case .flowing:
                line.strokeColor = .white
                line.lineDashPattern = [5, 9]
                if isAnimated { line.add(flow, forKey: "flow") }
                root.addSublayer(brandGradient(masked: line))
                continue
            case .idle:
                line.strokeColor = Color.ink0.opacity(0.18).layerColor
            case .missing:
                line.strokeColor = Color.ink0.opacity(0.12).layerColor
                line.lineDashPattern = [2, 7]
            case .stopped(let tone):
                line.strokeColor = tone.color.opacity(0.4).layerColor
                line.lineDashPattern = [5, 9]
            }
            root.addSublayer(line)
        }
    }

    private func brandGradient(masked line: CAShapeLayer) -> CALayer {
        let gradient = CAGradientLayer()
        gradient.frame = bounds
        gradient.colors = Gradient.brand.stops.map(\.color.layerColor)
        gradient.locations = Gradient.brand.stops.map { NSNumber(value: $0.location) }
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.opacity = 0.85
        gradient.mask = line
        return gradient
    }

    private var flow: CAAnimation {
        let animation = CABasicAnimation(keyPath: "lineDashPhase")
        animation.fromValue = 0
        animation.toValue = -28
        animation.duration = 1.4
        return animation.forever(framesPerSecond: 30)
    }

    private func drawRings(into root: CALayer) {
        let period = 3.2
        for delay in isAnimated ? [0, period / 2] : [0] {
            let ring = CAShapeLayer()
            ring.bounds = CGRect(x: 0, y: 0, width: 92, height: 92)
            ring.position = core
            ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
            ring.fillColor = nil
            ring.strokeColor = Color.violet.opacity(0.5).layerColor
            ring.lineWidth = 1
            root.addSublayer(ring)
            guard isAnimated else {
                ring.transform = CATransform3DMakeScale(1.6, 1.6, 1)
                ring.opacity = 0.5
                continue
            }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 2.1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.8
            fade.toValue = 0
            let pulse = CAAnimationGroup()
            pulse.animations = [scale, fade]
            pulse.duration = period
            // In the past, so that both rings show from the start.
            pulse.timeOffset = delay
            pulse.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            ring.add(pulse.forever(framesPerSecond: 30), forKey: "pulse")
        }
    }
}

extension Sequence where Element: Equatable {
    fileprivate func uniqued() -> [Element] {
        reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
