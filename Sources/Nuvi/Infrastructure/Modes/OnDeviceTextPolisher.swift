import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Optional post-processing step that rewrites a settled transcript according
/// to a Mode's natural-language instruction. Implementations must fail open and
/// return the original text so dictation is never lost.
public protocol TextPolishing: Sendable {
    func polish(_ text: String, instruction: String) async -> String
}

public struct PassthroughTextPolisher: TextPolishing {
    public init() {}

    public func polish(_ text: String, instruction: String) async -> String {
        text
    }
}

/// On-device transcript polisher backed by Apple's `FoundationModels`
/// (`SystemLanguageModel.default`) on macOS 26+. Runs strictly locally with no
/// network calls and falls back to the input text whenever the model is
/// unavailable, disabled, or returns an empty response.
public struct OnDeviceTextPolisher: TextPolishing {
    public init() {}

    public static var isAvailable: Bool {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                return SystemLanguageModel.default.availability == .available
            }
        #endif
        return false
    }

    public func polish(_ text: String, instruction: String) async -> String {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty, !trimmedInstruction.isEmpty else { return text }

        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                guard SystemLanguageModel.default.availability == .available else {
                    NuviLog.write("Nuvi/polish: on-device FoundationModels unavailable; keeping original transcript")
                    return text
                }
                do {
                    let systemPrompt = """
                        You edit voice dictation transcripts strictly according to the user's instruction.
                        Keep the original language unless the instruction explicitly asks to change it.
                        Do not add greetings, explanations, quotes, or commentary.
                        Output only the final edited text.
                        """
                    let session = LanguageModelSession(instructions: systemPrompt)
                    let prompt = """
                        Instruction: \(trimmedInstruction)

                        Transcript:
                        \(trimmedText)
                        """
                    let response = try await session.respond(to: prompt)
                    let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    return cleaned.isEmpty ? text : cleaned
                } catch {
                    NuviLog.write("Nuvi/polish: on-device polish failed (keeping original): \(error)")
                    return text
                }
            }
        #endif
        return text
    }
}
