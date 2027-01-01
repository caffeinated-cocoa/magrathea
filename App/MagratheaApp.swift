import SwiftUI

@main
struct MagratheaApp: App {
    @State private var atlas = Atlas()
    @Environment(\.openWindow) private var openWindow

    init() {
        // Neon needs the night, menus and alerts included.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }

    var body: some Scene {
        Window("Magrathea", id: "atlas") {
            Explorer(atlas: atlas)
                // The toolbar's 52 points also count toward the window's minimum.
                .frame(minWidth: 1000, minHeight: 588)
        }
        .defaultSize(width: 1240, height: 810)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Magrathea") { openWindow(id: "about") }
            }
            CommandGroup(replacing: .sidebar) {
                Button(atlas.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { withAnimation { atlas.sidebarHidden.toggle() } }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .disabled(!atlas.hasAccess)
            }
            CommandGroup(after: .newItem) {
                Button("Import City…") {
                    Task {
                        do {
                            if let city = try await atlas.streets.catalog.importCity() {
                                atlas.findAdventures()
                                atlas.navigate(to: city.region, choosing: city)
                            }
                        } catch {
                            NSAlert(error: error).runModal()
                        }
                    }
                }
                Divider()
                Button("Refresh Photo Library") { atlas.refresh() }
                    .disabled(!atlas.hasAccess || atlas.progress != nil)
                    .keyboardShortcut("r")
                Button("Restore Hidden Photos (\(atlas.excluded.count))") {
                    atlas.restore()
                }
                .disabled(!atlas.hasAccess || atlas.excluded.isEmpty)
            }
        }
        Window("About Magrathea", id: "about") {
            AboutMagrathea()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}
