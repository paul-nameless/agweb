import AgwebCore
import AppKit
import LocalAuthentication
import SwiftUI

/// UserDefaults keys behind Settings (⌘,): the window's own look and passkeys. What agents may change too is in
/// settings.json (ConfigStore).
enum Settings {
    /// An instance on its own root (the selftest, a test build) keeps its own settings and window frame, so a test
    /// never changes or deletes the person's.
    static let store: UserDefaults = {
        let store = Agweb.isDefaultRoot ? .standard : UserDefaults(suiteName: Agweb.settingsSuite(root: Agweb.root))!
        store.register(defaults: [showUsage: true, passkeys: true, settingsZoom: 1.0, "sidebarBack": true, "sidebarForward": true,
                                  "sidebarReload": true, "sidebarNewTab": true])
        return store
    }()
    static let showUsage = "dashboardShowsUsage"
    /// 0 fits as many as the width allows.
    static let columns = "dashboardColumns"
    static let textSize = "textSize"
    static let passkeys = "agwebPasskeys"
    /// Named profiles whose passkey requests may use a security key (Passkeys.usesKey); only the person sets them.
    static let securityKeyProfiles = "agwebSecurityKeyProfiles"
    /// Every workspace's, fresh ones included.
    static let securityKeyAll = "agwebSecurityKeyAll"
    /// The Settings tab's text size, ⌘+ and ⌘− there.
    static let settingsZoom = "settingsZoom"
    // The sidebar's top row shows back, forward, reload and new tab unless switched off ("sidebarBack" and so on).

    /// A global setting (Config, in settings.json), as the window's controls change it.
    @MainActor static func binding<T>(_ name: String, _ read: @escaping (Config.Value?) -> T, _ write: @escaping (T) -> Config.Value) -> Binding<T> {
        Binding(get: { read(ConfigStore.shared.global(name)) }, set: { try? ConfigStore.shared.set(name, write($0), profile: nil) })
    }
    @MainActor static func toggle(_ name: String) -> Binding<Bool> { binding(name, { $0?.bool == true }, { .bool($0) }) }
    @MainActor static func choice(_ name: String) -> Binding<Int> { binding(name, { $0?.int ?? 0 }, { .int($0) }) }
}

/// The sidebar's and the dashboard's text; pages have their own zoom (⌘+, ⌘−).
enum TextSize: Int, CaseIterable {
    case small, medium, large

    var title: String { ["Small", "Medium", "Large"][rawValue] }
    var sidebarRows: SidebarRowSize { [.small, .medium, .large][rawValue] }
    /// For fonts set in points, which macOS doesn't scale: the dashboard, the palette, the sidebar's buttons and
    /// workspace names.
    var scale: CGFloat { [0.9, 1, 1.25][rawValue] }
}

/// Settings (⌘,) as a page in the window's content area, like the dashboard: sections on the left with a search,
/// each section's settings on the right as rows in cards. Native views; no web page.
struct SettingsPage: View {
    enum Section: String, CaseIterable, Identifiable {
        case general = "General", appearance = "Appearance", passkeys = "Passkeys"
        var id: String { rawValue }
        var symbol: String { ["gearshape", "paintbrush", "person.badge.key"][Self.allCases.firstIndex(of: self)!] }
    }

    struct Row: Identifiable {
        let id: String
        let symbol: String
        let title: String
        var detail: String? = nil
        let control: AnyView
    }

    struct Group: Identifiable {
        let id: String
        let symbol: String
        let title: String
        var rows: [Row]
    }

