import QuartzCore
import SwiftUI

/// A push button: the brand gradient for the main action of a place, a quiet surface for the rest.
struct HubButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind = Kind.secondary

    func makeBody(configuration: Configuration) -> some View {
        Face(kind: kind, configuration: configuration)
    }

    private struct Face: View {
        let kind: Kind
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: kind == .primary ? .semibold : .medium))
                .foregroundStyle(kind == .primary ? .inkOnBrand : isHovered ? .ink0 : .ink2)
                .padding(.horizontal, 16)
                .frame(height: 33)
                .background { surface }
                .brightness(isHovered && kind == .primary ? 0.04 : 0)
                .offset(y: isHovered && !configuration.isPressed ? -1 : 0)
                .opacity(isEnabled ? 1 : 0.55)
                .contentShape(.rect)
                .onHover { isHovered = $0 && isEnabled }
                .animation(Theme.easeOut, value: isHovered)
        }

        @ViewBuilder private var surface: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.small)
            switch kind {
            case .primary:
                shape.fill(LinearGradient.brand(aspect: 3.3))
                    .shadow(color: .brandGlow.opacity(0.3), radius: 8, y: 4)
            case .secondary:
                shape.fill(isHovered ? .controlHover : .control)
                    .overlay { shape.strokeBorder(isHovered ? .borderMuted : .borderSubtle) }
            }
        }
    }
}

extension ButtonStyle where Self == HubButtonStyle {
    static var hubPrimary: HubButtonStyle { HubButtonStyle(kind: .primary) }
    static var hubSecondary: HubButtonStyle { HubButtonStyle() }
}

/// An icon without a surface until the pointer is over it.
struct IconButtonStyle: ButtonStyle {
    /// Whether what the button opens is open.
    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        Face(isActive: isActive, configuration: configuration)
    }

    private struct Face: View {
        let isActive: Bool
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(isHovered || isActive ? .ink0 : .ink3)
                .frame(width: 32, height: 32)
                .background(isHovered || isActive ? .control : .clear, in: .rect(cornerRadius: Theme.Radius.small))
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}

/// One of the app's own icons, at a size and in the current color.
struct Icon: View {
    let image: ImageResource
    var size: CGFloat = 16

    init(_ image: ImageResource, size: CGFloat = 16) {
        self.image = image
        self.size = size
    }

    var body: some View {
        Image(image).resizable().frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A dot with a glow. It pulses when it asks for attention.
struct StatusDot: View {
    let tone: Tone
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PulsingDot(color: tone.color, glows: tone != .neutral, isAnimated: tone.isProblem && !reduceMotion)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}

private struct PulsingDot: NSViewRepresentable {
    let color: Color
    let glows: Bool
    let isAnimated: Bool

    func makeNSView(context: Context) -> PulsingDotView { PulsingDotView() }

    func updateNSView(_ view: PulsingDotView, context: Context) {
        view.isAnimated = isAnimated
        view.show(color, glows: glows)
    }
}

private final class PulsingDotView: LayerView {
    private var color = Color.clear
    private var glows = false

    func show(_ color: Color, glows: Bool) {
        guard color != self.color || glows != self.glows else { return }
        self.color = color
        self.glows = glows
        redraw()
    }

    override func draw(into root: CALayer) {
        let dot = CALayer()
        dot.frame = bounds
        dot.cornerRadius = bounds.width / 2
        dot.backgroundColor = color.layerColor
        dot.shadowColor = color.layerColor
        dot.shadowOffset = .zero
        dot.shadowRadius = 4
        dot.shadowOpacity = glows ? 0.9 : 0
        root.addSublayer(dot)
        guard isAnimated else { return }
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.toValue = 0.75
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.toValue = 0.6
        let pulse = CAAnimationGroup()
        pulse.animations = [shrink, fade]
        pulse.duration = 1.2
        pulse.autoreverses = true
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(pulse.forever(framesPerSecond: 30), forKey: "pulse")
    }
}

/// A capsule with a dot and a short sentence.
struct StatusPill: View {
    let text: String
    let tone: Tone

    var body: some View {
        HStack(spacing: 7) {
            StatusDot(tone: tone)
            Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(tone.color)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(tone.color.opacity(tone == .neutral ? 0.1 : 0.13), in: .capsule)
        .overlay { Capsule().strokeBorder(tone.color.opacity(tone == .neutral ? 0.2 : 0.24)) }
    }
}

/// Text that acts, in the header of a panel.
struct LinkButtonStyle: ButtonStyle {
    enum Kind { case plain, accent, danger, warning }
    var kind = Kind.plain

    func makeBody(configuration: Configuration) -> some View {
        Face(kind: kind, configuration: configuration)
    }

    private struct Face: View {
        let kind: Kind
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: kind == .accent ? .semibold : .medium))
                .foregroundStyle(kind == .accent ? .ink0 : color)
                .padding(.horizontal, kind == .accent ? 12 : 8)
                .frame(height: 26)
                .background(color.opacity(fill), in: .rect(cornerRadius: 6))
                .overlay {
                    if kind == .accent { RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(0.5)) }
                }
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(.rect)
                .onHover { isHovered = $0 && isEnabled }
        }

