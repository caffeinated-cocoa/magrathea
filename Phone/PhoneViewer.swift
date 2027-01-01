import AVKit
import MagratheaKit
import SwiftUI

/// A thumbnail on screen, on the map or in the sheet.
@MainActor
protocol Thumbnail: AnyObject {
    var shownPhoto: Photo.ID? { get }
    /// Where it is, if all of it can be seen.
    var source: PhotoSource? { get }
    /// Left empty while its photo is out in the viewer.
    var isAway: Bool { get set }
}

@MainActor
enum Thumbnails {
    private static let all = NSHashTable<AnyObject>.weakObjects()
    private static weak var away: AnyObject?

    static func add(_ thumbnail: any Thumbnail) { all.add(thumbnail) }

    /// The thumbnail of a photo, wherever one is now.
    static func source(of photo: Photo.ID) -> PhotoSource? {
        all.allObjects.lazy.compactMap { $0 as? any Thumbnail }.filter { $0.shownPhoto == photo }.compactMap(\.source).first
    }

    /// Empties this one and fills whichever was empty before.
    static func leaveEmpty(_ next: AnyObject?) {
        guard next !== away else { return }
        (away as? any Thumbnail)?.isAway = false
        away = next
        (next as? any Thumbnail)?.isAway = true
    }
}

/// The iPhone's side of the Mac's ViewerThumbnail: a photo you can tap, which the viewer grows out of.
struct ViewerThumbnail<Label: View>: View {
    let photo: Photo
    let pixels: Int
    let radius: CGFloat
    let atlas: Atlas
    let photos: [Photo]
    @ViewBuilder var label: () -> Label
    @State private var anchor = TileAnchor()

    var body: some View {
        Button { [anchor] in
            atlas.view(photo, among: photos, from: PhotoOrigin { anchor.view?.source })
        } label: {
            label().opacity(anchor.away ? 0 : 1)
                .background(Tile(anchor: anchor, photo: photo.id, pixels: pixels, radius: radius))
        }
    }
}

@MainActor @Observable
private final class TileAnchor {
    @ObservationIgnored weak var view: TileView?
    var away = false
}

private struct Tile: UIViewRepresentable {
    let anchor: TileAnchor
    let photo: Photo.ID, pixels: Int, radius: CGFloat

    func makeUIView(context: Context) -> TileView { TileView() }

    func updateUIView(_ view: TileView, context: Context) {
        view.shownPhoto = photo
        view.pixels = pixels
        view.radius = radius
        view.anchor = anchor
        anchor.view = view
    }
}

/// Stands where a thumbnail in the sheet is, so a photo can grow out of it and go back.
private final class TileView: UIView, Thumbnail {
    var shownPhoto: Photo.ID?
    var pixels = 0, radius: CGFloat = 0
    weak var anchor: TileAnchor?
    var isAway = false { didSet { anchor?.away = isAway } }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        Thumbnails.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var source: PhotoSource? {
        guard let window, !bounds.isEmpty, let shownPhoto, let image = PhotoLibrary.cachedImage(for: shownPhoto, pixels: pixels) else { return nil }
        let frame = convert(bounds, to: window)
        var parent = superview
        while let view = parent {
            if view.clipsToBounds, !view.convert(view.bounds, to: window).insetBy(dx: -1, dy: -1).contains(frame) { return nil }
            parent = view.superview
        }
        guard window.bounds.contains(frame) else { return nil }
        return PhotoSource(windowNumber: 0, frame: frame, image: image, radius: radius, thumbnail: self)
    }
}

/// Shows the viewer over everything, sheet and all, while a photo's open. It does its own coming and going, in a
/// window of its own: the sheet under it becomes a card when the phone turns, and the photo stays where it is.
struct ViewerCover: ViewModifier {
    let atlas: Atlas
    let panel: PanelState
    @State private var window: UIWindow?

    func body(content: Content) -> some View {
        content.onChange(of: atlas.viewing?.session, initial: true) { _, session in
            if session != nil { present() }
        }
    }

