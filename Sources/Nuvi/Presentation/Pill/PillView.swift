import SwiftUI

/// The pill: a capsule of dark system glass in a soft mist, with the ferrofluid on
/// the left and one line of live transcript (or state) on the right.
struct PillView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var ferrofluid: FerrofluidSettingsStore = .shared
    @ObservedObject private var localization = LocalizationStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The window has to follow the pill, whatever made it grow.
    var onResize: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            ferrofluidCircle
            HStack(spacing: 7) {
                label
                if controller.state == .listening, let app = controller.playingApp { AppBadge(bundleID: app) }
            }
            if controller.state == .listening, let clock = controller.clock { PillClock(clock: clock) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 18)
        .padding(.vertical, 10)
        .background(NuviSurface.glassDim, in: .capsule)
        .modifier(PillCapsuleGlass())
        .background { PillMist(sound: mistSound) }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: { _ in
            onResize()
        }
        // Always dark, also on a light desktop.
        .environment(\.colorScheme, .dark)
    }

    private var ferrofluidCircle: some View {
        ZStack {
            Circle().fill(NuviPalette.softWhite)

            // Spectrum Ferrofluid visualizer (active state)
            FerrofluidView(
                level: controller.level,
                spectrum: controller.spectrum,
                settings: ferrofluid.settings,
                paused: isCompleted || isError || controller.state == .preparing
            )
            .clipShape(Circle())
            .opacity(isCompleted || isError ? 0 : 1)

            // Completion state: clean solid checkmark inside the exact same centered white circle
            CompletionCheckmark(isActive: isCompleted)
                .padding(8)
                .opacity(isCompleted ? 1 : 0)

            Image(systemName: "exclamationmark")
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .foregroundStyle(NuviPalette.charcoal)
                .opacity(isError ? 1 : 0)
        }
        .frame(width: 36, height: 36)
        .animation(completionTransition, value: isCompleted)
    }

    var label: some View {
        Text(displayText)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(NuviPalette.softWhite.opacity(isWaiting ? 0.62 : 0.96))
            .lineLimit(isMessage ? 2 : 1)
            .truncationMode(isMessage ? .middle : .tail)
            .fixedSize(horizontal: false, vertical: isMessage)
            .frame(width: isMessage ? PillDisplayText.messageWidth(displayText) : nil, alignment: .leading)
            .frame(maxWidth: PillDisplayText.maxWidth, alignment: .leading)
            .contentTransition(.opacity)
            .animation(completionTransition, value: isCompleted)
    }

    /// What is heard never appears here: it goes to the document.
    private var displayText: String {
        PillDisplayText.resolve(
            state: controller.state, stateLabel: stateLabel,
            isLiveSession: controller.isLiveSession && controller.playbackName == nil
        )
    }

    /// Messages may take two lines, and keep the error code they end with.
    private var isMessage: Bool {
        switch controller.state {
        case .notice, .error: return true
        case .idle, .preparing, .listening, .transcribing, .inserted, .copied: return false
        }
    }

    /// The mist breathes with the voice.
    private var mistSound: AudioSpectrum {
        controller.state == .listening && !reduceMotion ? controller.spectrum : .zero
    }

    /// Waiting states read quieter than the outcome.
    private var isWaiting: Bool {
        switch controller.state {
        case .listening, .transcribing: return !controller.isLiveSession
        case .idle, .preparing: return true
        case .inserted, .copied, .notice, .error: return false
        }
    }

    private var isCompleted: Bool {
        controller.state == .inserted || controller.state == .copied
    }

    private var completionTransition: Animation {
        if reduceMotion { return .easeOut(duration: 0.08) }
        return .timingCurve(0.16, 0.84, 0.32, 1, duration: 0.16)
    }

    private var isError: Bool {
        if case .error = controller.state { return true }
        return false
    }

    private var stateLabel: String {
        PillDisplayText.stateLabel(
            for: controller.state,
            playbackName: controller.playbackName,
            showsAppIcon: controller.playingApp != nil,
            language: localization.language
        )
    }
}

/// The app being transcribed.
private struct AppBadge: View {
    let bundleID: String
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable() } else { Color.clear }
        }
        .frame(width: 20, height: 20)
        .onChange(of: bundleID, initial: true) { _, bundleID in
            // The pill redraws with the sound; the icon is looked up once.
            icon = AudioApp.icon(of: bundleID, size: 20)
        }
        .accessibilityElement()
        .accessibilityLabel(AudioApp.name(of: bundleID))
    }
}

