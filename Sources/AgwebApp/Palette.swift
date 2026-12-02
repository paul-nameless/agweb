import AgwebCore
import AppKit
import Observation
import SwiftUI
import WebKit

/// A field over the content area with a list under it, filtered as the person types (fzf-like, `Fuzzy`): the tab
/// switcher (⌃⇥, ⌘K) and the address (⌘T, ⌘L, a click on the sidebar's address) for now. The page behind dims; Esc,
/// a click beside it or the window losing the keyboard closes it. Only the person opens it, never an agent.
@Observable @MainActor
final class Palette {
    struct Item: Identifiable {
        let id: Int
        let title: String
        let detail: String
    }

    let placeholder: String
    let items: [Item]
    var query: String { didSet { if query != oldValue { refilter() } } }
    private(set) var shown: [Item] = []
    /// By id, as the list changes under it.
    var selectedID: Int?
    /// The tab whose address it edits; it closes with that tab.
    @ObservationIgnored var tabID: Int?
    /// No field: ⌃⇥'s list, only stepped and picked on letting go.
    @ObservationIgnored var showsField = true
    /// ⌃⇥ steps its rows and ⌘K closes it (the tab list).
    @ObservationIgnored var stepKeys = false
    /// ⌃ while ⌃⇥ holds it: letting it go picks the row.
    @ObservationIgnored var held: NSEvent.ModifierFlags?
    @ObservationIgnored var pickOnRelease = false
    /// A row picked (click, Return, or letting go).
    @ObservationIgnored let choose: ((Item) -> Void)?
    /// Return with no row: the typed text (an address).
    @ObservationIgnored let submit: ((String) -> Void)?

    init(placeholder: String, query: String = "", items: [Item] = [], selected: Int = 0,
         choose: ((Item) -> Void)? = nil, submit: ((String) -> Void)? = nil) {
        (self.placeholder, self.query, self.items, self.choose, self.submit) = (placeholder, query, items, choose, submit)
        refilter()
        selectedID = shown.indices.contains(selected) ? shown[selected].id : shown.first?.id
    }

    private func refilter() {
        shown = Fuzzy.rank(query, items.map { "\($0.title) \($0.detail)" }).map { items[$0] }
        // Typing puts the best match first, as fzf does.
        selectedID = shown.first?.id
    }

    func step(_ by: Int) {
        guard !shown.isEmpty else { return }
        let index = shown.firstIndex { $0.id == selectedID } ?? 0
        selectedID = shown[Fuzzy.step(index, by: by, count: shown.count)].id
    }

    /// What Return picks: the selected row, or with no rows the text; nil when a list has nothing left to pick.
    var pick: (() -> Void)? {
        if let choose {
            guard let item = shown.first(where: { $0.id == selectedID }) else { return nil }
            return { choose(item) }
        }
        // Return on an empty field does nothing, as in an address bar.
        guard let submit, query.contains(where: { !$0.isWhitespace }) else { return nil }
        return { [query] in submit(query) }
    }
}

struct PaletteView: View {
    let palette: Palette
    let field: NSTextField
    let cancel: () -> Void
    let pick: (Palette.Item) -> Void
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium

    var body: some View {
        let scale = textSize.scale
        GeometryReader { area in
            ZStack(alignment: .top) {
                // Dims the page; a click on it closes the palette.
                Color.black.opacity(0.22).contentShape(Rectangle()).onTapGesture(perform: cancel)
                VStack(spacing: 0) {
                    if palette.showsField { field(scale: scale) }
                    if !palette.shown.isEmpty {
                        if palette.showsField { Divider() }
                        rows(scale: scale)
                    }
                }
                .frame(width: max(200, min(640 * scale, area.size.width - 40)))
                // Solid: a material over the dimmed page came out grey on grey.
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
                .padding(.top, max(28, area.size.height * 0.12))
            }
        }
    }

    private func field(scale: CGFloat) -> some View {
                    HStack(spacing: 8) {
                        Image(systemName: palette.choose == nil ? "globe" : "magnifyingglass")
                            .font(.system(size: 15 * scale)).foregroundStyle(.secondary)
                        PaletteFieldHost(field: field, size: 17 * scale)
                            .frame(height: 24 * scale)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
    }

    private func rows(scale: CGFloat) -> some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(palette.shown) { item in
                        PaletteRow(item: item, selected: item.id == palette.selectedID, scale: scale)
                            .id(item.id)
                            .onTapGesture { pick(item) }
                    }
                }
                .padding(6)
            }
            // Ten rows, then it scrolls.
            .frame(maxHeight: CGFloat(min(palette.shown.count, 10)) * 28 * scale + 12)
            // From the start too: ⌃⇧⇥ begins on the last row, which may be past the tenth.
            .onChange(of: palette.selectedID, initial: true) { _, id in scroller.scrollTo(id) }
        }
    }
}

