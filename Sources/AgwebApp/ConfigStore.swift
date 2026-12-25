import AgwebCore
import Foundation
import Observation

/// <root>/settings.json (ConfigFile), read again whenever it changes on disk, a hand edit included, and the value of
/// each setting (Config) that applies to a workspace.
@MainActor @Observable final class ConfigStore {
    static let shared = ConfigStore()
    static let url = Agweb.root.appendingPathComponent("settings.json")

    /// After a change to the file (`config`, the Settings tab, or a hand edit once noticed), so open tabs follow at once.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Nil when the file can't be read: every setting is at its default and no named profile loads.
    @ObservationIgnored private var cached: ConfigFile? = ConfigFile()
    @ObservationIgnored private var stamp: Stamp?
    @ObservationIgnored private var loaded = false
    /// Bumped on every change, so the Settings tab redraws.
    private var revision = 0

    var file: ConfigFile? {
        _ = revision
        reloadIfChanged()
        return cached
    }

    var readable: Bool { file != nil }

    static func key(_ name: String) -> Config.Key {
        guard let key = Config.keys.first(where: { $0.name == name }) else { fatalError("no setting \(name)") }
        return key
    }

    /// For a workspace (with its profile), a named profile, or neither: the global value.
    func resolve(_ key: Config.Key, workspace: Workspace? = nil, profile: String? = nil) -> (value: Config.Value?, level: Config.Level) {
        let file = file ?? ConfigFile()
        let profile = workspace.map(\.profile) ?? profile
        return Config.resolve(key, workspace: workspace?.config ?? [:], profile: profile.flatMap { file.profiles[$0] } ?? [:], global: file.global)
    }

    func global(_ name: String) -> Config.Value? { resolve(Self.key(name)).value }

    /// Why `file` is nil.
    var problem: String {
        FileManager.default.fileExists(atPath: Self.url.path) ? ConfigFile.unreadableFile
            : "profiles/proxies.json (from agweb 0.9) can't be read, so no named profile loads pages and settings.json isn't made; fix it, or remove it to drop every profile's proxy"
    }

    /// Sets (nil: removes) a global value, or a named profile's. Never while the file can't be read: a fresh one would
    /// drop every proxy and let those profiles load direct.
    func set(_ name: String, _ value: Config.Value?, profile: String?) throws {
        guard file != nil else { throw Failure(problem) }
        let exists = FileManager.default.fileExists(atPath: Self.url.path)
        let data = exists ? try Data(contentsOf: Self.url) : nil
        try write(try ConfigFile.setting(name, to: value, profile: profile, in: data))
    }

    /// A deleted profile's section goes with it; an unreadable file stays as it is, keeping every profile from loading.
    func remove(profile: String) {
        guard let data = try? Data(contentsOf: Self.url), let without = try? ConfigFile.removing(profile: profile, in: data) else { return }
        try? write(without)
    }

    private func write(_ data: Data) throws {
        guard writePrivately(data, to: Self.url) else { throw Failure("cannot write settings.json") }
        reloadIfChanged(notify: false)
        revision += 1
        onChange?()
    }

    /// Tells one version of the file from the next. Every read of a setting looks at the disk, two for each tab after every
    /// command (updateVisibility): FileManager's attributesOfItem took 45 µs a look, 16 ms a command at 200 tabs. lstat
    /// takes 1 µs, so looks need no cache, which could give a profile's store a proxy setting that is out of date.
    private struct Stamp: Equatable {
        let inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int

        init?(_ path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            (inode, size) = (info.st_ino, info.st_size)
            (seconds, nanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }
    }

    /// A change made by hand reaches open tabs too, once anything reads a setting.
    private func reloadIfChanged(notify: Bool = true) {
        let stamp = Stamp(Self.url.path)
        guard !loaded || stamp != self.stamp else { return }
        if stamp == nil, !Settings.store.bool(forKey: Self.migratedKey) {
            // Not loaded on failure: tried again on the next read, as 0.9 read proxies.json each time.
            guard migrate() else { cached = nil; return }
            if FileManager.default.fileExists(atPath: Self.url.path) { reloadIfChanged(notify: false); return }
        }
        let first = !loaded
        loaded = true
        self.stamp = stamp
        cached = stamp == nil ? ConfigFile() : (try? Data(contentsOf: Self.url)).flatMap(ConfigFile.read)
        if notify, !first { DispatchQueue.main.async { [weak self] in self?.revision += 1; self?.onChange?() } }
    }

    // Delete after 2026-12-28, with migratedKey: agweb 0.9 kept these in UserDefaults and profiles' proxies in
    // profiles/proxies.json; copied into settings.json once (a removed settings.json doesn't bring them back), leaving
    // the old ones as they were. False when proxies.json can't be read or the copy can't be written: then named
    // profiles load nothing, as 0.9 did.
    private static let migratedKey = "settingsMigrated"

    private func migrate() -> Bool {
        var global: [String: Any] = [:]
        let old = ["blockAds": "adblock", "backForwardCache": "back-forward-cache", "autoplayMedia": "autoplay",
                   "unloadIdleMinutes": "unload-minutes", "closeUnusedDays": "close-unused-days"]
        for (from, to) in old { if let value = Settings.store.object(forKey: from) { global[to] = value } }
        var object: [String: Any] = [:]
        let proxies = Agweb.profilesFolder.appendingPathComponent("proxies.json")
        if FileManager.default.fileExists(atPath: proxies.path) {
            guard let entries = (try? Data(contentsOf: proxies)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) else { return false }
            if !entries.isEmpty { object["profiles"] = entries.mapValues { ["proxy": $0] } }
        }
        if !global.isEmpty { object["global"] = global }
        if !object.isEmpty {
            guard let data = try? ConfigFile.encode(object), writePrivately(data, to: Self.url) else { return false }
        }
        Settings.store.set(true, forKey: Self.migratedKey)
        return true
    }
}

extension Workspace {
    func setting(_ name: String) -> Config.Value? { ConfigStore.shared.resolve(ConfigStore.key(name), workspace: self).value }
    private func isOn(_ name: String) -> Bool { setting(name)?.bool == true }

    var blocksAds: Bool { isOn("adblock") }
    var loadsImages: Bool { isOn("images") }
    var unloads: Bool { isOn("unload") }
    var backgroundAudio: Bool { isOn("background-audio") }
    var keepsBackForward: Bool { isOn("back-forward-cache") }
    /// Never on a named profile, whose connections every workspace on it shares; `config set` refuses that too.
    var ignoresHTTPSErrors: Bool { profile == nil && isOn("ignore-https-errors") }
    /// Pages may start media without a click: the setting, or a fake camera or mic, whose shim starts its AudioContext
    /// and pages show its stream after an await, past any click (with autoplay off the mic was silent, the preview black).
    var autoplays: Bool { isOn("autoplay") || !media.isEmpty }
}
