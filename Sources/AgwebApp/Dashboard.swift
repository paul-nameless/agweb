import AgwebCore
import AppKit
import SwiftUI
import WebKit

// Every tab at once, in the window's content area: thumbnails, not live views. Live ones would all have to be
// visible (see Visibility.swift) and shrinking them would relayout the pages. A thumbnail is a small snapshot
// (Thumbnails.swift), which works on hidden tabs, taken as an agent's command ends; nothing is polled. While the window
// can be seen, even on a second display, the CPU and memory figures and the "ago" labels advance every 5 s; covered,
// minimized, on another Space or with the screens asleep, the dashboard does nothing.
extension Browser {
    func dashboardChanged(_ open: Bool) {
        dashboardNap?.cancel()
        dashboardRetake?.cancel()
        dashboardObserver.map(NotificationCenter.default.removeObserver)
        dashboardObserver = nil
        // Before the dashboard hides the displayed tab, which then gets its own picture as it goes hidden; one an agent
        // keeps awake or running, or one capturing, stays shown, so it is taken here.
        if open, windowSeen {
            let hiding = model.displayedTab.flatMap { needsVisible($0) || keptRunning($0) || $0.liveCaptures > 0 ? nil : $0.id }
            captureAwake(but: hiding)
        }
        mainWindow.showDashboard(open)
        // Out of the window under the dashboard, so typing can't reach its search field.
        mainWindow.showSettings(model.settingsShown)
        updateVisibility()
        scheduleSave()
        guard open else { return }
        dashboardObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                                   object: mainWindow.window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.dashboardOpen, self.windowSeen else { return }
                // Tabs that changed while nobody could see them; again a moment later for one WebKit wakes only now.
                self.captureAwake(but: nil)
                self.dashboardNap?.cancel()
                self.dashboardRetake?.cancel()
                self.dashboardRetake = Task {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled, self.model.dashboardOpen, self.windowSeen { self.captureAwake(but: nil) }
                }
            }
        }
    }

    /// The sidebar's CPU and memory total, and the dashboard's figures and "ago" labels: every 5 s while the window
    /// can be seen, nothing sampled otherwise. Started at launch.
    func startUsage() {
        dashboardTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                if self.windowSeen {
                    self.model.dashboardNow = Date()
                    // Settings ▸ Appearance ▸ Sidebar ▸ Show CPU and memory: off, nothing is measured.
                    if Settings.store.bool(forKey: Settings.showUsage) {
                        self.model.processes = self.usageSampler.sample()
                    } else if !self.model.processes.isEmpty {
                        self.model.processes = [:]
                    }
                }
                // A first sample (after a wait) has no CPU: the next comes half a second later.
                let noCPU = self.model.processes.values.contains { $0.usage.cpu == nil }
                let nap = Task { _ = try? await Task.sleep(for: .seconds(self.windowSeen && noCPU ? 0.5 : 5)) }
                self.dashboardNap = nap
                await nap.value
            }
        }
    }

    /// Some of the window is on a screen that is on: a second display counts, a covered window or another Space doesn't.
    var windowSeen: Bool { mainWindow.window.occlusionState.contains(.visible) }

    /// What a dashboard tile says the agent did last; never the text it typed, filled or evaluated.
    static func summary(_ request: Request) -> String {
        let shown = CommandLog.textCommands.contains(request.command)
            ? request.command + (request.command == "fill" || request.command == "select" ? request.args.first.map { " \($0)" } ?? "" : "")
            : ([request.command] + request.args.prefix(1)).joined(separator: " ")
        return String(shown.prefix(48))
    }
}

struct DashboardView: View {
    let model: BrowserModel
    /// The order while the pointer is over the grid, so a tile doesn't move away just as it is clicked.
    @State private var frozen: [Int]?
    @AppStorage(Settings.showUsage, store: Settings.store) private var showUsage = true
    @AppStorage(Settings.columns, store: Settings.store) private var columns = 0
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium

