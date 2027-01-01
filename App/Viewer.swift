import AVKit
import Photos
import MagratheaKit
import SwiftUI
import UniformTypeIdentifiers

/// Holds the last page long enough to return it to the map.
struct ViewerOverlay: View {
    let atlas: Atlas
    @State private var last: Viewing?

    var body: some View {
        ZStack {
            if let viewing = atlas.viewing ?? last {
                PhotoViewer(atlas: atlas, viewing: viewing, isOpen: atlas.viewing != nil)
                    .id(viewing.session)
            }
        }
        .allowsHitTesting(atlas.viewing != nil)
        .onChange(of: atlas.viewing, initial: true) { _, value in
            if let value { last = value }
        }
        .task(id: atlas.viewing == nil) {
            if atlas.viewing == nil {
                try? await Task.sleep(for: .milliseconds(360))
                if !Task.isCancelled { last = nil }
            }
        }
    }
}

private struct PhotoViewer: View {
    let atlas: Atlas
    let viewing: Viewing
    let isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var anchor = ViewerAnchor()
    @State private var pictureAnchor = ViewerAnchor()
    @State private var source: PhotoSource?
    @State private var flightFrame: CGRect?
    @State private var revealed = false
    @State private var flying = false
    @State private var drag = CGSize.zero
    @State private var arrows = false
    @State private var overArrow = false
    @State private var rest: Task<Void, Never>?
    @State private var video: Video?

    private struct Video {
        let id: Photo.ID
        var player: AVPlayer?
        var failed = false
        var progress: Double?
    }

    private var player: AVPlayer? { video?.id == viewing.photo.id ? video?.player : nil }
    private var settle: Animation? { calm ? nil : .smooth(duration: 0.28) }
    /// The flight is of the photo that was clicked, so paging during it goes straight to the pages.
    private var inFlight: Bool { flying && viewing.photo.id == viewing.opened }

