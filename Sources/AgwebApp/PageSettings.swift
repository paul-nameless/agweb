import AgwebCore
import WebKit

/// Two switches for every tab of the instance, in Settings ▸ General and `agweb settings`, both off by default to save
/// memory. A change reaches open tabs through private WKPreferences setters (new tabs get it in makeConfiguration); WebKit
/// fixes a media element's gesture rule when it is created, so autoplay changes from each page's next load.
/// - back-forward-cache: WebKit keeps the last two pages each tab left alive for Back, often a whole process of another
///   site; Unload doesn't end them. One tab through Wikipedia, GitHub, BBC, CNN and Hacker News held 445 MB with it,
///   49 MB without. Off, Back and Forward reload the page (0.9 s -> 4.3 s from CNN), losing its state.
/// - autoplay: pages may start video and sound by themselves. Off, as Safari's Never Auto-Play, they wait for a click
///   (the person's, or an agent's native one): CNN's four muted 1080p loops held 165 MB in the GPU process.
enum PageSettings {
    struct Item {
        let name: String
        let key: String
        let on: String
        let off: String
    }

    static let items = [
        Item(name: "back-forward-cache", key: Settings.backForwardCache,
             on: "back-forward-cache on: WebKit keeps the last pages each tab left in memory, so Back and Forward restore them instantly with their state",
             off: "back-forward-cache off: Back and Forward reload the page (its typed text and scroll position are lost); pages a tab left are not kept in memory"),
        Item(name: "autoplay", key: Settings.autoplay,
             on: "autoplay on: pages start video and sound by themselves",
             off: "autoplay off: pages' video and sound wait for a click (agweb click counts), as Safari's Never Auto-Play"),
    ]

    static func isOn(_ item: Item) -> Bool { Settings.store.bool(forKey: item.key) }
    static var backForwardCache: Bool { Settings.store.bool(forKey: Settings.backForwardCache) }
    static var autoplay: Bool { Settings.store.bool(forKey: Settings.autoplay) }

    /// For a new tab's configuration, a popup's included: WebKit writes the configuration's media types into the
    /// preferences it shares with the opener, so a stale copy would undo a live switch for both.
    static func configure(_ config: WKWebViewConfiguration, autoplay: Bool) {
        config.mediaTypesRequiringUserActionForPlayback = autoplay ? [] : .all
        apply(to: config.preferences, autoplay: autoplay)
    }

    /// Live on an open tab's preferences (the same object WebKit reads), so it takes effect without a reload.
    /// `autoplay`: the setting, or a workspace with a fake camera or mic (Workspace.autoplays).
    static func apply(to preferences: WKPreferences, autoplay: Bool) {
        typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
        func set(_ name: String, _ value: Bool) {
            let selector = NSSelectorFromString(name)
            guard preferences.responds(to: selector) else { return }
            unsafeBitCast(preferences.method(for: selector), to: SetBool.self)(preferences, selector, value)
        }
        set("_setUsesPageCache:", backForwardCache)
        set("_setRequiresUserGestureForVideoPlayback:", !autoplay)
        set("_setRequiresUserGestureForAudioPlayback:", !autoplay)
    }

    /// Turned off: what WebKit already keeps for Back goes too.
    static func clearBackForwardCache(_ webView: WKWebView) {
        let clear = NSSelectorFromString("_clearBackForwardCache")
        if webView.responds(to: clear) { _ = webView.perform(clear) }
    }
}

extension Browser {
    /// After Settings or `agweb settings` changed them: every open tab, at once.
    func applyPageSettings() {
        let now = (backForwardCache: PageSettings.backForwardCache, autoplay: PageSettings.autoplay)
        guard now != appliedPageSettings else { return }
        appliedPageSettings = now
        for tab in model.workspaces.flatMap(\.tabs) {
            PageSettings.apply(to: tab.webView.configuration.preferences, autoplay: tab.workspace.autoplays)
            if !now.backForwardCache { PageSettings.clearBackForwardCache(tab.webView) }
        }
    }

    /// `agweb settings [name on|off]`: the instance's, as in Settings ▸ General ▸ Pages.
    func settingsCommand(_ args: [String]) throws -> String {
        func line(_ item: PageSettings.Item) -> String { PageSettings.isOn(item) ? item.on : item.off }
        guard let name = args.first else { return PageSettings.items.map(line).joined(separator: "\n") }
        guard let item = PageSettings.items.first(where: { $0.name == name }) else {
            throw Failure("no setting '\(name)'; there are \(PageSettings.items.map(\.name).joined(separator: " and "))")
        }
        guard args.count <= 2 else { throw Failure("use: agweb settings \(name) on|off") }
        switch args.dropFirst().first {
        case nil: break
        case "on", "off":
            Settings.store.set(args[1] == "on", forKey: item.key)
            applyPageSettings()
        case let other?: throw Failure("\(name) takes on or off, not \(other)")
        }
        return line(item)
    }
}