    let model: BrowserModel
    /// The model's, so `agweb://settings/<section>` can pick it.
    private var section: Section { Section.allCases.first { $0.rawValue.lowercased() == model.settingsSection } ?? .general }
    @State private var query = ""
    @State private var cli = ""
    @State private var skill: [String] = []
    @State private var adBlockStatus = ""
    @State private var deleting: PasskeyEntry?
    @State private var problem: String?
    @AppStorage(Settings.showUsage, store: Settings.store) private var showUsage = true
    @AppStorage(Settings.columns, store: Settings.store) private var columns = 0
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium
    @AppStorage(Settings.passkeys, store: Settings.store) private var passkeysOn = true
    @AppStorage(Settings.securityKeyAll, store: Settings.store) private var keyEverywhere = false
    @AppStorage(Settings.settingsZoom, store: Settings.store) private var zoom = 1.0
    @AppStorage("sidebarBack", store: Settings.store) private var showBack = true
    @AppStorage("sidebarForward", store: Settings.store) private var showForward = true
    @AppStorage("sidebarReload", store: Settings.store) private var showReload = true
    @AppStorage("sidebarNewTab", store: Settings.store) private var showNewTab = true
    @FocusState private var searching: Bool
    private let passkeys = Passkeys.shared

    /// Sizes follow ⌘+ and ⌘−; macOS's text styles don't scale.
    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size * zoom, weight: weight) }

    var body: some View {
        // Redraws when a global setting or a passkey changes, by an agent too.
        let _ = ConfigStore.shared.file
        let _ = passkeys.revision
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if query.isEmpty {
                        Label(section.rawValue, systemImage: section.symbol).font(font(22, .semibold)).labelStyle(PageTitle())
                        ForEach(groups(section)) { card($0) }
                    } else {
                        let found = Section.allCases.flatMap { section in
                            groups(section).compactMap { group -> Group? in
                                var group = group
                                group.rows = group.rows.filter { "\(section.rawValue) \(group.title) \($0.title) \($0.detail ?? "")".localizedCaseInsensitiveContains(query) }
                                return group.rows.isEmpty ? nil : Group(id: "\(section.rawValue)/\(group.id)", symbol: group.symbol,
                                                                        title: "\(section.rawValue) ▸ \(group.title)", rows: group.rows)
                            }
                        }
                        if found.isEmpty { Text("No setting matches “\(query)”.").foregroundStyle(.secondary) }
                        ForEach(found) { card($0) }
                    }
                }
                .padding(.horizontal, 32).padding(.vertical, 28)
                .frame(maxWidth: 760 * zoom, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .font(font(13))
        .controlSize(zoom >= 1.4 ? .large : zoom < 0.9 ? .small : .regular)
        .background(Color(nsColor: .windowBackgroundColor))
        // A section picked by its address shows, not a search left in the field.
        .onChange(of: model.settingsSection) { query = "" }
        // Off first: AppKit may have taken the focus without SwiftUI knowing, leaving `searching` true.
        .onChange(of: model.settingsFind) { searching = false; DispatchQueue.main.async { searching = true } }
        .onAppear {
            cli = CLIInstaller.status
            skill = SkillInstaller.agents.map { "\($0.name): \(SkillInstaller.status($0.folder))" }
            adBlockStatus = AdBlock.shared.summary
        }
        .onChange(of: ConfigStore.shared.global("adblock")) { adBlockStatus = AdBlock.shared.summary }
        .confirmationDialog("Delete the passkey for \(deleting?.passkey.label ?? "")?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let deleting { delete(deleting) }
                deleting = nil
            }
        } message: { Text("Agweb can no longer sign in with it. The site still lists it until you remove it in the account's settings there.") }
        .alert("Passkeys", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Settings").font(font(17, .semibold)).padding(.horizontal, 10).padding(.bottom, 8)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a setting", text: $query).textFieldStyle(.plain).focused($searching)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
            .padding(.bottom, 10)
            ForEach(Section.allCases) { item in
                let selected = item == section && query.isEmpty
                Button { model.settingsSection = item.rawValue.lowercased(); query = "" } label: {
                    Label(item.rawValue, systemImage: item.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .fontWeight(selected ? .semibold : .regular)
                        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.primary.opacity(0.08) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(16)
        .frame(width: 190 * zoom)
    }

    private func card(_ group: Group) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(group.title.uppercased(), systemImage: group.symbol)
                .font(font(11, .semibold)).tracking(0.6).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider().padding(.leading, 60) }
                    HStack(spacing: 14) {
                        Image(systemName: row.symbol).font(font(14)).foregroundStyle(.secondary)
                            .frame(width: 30 * zoom, height: 30 * zoom)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                            if let detail = row.detail { Text(detail).font(font(12)).foregroundStyle(.secondary).textSelection(.enabled) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        row.control
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.09)))
        }
    }

    // MARK: Sections

    private func groups(_ section: Section) -> [Group] {
        switch section {
        case .general: general
        case .appearance: appearance
        case .passkeys: passkeyGroups
        }
    }

    private func toggle(_ binding: Binding<Bool>) -> AnyView { AnyView(Toggle("", isOn: binding).toggleStyle(.switch).labelsHidden()) }

    private func picker(_ binding: Binding<Int>, _ choices: [(String, Int)]) -> AnyView {
        AnyView(Picker("", selection: binding) { ForEach(choices, id: \.1) { Text($0.0).tag($0.1) } }.labelsHidden().fixedSize())
    }

    private var general: [Group] {
        [Group(id: "cli", symbol: "terminal", title: "Command line", rows: [
            Row(id: "cli", symbol: "chevron.left.forwardslash.chevron.right", title: "Command line tool",
                detail: "\(cli). Links agweb into /usr/local/bin.",
                control: AnyView(Button("Install") { CLIInstaller.runWithAlert(); cli = CLIInstaller.status })),
            Row(id: "skill", symbol: "sparkles", title: "Agent skill", detail: skill.joined(separator: "\n"),
                control: AnyView(Button("Install") { skill = SkillInstaller.install() })),
         ]),
         Group(id: "workspaces", symbol: "square.stack", title: "Workspaces", rows: [
            Row(id: "close", symbol: "clock.arrow.circlepath", title: "Close unused workspaces and tabs after",
                detail: "Only time agweb is running counts. Your own workspaces and what an agent is working on stay.",
                control: picker(Settings.choice("close-unused-days"), [("1 day", 1), ("3 days", 3), ("7 days", 7), ("30 days", 30), ("Never", 0)])),
            Row(id: "unload", symbol: "moon.zzz", title: "Unload unused tabs after",
                detail: "Frees the tab's memory; it reloads when used, losing typed text and scroll position. Sooner when the Mac is short on memory. Never the tab shown, nor one playing sound you can hear.",
                control: picker(Settings.choice("unload-minutes"), [("10 minutes", 10), ("30 minutes", 30), ("2 hours", 120), ("Never", 0)])),
         ]),
         Group(id: "pages", symbol: "doc.richtext", title: "Pages", rows: [
            Row(id: "bfcache", symbol: "arrow.uturn.backward", title: "Back/Forward cache", detail: "Instant Back, but 100 MB or more per page.",
                control: toggle(Settings.toggle("back-forward-cache"))),
            Row(id: "autoplay", symbol: "play.rectangle", title: "Video autoplay", detail: "Off, video and sound wait for a click.",
                control: toggle(Settings.toggle("autoplay"))),
            Row(id: "images", symbol: "photo", title: "Images", detail: "Off, pages load without them.",
                control: toggle(Settings.toggle("images"))),
         ])]
    }

    private var appearance: [Group] {
        [Group(id: "text", symbol: "textformat.size", title: "Text", rows: [
            Row(id: "size", symbol: "textformat", title: "Text size", detail: "Sidebar and dashboard. ⌘+ and ⌘− zoom a page.",
                control: AnyView(SegmentedPicker(label: "Text size", selection: $textSize,
                                                 options: TextSize.allCases.map { ($0.title, $0) }).fixedSize())),
         ]),
         Group(id: "sidebar", symbol: "sidebar.left", title: "Sidebar", rows: [
            Row(id: "back", symbol: "chevron.left", title: "Back", control: toggle($showBack)),
            Row(id: "forward", symbol: "chevron.right", title: "Forward", control: toggle($showForward)),
            Row(id: "reload", symbol: "arrow.clockwise", title: "Reload", control: toggle($showReload)),
            Row(id: "newtab", symbol: "plus", title: "New tab", detail: "Hidden too when the sidebar is too narrow for it; ⌘T always opens one.",
                control: toggle($showNewTab)),
            Row(id: "usage", symbol: "cpu", title: "Show CPU and memory", detail: "At the sidebar's foot, and on each dashboard tile.",
                control: toggle($showUsage)),
         ]),
         Group(id: "dashboard", symbol: "square.grid.2x2", title: "Dashboard", rows: [
            Row(id: "columns", symbol: "rectangle.split.3x1", title: "Columns", detail: "How many tiles a row of the dashboard (⌘D) holds.",
                control: picker($columns, [("Automatic", 0)] + (1...6).map { ("\($0)", $0) })),
         ]),
         Group(id: "ads", symbol: "hand.raised", title: "Ads and trackers", rows: [
            Row(id: "adblock", symbol: "shield.lefthalf.filled", title: "Block ads and trackers",
                detail: "uBlock Origin's lists. Agents can turn it off for their own workspace.", control: toggle(Settings.toggle("adblock"))),
            Row(id: "lists", symbol: "list.bullet.rectangle", title: "Filter lists", detail: adBlockStatus,
                control: AnyView(Button("Update") {
                    let task = AdBlock.shared.update(force: true)
                    adBlockStatus = AdBlock.shared.summary
                    Task { await task.value; adBlockStatus = AdBlock.shared.summary }
                }.disabled(!AdBlock.shared.enabled))),
         ])]
    }

    /// One group per profile (and per fresh workspace holding in-memory passkeys). Anyone sees sites and users (as
    /// `agweb passkey list` does); deleting waits for the Mac owner's check.
    private var passkeyGroups: [Group] {
        let keys = passkeys.entries()
        let owners = Set(keys.map(\.group) + Profiles.names.map { "profile \($0)" }).sorted()
        var groups = [
            Group(id: "passkeys", symbol: "person.badge.key", title: "Passkeys", rows: [
                Row(id: "answer", symbol: "key", title: "Answer passkey requests with Agweb's passkeys",
                    detail: "Each profile's passkeys. Agents sign up and sign in with them with no prompt; they delete only what an agent made. "
                        + (passkeys.store is KeychainPasskeyStore ? "Kept in your login Keychain." : "This instance runs on its own folder and keeps them in a file there."),
                    control: toggle(Binding(get: { passkeysOn }, set: { passkeysOn = $0; passkeys.settingChanged() }))),
            ]),
            Group(id: "keys", symbol: "key.horizontal", title: "Security keys", rows: [
                Row(id: "everywhere", symbol: "cable.connector", title: "Use a security key plugged into this Mac",
                    detail: "For every workspace, or one profile below. You type the PIN and touch the key in the tab; agents never see the PIN. Log: \(KeyLog.file.path)",
                    control: AnyView(Toggle("", isOn: Binding(get: { keyEverywhere }, set: { keyEverywhere = $0; passkeys.keySettingChanged() }))
                        .toggleStyle(.switch).labelsHidden().disabled(!passkeysOn))),
            ]),
        ]
        if owners.isEmpty {
            groups.append(Group(id: "none", symbol: "person.2", title: "Profiles", rows: [
                Row(id: "none", symbol: "info.circle", title: "None yet", detail: "Profiles appear here once a workspace is opened with -p NAME.", control: AnyView(EmptyView())),
            ]))
        }
        for owner in owners {
            var rows: [Row] = []
            if owner.hasPrefix("profile ") {
                let profile = PasskeyOwner.profile(String(owner.dropFirst("profile ".count)))
                rows.append(Row(id: "key", symbol: "cable.connector", title: "Use a security key plugged into this Mac",
                                control: AnyView(Toggle("", isOn: Binding(get: { passkeys.usesKey(profile) }, set: { passkeys.setUsesKey($0, profile) }))
                                    .toggleStyle(.switch).labelsHidden().disabled(keyEverywhere || !passkeysOn))))
            }
            let entries = keys.filter { $0.group == owner }
            if entries.isEmpty { rows.append(Row(id: "empty", symbol: "person.badge.key", title: "No passkeys", control: AnyView(EmptyView()))) }
            let date = Date.FormatStyle(date: .abbreviated, time: .omitted)
            for entry in entries {
                let user = entry.passkey.userName.isEmpty ? entry.passkey.displayName : entry.passkey.userName
                rows.append(Row(id: entry.id, symbol: "person.badge.key", title: entry.passkey.rpID,
                                detail: [user, entry.passkey.byPerson == false ? "made by an agent" : "",
                                         entry.passkey.lastUsed.map { "used \($0.formatted(date))" } ?? "created \(entry.passkey.created.formatted(date))"]
                                    .filter { !$0.isEmpty }.joined(separator: " · "),
                                control: AnyView(Button { deleting = entry } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).help("Delete this passkey"))))
            }
            groups.append(Group(id: owner, symbol: "person.crop.circle", title: owner.prefix(1).uppercased() + owner.dropFirst(), rows: rows))
        }
        return groups
    }

    /// After the Mac owner's check (Touch ID or the login password).
    private func delete(_ entry: PasskeyEntry) {
        Task {
            guard (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "delete a passkey")) == true else { return }
            do { try entry.delete() } catch { problem = "\(error)" }
        }
    }
}