    private func present() {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let below = scene.keyWindow
        let next = UIWindow(windowScene: scene)
        let screen = UIHostingController(rootView: ViewerScreen(atlas: atlas, panel: panel) {
            AtmosphereView.covered = false
            window?.isHidden = true
            window = nil
            below?.makeKey()
        })
        screen.view.backgroundColor = .clear
        next.rootViewController = screen
        next.overrideUserInterfaceStyle = .dark
        next.accessibilityViewIsModal = true
        next.makeKeyAndVisible()
        window = next
    }
}

/// How the page you're looking at is doing.
@MainActor @Observable
private final class PageStatus {
    var zoomed = false
    var waiting = false
    var failed = false
    var progress: Double?
}

/// A photo filling the screen, as in Photos: swipe for the others, pinch or double-tap to zoom, tap to hide the
/// controls, and drag it down to put it back.
private struct ViewerScreen: View {
    let atlas: Atlas
    let panel: PanelState
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm
    /// Kept while it closes.
    @State private var last: Viewing?
    @State private var status = PageStatus()
    @State private var flight: Flight?
    @State private var flying = false
    @State private var revealed = false
    @State private var chrome = true
    @State private var drag = CGSize.zero
    /// Going somewhere on the map instead of back to the thumbnail.
    @State private var leaving = false

    private struct Flight {
        let source: PhotoSource
        let image: UIImage
        let end: CGRect
        /// How round its corners are at that end.
        var endRadius: CGFloat = 0
    }

