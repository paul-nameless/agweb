import AppKit
import Carbon
import WebKit

// WebKit throttles only tabs it sees as hidden (view hidden, out of the window, or the window occluded); tabs stacked
// under the displayed one all count as visible, so every covered page animated and painted at full rate. A tab is
// shown only while it is displayed, its agent's command runs on it, it is being recorded, a key or button is held in
// it, or for a while after the agent's last command on it (toggling around every command would refetch on each
// visibilitychange). The displayed tab counts only while some of the window can be seen (a second display counts):
// covered by another app's window, minimized or on another Space, nobody sees it, so it is hidden and WebKit
// throttles and later suspends it like any other.
// A workspace with `unload` off keeps its current tab shown, muted, for pages that work on their own (a game bot, a call).
extension Browser {
    static let awakeAfterCommand = Double(ProcessInfo.processInfo.environment["AGWEB_AWAKE_SECONDS"] ?? "") ?? 30

    func needsVisible(_ tab: Tab) -> Bool {
        if isDisplayed(tab), windowSeen || windowShot { return true }
        let workspace = tab.workspace
        guard workspace.currentID == tab.id else { return false }
        // A drag or a held Shift spans commands; a page seeing hidden mid-drag cancels it.
        let holding = tab.held.button != nil || !tab.held.modifiers.isEmpty
        return workspace.busy || workspace.recorder != nil || holding || tab.awakeUntil > Date()
    }

    /// `unload` off: the workspace's current tab keeps running unseen, for pages that work on their own.
    func keptRunning(_ tab: Tab) -> Bool { !tab.workspace.unloads && tab.workspace.currentID == tab.id }

    /// A tab using the fake camera or mic stays awake too, as a capturing page does in Safari: hidden, its frames would
    /// slow to about one a second and its process would be suspended.
    func updateVisibility() {
        for tab in model.workspaces.lazy.flatMap(\.tabs) {
            let needed = needsVisible(tab), capturing = tab.liveCaptures > 0
            let kept = keptRunning(tab)
            setHidden(tab, !needed && !capturing && !kept)
            // Hiding would have taken the keyboard from it (an agent's click into a field leaves it there), so the
            // person's keys never go to a page they can't see.
            if kept, !needed, !isDisplayed(tab), let responder = mainWindow.window.firstResponder as? NSView,
               responder.isDescendant(of: tab.webView) {
                mainWindow.window.makeFirstResponder(nil)
            }
            updateMute(tab)
        }
    }

    /// Before a command on `tab`: shown, so rAF, hover and rendering run again, and kept awake after the command. A
    /// page shown again refetches on visibilitychange (SWR, React Query), so the command waits for that first.
    func wake(_ tab: Tab) async {
        tab.workspace.actedOn = tab
        tab.workspace.working(on: tab)
        tab.markUsed()
        tab.keepSelectionWithoutKeyboard()
        guard mainWindow.isHidden(tab.webView) else { return }
        setHidden(tab, false)
        guard tab.pendingURL == nil, !tab.unloaded else { return }
        await tab.activityStateApplied()
        await tab.settle()
    }

    /// Runs `body` with the tab drawing even in a closed, minimized or hidden window, which stays as it is. A page gets no
    /// frames there, so whatever fades in stayed at opacity 0 in a screenshot or PDF. Finishing its animations by script wasn't
    /// enough: Vue's <Transition> and fades by requestAnimationFrame wait for a frame before there is one to finish. So
    /// the page runs for a second first, as if the window showed (it sees a visibilitychange each way); a longer
    /// animation is pictured partway, and one that ends by itself (a toast) isn't rushed. Not `settle` after it: a page that
    /// never finishes loading would hold each shot for up to 20 s. Nor during a drag: some pages cancel it on a visibilitychange.
    func whileDrawing<T>(_ tab: Tab, _ body: () async throws -> T) async throws -> T {
        let window = mainWindow.window
        guard !MainWindow.isRendering(window), tab.held.button == nil else { return try await body() }
        // WebKit keeps the window's answer until something makes it ask again (a Space switch does, and freezes the page
        // early). Called directly, as hiding the view for real would take the focus from its field.
        window.claimsVisible += 1
        tab.webView.viewDidUnhide()
        await tab.activityStateApplied()
        window.claimsVisible -= 1
        defer { tab.webView.viewDidHide() }
        try await Task.sleep(for: .seconds(1))
        return try await body()
    }

