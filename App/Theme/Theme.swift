import SwiftUI

/// The look of the app, in one place: colors, gradients, sizes and type. Dark only.
enum Theme {
    /// The height macOS gives a title bar with a toolbar.
    static let topBarHeight: CGFloat = 52

    enum Radius {
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
    }

    static let easeOut = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.2)
}

nonisolated extension ShapeStyle where Self == Color {
    // Behind everything.
    static var backdrop: Color { Color(hex: 0x080813) }

    // Ink, from titles to details. `ink4` is too faint for text that matters.
    static var ink0: Color { Color(hex: 0xF5F6FC) }
    static var ink1: Color { Color(hex: 0xDFE2F2) }
    static var ink2: Color { Color(hex: 0xE0E5F8, opacity: 0.72) }
    static var ink3: Color { Color(hex: 0xE0E5F8, opacity: 0.5) }
    static var ink4: Color { Color(hex: 0xE0E5F8, opacity: 0.32) }
    /// On top of the brand gradient.
    static var inkOnBrand: Color { Color(hex: 0x0A0D1C) }

    // Brand.
    static var violet: Color { Color(hex: 0x8B7CFF) }
    static var cyan: Color { Color(hex: 0x47C8FF) }
    static var mint: Color { Color(hex: 0x3CE6B4) }
    static var brandGlow: Color { Color(hex: 0x6491FF) }

    // State.
    static var success: Color { Color(hex: 0x4EE6A8) }
    static var warning: Color { Color(hex: 0xFFBE64) }
    static var danger: Color { Color(hex: 0xFF7D7D) }
    /// A switch that is on, and the button that applies a change.
    static var confirm: Color { Color(hex: 0x34C77B) }
    static var switchOff: Color { Color(hex: 0xFFFFFF, opacity: 0.16) }

    // Surfaces.
    static var card: Color { Color(hex: 0xFFFFFF, opacity: 0.035) }
    static var cardHover: Color { Color(hex: 0xFFFFFF, opacity: 0.065) }
    static var control: Color { Color(hex: 0xFFFFFF, opacity: 0.07) }
    static var controlHover: Color { Color(hex: 0xFFFFFF, opacity: 0.12) }
    /// Holds text to read or write: fields, commands, output.
    static var sunken: Color { Color(hex: 0x02030A, opacity: 0.45) }
    /// Floats over the graph and the page, so it hides most of what is behind.
    static var raised: Color { Color(hex: 0x0E101E, opacity: 0.88) }

    static var dialog: Color { Color(hex: 0x0E101E) }

    static var borderSubtle: Color { Color(hex: 0xA0AADC, opacity: 0.1) }
    static var borderMuted: Color { Color(hex: 0xA0AADC, opacity: 0.16) }
    static var borderStrong: Color { Color(hex: 0xA0AADC, opacity: 0.26) }
}

nonisolated extension Gradient {
    static let brand = Gradient(stops: [
        .init(color: .violet, location: 0), .init(color: .cyan, location: 0.55),
        .init(color: .mint, location: 1),
    ])
}

nonisolated extension LinearGradient {
    /// The brand gradient at 120°, for a shape with the given width to height ratio.
    static func brand(aspect: CGFloat = 1, opacity: Double = 1) -> LinearGradient {
        let direction = CGVector(dx: 0.866, dy: 0.5)
        let reach = (aspect * direction.dx + direction.dy) / 2
        let x = direction.dx * reach / aspect
        let y = direction.dy * reach
        return LinearGradient(
            stops: Gradient.brand.stops.map { .init(color: $0.color.opacity(opacity), location: $0.location) },
            startPoint: UnitPoint(x: 0.5 - x, y: 0.5 - y), endPoint: UnitPoint(x: 0.5 + x, y: 0.5 + y))
    }
}

nonisolated extension Color {
    fileprivate init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

// MARK: - Type

extension View {
    /// Small capitals over a title or under a number.
    func eyebrowStyle(size: CGFloat = 11.5, weight: Font.Weight = .semibold) -> some View {
        font(.system(size: size, weight: weight))
            .textCase(.uppercase)
            .tracking(size * 0.08)
            .foregroundStyle(.ink3)
    }

    /// Name of a field.
    func fieldLabelStyle() -> some View { eyebrowStyle(size: 11, weight: .regular) }

    /// A sentence that explains.
    func noteStyle() -> some View {
        font(.system(size: 12))
            .lineSpacing(3)
            .foregroundStyle(.ink3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A translucent panel with a thin border.
    func cardSurface(
        _ fill: Color = .card, border: Color = .borderSubtle, radius: CGFloat = Theme.Radius.large
    ) -> some View {
        background(fill, in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(border) }
    }
}

// MARK: - Tone

/// What a color says about the state of something.
enum Tone {
    case good, warning, danger, info, neutral

    var color: Color {
        switch self {
        case .good: .success
        case .warning: .warning
        case .danger: .danger
        case .info: .cyan
        case .neutral: .ink3
        }
    }

    /// Whether it asks the user to act.
    var isProblem: Bool { self == .warning || self == .danger }
}