    var body: some View {
        // Newest first, by when the tab was made (ids only grow); what agents do in a tab never moves it.
        let newest = model.workspaces.flatMap(\.tabs).sorted { $0.id > $1.id }
        let place = Dictionary(uniqueKeysWithValues: (frozen ?? newest.map(\.id)).enumerated().map { ($1, $0) })
        // New tabs go last while frozen.
        let tabs = newest.sorted { (place[$0.id] ?? .max) < (place[$1.id] ?? .max) }
        let usage = showUsage ? model.processes : [:]
        let sharing = Dictionary(grouping: tabs.map(\.processID), by: { $0 }).mapValues(\.count)
        ScrollView {
            if tabs.isEmpty {
                Text("No tabs yet").foregroundStyle(.secondary).padding(40)
            }
            LazyVGrid(columns: grid, spacing: 18) {
                ForEach(tabs) { tab in
                    let pid = tab.processID
                    TabTile(tab: tab, displayed: model.displayedTabID == tab.id, usage: usage[pid]?.usage, now: model.dashboardNow, shared: (sharing[pid] ?? 0) > 1,
                            scale: textSize.scale) {
                        model.onCloseTab?(tab)
                    }
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("Close Tab") { model.onCloseTab?(tab) }
                            SoundButton(tab: tab, model: model)
                        }
                        .onTapGesture { model.personShows(tab.id) }
                }
            }
            .padding(16)
            .animation(.default, value: tabs.map(\.id))
        }
        .onHover { inside in frozen = inside ? tabs.map(\.id) : nil }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var grid: [GridItem] {
        columns > 0 ? Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: columns)
            : [GridItem(.adaptive(minimum: 260, maximum: 520), spacing: 16, alignment: .top)]
    }
}

/// The sidebar's foot: every process counted once; the tooltip has the tab count and the split by kind. Shrinks to
/// fit the sidebar, never widens it.
struct UsageTotal: View {
    let model: BrowserModel
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium
    @AppStorage(Settings.showUsage, store: Settings.store) private var showUsage = true

    var body: some View {
        let tabs = model.workspaces.reduce(0) { $0 + $1.tabs.count }
        if showUsage, !model.processes.isEmpty {
            total(model.processes, tabs: tabs)
        }
    }

    private func total(_ usage: [pid_t: (name: String, usage: Usage)], tabs: Int) -> some View {
        func sum(_ list: some Sequence<(name: String, usage: Usage)>) -> Usage {
            // The processes with a CPU figure (a new one gets its first after a sample); none when none has one.
            let figures = list.compactMap(\.usage.cpu)
            return Usage(cpu: figures.isEmpty ? nil : figures.reduce(0, +), memory: list.reduce(0) { $0 + $1.usage.memory })
        }
        let kinds: [(String, (String) -> Bool)] = [("Pages", { $0.contains("WebContent") }), ("GPU", { $0.contains("GPU") }),
                                                   ("Network", { $0.contains("Networking") }), ("App and other", { _ in true })]
        var left = Array(usage.values)
        let parts = kinds.map { kind, matches in
            let mine = left.filter { matches($0.name) }
            left.removeAll { matches($0.name) }
            return "\(kind): \(sum(mine).label)"
        }
        return UsageText(usage: sum(usage.values))
            // A little brighter than secondary, as the workspace names are in dark mode.
            .font(.system(size: 12 * textSize.scale)).foregroundStyle(Color.primary.opacity(0.72))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 10)
            .help((["\(tabs) \(tabs == 1 ? "tab" : "tabs"), \(usage.count) processes"] + parts).joined(separator: "\n"))
    }
}

/// CPU and memory as symbols and figures, no words: the sidebar's total and each dashboard tile.
struct UsageText: View {
    let usage: Usage

    var body: some View {
        HStack(spacing: 4) {
            if let cpu = usage.cpu {
                Image(systemName: "cpu")
                Text(String(format: "%.1f%%", cpu))
                    .padding(.trailing, 4)
            }
            Image(systemName: "memorychip")
            Text(ByteCountFormatter.string(fromByteCount: Int64(usage.memory), countStyle: .memory))
        }
        .monospacedDigit()
    }
}

