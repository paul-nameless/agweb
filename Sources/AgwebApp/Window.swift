import AgwebCore
import AppKit
import ScreenCaptureKit
import SwiftUI
import WebKit

/// One window for every agent: a sidebar of workspaces and their tabs, and a content area where all web views
/// sit stacked in the same frame, the displayed tab on top and the dashboard above them all. Which tabs are
/// shown to WebKit is Visibility.swift's business.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    let window: AgentWindow
    let model: BrowserModel
    let urlField = AddressField()
    let container = NSView()
    lazy var findBar = FindBar(webView: { [weak self] in self?.model.displayedTab?.webView }, close: { [weak self] in self?.closeFind() })
    var findOpen = false
    var findTabID: Int?
    /// The palette showing (Palette.swift), its view, its field, and who had the keyboard before it.
    var palette: Palette?
    var paletteHost: NSView?
    let paletteField = PaletteField()
    var paletteReturn: NSResponder?
    private var keyMonitor: Any?
    /// From the window's top edge, as the pages: no room kept for the see-through title bar.
    private lazy var dashboard: NSHostingView<DashboardView> = {
        let view = NSHostingView(rootView: DashboardView(model: model))
        view.safeAreaRegions = []
        return view
    }()
    /// Made when Settings first open.
    private var settings: NSHostingView<SettingsPage>?
    private let sidebarHost = NSHostingController(rootView: AnyView(EmptyView()))
    /// Tab views in `container`.
    private var hosts = 0
    private let placeholder = NSTextField(labelWithString: "No tabs yet.\nAgents: agweb -w <task> open <url>    You: ⌘T")

    init(model: BrowserModel) {
        self.model = model
        placeholder.alignment = .center
        placeholder.textColor = .secondaryLabelColor
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        container.clipsToBounds = true
        container.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        let split = NSSplitViewController()
        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebar.minimumThickness = 200
        sidebar.maximumThickness = 380
        let content = NSViewController()
        let area = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(container)
        NSLayoutConstraint.activate([
            // To the window's top edge: there is no toolbar, and the title bar's strip over the page is see-through.
            container.topAnchor.constraint(equalTo: area.topAnchor),
            container.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        ])
        content.view = area
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))

        window = AgentWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.contentViewController = split
        window.title = "Agweb"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        // Workspaces restore themselves; AppKit's own restore would also reopen a quit test instance's window.
        window.isRestorable = false
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        super.init()
        window.onSideButton = { [weak self] forward in forward ? self?.goForward(nil) : self?.goBack(nil) }
        window.onPersonInput = { [weak model] webView, event in
            guard let model, let tab = model.workspaces.lazy.flatMap(\.tabs).first(where: { $0.webView === webView }) else { return }
            tab.personInputAt = Date()
            tab.markUsed()
            // Passkeys: a click or a key in the page shown, not a ⌘ shortcut or a right click.
            if tab === model.displayedTab, event.type == .leftMouseDown || (event.type == .keyDown && !event.modifierFlags.contains(.command)) {
                tab.passkeyInputAt = Date()
            }
        }
        window.delegate = self
        sidebarHost.rootView = AnyView(SidebarView(model: model, chrome: SidebarChrome(
            model: model, field: urlField,
            back: { [weak self] in self?.goBack(nil) }, forward: { [weak self] in self?.goForward(nil) },
            reload: { [weak self] in self?.reloadPage(nil) })))
        // The sidebar reaches the window's top edge, so back, forward, reload and new tab sit beside the window's buttons.
        sidebarHost.safeAreaRegions = []
        // Its width is the person's (or the split view's), never what its text would like: the usage line changes.
        sidebarHost.sizingOptions = []
        installChrome()
        model.onPersonShow = { [weak self] in self?.focusPage() }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { [weak self] event in
            // On the main thread, as every local monitor is.
            nonisolated(unsafe) let seen = event
            return MainActor.assumeIsolated {
                guard let self else { return false }
                // The person's: past an agent holding the keyboard, as in sendEvent.
                return self.window.asPerson(seen) { self.paletteKey(seen) }
            } ? nil : event
        }
        // A little wider than its minimum to start with; the person's drag sets it after.
        split.splitView.setPosition(236, ofDividerAt: 0)
        // Nothing takes the keyboard when the window first shows; AppKit would pick a view of its own.
        window.initialFirstResponder = container
        // ⌘F's field over the page's top right corner, above the tabs, the dashboard and Settings.
        findBar.translatesAutoresizingMaskIntoConstraints = false
        findBar.isHidden = true
        area.addSubview(findBar)
        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            findBar.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            findBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
        ])
        // Over the page, so a panel of its own; it had the toolbar's before.
        findBar.wantsLayer = true
        findBar.layer?.cornerRadius = 8
        findBar.layer?.borderWidth = 1
        // Not `setFrameAutosaveName`: AppKit drops a frame saved on a
        // secondary display whose visible height has since changed by a point, and recenters on the main one.
        if let saved = Settings.store.string(forKey: Self.frameKey).map(NSRectFromString),
           saved.width >= 400, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(saved) }) {
            window.setFrame(saved, display: false)
        }
    }

    private static let frameKey = "agwebMainFrame"

    private func saveFrame() { Settings.store.set(NSStringFromRect(window.frame), forKey: Self.frameKey) }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    /// Back in the window with nothing holding the keyboard: the page takes it, so Space scrolls without a click first.
    /// A click that brings the window back lands after this, so a field it hits still gets the keyboard.
    func windowDidBecomeKey(_ notification: Notification) {
        if window.firstResponder === window { focusPage() }
    }

    /// The shown page takes the keyboard. Not a blank tab (its web view has no page process yet and would swallow ⌘L),
    /// nor under the dashboard or Settings, and only while the person is in agweb. Now, while the person's click or key
    /// is still being handled (AgentWindow lets that past an agent holding the keyboard), and again shortly if the
    /// sidebar's list took it back after its selection changed or the page had no process yet.
    func focusPage() {
        // Not under the palette: ⌃⇥'s list leaves nothing holding the keyboard on purpose.
        guard NSApp.isActive, palette == nil, !model.covered, let tab = model.displayedTab, !shownAddress.isEmpty else { return }
        // A page process first: a web view without one swallows ⌘ keys. A tab not loaded yet or unloaded gets one in a
        // moment (Unload.swift); one refused or crashed doesn't, and the list keeps the keyboard.
        if tab.processID != 0 { window.makeFirstResponder(tab.webView) }
        Task { @MainActor [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, NSApp.isActive, self.palette == nil, self.model.displayedTab === tab, !self.model.covered,
                      // Only while nothing else took the keyboard meanwhile: still the list (it takes it back after its
                      // selection changes) or nothing.
                      self.window.firstResponder is NSTableView || self.window.firstResponder === self.window else { return }
                if tab.processID != 0 { self.window.makeFirstResponder(tab.webView); return }
            }
        }
    }
    /// The person switched away (another app, About): a held ⌃⇥ is let go there, so nothing is picked.
    func windowDidResignKey(_ notification: Notification) { closePalette(restore: false) }
    func windowDidResize(_ notification: Notification) { saveFrame() }

    /// Closed (ordered out), minimized or hidden windows don't draw: a window shot gets nothing and recordings pause. A
    /// page's screenshot still works: takeSnapshot paints a hidden page itself, and `Browser.whileDrawing` runs it first.
    static func isRendering(_ window: NSWindow) -> Bool { ((window as? AgentWindow)?.isOnScreen ?? window.isVisible) && !window.isMiniaturized }
    /// Why pages aren't rendering and what to do: a window the person minimized or hid is theirs to bring back.
    static func notRendering(_ window: NSWindow) -> String {
        putAway(window) ? "the person minimized or hid the window, so pages are not rendering; ask them to bring it back, or run agweb show if they want it shown"
            : "the window is closed, so pages are not rendering; run: agweb show"
    }

    static func putAway(_ window: NSWindow) -> Bool { window.isMiniaturized || NSApp.isHidden }

    /// Puts a closed window back on screen behind everything else, so it appears in the window list without covering
    /// or activating anything. One the person minimized, or hid with the app, stays so: ordering it in brings it
    /// back. Unless `evenIfPutAway`, for an agent asking for their view (show, ask).
    func showQuietly(evenIfPutAway: Bool = false) {
        guard !window.isOnScreen, evenIfPutAway || !Self.putAway(window) else { return }
        window.orderBack(nil)
    }

    /// Each web view sits in an opaque host filling the content area, so a tab resized smaller doesn't show the
    /// tabs stacked under it.
    func add(_ webView: WKWebView) {
        let host = NSView(frame: container.bounds)
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        host.clipsToBounds = true
        webView.frame = host.bounds
        webView.autoresizingMask = [.width, .height]
        host.addSubview(webView)
        container.addSubview(host, positioned: .above, relativeTo: placeholder)
        hosts += 1
        // Hidden while any tab exists: a tab hidden in a covered window would otherwise show it as the window comes back.
        placeholder.isHidden = true
    }

    private static let askBar = NSUserInterfaceItemIdentifier("ask")

    /// `ask`'s bar, floating over the bottom of the tab so it hides little of the page.
    func showAsk(on webView: WKWebView, message: String, done: @escaping () -> Void) {
        guard let host = webView.superview else { return }
        hideAsk(on: webView)
        let bar = NSHostingView(rootView: AskBar(message: message, done: done))
        bar.identifier = Self.askBar
        let width = min(bar.fittingSize.width, host.bounds.width - 32)
        bar.frame = NSRect(x: (host.bounds.width - width) / 2, y: 16, width: width, height: bar.fittingSize.height)
        bar.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        host.addSubview(bar)
    }

    func hideAsk(on webView: WKWebView) {
        webView.superview?.subviews.filter { $0.identifier == Self.askBar }.forEach { $0.removeFromSuperview() }
    }

    static let loginBar = NSUserInterfaceItemIdentifier("login")

    /// A Basic or Digest login for a 401 page, floating at the top of the page; it never takes focus.
    func showLogin(on webView: WKWebView, site: String, realm: String, refused: String?, submit: @escaping (String, String) -> Void) {
        guard let host = webView.superview else { return }
        hideLogin(on: webView)
        let bar = NSHostingView(rootView: LoginBar(site: site, realm: realm, refused: refused, submit: submit))
        bar.identifier = Self.loginBar
        let width = min(bar.fittingSize.width, host.bounds.width - 32), height = bar.fittingSize.height
        bar.frame = NSRect(x: (host.bounds.width - width) / 2, y: host.bounds.height - topInset - height - 12, width: width, height: height)
        bar.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        host.addSubview(bar)
    }

    func hideLogin(on webView: WKWebView) {
        webView.superview?.subviews.filter { $0.identifier == Self.loginBar }.forEach { $0.removeFromSuperview() }
    }

    static let keyBar = NSUserInterfaceItemIdentifier("security-key")

    /// A security key ceremony's bar, floating at the top of the page: what to do with the key, its PIN, Cancel. It never
    /// takes focus by itself. Shown again at each step, since its size changes.
    func showKey(on webView: WKWebView, _ ceremony: KeyCeremony) {
        guard let host = webView.superview else { return }
        hideKey(on: webView)
        let bar = NSHostingView(rootView: KeyBar(ceremony: ceremony))
        bar.identifier = Self.keyBar
        let width = min(bar.fittingSize.width, host.bounds.width - 32), height = bar.fittingSize.height
        bar.frame = NSRect(x: (host.bounds.width - width) / 2, y: host.bounds.height - topInset - height - 12, width: width, height: height)
        bar.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        host.addSubview(bar)
    }

    func hideKey(on webView: WKWebView) {
        webView.superview?.subviews.filter { $0.identifier == Self.keyBar }.forEach { $0.removeFromSuperview() }
    }

    /// Over every tab; the tabs underneath are hidden while it shows.
    func showDashboard(_ open: Bool) {
        // Removed, not hidden: a hidden NSHostingView still takes clicks, passing the page mouse-downs but no
        // mouse-ups, which leaves WebKit holding the button until a restart.
        guard open else { return dashboard.removeFromSuperview() }
        dashboard.frame = container.bounds
        dashboard.autoresizingMask = [.width, .height]
        container.addSubview(dashboard, positioned: .above, relativeTo: nil)
    }

    @objc func toggleDashboard(_ sender: Any?) {
        closePalette(restore: false)
        model.dashboardOpen.toggle()
    }

    /// Over every tab, as the dashboard; removed, not hidden, for the same reason.
    func showSettings(_ open: Bool) {
        guard open else { settings?.removeFromSuperview(); return }
        let settings = settings ?? NSHostingView(rootView: SettingsPage(model: model))
        settings.safeAreaRegions = []
        self.settings = settings
        guard settings.superview == nil else { return }
        closePalette(restore: false)
        settings.frame = container.bounds
        settings.autoresizingMask = [.width, .height]
        container.addSubview(settings, positioned: .above, relativeTo: nil)
        window.makeFirstResponder(nil)
    }

    /// ⌘,: the Settings tab, opened or shown again as it was left (section, search). The person's own key, so the
    /// window comes forward as their click would bring it.
    @objc func openSettings(_ sender: Any?) {
        model.openSettings()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// The window as on screen, web pages and the sidebar's material included, at one pixel per point as page
    /// screenshots are. ScreenCaptureKit's own-process content needs no screen recording permission.
    func capture() async throws -> CGImage {
        let content = try await SCShareableContent.currentProcess
        guard let shown = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw Failure("the window isn't on screen")
        }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width)
        config.height = Int(window.frame.height)
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: shown), configuration: config)
    }

    /// The dashboard as PNG, drawn by AppKit, so it needs no screen recording permission.
    func dashboardPNG() -> Data? {
        guard let rep = dashboard.bitmapImageRepForCachingDisplay(in: dashboard.bounds) else { return nil }
        dashboard.cacheDisplay(in: dashboard.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// On the host: WebKit sees a hidden ancestor as a hidden page.
    func setHidden(_ webView: WKWebView, _ hidden: Bool) {
        if let host = webView.superview, host.isHidden != hidden { host.isHidden = hidden }
    }

    func isHidden(_ webView: WKWebView) -> Bool { webView.superview?.isHidden ?? false }

    func remove(_ webView: WKWebView) {
        if webView.superview != nil { hosts -= 1 }
        webView.superview?.removeFromSuperview()
        webView.removeFromSuperview()
        placeholder.isHidden = hosts > 0
    }

    func bringToTop(_ webView: WKWebView) {
        guard let host = webView.superview else { return }
        let responder = window.firstResponder
        // The dashboard stays above every tab.
        if dashboard.superview != nil {
            container.addSubview(host, positioned: .below, relativeTo: dashboard)
        } else if container.subviews.last !== host {
            container.addSubview(host, positioned: .above, relativeTo: nil)
        }
        if responder === webView { window.makeFirstResponder(webView) }
    }

    /// The band WebKit insets pages below: under a full-size content view, the title bar's, but only while the title
    /// bar isn't see-through (PageClientImplMac). Agweb's is, so pages start at the window's top edge: none.
    var topInset: CGFloat { Self.topInset(of: window, container) }

    static func topInset(of window: NSWindow, _ view: NSView) -> CGFloat {
        guard !window.titlebarAppearsTransparent else { return 0 }
        return max(0, view.convert(view.bounds, to: nil).maxY - window.contentLayoutRect.maxY)
    }

    /// A web view `size` points across and that tall below any inset band (topInset), pinned to the top left; nil fills the
    /// content area again. Larger than the window is clipped on screen, not in snapshots.
    /// `centered`: in the middle of the window's width (an emulated phone), else at the top left.
    func setSize(_ webView: WKWebView, _ size: CGSize?, centered: Bool = false) {
        guard let host = webView.superview else { return }
        guard let size else {
            webView.frame = host.bounds
            webView.autoresizingMask = [.width, .height]
            return
        }
        webView.autoresizingMask = centered ? [.minXMargin, .maxXMargin, .minYMargin] : [.maxXMargin, .minYMargin]
        let x = centered ? max(0, ((host.bounds.width - size.width) / 2).rounded()) : 0
        webView.frame = NSRect(x: x, y: host.bounds.height - topInset - size.height, width: size.width, height: size.height)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    // MARK: Menu and sidebar actions

    @objc func newTab(_ sender: Any?) { model.onNewTab?(nil) }

    /// Asks for a name and a profile, then opens the workspace with a blank tab and the palette asking for its address.
    @objc func newWorkspace(_ sender: Any?) {
        let taken = Set(model.workspaces.map(\.name))
        let name = NSTextField(string: (1...).lazy.map { "workspace-\($0)" }.first { !taken.contains($0) }!)
        let profile = NSPopUpButton()
        profile.addItem(withTitle: "Fresh profile")
        profile.addItems(withTitles: Profiles.names.sorted())
        let fields = NSStackView(views: [name, profile])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.frame = NSRect(x: 0, y: 0, width: 260, height: 56)
        name.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let alert = NSAlert()
        alert.messageText = "New Workspace"
        alert.informativeText = "A workspace's tabs share its profile: a named one keeps its logins."
        alert.accessoryView = fields
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let chosen = name.stringValue.trimmingCharacters(in: .whitespaces)
            let error = chosen.isEmpty ? "A workspace needs a name."
                : taken.contains(chosen) ? "\(chosen) is open already."
                : self.model.onNewWorkspace?(chosen, profile.indexOfSelectedItem == 0 ? nil : profile.titleOfSelectedItem)
            guard let error else { return }
            let failed = NSAlert()
            failed.messageText = "Can't create the workspace"
            failed.informativeText = error
            failed.beginSheetModal(for: self.window)
        }
    }

    /// ⌘W closes the window in front when it isn't this one (About), as in any Mac app; the Settings tab closes as any tab.
    @objc func closeTab(_ sender: Any?) {
        if let front = NSApp.keyWindow, front !== window { front.performClose(sender); return }
        closePalette(restore: false)
        if model.settingsTab, model.displayedTabID == BrowserModel.settingsID { model.uncover(); model.closeSettings() } else if let tab = model.displayedTab { model.onCloseTab?(tab) } else { window.orderOut(nil) }
        // The tab shown in its place, as after any switch of the person's.
        focusPage()
    }

    @objc func openLocation(_ sender: Any?) { openAddressPalette() }

    /// ⌘K opens or closes the tab list. Through the menu, so a page's own ⌘K (GitHub's, Slack's) comes first.
    @objc func switchTab(_ sender: Any?) {
        if palette?.stepKeys == true { closePalette(restore: true) } else { openTabSwitcher(held: nil, pickOnRelease: false) }
    }

    /// Every tab in sidebar order, across workspaces, wrapping at either end.
    @objc func showNextTab(_ sender: Any?) { stepTab(1) }
    @objc func showPreviousTab(_ sender: Any?) { stepTab(-1) }

    /// ⌘1…⌘8 show that tab in sidebar order, ⌘9 the last, as in Safari; the menu item's tag is the number.
    @objc func showTabNumber(_ sender: NSMenuItem) {
        let tabs = model.tabOrder
        guard let id = sender.tag == 9 ? tabs.last : tabs.dropFirst(sender.tag - 1).first else { return }
        // The person's switch: an address palette open for the tab before would load into a hidden one.
        closePalette(restore: false)
        model.personShows(id)
    }

    private func stepTab(_ step: Int) {
        let tabs = model.tabOrder
        guard !tabs.isEmpty else { return }
        closePalette(restore: false)
        let index = tabs.firstIndex { $0 == model.displayedTabID }.map { ($0 + step + tabs.count) % tabs.count } ?? 0
        model.personShows(tabs[index])
    }

    // The person's, from the sidebar, the menu or a side button: use, like a click in the page.
    @objc func goBack(_ sender: Any?) { model.displayedTab?.markUsed(); model.displayedTab?.webView.goBack() }
    @objc func goForward(_ sender: Any?) { model.displayedTab?.markUsed(); model.displayedTab?.webView.goForward() }
    @objc func reloadPage(_ sender: Any?) {
        guard let tab = model.displayedTab else { return }
        tab.markUsed()
        tab.resubmitAllowed = true
        if tab.webView.reload() == nil { tab.resubmitAllowed = false }
    }

    // Safari's steps. Clicks and screenshots already scale by pageZoom; a zoomed page has a narrower CSS viewport,
    // so this is for the person, per tab, and not saved.
    private static let zoomSteps: [CGFloat] = [0.5, 0.75, 0.85, 1, 1.15, 1.25, 1.5, 1.75, 2, 2.5, 3]
    @objc func zoomIn(_ sender: Any?) { zoom { zoom in Self.zoomSteps.first { $0 > zoom + 0.001 } } }
    @objc func zoomOut(_ sender: Any?) { zoom { zoom in Self.zoomSteps.last { $0 < zoom - 0.001 } } }
    @objc func actualSize(_ sender: Any?) { zoom { _ in 1 } }

    private func zoom(_ next: (CGFloat) -> CGFloat?) {
        // The dashboard zooms like a page: ⌘+ bigger tiles, one column fewer; ⌘− smaller, one more (1 to 6); ⌘0 as
        // many as fit.
        if model.dashboardOpen {
            var columns = Settings.store.integer(forKey: Settings.columns)
            // Automatic: the count the grid shows now (tiles at least 260 wide, 16 apart, 16 from the edges).
            let fitting = max(1, Int((container.bounds.width - 16) / 276))
            if columns == 0 { columns = fitting }
            switch next(1) {
            case let zoom? where zoom > 1: columns = max(1, min(6, columns - 1))
            // Up to 6, as Settings offers; Automatic already showing that many stays.
            case let zoom? where zoom < 1:
                if columns >= 6 && Settings.store.integer(forKey: Settings.columns) == 0 { return }
                columns = min(6, columns + 1)
            default: columns = 0
            }
            Settings.store.set(columns, forKey: Settings.columns)
            return
        }
        // The Settings tab zooms its own text, kept for next time.
        if model.settingsShown {
            let now = CGFloat(Settings.store.double(forKey: Settings.settingsZoom))
            if let zoom = next(now), (0.75...2).contains(zoom) { Settings.store.set(Double(zoom), forKey: Settings.settingsZoom) }
            return
        }
        guard let webView = model.displayedTab?.webView, let zoom = next(webView.pageZoom) else { return }
        webView.pageZoom = zoom
    }
}

struct SidebarView: View {
    let model: BrowserModel
    let chrome: SidebarChrome
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium

    var body: some View {
        // From the window's top edge: back, forward, reload and new tab beside its buttons, the address, the tabs, the usage.
        VStack(spacing: 0) {
            chrome
            if let label = Agweb.label {
                Label("Test: \(label)", systemImage: "flask").font(.caption.bold()).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 4)
                    .help("A separate instance keeping everything in \(Agweb.root.path)")
            }
            tabs
            // CPU and memory of every agweb process, always: the dashboard's total, which used to show only there.
            UsageTotal(model: model)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 6).padding(.vertical, 8)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var tabs: some View {
        // Nothing is selected while the dashboard shows, so clicking even the displayed tab goes back to it. A tap
        // gesture on the rows for that would stop List selecting them.
        List(selection: Binding(get: { model.dashboardOpen ? nil : model.displayedTabID },
                                set: { id in
                                    // A click picks another row (or one under the dashboard); an echo of an agent's switch
                                    // must not take the person's keyboard.
                                    if let id, id != model.displayedTabID || model.covered { model.personShows(id) }
                                })) {
            if model.settingsOnTop {
                Section { settingsRow }
            }
            ForEach(model.workspaces) { workspace in
                Section {
                    ForEach(model.rowIDs(workspace), id: \.self) { id in
                        if id == BrowserModel.settingsID {
                            settingsRow
                        } else if let tab = workspace.tabs.first(where: { $0.id == id }) {
                            TabRow(tab: tab, driven: workspace.currentID == nil || tab.id == workspace.currentID, agent: workspace.currentID != nil,
                                   working: workspace.workingTabID == tab.id) { model.onCloseTab?(tab) }
                                .tag(tab.id)
                                .contextMenu {
                                    Button("Close Tab") { model.onCloseTab?(tab) }
                                    SoundButton(tab: tab, model: model)
                                    Button("New Tab in \(workspace.name)") { model.onNewTab?(workspace) }
                                }
                        }
                    }
                } header: {
                    WorkspaceHeader(workspace: workspace, model: model)
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, textSize.sidebarRows)
        // Rows only as tall as their text: the sidebar's default left the selection tall and the list sparse.
        .environment(\.defaultMinListRowHeight, 18)
    }

    private var settingsRow: some View {
        SettingsTabRow { model.closeSettings() }
            .tag(BrowserModel.settingsID)
            .contextMenu { Button("Close Tab") { model.closeSettings() } }
    }
}

private struct WorkspaceHeader: View {
    let workspace: Workspace
    let model: BrowserModel
    /// Dark: brighter than the sidebar's own header grey, which was hard to read. Light: greyer than that, or the
    /// black tab names next to it looked the same.
    private static let color = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white.withAlphaComponent(0.72) : .black.withAlphaComponent(0.42)
    })
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium

    var body: some View {
        // Two points over the sidebar's own header size (11), following the Settings text size.
        HStack(spacing: 6) {
            // The dashboard's and Settings' workspace symbol, so a workspace doesn't read as one more tab; a Label sizes
            // it to the text, as Apple asks of symbols beside text.
            Label(workspace.name, systemImage: "square.stack").labelStyle(.titleAndIcon)
                .font(.system(size: 13 * textSize.scale, weight: .semibold)).foregroundStyle(Self.color)
            Spacer(minLength: 8)
            if let profile = workspace.profile {
                Label(profile, systemImage: "person.crop.circle").labelStyle(.titleAndIcon).foregroundStyle(.tertiary)
                    .font(.system(size: 12 * textSize.scale))
                    .help("Profile \(profile): logins shared by every workspace using it")
                    // In line with the tabs' mute icons, off the sidebar's edge.
                    .padding(.trailing, 14 * textSize.scale)
            }
        }
        .contextMenu {
            Button("New Tab") { model.onNewTab?(workspace) }
            Button("Close Workspace") { model.onCloseWorkspace?(workspace) }
        }
    }
}

/// The Settings tab's row: a tab like the others.
private struct SettingsTabRow: View {
    let close: () -> Void
    @State private var hovering = false
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium

    var body: some View {
        HStack(spacing: 6) {
            Text("Settings").lineLimit(1).foregroundStyle(.primary)
            Spacer(minLength: 0)
            ZStack { if hovering { CloseButton(scale: textSize.scale, action: close) } }.frame(width: 14 * textSize.scale)
        }
        .onHover { hovering = $0 }
    }
}

private struct TabRow: View {
    let tab: Tab
    let driven: Bool
    let agent: Bool
    /// An agent's command is running on this tab (or just ended).
    let working: Bool
    let close: () -> Void
    @State private var hovering = false
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium

    var body: some View {
        HStack(spacing: 6) {
            // Every tab in the normal color; the green dot shows an agent working, the tooltip which tab it drives.
            Text(tab.title.isEmpty ? (tab.url.isEmpty ? "New tab" : tab.url) : tab.title)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.primary)
                .help(driven && agent ? "The tab this workspace's agent drives" : "")
            Spacer(minLength: 0)
            ActivityDot(tab: tab, working: working)
            // One place on the right: the muted icon, or × while the pointer is over the row.
            ZStack {
                if hovering {
                    CloseButton(scale: textSize.scale, action: close)
                } else {
                    MutedIcon(tab: tab).font(.system(size: 10 * textSize.scale))
                }
            }
            .frame(width: 14 * textSize.scale)
        }
        .onHover { hovering = $0 }
    }
}

