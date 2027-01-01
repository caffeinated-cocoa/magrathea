#if os(macOS)
import AppKit
import SwiftUI

enum SidebarWidth {
    /// The list and a city's page alike, as wide as a place's panel.
    static let column = PlacePanel.width
    /// Between the sidebar and the window's edge. The split view counts it as part of the sidebar.
    static let margin = 8.0
}

/// The split view behind SwiftUI's sidebar. SwiftUI takes a column's width as no more than a starting point, and can
/// lose track of whether it's showing, so both are seen to here.
@MainActor
final class SidebarSplit {
    var isShown: () -> Bool = { true }
    /// It's been dragged shut, or back open.
    var draggedShut: (Bool) -> Void = { _ in }
    private weak var split: NSSplitView?
    private var observer: NSObjectProtocol?
    private var reopening: NSKeyValueObservation?

    private var item: NSSplitViewItem? { (split?.delegate as? NSSplitViewController)?.splitViewItems.first }
    private var pane: Double { Double(split?.arrangedSubviews.first?.frame.width ?? 0) }

    func attach(_ next: NSSplitView) {
        guard next !== split else { return }
        split = next
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: next, queue: .main) { [weak self] note in
            // Only drags of the divider say this.
            guard note.userInfo?["NSSplitViewUserResizeKey"] as? Int == 1 else { return }
            MainActor.assumeIsolated {
                guard let self, let item = self.item else { return }
                self.draggedShut(item.isCollapsed)
            }
        }
        // Its width can't be set while it's closed.
        reopening = item?.observe(\.isCollapsed) { [weak self] _, _ in
            Task { @MainActor in self?.settle() }
        }
        // It can't be moved while SwiftUI is still putting it together.
        Task { settle() }
    }

    /// Whether it's showing, at some other width than it should be.
    var needsMove: Bool {
        guard isShown(), let item, !item.isCollapsed else { return false }
        return abs(pane - SidebarWidth.column - SidebarWidth.margin) > 0.5
    }

    @ObservationIgnored private var checking: Task<Void, Never>?

    /// Asked for something else mid-slide, SwiftUI can lose track: open when it should be shut, or at the wrong width.
    /// This puts it right once things are still. The column doesn't always redraw in between, so it can't ask.
    func confirmSoon() {
        checking?.cancel()
        checking = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(0.5)) } catch { return }
            self?.confirm()
        }
    }

    private func confirm() {
        let shown = isShown()
        if let item, item.isCollapsed == shown { item.animator().isCollapsed = !shown }
        settle()
    }

    /// Puts the divider where it should be. The sidebar's size, and the map's safe area, are final when this returns.
    func settle() {
        // While it's hidden, moving the divider would bring it back.
        guard isShown(), let split, let item, !item.isCollapsed else { return }
        item.minimumThickness = SidebarWidth.column
        item.maximumThickness = SidebarWidth.column
        // As restored from a version that let the width be chosen.
        if needsMove {
            split.setPosition(SidebarWidth.column + SidebarWidth.margin, ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
        }
    }
}

/// The sidebar's one width. This has to be the outermost modifier on the column, or SwiftUI doesn't see the width.
struct SidebarColumn: ViewModifier {
    let atlas: Atlas

    func body(content: Content) -> some View {
        content
            .toolbar(removing: .sidebarToggle)
            .background { SplitFinder(sidebar: atlas.sidebar) }
            .task(id: atlas.sidebarShown) { atlas.sidebar.settle() }
            .navigationSplitViewColumnWidth(SidebarWidth.column)
    }
}

/// Finds the split view it's in.
private struct SplitFinder: NSViewRepresentable {
    let sidebar: SidebarSplit

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) { host.sidebar = sidebar }

    final class Host: NSView {
        weak var sidebar: SidebarSplit?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            var view = superview
            while let current = view, !(current is NSSplitView) { view = current.superview }
            if let split = view as? NSSplitView { sidebar?.attach(split) }
        }
    }
}
#endif