        private var fill: Double {
            kind == .accent ? (isHovered ? 0.34 : 0.22) : (isHovered ? 0.12 : 0)
        }

        private var color: Color {
            switch kind {
            case .plain: .cyan
            case .accent: .violet
            case .danger: .danger
            case .warning: .warning
            }
        }
    }
}

extension ButtonStyle where Self == LinkButtonStyle {
    static func link(_ kind: LinkButtonStyle.Kind = .plain) -> LinkButtonStyle { LinkButtonStyle(kind: kind) }
}

/// A small square button with an icon on a quiet surface.
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(isHovered ? .ink0 : .ink3)
                .frame(width: 28, height: 28)
                .cardSurface(
                    isHovered ? .controlHover : .control, border: isHovered ? .borderMuted : .borderSubtle,
                    radius: Theme.Radius.small)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}

/// Copies a text, and says so for a moment.
struct CopyButton: View {
    let text: String
    let name: String
    @State private var hasCopied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            hasCopied = true
        } label: {
            Icon(hasCopied ? .Icons.check : .Icons.copy, size: 14)
        }
        .buttonStyle(TileButtonStyle())
        .help("Copy the \(name)")
        .accessibilityLabel(hasCopied ? "Copied" : "Copy the \(name)")
        .task(id: hasCopied) {
            guard hasCopied, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            hasCopied = false
        }
    }
}

struct HubToggleStyle: ToggleStyle {
    enum Size { case regular, small }
    var size = Size.regular
    var showsLabel = false

    func makeBody(configuration: Configuration) -> some View {
        Face(
            showsLabel: showsLabel,
            size: size == .regular ? CGSize(width: 42, height: 24) : CGSize(width: 32, height: 18),
            configuration: configuration)
    }

    private struct Face: View {
        let showsLabel: Bool
        let size: CGSize
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isOn = configuration.isOn
            Button { configuration.isOn.toggle() } label: {
                HStack(spacing: 12) {
                    if showsLabel { configuration.label }
                    track(isOn)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .animation(Theme.easeOut, value: isOn)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
        }

        private func track(_ isOn: Bool) -> some View {
            Capsule()
                .fill(isOn ? .confirm : .switchOff)
                .shadow(color: .confirm.opacity(isOn ? 0.4 : 0), radius: 6)
                .frame(width: size.width, height: size.height)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isEnabled ? .white : .ink3)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 2)
                        .frame(width: size.height - 4, height: size.height - 4)
                        .padding(2)
                }
        }
    }
}

/// A word or two about something, on a tint of its tone.
struct Badge: View {
    let text: String
    let tone: Tone

    init(_ text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .textCase(.uppercase)
            .tracking(0.4)
            .foregroundStyle(tone.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tone.color.opacity(0.12), in: .rect(cornerRadius: 5))
            .fixedSize()
    }
}

/// The name of a part of the page.
struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .eyebrowStyle(size: 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Something the user should know, with what to do about it.
struct Notice<Actions: View>: View {
    let title: String
    var detail: String?
    let tone: Tone
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            Icon(.Icons.shield, size: 16).foregroundStyle(tone.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.ink0)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .cardSurface(tone.color.opacity(0.1), border: tone.color.opacity(0.35), radius: Theme.Radius.medium)
        .accessibilityElement(children: .contain)
    }
}

extension Notice where Actions == EmptyView {
    init(title: String, detail: String? = nil, tone: Tone) {
        self.init(title: title, detail: detail, tone: tone) {}
    }
}