    var body: some View {
        // What's left beside the sidebar and under the toolbar is the photo's.
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            GeometryReader { geometry in
                let size = geometry.size
                let area = CGRect(x: insets.leading, y: insets.top, width: max(1, size.width - insets.leading - insets.trailing),
                                  height: max(1, size.height - insets.top - insets.bottom))
                let shown = revealed ? max(0.45, 1 - drag.height / size.height) : 0
                ZStack {
                    Color(nsColor: .windowBackgroundColor).opacity(shown)
                    Color.clear
                        .frame(width: area.width, height: area.height)
                        .background(ViewerEvents(isOpen: isOpen, key: handle, moved: pointerMoved, wheel: routeWheel))
                        .position(x: area.midX, y: area.midY)
                    pages(in: area)
                        .opacity(revealed && !inFlight ? 1 : 0)
                        // Those waiting at either side stay out of sight, and out from under the sidebar.
                        .mask { Rectangle().frame(width: area.width).position(x: area.midX, y: size.height / 2) }
                    if let source, let flightFrame {
                        PhotoFlight(image: source.image, start: flightFrame, end: fit(source.image, in: area),
                                    radius: source.radius, progress: revealed ? 1 : 0)
                            .opacity(inFlight ? 1 : 0)
                    }
                    // The line under the toolbar.
                    Rectangle().fill(Color(nsColor: .separatorColor))
                        .frame(width: area.width, height: 1)
                        .position(x: area.midX, y: area.minY - 0.5)
                        .opacity(shown)
                        .allowsHitTesting(false)
                    controls
                        .frame(width: area.width, height: area.height)
                        .position(x: area.midX, y: area.midY)
                }
                .background(ViewerAnchorView(anchor: anchor))
                .contentShape(.rect)
                .onContinuousHover { phase in
                    guard case .ended = phase else { return }
                    overArrow = false
                    pointerMoved(false)
                }
            }
            .ignoresSafeArea()
        }
        .task(id: isOpen) { await present() }
        .task(id: viewing.photo.id) { await loadVideo() }
        .onDisappear {
            rest?.cancel()
            player?.pause()
        }
        .accessibilityElement(children: .contain)
    }

    private func pages(in area: CGRect) -> some View {
        let index = viewing.position
        let nearby = viewing.photos[max(0, index - 2)..<min(viewing.photos.count, index + 3)]
        let stride = area.width + 20
        return ZStack {
            ForEach(nearby) { photo in
                let active = photo.id == viewing.photo.id
                let distance = (nearby.firstIndex(of: photo) ?? index) - index
                PhotoPage(photo: photo, active: active, playing: active && isOpen, initial: photo.id == viewing.opened ? source?.image : nil,
                          label: photo.date.formatted(style.month(.wide).day().year().hour().minute()),
                          anchor: active ? pictureAnchor : nil,
                          video: active ? player : nil,
                          videoFailed: active && video?.id == photo.id && video?.failed == true,
                          videoProgress: active && video?.id == photo.id ? video?.progress : nil,
                          menu: { viewerMenu(for: photo, atlas) },
                          drag: { delta in updateDrag(delta, stride: stride) },
                          finish: { delta, projected in finishDrag(delta, projected: projected, stride: stride) },
                          close: atlas.closeViewer)
                    .frame(width: area.width, height: area.height)
                    .scaleEffect(active ? max(0.75, 1 - drag.height / 850) : 1)
                    .position(x: pageCenter(photo, distance: distance, in: area) + drag.width,
                              y: area.midY + (active ? drag.height : 0))
                    .allowsHitTesting(active && isOpen && !inFlight)
                    .accessibilityHidden(!active)
                    .transition(.opacity)
            }
        }
        .animation(settle, value: viewing.photo.id)
    }

    private func pageCenter(_ photo: Photo, distance: Int, in area: CGRect) -> CGFloat {
        guard distance != 0 else { return area.midX }
        let imageWidth = cachedViewerPreview(for: photo.id).map { fit($0, in: area).width } ?? area.width
        // Start the next image just beyond the edge, even when it's a narrow portrait.
        let gap = area.width / 2 + imageWidth / 2 + 20 + CGFloat(abs(distance) - 1) * area.width
        return area.midX + (distance < 0 ? -gap : gap)
    }

    /// The arrows, which are there while the pointer's moving over the photo.
    private var controls: some View {
        // VoiceOver and Keyboard Navigation need them there all the time.
        let visible = arrows || voiceOver || NSApp.isFullKeyboardAccessEnabled
        return HStack {
            arrow("Previous Photo", "chevron.left", -1)
            Spacer().allowsHitTesting(false)
            arrow("Next Photo", "chevron.right", 1)
        }
        .opacity(visible && revealed && isOpen && !inFlight && drag == .zero ? 1 : 0)
        .animation(.easeInOut(duration: 0.2), value: visible)
    }

    private func arrow(_ title: LocalizedStringKey, _ symbol: String, _ offset: Int) -> some View {
        Button { step(offset) } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 36, height: 36)
                .contentShape(.circle)
                .glassEffect(.night.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .help(title).accessibilityLabel(title)
        .padding(16)
        .opacity(viewing.neighbor(offset) == nil ? 0 : 1)
        .disabled(viewing.neighbor(offset) == nil)
        .accessibilityHidden(viewing.neighbor(offset) == nil)
        .onHover { over in
            overArrow = over
            pointerMoved(true)
        }
    }

    private var style: Date.FormatStyle { atlas.dateStyle(for: viewing.photo) }

    private func pointerMoved(_ overPhoto: Bool) {
        rest?.cancel()
        guard isOpen, overPhoto || overArrow else { return show(false) }
        show(true)
        guard !overArrow else { return }
        rest = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { show(false) }
        }
    }

    private func show(_ shown: Bool) {
        arrows = shown
        viewerArrowsShown = shown
    }

    private func present() async {
        if isOpen { await Task.yield() }
        guard !Task.isCancelled else { return }
        if !isOpen { player?.pause() }
        let thumbnail = viewing.photo.id == viewing.opened ? viewing.origin?.resolve() : nil
        let zoomed = (pictureAnchor.view as? PhotoScrollView)?.magnification ?? 1
        if !calm, zoomed <= 1.01, !atlas.excluded.contains(viewing.photo.id), let thumbnail,
           let view = anchor.view, view.window?.windowNumber == thumbnail.windowNumber {
            source = thumbnail
            flightFrame = view.convert(thumbnail.frame, from: nil)
            flying = drag == .zero
        }
        if isOpen {
            // Commit the thumbnail at its starting frame before moving it.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
        }
        withAnimation(.smooth(duration: calm || !flying ? 0.18 : 0.31)) {
            revealed = isOpen
            if !isOpen && drag.height > 0 { drag.height += 72 }
        }
        if isOpen {
            try? await Task.sleep(for: .milliseconds(320))
            if !Task.isCancelled { flying = false }
        }
    }

    private func fit(_ image: NSImage, in area: CGRect) -> CGRect {
        let scale = min(area.width / image.size.width, area.height / image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }

    private func updateDrag(_ delta: CGSize, stride: CGFloat) {
        let offset = delta.width < 0 ? 1 : -1
        let atEnd = viewing.neighbor(offset) == nil
        let rubber = delta.width * 0.36 / (1 + abs(delta.width) / stride)
        drag = calm ? .zero : CGSize(width: atEnd ? rubber : min(stride, max(-stride, delta.width)),
                                    height: max(0, delta.height) * 0.72)
    }

    private func finishDrag(_ delta: CGSize, projected: CGSize, stride: CGFloat) {
        if projected.height > 120 && delta.height > 48 {
            atlas.closeViewer()
            return
        }
        let offset = projected.width < 0 ? 1 : -1
        if abs(projected.width) > min(200, stride * 0.20) && abs(delta.width) > 20 {
            step(offset)
        } else {
            withAnimation(settle) { drag = .zero }
        }
    }

    private func step(_ offset: Int) {
        withAnimation(settle) {
            drag = .zero
            atlas.step(offset)
        }
    }

    private func routeWheel(_ event: NSEvent) -> Bool {
        guard isOpen, !inFlight, let picture = pictureAnchor.view as? PhotoScrollView else { return false }
        // The view under the mouse can change mid-swipe, so keep feeding the current page.
        picture.scrollWheel(with: event)
        return true
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard isOpen, event.modifierFlags.isDisjoint(with: [.option, .control]), let window = event.window else { return false }
        // Typing in the sidebar's search field is for the search field.
        if window.firstResponder is NSText { return false }
        if event.modifierFlags.contains(.command) {
            if event.charactersIgnoringModifiers == "c", viewing.photo.kind != .video { copyPhoto(viewing.photo); return true }
            guard viewing.photo.kind != .video, let picture = pictureAnchor.view as? PhotoScrollView else { return false }
            return picture.zoomKey(event.charactersIgnoringModifiers)
        }
        // A clicked video keeps the keys for its controls, but Esc and the arrows still leave it.
        if player != nil, event.keyCode != 53, event.specialKey != .leftArrow, event.specialKey != .rightArrow,
           let responder = window.firstResponder as? NSView,
           sequence(first: responder, next: { $0.superview }).contains(where: { $0 is AVPlayerView }) { return false }
        switch event.specialKey {
        case .leftArrow: step(-1)
        case .rightArrow: step(1)
        default:
            switch event.charactersIgnoringModifiers {
            case "\u{1B}": atlas.closeViewer()
            case " ":
                // With Keyboard Navigation on, Space presses whatever you've tabbed to.
                if NSApp.isFullKeyboardAccessEnabled, let responder = window.firstResponder, responder !== window,
                   !(responder is ViewerEvents.EventView) { return false }
                if let player {
                    if player.timeControlStatus == .paused { player.play() } else { player.pause() }
                } else if viewing.photo.kind != .video { atlas.closeViewer() }
            default: return false
            }
        }
        return true
    }

    private func loadVideo() async {
        video?.player?.pause()
        video = nil
        guard viewing.photo.kind == .video else { return }
        let id = viewing.photo.id
        video = Video(id: id)
        let item = await PhotoLibrary.playerItem(for: id) { value in
            if video?.id == id && video?.player == nil { video?.progress = value }
        }
        guard !Task.isCancelled, video?.id == id else { return }
        if let item { video?.player = AVPlayer(playerItem: item) }
        else { video?.failed = true }
    }
}

