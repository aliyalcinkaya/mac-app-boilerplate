import AVFoundation
import ShellCore
import Speech
import Synchronization

/// Where the sound comes from: the microphone, or a file in tests.
protocol SoundSource: Sendable {
    /// Sound in `format` until `stop`. Ends with an error when the sound stops coming.
    func start(_ format: AVAudioFormat) throws -> AsyncThrowingStream<AnalyzerInput, any Error>
    /// Ends the stream. Does nothing when it is off.
    func stop()
}

/// What records. Tests stand in for it.
protocol SoundEngine {
    var isRunning: Bool { get }
    /// Starts, also again after the microphone changed.
    func start(_ format: AVAudioFormat, _ out: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation) throws
    func stop()
}

/// The microphone chosen in System Settings. When the person plugs in or removes one, it goes on with the new one.
final class Microphone: SoundSource {
    private struct Session {
        var engine: any SoundEngine, format: AVAudioFormat, out: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation, watch: Task<Void, Never>
        func end(_ error: (any Error)? = nil) { watch.cancel(); engine.stop(); out.finish(throwing: error) }
    }
    /// The engine starts and stops only inside this lock, so nothing can turn it on again after `stop`.
    private let session = Mutex<Session?>(nil)
    private let makeEngine: @Sendable () -> any SoundEngine

    init(engine: @escaping @Sendable () -> any SoundEngine = { InputEngine() }) { makeEngine = engine }

    func start(_ format: AVAudioFormat) throws -> AsyncThrowingStream<AnalyzerInput, any Error> {
        let (sound, out) = AsyncThrowingStream<AnalyzerInput, any Error>.makeStream()
        try session.withLock { session in
            let engine = makeEngine()
            try engine.start(format, out)
            let watch = Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange).map({ _ in }) { self?.microphoneChanged() }
            }
            session = Session(engine: engine, format: format, out: out, watch: watch)
        }
        return sound
    }

    func stop() {
        session.withLock { session in session?.end(); session = nil }
    }

    func microphoneChanged() {
        session.withLock { session in
            guard let now = session, !now.engine.isRunning else { return }
            do { try now.engine.start(now.format, now.out) } catch {
                ShellLog.logger("speech").error("The microphone changed and the new one did not start: \(error.localizedDescription, privacy: .public)")
                now.end(error); session = nil
            }
        }
    }
}

private struct InputEngine: SoundEngine {
    private let engine = AVAudioEngine()
    var isRunning: Bool { engine.isRunning }

    func start(_ format: AVAudioFormat, _ out: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation) throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        guard input.outputFormat(forBus: 0).sampleRate > 0 else {
            throw ShellError(.unavailable, String(localized: "No microphone was found."), recovery: String(localized: "Connect one, then try again."))
        }
        let converter = SoundConverter(to: format)
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
            if let sound = converter.convert(buffer) { out.yield(sound) }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw ShellError(.unavailable, String(localized: "The microphone could not start."), recovery: String(localized: "Check that no other app is holding it, then try again."))
        }
    }

    func stop() { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
}

/// Brings sound of any rate and number of channels into one format.
final class SoundConverter: Sendable {
    private let format: AVAudioFormat
    private let converter = Mutex<AVAudioConverter?>(nil)
    init(to format: AVAudioFormat) { self.format = format }

    func convert(_ buffer: AVAudioPCMBuffer) -> AnalyzerInput? {
        converter.withLock { converter in
            if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
            let room = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
            guard let converter, let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
            var isUsed = false
            converter.convert(to: result, error: nil) { _, status in
                // Not the end: the next buffer goes on from here.
                guard !isUsed else { status.pointee = .noDataNow; return nil }
                isUsed = true; status.pointee = .haveData
                return buffer
            }
            return result.frameLength > 0 ? AnalyzerInput(buffer: result) : nil
        }
    }
}