/// The page's title: its symbol in front, as the sections show it.
private struct PageTitle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) { configuration.icon.foregroundStyle(.secondary); configuration.title }
    }
}

/// AppKit's segmented control directly: SwiftUI's `.pickerStyle(.segmented)` calls
/// `accessibilitySetOverrideValue:forAttribute:` on each `NSAccessibilitySegment` during layout, which throws
/// `NSAccessibilityException` (`"AXIsElement" attribute unsupported`) and crashes the app on macOS 27.0.1 (26A434),
/// even with a non-empty picker label.
private struct SegmentedPicker<Value: Equatable>: NSViewRepresentable {
    let label: String
    @Binding var selection: Value
    let options: [(String, Value)]

    func makeCoordinator() -> Coordinator { Coordinator(options: options, selection: $selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: options.map(\.0), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        control.segmentStyle = .automatic
        apply(to: control, context: context)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.options = options
        context.coordinator.selection = $selection
        apply(to: control, context: context)
    }

    private func apply(to control: NSSegmentedControl, context: Context) {
        let size: NSControl.ControlSize = switch context.environment.controlSize {
        case .mini: .mini
        case .small: .small
        case .large: .large
        default: .regular
        }
        var needsLayout = false
        if control.controlSize != size {
            control.controlSize = size
            control.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
            needsLayout = true
        }
        if control.segmentCount != options.count {
            control.segmentCount = options.count
            needsLayout = true
        }
        for (i, option) in options.enumerated() where control.label(forSegment: i) != option.0 {
            control.setLabel(option.0, forSegment: i)
            needsLayout = true
        }
        if control.isEnabled != context.environment.isEnabled { control.isEnabled = context.environment.isEnabled }
        // Don't read control.accessibilityLabel() before setting it: querying an unset AXDescription on
        // NSSegmentedControl raises a swallowed NSAccessibilityException.
        if context.coordinator.label != label {
            control.setAccessibilityLabel(label)
            context.coordinator.label = label
        }
        let selected = options.firstIndex { $0.1 == selection } ?? -1
        if control.selectedSegment != selected { control.selectedSegment = selected }
        if needsLayout { control.invalidateIntrinsicContentSize() }
    }

    @MainActor final class Coordinator: NSObject {
        var options: [(String, Value)]
        var selection: Binding<Value>
        var label: String?
        init(options: [(String, Value)], selection: Binding<Value>) {
            self.options = options
            self.selection = selection
        }
        @objc func changed(_ sender: NSSegmentedControl) {
            let i = sender.selectedSegment
            if options.indices.contains(i) { selection.wrappedValue = options[i].1 }
        }
    }
}

/// Help ▸ Install Command Line Tool and Agent Skill: the skill is no use without the command.
@MainActor
final class InstallActions: NSObject {
    @objc func install(_ sender: Any?) { CLIInstaller.runWithAlert(withSkill: true) }
}
