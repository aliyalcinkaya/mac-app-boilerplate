import AppKit
import ShellCore
import SwiftUI

enum FirstRunStep: CaseIterable {
    case move, welcome, aiTool, licence

    /// Only the steps this Mac and this app need.
    static func needed(offersMove: Bool, hasAITool: Bool, licence: LicenceState?) -> [FirstRunStep] {
        allCases.filter {
            switch $0 {
            case .move: offersMove
            case .welcome: true
            case .aiTool: hasAITool
            case .licence: if case .licensed = licence { false } else { licence != nil }
            }
        }
    }
}

/// The first launch, one short screen at a time. Permissions are not asked here: each feature asks when it needs one.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var steps: [FirstRunStep] = []
    @State private var index = 0
    @State private var foundClients: [any MCPClientSetup] = []
    @State private var problem: String?
    @State private var showsPrivacy = false
    private var hasHome: Bool { model.canOpen(Route("home")) }

    var body: some View {
        VStack(spacing: 16) {
            if steps.isEmpty { ProgressView() } else {
                switch steps[index] {
                case .move: move
                case .welcome: welcome
                case .aiTool: aiTool
                case .licence: licence
                }
                if steps.count > 1 {
                    Text("Step \(index + 1) of \(steps.count)").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(24)
        .frame(width: 440)
        .task {
            for client in model.services.mcpClients where await client.isInstalled() { foundClients.append(client) }
            steps = FirstRunStep.needed(offersMove: model.services.mover?.shouldOffer == true, hasAITool: !foundClients.isEmpty,
                                        licence: model.services.licence?.state())
        }
    }

    private var name: String { model.identity.name }

    @ViewBuilder private var move: some View {
        SheetTitle("Move \(name) to your Applications folder?", detail: "Apps work best from there.")
        if let problem { ProblemText(problem) }
        HStack {
            Button("Not Now", action: next)
            Button("Move to Applications") {
                do { try model.services.mover?.move() } catch { problem = ShellError.text(error) }
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var welcome: some View {
        SheetTitle("Welcome to \(name)")
        Group {
            if let line = model.configuration.welcome { Text(line) }
            Text(hasHome ? "Your data is kept on this Mac, and there is no account to create. Setup that can wait is on Home." : "Your data is kept on this Mac, and there is no account to create.").foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 4) {
            Text(model.sendsReports ? "Usage statistics and crash reports are on." : "Nothing is reported to the app’s maker.")
                .foregroundStyle(.secondary)
            Button("Privacy…") { showsPrivacy = true }.buttonStyle(.link)
                .popover(isPresented: $showsPrivacy) { Form { PrivacySwitches() }.formStyle(.grouped).frame(width: 420) }
        }
        .font(.callout)
        Button("Continue", action: next).keyboardShortcut(.defaultAction)
    }

    @ViewBuilder private var aiTool: some View {
        SheetTitle("Connect your AI tool", detail: "\(name) found these on your Mac. They can read from the app; changes still need your approval.", icon: false)
        Form { Section { ForEach(foundClients, id: \.id) { MCPClientRow(client: $0) } } }
            .formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Skip", action: next)
            Button("Continue", action: next).keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var licence: some View {
        let canTry = switch model.licence { case .trial, .notNeeded: true; default: false }
        SheetTitle(canTry ? "Start your free trial" : "Your \(name) license", detail: "The license is checked on this Mac, so \(name) keeps working offline.")
        LicenceControls()
        if let problem { ProblemText(problem) }
        if canTry {
            Button("Start Trial") {
                do { try model.services.licence?.startTrial(); next() } catch { problem = ShellError.text(error) }
                model.refreshLicence()
            }
        } else {
            Button(model.licence.allowsUse ? "Continue" : "Not Now", action: next)
        }
    }

    private func next() {
        problem = nil
        if index + 1 < steps.count { index += 1; return }
        // A new install has nothing to compare with, so "What’s new" waits for the next update.
        model.settings.lastSeenVersion = model.identity.version
        window.go(Route(model.homePage))
        window.toast = Toast(hasHome ? String(localized: "You’re set up. First steps are on Home.") : String(localized: "You’re set up."))
        model.settings.firstRunDone = true
    }
}

/// The top of a sheet: the app's icon, one heading, one line.
struct SheetTitle: View {
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var icon = true
    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil, icon: Bool = true) {
        self.title = title; self.detail = detail; self.icon = icon
    }
    var body: some View {
        VStack(spacing: 8) {
            if icon { Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true) }
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}
