import AppKit
import SwiftUI

struct PlayerWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> ChromeView { ChromeView() }
    func updateNSView(_ view: ChromeView, context: Context) {}
    static func dismantleNSView(_ view: ChromeView, coordinator: ()) { view.restore() }

    final class ChromeView: NSView {
        private weak var target: NSWindow?
        private var saved: (title: NSWindow.TitleVisibility, transparent: Bool, separator: NSTitlebarSeparatorStyle)?
        private var savedItems: [(NSSplitViewItem, NSTitlebarSeparatorStyle)] = []
        private var observers: [NSObjectProtocol] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, target == nil else { return }
            target = window
            saved = (window.titleVisibility, window.titlebarAppearsTransparent, window.titlebarSeparatorStyle)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            for item in splitItems(window.contentViewController) {
                savedItems.append((item, item.titlebarSeparatorStyle))
                item.titlebarSeparatorStyle = .none
            }
            let center = NotificationCenter.default
            let changes: [(Notification.Name, Bool)] = [
                (NSWindow.willEnterFullScreenNotification, true), (NSWindow.didEnterFullScreenNotification, true),
                (NSWindow.willExitFullScreenNotification, false), (NSWindow.didExitFullScreenNotification, false),
            ]
            for (name, hide) in changes {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.setTitlebar(hidden: hide) }
                })
            }
            setTitlebar(hidden: window.styleMask.contains(.fullScreen))
        }

        /// Full screen reveals the title bar over the player on hover; the collapsed sidebar's edge still draws in it, so
        /// the whole bar goes invisible while the player is open.
        private func setTitlebar(hidden: Bool) {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                target?.standardWindowButton(kind)?.isHidden = hidden
            }
            titlebarContainer?.alphaValue = hidden ? 0 : 1
        }

        private var titlebarContainer: NSView? {
            var view = target?.standardWindowButton(.closeButton)?.superview
            while let v = view, !String(describing: type(of: v)).contains("TitlebarContainer") { view = v.superview }
            return view
        }

        private func splitItems(_ vc: NSViewController?) -> [NSSplitViewItem] {
            guard let vc else { return [] }
            var items = (vc as? NSSplitViewController)?.splitViewItems ?? []
            for child in vc.children { items += splitItems(child) }
            return items
        }

        func restore() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let target, let saved else { return }
            setTitlebar(hidden: false)
            target.titleVisibility = saved.title
            target.titlebarAppearsTransparent = saved.transparent
            target.titlebarSeparatorStyle = saved.separator
            for (item, style) in savedItems { item.titlebarSeparatorStyle = style }
            savedItems = []
            self.target = nil
        }
    }
}