    private func setHidden(_ tab: Tab, _ hidden: Bool) {
        guard mainWindow.isHidden(tab.webView) != hidden else { return }
        let window = mainWindow.window
        if hidden {
            captureThumbnail(tab)
            if isDisplayed(tab), !windowSeen {
                coveredResponder = (window.firstResponder as? NSView).flatMap { $0.isDescendant(of: tab.webView) ? $0 : nil }
            }
        }
        mainWindow.setHidden(tab.webView, hidden)
        // Hiding dropped the person's focus in the page; it comes back as the tab shows again (uncovered, or woken for a
        // command, whose keys would otherwise hand focus back to the window and blur the page after each one), unless
        // they have since focused something else.
        if !hidden, isDisplayed(tab), let responder = coveredResponder, responder.isDescendant(of: tab.webView) {
            coveredResponder = nil
            if window.firstResponder == nil || window.firstResponder === window {
                window.makeFirstResponder(responder)
                releaseSecureInput()
            }
        }
        updateMute(tab)
    }

    /// As the person set it from the tab's menu; else an agent's tab is muted, shown in the window or not, unless its
    /// workspace has `background-audio` on: a page an agent opened shouldn't speak up on its own (a video starting
    /// after the agent's click played aloud while the person watched the dashboard). A muted tab plays without
    /// holding its process in the foreground, so it can still be suspended. The person's own workspaces have no agent's
    /// current tab and are heard; a tab they open in an agent's workspace follows it (its menu unmutes it).
    private func updateMute(_ tab: Tab) {
        let workspace = tab.workspace
        let persons = workspace.currentID == nil || workspace.name == Self.userWorkspace
        tab.setMuted(tab.personSound.map { !$0 } ?? (!persons && !workspace.backgroundAudio))
    }

    /// Shown in the window, whether or not anyone can see the window.
    private func isDisplayed(_ tab: Tab) -> Bool { model.displayedTabID == tab.id && !model.covered }

    /// AgentWindow reports key while agweb is in the background, so a password field focused there by an agent, a
    /// page or the person before they switched away turns on secure input as in the front window: every event tap on
    /// the Mac (keyboard tools, window switchers) then goes blind until the field loses focus. WebKit sends no notice
    /// of it, so it is turned off when agweb goes to the background, after each command and twice a second (a page's
    /// own focus). Only a window's first responder can hold it: WebKit resets it when a view resigns.
    func releaseSecureInput() {
        let enabled = NSSelectorFromString("_secureEventInputEnabledForTesting"), reset = NSSelectorFromString("_resetSecureInputState")
        guard !NSApp.isActive else { return }
        typealias Get = @convention(c) (AnyObject, Selector) -> Bool
        typealias Call = @convention(c) (AnyObject, Selector) -> Void
        // The login bar's password field and the security key bar's PIN field (AppKit's) may hold it the same way; only then does it lose focus, so a
        // password copied from another app can still be pasted.
        for window in NSApp.windows where IsSecureEventInputEnabled() {
            guard let field = (window.firstResponder as? NSTextView)?.delegate as? NSSecureTextField,
                  sequence(first: field as NSView, next: \.superview).contains(where: { [MainWindow.loginBar, MainWindow.keyBar].contains($0.identifier) }) else { continue }
            window.makeFirstResponder(nil)
        }
        for view in NSApp.windows.compactMap({ $0.firstResponder as? WKWebView }) where view.responds(to: enabled) && view.responds(to: reset) {
            guard unsafeBitCast(view.method(for: enabled), to: Get.self)(view, enabled) else { continue }
            unsafeBitCast(view.method(for: reset), to: Call.self)(view, reset)
        }
    }

    func keepAwakeAfterCommand(_ tab: Tab) {
        tab.awakeUntil = Date().addingTimeInterval(Self.awakeAfterCommand)
        Task {
            try? await Task.sleep(for: .seconds(Self.awakeAfterCommand + 0.1))
            self.updateVisibility()
        }
    }
}
