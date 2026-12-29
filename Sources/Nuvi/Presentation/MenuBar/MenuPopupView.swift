import AppKit
import SwiftUI

/// What opens when you click Nuvi's menu bar item.
struct MenuPopupView: View {
    static let width: CGFloat = 320

    @ObservedObject var model: MenuPopupModel
    @ObservedObject private var localization = LocalizationStore.shared
    let onSizeChange: () -> Void

    var body: some View {
        let copy = StatusMenuCopy(language: localization.language)
        VStack(alignment: .leading, spacing: 12) {
            Picker(copy.page, selection: $model.page) {
                ForEach(MenuPopupModel.Page.allCases, id: \.self) { Text(copy.pageLabel($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch model.page {
            case .dictation:
                DictationPage(model: model, history: model.history, modes: model.modes, copy: copy)
            case .settings:
                QuickSettingsPage(model: model, copy: copy)
            }

            Divider()
            HStack(spacing: 4) {
                Spacer()
                FooterButton(title: copy.settings, image: "gearshape.fill", key: ",") { model.openSettings() }
                FooterButton(title: copy.quit, image: "power", key: "q") { model.quit() }
            }
        }
        .padding(12)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(NuviSurface.glassDim, in: RoundedRectangle(cornerRadius: NuviSurface.cornerRadius, style: .continuous))
        .onGeometryChange(for: CGSize.self, of: \.size) { _ in onSizeChange() }
    }
}

// MARK: - Dictation

private struct DictationPage: View {
    private static let visibleModes = 6

    @ObservedObject var model: MenuPopupModel
    @ObservedObject var history: HistoryStore
    @ObservedObject var modes: ModesStore
    let copy: StatusMenuCopy
    @State private var copiedID: UUID?

    var body: some View {
        toggleRow
        liveRow
        section(copy.mode, detail: copy.cycleHint(model.shortcuts.cycleMode.displayString)) {
            if modes.modes.count > Self.visibleModes {
                ScrollView { modeRows }.frame(height: 42 * CGFloat(Self.visibleModes))
            } else {
                modeRows
            }
            Button {
                model.openModes()
            } label: {
                HStack(spacing: 8) {
                    NuviBadge { Image(systemName: "plus") }
                    Text(copy.newMode)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(HighlightButtonStyle())
            .help(copy.newModeDetail)
        }
        section(copy.recentTranscriptions) { recentRows }
    }

    private var toggleRow: some View {
        Button {
            model.toggleDictation()
        } label: {
            HStack(spacing: 8) {
                NuviBadge {
                    Image(systemName: model.isSessionActive ? "stop.fill" : "mic.fill")
                }
                Text(copy.toggleLabel(for: model.dictationState)).fontWeight(.medium)
                Spacer(minLength: 0)
                Text(model.shortcuts.toggle.displayString).font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(HighlightButtonStyle(isOn: model.isSessionActive))
        // Nothing to stop once the recording is being transcribed.
        .disabled(model.dictationState == .transcribing)
    }

    private var liveRow: some View {
        HStack(spacing: 8) {
            NuviBadge { Image(systemName: "text.cursor") }
            VStack(alignment: .leading, spacing: 1) {
                Text(copy.deliveryLabel(.live))
                Text(copy.liveHint).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Toggle(copy.deliveryLabel(.live), isOn: $model.isLive)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 6)
        .help(model.liveDetail(copy))
    }

    private var modeRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(modes.modes) { mode in
                let isActive = mode.id == modes.activeModeID
                Button {
                    model.select(mode)
                } label: {
                    HStack(spacing: 8) {
                        NuviBadge { Text(mode.name.prefix(1).uppercased()) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(mode.name).lineLimit(1).truncationMode(.tail)
                            Text(mode.summary(in: copy.language))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                        if let icon = Self.appIcon(mode.autoActivateBundleID) {
                            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 20, height: 20)
                        }
                        if isActive {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        }
                    }
                }
                .buttonStyle(HighlightButtonStyle(isOn: isActive))
                .accessibilityLabel("\(mode.name), \(mode.summary(in: copy.language))")
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private var recentRows: some View {
        switch model.recentTranscriptions {
        case .disabled: placeholder(copy.historyDisabled)
        case .empty: placeholder(copy.noRecentTranscriptions)
        case .entries(let items):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(items, id: \.id) { item in
                    Button {
                        copyItem(item)
                    } label: {
                        HStack(spacing: 8) {
                            Text(item.title).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                            Image(systemName: copiedID == item.id ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(copiedID == item.id ? .primary : .secondary)
                                .frame(width: 16, height: 18)
                        }
                    }
                    .buttonStyle(HighlightButtonStyle())
                    .help(copy.copyTranscription)
                    .accessibilityLabel(item.title)
                    .accessibilityHint(copiedID == item.id ? copy.copied : copy.copyTranscription)
                }
            }
        }
    }

    private func copyItem(_ item: RecentTranscriptionsMenuModel.Item) {
        guard model.copy(item) else { return }
        copiedID = item.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if copiedID == item.id { copiedID = nil }
        }
    }

    private func section(
        _ title: String,
        detail: String? = nil,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                if let detail { Text(detail) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            content()
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 4)
    }

    private static func appIcon(_ bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty,
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

// MARK: - Settings

private struct QuickSettingsPage: View {
    @ObservedObject var model: MenuPopupModel
    let copy: StatusMenuCopy

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row(copy.translation) {
                Picker(copy.translation, selection: $model.translationTarget) {
                    ForEach(TranslationTarget.allCases, id: \.self) { Text(copy.translationLabel($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            .help(copy.translationDetail)
            row(copy.listenTo) {
                AudioInputPicker(selection: $model.audioInput, copy: copy)
                    .labelsHidden()
                    .frame(maxWidth: 220, alignment: .trailing)
            }
            .help(copy.listenToDetail)
            row(copy.listeningTimer) {
                Picker(copy.listeningTimer, selection: $model.listeningTimer) {
                    ForEach(ListeningTimer.allCases, id: \.self) { Text(copy.timerLabel($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            .help(copy.listeningTimerDetail)
            toggle(copy.lowerAudio, $model.ducksAudio)
                .disabled(model.audioInput.isPlayback)
                .opacity(model.audioInput.isPlayback ? 0.4 : 1)
            toggle(copy.showPill, $model.showsPill)
            row(copy.pillPosition) {
                PillPositionPicker(selection: $model.pillPosition)
            }
            .disabled(!model.showsPill)
            .opacity(model.showsPill ? 1 : 0.4)
            // The pill already shows the state; the menu bar only stands in for it.
            toggle(copy.showStatus, $model.showsMenuBarStatus)
                .help(copy.showStatusDetail)
                .disabled(model.showsPill)
                .opacity(model.showsPill ? 0.4 : 1)
        }
        .padding(.horizontal, 6)
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            control()
        }
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>) -> some View {
        row(title) {
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

/// A small screen with a spot for each preset. A dragged, custom position
/// leaves every spot unselected.
struct PillPositionPicker: View {
    static let steps: [Double] = [0, 0.25, 0.5, 0.75, 1]
    @Binding var selection: PillPosition

    static func preset(x: Double, y: Double) -> PillPosition? {
        PillPosition.allPresets.first { $0.xRatio == x && $0.yRatio == y }
    }

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Self.steps, id: \.self) { y in
                GridRow {
                    ForEach(Self.steps, id: \.self) { x in
                        if let preset = Self.preset(x: x, y: y) { spot(preset) } else { Color.clear.frame(width: 26, height: 17) }
                    }
                }
            }
        }
        .padding(3)
        .background(.primary.opacity(0.06), in: shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.15), lineWidth: 1) }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: NuviSurface.rowRadius, style: .continuous)
    }

    private func spot(_ preset: PillPosition) -> some View {
        Button {
            selection = preset
        } label: {
            Capsule()
                .fill(preset == selection ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.2)))
                .frame(width: 16, height: 6)
                .frame(width: 26, height: 17)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(preset.displayName)
        .accessibilityLabel(preset.displayName)
        .accessibilityAddTraits(preset == selection ? .isSelected : [])
    }
}

private struct FooterButton: View {
    let title: String
    let image: String
    let key: KeyEquivalent
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: image).frame(width: 18, height: 18) }
            .buttonStyle(HighlightButtonStyle())
            .keyboardShortcut(key, modifiers: .command)
            .help("\(title) (⌘\(String(key.character).uppercased()))")
            .accessibilityLabel(title)
    }
}