/// Tests copy elsewhere, to leave the clipboard alone.
@MainActor var viewerPasteboard = NSPasteboard.general
@MainActor private var copying: Task<Void, Never>?
/// Tests can't see them.
@MainActor private(set) var viewerArrowsShown = false
/// Where the toolbar's menus open from.
@MainActor private let shareAnchor = ViewerAnchor(), moreAnchor = ViewerAnchor()

/// Back, what you're looking at, and what you can do with it, in the window's own toolbar.
struct ViewerToolbar: ToolbarContent {
    let atlas: Atlas
    let viewing: Viewing
    @State private var offline: (id: Photo.ID, name: String)?

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("Back", systemImage: "chevron.left") { atlas.closeViewer() }
                .help("Back to the map")
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .task(id: viewing.photo.id) {
                guard atlas.viewerPlace(for: viewing.photo) == nil else { return }
                let photo = viewing.photo
                let name = await Task.detached(priority: .userInitiated) { PlaceNames.name(at: photo.coordinate) }.value
                if !Task.isCancelled { offline = (photo.id, name.text) }
            }
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { sharePhoto(viewing.photo) } label: {
                Label("Share", systemImage: "square.and.arrow.up").background(ViewerAnchorView(anchor: shareAnchor))
            }
            .help("Share")
            Button { popUpMore() } label: {
                Label("More", systemImage: "ellipsis").background(ViewerAnchorView(anchor: moreAnchor))
            }
            .help("More")
        }
    }

    private var place: String? {
        atlas.viewerPlace(for: viewing.photo) ?? (offline?.id == viewing.photo.id ? offline?.name : nil)
    }

    private var date: Date.FormatStyle { atlas.dateStyle(for: viewing.photo).weekday(.wide).month(.wide).day().year() }

    /// The place, or the day if there's nothing to call it.
    private var title: String { place ?? viewing.photo.date.formatted(date) }

    private var detail: String {
        let style = place == nil ? atlas.dateStyle(for: viewing.photo).hour().minute() : date.hour().minute()
        return "\(viewing.photo.date.formatted(style))  ·  \(viewing.position + 1) of \(viewing.photos.count)"
    }

    private func popUpMore() {
        guard let view = moreAnchor.view else { return }
        let menu = viewerMenu(for: viewing.photo, atlas)
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.midX, y: view.bounds.maxY + 12), in: view)
    }
}

