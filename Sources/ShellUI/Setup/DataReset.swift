import ShellCore

extension AppModel {
    /// Puts a backup back, then shows the records and settings that came with it.
    func restore(_ backup: BackupInfo) async throws {
        try await replaceData { try await services.vault.restore(backup) }
    }

    /// Removes everything the app keeps on this Mac and returns to first run.
    func deleteEverything() async throws {
        try await replaceData {
            try await services.vault.deleteEverything()
            try await services.spotlight?.removeAll()
        }
    }

    private func replaceData(_ work: () async throws -> Void) async throws {
        // Anything still running would write into the new store.
        chat.stopAll()
        forgetSteps()
        for task in disconnecting.values { await task.value }
        for job in jobs.running { jobs.cancel(job.id) }
        await jobs.waitUntilIdle()
        // Also when it failed halfway: the screen shows what is left.
        defer {
            reloadRecords()
            // Again, because a person may have changed something while it ran.
            forgetSteps()
        }
        try await whileVaultWorks(work)
        // Only when all of it worked: first run replaces the sheet that would show an error.
        settings.reload()
    }

    /// Takes back every offer to undo, in every window.
    private func forgetSteps() {
        // First, or closing the toast of a disconnect would carry it out.
        leaving = []
        ShellAppDelegate.current?.controllers.forEach { $0.model.forgetUndo() }
    }
}
