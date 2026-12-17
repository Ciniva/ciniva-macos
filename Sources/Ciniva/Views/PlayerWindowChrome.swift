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
            for (name, hide) in [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.didExitFullScreenNotification, false)] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.setButtons(hidden: hide) }
                })
            }
            setButtons(hidden: window.styleMask.contains(.fullScreen))
        }

        private func setButtons(hidden: Bool) {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                target?.standardWindowButton(kind)?.isHidden = hidden
            }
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
            setButtons(hidden: false)
            target.titleVisibility = saved.title
            target.titlebarAppearsTransparent = saved.transparent
            target.titlebarSeparatorStyle = saved.separator
            for (item, style) in savedItems { item.titlebarSeparatorStyle = style }
            savedItems = []
            self.target = nil
        }
    }
}