/// Mute Tab or Unmute Tab, in the tab's menu in the sidebar and the dashboard. Unmuted, it is heard even hidden.
struct SoundButton: View {
    let tab: Tab
    let model: BrowserModel

    var body: some View {
        Button(tab.isMuted ? "Unmute Tab" : "Mute Tab") { model.onSound?(tab, tab.isMuted) }
    }
}

/// A tab row's ×, shown while the pointer is over the row.
private struct CloseButton: View {
    /// The Settings text size.
    let scale: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "xmark").font(.system(size: 10 * scale)) }
            .buttonStyle(.borderless)
            .help("Close tab")
    }
}

/// Shown while the tab is muted: by the person from its menu, or as an agent's tab is by default.
struct MutedIcon: View {
    let tab: Tab

    var body: some View {
        if tab.isMuted {
            Image(systemName: "speaker.slash.fill").foregroundStyle(.secondary)
                .help(tab.personSound == false ? "Muted (the tab's menu unmutes it)"
                                               : "Muted, as an agent's tabs are (the tab's menu unmutes it)")
        }
    }
}

/// Orange while the agent waits for the person (`ask`), green while its command works on the tab; the sidebar and
/// the dashboard.
struct ActivityDot: View {
    let tab: Tab
    let working: Bool

    var body: some View {
        if let asking = tab.asking {
            Circle().fill(Color.orange).frame(width: 7, height: 7).help("The agent asks you: \(asking)")
        } else if working {
            Circle().fill(Color.green).frame(width: 7, height: 7).help("The agent is working on this tab")
        }
    }
}

