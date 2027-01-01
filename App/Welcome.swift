import SwiftUI

/// Asks to see your photos, before there's anything on the map. A card over the Mac's map, and the whole screen on
/// iPhone, like Apple's own first-run screens.
struct Welcome: View {
    let atlas: Atlas
    @State private var requesting = false
#if os(macOS)
    private static let artwork = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage!
    private static let device = "Mac"
#else
    private static let artwork = UIImage(named: "Artwork") ?? UIImage()
    private static let device = "device"
    @Environment(\.openURL) private var openURL
#endif
    private static let rediscover = "Rediscover photos from each city you’ve visited."
    private static let promise = "Your photos never leave your \(device)."

#if os(macOS)
    var body: some View {
        VStack(spacing: 13) {
            Image(platformImage: Self.artwork)
                .resizable().interpolation(.high).frame(width: 128, height: 128)
            Text("Magrathea")
                .font(.system(size: 31, weight: .bold, design: .rounded))
            Text(Self.rediscover)
                .font(.title3)
                .lineSpacing(2)
            VStack(alignment: .leading, spacing: 12) {
                point("airplane", "**Trips** map your travels around the world.")
                point("figure.hiking", "**Adventures** retrace your journeys across a city.")
                point("cloud.fog.fill", "**Fog** shows where to explore next.")
            }
            .padding(.vertical, 8)
            if atlas.access == .notDetermined {
                Button("Allow Photos Access", action: allow)
                    .disabled(requesting)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.extraLarge)
                    .padding(.top, 6)
            } else {
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.extraLarge)
                .padding(.top, 6)
            }
            Text(Self.promise)
                .font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(width: 392)
        .padding(.horizontal, 34).padding(.top, 25).padding(.bottom, 36)
        // Behind it all rather than around it, or the glass would tint the button's title.
        .background { Color.clear.glassEffect(.regular, in: .rect(cornerRadius: 36)) }
        .shadow(color: .black.opacity(0.1), radius: 25, y: 10)
    }

    private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
            Text(text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
        .font(.title3)
    }
#else
    var body: some View {
        GeometryReader { space in
            // It only scrolls when the text is too large to fit.
            ScrollView {
                VStack(spacing: 14) {
                    Image(platformImage: Self.artwork)
                        .resizable().interpolation(.high).frame(width: 128, height: 128)
                        .accessibilityHidden(true)
                    Text("Magrathea")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("\(Self.rediscover) **Places** you’ve been light up, and **fog** shows where to explore next.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    if atlas.access != .notDetermined {
                        Text("Photos access is off for Magrathea.")
                            .font(.headline)
                            .padding(.top, 10)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32).padding(.vertical, 20)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 16) {
                Text(Self.promise)
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    if atlas.access == .notDetermined {
                        allow()
                    } else if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    Text(atlas.access == .notDetermined ? "Allow Photos Access" : "Open Settings")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .disabled(requesting)
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
            }
            .padding(.horizontal, 30).padding(.bottom, 8)
            .frame(maxWidth: 460)
        }
        // The map stays in sight, in its fog.
        .background { Color.night.opacity(0.45).ignoresSafeArea() }
    }
#endif

    private func allow() {
        requesting = true
        Task { await atlas.connect(); requesting = false }
    }
}
