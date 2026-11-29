@preconcurrency import AVFoundation
import Observation
@preconcurrency import Speech

/// Listens through the microphone and turns Czech speech into text as it is spoken.
/// Stops by itself after a short silence.
@MainActor @Observable
final class Dictation {
    var isListening = false
    var problem = ""

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var quiet: Task<Void, Never>?
    @ObservationIgnored private var onFinish: (@MainActor () -> Void)?

    /// Starts listening, or stops when already listening. `onText` gets the whole transcript so far.
    func toggle(onText: @escaping @MainActor (String) -> Void, onFinish: @escaping @MainActor () -> Void) {
        if isListening { stop(); return }
        problem = ""
        Task {
            guard await Self.allowed() else {
                problem = "Povol mikrofon a rozpoznávání řeči v Nastavení systému, Soukromí a zabezpečení."
                return
            }
            start(onText: onText, onFinish: onFinish)
        }
    }

    func stop() {
        guard isListening else { return }
        isListening = false
        quiet?.cancel()
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        task = nil
        request = nil
        let done = onFinish
        onFinish = nil
        done?()
    }

    private func start(onText: @escaping @MainActor (String) -> Void, onFinish: @escaping @MainActor () -> Void) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "cs-CZ")), recognizer.isAvailable else {
            problem = "Rozpoznávání češtiny teď není dostupné."
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        self.onFinish = onFinish
        Self.tap(engine.inputNode, into: request)
        engine.prepare()
        do { try engine.start() } catch {
            engine.inputNode.removeTap(onBus: 0)
            problem = "Mikrofon se nepodařilo spustit: \(error.localizedDescription)"
            return
        }
        isListening = true
        task = Self.recognize(recognizer, request) { [weak self] text, finished in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if let text { onText(text); self.waitForSilence(1.8) }
                if finished { self.stop() }
            }
        }
        waitForSilence(6)
    }

    private func waitForSilence(_ seconds: Double) {
        quiet?.cancel()
        quiet = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.stop() }
        }
    }

    // The callbacks below run on audio and recognition threads, so they are built outside the main actor.

    nonisolated private static func allowed() async -> Bool {
        let speech = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    nonisolated private static func tap(_ input: AVAudioInputNode, into request: SFSpeechAudioBufferRecognitionRequest) {
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                                              _ report: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            report(result?.bestTranscription.formattedString, (result?.isFinal ?? false) || error != nil)
        }
    }
}