private struct AskBar: View {
    let message: String
    let done: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
            Text(message).lineLimit(3).frame(maxWidth: 480, alignment: .leading)
            // No Return shortcut: it would take Enter from the login form under the bar.
            Button("Done", action: done)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
    }
}

private struct LoginBar: View {
    let site: String
    let realm: String
    let refused: String?
    let submit: (String, String) -> Void
    @State private var user: String
    @State private var password = ""

    init(site: String, realm: String, refused: String?, submit: @escaping (String, String) -> Void) {
        (self.site, self.realm, self.refused, self.submit) = (site, realm, refused, submit)
        _user = State(initialValue: refused ?? "")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.fill").foregroundStyle(refused == nil ? Color.secondary : Color.red)
            Text(refused.map { "\(site) refused \($0)" } ?? "\(site) asks for a login").lineLimit(1)
                .help(realm.isEmpty ? "" : "Realm: \(realm)")
            TextField("User", text: $user).frame(width: 120)
            SecureField("Password", text: $password).frame(width: 120).onSubmit(logIn)
            Button("Log In", action: logIn).disabled(user.isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
    }

    private func logIn() {
        if !user.isEmpty { submit(user, password) }
    }
}

private struct KeyBar: View {
    let ceremony: KeyCeremony
    @State private var pin = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "key.horizontal.fill").foregroundStyle(wrong ? Color.red : Color.secondary)
            Text(message).lineLimit(2).frame(maxWidth: 420, alignment: .leading)
                .help("Asked in workspace \(ceremony.workspace). Log: \(KeyLog.file.path)")
            if case .pin = ceremony.phase {
                SecureField("PIN", text: $pin).frame(width: 110).onSubmit(send)
                Button("Continue", action: send).disabled(pin.isEmpty)
            }
            Button("Cancel") { ceremony.cancel("the person cancelled") }
        }
        .textFieldStyle(.roundedBorder)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
    }

    private var wrong: Bool { if case .pin(_, true) = ceremony.phase { true } else { false } }

    private var message: String {
        let what = "\(ceremony.doing) \(ceremony.site)"
        switch ceremony.phase {
        case .insert: return "Plug in your security key to \(what)"
        case .touch: return "Touch your security key to \(what)"
        case .pin(let retries, let wrong):
            let left = retries.map { " \($0) \($0 == 1 ? "attempt" : "attempts") left." } ?? ""
            return (wrong ? "Wrong PIN.\(left) " : "") + "Enter your security key's PIN to \(what)"
        }
    }

    private func send() {
        guard !pin.isEmpty else { return }
        ceremony.submitPIN(pin)
        pin = ""
    }
}

