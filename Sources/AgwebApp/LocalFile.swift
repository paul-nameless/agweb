import Foundation

/// Asks macOS for a local file off the main thread, before WebKit asks on it. `loadFileURL` has a sandbox extension issued
/// for the file's folder, and WebKit then stats the file, both synchronously on the main thread; while macOS holds such a
/// call (its prompt for access to the folder waits for the person, a network disk doesn't answer), every workspace waits
/// with it. Once macOS has answered here, yes or no, WebKit's own calls for the same path should return at once.
@MainActor
final class LocalFile {
    private(set) var answered = false
    private var naps: Set<Task<Void, Never>> = []

    /// Until macOS answers, 100 ms at most, so the caller can check whether the load is still wanted.
    func wait() async {
        let nap = Task { _ = try? await Task.sleep(for: .milliseconds(100)) }
        naps.insert(nap)
        await nap.value
        naps.remove(nap)
    }

    /// One thread per path, however many loads ask for it: nothing can interrupt a call macOS holds, so its thread stays
    /// until macOS lets it go. A thread of its own, as a few held ones would use up Swift's pool.
    private static var asking: [String: LocalFile] = [:]

    static func ask(_ path: String) -> LocalFile {
        if let already = asking[path] { return already }
        let file = LocalFile()
        asking[path] = file
        let thread = Thread {
            touch(path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    file.answered = true
                    asking[path] = nil
                    file.naps.forEach { $0.cancel() }
                }
            }
        }
        thread.name = "agweb local file"
        thread.qualityOfService = .userInitiated
        thread.start()
        return file
    }

    /// What it finds doesn't matter: WebKit asks again and reports a missing or refused file itself.
    nonisolated private static func touch(_ path: String) {
        var info = stat()
        // Only files and folders: opening a named pipe or a device does something to it.
        guard stat(path, &info) == 0, [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { return }
        // WebKit's network process, one for all workspaces, opens the file next: an open held there held every
        // workspace's page loads.
        let file = open(path, O_RDONLY | O_CLOEXEC)
        if file >= 0 { close(file) }
        // The request WebKit makes in loadFileURL. The sandbox judges it by a rule of its own (file-issue-extension), so
        // an open that returned doesn't prove this one will. Private API.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_extension_issue_file") else { return }
        typealias Issue = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UInt32) -> UnsafeMutablePointer<CChar>?
        free(unsafeBitCast(symbol, to: Issue.self)("com.apple.app-sandbox.read", path, 0))
    }
}
