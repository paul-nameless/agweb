import AgwebCore
import AppKit
import Observation
import SwiftUI

/// The address field at the top of the sidebar, under back, forward, reload and new tab; the first three act on the displayed tab. There
/// is no toolbar: the sidebar holds the window's controls, and the page fills the rest. The Settings tab is a tab
/// here too: its address shows (`agweb:settings/<section>`), and typing another one opens it in a new tab.
extension MainWindow: NSTextFieldDelegate {
    func installChrome() {
        urlField.placeholderString = "Enter address"
        urlField.lineBreakMode = .byTruncatingMiddle
        urlField.usesSingleLineMode = true
        // Not scrollable at rest, or the middle cut never shows; scrollable while typing (AddressField).
        urlField.cell?.isScrollable = false
        urlField.isBordered = false
        urlField.drawsBackground = false
        urlField.focusRingType = .none
        urlField.font = .systemFont(ofSize: NSFont.systemFontSize)
        urlField.delegate = self
        trackDisplayedURL()
    }

    /// ⌘F shows the find field over the page's top right corner.
    func updateFindItem() {
        findBar.isHidden = !findOpen
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let section = BrowserModel.settingsSection(urlField.stringValue) {
                model.openSettings(section: section)
                return true
            }
            guard let url = Address.typed(urlField.stringValue) else { return true }
            // From the Settings tab: a new tab in its place, as a browser's settings page navigates away.
            if model.settingsShown {
                model.onNewTab?(model.workspaces.first { $0.name == model.settingsPlace?.workspace })
                // No new tab (no workspace for it): the address goes nowhere rather than into the tab underneath.
                guard !model.settingsShown else { return true }
                model.closeSettings()
            }
            // The tab the address was typed for, though an agent may have shown another meanwhile.
            let tabs = model.workspaces.lazy.flatMap(\.tabs)
            guard let tab = tabs.first(where: { $0.id == addressTabID }) ?? model.displayedTab else { return true }
            tab.markUsed()
            Task { _ = try? await tab.load(url) }
            window.makeFirstResponder(tab === model.displayedTab ? tab.webView : nil)
            addressTabID = model.displayedTabID
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            urlField.stringValue = shownAddress
            // A blank new tab's web view has no page process yet and would swallow ⌘L waiting for it: the window
            // keeps the keyboard instead.
            window.makeFirstResponder(shownAddress.isEmpty ? nil : model.displayedTab?.webView)
            return true
        default:
            return false
        }
    }

    /// Drops an edit, restoring the field's look at rest (abortEditing skips textDidEndEditing).
    func abortAddressEdit() {
        urlField.abortEditing()
        urlField.cell?.isScrollable = false
        urlField.lineBreakMode = .byTruncatingMiddle
    }

    /// The displayed tab's URL, or the Settings tab's address.
    var shownAddress: String {
        if model.settingsShown { return "agweb:settings/\(model.settingsSection)" }
        // A new tab's blank page shows an empty field, ready to type in.
        let url = model.displayedTab?.url ?? ""
        return url == "about:blank" ? "" : url
    }

    /// Mirrors the displayed tab's URL into the field, except while the user is typing in it. The dashboard shows
    /// no single tab, so the field empties.
    private func trackDisplayedURL() {
        let address = withObservationTracking {
            (shownAddress, model.dashboardOpen, model.displayedTabID)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.trackDisplayedURL() }
        }
        // Another tab shown while the field is being edited: an untouched field (⌘T then ⌘W) or one whose tab is gone
        // takes the new tab's address; what the person typed stays (an agent's `show` or `ask` mustn't wipe it), and
        // Enter loads it into the tab it was typed for.
        if address.2 != addressTabID {
            let editing = urlField.currentEditor() != nil
            let tabGone = !model.workspaces.contains { $0.tabs.contains { $0.id == addressTabID } } && addressTabID != BrowserModel.settingsID
            if !editing || urlField.stringValue == addressGiven || tabGone {
                if editing { abortAddressEdit() }
                addressTabID = address.2
            }
        }
        if urlField.currentEditor() == nil {
            urlField.stringValue = address.1 ? "" : address.0
            addressGiven = urlField.stringValue
        }
        urlField.isEnabled = !address.1 && (model.displayedTab != nil || model.settingsShown)
        closeFindIfStale()
    }
}