/// WebKit ignores mouse moves in a window that is not key, so agents' hovers would never happen. While the app
/// is in the background the window reports key, which WebKit reads when key status changes; making it key for
/// real would take the keyboard from the person's app. Scoping this to each move does not work for that reason. It also
/// turns on secure input for a focused password field, which `Browser.releaseSecureInput` undoes.
final class AgentWindow: NSWindow {
    override var isKeyWindow: Bool { super.isKeyWindow || !NSApp.isActive }

    /// Above 0 while `Browser.whileDrawing` has WebKit read whether a tab can be seen: a put-away window then says it is.
    /// agweb's own checks ask `isOnScreen`: with `isVisible`, a second tab's shot meanwhile took the window for shown.
    var claimsVisible = 0
    override var isVisible: Bool { claimsVisible > 0 || super.isVisible }
    var isOnScreen: Bool { super.isVisible }

    /// While an agent's key or mouse press holds the keyboard (Browser.withKeyboard), another tab's page may not take
    /// it (WebKit asks for a page's focus() or a press into a field): WebKit would reset the agent's rich-editor caret
    /// mid-word. The person's own clicks and keys, and anything not a web view (the palette's and ⌘F's fields), always get it.
    var keyboardHolder: NSResponder?
    private var personEvents = 0

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let holder = keyboardHolder, responder !== holder, personEvents == 0, responder is WKWebView { return false }
        return super.makeFirstResponder(responder)
    }

    /// The person's mouse buttons 4 and 5 go back and forward, as in Safari; WebKit ignores them. Agents' clicks
    /// go to the web view directly and never pass here.
    var onSideButton: ((_ forward: Bool) -> Void)?
    /// The person's click or key in a tab, before WebKit gets it: a page's copy that follows goes to the person's
    /// clipboard (ClipboardRouting.swift), and a click or key in the page shown lets it use passkeys for a few seconds.
    /// Agents' clicks never pass here; their keys can, see NativeInput.isSent. The person's keys reach the window only
    /// while agweb is in front.
    var onPersonInput: ((WKWebView, NSEvent) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // From the frame view, whose coordinates are the window's: it has the title bar over the page, so a click
            // on the window's buttons is not one on the page.
            if let frame = contentView?.superview, let view = frame.hitTest(event.locationInWindow) { notePerson(view, event) }
        case .keyDown:
            if !NativeInput.isSent(event), NSApp.isActive, let view = firstResponder as? NSView { notePerson(view, event) }
        default: break
        }
        if [.otherMouseDown, .otherMouseUp].contains(event.type), [3, 4].contains(event.buttonNumber) {
            if event.type == .otherMouseDown { onSideButton?(event.buttonNumber == 4) }
            return
        }
        asPerson(event) { super.sendEvent(event) }
    }

    /// While the person's own event is handled (not an agent's), their page may take the keyboard from an agent holding it.
    func asPerson<T>(_ event: NSEvent, _ body: () -> T) -> T {
        // Once: isSent forgets an agent's key after 5 s, which could otherwise leave the count off by one for good.
        let person = NativeInput.isSent(event) ? 0 : 1
        personEvents += person
        defer { personEvents -= person }
        return body()
    }

    /// ⌘-keys reach the web view here, not through sendEvent. An agent's ⌘-key the page left alone comes back here
    /// from WebKit when agweb is in front; taken here, it never reaches the Edit menu, whose Copy and Paste would use
    /// the person's clipboard (and ⌘W would close a tab).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if NativeInput.isSent(event) { return true }
        if NSApp.isActive, let view = firstResponder as? NSView { notePerson(view, event) }
        return super.performKeyEquivalent(with: event)
    }

    private func notePerson(_ view: NSView, _ event: NSEvent) {
        var view: NSView? = view
        while let current = view, !(current is WKWebView) { view = current.superview }
        if let webView = view as? WKWebView, !NativeInput.stroking.contains(ObjectIdentifier(webView)) { onPersonInput?(webView, event) }
    }
}

