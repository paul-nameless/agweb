import AgwebCore
import WebKit

/// The `back-forward-cache` and `autoplay` settings (Config), both off by default to save memory, on each tab's own
/// preferences. A change reaches open tabs through private WKPreferences setters (new tabs get it in makeConfiguration);
/// WebKit fixes a media element's gesture rule when it is created, so autoplay changes from each page's next load.
/// - back-forward-cache: WebKit keeps the last two pages each tab left alive for Back, often a whole process of another
///   site; Unload doesn't end them. One tab through Wikipedia, GitHub, BBC, CNN and Hacker News held 445 MB with it,
///   49 MB without. Off, Back and Forward reload the page (0.9 s -> 4.3 s from CNN), losing its state.
/// - autoplay: pages may start video and sound by themselves. Off, as Safari's Never Auto-Play, they wait for a click
///   (the person's, or an agent's native one): CNN's four muted 1080p loops held 165 MB in the GPU process.
@MainActor enum PageSettings {
    /// For a new tab's configuration, a popup's included: WebKit writes the configuration's media types into the
    /// preferences it shares with the opener, so a stale copy would undo a live switch for both.
    static func configure(_ config: WKWebViewConfiguration, for workspace: Workspace) {
        config.mediaTypesRequiringUserActionForPlayback = workspace.autoplays ? [] : .all
        apply(to: config.preferences, backForwardCache: workspace.keepsBackForward, autoplay: workspace.autoplays)
    }

    /// Live on an open tab's preferences (the same object WebKit reads), so it takes effect without a reload; turned
    /// off, what WebKit already keeps for Back goes too.
    static func apply(_ tab: Tab) {
        let now = (backForwardCache: tab.workspace.keepsBackForward, autoplay: tab.workspace.autoplays)
        guard tab.pageSettings.map({ $0 != now }) ?? true else { return }
        // A tab not yet applied to may have been made with the cache on.
        let cacheWent = !now.backForwardCache && tab.pageSettings?.backForwardCache != false
        tab.pageSettings = now
        apply(to: tab.webView.configuration.preferences, backForwardCache: now.backForwardCache, autoplay: now.autoplay)
        let clear = NSSelectorFromString("_clearBackForwardCache")
        if cacheWent, tab.webView.responds(to: clear) { _ = tab.webView.perform(clear) }
    }

    private static func apply(to preferences: WKPreferences, backForwardCache: Bool, autoplay: Bool) {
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
}