private struct PaletteRow: View {
    let item: Palette.Item
    let selected: Bool
    let scale: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            Text(item.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 12)
            Text(item.detail).lineLimit(1).truncationMode(.middle).opacity(0.65)
                .font(.system(size: 12 * scale))
        }
        .font(.system(size: 14 * scale))
        .padding(.horizontal, 10)
        .frame(height: 28 * scale)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
    }
}

/// The palette's own field (MainWindow makes it first responder and reads its keys first).
private struct PaletteFieldHost: NSViewRepresentable {
    let field: NSTextField
    let size: CGFloat
    func makeNSView(context: Context) -> NSTextField { field }
    func updateNSView(_ view: NSTextField, context: Context) {
        if view.font?.pointSize != size { view.font = .systemFont(ofSize: size) }
    }
}

extension MainWindow {
    /// Shows `palette` over the content area (the dashboard, Settings and ⌘F's field included), its field taking the keyboard.
    func open(_ palette: Palette) {
        // One over another (⌘L in ⌘K's list): back to where the first one came from.
        let returnTo = self.palette != nil ? paletteReturn : window.firstResponder
        closePalette(restore: false)
        guard let area = container.superview else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        // The person's own key, so the window comes forward as their click would bring it.
        window.makeKeyAndOrderFront(nil)
        paletteReturn = returnTo
        self.palette = palette
        paletteField.stringValue = palette.query
        paletteField.placeholderString = palette.placeholder
        paletteField.delegate = self
        let host = NSHostingView(rootView: PaletteView(
            palette: palette, field: paletteField,
            cancel: { [weak self] in self?.closePalette(restore: true) },
            pick: { [weak self, weak palette] item in
                guard let self, let palette else { return }
                palette.selectedID = item.id
                self.commitPalette()
            }))
        host.safeAreaRegions = []
        host.frame = area.bounds
        host.autoresizingMask = [.width, .height]
        area.addSubview(host, positioned: .above, relativeTo: nil)
        paletteHost = host
        host.layoutSubtreeIfNeeded()
        // Without a field nothing has the keyboard: the page under it mustn't get the keys meanwhile.
        window.makeFirstResponder(palette.showsField ? paletteField : nil)
        paletteField.currentEditor()?.selectAll(nil)
    }

