import SwiftUI

/// The pill: a capsule of dark system glass in a soft mist, with the ferrofluid on
/// the left and one line of live transcript (or state) on the right.
struct PillView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var ferrofluid: FerrofluidSettingsStore = .shared
    @ObservedObject private var localization = LocalizationStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            ferrofluidCircle
            HStack(spacing: 8) {
                if isActive, let app = controller.playingApp { AppBadge(bundleID: app) }
                label
            }
            if controller.state == .listening, let clock = controller.clock { PillClock(clock: clock) }
        }
        .padding(.leading, 10)
        .padding(.trailing, 18)
        .padding(.vertical, 10)
        .background(NuviSurface.glassDim, in: .capsule)
        .glassEffect(.regular, in: .capsule)
        .background { PillMist(sound: mistSound) }
        .fixedSize()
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

    private var label: some View {
        Text(displayText)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(NuviPalette.softWhite.opacity(isWaiting ? 0.62 : 0.96))
            .lineLimit(1)
            .truncationMode(truncation)
            .frame(maxWidth: 300, alignment: .leading)
            .contentTransition(.opacity)
            .animation(completionTransition, value: isCompleted)
    }

    private var displayText: String {
        PillDisplayText.resolve(
            state: controller.state,
            transcript: controller.transcript,
            stateLabel: stateLabel,
            isLiveSession: controller.isLiveSession
        )
    }

    /// Dictation keeps its latest words visible, and messages keep the error code
    /// they end with.
    private var truncation: Text.TruncationMode {
        switch controller.state {
        case .listening, .transcribing: return controller.transcript.isEmpty ? .tail : .head
        case .notice, .error: return .middle
        case .idle, .preparing, .inserted, .copied: return .tail
        }
    }

    /// The mist breathes with the voice.
    private var mistSound: AudioSpectrum {
        controller.state == .listening && !reduceMotion ? controller.spectrum : .zero
    }

    /// Waiting states read quieter than the transcript and the outcome.
    private var isWaiting: Bool {
        switch controller.state {
        case .listening, .transcribing: return !controller.isLiveSession && controller.transcript.isEmpty
        case .idle, .preparing: return true
        case .inserted, .copied, .notice, .error: return false
        }
    }

    private var isActive: Bool {
        switch controller.state {
        case .preparing, .listening, .transcribing: return true
        case .idle, .inserted, .copied, .notice, .error: return false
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
            // The icon already says which app it is.
            playbackName: controller.playingApp == nil ? controller.playbackName : nil,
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
                .foregroundStyle(clock.isEnding(at: context.date)
                                 ? NuviPalette.lavender : NuviPalette.softWhite.opacity(0.62))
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
    static func stateLabel(
        for state: DictationState, playbackName: String? = nil, language: AppLanguage
    ) -> String {
        let spanish = language == .spanish
        switch state {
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
    static func resolve(
        state: DictationState,
        transcript: String,
        stateLabel: String,
        isLiveSession: Bool = false
    ) -> String {
        // Preparation and completion are semantic UI, not transcription preview. Published
        // state and transcript changes can render on separate SwiftUI passes,
        // so completion must win even if the previous transcript is still
        // observable for one frame.
        switch state {
        case .preparing, .inserted, .copied:
            return stateLabel
        case .listening where isLiveSession:
            return "LIVE"
        case .transcribing where isLiveSession:
            return "LIVE"
        default:
            return transcript.isEmpty ? stateLabel : transcript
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
