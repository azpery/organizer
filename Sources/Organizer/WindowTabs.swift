import AppKit
import SwiftUI

/// Native window tabs: new tab / window / side by side, detach, tiling.
/// Each main window keeps its own section (`@SceneStorage`), so tabs are independent.
@MainActor
enum WindowTabs {
    enum Placement { case tab, window, side }

    private static var pending: (section: SidebarItem?, placement: Placement, from: NSWindow?)?
    /// Section shown by each main window (to duplicate it in a new tab).
    private static let sections = NSMapTable<NSWindow, NSString>.weakToStrongObjects()

    /// Opens a main window showing `section` (default: the current one) as a tab, a window, or beside the current window.
    static func open(_ section: SidebarItem? = nil, as placement: Placement) {
        let from = current.flatMap { sections.object(forKey: $0) != nil ? $0 : nil }
            ?? NSApp.orderedWindows.first { sections.object(forKey: $0) != nil }
        let current = from.flatMap { sections.object(forKey: $0) }.flatMap { SidebarItem(rawValue: $0 as String) }
        pending = (section ?? current, placement, from)
        if let open = WindowOpener.open { open() } else { pending = nil }
    }

    /// Called by every main window once it is on screen; returns the section it should show, if imposed.
    static func adopt(_ window: NSWindow) -> SidebarItem? {
        window.tabbingMode = .automatic
        guard let p = pending else { return nil }
        pending = nil
        if let from = p.from, from !== window {
            switch p.placement {
            case .tab:
                from.addTabbedWindow(window, ordered: .above)
                window.makeKeyAndOrderFront(nil)
            case .side:
                tile(from, window)
            case .window:
                break
            }
        }
        return p.section
    }

    static func track(_ window: NSWindow, section: SidebarItem) {
        sections.setObject(section.rawValue as NSString, forKey: window)
    }

    /// Moves the current tab to its own window.
    static func detach() {
        guard let w = current, (w.tabbedWindows?.count ?? 0) > 1 else { return }
        w.moveTabToNewWindow(nil)
        w.makeKeyAndOrderFront(nil)
    }

    /// Puts the current window (detached from its tab group if needed) to the right of the previous window.
    static func sideBySide() {
        guard let w = current else { return }
        if let tabs = w.tabbedWindows, tabs.count > 1, let other = tabs.first(where: { $0 !== w }) {
            w.moveTabToNewWindow(nil)
            DispatchQueue.main.async { tile(other, w) }
        } else if let other = NSApp.orderedWindows.first(where: { $0 !== w && isDocumentWindow($0) && ($0.tabbedWindows == nil || $0.tabGroup?.selectedWindow === $0) }) {
            tile(other, w)
        } else {
            open(as: .side)
        }
    }

    /// Key window, or the frontmost document window when the app is not active.
    private static var current: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.orderedWindows.first(where: isDocumentWindow)
    }

    private static func isDocumentWindow(_ w: NSWindow) -> Bool {
        w.isVisible && w.canBecomeMain && !(w is NSPanel) && w.styleMask.contains(.titled)
    }

    /// Left half for `left`, right half for `right`, on the screen of `left`.
    static func tile(_ left: NSWindow, _ right: NSWindow) {
        guard let f = (left.screen ?? NSScreen.main)?.visibleFrame else { return }
        let half = (f.width / 2).rounded(.down)
        left.setFrame(NSRect(x: f.minX, y: f.minY, width: half, height: f.height), display: true, animate: true)
        right.setFrame(NSRect(x: f.minX + half, y: f.minY, width: f.width - half, height: f.height), display: true, animate: true)
        left.orderFront(nil)
        right.makeKeyAndOrderFront(nil)
    }
}

/// Gives a SwiftUI view access to its NSWindow.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let v = ReaderView()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        private weak var seen: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window, w !== seen else { return }
            seen = w
            DispatchQueue.main.async { [weak self] in self?.onWindow?(w) }
        }
    }
}