@MainActor
private func sharePhoto(_ photo: Photo) {
    guard let view = shareAnchor.view else { return }
    sharingPicker(for: photo).show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
}

@MainActor
private func copyPhoto(_ photo: Photo) {
    copying?.cancel()
    let pasteboard = viewerPasteboard, count = pasteboard.changeCount
    copying = Task {
        let image = await PhotoLibrary.fullImage(for: photo.id)
        // It may have to come from iCloud. Don't replace something copied since.
        guard !Task.isCancelled, pasteboard.changeCount == count else { return }
        guard let image else { NSSound.beep(); return }
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }
}

@MainActor
private func viewerMenu(for photo: Photo, _ atlas: Atlas) -> NSMenu {
    let menu = NSMenu()
    menu.addItem(sharingPicker(for: photo).standardShareMenuItem)
    if photo.kind != .video {
        let item = ViewerMenuItem("Copy", symbol: "doc.on.doc") { copyPhoto(photo) }
        item.keyEquivalent = "c"
        menu.addItem(item)
    }
    menu.addItem(.separator())
    menu.addItem(ViewerMenuItem("Show on Map", symbol: "map") { atlas.closeViewer(); atlas.focus(photo) })
    menu.addItem(ViewerMenuItem("Play This Day", symbol: "play") {
        atlas.closeViewer()
        Task { await atlas.playDay(photo.date, at: photo.coordinate) }
    })
    menu.addItem(.separator())
    menu.addItem(ViewerMenuItem("Hide from Magrathea", symbol: "eye.slash") { atlas.exclude(photo) })
    return menu
}

/// The menu shows the picture you're sharing, from what's already loaded.
@MainActor
private func sharingPicker(for photo: Photo) -> NSSharingServicePicker {
    let title = photo.kind == .video ? String(localized: "Video") : String(localized: "Photo")
    return NSSharingServicePicker(items: [NSPreviewRepresentingActivityItem(item: sharingItem(for: photo), title: title,
                                                                            image: cachedViewerPreview(for: photo.id), icon: nil)])
}

