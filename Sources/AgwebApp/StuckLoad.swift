import WebKit
import AgwebCore

/// A load that may never end: WebKit's own reports of what a page asks for feed Stillness, which says when to stop
/// waiting. From inside the page nothing names a tracker's `new Image().src`, a font or a module's import. The reports
/// cost the app about 0.1 ms a load.
extension Tab {
    /// Whether to stop waiting for the load under way: the page is there and still, by Stillness's rule. An event then
    /// names what is still to come, and the load goes on, no longer the command's to wait for.
    func goneStill() async -> Bool {
        guard let before = stillness, webView.isLoading, !replacing, Date().timeIntervalSince(before.lookedAt) >= 0.5 else { return false }
        stillness?.lookedAt = Date()
        let growth = try? await call(PageScripts.growth, timeout: 1)
        stillness?.looked(growth, at: Date())
        // Only then the question that lays the page out.
        guard let quiet = stillness, quiet.mayEnd(.page, at: Date()),
              let answer = try? await call(PageScripts.extent, ["frames": quiet.frames], timeout: 1),
              let extent = Stillness.Extent(rawValue: answer),
              // Again: the page may have moved, gone or finished meanwhile.
              let now = stillness, now.mayEnd(extent, at: Date()), webView.isLoading, !replacing else { return false }
        oldLoad = true
        events.append(now.note(extent))
        return true
    }

    /// A page has come, or (nil) has finished loading: a note nobody has read yet is out of date.
    func follow(_ load: Stillness?) {
        stillness = load
        events.removeAll { $0.hasPrefix(Stillness.notePrefix) }
    }

    /// Weak on WebKit's side.
    func reportLoads() {
        let selector = NSSelectorFromString("_setResourceLoadDelegate:")
        guard webView.responds(to: selector) else { return }
        typealias SetDelegate = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(webView.method(for: selector), to: SetDelegate.self)(webView, selector, self)
    }

    /// Looked up once: these run for each load of every page.
    private static let id = NSSelectorFromString("resourceLoadID"), address = NSSelectorFromString("originalURL"), type = NSSelectorFromString("resourceType")
    private typealias GetID = @convention(c) (AnyObject, Selector) -> UInt64
    private typealias GetURL = @convention(c) (AnyObject, Selector) -> NSURL?
    private typealias GetInt = @convention(c) (AnyObject, Selector) -> Int

    /// NSURLRequest: a URLRequest would be bridged for each load, and nothing reads it.
    @objc(webView:resourceLoad:didSendRequest:)
    func loadSent(_ webView: WKWebView, _ load: NSObject, _ request: NSURLRequest) {
        guard stillness != nil, load.responds(to: Self.id), load.responds(to: Self.address), load.responds(to: Self.type),
              let url = unsafeBitCast(load.method(for: Self.address), to: GetURL.self)(load, Self.address) else { return }
        // _WKResourceLoadInfoResourceType, as seen on macOS 27 with a page of each.
        let kind: Stillness.Kind
        switch unsafeBitCast(load.method(for: Self.type), to: GetInt.self)(load, Self.type) {
        // An event stream or worker, a beacon, a CSP report, a ping: WebKit's didFinish doesn't wait for them.
        case -1, 1, 2, 9: return
        case 3: kind = .frame
        case 5, 12: kind = .call
        // A web app manifest, an image, a font, a video.
        case 0, 4, 6, 7: kind = .leaf
        // 10 is a script, 11 a stylesheet.
        default: kind = .builder
        }
        stillness?.sent(unsafeBitCast(load.method(for: Self.id), to: GetID.self)(load, Self.id), url as URL, kind, at: Date())
    }

    @objc(webView:resourceLoad:didCompleteWithError:response:)
    func loadEnded(_ webView: WKWebView, _ load: NSObject, _ error: NSError?, _ response: URLResponse?) {
        guard stillness != nil, load.responds(to: Self.id) else { return }
        stillness?.ended(unsafeBitCast(load.method(for: Self.id), to: GetID.self)(load, Self.id), at: Date())
    }
}
