import SwiftUI
import MagratheaKit

/// Fills its space with an image, and when that changes, fades the new one in over the old.
struct FadingImage: View {
    let image: PlatformImage
    private struct Layer: Identifiable { let id: Int, image: PlatformImage }
    @State private var layers: [Layer]

    init(image: PlatformImage) {
        self.image = image
        _layers = State(initialValue: [Layer(id: 0, image: image)])
    }

    var body: some View {
        // Overlays, so an image of another shape has no say in the size.
        Color.clear.overlay {
            ZStack {
                ForEach(layers) { layer in
                    Color.clear.overlay { Image(platformImage: layer.image).resizable().aspectRatio(contentMode: .fill) }
                        .clipped()
                        // What was there stays solid underneath until it's covered.
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
        }
        .onChange(of: ObjectIdentifier(image)) {
            let next = Layer(id: (layers.last?.id ?? 0) + 1, image: image)
            withAnimation(.easeInOut(duration: 0.35)) { layers.append(next) } completion: { layers.removeAll { $0.id < next.id } }
        }
    }
}

struct Picture: View {
    let photo: Photo
    let pixels: Int
    var fit = false
    var network = true
#if os(macOS)
    var waitForMap: Atlas? = nil
    var placeholder: PlatformImage? = nil
#endif
    /// Nothing at all in its place until it's there, then it fades in.
    var quiet = false
    @State private var image: PlatformImage?
    @State private var failed = false

    var body: some View {
        // An overlay, because a GeometryReader here can miss the image arriving.
        Color.secondary.opacity(quiet ? 0 : 0.10)
            .overlay {
                if quiet, !fit, let image = shown {
                    FadingImage(image: image)
                } else if let image = shown {
                    Image(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: fit ? .fit : .fill)
                } else if failed {
                    Image(systemName: "icloud.slash").foregroundStyle(.secondary)
                        .accessibilityLabel("Preview unavailable")
                } else if !quiet {
                    LoadingRing(size: 22)
                }
            }
            .animation(quiet ? .easeIn(duration: 0.25) : nil, value: shown != nil)
            .clipped()
        .task(id: photo.id) {
            image = nil
            failed = false
#if os(macOS)
            if let waitForMap {
                if let cached = PhotoLibrary.cachedImage(for: photo.id, pixels: pixels) {
                    image = cached
                    return
                }
                await waitForMap.mapRest()
                guard !Task.isCancelled else { return }
            }
#endif
            let result = await PhotoLibrary.image(for: photo.id, pixels: pixels, network: network)
            guard !Task.isCancelled else { return }
            image = result
            failed = result == nil
        }
    }

    private var shown: PlatformImage? {
#if os(macOS)
        image ?? placeholder
#else
        image
#endif
    }
}

/// The photo on the map during a Flyby.
struct PhotoCard: View {
    let photo: Photo
    @Environment(\.timeZone) private var timeZone
    @State private var loaded: PlatformImage?
    @State private var failed = false

    var body: some View {
        let image = loaded ?? cachedViewerPreview(for: photo.id)
        let size = image?.size ?? CGSize(width: 300, height: 202)
        let scale = min(300 / size.width, 202 / size.height)
        Color.black
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFit()
                } else if failed {
                    Image(systemName: "icloud.slash").foregroundStyle(.secondary)
                        .accessibilityLabel("Preview unavailable")
                }
            }
            .frame(width: size.width * scale, height: size.height * scale)
            .clipShape(.rect(cornerRadius: 12))
            .padding(5)
            .glassEffect(.night, in: .rect(cornerRadius: 17))
            .accessibilityLabel(photo.date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: timeZone)))
            .task(id: photo.id) {
                let image = await PhotoLibrary.image(for: photo.id, pixels: 680, network: true)
                guard !Task.isCancelled else { return }
                loaded = image
                failed = image == nil
            }
    }
}
