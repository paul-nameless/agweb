import AgwebCore
import AppKit
import Observation
import SwiftUI

/// The address at the top of the sidebar, under back, forward, reload and new tab; the first three act on the displayed tab. There
/// is no toolbar: the sidebar holds the window's controls, and the page fills the rest. The Settings tab is a tab
/// here too: its address shows (`agweb://settings/<section>`). A click (or ⌘L) edits it in the palette (Palette.swift).
extension MainWindow {
    func installChrome() {
        urlField.placeholderString = "Enter address"
        urlField.lineBreakMode = .byTruncatingMiddle
        urlField.usesSingleLineMode = true
        urlField.isEditable = false
        urlField.isSelectable = false
        urlField.isBordered = false
        urlField.drawsBackground = false
        urlField.focusRingType = .none
        urlField.font = .systemFont(ofSize: NSFont.systemFontSize)
        urlField.onClick = { [weak self] in self?.openAddressPalette() }
        // As wide as the sidebar gives, never as its address would like: a long one is cut in the middle.
        urlField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        trackDisplayedURL()
    }

    /// ⌘F shows the find field over the page's top right corner.
    func updateFindItem() {
        findBar.isHidden = !findOpen
    }

    /// The displayed tab's URL, or the Settings tab's address.
    var shownAddress: String {
        if model.settingsShown { return "agweb://settings/\(model.settingsSection)" }
        // A new tab's blank page shows an empty field, and the palette opens on it empty.
        let url = model.displayedTab?.url ?? ""
        return url == "about:blank" ? "" : url
    }

    /// Mirrors the displayed tab's URL into the field. The dashboard shows no single tab, so the field empties.
    private func trackDisplayedURL() {
        let (address, dashboard) = withObservationTracking {
            (shownAddress, model.dashboardOpen)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.trackDisplayedURL() }
        }
        urlField.stringValue = dashboard ? "" : address
        urlField.isEnabled = !dashboard && (model.displayedTab != nil || model.settingsShown)
        closeFindIfStale()
    }
}

/// The address in the sidebar; plain, as the sidebar draws its rounded background. Not edited in place: a click
/// opens the palette.
final class AddressField: NSTextField {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        if isEnabled { onClick?() }
    }
}

/// Back, forward, reload and new tab beside the window's buttons, then the address field.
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

/// The window's own address field (`MainWindow.urlField`, which installChrome sets up and keeps current), at the
/// Settings text size.
private struct FieldHost: NSViewRepresentable {
    let field: NSTextField
    let size: CGFloat
    func makeNSView(context: Context) -> NSTextField { field }
    func updateNSView(_ view: NSTextField, context: Context) {
        if view.font?.pointSize != size { view.font = .systemFont(ofSize: size) }
    }
}
