import MagratheaKit
import SwiftUI

@MainActor
final class ViewerAnchor {
    weak var view: NSView?
}

struct ViewerAnchorView: NSViewRepresentable {
    let anchor: ViewerAnchor

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class AnchorView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct ViewerThumbnail<Label: View>: View {
    let photo: Photo
    let pixels: Int
    let radius: CGFloat
    let atlas: Atlas
    let photos: [Photo]
    var open: ((Photo, PhotoOrigin) -> Void)? = nil
    @ViewBuilder var label: () -> Label
    @State private var anchor = ViewerAnchor()

    var body: some View {
        Button { [anchor] in
            let origin = PhotoOrigin { [weak anchor, id = photo.id, pixels, radius] in
                guard let view = anchor?.view, let window = view.window,
                      !view.bounds.isEmpty, view.visibleRect.contains(view.bounds),
                      let image = PhotoLibrary.cachedImage(for: id, pixels: pixels) else { return nil }
                return PhotoSource(windowNumber: window.windowNumber, frame: view.convert(view.bounds, to: nil),
                                   image: image, radius: radius)
            }
            if let open { open(photo, origin) }
            else { atlas.view(photo, among: photos, from: origin) }
        } label: {
            label().background(ViewerAnchorView(anchor: anchor))
        }
    }
}
