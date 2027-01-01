import SwiftUI
#if os(iOS)
import QuickLook
#endif

struct AboutMagrathea: View {
    /// A loose file, which `Image(_:)` can't find by name.
#if os(macOS)
    private static let icon = Bundle.main.image(forResource: "OriginalMagrathea") ?? NSApp.applicationIconImage!
#else
    private static let icon = UIImage(named: "OriginalMagrathea") ?? UIImage()
    /// The old manual, while it's open.
    @State private var opened: URL?
#endif

    var body: some View {
        VStack(spacing: 14) {
            Image(platformImage: Self.icon)
                .resizable().interpolation(.high)
                .frame(width: 105, height: 105)
                .shadow(color: .black.opacity(0.22), radius: 4, y: 5)
            VStack(spacing: 4) {
                Text("Magrathea").font(.system(size: 36, weight: .medium))
                    .shadow(color: .black.opacity(0.15), radius: 2.5, x: 2, y: 3)
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · Preview")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text("Caffeinated Cocoa Software").font(.headline)
            Text("From Mac OS X Tiger to today, one photo at a time.")
                .foregroundStyle(.secondary)
            Button("Visit Magrathea 0.4 · June 2007", systemImage: "clock.arrow.circlepath") {
                if let pdf = Bundle.main.url(forResource: "Magrathea-2007", withExtension: "pdf") {
#if os(macOS)
                    NSWorkspace.shared.open(pdf)
#else
                    opened = pdf
#endif
                }
            }
            .controlSize(.large)
            Text("© 2007–2026 Caffeinated Cocoa Software").font(.caption).foregroundStyle(.secondary)
        }
#if os(macOS)
        .padding(28).frame(width: 390)
#else
        .padding(28)
        .quickLookPreview($opened)
#endif
        .multilineTextAlignment(.center)
    }
}