private struct PillClock: View {
    let clock: ListeningClock

    var body: some View {
        TimelineView(.periodic(from: clock.start, by: 1)) { context in
            Text(clock.text(at: context.date))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(
                    clock.isEnding(at: context.date)
                        ? NuviPalette.lavender : NuviPalette.softWhite.opacity(0.62)
                )
                // Room for "10:00": the panel is not resized every second.
                .frame(minWidth: 34, alignment: .trailing)
        }
    }
}

/// A dark haze that melts the glass into the desktop. It follows the capsule, so
/// it is as soft at the ends as in the middle, and leaves the inside empty: the
/// glass must refract the desktop, not the haze. The panel keeps 34 pt free for it.
private struct PillMist: View {
    let sound: AudioSpectrum
    /// Heard like the ferrofluid hears it, so the glow never gets stuck at the top.
    @State private var ear = FerrofluidEar()
    @State private var energy = 0.0

    var body: some View {
        ZStack {
            Capsule()
                .fill(NuviPalette.charcoal.opacity(0.34))
                .padding(-5)
                .blur(radius: 13)
                .offset(y: 3)
            Capsule()
                .fill(NuviPalette.charcoal.opacity(0.30))
                .padding(.horizontal, 2)
                .blur(radius: 6)
                .offset(y: 2)
            Capsule()
                .fill(NuviPalette.lavender)
                .padding(-2)
                .blur(radius: 12)
                .opacity(0.05 + 0.24 * energy)
            Capsule().blendMode(.destinationOut)
        }
        .compositingGroup()
        .animation(.easeOut(duration: 0.18), value: energy)
        .onChange(of: sound) { _, sound in
            energy = Double(ear.hear(sound, sensitivity: 1, dt: 1.0 / 60).level)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum PillDisplayText {
    static let maxWidth: CGFloat = 300

    /// The pill takes its ideal size, and the ideal size of a text is a single line:
    /// it only wraps when its width is given.
    static func messageWidth(_ message: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        return min(ceil((message as NSString).size(withAttributes: [.font: font]).width) + 1, maxWidth)
    }

    static func stateLabel(
        for state: DictationState, playbackName: String? = nil, showsAppIcon: Bool = false, language: AppLanguage
    ) -> String {
        let spanish = language == .spanish
        switch state {
        // The icon comes next and says which app it is.
        case .listening where showsAppIcon: return spanish ? "Escuchando" : "Listening to"
        case .listening where playbackName != nil:
            return (spanish ? "Escuchando " : "Listening to ") + (playbackName ?? "") + "…"
        case .idle: return "Nuvi"
        case .preparing: return spanish ? "Preparando…" : "Preparing…"
        case .listening: return spanish ? "Escuchando…" : "Listening…"
        case .transcribing: return spanish ? "Transcribiendo…" : "Transcribing…"
        case .inserted: return spanish ? "Insertado" : "Inserted"
        case .copied: return spanish ? "Copiado" : "Copied"
        case .notice(let message): return message
        case .error(let message): return message
        }
    }
    static func resolve(state: DictationState, stateLabel: String, isLiveSession: Bool = false) -> String {
        switch state {
        case .listening where isLiveSession, .transcribing where isLiveSession: return "LIVE"
        default: return stateLabel
        }
    }
}

private struct CompletionCheckmark: View {
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: CGFloat = 0

    // Solid dark charcoal: clean, high-contrast, flat design without metallic sheen
    private let color = NuviPalette.charcoal

    var body: some View {
        GeometryReader { proxy in
            CheckmarkPath()
                .trim(from: 0, to: progress)
                .stroke(
                    color,
                    style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round)
                )
        }
        .onAppear { updateProgress(for: isActive) }
        .onChange(of: isActive) { _, active in updateProgress(for: active) }
    }

    private func updateProgress(for active: Bool) {
        guard !reduceMotion else {
            progress = active ? 1 : 0
            return
        }

        withAnimation(.timingCurve(0.16, 0.84, 0.32, 1, duration: 0.18)) {
            progress = active ? 1 : 0
        }
    }
}

private struct CheckmarkPath: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.width * 0.22, y: rect.height * 0.52))
        path.addLine(to: CGPoint(x: rect.width * 0.44, y: rect.height * 0.74))
        path.addLine(to: CGPoint(x: rect.width * 0.80, y: rect.height * 0.30))
        return path
    }
}

private struct PillCapsuleGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}
