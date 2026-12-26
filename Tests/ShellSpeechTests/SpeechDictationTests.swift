import AVFoundation
import ShellCore
import Speech
import Synchronization
import Testing
@testable import ShellSpeech

/// Gives the parts it was told to, and ends when the sound ends.
private struct FakeRecognizer: Recognizer {
    var parts: [(String, Bool)] = []
    /// Said only after the sound has ended.
    var last: [(String, Bool)] = []
    var download: Duration?
    var problem: ShellError?
    static let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!

    func prepare(_ progress: @escaping @Sendable (Double?) -> Void) async throws -> AVAudioFormat {
        if let problem { throw problem }
        if let download { progress(nil); progress(0.5); try await Task.sleep(for: download) }
        return Self.format
    }
    func words(in sound: AsyncStream<AnalyzerInput>) -> AsyncThrowingStream<(text: String, isFinal: Bool), any Error> {
        AsyncThrowingStream { out in
            Task {
                for part in parts { out.yield((part.0, part.1)) }
                for await _ in sound {}
                for part in last { out.yield((part.0, part.1)) }
                out.finish()
            }
        }
    }
}

private final class FakeSound: SoundSource {
    private struct State { var out: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation?, starts = 0, stops = 0 }
    private let state = Mutex(State())
    var isOn: Bool { state.withLock { $0.out != nil } }
    var starts: Int { state.withLock { $0.starts } }
    func start(_ format: AVAudioFormat) -> AsyncThrowingStream<AnalyzerInput, any Error> {
        let (sound, out) = AsyncThrowingStream<AnalyzerInput, any Error>.makeStream()
        state.withLock { $0.out = out; $0.starts += 1 }
        return sound
    }
    func stop() { state.withLock { $0.out?.finish(); $0.out = nil; $0.stops += 1 } }
    /// The microphone is pulled out.
    func fail(_ error: ShellError) { state.withLock { $0.out?.finish(throwing: error); $0.out = nil } }
}

@Suite(.timeLimit(.minutes(2))) struct SpeechDictationTests {
    private let sound = FakeSound()

    /// Everything until the end. Calls `then` with each event.
    private func events(_ dictation: SpeechDictation, _ then: (DictationEvent) -> Void = { _ in }) async throws -> [DictationEvent] {
        var events: [DictationEvent] = []
        for try await event in dictation.start() { events.append(event); then(event) }
        return events
    }

    @Test func laterWordsReplaceEarlierOnes() async throws {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(parts: [("By", false), ("Buy", false), ("Buy milk.", true), (" And", false), (" And", false)], last: [(" And tea.", true)]), sound: sound)
        let events = try await events(dictation) { if $0 == .text("Buy milk. And") { dictation.stop() } }
        #expect(events == [.listening, .text("By"), .text("Buy"), .text("Buy milk."), .text("Buy milk. And"), .text("Buy milk. And tea.")])
        #expect(!sound.isOn)
    }

    @Test func startsAgainAfterItEnded() async throws {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(), sound: sound)
        for _ in 0..<2 { #expect(try await events(dictation) { _ in dictation.stop() } == [.listening]) }
        #expect(sound.starts == 2)
    }

    /// The person clicks twice quickly, or goes to another chat and dictates there.
    @Test func startsAgainWhileTheLastOneIsEnding() async throws {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(last: [("Last.", true)]), sound: sound)
        for try await event in dictation.start() where event == .listening {
            dictation.stop()
            #expect(try await events(dictation) { _ in dictation.stop() } == [.listening, .text("Last.")])
        }
        let reader = Task { try await events(dictation) }
        while !sound.isOn { try await Task.sleep(for: .milliseconds(5)) }
        reader.cancel()
        #expect(try await events(dictation) { _ in dictation.stop() } == [.listening, .text("Last.")])
        #expect(!sound.isOn && sound.starts == 4)
    }

    @Test func stopRightAfterStartHolds() async throws {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(download: .milliseconds(20)), sound: sound)
        for _ in 0..<50 {
            let stream = dictation.start()
            await Task.detached { dictation.stop() }.value
            for try await event in stream { #expect(event != .listening) }
        }
        #expect(sound.starts == 0)
    }

    @Test func aLostMicrophoneKeepsTheWordsAndSaysWhy() async {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(parts: [("Buy", false)], last: [("Buy milk.", true)]), sound: sound)
        let problem = ShellError(.unavailable, "No microphone was found.", recovery: "Connect one, then try again.")
        var heard: [DictationEvent] = []
        await #expect(throws: problem) {
            for try await event in dictation.start() { heard.append(event); if event == .text("Buy") { sound.fail(problem) } }
        }
        #expect(heard.last == .text("Buy milk."))
    }

    @Test func aRefusedMicrophoneSaysWhatToDo() async {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(), sound: sound) { false }
        await #expect(throws: ShellError(.notAllowed, "The app may not use the microphone.", recovery: "Allow it in System Settings, under Privacy & Security.")) { try await events(dictation) }
        #expect(sound.starts == 0)
    }

    @Test func stoppingADownloadEndsWithoutText() async throws {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(download: .seconds(60)), sound: sound)
        #expect(try await events(dictation) { if $0 == .preparing(0.5) { dictation.stop() } } == [.preparing(nil), .preparing(0.5)])
        #expect(sound.starts == 0)
    }

    @Test func aProblemReachesThePerson() async {
        let problem = ShellError(.unavailable, "Dictation does not support Latin yet.")
        await #expect(throws: problem) { try await events(SpeechDictation(recognizer: FakeRecognizer(problem: problem), sound: sound)) }
    }

    @Test func onlyOneAtATime() async throws {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(), sound: sound)
        var isFirst = true
        for try await event in dictation.start() where event == .listening && isFirst {
            isFirst = false
            await #expect(throws: ShellError(.unavailable, "Dictation is already on.")) { try await events(dictation) }
            #expect(sound.isOn)
            dictation.stop()
        }
    }

    @Test func leavingTurnsTheMicrophoneOff() async throws {
        let dictation = SpeechDictation(recognizer: FakeRecognizer(), sound: sound)
        let reader = Task { try await events(dictation) }
        while !sound.isOn { try await Task.sleep(for: .milliseconds(5)) }
        reader.cancel()
        while sound.isOn { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// What happens when the person plugs in another microphone.
    @Test func soundOfAnyKindBecomesOneFormat() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!, converter = SoundConverter(to: format)
        for (rate, channels) in [(44_100.0, 2), (48_000, 1), (16_000, 1)] as [(Double, AVAudioChannelCount)] {
            var frames = 0
            for _ in 0..<10 {
                let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!, frameCapacity: 4096)!
                buffer.frameLength = 4096
                for channel in 0..<Int(channels) { for i in 0..<4096 { buffer.floatChannelData![channel][i] = sin(Float(i) / 20) } }
                let sound = try #require(converter.convert(buffer))
                #expect(sound.buffer.format == format)
                frames += Int(sound.buffer.frameLength)
            }
            #expect(abs(Double(frames) - 40_960 * 16_000 / rate) < 400)
        }
    }
}