    private var viewing: Viewing? { atlas.viewing ?? last }

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let size = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                              height: geometry.size.height + insets.top + insets.bottom)
            ZStack {
                Color.black.opacity(revealed ? faded(in: size) : 0)
                if let viewing {
                    Pager(viewing: viewing, status: status, initial: viewing.origin?.resolve()?.image,
                          // In the page's own points, which shrink along with it.
                          rounding: rounding / shrink(in: size),
                          label: { $0.date.formatted(atlas.dateStyle(for: $0).month(.wide).day().year().hour().minute()) },
                          turned: turned, tapped: { withAnimation(.easeInOut(duration: 0.2)) { chrome.toggle() } },
                          dragged: { drag = calm ? .zero : $0 }, released: release)
                        .scaleEffect(shrink(in: size))
                        .offset(drag)
                        .opacity(revealed && !flying ? 1 : 0)
                    if let flight {
                        PhotoFlight(image: flight.image, start: flight.source.frame, end: flight.end, radius: flight.source.radius,
                                    progress: revealed ? 1 : 0, endRadius: flight.endRadius, rim: flight.source.rim)
                            .opacity(flying ? 1 : 0)
                    }
                    loading.opacity(revealed && !flying ? 1 : 0)
                    if chrome {
                        bar(viewing, top: insets.top)
                            .opacity(revealed && !flying && drag == .zero ? 1 : 0)
                            .allowsHitTesting(atlas.viewing != nil)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .transition(.opacity)
                    }
                }
            }
            .ignoresSafeArea()
            .task { await open(in: size) }
            .onChange(of: atlas.viewing) { _, next in
                if let next { last = next } else { Task { await close(in: size) } }
            }
        }
        .statusBarHidden(revealed && !chrome)
        // The fog rests while it can't be seen.
        .onChange(of: revealed && !flying && drag == .zero) { _, full in AtmosphereView.covered = full }
        .accessibilityAddTraits(.isModal)
        // VoiceOver's two-finger scrub.
        .accessibilityAction(.escape) { atlas.closeViewer() }
    }

    private func turned(to photo: Photo) {
        guard let current = atlas.viewing, let index = current.photos.firstIndex(of: photo) else { return }
        atlas.step(index - current.position)
        if !calm, let next = atlas.viewing { Thumbnails.leaveEmpty(thumbnail(for: next)?.thumbnail) }
    }

    /// Where a photo would go back to: the thumbnail you tapped, or else any other of it that's in sight.
    private func thumbnail(for viewing: Viewing) -> PhotoSource? {
        (viewing.photo.id == viewing.opened ? viewing.origin?.resolve() : nil) ?? Thumbnails.source(of: viewing.photo.id)
    }

    /// The corners round off as you pull it down.
    private var rounding: CGFloat { min(1, max(0, drag.height) / 130) * 22 }

    private func release(_ movement: CGSize, speed: CGFloat) {
        if movement.height > 110 && speed > -200 || movement.height > 20 && speed > 700 {
            atlas.closeViewer()
        } else {
            withAnimation(.smooth(duration: 0.25)) { drag = .zero }
        }
    }

    private func shrink(in size: CGSize) -> CGFloat { max(0.6, 1 - max(0, drag.height) / size.height * 0.7) }
    private func faded(in size: CGSize) -> Double { max(0, 1 - max(0, drag.height) / (size.height * 0.45)) }

    private func fit(_ image: UIImage, in size: CGSize) -> CGRect {
        let scale = min(size.width / image.size.width, size.height / image.size.height)
        let width = image.size.width * scale, height = image.size.height * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func open(in size: CGSize) async {
        guard let viewing = atlas.viewing else { return done() }
        last = viewing
        if !calm, let source = viewing.origin?.resolve() {
            flight = Flight(source: source, image: source.image, end: fit(source.image, in: size))
            flying = true
        }
        // Commit the thumbnail where it is before moving it.
        try? await Task.sleep(for: .milliseconds(30))
        guard atlas.viewing != nil else { return }
        if let flight { Thumbnails.leaveEmpty(flight.source.thumbnail) }
        withAnimation(.smooth(duration: flying ? 0.32 : 0.2)) { revealed = true }
        try? await Task.sleep(for: .milliseconds(340))
        if atlas.viewing != nil { flying = false }
    }

    private func close(in size: CGSize) async {
        var back: PhotoSource?
        if !calm, !leaving, !status.zoomed, let last, !atlas.excluded.contains(last.photo.id) {
            back = thumbnail(for: last)
        }
        Thumbnails.leaveEmpty(back?.thumbnail)
        if let back, let last {
            let image = cachedViewerPreview(for: last.photo.id) ?? back.image
            // From wherever you've dragged it to.
            let full = fit(image, in: size), scale = shrink(in: size)
            let shown = CGRect(x: size.width / 2 + (full.minX - size.width / 2) * scale + drag.width,
                               y: size.height / 2 + (full.minY - size.height / 2) * scale + drag.height,
                               width: full.width * scale, height: full.height * scale)
            flight = Flight(source: back, image: image, end: shown, endRadius: rounding)
            flying = true
            try? await Task.sleep(for: .milliseconds(30))
            withAnimation(.smooth(duration: 0.3)) { revealed = false }
        } else {
            withAnimation(.smooth(duration: 0.22)) {
                revealed = false
                if drag.height > 0 { drag.height += 80 }
            }
        }
        try? await Task.sleep(for: .milliseconds(320))
        Thumbnails.leaveEmpty(nil)
        done()
    }

    @ViewBuilder
    private var loading: some View {
        if status.failed {
            Label(viewing?.photo.kind == .video ? "This video isn’t available right now." : "This photo isn’t available right now.",
                  systemImage: "icloud.slash")
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
        } else if status.waiting || status.progress != nil {
            Group {
                if let progress = status.progress {
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 3)
                        Circle().trim(from: 0, to: max(0.03, progress)).stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 22, height: 22)
                } else {
                    ProgressView()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .allowsHitTesting(false)
        }
    }

    private func bar(_ viewing: Viewing, top: CGFloat) -> some View {
        let style = atlas.dateStyle(for: viewing.photo), photo = viewing.photo
        return HStack(spacing: 8) {
            Button { atlas.closeViewer() } label: { icon("chevron.left") }
                .accessibilityLabel("Back")
            VStack(spacing: 1) {
                Text(photo.date, format: style.weekday(.wide).month(.wide).day().year()).font(.headline)
                HStack(spacing: 6) {
                    Text(photo.date, format: style.hour().minute())
                    Text("·").accessibilityHidden(true)
                    Text("\(viewing.position + 1) of \(viewing.photos.count)").monospacedDigit()
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("Viewer date")
            Menu {
                Button("Show on Map", systemImage: "map") {
                    goToMap()
                    atlas.focus(photo)
                }
                Button("Play This Day", systemImage: "play") {
                    goToMap()
                    Task { await atlas.playDay(photo.date, at: photo.coordinate) }
                }
                Divider()
                Button("Hide from Magrathea", systemImage: "eye.slash") { atlas.exclude(photo) }
            } label: { icon("ellipsis") }
                .accessibilityLabel("More")
        }
        .foregroundStyle(.white)
        // Like any bar, it only grows so far.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 16)
        // Sideways there's nothing above it, so it needs some room of its own.
        .padding(.top, max(top + 2, 12))
        .background(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: top + 90)
                .allowsHitTesting(false)
        }
    }

    private func goToMap() {
        leaving = true
        panel.toMap()
        atlas.closeViewer()
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .glassEffect(.night.interactive(), in: .circle)
    }
}

/// UIKit's own paging and zooming, which feel as they do in Photos.
private struct Pager: UIViewControllerRepresentable {
    let viewing: Viewing
    let status: PageStatus
    let initial: UIImage?
    let rounding: CGFloat
    let label: (Photo) -> String
    let turned: (Photo) -> Void
    let tapped: () -> Void
    let dragged: (CGSize) -> Void
    let released: (CGSize, CGFloat) -> Void

    func makeUIViewController(context: Context) -> PagerController { PagerController(status: status, opened: viewing.opened, initial: initial) }

    func updateUIViewController(_ pager: PagerController, context: Context) {
        pager.label = label
        pager.turned = turned
        pager.tapped = tapped
        pager.dragged = dragged
        pager.released = released
        pager.show(viewing)
        pager.round(rounding)
    }
}

private final class PagerController: UIPageViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    var label: (Photo) -> String = { _ in "" }
    var turned: (Photo) -> Void = { _ in }
    var tapped: () -> Void = {}
    var dragged: (CGSize) -> Void = { _ in }
    var released: (CGSize, CGFloat) -> Void = { _, _ in }
    private var photos: [Photo] = []
    private let status: PageStatus
    private let opened: Photo.ID
    /// The thumbnail you tapped, to show until there's something better.
    private let initial: UIImage?
    private weak var current: PageController?

    init(status: PageStatus, opened: Photo.ID, initial: UIImage?) {
        self.status = status
        self.opened = opened
        self.initial = initial
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 24])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dataSource = self
        delegate = self
        let double = UITapGestureRecognizer(target: self, action: #selector(zoom(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tap))
        single.require(toFail: double)
        let pull = UIPanGestureRecognizer(target: self, action: #selector(pull(_:)))
        pull.maximumNumberOfTouches = 1
        for recognizer in [double, single, pull] {
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }
    }

    func round(_ radius: CGFloat) { current?.round(radius) }

    func show(_ viewing: Viewing) {
        let changed = photos != viewing.photos
        photos = viewing.photos
        if let current, current.photo.id == viewing.photo.id {
            // The rest of the day turned up, so it has new neighbors. This makes it ask again.
            if changed {
                dataSource = nil
                dataSource = self
            }
            return
        }
        let page = page(viewing.photo)
        setViewControllers([page], direction: .forward, animated: false)
        activate(page)
    }

    private func page(_ photo: Photo) -> PageController {
        PageController(photo: photo, label: label(photo), initial: photo.id == opened ? initial : nil)
    }

    private func neighbor(of controller: UIViewController, _ offset: Int) -> UIViewController? {
        guard let shown = (controller as? PageController)?.photo, let index = photos.firstIndex(of: shown),
              photos.indices.contains(index + offset) else { return nil }
        return page(photos[index + offset])
    }

    private func activate(_ page: PageController) {
        guard page !== current else { return }
        current?.deactivate()
        current = page
        status.zoomed = false
        status.waiting = false
        status.failed = false
        status.progress = nil
        page.activate(status)
    }

    func pageViewController(_: UIPageViewController, viewControllerBefore controller: UIViewController) -> UIViewController? { neighbor(of: controller, -1) }
    func pageViewController(_: UIPageViewController, viewControllerAfter controller: UIViewController) -> UIViewController? { neighbor(of: controller, 1) }

    func pageViewController(_: UIPageViewController, didFinishAnimating: Bool, previousViewControllers: [UIViewController], transitionCompleted: Bool) {
        guard transitionCompleted, let page = viewControllers?.first as? PageController else { return }
        activate(page)
        turned(page.photo)
    }

    @objc private func tap() { tapped() }

    @objc private func zoom(_ recognizer: UITapGestureRecognizer) {
        current?.toggleZoom(at: recognizer.location(in: current?.view))
    }

    @objc private func pull(_ recognizer: UIPanGestureRecognizer) {
        // Measured against the window, since what's under your finger moves with it.
        let moved = recognizer.translation(in: view.window)
        switch recognizer.state {
        case .changed: dragged(CGSize(width: moved.x, height: moved.y))
        case .ended: released(CGSize(width: moved.x, height: moved.y), recognizer.velocity(in: view.window).y)
        case .cancelled, .failed: released(.zero, 0)
        default: break
        }
    }

    /// Only a pull downward, on a photo that isn't zoomed, puts it back.
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pull = recognizer as? UIPanGestureRecognizer else { return true }
        let speed = pull.velocity(in: view)
        return speed.y > abs(speed.x) && current?.isZoomed != true
    }

    /// Paging and zooming wait to see that it isn't one.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        recognizer is UIPanGestureRecognizer && other is UIPanGestureRecognizer
    }

    /// Tapping a video also reaches its own controls.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        recognizer is UITapGestureRecognizer && current?.photo.kind == .video
    }
}

