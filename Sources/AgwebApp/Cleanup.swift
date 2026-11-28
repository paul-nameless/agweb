import AgwebCore
import AppKit

/// Seconds agweb has been running, carried across launches (SavedWorkspaces.clock) and stopped while the Mac sleeps:
/// cleanup counts only that time, so a week with agweb quit, or a holiday, closes nothing.
@MainActor enum RunningClock {
    private static var base = 0.0
    private static var since = ProcessInfo.processInfo.systemUptime
    static var now: Double { base + ProcessInfo.processInfo.systemUptime - since }
    static func start(from saved: Double) {
        base = saved
        since = ProcessInfo.processInfo.systemUptime
    }
}

extension Browser {
    /// Closes what agweb has run for the close-unused-days setting (0: never) without using: such a workspace, and in a
    /// used one such a tab other than the agent's current one. Leaves alone the person's own workspaces with tabs (no
    /// agent drives them), one running a command, recording or asking the person, and the tab the window shows.
    func closeUnused() {
        // Not while settings.json can't be read: its default (7) may be far shorter than the person's choice.
        guard ConfigStore.shared.readable else { return }
        let days = ConfigStore.shared.global("close-unused-days")?.int ?? 7
        guard days > 0 else { return }
        let now = RunningClock.now, limit = Double(days) * 86_400
        let shown = model.displayedTabID
        // No current tab: the person's own workspace, or an agent's whose last tab closed, which may go once old.
        for workspace in model.workspaces where workspace.currentID != nil || workspace.tabs.isEmpty {
            guard !workspace.busy, workspace.recorder == nil, !workspace.tabs.contains(where: { $0.asking != nil }) else { continue }
            if now - workspace.usedClock > limit, !workspace.tabs.contains(where: { $0.id == shown }) {
                CleanupLog.write("closed workspace \(workspace.name)\(workspace.profile.map { " (profile \($0))" } ?? ""), unused "
                                 + "\(CleanupLog.hours(now - workspace.usedClock)) of \(days) days: "
                                 + (workspace.tabs.isEmpty ? "no tabs" : workspace.tabs.map(\.currentURL).joined(separator: " ")))
                closeWorkspace(workspace)
                continue
            }
            for tab in workspace.tabs where now - tab.usedClock > limit && tab.id != workspace.currentID && tab.id != shown {
                CleanupLog.write("closed a tab in \(workspace.name), unused \(CleanupLog.hours(now - tab.usedClock)) of \(days) days: \(tab.currentURL)")
                closeTab(tab)
            }
        }
    }

    /// Hourly; the first run comes with the restored workspaces.
    func scheduleCloseUnused() {
        closeUnused()
        let timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.closeUnused() } }
        timer.tolerance = 300
    }
}

/// <root>/logs/cleanup.log (0600, it names URLs): each workspace and tab closeUnused closed, so "where did my
/// workspaces go" has an answer. Moved to cleanup.1.log at 1 MB.
enum CleanupLog {
    static func hours(_ seconds: Double) -> String { "\(Int(seconds / 3600)) h" }

    @MainActor static func write(_ line: String) {
        let folder = Agweb.logsFolder, file = folder.appendingPathComponent("cleanup.log")
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > 1_000_000 {
            let old = folder.appendingPathComponent("cleanup.1.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: file, to: old)
        }
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("\(Date().ISO8601Format()) \(line)\n".utf8))
    }
}
