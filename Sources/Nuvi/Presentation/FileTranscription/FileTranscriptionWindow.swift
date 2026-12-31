import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// State and orchestration for the drag-and-drop audio/video file transcription window.
@MainActor
final class FileTranscriptionModel: ObservableObject {
    @Published var selectedFileURL: URL?
    @Published var isTranscribing = false
    @Published var progress: Double = 0
    @Published var transcript = ""
    @Published var durationSeconds: Double = 0
    @Published var errorMessage: String?
    @Published var copiedConfirmation = false

    private var activeTask: Task<Void, Never>?

    var canExport: Bool {
        !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isTranscribing
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .aiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        transcribe(url: url)
    }

    func transcribe(url: URL) {
        cancel()
        selectedFileURL = url
        isTranscribing = true
        progress = 0
        transcript = ""
        durationSeconds = 0
        errorMessage = nil

        let config = SettingsStore.shared.transcriptionConfiguration
        let engine = TranscriptionEngineFactory.make(configuration: config)
        let locale = Locale(identifier: SettingsStore.shared.localeIdentifier)
        let mode = ModesStore.shared.activeMode
        let vocabulary = VocabularyStore.shared
        let saveHistory = SettingsStore.shared.saveHistory

        activeTask = Task { @MainActor [weak self] in
            defer { self?.isTranscribing = false }
            let updateProgress: @Sendable (Double) -> Void = { [weak self] value in
                Task { @MainActor in
                    self?.progress = value
                }
            }
            do {
                let result = try await AudioFileTranscriptionService.transcribe(
                    fileURL: url,
                    engine: engine,
                    locale: locale,
                    onProgress: updateProgress
                )
                guard !Task.isCancelled else { return }
                let transformed = mode.transform(result.text, vocabulary: vocabulary)
                let finalText: String
                if mode.aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    finalText = transformed
                } else {
                    finalText = await OnDeviceTextPolisher().polish(transformed, instruction: mode.aiPrompt)
                }
                guard !Task.isCancelled else { return }
                self?.transcript = finalText
                self?.durationSeconds = result.durationSeconds
                if saveHistory {
                    HistoryStore.shared.add(finalText)
                }
                NuviSound.pasted()
            } catch is CancellationError {
                return
            } catch {
                self?.errorMessage = error.localizedDescription
                NuviSound.error()
            }
        }
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isTranscribing = false
    }

    func copyTranscript() {
        guard canExport else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(transcript, forType: .string)
        NuviSound.copied()
        copiedConfirmation = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.copiedConfirmation = false
        }
    }

    func exportText(asSRT: Bool) {
        guard canExport else { return }
        let panel = NSSavePanel()
        let baseName = selectedFileURL?.deletingPathExtension().lastPathComponent ?? "transcript"
        panel.nameFieldStringValue = "\(baseName).\(asSRT ? "srt" : "txt")"
        panel.allowedContentTypes = [asSRT ? UTType(filenameExtension: "srt") ?? .plainText : .plainText]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let content =
            asSRT
            ? SRTFormatter.format(text: transcript, durationSeconds: durationSeconds)
            : transcript
        do {
            try content.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@MainActor
final class FileTranscriptionWindowController {
    private var window: NSWindow?
    private let model = FileTranscriptionModel()

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: FileTranscriptionView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.title = tr("Transcribe Audio or Video", "Transcribir audio o video")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

struct FileTranscriptionView: View {
    @ObservedObject var model: FileTranscriptionModel
    @ObservedObject private var loc = LocalizationStore.shared
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("Transcribe File", "Transcribir archivo"))
                    .font(.system(size: 22, weight: .bold))
                Text(
                    tr(
                        "Drop an audio or video file (.m4a, .mp3, .wav, .mp4, .mov) to transcribe locally with your active model.",
                        "Arrastra un archivo de audio o video (.m4a, .mp3, .wav, .mp4, .mov) para transcribirlo localmente con tu modelo activo."
                    )
                )
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }

            dropZone

            if model.isTranscribing {
                HStack(spacing: 12) {
                    ProgressView(value: model.progress)
                    Text("\(Int(model.progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(tr("Cancel", "Cancelar")) {
                        model.cancel()
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let error = model.errorMessage {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            TextEditor(text: $model.transcript)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 140)
                .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
                        .strokeBorder(NuviTheme.cardStroke, lineWidth: 1)
                )

            HStack(spacing: 10) {
                Button {
                    model.copyTranscript()
                } label: {
                    Label(
                        model.copiedConfirmation ? tr("Copied", "Copiado") : tr("Copy", "Copiar"),
                        systemImage: model.copiedConfirmation ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canExport)

                Button {
                    model.exportText(asSRT: false)
                } label: {
                    Label(tr("Save .txt", "Guardar .txt"), systemImage: "doc.text")
                }
                .buttonStyle(.bordered)
                .disabled(!model.canExport)

                Button {
                    model.exportText(asSRT: true)
                } label: {
                    Label(tr("Save .srt", "Guardar .srt"), systemImage: "captions.bubble")
                }
                .buttonStyle(.bordered)
                .disabled(!model.canExport)

                Spacer()
            }
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 520)
        .background(NuviTheme.background)
        .preferredColorScheme(.dark)
        .fontDesign(.rounded)
        .tint(NuviPalette.lavender)
        .foregroundStyle(NuviPalette.softWhite)
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(NuviPalette.lavender)
            if let url = model.selectedFileURL {
                Text(url.lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            } else {
                Text(tr("Drop audio or video file here", "Suelta un archivo de audio o video aquí"))
                    .font(.system(size: 13, weight: .medium))
            }
            Button(tr("Choose file…", "Elegir archivo…")) {
                model.chooseFile()
            }
            .buttonStyle(.bordered)
            .disabled(model.isTranscribing)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(
            NuviPalette.lavender.opacity(isDropTargeted ? 0.14 : 0.05),
            in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? NuviPalette.lavender : NuviTheme.cardStroke,
                    style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [6, 4])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                guard let url else { return }
                Task { @MainActor in
                    model.transcribe(url: url)
                }
            }
            return true
        }
    }
}