    /// Removed, not hidden: a hidden NSHostingView still takes clicks (see showDashboard).
    func closePalette(restore: Bool) {
        guard let host = paletteHost else { return }
        host.removeFromSuperview()
        paletteHost = nil
        palette = nil
        let back = paletteReturn
        paletteReturn = nil
        guard restore else { return }
        // The field had the keyboard; give it back where it was, or to nothing (a blank tab's web view would swallow ⌘L).
        // Not a page an agent has since replaced on screen.
        if let view = back as? NSView, view.window === window, !view.isHiddenOrHasHiddenAncestor, !(view is NSText),
           !(view is WKWebView) || view === model.displayedTab?.webView, !model.covered || !(view is WKWebView) {
            window.makeFirstResponder(view)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    /// Return, a click on a row, or letting go of the held key; a filter that left no row keeps the palette open.
    func commitPalette() {
        guard let pick = palette?.pick else { return }
        // Closed first: picking may show another tab and hand it the keyboard.
        closePalette(restore: false)
        window.makeFirstResponder(nil)
        pick()
    }

    /// The person's keys while the window is in front, before the field or a page sees them: ⌃⇥ anywhere (⌘K goes
    /// through the menu, after the page), and
    /// the palette's own keys while it shows. Agents' keys never count.
    func paletteKey(_ event: NSEvent) -> Bool {
        guard event.window === window, !NativeInput.isSent(event) else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.type == .flagsChanged {
            guard let palette, let held = palette.held, !event.modifierFlags.contains(held) else { return false }
            palette.held = nil
            if palette.pickOnRelease { commitPalette() }
            return false
        }
        if event.type == .leftMouseDown {
            // A click outside the palette (the sidebar, the window's buttons) closes it; the click goes on.
            if let host = paletteHost, let frame = window.contentView?.superview,
               let view = frame.hitTest(event.locationInWindow), !view.isDescendant(of: host) {
                closePalette(restore: false)
            }
            return false
        }
        guard event.type == .keyDown else { return false }
        // ⌃⇥ next, ⌃⇧⇥ back; letting go of ⌃ picks.
        if event.keyCode == 48, flags.subtracting(.shift) == .control {
            let back = flags.contains(.shift)
            if let palette, palette.stepKeys {
                palette.step(back ? -1 : 1)
                palette.held = .control
                palette.pickOnRelease = true
            } else {
                openTabSwitcher(held: .control, pickOnRelease: true, back: back)
            }
            return true
        }
        guard let palette else { return false }
        // A key still being composed (an input method) is the field's.
        if (paletteField.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
        switch event.keyCode {
        case 53: closePalette(restore: true)                                   // Esc
        case 36, 76: commitPalette()                                           // Return, Enter
        // ↓ ↑ move through rows; in the address they stay the field's.
        case 125 where palette.choose != nil: palette.step(1)
        case 126 where palette.choose != nil: palette.step(-1)
        case 48 where flags.isEmpty || flags == .shift: break                  // ⇥ would leave the field
        // fzf's ⌃N ⌃J down, ⌃P ⌃K up, only with rows (in the address ⌃K deletes to the end). By the letter on Latin
        // layouts (Dvorak, Colemak), by QWERTY's key position on others (Russian).
        case _ where flags == .control && palette.choose != nil && ["n", "j", "p", "k"].contains(letter(event)):
            palette.step(["n", "j"].contains(letter(event)) ? 1 : -1)
        default: return false
        }
        return true
    }

    /// Every tab, the most recently shown first; the selection starts on the one before the shown tab (`back`: the
    /// oldest), or on the shown one itself when the dashboard covers it.
    func openTabSwitcher(held: NSEvent.ModifierFlags?, pickOnRelease: Bool, back: Bool = false) {
        let ids = model.recentTabIDs
        let tabs = model.workspaces.flatMap(\.tabs)
        let items = ids.map { id -> Palette.Item in
            guard let tab = tabs.first(where: { $0.id == id }) else {
                return Palette.Item(id: id, title: "Settings", detail: "agweb://settings")
            }
            let host = URL(string: tab.url)?.host() ?? (tab.url == "about:blank" ? "" : tab.url)
            return Palette.Item(id: id, title: tab.title.isEmpty ? (host.isEmpty ? "New tab" : host) : tab.title,
                                detail: [host, tab.workspace.name].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        guard !items.isEmpty else { return }
        // Under the dashboard the shown tab is the one to go back to; Settings is a tab like the others.
        let first = model.dashboardOpen || model.displayedTabID != ids.first ? 0 : 1
        let palette = Palette(placeholder: "Switch to tab", items: items,
                              selected: back ? items.count - 1 : min(first, items.count - 1),
                              choose: { [weak self] item in self?.showTab(item.id) })
        palette.stepKeys = true
        palette.showsField = !pickOnRelease
        palette.held = held
        palette.pickOnRelease = pickOnRelease
        open(palette)
        // A quick ⌃⇥ needs nothing here: ⌃'s release comes after the ⇥ in the event queue and picks the row then.
        // (NSEvent.modifierFlags reads the keyboard itself, not the events' flags, so it mustn't decide.)
    }

    private func letter(_ event: NSEvent) -> String {
        if let typed = event.charactersIgnoringModifiers?.lowercased(), typed.count == 1, typed.first!.isASCII, typed.first!.isLetter {
            return typed
        }
        return [45: "n", 38: "j", 35: "p", 40: "k"][event.keyCode] ?? ""
    }

    private func showTab(_ id: Int) {
        guard id == BrowserModel.settingsID ? model.settingsTab : model.workspaces.contains(where: { $0.tabs.contains { $0.id == id } }) else { return }
        model.personShows(id)
    }

    /// ⌘T, the plus and New Tab: a blank tab in `workspace` (by default the shown tab's), shown, then the palette for
    /// its address.
    func openNewTabPalette(in workspace: Workspace?) {
        guard model.onBlankTab?(workspace) != nil else { return }
        openAddressPalette()
    }

    /// ⌘L and a click on the sidebar's address: the shown tab's address to edit, loaded into that tab on Return
    /// (into a new one from Settings, as a browser's settings page navigates away).
    func openAddressPalette() {
        model.uncover()
        guard model.displayedTab != nil || model.settingsShown else { return openNewTabPalette(in: nil) }
        let tabID = model.displayedTabID
        let palette = Palette(placeholder: "Search or enter address", query: shownAddress, submit: { [weak self] text in
            guard let self else { return }
            if let section = BrowserModel.settingsSection(text) { return self.model.openSettings(section: section) }
            guard let url = Address.typed(text) else { return }
            if tabID == BrowserModel.settingsID {
                // A new tab where Settings was, which closes; none (no workspace for it) leaves Settings as they were.
                guard self.model.settingsTab,
                      let tab = self.model.onBlankTab?(self.model.workspaces.first { $0.name == self.model.settingsPlace?.workspace }) else { return }
                self.model.closeSettings()
                return self.load(url, in: tab)
            }
            // The tab it was opened for, though an agent may have shown another meanwhile.
            guard let tab = self.model.workspaces.lazy.flatMap(\.tabs).first(where: { $0.id == tabID }) else { return }
            self.load(url, in: tab)
        })
        palette.tabID = tabID
        open(palette)
    }

    private func load(_ url: URL, in tab: Tab) {
        tab.markUsed()
        Task { _ = try? await tab.load(url) }
        if tab === model.displayedTab { window.makeFirstResponder(tab.webView) }
    }
}

extension MainWindow: NSTextFieldDelegate {
    /// Typing filters the list (and is the address Return opens).
    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === paletteField else { return }
        palette?.query = paletteField.stringValue
    }
}

/// The palette's field: plain, on the palette's background.
final class PaletteField: NSTextField {
    convenience init() {
        self.init(frame: .zero)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        usesSingleLineMode = true
        cell?.isScrollable = true
        cell?.wraps = false
    }
}
