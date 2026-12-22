import SwiftUI

/// Shared shapes of Nuvi's floating surfaces.
enum NuviSurface {
    static let cornerRadius: CGFloat = 16
    static let rowRadius: CGFloat = 8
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
