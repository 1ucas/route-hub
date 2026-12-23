import QuartzCore
import SwiftUI

/// A view that draws with layers of its own, again when its size changes. The origin is at the top
/// left, as in SwiftUI.
class LayerView: NSView {
    override var isFlipped: Bool { true }

    var isAnimated = true { didSet { if isAnimated != oldValue { redraw() } } }
    private var drawnSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func draw(into root: CALayer) {}

    func redraw() {
        guard let layer, bounds.width > 0 else { return }
        drawnSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        draw(into: layer)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        if bounds.size != drawnSize { redraw() }
    }

    /// Decoration: clicks go to what is behind, and VoiceOver skips it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

nonisolated extension Color {
    var layerColor: CGColor { NSColor(self).cgColor }
}

extension CAAnimation {
    /// Repeats without end. The rate is a limit: at the rate of the display, small movements would
    /// keep the Mac busy.
    func forever(framesPerSecond rate: Float) -> CAAnimation {
        repeatCount = .infinity
        isRemovedOnCompletion = false
        preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        return self
    }
}
