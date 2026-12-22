import SwiftUI

/// Shared shapes of Nuvi's floating surfaces.
enum NuviSurface {
    /// Concentric with the rows, which sit 12 pt inside.
    static let cornerRadius: CGFloat = 20
    static let rowRadius: CGFloat = 8
    /// Lies between the system glass and the content. Dark glass alone turns light gray
    /// over a white page, where white text drops to 2:1; dimmed it keeps at least 5.9:1.
    static let glassDim = NuviPalette.charcoal.opacity(0.5)
}

/// A square badge holding a letter or a symbol at the start of a row.
struct NuviBadge<Content: View>: View {
    var size: CGFloat = 26
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.system(size: size / 2, weight: .bold, design: .rounded))
            .lineLimit(1)
            .frame(width: size, height: size)
            .background(
                .primary.opacity(0.12),
                in: RoundedRectangle(cornerRadius: NuviSurface.rowRadius, style: .continuous)
            )
    }
}

/// Rows and icon buttons that light up on hover, press and selection.
struct HighlightButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, isOn: isOn)
    }

    private struct Content: View {
        let configuration: Configuration
        let isOn: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .background(
                    .primary.opacity(opacity),
                    in: RoundedRectangle(cornerRadius: NuviSurface.rowRadius, style: .continuous)
                )
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { isHovered = $0 }
        }

        private var opacity: Double {
            if !isEnabled { return 0 }
            if configuration.isPressed { return 0.2 }
            if isOn { return 0.14 }
            return isHovered ? 0.08 : 0
        }
    }
}
