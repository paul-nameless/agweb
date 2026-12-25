import Foundation

/// Whether a page still loading can be taken as there. WebKit's didFinish waits for nearly all a page asks for, so one
/// image or tracker that never answers held a goto for its whole 30 s and failed it, with the page there to read.
/// Everything here errs towards waiting: a page answered for too early is read half built.
public struct Stillness: Sendable {
    public enum Kind: Sendable {
        /// May build the page: a script, a stylesheet, and what isn't known. So may a frame.
        case builder, frame
        /// A fetch or XHR: may fill the page, but doesn't hold its load.
        case call
        /// An image, a font, a video.
        case leaf
    }
    /// What PageScripts.extent finds.
    public enum Extent: String, Sendable { case none, little, part, page }

    private struct Load { let url: URL, kind: Kind, start: Date }
    /// What the page asked for and hasn't got. Also what it gave up since (an aborted fetch, an image's old address):
    /// WebKit doesn't say, so a wait may be the long one for no reason, and a note may name one of these.
    private var pending: [UInt64: Load] = [:]
    /// When the page last changed: it came, grew, or something that may build it was asked for or came.
    private var changed: Date { didSet { since = changed } }
    /// Since when nothing at all has happened that counts: an image asked for back then coming in does too.
    private var since: Date
    private var growth: String?
    /// When the page was last asked; its first half second is left to it.
    public var lookedAt: Date

    /// A page that has just come.
    public init(at now: Date) { (changed, since, lookedAt) = (now, now, now) }

    /// Beside what may still build the page, 10 s: an app's bundle can take 8 s under the menu its server sent. Beside
    /// images, fonts and video, 3 s.
    static let (short, long) = (3.0, 10.0)

    public mutating func sent(_ id: UInt64, _ url: URL, _ kind: Kind, at now: Date) {
        pending[id] = Load(url: url, kind: kind, start: now)
        if kind == .builder || kind == .frame { changed = now }
    }

    /// Asked for as the page last changed, a second at most after it. Later ones are the page's own polling and pings,
    /// and with those counted a page would never be still.
    private func early(_ load: Load) -> Bool { load.start < changed.addingTimeInterval(1) }

    public mutating func ended(_ id: UInt64, at now: Date) {
        guard let load = pending.removeValue(forKey: id) else { return }
        if load.kind == .builder || load.kind == .frame { changed = now } else if early(load) { since = now }
    }

    /// `growth`: PageScripts.growth's answer; nil when the page gave none, busy with a script.
    public mutating func looked(_ growth: String?, at now: Date) {
        if growth == nil || self.growth != nil && growth != self.growth { changed = now }
        self.growth = growth
    }

    /// Whether something that may build the page is still to come. With nothing known to hold the load (a service worker's
    /// may go unreported), that may be a script.
    private var building: Bool {
        !pending.values.contains { $0.kind == .leaf } || pending.values.contains { $0.kind != .leaf && ($0.kind != .call || early($0)) }
    }

    /// A page showing little, with what may build it still to come (an app's empty root before its bundle), isn't there.
    public func mayEnd(_ extent: Extent, at now: Date) -> Bool {
        switch extent {
        case .none: false
        case .little: !building && now.timeIntervalSince(since) > Self.long
        case .part, .page: now.timeIntervalSince(since) > (building ? Self.long : Self.short)
        }
    }

    /// The frames still to come, by address.
    public var frames: [String] { pending.values.filter { $0.kind == .frame }.map(\.url.absoluteString) }

    public static let notePrefix = "still loading: "
    /// Names what holds the load: first what may build the page, then the oldest.
    public func note(_ extent: Extent) -> String {
        let held = pending.values.filter { $0.kind != .call }
            .sorted { ($0.kind == .leaf ? 1 : 0, $0.start) < ($1.kind == .leaf ? 1 : 0, $1.start) }.map { Self.plain($0.url) }
        let names = held.isEmpty ? "something WebKit doesn't name" : held.prefix(2).joined(separator: " and ") + (held.count > 2 ? " and \(held.count - 2) more" : "")
        return Self.notePrefix + names + (extent == .part ? ", and the HTML after a script that hasn't come isn't on the page yet" : "") + "; wait --load waits for the rest"
    }

    /// Without a login, query or fragment, and short.
    static func plain(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.host ?? "an address" }
        (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
        let text = parts.string ?? ""
        return text.count > 120 ? text.prefix(120) + "…" : text
    }
}
