import AVFoundation
import Speech
import SwiftUI

/// Tap the mic and say a song or artist. Speech is recognised on the
/// phone when it can be. Music pauses while listening, as in other apps.
@MainActor
final class VoiceSearch: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var text = ""
    @Published var error: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var finish: ((String) -> Void)?
    private var silenceTimer: Task<Void, Never>?

    func start(onFinish: @escaping (String) -> Void) async {
        guard !listening else { return }
        guard await Self.speechAllowed() else {
            error = "Allow Speech Recognition for Playbox Music in Settings to search by voice."
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Allow the Microphone for Playbox Music in Settings to search by voice."
            return
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            error = "Voice search isn't available right now."
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            restoreSession()
            self.error = "The microphone couldn't be started."
            return
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            restoreSession()
            error = "No microphone was found."
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        Self.tap(input, format: format, into: request)
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            restoreSession()
            self.error = "The microphone couldn't be started."
            return
        }
        self.request = request
        finish = onFinish
        text = ""
        listening = true
        task = Self.recognise(recognizer, request) { [weak self] heard, done in
            Task { @MainActor in
                guard let self, self.listening else { return }
                if let heard { self.text = heard }
                if done { self.stop() } else { self.armSilenceTimer() }
            }
        }
        armSilenceTimer(seconds: 6)
    }

    /// Stops after a pause in speaking (or 6 s of nothing at first).
    private func armSilenceTimer(seconds: Double = 1.6) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        guard listening else { return }
        listening = false
        silenceTimer?.cancel()
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        restoreSession()
        let heard = text
        let done = finish
        finish = nil
        done?(heard)
    }

    private func restoreSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    // Audio and speech callbacks run on their own threads, so they're set
    // up outside the main actor.

    nonisolated private static func speechAllowed() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    nonisolated private static func tap(_ input: AVAudioInputNode, format: AVAudioFormat,
                                        into request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated private static func recognise(_ recognizer: SFSpeechRecognizer,
                                              _ request: SFSpeechAudioBufferRecognitionRequest,
                                              update: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            update(result?.bestTranscription.formattedString, result?.isFinal == true || error != nil)
        }
    }
}

/// What you're saying, while voice search listens.
struct VoiceOverlay: View {
    @ObservedObject var voice: VoiceSearch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(Color.brand.opacity(0.25))
                    .frame(width: 120, height: 120)
                    .scaleEffect(pulse ? 1.15 : 0.9)
                Circle().fill(Color.brand).frame(width: 76, height: 76)
                Image(systemName: "mic.fill").font(.system(size: 30, weight: .bold)).foregroundStyle(.black)
            }
            Text(voice.text.isEmpty ? "Listening…" : voice.text)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            Button("Done") { voice.stop() }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .onTapGesture { voice.stop() }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}
