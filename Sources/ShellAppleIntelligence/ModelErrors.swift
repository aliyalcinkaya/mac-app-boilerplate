import Foundation
import FoundationModels
import ShellCore

/// What went wrong in the model, whichever version of macOS reports it.
enum ModelFailure: Error, Equatable {
    case stopped, tooLong, declined, busy, language, notReady, other(ShellError)

    init(_ error: any Error) {
        self = switch error {
        case let failure as ModelFailure: failure
        case is CancellationError: .stopped
        case let error as ShellError: .other(error)
        case let error as LanguageModelSession.ToolCallError: Self(error.underlyingError)
        case let error as LanguageModelSession.GenerationError: Self(before27: error)
        default: Self(since27: error) ?? .other(Self.unknown(error))
        }
    }

    private init(before27 error: LanguageModelSession.GenerationError) {
        self = switch error {
        case .exceededContextWindowSize: .tooLong
        case .guardrailViolation, .refusal: .declined
        case .rateLimited, .concurrentRequests: .busy
        case .unsupportedLanguageOrLocale: .language
        case .assetsUnavailable: .notReady
        default: .other(Self.unknown(error))
        }
    }

    private init?(since27 error: any Error) {
        // Older versions of Xcode do not know these types.
        #if compiler(>=6.4)
        guard #available(macOS 27, *) else { return nil }
        switch error {
        case let error as LanguageModelError:
            switch error {
            case .contextSizeExceeded: self = .tooLong
            case .guardrailViolation, .refusal: self = .declined
            case .rateLimited, .timeout: self = .busy
            case .unsupportedLanguageOrLocale: self = .language
            default: return nil
            }
        case is LanguageModelSession.Error: self = .busy
        case is SystemLanguageModel.Error: self = .notReady
        default: return nil
        }
        #else
        return nil
        #endif
    }

    private static func unknown(_ error: any Error) -> ShellError {
        ShellError(.failed, String(localized: "Apple Intelligence could not finish: \(error.localizedDescription)"), recovery: String(localized: "Try again or choose another agent."))
    }

    /// For the person: what happened, and what to do.
    var shellError: ShellError {
        switch self {
        case .stopped: ShellError(.failed, String(localized: "Stopped."))
        case .tooLong: ShellError(.failed, String(localized: "This chat is too long for Apple Intelligence."), recovery: String(localized: "Start a new chat or choose another agent."))
        case .declined: ShellError(.notAllowed, String(localized: "Apple Intelligence declined to answer this."), recovery: String(localized: "Ask in another way or choose another agent."))
        case .busy: ShellError(.failed, String(localized: "Apple Intelligence is busy right now."), recovery: String(localized: "Try again in a moment."))
        case .language: ShellProblem.language
        case .notReady: ShellProblem.downloading
        case .other(let error): error
        }
    }
}

/// The words for a model that cannot be used at all.
enum ShellProblem {
    static let language = ShellError(.unavailable, String(localized: "Apple Intelligence does not support this language yet."), recovery: String(localized: "Choose another agent."))
    static let downloading = ShellError(.unavailable, String(localized: "macOS is still getting the model ready."), recovery: String(localized: "Try again later."))
}

extension ModelProblem {
    /// The page “Apple Intelligence & Siri” in System Settings.
    var settings: URL? { self == .turnedOff ? URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") : nil }

    var shellError: ShellError {
        switch self {
        case .notSupported: ShellError(.unavailable, String(localized: "This Mac does not support Apple Intelligence."), recovery: String(localized: "Choose another agent."))
        case .turnedOff: ShellError(.unavailable, String(localized: "Apple Intelligence is turned off."), recovery: String(localized: "Turn it on in System Settings."))
        case .downloading: ShellProblem.downloading
        case .language: ShellProblem.language
        }
    }
}

extension ShellError {
    /// The message and what to do, as one text.
    var inFull: String { [message, recovery].compactMap(\.self).joined(separator: " ") }
}