/// The microphone's own rules, with an engine that records nothing.
struct MicrophoneTests {
    private final class FakeEngine: SoundEngine, Sendable {
        let on = Mutex(false), starts = Mutex(0)
        /// Called while the engine starts again after the microphone changed.
        let restart: @Sendable () throws -> Void
        init(restart: @escaping @Sendable () throws -> Void) { self.restart = restart }
        var isRunning: Bool { on.withLock { $0 } }
        func start(_ format: AVAudioFormat, _ out: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation) throws {
            if starts.withLock({ $0 += 1; return $0 }) > 1 { try restart() }
            on.withLock { $0 = true }
        }
        func stop() { on.withLock { $0 = false } }
    }

    @Test func goesOnWithTheNewMicrophone() throws {
        let engine = FakeEngine {}, microphone = Microphone { engine }
        _ = try microphone.start(FakeRecognizer.format)
        microphone.microphoneChanged()
        #expect(engine.starts.withLock { $0 } == 1, "nothing changed for a running engine")
        engine.stop(); microphone.microphoneChanged()
        #expect(engine.isRunning && engine.starts.withLock { $0 } == 2)
        microphone.stop()
        #expect(!engine.isRunning)
        microphone.microphoneChanged()
        #expect(!engine.isRunning, "off stays off")
    }

    @Test func noNewMicrophoneIsAProblem() async throws {
        let problem = ShellError(.unavailable, "No microphone was found.")
        let engine = FakeEngine { throw problem }, microphone = Microphone { engine }
        let sound = try microphone.start(FakeRecognizer.format)
        engine.stop(); microphone.microphoneChanged()
        await #expect(throws: problem) { for try await _ in sound {} }
    }

    /// Stop comes while the engine is just starting again.
    @Test func stopDuringARestartHolds() async throws {
        let restarting = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
        let engine = FakeEngine { restarting.signal(); _ = goOn.wait(timeout: .now() + 0.3) }, microphone = Microphone { engine }
        _ = try microphone.start(FakeRecognizer.format)
        engine.stop()
        let done = AsyncStream<Void>.makeStream()
        DispatchQueue.global().async { microphone.microphoneChanged(); done.continuation.yield() }
        DispatchQueue.global().async { restarting.wait(); microphone.stop(); done.continuation.yield() }
        var ended = done.stream.makeAsyncIterator()
        await ended.next(); await ended.next()
        #expect(!engine.isRunning)
        goOn.signal()
    }
}

/// macOS's own recognition on a sentence that `say` writes to a file. Nothing is played or recorded.
struct SystemRecognizerTests {
    /// The file as if it were spoken into the microphone.
    private final class SoundFile: SoundSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func start(_ format: AVAudioFormat) throws -> AsyncThrowingStream<AnalyzerInput, any Error> {
            let file = try AVAudioFile(forReading: url), converter = SoundConverter(to: format), (sound, out) = AsyncThrowingStream<AnalyzerInput, any Error>.makeStream()
            while file.framePosition < file.length, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) {
                try file.read(into: buffer)
                if let input = converter.convert(buffer) { out.yield(input) }
            }
            out.finish()
            return sound
        }
        func stop() {}
    }

    static func canRun() async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        // Never a download in a test.
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "en-US" }
    }

    @Test(.enabled("needs US English for dictation") { await canRun() }, .timeLimit(.minutes(5))) func hearsASentence() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say"); say.arguments = ["-o", file.path, "Buy milk and bread tomorrow. Then call the plumber."]
        try say.run(); say.waitUntilExit()
        try #require(say.terminationStatus == 0)
        var last = ""
        for try await event in SpeechDictation(recognizer: SystemRecognizer(locale: Locale(identifier: "en_US")), sound: SoundFile(file)).start() { if case .text(let text) = event { last = text } }
        #expect(last.localizedCaseInsensitiveContains("milk") && last.localizedCaseInsensitiveContains("plumber"), "Heard: \(last)")
    }

    @Test func anUnknownLanguageIsNamed() async {
        guard SpeechTranscriber.isAvailable else { return }
        await #expect { try await SystemRecognizer(locale: Locale(identifier: "la")).prepare { _ in } } throws: { ($0 as? ShellError)?.message.hasPrefix("Dictation does not support ") == true }
    }
}