private struct TabTile: View {
    let tab: Tab
    let displayed: Bool
    let usage: Usage?
    let now: Date
    let shared: Bool
    /// The Settings text size; macOS text styles have fixed sizes, so these are the styles' sizes scaled.
    let scale: CGFloat
    let close: () -> Void
    @State private var hovering = false
    /// A quarter black in dark mode, nothing in light, resolved like the tile's own background: SwiftUI's colorScheme
    /// read light in the person's window while its colors were dark.
    private static let dim = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.black.withAlphaComponent(0.25) : .clear
    })

    var body: some View {
        let workspace = tab.workspace
        let driven = workspace.currentID == tab.id
        VStack(alignment: .leading, spacing: 6) {
            Color(nsColor: .textBackgroundColor)
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay(alignment: .top) {
                    if let image = tab.thumbnail {
                        // A white page glares on the dark dashboard: dimmed there, full brightness while pointed at.
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                            .overlay(Self.dim.opacity(hovering ? 0 : 1).allowsHitTesting(false))
                            .animation(.easeOut(duration: 0.15), value: hovering)
                    } else {
                        Image(systemName: "globe").font(.system(size: 26 * scale)).foregroundStyle(.tertiary).frame(maxHeight: .infinity)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(displayed ? Color.accentColor : Color(nsColor: .separatorColor),
                                                                        lineWidth: displayed ? 2 : 1))
                .overlay(alignment: .bottom) {
                    if let asking = tab.asking {
                        Label { Text(asking).lineLimit(2) } icon: { Circle().fill(Color.orange).frame(width: 7, height: 7) }
                            .font(.system(size: 11 * scale))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule()).padding(8)
                    }
                }
                .overlay(alignment: .topLeading) {
                    // One mark for the person: the tab holds no page and loads it when opened (unloaded, or reopened at
                    // launch and not shown since; Model.loadIfPending). Not by Tab.state: a blank new tab and one that kept
                    // crashing are "not loaded" too, and opening them loads nothing. Hidden and suspended tabs come back at
                    // once, so they get none; `agweb list` keeps every state for agents.
                    if tab.unloaded || tab.pendingURL != nil {
                        Image(systemName: "moon.zzz").font(.system(size: 13 * scale)).foregroundStyle(.secondary)
                            .frame(width: 28 * scale, height: 28 * scale).background(.regularMaterial, in: Circle()).padding(6)
                            .help("Not loaded, to save memory: loads when opened")
                            .accessibilityLabel("Not loaded")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 13 * scale, weight: .semibold)).frame(width: 28 * scale, height: 28 * scale)
                            .background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Close tab")
                    .padding(6)
                }
            HStack(spacing: 6) {
                // The agent's tab in the normal color, its other tabs dimmed (the sidebar dims none).
                Text(tab.title.isEmpty ? (tab.url.isEmpty ? "New tab" : tab.url) : tab.title).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(driven || workspace.currentID == nil ? .primary : .secondary)
                Spacer(minLength: 0)
                MutedIcon(tab: tab).font(.system(size: 10 * scale))
                // Both truncate on a narrow tile, so neither the title nor the workspace is squeezed to "…" alone.
                HStack(spacing: 6) {
                    Label(workspace.name, systemImage: "square.stack").lineLimit(1)
                    if let profile = workspace.profile { Label(profile, systemImage: "person.crop.circle").lineLimit(1) }
                }
                .font(.system(size: 10 * scale)).foregroundStyle(.secondary)
                ActivityDot(tab: tab, working: workspace.workingTabID == tab.id)
            }
            .font(.system(size: 13 * scale))
            if let usage {
                HStack(spacing: 4) {
                    UsageText(usage: usage)
                    if shared { Text("· shared") }
                }
                .font(.system(size: 10 * scale)).foregroundStyle(.secondary)
                    .help(shared ? "This page shares its process with another tab, so both show the same numbers" : "This page's process")
            }
            if driven, let last = workspace.lastCommand, let at = workspace.lastCommandAt {
                // Advanced with the dashboard's 5 s figures: TimelineViews here measured 2-9x the cost, depending on settings.
                Text("\(last) · \(Self.ago(at, max(now, at)))").font(.system(size: 10 * scale)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .onHover { hovering = $0 }
    }

    private static func ago(_ date: Date, _ now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        return seconds < 60 ? "\(seconds) s ago" : seconds < 3600 ? "\(seconds / 60) min ago" : "\(seconds / 3600) h ago"
    }
}
