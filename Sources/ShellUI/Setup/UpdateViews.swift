import ShellChatUI
import ShellCore
import SwiftUI

extension UpdateState {
    var isOff: Bool { if case .off = self { true } else { false } }

    /// One line for Settings and the banner.
    var summary: String {
        switch self {
        case .off(let reason): reason
        case .idle(nil): String(localized: "Not checked yet.")
        case .idle(let date?): String(localized: "You are up to date. Last checked \(date.formatted(.relative(presentation: .named))).")
        case .checking: String(localized: "Checking…")
        case .available(let info): String(localized: "Version \(info.version) is available.")
        case .downloading: String(localized: "Downloading the update…")
        case .waitingForJobs(1): String(localized: "The update waits for 1 running job.")
        case .waitingForJobs(let count): String(localized: "The update waits for \(count) running jobs.")
        case .installing: String(localized: "Installing the update…")
        case .failed(let message): String(localized: "The update did not work. \(message)")
        }
    }
}

/// On Home while there is an update to install, or one under way. Takes no space otherwise.
public struct UpdateBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window

    public init() {}

    public var body: some View {
        switch model.services.updates?.state {
        case .available(let info):
            banner(Text("**\(model.identity.name) \(info.version) is available.** You have \(model.identity.version)."), button: "See What’s New")
        case .downloading, .waitingForJobs, .installing:
            banner(Text(model.services.updates?.state.summary ?? ""), button: "Show Progress")
        default: EmptyView()
        }
    }

    private func banner(_ text: Text, button: LocalizedStringKey) -> some View {
        GroupBox {
            HStack {
                Label { text } icon: { Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.tint) }
                Spacer()
                Button(button) { window.sheet = .releaseNotes }.buttonStyle(.borderedProminent)
            }
            .padding(4)
        }
    }
}

/// From "is available" to the restart, in one sheet that follows the updater.
struct UpdateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            switch model.services.updates?.state {
            case .available(let info): available(info)
            case .downloading(let fraction):
                SheetTitle("Downloading the update")
                ProgressView(value: fraction).progressViewStyle(.linear).accessibilityLabel("Download progress")
                hideOrCancel
            case .waitingForJobs(let count): waiting(count)
            case .installing:
                SheetTitle("Installing the update", detail: "\(model.identity.name) backs up its data, closes and opens again by itself.")
                ProgressView().progressViewStyle(.linear)
                // Something, such as a question in another window, can keep the app from closing. This asks it again.
                Button("Relaunch Now") { model.services.updates?.install() }
            case .checking:
                SheetTitle("Checking for updates")
                ProgressView().progressViewStyle(.linear)
                hide
            case .failed(let message):
                SheetTitle("The update did not work", detail: "You can go on using \(model.identity.name) \(model.identity.version).")
                ProblemText(message)
                HStack {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Try Again") { model.services.updates?.check() }.keyboardShortcut(.defaultAction)
                }
            case .idle:
                SheetTitle("You are up to date", detail: "\(model.identity.name) \(model.identity.version) is the newest version found.")
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction).alsoOnEscape(dismiss)
            case .off(let reason): noUpdater(reason)
            case nil: noUpdater(String(localized: "This copy does not update itself."))
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private var hide: some View { Button("Hide") { dismiss() }.keyboardShortcut(.cancelAction) }

    private var hideOrCancel: some View {
        HStack {
            Button("Cancel Update") {
                // Checking again brings the offer back; without it the app would claim to be up to date.
                model.services.updates?.dismiss(); model.services.updates?.check()
                dismiss()
            }
            hide
        }
    }

    @ViewBuilder private func noUpdater(_ reason: String) -> some View {
        SheetTitle("Updates are off")
        Text(verbatim: reason).foregroundStyle(.secondary).multilineTextAlignment(.center)
        Button("OK") { dismiss() }.keyboardShortcut(.defaultAction).alsoOnEscape(dismiss)
    }

    @ViewBuilder private func available(_ info: UpdateInfo) -> some View {
        SheetTitle("\(model.identity.name) \(info.version) is available", detail: "You have \(model.identity.version).")
        ReleaseNotes(markdown: info.notes)
        HStack {
            // The update stays on offer: the banner on Home keeps showing it.
            Button("Later") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Install and Relaunch") { model.services.updates?.install() }.keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func waiting(_ count: Int) -> some View {
        let name = model.identity.name
        SheetTitle("Finishing up before restarting", detail: count == 1
            ? "1 job is still running. \(name) waits for it, backs up its data, then installs the update."
            : "\(count) jobs are still running. \(name) waits for them, backs up its data, then installs the update.")
        ForEach(model.jobs.running) { job in
            ProgressView(value: job.progress) { Text(verbatim: job.title) } currentValueLabel: { Text(verbatim: job.detail ?? "") }
                .progressViewStyle(.linear)
        }
        hideOrCancel
        Text("If you hide this, the restart still happens when the work is done.").font(.callout).foregroundStyle(.secondary)
    }
}

/// Shown once after an update, and from Settings › Updates.
struct WhatsNewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            SheetTitle("What’s new in \(model.identity.name) \(model.identity.version)")
            ReleaseNotes(markdown: model.configuration.whatsNew)
            Button("Continue") { dismiss() }.keyboardShortcut(.defaultAction).alsoOnEscape(dismiss)
        }
        .padding(24)
        .frame(width: 440)
    }
}

private extension View {
    /// For the only button of a sheet: one button cannot have both Return and Esc.
    func alsoOnEscape(_ dismiss: DismissAction) -> some View {
        background { Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }
}

private struct ReleaseNotes: View {
    let markdown: String
    var body: some View {
        if markdown.isEmpty {
            Text("There are no release notes for this version.").foregroundStyle(.secondary)
        } else {
            ScrollView { ChatMarkdownView(text: markdown, linkSchemes: ["https", "mailto"]).padding(12) }
                .frame(height: 220)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
    }
}
