import AgwebCore

extension Browser {
    /// After a setting changed (`config set`, the Settings tab): open tabs follow at once.
    func configChanged() {
        AdBlock.shared.settingChanged()
        for tab in model.workspaces.flatMap(\.tabs) { PageSettings.apply(tab) }
        updateVisibility()
        scheduleSave()
    }

    /// `agweb config [list] | get <key> | set <key> <value> | unset <key>`: this workspace's settings by default,
    /// `-p NAME`'s profile's, or with `--global` everyone's.
    func configCommand(_ request: Request) async throws -> String {
        let args = request.args, options = request.options
        let global = options["global"] != nil, profile = options["profile"]
        if global, profile != nil { throw Failure("use -p NAME or --global, not both") }
        let workspace = model.workspaces.first { $0.name == request.workspace }
        let store = ConfigStore.shared
        /// From the workspace down (its profile, global, default), from a profile down, or from the global level.
        func shown(_ key: Config.Key) -> (value: Config.Value?, level: Config.Level) {
            if global { return store.resolve(key) }
            if let profile { return store.resolve(key, profile: profile) }
            return store.resolve(key, workspace: workspace)
        }
        func use(_ text: String) -> Failure { Failure("use: agweb config \(text)") }
        /// A proxy that can't be read shows so: its profile loads nothing.
        func line(_ key: Config.Key) -> String {
            if key.kind == .proxy, let name = profile ?? workspace?.profile, Profiles.savedRoute(name) == .unreadable {
                return Config.line(key, (nil, .profile), shown: "unreadable", meaning: "can't be read, so the profile loads nothing")
            }
            return Config.line(key, shown(key))
        }

        let verb = args.first ?? "list"
        switch verb {
        case "list":
            guard args.count <= 1 else { throw use("[list], or for one setting: agweb config get <key>") }
            return Config.keys.map(line).joined(separator: "\n")
        case "get":
            guard args.count == 2 else { throw use("get <key>") }
            return line(try Config.key(args[1]))
        case "set", "unset":
            let unset = verb == "unset"
            guard args.count == (unset ? 2 : 3) else { throw use(unset ? "unset <key> [-p NAME | --global]" : "set <key> <value> [-p NAME | --global]") }
            let key = try Config.key(args[1])
            let level: Config.Level = global ? .global : profile != nil ? .profile : .workspace
            guard key.levels.contains(level) else {
                let ways: [Config.Level: String] = [.workspace: "per workspace (-w NAME)", .profile: "per profile (-p NAME)", .global: "globally (--global)"]
                throw Failure("\(key.name) is set \(key.levels.compactMap { ways[$0] }.joined(separator: ", ")) only")
            }
            var value: Config.Value?
            if !unset {
                if case .proxy = key.kind {
                    var spec = try ProxySpec.parse(args[2])
                    // The CLI sends the password apart, as an option: arguments go into the command log.
                    guard spec.password == nil else { throw Failure("send the proxy's password through the agweb CLI, which keeps it out of the command's arguments") }
                    spec.password = options["proxy-password"]
                    try spec.validate()
                    value = .proxy(spec)
                } else {
                    value = try Config.parse(args[2], for: key)
                }
            }
            switch level {
            case .workspace:
                guard let workspace else {
                    throw Failure("no workspace '\(request.workspace)'; start it with agweb -w \(request.workspace) open, or set it for a profile (-p NAME) or everyone (--global)")
                }
                if key.name == "ignore-https-errors", value?.bool == true, workspace.profile != nil {
                    throw Failure("ignore-https-errors is for a fresh workspace (no -p): a named profile's connections are shared by all its workspaces")
                }
                workspace.config[key.name] = value
                configChanged()
                return "workspace \(workspace.name): " + Config.line(key, store.resolve(key, workspace: workspace))
            case .profile:
                let profile = profile ?? ""
                try Self.checkProfileName(profile)
                // Only a proxy may come before the profile's first open; anything else would register a typo.
                if unset || key.name != "proxy", !Profiles.names.contains(profile), Profiles.savedRoute(profile) == .direct {
                    throw Failure("no profile \(profile); see agweb profile list")
                }
                let old = try Profiles.setConfig(profile, key.name, value)
                var reply = "profile \(profile): " + Config.line(key, store.resolve(key, profile: profile))
                if let old {
                    reply += "\nIt was opened in this run, so this applies when agweb next starts; until then its workspaces keep \(old) "
                        + "and new workspaces on it are refused. Quitting agweb interrupts every agent's workspaces, so leave that to the person"
                }
                return reply + overridden(key, below: level, workspace)
            case .global, .default:
                try store.set(key.name, value, profile: nil)
                return "global: " + Config.line(key, store.resolve(key)) + overridden(key, below: level, workspace)
            }
        default:
            throw Failure("config takes list, get, set or unset, not \(verb)")
        }
    }

    /// The caller's own workspace when a narrower level of its keeps another value.
    private func overridden(_ key: Config.Key, below level: Config.Level, _ workspace: Workspace?) -> String {
        guard let workspace else { return "" }
        let mine = ConfigStore.shared.resolve(key, workspace: workspace)
        let narrower: [Config.Level] = level == .global ? [.workspace, .profile] : [.workspace]
        guard narrower.contains(mine.level) else { return "" }
        return "\nworkspace \(workspace.name) keeps its \(mine.level.rawValue)'s: " + Config.line(key, mine)
    }
}
