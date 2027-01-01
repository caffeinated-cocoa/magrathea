import MagratheaKit
import SwiftUI

/// A photo filling the window, and the others to step through.
struct Viewing: Equatable {
    let session: UUID
    var photo: Photo
    var photos: [Photo]
    let origin: PhotoOrigin?
    let opened: Photo.ID

    var position: Int { photos.firstIndex(of: photo) ?? 0 }

    func neighbor(_ offset: Int) -> Photo? {
        let index = position + offset
        return photos.indices.contains(index) ? photos[index] : nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.photo == rhs.photo && lhs.photos == rhs.photos
    }
}

@MainActor
struct PhotoSource {
    let windowNumber: Int
    let frame: CGRect
    let image: PlatformImage
    let radius: CGFloat
    /// The thumbnail's white rim, if it has one, and the thumbnail itself, so it can be left empty meanwhile.
    var rim: CGFloat = 0
    var thumbnail: AnyObject? = nil
}

/// Kept live so a resized window can return to the thumbnail's new position.
@MainActor
struct PhotoOrigin {
    let resolve: () -> PhotoSource?
}

@MainActor
func cachedViewerPreview(for id: Photo.ID) -> PlatformImage? {
    for pixels in [3200, 1000, 680, 400, 360, 320, 220, 160] {
        if let image = PhotoLibrary.cachedImage(for: id, pixels: pixels) { return image }
    }
    return nil
}

extension Atlas {
    /// Dates read in the time where the photo was taken.
    func dateStyle(for photo: Photo) -> Date.FormatStyle {
        var style = Date.FormatStyle.dateTime
        style.timeZone = timeZone(for: photo)
        return style
    }
}

/// The same image throughout: the thumbnail's crop opens up as the frame expands.
struct PhotoFlight: View, Animatable {
    let image: PlatformImage
    let start: CGRect
    let end: CGRect
    let radius: CGFloat
    var progress: CGFloat
    /// How round the corners are at the far end, and how much white rim there is at the thumbnail's.
    var endRadius: CGFloat = 0
    var rim: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let width = mix(start.width, end.width)
        let height = mix(start.height, end.height)
        let cover = max(start.width / image.size.width, start.height / image.size.height)
        let fit = min(end.width / image.size.width, end.height / image.size.height)
        let scale = mix(cover, fit)
        Image(platformImage: image)
            .resizable()
            .frame(width: image.size.width * scale, height: image.size.height * scale)
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: mix(radius, endRadius)))
            .overlay {
                if rim > 0 {
                    RoundedRectangle(cornerRadius: mix(radius, endRadius) + rim).strokeBorder(.white, lineWidth: rim)
                        .padding(-rim)
                        .opacity(1 - min(1, max(0, progress)))
                }
            }
            .position(x: mix(start.midX, end.midX), y: mix(start.midY, end.midY))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * min(1, max(0, progress)) }
}
