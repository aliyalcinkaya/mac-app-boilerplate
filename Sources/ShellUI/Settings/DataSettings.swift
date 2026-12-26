import AppKit
import ShellCore
import SwiftUI

struct DataSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var sizes: DataSizes?
    @State private var backups: [BackupInfo] = []
    @State private var busy: LocalizedStringKey?
    @State private var problem: String?
    @State private var restoring: BackupInfo?
    @State private var choosingFolder = false

    var body: some View {
        let jobsRunning = !model.jobs.running.isEmpty
        Section {
            LabeledContent {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.paths.root]) }
            } label: {
                RowText(verbatim: String(localized: "App data"), detail: (model.paths.root.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
            }
            LabeledContent("Records", value: format(sizes?.records))
            if model.services.warehouse != nil { LabeledContent("Large data", value: format(sizes?.warehouse)) }
            LabeledContent("Backups", value: format(sizes?.backups))
        }
        .task { await refresh() }

        Section {
            LabeledContent {
                HStack {
                    if let busy { ProgressView().controlSize(.small); Text(busy).foregroundStyle(.secondary) }
                    Button("Back Up Now", action: backUp).disabled(busy != nil)
                }
            } label: {
                RowText("Make a backup", detail: model.services.updates?.state.isOff == false ? "Also made before every update. The last 20 are kept." : "The last 20 are kept.")
            }
            if let problem { ProblemText(problem) }
            ForEach(backups) { backup in
                LabeledContent {
                    Button("Restore…") { restoring = backup }.disabled(busy != nil || jobsRunning)
                        .accessibilityLabel("Restore the backup from \(backup.createdAt.formatted(date: .abbreviated, time: .shortened))")
                } label: {
                    RowText(verbatim: backup.createdAt.formatted(date: .abbreviated, time: .shortened),
                            detail: [backup.reason, format(backup.bytes)].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            }
        } footer: {
            if jobsRunning, !backups.isEmpty { Text("You can restore when the running jobs finish.").foregroundStyle(.secondary) }
        }
        .confirmationDialog("Restore this backup?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                            presenting: restoring) { backup in
            Button("Restore", role: .destructive) { restore(backup) }
        } message: { backup in
            Text("Your data goes back to \(backup.createdAt.formatted(date: .long, time: .shortened)). Anything you changed after that is replaced.")
        }

        Section {
            LabeledContent {
                Button("Export…") { choosingFolder = true }
            } label: {
                RowText("Export all my data", detail: "One folder with every record, in open formats. Saved keys are left out.")
            }
            LabeledContent {
                Button("Delete…", role: .destructive) { window.sheet = .deleteEverything }.disabled(busy != nil)
            } label: {
                RowText("Delete all my data", detail: "Removes records, connections, backups and saved keys from this Mac.")
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder): export(to: folder)
            case .failure(let error): problem = ShellError.text(error)
            }
        }
        .fileDialogConfirmationLabel("Export Here")
    }

    private func format(_ bytes: Int64?) -> String { bytes?.formatted(.byteCount(style: .file)) ?? "" }

    private func refresh() async {
        do { backups = try model.services.vault.backups().sorted { $0.createdAt > $1.createdAt } } catch { problem = ShellError.text(error) }
        sizes = await DataSizes.measure(model.paths)
    }

    private func perform(_ title: LocalizedStringKey, done: String, _ work: @escaping () async throws -> Void) {
        busy = title; problem = nil
        Task {
            do { try await work(); window.toast = Toast(done) } catch { problem = ShellError.text(error) }
            busy = nil
            await refresh()
        }
    }

    private func backUp() {
        perform("Backing up…", done: String(localized: "Backup made")) {
            _ = try await model.whileVaultWorks { try await model.services.vault.backUp(reason: String(localized: "Made by you")) }
        }
    }

    private func restore(_ backup: BackupInfo) {
        perform("Restoring…", done: String(localized: "Backup restored")) { try await model.restore(backup) }
    }

    /// A job, so it goes on when the person leaves this page and ends with a notification.
    private func export(to folder: URL) {
        let vault = model.services.vault
        let job = model.jobs.run(String(localized: "Export all data"), route: Route(ShellPageID.settings, item: "data")) { _ in
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let made = try await vault.exportAll(to: folder)
            return String(localized: "Saved as “\(made.lastPathComponent)” in “\(folder.lastPathComponent)”.")
        }
        Task {
            let notifies = await model.services.permissions.status(.notifications) == .granted
            // A small export may have ended by now, and has said so.
            if model.jobs.running.contains(where: { $0.id == job.id }) {
                window.toast = Toast(notifies ? String(localized: "Export started. You get a notification when it is ready.")
                    : String(localized: "Export started. The sidebar shows it until it is ready."))
            }
            model.askToNotify()
        }
    }
}

struct DataSizes: Equatable {
    var records, warehouse, backups: Int64

    @concurrent static func measure(_ paths: AppPaths) async -> DataSizes {
        // SQLite and DuckDB keep recent writes in files beside the main one.
        func withSideFiles(_ url: URL) -> Int64 {
            ["", "-wal", "-shm", ".wal"].reduce(0) { $0 + size(URL(filePath: url.path(percentEncoded: false) + $1)) }
        }
        return DataSizes(records: withSideFiles(paths.database), warehouse: withSideFiles(paths.warehouse), backups: folderSize(paths.backups))
    }

    private nonisolated static func size(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true ? Int64(values?.fileSize ?? 0) : 0
    }

    private nonisolated static func folderSize(_ folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
        var total: Int64 = 0
        while let url = files?.nextObject() as? URL { total += size(url) }
        return total
    }
}
