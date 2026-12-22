import SwiftUI

/// Nuvi's Settings surfaces use only the approved brand palette. Opacity is
/// used for hierarchy instead of introducing unrelated semantic hues.
enum NuviTheme {
    static let background = NuviPalette.charcoal
    static let card = NuviPalette.softWhite.opacity(0.055)
    static let cardStroke = NuviPalette.softWhite.opacity(0.07)
    static let cardRadius: CGFloat = 14
    static let separator = NuviPalette.softWhite.opacity(0.08)
    static let keycap = NuviPalette.lavender.opacity(0.16)
}

/// A section in the sidebar. One quiet symbol per row; only the selected one takes
/// the brand color.
struct SidebarRow: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .symbolVariant(isSelected ? .fill : .none)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? NuviPalette.lavender : NuviPalette.softWhite.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(HighlightButtonStyle(isOn: isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Section title. It sits close to its own card and away from the previous one.
struct SectionHeader: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(NuviPalette.softWhite.opacity(0.85))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 2)
            .padding(.top, 8)
            .padding(.bottom, -10)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Every toggle in Settings is a small switch in the brand color.
struct NuviSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(NuviPalette.lavender)
    }
}

extension View {
    /// A menu at the end of a row: as wide as its text, flush with the other controls.
    func settingPicker(maxWidth: CGFloat = 220) -> some View {
        labelsHidden()
            .tint(NuviPalette.softWhite)
            .frame(maxWidth: maxWidth, alignment: .trailing)
    }
}

/// A symbol that acts on its row: copy, delete, preview.
struct RowIconButton: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(NuviPalette.softWhite.opacity(0.7))
                .frame(width: 16, height: 18)
        }
        .buttonStyle(HighlightButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Rounded dark container that stacks rows with inset separators.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
                .strokeBorder(NuviTheme.cardStroke, lineWidth: 1)
        )
    }
}

/// One row inside a Card: title + optional subtitle on the left, control on the right.
struct SettingRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// Inset divider used between rows in a Card.
struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(NuviTheme.separator)
            .frame(height: 1)
            .padding(.horizontal, 14)
    }
}

/// Small keycap chip, e.g. ⌥ or Space.
struct Keycap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(NuviTheme.keycap, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Renders a shortcut like "⌥ Space" as a row of keycaps.
struct Shortcut: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { Keycap(text: $0) }
        }
    }
}