private final class PageController: UIViewController, UIScrollViewDelegate {
    let photo: Photo
    private let label: String
    private let scroll = UIScrollView()
    private let picture = UIImageView()
    private var preview: Task<Void, Never>?
    private var best: Task<Void, Never>?
    private var player: AVPlayerViewController?
    private var radius: CGFloat = 0
    private weak var status: PageStatus?
    private var laidOut = CGSize.zero

    init(photo: Photo, label: String, initial: UIImage?) {
        self.photo = photo
        self.label = label
        super.init(nibName: nil, bundle: nil)
        if let image = cachedViewerPreview(for: photo.id) ?? initial { keep(image) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        preview?.cancel()
        best?.cancel()
    }

    var isZoomed: Bool { scroll.zoomScale > 1.01 }

    /// Rounds the photo's corners, or a video's.
    func round(_ next: CGFloat) {
        guard radius != next else { return }
        radius = next
        picture.clipsToBounds = true
        picture.layer.cornerCurve = .continuous
        // Let go without closing, they square up as it settles back.
        UIView.animate(withDuration: next == 0 ? 0.25 : 0) { self.picture.layer.cornerRadius = next }
        guard let player, let box = player.view.superview else { return }
        let mask = CAShapeLayer()
        mask.path = UIBezierPath(roundedRect: player.view.convert(player.videoBounds, to: box), cornerRadius: next).cgPath
        box.layer.mask = next > 0 && !player.videoBounds.isEmpty ? mask : nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.delegate = self
        scroll.maximumZoomScale = 5
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        picture.isAccessibilityElement = true
        picture.accessibilityLabel = label
        picture.accessibilityIdentifier = "Viewer photo"
        picture.accessibilityTraits = .image
        scroll.addSubview(picture)
        view.addSubview(scroll)
        guard PhotoLibrary.cachedImage(for: photo.id, pixels: 680) == nil else { return }
        preview = Task { [weak self, id = photo.id] in
            let image = await PhotoLibrary.image(for: id, pixels: 680, network: true)
            if !Task.isCancelled, let image { self?.keep(image) }
        }
    }

    /// Fetches the whole photo, or the video, once this is the page you're on.
    func activate(_ status: PageStatus) {
        self.status = status
        loadViewIfNeeded()
        if photo.kind == .video { return play() }
        if let cached = PhotoLibrary.cachedImage(for: photo.id, pixels: 3200) { return keep(cached) }
        best = Task { [weak self, id = photo.id] in
            // Often it's here before a spinner is worth showing.
            let spinner = Task {
                try? await Task.sleep(for: .milliseconds(320))
                if !Task.isCancelled { self?.status?.waiting = true }
            }
            let image = await PhotoLibrary.viewerImage(for: id) { small in
                self?.keep(small)
            } progress: { value in
                self?.status?.progress = value
            }
            spinner.cancel()
            guard !Task.isCancelled, let self else { return }
            self.status?.waiting = false
            self.status?.progress = nil
            if let image { self.keep(image) } else { self.status?.failed = self.picture.image == nil }
        }
    }

    func deactivate() {
        status = nil
        best?.cancel()
        scroll.zoomScale = 1
        player?.player?.pause()
    }

    private func play() {
        guard player == nil else { return }
        best = Task { [weak self, id = photo.id] in
            self?.status?.waiting = true
            let item = await PhotoLibrary.playerItem(for: id) { value in self?.status?.progress = value }
            guard !Task.isCancelled, let self else { return }
            self.status?.waiting = false
            self.status?.progress = nil
            guard let item else { self.status?.failed = true; return }
            let player = AVPlayerViewController()
            player.player = AVPlayer(playerItem: item)
            player.allowsPictureInPicturePlayback = false
            player.updatesNowPlayingInfoCenter = false
            player.view.backgroundColor = .clear
            // In a box below the bar, and as far from the bottom, so the video sits where the still was. Filling the
            // screen, it would think it had been presented, and add a close button.
            let box = UIView(frame: self.view.bounds.insetBy(dx: 0, dy: self.view.safeAreaInsets.top + 56))
            box.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            self.view.addSubview(box)
            self.addChild(player)
            player.view.frame = box.bounds
            player.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            box.addSubview(player.view)
            player.didMove(toParent: self)
            self.player = player
        }
    }

    /// Shows the largest version so far.
    private func keep(_ image: UIImage) {
        let old = picture.image?.size ?? .zero
        guard max(image.size.width, image.size.height) > max(old.width, old.height) else { return }
        picture.image = image
        // Only a different shape needs laying out again, which would undo any zoom.
        if old == .zero || abs(image.size.width / image.size.height - old.width / old.height) > 0.01 { fit() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard laidOut != view.bounds.size else { return }
        laidOut = view.bounds.size
        scroll.frame = view.bounds
        fit()
    }

    private func fit() {
        guard let image = picture.image, laidOut.width > 0 else { return }
        scroll.zoomScale = 1
        let scale = min(laidOut.width / image.size.width, laidOut.height / image.size.height)
        picture.frame = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
        scroll.contentSize = picture.frame.size
        center()
    }

    private func center() {
        let x = max(0, (laidOut.width - picture.frame.width) / 2), y = max(0, (laidOut.height - picture.frame.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    /// In far enough to fill the screen, or back out.
    func toggleZoom(at point: CGPoint) {
        guard player == nil, picture.frame.height > 0 else { return }
        let calm = UIAccessibility.isReduceMotionEnabled
        guard !isZoomed else { return scroll.setZoomScale(1, animated: !calm) }
        let scale = min(scroll.maximumZoomScale, max(2.5, laidOut.height / picture.bounds.height, laidOut.width / picture.bounds.width))
        let spot = picture.convert(point, from: view), size = CGSize(width: laidOut.width / scale, height: laidOut.height / scale)
        scroll.zoom(to: CGRect(x: spot.x - size.width / 2, y: spot.y - size.height / 2, width: size.width, height: size.height), animated: !calm)
    }

    func viewForZooming(in _: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_: UIScrollView) {
        center()
        status?.zoomed = isZoomed
    }
}
