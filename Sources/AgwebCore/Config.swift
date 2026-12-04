import Foundation

/// `agweb config`: every setting, the levels it may be set at, and the value that applies. A workspace's own value
/// wins, then its named profile's, then the global one, then the default. Workspace values live with the workspace in
/// workspaces.json; global and profile ones in <root>/settings.json (ConfigFile). A new setting is one entry in `keys`.
public enum Config {
    public enum Level: String, Sendable { case workspace, profile, global, `default` }

    public enum Value: Equatable, Sendable, CustomStringConvertible {
        case bool(Bool), int(Int), proxy(ProxySpec)

        public var bool: Bool? { if case .bool(let on) = self { on } else { nil } }
        public var int: Int? { if case .int(let n) = self { n } else { nil } }

        /// A proxy shows without its password.
        public var description: String {
            switch self {
            case .bool(let on): on ? "on" : "off"
            case .int(let n): "\(n)"
            case .proxy(let spec): spec.description + (spec.password == nil ? "" : ", password saved")
            }
        }
    }

    public struct Key: Sendable {
        public enum Kind: Equatable, Sendable {
            case toggle
            /// The Settings tab's choices, so it can always show the value.
            case choice([Int])
            case proxy
        }

        public let name: String
        /// Where it may be set; the default applies below them all.
        public let levels: [Level]
        public let kind: Kind
        public let defaultValue: Value?
        /// What on (a choice: the setting) and off (a proxy: none) mean.
        let on: String
        let off: String

        public func meaning(_ value: Value?) -> String {
            switch kind {
            case .toggle: value?.bool == true ? on : off
            case .choice: on
            case .proxy: value == nil ? off : on
            }
        }
    }

    public static let keys: [Key] = [
        Key(name: "adblock", levels: [.workspace, .profile, .global], kind: .toggle, defaultValue: .bool(true),
            on: "ads and trackers are blocked with uBlock Origin's lists (agweb adblock shows them); pages opened directly always load",
            off: "ads and trackers load"),
        Key(name: "autoplay", levels: [.workspace, .profile, .global], kind: .toggle, defaultValue: .bool(false),
            on: "pages start video and sound by themselves",
            off: "pages' video and sound wait for a click (agweb click counts); a workspace with media set always may"),
        Key(name: "back-forward-cache", levels: [.workspace, .profile, .global], kind: .toggle, defaultValue: .bool(false),
            on: "Back and Forward restore the pages a tab left, kept in memory (often 100 MB or more each)",
            off: "Back and Forward reload the page, losing its typed text and state; onto a form's result they stop instead of sending it again"),
        Key(name: "background-audio", levels: [.workspace, .profile, .global], kind: .toggle, defaultValue: .bool(false),
            on: "the workspace's tabs are heard, shown in the window or not (music); a tab one can hear is never unloaded",
            off: "agents' tabs are muted, the one shown in the window too; the person unmutes one from its menu"),
        // A fresh workspace only: a named profile's connections and cache are shared by its workspaces, so one agent's
        // test of a local server would reach the others.
        Key(name: "ignore-https-errors", levels: [.workspace], kind: .toggle, defaultValue: .bool(false),
            on: "pages with an invalid certificate (self-signed, expired, another site's) load, for testing your own servers; once accepted, a site's stays accepted until the workspace closes; agweb's passkeys don't answer there either, until then",
            off: "a page with an invalid certificate doesn't load, and its tab says why"),
        Key(name: "images", levels: [.workspace, .profile, .global], kind: .toggle, defaultValue: .bool(true),
            on: "pages load their images",
            off: "pages' images (img, CSS backgrounds, icons) aren't fetched; markdown still gives their URLs, an image opened directly loads, and back on they show after a reload"),
        Key(name: "unload", levels: [.workspace, .profile, .global], kind: .toggle, defaultValue: .bool(true),
            on: "a tab unused for unload-minutes is unloaded to free memory and reloads when used; the current tab slows 30 s after a command, then freezes",
            off: "tabs keep their pages however long they sit unused, and the current tab keeps running unseen while the window is open"),
        Key(name: "unload-minutes", levels: [.global], kind: .choice([0, 10, 30, 120]), defaultValue: .int(30),
            on: "tabs unused this long are unloaded, sooner when the Mac is short on memory (0: never)", off: ""),
        Key(name: "close-unused-days", levels: [.global], kind: .choice([0, 1, 3, 7, 30]), defaultValue: .int(7),
            on: "workspaces and tabs unused this long close; only time agweb runs counts (0: never)", off: ""),
        Key(name: "proxy", levels: [.profile], kind: .proxy, defaultValue: nil,
            on: "the profile's pages, fetch, WebSockets and downloads go through it; when it is down or refuses, loads fail, never go direct",
            off: "no proxy"),
    ]

    public static func key(_ name: String) throws -> Key {
        guard let key = keys.first(where: { $0.name == name }) else {
            throw Failure("no setting \(name); settings: \(keys.map(\.name).joined(separator: ", "))")
        }
        return key
    }

    /// A value typed after `config set <key>`; a proxy is parsed by its caller, which keeps its password apart.
    public static func parse(_ text: String, for key: Key) throws -> Value {
        switch key.kind {
        case .toggle:
            switch text.lowercased() {
            case "on", "true": return .bool(true)
            case "off", "false": return .bool(false)
            default: throw Failure("\(key.name) takes on or off, not \(text)")
            }
        case .choice(let allowed):
            guard let n = Int(text), allowed.contains(n) else {
                throw Failure("\(key.name) takes \(allowed.map(String.init).joined(separator: ", ")), not \(text)")
            }
            return .int(n)
        case .proxy:
            return .proxy(try ProxySpec.parse(text))
        }
    }