/// The address field; plain, as the sidebar draws its rounded background.
final class AddressField: NSTextField {
    /// While editing the whole address scrolls; at rest a long one is cut in the middle, keeping its end.
    override func becomeFirstResponder() -> Bool {
        lineBreakMode = .byClipping
        cell?.isScrollable = true
        return super.becomeFirstResponder()
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        cell?.isScrollable = false
        lineBreakMode = .byTruncatingMiddle
    }
}

/// Back, forward and reload beside the window's buttons, then the address field.
struct SidebarChrome: View {
    let model: BrowserModel
    let field: NSTextField
    let back: () -> Void
    let forward: () -> Void
    let reload: () -> Void
    @AppStorage(Settings.textSize, store: Settings.store) private var textSize = TextSize.medium
    @AppStorage("sidebarBack", store: Settings.store) private var showBack = true
    @AppStorage("sidebarForward", store: Settings.store) private var showForward = true
    @AppStorage("sidebarReload", store: Settings.store) private var showReload = true
    @AppStorage("sidebarNewTab", store: Settings.store) private var showNewTab = true

    var body: some View {
        let tab = model.covered ? nil : model.displayedTab
        let scale = textSize.scale
        let backButton = NavButton(symbol: "chevron.left", help: "Back", enabled: tab?.canGoBack == true, scale: scale, action: back)
        let forwardButton = NavButton(symbol: "chevron.right", help: "Forward", enabled: tab?.canGoForward == true, scale: scale, action: forward)
        let reloadButton = NavButton(symbol: "arrow.clockwise", help: "Reload", enabled: tab != nil, scale: scale, action: reload)
        let newTabButton = NavButton(symbol: "plus", help: "New tab (⌘T)", enabled: true, scale: scale) { model.onNewTab?(nil) }
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                // Room for the window's close, minimize and zoom buttons.
                Spacer(minLength: 74)
                // A narrow sidebar drops the plus first (⌘T stays).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) {
                        if showBack { backButton }
                        if showForward { forwardButton }
                        if showReload { reloadButton }
                        if showNewTab { newTabButton }
                    }
                    HStack(spacing: 2) {
                        if showBack { backButton }
                        if showForward { forwardButton }
                        if showReload { reloadButton }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                // Offered all the room past the window's buttons, not half of it.
                .layoutPriority(1)
            }
            .padding(.trailing, 4)
            .frame(height: 28)
            .padding(.top, 2)
            FieldHost(field: field, size: 13 * scale)
                .frame(height: 22 * scale)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.07)))
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

private struct NavButton: View {
    let symbol: String
    let help: String
    let enabled: Bool
    let scale: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14 * scale, weight: .medium)) }
            .buttonStyle(NavButtonStyle(scale: scale))
            .foregroundStyle(enabled ? .secondary : .quaternary)
            .disabled(!enabled)
            .help(help)
    }
}

/// A rounded highlight under the pointer, darker and a touch smaller while pressed, so a click shows.
private struct NavButtonStyle: ButtonStyle {
    let scale: CGFloat
    func makeBody(configuration: Configuration) -> some View { NavButtonFace(configuration: configuration, scale: scale) }
}

/// A view of its own, since a button style can't keep the hover state.
private struct NavButtonFace: View {
    let configuration: ButtonStyleConfiguration
    let scale: CGFloat
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .frame(width: 23 * scale, height: 22 * scale)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(
                !enabled ? 0 : configuration.isPressed ? 0.18 : hovering ? 0.08 : 0)))
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The window's own address field (its delegate, ⌘L and the agents' checks all use that one instance), at the
/// Settings text size.
private struct FieldHost: NSViewRepresentable {
    let field: NSTextField
    let size: CGFloat
    func makeNSView(context: Context) -> NSTextField { field }
    func updateNSView(_ view: NSTextField, context: Context) {
        if view.font?.pointSize != size { view.font = .systemFont(ofSize: size) }
    }
}