/// Resolve only after a sharing service asks. Opening a menu shouldn't download a movie.
@MainActor
func sharingItem(for photo: Photo) -> NSItemProvider {
    let item = NSItemProvider()
    let id = photo.id
    if photo.kind == .video {
        item.suggestedName = "Video"
        item.registerFileRepresentation(for: .quickTimeMovie, visibility: .all, openInPlace: false) { finish in
            let progress = Progress(totalUnitCount: 1)
            let task = Task {
                let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).mov")
                // Whoever asked has its own copy by the time `finish` returns.
                defer { try? FileManager.default.removeItem(at: url) }
                do {
                    try await PhotoLibrary.exportVideo(for: id, to: url)
                    finish(url, false, nil)
                } catch { finish(nil, false, error) }
                progress.completedUnitCount = 1
            }
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
    } else {
        item.suggestedName = "Photo"
        item.registerDataRepresentation(for: .jpeg) { finish in
            let progress = Progress(totalUnitCount: 1)
            let task = Task {
                if let data = await PhotoLibrary.imageData(for: id), let jpeg = await jpeg(data) { finish(jpeg, nil) }
                else { finish(nil, CocoaError(.fileReadUnknown)) }
                progress.completedUnitCount = 1
            }
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
    }
    return item
}

/// JPEG opens anywhere. One that already is goes as it is; others keep their date, place and orientation.
private func jpeg(_ data: Data) async -> Data? {
    await Task.detached(priority: .userInitiated) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if CGImageSourceGetType(source) as String? == UTType.jpeg.identifier { return data }
        let result = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0,
                                             [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }.value
}

extension Atlas {
    /// Use the place already open, or the local city boundaries. Paging doesn't send locations to Maps.
    func viewerPlace(for photo: Photo) -> String? {
        if let spot = streets.vicinity, spot.photos.contains(photo), let name = streets.place, !name.isEmpty {
            return name
        }
        return streets.catalog.cities.filter { $0.containsForAdventure(photo.coordinate) }.min { $0.area < $1.area }?.title
            ?? PlaceNames.readyName(at: photo.coordinate)?.text
    }
}

private struct PhotoPage: View {
    let photo: Photo
    let active: Bool
    let playing: Bool
    let initial: NSImage?
    let label: String
    let anchor: ViewerAnchor?
    let video: AVPlayer?
    let videoFailed: Bool
    let videoProgress: Double?
    let menu: () -> NSMenu
    let drag: (CGSize) -> Void
    let finish: (CGSize, CGSize) -> Void
    let close: () -> Void
    @State private var small: NSImage?
    @State private var full: NSImage?
    @State private var live: PHLivePhoto?
    @State private var failed = false
    @State private var loading = false
    @State private var progress: Double?

    private var image: NSImage? {
        full ?? PhotoLibrary.cachedImage(for: photo.id, pixels: 3200) ?? small
            ?? cachedViewerPreview(for: photo.id) ?? initial
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ViewerPicture(image: image, live: playing ? live : nil, active: active, label: label, anchor: anchor, onMenu: menu, onDrag: drag,
                          onFinish: finish, onClose: close)
            if let video { ViewerPlayer(player: video, menu: menu) }
            if active && ((failed && image == nil) || videoFailed) {
                Label(videoFailed ? "This video isn’t available right now." : "This photo isn’t available right now.",
                      systemImage: "icloud.slash")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            } else if active && !failed && (videoProgress != nil && video == nil ||
                                            loading && full == nil && (image == nil || progress != nil)) {
                ProgressView(value: videoProgress ?? progress)
                    .progressViewStyle(.circular).controlSize(.small)
                    .accessibilityLabel("Loading")
                    .padding(12)
            }
        }
        .task(id: playing) {
            guard playing, photo.kind == .live else { live = nil; return }
            // Leave the still in place if playback isn't available.
            let result = await PhotoLibrary.livePhoto(for: photo.id)
            if !Task.isCancelled { live = result }
        }
        .task {
            small = cachedViewerPreview(for: photo.id) ?? initial
            guard PhotoLibrary.cachedImage(for: photo.id, pixels: 680) == nil else { return }
            let preview = await PhotoLibrary.image(for: photo.id, pixels: 680, network: true) { keepPreview($0) }
            if !Task.isCancelled, let preview { keepPreview(preview) }
        }
        .task(id: active) {
            guard active, full == nil else { return }
            if let cached = PhotoLibrary.cachedImage(for: photo.id, pixels: 3200) {
                full = cached
                return
            }
            failed = false
            progress = nil
            let indicator = Task {
                try? await Task.sleep(for: .milliseconds(320))
                if !Task.isCancelled { loading = true }
            }
            let image = await PhotoLibrary.viewerImage(for: photo.id) { preview in
                if full == nil { keepPreview(preview) }
            } progress: { value in
                if full == nil { progress = value }
            }
            indicator.cancel()
            guard !Task.isCancelled else { return }
            loading = false
            full = image
            failed = image == nil
        }
    }

    private func keepPreview(_ preview: NSImage) {
        let size = small?.size ?? .zero
        if max(preview.size.width, preview.size.height) > max(size.width, size.height) { small = preview }
    }
}

private struct ViewerPlayer: NSViewRepresentable {
    let player: AVPlayer
    let menu: () -> NSMenu

    func makeNSView(context: Context) -> AVPlayerView {
        let view = PlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
        (view as? PlayerView)?.onMenu = menu
    }

    private final class PlayerView: AVPlayerView {
        var onMenu: (() -> NSMenu)?
        override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
    }
}

/// The menu owns its action until tracking finishes, even if SwiftUI updates the page.
private final class ViewerMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(_ title: String, symbol: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func invoke() {
        let action = run
        DispatchQueue.main.async { action() }
    }
}
