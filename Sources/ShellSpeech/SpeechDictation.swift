import AVFoundation
import ShellCore
import Speech
import Synchronization

/// Turns speech into text with macOS's own recognition. The sound stays on this Mac and is never saved.
public final class SpeechDictation: Dictation {
    private let mayListen: @MainActor () async -> Bool
    private let recognizer: any Recognizer
    private let sound: any SoundSource
    /// The newest one. An older one may still be ending, and the newest waits for it.
    private let run = Mutex<Run?>(nil)

    private struct Run {
        let id = UUID()
        var task: Task<Void, Never>?
        /// Before that it asks for permission or fetches the language, and stopping ends the stream without any text.
        var isListening = false
        var isEnding = false
    }

    /// `permissions` asks for the microphone. The language is the person's own unless you name another.
    @MainActor public convenience init(permissions: any PermissionManaging, locale: Locale = .current) {
        self.init(recognizer: SystemRecognizer(locale: locale), sound: Microphone()) {
            switch await permissions.status(.microphone) {
            case .granted: true
            case .notAsked: await permissions.request(.microphone) == .granted
            case .denied: false
            }
        }
    }

    init(recognizer: any Recognizer, sound: any SoundSource, mayListen: @escaping @MainActor () async -> Bool = { true }) {
        self.recognizer = recognizer; self.sound = sound; self.mayListen = mayListen
    }

    public func start() -> AsyncThrowingStream<DictationEvent, any Error> {
        AsyncThrowingStream { out in
            let started: Run? = run.withLock { current in
                guard current?.isEnding ?? true else { return nil }
                var new = Run()
                let id = new.id, last = current?.task
                // Made inside the lock, so that `stop` always finds it.
                new.task = Task {
                    await last?.value
                    var failure: (any Error)?
                    do { try await listen(id, out) } catch {
                        // Stopped before it listened, or nobody reads the stream any more.
                        failure = error is CancellationError || Task.isCancelled ? nil : ShellError.wrap(error)
                    }
                    sound.stop()
                    // Off before the stream ends, so that whoever reads it can start again at once.
                    run.withLock { if $0?.id == id { $0 = nil } }
                    out.finish(throwing: failure)
                }
                current = new
                return new
            }
            guard let started else { out.finish(throwing: ShellError(.unavailable, String(localized: "Dictation is already on."))); return }
            out.onTermination = { _ in
                self.run.withLock { if $0?.id == started.id { $0?.isEnding = true } }
                started.task?.cancel()
            }
        }
    }

    public func stop() {
        let (isListening, task) = run.withLock { current in
            current?.isEnding = true
            return (current?.isListening == true, current?.task)
        }
        if isListening { sound.stop() } else { task?.cancel() }
    }

    private func listen(_ id: UUID, _ out: AsyncThrowingStream<DictationEvent, any Error>.Continuation) async throws {
        guard await mayListen() else {
            throw ShellError(.notAllowed, String(localized: "The app may not use the microphone."), recovery: String(localized: "Allow it in System Settings, under Privacy & Security."))
        }
        try Task.checkCancellation()
        let format = try await recognizer.prepare { out.yield(.preparing($0)) }
        try Task.checkCancellation()
        let input = try sound.start(format), (heard, forward) = AsyncStream<AnalyzerInput>.makeStream()
        // The recognizer gives its last words also when the microphone fails. The reason comes after them.
        let problem = Task { () -> (any Error)? in
            defer { forward.finish() }
            do { for try await sound in input { forward.yield(sound) }; return nil } catch { return error }
        }
        // From here on `stop` ends the sound, and the recognizer still gives the last words.
        run.withLock { if $0?.id == id { $0?.isListening = true } }
        try Task.checkCancellation()
        out.yield(.listening)
        var settled = "", shown = ""
        for try await part in recognizer.words(in: heard) {
            let text = settled + part.text
            if part.isFinal { settled = text }
            if text != shown { shown = text; out.yield(.text(text)) }
        }
        sound.stop()
        if let problem = await problem.value { throw problem }
    }
}

/// Turns sound into words. Tests stand in for macOS here.
protocol Recognizer: Sendable {
    /// Gets the language ready, reports how far that is, and says which sound it wants.
    func prepare(_ progress: @escaping @Sendable (Double?) -> Void) async throws -> AVAudioFormat
    /// Ends when the sound ended and its last words are out. A part that is not final is replaced by the next one.
    func words(in sound: AsyncStream<AnalyzerInput>) -> AsyncThrowingStream<(text: String, isFinal: Bool), any Error>
}

struct SystemRecognizer: Recognizer {
    let locale: Locale

    /// The same language in another country is close enough; another language is not.
    private func transcriber() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else { throw ShellError(.unavailable, String(localized: "This Mac does not support dictation in apps.")) }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            let language = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
            throw ShellError(.unavailable, String(localized: "Dictation does not support \(language) yet."))
        }
        return SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
    }

    func prepare(_ progress: @escaping @Sendable (Double?) -> Void) async throws -> AVAudioFormat {
        let transcriber = try await transcriber()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            progress(nil)
            let watch = Task {
                while (try? await Task.sleep(for: .milliseconds(300))) != nil { progress(request.progress.fractionCompleted) }
            }
            defer { watch.cancel() }
            try await withTaskCancellationHandler { try await request.downloadAndInstall() } onCancel: { request.progress.cancel() }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ShellError(.unavailable, String(localized: "Dictation could not start."), recovery: String(localized: "Try again later."))
        }
        return format
    }

    func words(in sound: AsyncStream<AnalyzerInput>) -> AsyncThrowingStream<(text: String, isFinal: Bool), any Error> {
        AsyncThrowingStream { out in
            let task = Task {
                do {
                    let transcriber = try await transcriber(), analyzer = SpeechAnalyzer(modules: [transcriber])
                    async let heard: Void = {
                        if let end = try await analyzer.analyzeSequence(sound) { try await analyzer.finalizeAndFinish(through: end) }
                        else { await analyzer.cancelAndFinishNow() }
                    }()
                    for try await result in transcriber.results { out.yield((String(result.text.characters), result.isFinal)) }
                    try await heard
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}
