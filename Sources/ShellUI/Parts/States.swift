import Accessibility
import ShellCore
import SwiftUI

/// Placeholder shapes while a page loads.
public struct LoadingState: View {
    public init() {}
    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Page title here").font(.title.bold())
            Text(verbatim: "One line that says what this page is about")
            RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(height: 130)
            Text(verbatim: "A longer line of text that stands for the content that is on its way here")
            Text(verbatim: "And a shorter line of text below it")
        }
        .redacted(reason: .placeholder)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

/// What a page shows when it has nothing yet, and the one thing to do about it.
public struct EmptyState: View {
    private let title: LocalizedStringResource
    private let symbol: String
    private let message: LocalizedStringResource?
    private let actionTitle: LocalizedStringResource?
    private let action: (() -> Void)?

    public init(_ title: LocalizedStringResource, symbol: String, message: LocalizedStringResource? = nil,
                actionTitle: LocalizedStringResource? = nil, action: (() -> Void)? = nil) {
        self.title = title; self.symbol = symbol; self.message = message; self.actionTitle = actionTitle; self.action = action
    }

    public var body: some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { Image(systemName: symbol) }
        } description: {
            if let message { Text(message) }
        } actions: {
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(.borderedProminent) }
        }
    }
}

/// What went wrong and the one button that fixes it. `fix` signs in again for an expired sign-in and otherwise does the work once more;
/// an error that trying again can't change shows no button.
public struct ErrorState: View {
    private let error: ShellError
    private let fix: (() -> Void)?
    public init(_ error: ShellError, fix: (() -> Void)? = nil) { self.error = error; self.fix = fix }

    /// Nil when doing the same again can't help.
    static func fixTitle(_ kind: ShellError.Kind) -> LocalizedStringResource? {
        switch kind {
        case .signInExpired: "Reconnect"
        case .offline: "Retry"
        case .unavailable, .failed: "Try Again"
        case .notAllowed, .notFound, .invalid: nil
        }
    }

    private var symbol: String {
        switch error.kind {
        case .offline: "wifi.slash"
        case .signInExpired: "person.crop.circle.badge.exclamationmark"
        case .notAllowed: "lock"
        case .notFound: "questionmark.folder"
        case .invalid, .unavailable, .failed: "exclamationmark.triangle"
        }
    }

    public var body: some View {
        ContentUnavailableView {
            Label { Text(verbatim: error.message) } icon: { Image(systemName: symbol) }
        } description: {
            if let recovery = error.recovery { Text(verbatim: recovery).textSelection(.enabled) }
        } actions: {
            if let title = Self.fixTitle(error.kind), let fix { Button(title, action: fix).buttonStyle(.borderedProminent) }
        }
    }
}

/// Above every page while there is no connection. Takes no space otherwise.
public struct OfflineBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var isChecking = false
    public init() {}

    public var body: some View {
        if !model.isOnline {
            GroupBox {
                HStack {
                    Label { Text("**You’re offline.** Showing what was saved on this Mac.") } icon: { Image(systemName: "wifi.slash").foregroundStyle(.orange) }
                    Spacer()
                    Button("Retry", action: retry).disabled(isChecking)
                }
                .padding(4)
            }
            .padding([.top, .horizontal], 16)
        }
    }

    private func retry() {
        isChecking = true
        Task {
            let isBack = await model.services.network.recheck()
            isChecking = false
            window.toast = Toast(isBack ? String(localized: "Back online") : String(localized: "Still offline"))
        }
    }
}