    /// The value that applies and where it comes from.
    public static func resolve(_ key: Key, workspace: [String: Value] = [:], profile: [String: Value] = [:],
                               global: [String: Value] = [:]) -> (value: Value?, level: Level) {
        if key.levels.contains(.workspace), let value = workspace[key.name] { return (value, .workspace) }
        if key.levels.contains(.profile), let value = profile[key.name] { return (value, .profile) }
        if key.levels.contains(.global), let value = global[key.name] { return (value, .global) }
        return (key.defaultValue, .default)
    }

    /// `config list`'s line: name, value, where it comes from, what it means.
    public static func line(_ key: Key, _ resolved: (value: Value?, level: Level), shown: String? = nil, meaning: String? = nil) -> String {
        func pad(_ text: String, _ width: Int) -> String { text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0) }
        let width = keys.map(\.name.count).max() ?? 0
        return pad(key.name, width + 2) + pad(shown ?? resolved.value?.description ?? "none", 7) + "  " + pad(resolved.level.rawValue, 9)
            + "  " + (meaning ?? key.meaning(resolved.value))
    }
}

/// <root>/settings.json: `{"global": {"adblock": false}, "profiles": {"work": {"autoplay": true, "proxy": {"kind":
/// "socks5", "host": …, "port": …, "username"?: …, "password"?: …}}}}`, 0600 for the proxies' passwords. Beside
/// profiles.json, which stays a list of names: a build that couldn't read it would rewrite it down to the profile being
/// opened and sweep every other profile's data.
public struct ConfigFile: Equatable, Sendable {
    public var global: [String: Config.Value] = [:]
    public var profiles: [String: [String: Config.Value]] = [:]
    /// Named with a proxy this build can't read: such a profile loads nothing rather than load direct.
    public var unreadableProxies: Set<String> = []

    public init(global: [String: Config.Value] = [:], profiles: [String: [String: Config.Value]] = [:]) {
        self.global = global
        self.profiles = profiles
    }

    /// Nil when the data isn't such an object: then no profile's proxy is known. A value of the wrong type is skipped,
    /// so its default applies; an unknown key is a later build's and is skipped too.
    public static func read(_ data: Data) -> ConfigFile? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["global"] ?? [String: Any]()) is [String: Any], (object["profiles"] ?? [String: Any]()) is [String: Any] else { return nil }
        var file = ConfigFile()
        file.global = values(object["global"] as? [String: Any] ?? [:], level: .global, profile: nil, into: &file)
        for (name, section) in object["profiles"] as? [String: Any] ?? [:] {
            guard let section = section as? [String: Any] else { file.unreadableProxies.insert(name); continue }
            file.profiles[name] = values(section, level: .profile, profile: name, into: &file)
        }
        return file
    }

    private static func values(_ section: [String: Any], level: Config.Level, profile: String?, into file: inout ConfigFile) -> [String: Config.Value] {
        var out: [String: Config.Value] = [:]
        for (name, raw) in section {
            guard let key = Config.keys.first(where: { $0.name == name }), key.levels.contains(level) else { continue }
            switch key.kind {
            case .toggle:
                if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { out[name] = .bool(number.boolValue) }
            case .choice(let allowed):
                if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), allowed.contains(number.intValue) {
                    out[name] = .int(number.intValue)
                }
            case .proxy:
                if JSONSerialization.isValidJSONObject(raw), let json = try? JSONSerialization.data(withJSONObject: raw),
                   let spec = try? JSONDecoder().decode(ProxySpec.self, from: json), (try? spec.validate()) != nil {
                    out[name] = .proxy(spec)
                } else if let profile {
                    file.unreadableProxies.insert(profile)
                }
            }
        }
        return out
    }

    /// The file with one value set (nil: removed) at the global level or a profile's, and everything else as it was,
    /// entries this build can't read included. Throws when the data can't be read: rewriting it would drop the rest.
    public static func setting(_ key: String, to value: Config.Value?, profile: String?, in data: Data?) throws -> Data {
        var object = try object(data)
        var profiles = object["profiles"] as? [String: Any] ?? [:]
        var section = (profile.map { profiles[$0] } ?? object["global"]) as? [String: Any] ?? [:]
        switch value {
        case .bool(let on)?: section[key] = on
        case .int(let n)?: section[key] = n
        case .proxy(let spec)?: section[key] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(spec))
        case nil: section[key] = nil
        }
        if let profile {
            profiles[profile] = section.isEmpty ? nil : section
            object["profiles"] = profiles
        } else {
            object["global"] = section
        }
        return try encode(object)
    }

    /// The file without a deleted profile's section.
    public static func removing(profile: String, in data: Data) throws -> Data {
        var object = try object(data)
        var profiles = object["profiles"] as? [String: Any] ?? [:]
        profiles[profile] = nil
        object["profiles"] = profiles
        return try encode(object)
    }

    private static func object(_ data: Data?) throws -> [String: Any] {
        guard let data else { return [:] }
        guard read(data) != nil, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure(unreadableFile) }
        return object
    }

    public static func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
    }

    public static let unreadableFile = "settings.json can't be read, so no named profile loads pages and every setting is at its default; fix it, or remove it to drop every global and profile setting"
}
