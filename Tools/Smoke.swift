// This executable replaces the PhotoKit adapter and uses an isolated, in-memory index.
// It does not request Photos access. See Tools/smoke.sh.
import AVFoundation
import AVKit
import CryptoKit
import ImageIO
import MagratheaKit
import Photos
import MapKit
import SwiftUI

@MainActor
final class PhotoLibrary: PhotoSourceLibrary {
    private static var images: [String: NSImage] = [:]
    static var videoURL: URL?
    static func fullImage(for id: String) async -> NSImage? {
        await image(for: id, pixels: 3200, network: true)
    }
    static func exportVideo(for id: String, to url: URL) async throws {
        guard let videoURL else { throw CocoaError(.fileReadNoSuchFile) }
        try FileManager.default.copyItem(at: videoURL, to: url)
    }
    static var liveRequests: [String] = []
    /// The still and movie of a made-up Live Photo.
    static var liveFiles: [URL] = []
    static func livePhoto(for id: String) async -> PHLivePhoto? {
        liveRequests.append(id)
        return await withCheckedContinuation { continuation in
            // PhotosUI can report the finished photo more than once.
            var waiting: CheckedContinuation<PHLivePhoto?, Never>? = continuation
            _ = PHLivePhoto.request(withResourceFileURLs: liveFiles, placeholderImage: nil, targetSize: .zero,
                                    contentMode: .aspectFit) { photo, info in
                guard info[PHImageResultIsDegradedKey] as? Bool != true else { return }
                waiting?.resume(returning: photo)
                waiting = nil
            }
        }
    }
    /// A PNG, so sharing has something to turn into a JPEG.
    static func imageData(for id: String) async -> Data? {
        guard let cg = await image(for: id, pixels: 3200, network: true)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
    nonisolated static func people(among photos: [Photo.ID]) -> Set<Photo.ID> { [] }
    static var access = PHAuthorizationStatus.authorized
    var status: PHAuthorizationStatus { Self.access }
    static var snapshot: [Photo]?
    func requestAccess() async -> PHAuthorizationStatus { status }
    func observeChanges(_ changed: @escaping @MainActor () -> Void) {}

    func scan(progress: @escaping @MainActor (Int, Int, ArraySlice<Photo>) -> Void) async throws -> ([Photo], [Photo.ID: Float]) {
        if let snapshot = Self.snapshot {
            progress(snapshot.count, snapshot.count, snapshot[...])
            return (snapshot, [:])
        }
        var photos: [Photo] = []
        for i in 0..<85_000 {
            let boston = i >= 80_000
            // Mostly one dense neighborhood, with outings across the city.
            let outing = i % 250 == 0
            let x = Double(i % 350) / 10_000 + (outing ? Double(i / 250 * 37 % 97) / 1_300 - 0.05 : 0)
            let y = Double((i / 350) % 170) / 10_000 + (outing ? Double(i / 250 * 61 % 89) / 1_400 - 0.045 : 0)
            let date = Date(timeIntervalSince1970: 1_300_000_000 + Double(i) * 5_500)
            var place = boston ? (42.345 + y, -71.095 + x) : (37.766 + y, -122.437 + x)
            // A trip to Mexico City, mostly in one area, with single stops far away, in the hills and out of town.
            if i >= 84_000 { place = (19.405 + y * 1.6, -99.18 + x) }
            let stops = [(19.257, -99.103), (19.692, -98.844), (19.209, -99.258), (19.482, -99.118), (37.924, -122.597), (37.464, -122.429)]
            if i >= 84_940 { place = stops[i % stops.count] }
            // Two from a plane window.
            if i >= 84_998 { place = (19.12, -99.05) }
            photos.append(Photo(id: "example-\(i)", date: date, latitude: place.0, longitude: place.1, kind: .image))
        }
        progress(photos.count, photos.count, photos[...])
        return (photos, Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, Float($0 * 7919 % 1000) / 1000) }))
    }

    static func image(for id: String, pixels: Int, network: Bool,
                      preview: (@MainActor (NSImage) -> Void)? = nil) async -> NSImage? {
        while held && pixels == 220 { try? await Task.sleep(for: .milliseconds(20)) }
        if let image = cachedImage(for: id, pixels: pixels) { return image }
        guard id != "viewer-unavailable" else { return nil }
        let variant = variant(for: id)
        let names = ["Sonoma Horizon", "Big Sur Road", "Catalina Shoreline", "Big Sur Aerial", "Catalina Evening", "Catalina Sunset"]
        let ratios = [1.50, 0.65, 1.0, 2.8, 1.25, 1.5]
        let desktop = URL(filePath: "/System/Library/Desktop Pictures")
        let thumbnail = desktop.appending(path: variant == 0 ? ".wallpapers/Sonoma Horizon/Sonoma Horizon.heic"
                                         : ".thumbnails/\(names[variant]).heic")
        let image: NSImage
        if let source = CGImageSourceCreateWithURL(thumbnail as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: variant == 5 ? 140 : min(2400, max(440, pixels))
           ] as CFDictionary) {
            let width = min(Double(cg.width), Double(cg.height) * ratios[variant])
            let height = width / ratios[variant]
            let crop = CGRect(x: (Double(cg.width) - width) / 2, y: (Double(cg.height) - height) / 2, width: width, height: height)
            image = NSImage(cgImage: cg.cropping(to: crop) ?? cg, size: .zero)
        } else {
            image = fallback(id)
        }
        images["\(variant):\(pixels)"] = image
        return image
    }

    /// Keeps thumbnails from arriving, to see a page while it waits for them.
    static var held = false
    static func forget() { images = [:] }
    static func cachedImage(for id: String, pixels: Int) -> NSImage? {
        if let standIn { return standIn }
        return id == "viewer-unavailable" ? nil : images["\(variant(for: id)):\(pixels)"]
    }
    /// Stands in for every photo, for pictures of the worst case behind the sidebar's controls.
    static var standIn: NSImage?

    static func viewerImage(for id: String, preview: @escaping @MainActor (NSImage) -> Void,
                            progress: @escaping @MainActor (Double) -> Void) async -> NSImage? {
        if let image = await image(for: id, pixels: 220, network: false) { preview(image) }
        for fraction in [0.2, 0.55, 0.9] {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return nil }
            progress(fraction)
        }
        return await image(for: id, pixels: 3200, network: true)
    }

    static func playerItem(for id: String, progress: @escaping @MainActor (Double) -> Void) async -> AVPlayerItem? {
        progress(0.3)
        try? await Task.sleep(for: .milliseconds(300))
        return Task.isCancelled ? nil : videoURL.map { AVPlayerItem(url: $0) }
    }

    private static func variant(for id: String) -> Int {
        if let digit = id.last?.wholeNumberValue, id.hasPrefix("viewer-") { return digit % 6 }
        return id.utf8.reduce(0) { ($0 * 31 + Int($1)) % 6 }
    }

    private static func fallback(_ id: String) -> NSImage {
        let hue = CGFloat(id.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }) / 360
        return NSImage(size: CGSize(width: 320, height: hue > 0.5 ? 240 : 400), flipped: false) { rect in
            NSGradient(starting: NSColor(hue: hue, saturation: 0.7, brightness: 0.95, alpha: 1),
                       ending: NSColor(hue: hue + 0.12, saturation: 0.8, brightness: 0.45, alpha: 1))?.draw(in: rect, angle: -80)
            return true
        }
    }
}

/// The standard one says nothing in an optimized build, which this is, so a failure names its line first.
@MainActor private func precondition(_ holds: @autoclosure () -> Bool, _ message: @autoclosure () -> String = "", line: UInt = #line) {
    guard !holds() else { return }
    failed(message(), line: line)
}

@MainActor private var pictureOnFailure: (() -> Void)?

@MainActor private func failed(_ message: String, line: UInt = #line) -> Never {
    pictureOnFailure?()
    print("FAILED at Smoke.swift:\(line). \(message)")
    exit(1)
}

/// Ends a part that got through. Without this line, the script counts it as failed, however it ended.
private func passed() -> Never {
    print("PASSED")
    exit(0)
}

/// A still and a one-second movie that PhotosUI accepts as a Live Photo, so no real one is needed.
private func makeLivePhoto(in folder: URL) async throws -> [URL] {
    let id = UUID().uuidString, still = folder.appending(path: "live.jpg"), movie = folder.appending(path: "live.mov")
    try? FileManager.default.removeItem(at: movie)
    let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor.systemTeal.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
    let destination = CGImageDestinationCreateWithURL(still as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyMakerAppleDictionary: ["17": id]] as CFDictionary)
    CGImageDestinationFinalize(destination)

    let writer = try AVAssetWriter(url: movie, fileType: .mov)
    func item(_ key: String, _ value: NSCopying & NSObjectProtocol, _ type: CFString) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.key = key as NSString
        item.keySpace = .quickTimeMetadata
        item.value = value
        item.dataType = type as String
        return item
    }
    writer.metadata = [item("com.apple.quicktime.content.identifier", id as NSString, kCMMetadataBaseDataType_UTF8)]
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                       AVVideoWidthKey: 640, AVVideoHeightKey: 480])
    let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes:
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB])
    let marker = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
                  kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String]
    var format: CMFormatDescription?
    CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
        metadataSpecifications: [marker] as CFArray, formatDescriptionOut: &format)
    let metadata = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
    let times = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadata)
    writer.add(video)
    writer.add(metadata)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    _ = times.append(AVTimedMetadataGroup(items: [item("com.apple.quicktime.still-image-time", 0 as NSNumber, kCMMetadataBaseDataType_SInt8)],
        timeRange: CMTimeRange(start: CMTime(value: 15, timescale: 30), duration: CMTime(value: 1, timescale: 30))))
    for frame in 0..<30 {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32ARGB, nil, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        memset(CVPixelBufferGetBaseAddress(buffer!), Int32(frame * 8), CVPixelBufferGetDataSize(buffer!))
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
        _ = pixels.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    video.markAsFinished()
    metadata.markAsFinished()
    await writer.finishWriting()
    return [still, movie]
}

/// Inactive windows ignore clicks, and taking focus would interrupt whoever's at the Mac.
private final class FrontWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    /// Esc presses that nothing took before they got here. Key monitors run in no set order, so one of the test's own
    /// could see a press that the app then takes.
    var escapes = 0
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 { escapes += 1 }
        super.sendEvent(event)
    }
}

private final class Frames: NSObject {
    var times: [Double] = []
    @objc func tick() { times.append(CACurrentMediaTime()) }
}

@main @MainActor
struct Smoke {
    static func checkLibrary() async throws {
        let atlas = Atlas(index: try PhotoIndex(path: ":memory:"))
        let photos = (0..<3).map { Photo(id: "change-\($0)", date: .now, latitude: 0, longitude: 0, kind: .image) }
        let point = MKMapPoint(photos[0].coordinate)
        let streets = atlas.streets
        defer { PhotoLibrary.snapshot = nil; PhotoLibrary.access = .authorized }
        func waitForMap(_ count: Int) async throws {
            for _ in 0..<500 {
                if atlas.progress == nil && atlas.mapPhotos.count == count { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            fatalError("Map didn't update")
        }
        PhotoLibrary.snapshot = photos
        atlas.activate()
        try await waitForMap(3)
        for group in [false, true] {
            if group { streets.select(PhotoGroup(photos: photos, center: point, radius: 80)) }
            else { streets.select(around: point, radius: 80) }
            atlas.exclude(photos[0])
            try await waitForMap(2)
            precondition(streets.vicinity?.photos.count == 2, "Hide updates an open place without a street pack")
            atlas.restore()
            try await waitForMap(3)
            precondition(streets.vicinity?.photos.count == 3, "Restore updates an open place")
        }
        atlas.view(photos[0], among: photos)
        PhotoLibrary.snapshot = [photos[1]]
        atlas.refresh()
        try await waitForMap(1)
        precondition(atlas.viewing?.photos == [photos[1]] && atlas.viewing?.photo == photos[1], "Deleted photos left in viewer")
        atlas.closeViewer()
        atlas.flyby.start(photos: [photos[1]], atlas: atlas)
        PhotoLibrary.snapshot = []
        atlas.refresh()
        try await waitForMap(0)
        precondition(!atlas.flyby.isActive, "Deleted slide left in Flyby")
        PhotoLibrary.snapshot = photos
        atlas.refresh()
        try await waitForMap(3)
        PhotoLibrary.snapshot = (0..<7).map { Photo(id: "home-\($0)", date: .now, latitude: 37.774, longitude: -122.428, kind: .image) }
        atlas.refresh()
        try await waitForMap(7)
        let list = CityList()
        await list.findFamiliar(atlas)
        precondition(list.familiar.first?.isHome == true)
        precondition(list.shown(on: nil).first?.items.first?.isHome == true && list.visited.isEmpty,
                     "Home with seven photos is listed but doesn't count as a city")
        let before = streets.reference
        PhotoLibrary.snapshot = (0..<12).map { Photo(id: "new-\($0)", date: .now, latitude: 37.774, longitude: -122.428, kind: .image) }
        atlas.refresh()
        try await waitForMap(12)
        await list.findFamiliar(atlas)
        precondition(streets.reference > before && streets.lights?.dots.items.first?.power != nil, "Photos taken since launch light up immediately")
        // The list starts with the cities with plenty of photos. The rest are one click away.
        func taken(_ count: Int, _ id: String, _ latitude: Double, _ longitude: Double, daysAgo: Double) -> [Photo] {
            (0..<count).map { Photo(id: "\(id)-\($0)", date: .now.addingTimeInterval(-86_400 * daysAgo - Double($0)), latitude: latitude, longitude: longitude, kind: .image) }
        }
        // Home is where there are photos on the most days, so SF has two, or it'd be a tie.
        PhotoLibrary.snapshot = taken(29, "sf", 37.774, -122.428, daysAgo: 1) + taken(1, "sf-before", 37.774, -122.428, daysAgo: 20)
            + taken(12, "boston", 42.355, -71.065, daysAgo: 100)
            + taken(8, "chicago", 41.885, -87.63, daysAgo: 2)
        atlas.refresh()
        try await waitForMap(50)
        await list.findFamiliar(atlas)
        func shown(on city: City? = nil) -> Set<City.ID> { Set(list.shown(on: city).flatMap(\.items).map(\.id)) }
        let chicago = streets.catalog.cities.first { $0.id == "Chicago" }!
        precondition(shown() == ["SanFrancisco"] && list.hasMinor(atlas), "A city with under 20 photos waits for View All: \(shown())")
        list.showAll(true, atlas)
        precondition(shown() == ["SanFrancisco", "Boston", "Chicago"], "View All lists those with more than 5: \(shown())")
        streets.window = .month
        list.arrange(atlas)
        precondition(shown() == ["SanFrancisco", "Chicago"], "View All keeps to the time range: \(shown())")
        list.showAll(false, atlas)
        precondition(shown() == ["SanFrancisco"] && list.hasMinor(atlas))
        streets.locate(chicago.bounds, preferred: chicago)
        list.arrange(atlas)
        precondition(shown(on: chicago) == ["SanFrancisco", "Chicago"], "The city on the map is always there: \(shown(on: chicago))")
        streets.window = .lifetime
        streets.select(around: MKMapPoint(atlas.mapPhotos[0].coordinate), radius: 80)
        PhotoLibrary.access = .denied
        atlas.activate()
        await list.findFamiliar(atlas)
        precondition(list.familiar.isEmpty && list.sections.isEmpty && list.trips.isEmpty)
        precondition(streets.vicinity == nil && streets.lights?.cities.isEmpty != false, "Access revoked with a place open")
    }

    static func checkLocations() {
        let photos = (0..<30).map { Photo(id: "\($0)", date: Date(timeIntervalSince1970: Double($0) * 100),
                                         latitude: 0, longitude: 0, kind: .image) }
        let shots = PhotoClusters.Shots(photos)
        let found = PhotoClusters.make(shots, reach: 1_000, since: nil)
        precondition(found.count == 1 && found[0].photos.count == photos.count, "A group includes every photo at the same coordinates")
        precondition(PhotoClusters.make(shots, reach: 1_000, since: photos[20].date).first?.cover == photos[20],
                     "An older favorite can't hide the best photo in range")
    }

    /// A leg between stops only shows when lines join it to a home, and a long one shows like any other line.
    static func checkTripLegs() {
        func at(_ latitude: Double, _ longitude: Double) -> MKMapPoint { MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) }
        func span(_ day: Int) -> DateInterval { DateInterval(start: Date(timeIntervalSince1970: Double(day) * 86_400), duration: 3 * 86_400) }
        let home = at(37.77, -122.42), oslo = at(59.91, 10.75), dubai = at(25.20, 55.27), doha = at(25.29, 51.53)
        let tokyo = at(35.68, 139.69), seoul = at(37.57, 126.98)
        let journeys = [
            TripJourney(id: span(1), home: home, homeName: "Home", places: [(name: "Oslo", point: oslo), (name: "Dubai", point: dubai), (name: "Doha", point: doha)], photos: [40, 30, 20]),
            TripJourney(id: span(20), home: home, homeName: "Home", places: [(name: "Oslo", point: oslo)], photos: [25]),
            // Nothing from home: a trip to two places in Asia, which only shows if something joins it to a home.
            TripJourney(id: span(40), home: tokyo, places: [(name: "Seoul", point: seoul)], photos: [12], fromHome: false),
        ]
        let network = TripNetwork(journeys, scale: 1_240 / MKMapSize.world.width)
        let shown = network.edges.values.filter(\.isMain)
        var joined = Set(network.nodes.filter { $0.value.isHome }.map(\.key)), grew = true
        while grew {
            grew = false
            for edge in shown where joined.contains(edge.from) != joined.contains(edge.to) {
                joined.formUnion([edge.from, edge.to])
                grew = true
            }
        }
        precondition(shown.allSatisfy { joined.contains($0.from) && joined.contains($0.to) }, "A leg shows without a line to a home")
        func edge(_ a: MKMapPoint, _ b: MKMapPoint) -> TripNetwork.Edge? {
            let ends = [network.hosts[.init(a)] ?? .init(a), network.hosts[.init(b)] ?? .init(b)]
            return network.edges.values.first { ends.contains($0.from) && ends.contains($0.to) }
        }
        precondition(edge(oslo, dubai)?.isMain == true, "Oslo to Dubai is a long leg, and should show like any other line")
        precondition(edge(tokyo, seoul)?.isMain != true, "Seoul's leg joins no home, and shouldn't show")
    }

    /// Every bundled map must decode as sound, city-sized geometry. Reading them all takes a while and they rarely
    /// change, so the ones that passed are remembered by checksum, until what reads them changes. `--all` reads every one.
    static func checkMaps() {
        final class Tally: @unchecked Sendable {
            let lock = NSLock()
            var sound: Set<String> = [], failures: [String] = [], read = 0
            func note(_ change: (Tally) -> Void) { lock.withLock { change(self) } }
        }
        let cities = CityCatalog().cities
        let record = URL(filePath: ".build/maps.passed")
        let reader = ProcessInfo.processInfo.environment["MAPS_READER"] ?? ""
        let lines = (try? String(contentsOf: record, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        let known = CommandLine.arguments.contains("--all") || lines.first != reader ? [] : Set(lines.dropFirst())
        let tally = Tally(), queue = OperationQueue()
        // A few at a time: the big ones take a lot of memory.
        queue.maxConcurrentOperationCount = 4
        for city in cities {
            let title = city.title, file = city.fileURL!
            queue.addOperation {
                do {
                    let sum = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
                    if !known.contains(sum) {
                        tally.note { $0.read += 1 }
                        _ = try CityCatalog.validate(file)
                    }
                    tally.note { $0.sound.insert(sum) }
                } catch {
                    tally.note { $0.failures.append("\(title): \(error)") }
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        try? ([reader] + tally.sound.sorted()).joined(separator: "\n").write(to: record, atomically: true, encoding: .utf8)
        print("\(cities.count) maps: read \(tally.read), \(cities.count - tally.read) unchanged since they passed.")
        for failure in tally.failures.sorted() { print("FAILED. \(failure)") }
        precondition(!cities.isEmpty && tally.failures.isEmpty, "\(tally.failures.count) of \(cities.count) maps are unsound")
    }

    static func main() throws {
        let started = ContinuousClock.now
        checkLocations()
        setvbuf(stdout, nil, _IONBF, 0)
        /// Each part of the test runs by itself, from a clean start. See Tools/smoke.sh.
        func runs(_ part: String) -> Bool { CommandLine.arguments.contains("--\(part)") }
        // These need no window.
        if runs("fog") { try FogCheck.run(); passed() }
        if runs("maps") { checkMaps(); passed() }
        let app = NSApplication.shared
        if runs("library") {
            Task { @MainActor in
                try! await checkLibrary()
                passed()
            }
            app.run()
        }
        app.appearance = NSAppearance(named: .darkAqua)
        let adventureOnly = CommandLine.arguments.contains("--adventures")
        let welcomeOnly = runs("welcome") || runs("again")
        if welcomeOnly { PhotoLibrary.access = .notDetermined }
        for key in ["fogRange", "excluded", "cityPhotos", "opening", "collapsedSections"] { UserDefaults.standard.removeObject(forKey: key) }
        if runs("again") { Opening.region = .init(center: .init(latitude: 33, longitude: -95), span: .init(latitudeDelta: 34, longitudeDelta: 75)) }
        let catalog = try adventureOnly ? makeAdventures() : nil
        let index = try PhotoIndex(path: ":memory:")
        let atlas = Atlas(index: index, catalog: catalog)
        let minimumSize = CGSize(width: 1_000, height: 640)
        let initialSize = welcomeOnly ? minimumSize : CGSize(width: 1240, height: 810)
        let minimum = adventureOnly ? CGSize(width: minimumSize.width, height: minimumSize.height - 52) : initialSize
        let host = NSHostingController(rootView: Explorer(atlas: atlas)
            .frame(minWidth: minimum.width, maxWidth: adventureOnly ? nil : initialSize.width,
                   minHeight: minimum.height, maxHeight: adventureOnly ? nil : initialSize.height))
        let window = FrontWindow(contentViewController: host)
        window.title = "Magrathea · Synthetic library"
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.setContentSize(initialSize)
        // The screen lock gives the test a turn. Put the map in front without taking keyboard focus.
        window.orderFrontRegardless()
        let wantsPictures = CommandLine.arguments.contains("--capture")
        if wantsPictures { try FileManager.default.createDirectory(atPath: ".build/one-panel", withIntermediateDirectories: true) }
        func capture(of shown: NSWindow? = nil, always: Bool = false) -> CGImage? {
            guard always || wantsPictures else { return nil }
            // The window server's picture includes annotation views and Metal. An app may always capture its own windows.
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else { return nil }
            return unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32((shown ?? window).windowNumber), 1)?.takeRetainedValue()
        }
        func snapshot(_ name: String, of shown: NSWindow? = nil, always: Bool = false) {
            guard let image = capture(of: shown, always: always) else { return }
            save(image, as: name)
        }
        func save(_ image: CGImage, as name: String) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: ".build/\(name).png"))
        }
        let part = CommandLine.arguments.dropFirst().first { $0.hasPrefix("--") && $0 != "--capture" }?.dropFirst(2) ?? "smoke"
        pictureOnFailure = { snapshot("Smoke-\(part)-failure", always: true) }
        /// Average change in brightness across the map, out of 255.
        func difference(_ a: CGImage, _ b: CGImage) -> Double {
            func small(_ image: CGImage) -> [UInt8] {
                var pixels = [UInt8](repeating: 0, count: 200 * 140)
                let context = CGContext(data: &pixels, width: 200, height: 140, bitsPerComponent: 8, bytesPerRow: 200,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 140))
                return pixels
            }
            return zip(small(a), small(b)).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(200 * 140)
        }
        func mapView() -> MKMapView? {
            func find(_ view: NSView) -> MKMapView? { view as? MKMapView ?? view.subviews.lazy.compactMap(find).first }
            return find(host.view)
        }
        func searchField(_ view: NSView) -> NSSearchField? {
            view as? NSSearchField ?? view.subviews.lazy.compactMap(searchField).first
        }
        func describe() -> String {
            guard let map = mapView() else { return "No map view" }
            return "Map \(map.bounds.size), \(map.annotations.count) annotations, \(map.overlays.count) overlays, span \(map.region.span.latitudeDelta), window visible: \(window.occlusionState.contains(.visible))"
        }
        let streets = atlas.streets
        func wait(_ what: String, line: UInt = #line, _ ready: () -> Bool) async {
            let start = Date()
            while !ready() {
                if let error = atlas.problem ?? streets.error { failed("\(what): \(error)", line: line) }
                if Date().timeIntervalSince(start) > 30 { failed("Timed out: \(what). \(describe())", line: line) }
                try? await Task.sleep(for: .milliseconds(20))
            }
            print("\(what): \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
        }
        // Captures leave out annotation views, so count the thumbnails on the map itself.
        func thumbnails() -> Int {
            guard let map = mapView() else { return 0 }
            return map.annotations.filter { map.view(for: $0)?.image != nil }.count
        }
        /// What Trips draws now: how much ink its lines have, how long they are drawn, and how many dots and growing ends there
        /// are. A line that fades keeps its length, and one that draws back or out doesn't.
        func drawnLines() -> (ink: Double, length: Double, lights: Int)? {
            guard let view = (mapView()?.delegate as? PhotoMap.Coordinator)?.overviewView,
                  let canvas = view.subviews.compactMap({ $0 as? TripLinesView }).first, let content = canvas.content else { return nil }
            let (pieces, lights) = content()
            let length = pieces.reduce(0.0) { $0 + hypot(Double($1.b.x - $1.a.x), Double($1.b.y - $1.a.y)) }
            return (pieces.reduce(0) { $0 + Double($1.from + $1.to) / 2 }, length, lights.count)
        }
        /// Where Trips draws its dots and line pieces, in map points, so a zoom can be checked against what was there before.
        @MainActor func tripsDrawing() -> (dots: [MKMapPoint], pieces: [(MKMapPoint, MKMapPoint)], scale: Double)? {
            guard let map = mapView(), let view = (map.delegate as? PhotoMap.Coordinator)?.overviewView,
                  let canvas = view.subviews.compactMap({ $0 as? TripLinesView }).first, let content = canvas.content else { return nil }
            let rect = map.drawnMapRect, scale = view.bounds.width / rect.width
            func point(_ p: SIMD2<Float>) -> MKMapPoint { MKMapPoint(x: rect.minX + Double(p.x) / scale, y: rect.minY + Double(p.y) / scale) }
            let (pieces, lights) = content()
            // A home's dot is a layer of its own, at the top, with its house in it, and its position is flipped to the layer's own up.
            let markers = view.subviews.first { !($0 is TripLinesView) }
            let homes = (markers?.layer?.sublayers ?? []).filter { $0.zPosition == 2_000 && $0.opacity > 0 }
                .map { point(SIMD2(Float($0.position.x), Float(view.bounds.height) - Float($0.position.y))) }
            return (lights.filter { $0.white == 0 }.map { point($0.at) } + homes, pieces.map { (point($0.a), point($0.b)) }, scale)
        }
        func settled(_ city: String) -> Bool {
            streets.city?.id == city && streets.history?.city.id == city && streets.overlay != nil
        }
        func render(_ name: String) async {
            try? await Task.sleep(for: .milliseconds(1800))
            snapshot(name)
        }
        func motion(_ name: String, delays: [Int] = [16, 28, 45, 65]) async {
            guard wantsPictures else { return }
            var frames: [CGImage] = []
            for delay in delays {
                try? await Task.sleep(for: .milliseconds(delay))
                if let image = capture() { frames.append(image) }
            }
            for (i, image) in frames.enumerated() {
                save(image, as: "one-panel/\(name)-\(i + 1)")
            }
        }
        func showSamples() async {
            guard wantsPictures else { return }
            let bright = await PhotoLibrary.image(for: "viewer-0", pixels: 680, network: false)!
            let dark = await PhotoLibrary.image(for: "viewer-4", pixels: 680, network: false)!
            func rings(over image: NSImage, brightness: Double) -> some View {
                HStack(spacing: 20) {
                    ForEach([0, 0.04, 0.53, 1, 0.004], id: \.self) { CityPageRing(fraction: $0) }
                }
                .padding(.horizontal, 22).padding(.vertical, 24)
                .background(alignment: .top) {
                    Color.clear.overlay {
                        Image(nsImage: image).resizable().scaledToFill().brightness(brightness)
                    }
                    .frame(height: 80)
                    .clipped()
                }
            }
            let gallery = VStack(spacing: 0) {
                rings(over: bright, brightness: 0.12)
                rings(over: dark, brightness: -0.19)
            }
            .background(Color(red: 0.16, green: 0.18, blue: 0.25))
            await picture(gallery, as: "12-ring")
        }
        func picture(_ view: some View, as name: String) async {
            let shown = NSWindow(contentViewController: NSHostingController(rootView: view))
            shown.styleMask = [.borderless]
            shown.center()
            shown.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(1))
            snapshot("one-panel/\(name)", of: shown)
            shown.close()
        }
        /// Zooms in from Earth the way a trackpad does, around what's under the pointer and in a few goes.
        func pinchIn(on city: City) async {
            let map = mapView()!, coordinator = map.delegate as! PhotoMap.Coordinator
            let spot = MKMapPoint(city.region.center), pointer = map.convert(city.region.center, toPointTo: map)
            func pinch(to width: Double) async {
                // The map asks what the last event was.
                let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)!
                app.postEvent(NSEvent(cgEvent: wheel)!, atStart: false)
                try? await Task.sleep(for: .milliseconds(30))
                coordinator.pointerMoved(to: pointer)
                let rect = map.visibleMapRect, scale = width / rect.width
                map.setVisibleMapRect(MKMapRect(x: spot.x - (spot.x - rect.minX) * scale, y: spot.y - (spot.y - rect.minY) * scale,
                                                width: rect.width * scale, height: rect.height * scale), animated: false)
            }
            let world = MKMapSize.world.width
            for degrees in [30.0, 6, 1.4, 0.3] {
                precondition(atlas.sidebarCity == nil && !atlas.hasPanel, "Nothing should open between pinches")
                await pinch(to: degrees / 360 * world)
                try? await Task.sleep(for: .milliseconds(300))
            }
            await wait("Zoom in on a city") { atlas.sidebarCity == city && streets.city == city && !atlas.hasPanel }
            try? await Task.sleep(for: .seconds(1.5))
            let middle = map.convert(city.region.center, toPointTo: map), room = MapRoom(map)!.visible(besidePanel: false)
            precondition(abs(map.safeAreaInsets.left - 303) < 1, "The city page's width: \(map.safeAreaInsets.left)")
            precondition(hypot(middle.x - pointer.x, middle.y - pointer.y) < 3,
                         "The sidebar widening doesn't move the map: \(pointer) to \(middle)")
            guard room.contains(middle), atlas.sidebarCity == city, streets.city == city else {
                failed("Zoomed in to \(middle) in \(room), page \(atlas.sidebarCity?.id ?? "none"), city \(streets.city?.id ?? "none")")
            }
            snapshot("Zoomed-in")
            await pinch(to: 8 / 360 * world)
            await wait("Zoom out past the city") { atlas.sidebarCity == nil && streets.city == nil && !atlas.hasPanel }
            let left = map.visibleMapRect
            try? await Task.sleep(for: .seconds(1.5))
            let after = map.visibleMapRect
            precondition(abs(after.midX - left.midX) < left.width / 100 && abs(after.midY - left.midY) < left.width / 100 &&
                         abs(after.width / left.width - 1) < 0.03, "Zooming out by hand leaves the map there: \(left), then \(after)")
            atlas.openEarth()
            await wait("Frame Earth") { !atlas.isFlying && streets.visits.allSatisfy { atlas.shows($0.city) } }
        }
        /// Quits and opens again, as far as the map can tell. Where to open is known by now, so nothing moves the map there.
        func reopen(beside first: MKMapView) async {
            func find(_ view: NSView) -> MKMapView? { view as? MKMapView ?? view.subviews.lazy.compactMap(find).first }
            let atlas = Atlas(index: index, catalog: catalog)
            let host = NSHostingController(rootView: Explorer(atlas: atlas).frame(width: initialSize.width, height: initialSize.height))
            let window = FrontWindow(contentViewController: host)
            window.isReleasedWhenClosed = false
            window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
            window.setContentSize(initialSize)
            window.orderFrontRegardless()
            await wait("Open again") { atlas.mapPhotos.count == 85_000 && !atlas.streets.visits.isEmpty }
            try? await Task.sleep(for: .seconds(1))
            let map = find(host.view)!, room = MapRoom(map)!.visible(besidePanel: false)
            let middle = map.convert(Opening.region.center, toPointTo: map)
            precondition(atlas.target == nil && atlas.sidebarCity == nil && !atlas.hasPanel, "Nothing should move the map")
            let zoom = map.visibleMapRect.width / first.visibleMapRect.width
            guard abs(middle.x - room.midX) < 5, abs(middle.y - room.midY) < 30, abs(zoom - 1) < 0.03 else {
                failed("Opened again at \(middle) in \(room), \(zoom) times as wide")
            }
            window.close()
        }
        @MainActor func checkAdventures() async {
            await wait("Find the outings") { atlas.adventures.entries?.count == 8 && mapView() != nil && atlas.region != nil }
            func click(_ point: CGPoint) async {
                func event(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                // AppKit's own controls wait for the button to come up before the press returns, so it has to be waiting.
                app.postEvent(event(.leftMouseUp), atStart: false)
                app.sendEvent(event(.leftMouseDown))
                try? await Task.sleep(for: .milliseconds(60))
            }
            let map = mapView()!
            await render("one-panel/01-earth")
            precondition(abs(map.safeAreaInsets.left - 303) < 1, "The list is 295 wide: \(map.safeAreaInsets.left)")
            func subview<View: NSView>(_ kind: View.Type, in view: NSView, where matches: @escaping (View) -> Bool) -> View? {
                if let found = view as? View, matches(found) { return found }
                return view.subviews.lazy.compactMap { subview(kind, in: $0, where: matches) }.first
            }
            atlas.navigate(to: MKCoordinateRegion(center: .init(latitude: 38, longitude: -122.42),
                                                   latitudinalMeters: 125_000, longitudinalMeters: 125_000))
            try? await Task.sleep(for: .seconds(2))
            // The space under the totals is theirs, not what the city's circle left behind.
            let list = subview(NSTableView.self, in: window.contentView!, where: { _ in true })?.enclosingScrollView
            precondition(list!.contentInsets.top < 267, "The list starts right under the totals, not \(list!.contentInsets.top) down")
            await render("Adventure-cities")
            let entry = atlas.adventureList!.first!, other = atlas.adventureList!.first { $0.day.photos[0].id.contains("hike") }!
            atlas.chooseAdventure(other.id)
            // The trace stays put while the fog over the route parts, and sets off once it has.
            let fog = (map.delegate as! PhotoMap.Coordinator).atmosphere!
            func traced() -> Double { subview(AdventureRouteView.self, in: map, where: { _ in true })?.tracedThrough ?? 0 }
            var parting = false, movedWhileParting = false, set = false, began = Date()
            while Date().timeIntervalSince(began) < 8 {
                if fog.isClearing {
                    parting = true
                    if traced() > 0 { movedWhileParting = true }
                } else if traced() > 0 {
                    set = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(15))
            }
            print("Trace: fog parted while it waited \(parting), set off \(set) after \(String(format: "%.2f", Date().timeIntervalSince(began))) s")
            precondition(!movedWhileParting, "The trace moved while the fog was still parting")
            precondition(set, "The trace never set off")
            await wait("Open the other day") { !atlas.isFlying && atlas.adventures.prepared?.day == other.id }
            await render("Adventure-other")
            atlas.chooseAdventure(entry.id)
            precondition(atlas.adventures.day == entry.id, "Picking another day goes straight to it")
            // The camera waits for its thumbnails, so being still isn't being there yet.
            func framed() -> Bool {
                !atlas.isFlying && atlas.adventures.prepared?.day == entry.id && thumbnails() > 0 && entry.day.photos.allSatisfy {
                    let p = map.convert($0.coordinate, toPointTo: map)
                    return p.x > map.safeAreaInsets.left + PlacePanel.width + 8 && p.x < map.bounds.maxX - 30
                }
            }
            await wait("Frame the adventure and show its thumbnails", framed)
            let route = atlas.adventures.route!
            let drawing = subview(AdventureRouteView.self, in: map, where: { _ in true })!
            func checkReveal() {
                guard let head = drawing.tracedThrough else { return }
                let markers = map.annotations.compactMap { $0 as? PhotoMarker }
                let ahead = markers.filter { !AdventureTrace.reached($0.routePlace, through: head) }
                precondition(ahead.allSatisfy { marker in
                    guard let view = map.view(for: marker) else { return true }
                    return view.alphaValue == 0
                }, "No thumbnails ahead of the trace")
                precondition(!map.annotations.contains { ($0 as? RouteEnd)?.isStart == false },
                             "The red marker waits for the end of the trace")
            }
            checkReveal()
            if drawing.tracedThrough != nil {
                let frame = map.visibleMapRect
                map.setVisibleMapRect(frame.insetBy(dx: frame.width * 0.08, dy: frame.height * 0.08), animated: false)
                try? await Task.sleep(for: .milliseconds(260))
                checkReveal()
                map.setVisibleMapRect(frame, animated: false)
                await wait("Return to the framed route", framed)
            }
            precondition(route.ridden.contains(0) && route.ridden.contains(1))
            for photo in entry.day.photos {
                let p = map.convert(photo.coordinate, toPointTo: map)
                precondition(p.x > map.safeAreaInsets.left + PlacePanel.width + 8 && p.x < map.bounds.maxX - 30,
                             "The whole route should land beside the panels: \(p.x) in \(map.bounds.width), inset \(map.safeAreaInsets.left)")
            }
            await render("Adventure-route")
            // Thumbnails keep off the route and off each other.
            func cards() -> [CGRect] {
                map.annotations.compactMap { $0 as? PhotoMarker }.compactMap { map.view(for: $0) }
                    .filter { $0.alphaValue > 0.9 && $0.image != nil }
                    .map { view in
                        let middle = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: map)
                        return CGRect(x: middle.x, y: middle.y, width: 0, height: 0).insetBy(dx: -AdventurePhotos.card / 2, dy: -AdventurePhotos.card / 2)
                    }
            }
            func checkCards(_ what: String) {
                let found = cards(), line = route.line(scale: map.visibleMapRect.width / map.bounds.width)
                let points = line.map { map.convert(MKMapPoint(x: wrappedX($0.x), y: $0.y).coordinate, toPointTo: map) }
                precondition(!found.isEmpty, "\(what): no thumbnails")
                for (i, card) in found.enumerated() {
                    precondition(!found.dropFirst(i + 1).contains { $0.intersects(card) }, "\(what): thumbnails overlap")
                    precondition(!points.contains { card.contains($0) }, "\(what): a thumbnail is on the route")
                }
                print("\(what): \(found.count) thumbnails for \(entry.day.photos.count) photos")
            }
            /// Each thumbnail's line ends on the route as it's drawn now.
            func checkLines(_ what: String) {
                let rect = map.drawnMapRect, scale = map.bounds.width / rect.width
                let line = route.line(scale: 1 / scale).map { rect.point(of: $0, scale: scale) }
                let markers = map.annotations.compactMap { $0 as? PhotoMarker }
                precondition(!markers.isEmpty && markers.allSatisfy { !$0.spots.isEmpty }, "\(what): every thumbnail has a line")
                for marker in markers {
                    let end = PhotoLines.ends(of: marker, in: rect, scale: scale).route
                    let away = zip(line, line.dropFirst()).map { a, b in
                        let way = CGPoint(x: b.x - a.x, y: b.y - a.y), length = way.x * way.x + way.y * way.y
                        let t = length > 0 ? min(1, max(0, ((end.x - a.x) * way.x + (end.y - a.y) * way.y) / length)) : 0
                        return hypot(a.x + way.x * t - end.x, a.y + way.y * t - end.y)
                    }.min()!
                    precondition(away < 1, "\(what): a line ends \(away) from the route")
                }
                let lines = subview(PhotoLines.self, in: map, where: { _ in true })!
                let leaders = lines.layer!.sublayers!.count { $0.shadowPath != nil }
                precondition(leaders == markers.count, "\(what): \(leaders) lines for \(markers.count) thumbnails")
                let photos = map.subviews.firstIndex { $0.subviews.contains { $0 is MKAnnotationView } }!
                precondition(map.subviews.firstIndex(of: lines)! < photos, "\(what): lines go under the photos and the markers")
            }
            checkCards("Around the route")
            checkLines("Around the route")
            // A click goes by where a thumbnail's photo is, so each one has to be drawn there. A map that has stopped
            // drawing leaves them behind, while our own lines carry on.
            await wait("Draw the thumbnails in their places") {
                let views = map.annotations.compactMap { $0 as? PhotoMarker }.compactMap { marker in
                    map.view(for: marker).map { (marker, $0) }
                }.filter { $0.1.alphaValue > 0.9 }
                return !views.isEmpty && views.allSatisfy { marker, view in
                    let drawn = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: map)
                    let meant = map.convert(marker.coordinate, toPointTo: map)
                    return hypot(drawn.x - meant.x, drawn.y - meant.y) < 2
                }
            }
            let markers = map.annotations.compactMap { $0 as? PhotoMarker }
            precondition(markers.allSatisfy { entry.day.photos.contains($0.photo) })
            let view = markers.compactMap { map.view(for: $0) }.first { view in
                view.alphaValue > 0.9 && view.image != nil && view.window != nil
            }!
            let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            await click(point)
            await wait("Open the map thumbnail among the whole day") { atlas.viewing?.photos == entry.day.photos }
            await render("Adventure-viewer")
            /// Pointing at a dot on the route opens its photo beside it.
            func checkDot() async {
                let coordinator = map.delegate as! PhotoMap.Coordinator, lines = coordinator.photoLines!
                let sight = MapRoom(map)!.visible(besidePanel: true)
                // A dot under a thumbnail belongs to the thumbnail.
                let dot = lines.dots.map { map.convert($0, from: lines) }.first { point in
                    sight.contains(point) && lines.photo(at: point) != nil && coordinator.hit(at: point, in: map) == lines.photo(at: point)
                }
                precondition(dot != nil, "No dot in sight to point at, of \(lines.dots.count)")
                let photo = lines.photo(at: dot!)!
                coordinator.pointerMoved(to: dot)
                await wait("Open the dot under the pointer") { coordinator.dotCard != nil }
                let card = coordinator.dotCard!
                let picture = card.subviews.compactMap { $0 as? NSImageView }.first!.frame
                let shown = map.convert(picture.insetBy(dx: PhotoMarker.margin, dy: PhotoMarker.margin), from: card)
                let gap = hypot(max(shown.minX - dot!.x, 0, dot!.x - shown.maxX), max(shown.minY - dot!.y, 0, dot!.y - shown.maxY))
                precondition(card.photo == photo && card.superview === map, "The card should be that dot's")
                precondition(gap > 8 && gap < 30, "The card should be beside its dot, not \(gap) away")
                precondition(sight.contains(shown), "The card should be in sight: \(shown) in \(sight)")
                await render("Adventure-dot")
                // Across to the card and around on it.
                let across = [0.25, 0.5, 0.75, 1].map { part in
                    CGPoint(x: dot!.x + (shown.midX - dot!.x) * part, y: dot!.y + (shown.midY - dot!.y) * part)
                }
                for point in across + [CGPoint(x: shown.minX + 4, y: shown.minY + 4), CGPoint(x: shown.maxX - 4, y: shown.maxY - 4)] {
                    coordinator.pointerMoved(to: point)
                    try? await Task.sleep(for: .milliseconds(120))
                    precondition(coordinator.dotCard === card && card.superview != nil, "The card should stay open with the pointer at \(point)")
                }
                let away = CGPoint(x: sight.maxX - 20, y: sight.minY + 20)
                precondition(!shown.contains(away) && coordinator.hit(at: away, in: map) == nil, "Nothing to leave for at \(away)")
                coordinator.pointerMoved(to: away)
                await wait("Close the dot's card") { coordinator.dotCard == nil && card.superview == nil }
                coordinator.pointerMoved(to: nil)
            }
            func escape() async {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    app.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                 charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
                    try? await Task.sleep(for: .milliseconds(90))
                }
            }
            await escape()
            await wait("Escape to the adventure") { atlas.viewing == nil && atlas.adventures.day == entry.id }
            await wait("Trace reaches the end") { map.annotations.count { $0 is RouteEnd } == 2 }
            await checkDot()
            map.setRegion(MKCoordinateRegion(center: entry.day.photos[2].coordinate, latitudinalMeters: 3_600, longitudinalMeters: 3_600),
                          animated: false)
            await render("Adventure-zoom")
            precondition(atlas.adventures.route?.id == route.id, "Zooming should leave the route alone")
            precondition(drawing.tracedThrough == nil, "Coming back and zooming shouldn't replay the trace")
            checkCards("Up close")
            checkLines("Up close")
            // They hold still while you pan, also at the edges and under the panels.
            func pinned(onScreen: Bool) -> [String: CGPoint] {
                let markers = map.annotations.compactMap { $0 as? PhotoMarker }.filter { !onScreen || map.bounds.contains(map.convert($0.coordinate, toPointTo: map)) }
                return Dictionary(uniqueKeysWithValues: markers.map { ($0.photo.id, CGPoint(x: $0.coordinate.longitude, y: $0.coordinate.latitude)) })
            }
            let before = pinned(onScreen: true)
            var beside = map.region
            beside.center.longitude += beside.span.longitudeDelta * 0.3
            map.setRegion(beside, animated: false)
            try? await Task.sleep(for: .seconds(1.5))
            let after = pinned(onScreen: false)
            precondition(!before.isEmpty && before.allSatisfy { after[$0.key] == $0.value }, "Panning shouldn't move or swap thumbnails")
            checkLines("Panned")
            await render("Adventure-pan")
            await escape()
            await wait("Escape to the list alone") { atlas.adventures.day == nil && atlas.adventures.route == nil }
            precondition(!map.annotations.contains { $0 is RouteEnd }, "The markers go with the route")
            await render("Adventure-restored")

            // Adventures at a place.
            atlas.navigate(to: MKCoordinateRegion(center: entry.day.photos[2].coordinate, latitudinalMeters: 3_000, longitudinalMeters: 3_000))
            try? await Task.sleep(for: .seconds(2))
            streets.select(around: MKMapPoint(entry.day.photos[2].coordinate), radius: 300)
            let place = streets.vicinity!
            precondition(atlas.adventures(at: place).map(\.id) == [entry.id], "The day with photos here: \(atlas.adventures(at: place).map(\.id))")
            await render("Adventure-place")
            func panel() -> NSScrollView? {
                subview(NSScrollView.self, in: window.contentView!, where: {
                    abs($0.frame.width - PlacePanel.width) < 2 && $0.convert($0.bounds, to: nil).minX >= map.safeAreaInsets.left
                })
            }
            func scrolled() -> Double { panel()!.contentView.bounds.minY + panel()!.contentInsets.top }
            func scroll(to offset: Double) async {
                let view = panel()!
                view.contentView.scroll(to: CGPoint(x: 0, y: offset - view.contentInsets.top))
                view.reflectScrolledClipView(view.contentView)
                try? await Task.sleep(for: .milliseconds(600))
            }
            await scroll(to: 160)
            let rest = scrolled()
            precondition(abs(rest - 160) < 2, "The place panel should scroll: \(rest)")
            let left = panel()!.convert(panel()!.bounds, to: nil).minX
            /// Down from the top of the panel, which starts below the toolbar. The scroll view reaches higher than that.
            func inPanel(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: left + x, y: window.frame.height - 8 - y) }
            // Under the photo at the top and the heading.
            await click(inPanel(160, 300 + 58 - rest))
            await wait("Open a day from its place") { atlas.adventures.day == entry.id && atlas.adventureBack != nil }
            await wait("Frame it") { !atlas.isFlying && atlas.adventures.prepared?.day == entry.id }
            await render("Adventure-from-place")
            // Both buttons at the top have to take a click, which the window's toolbar would get if the panel started under it.
            await click(inPanel(27, 27))
            await wait("Back to the place") { atlas.adventures.day == nil && streets.vicinity?.center.x == place.center.x && !atlas.isFlying }
            try? await Task.sleep(for: .seconds(1))
            await wait("Scrolled where it was") { abs(scrolled() - rest) < 3 }
            await render("Adventure-back")

            // Adventures found late don't move what you're looking at.
            let found = atlas.adventures.snapshot
            atlas.adventures.snapshot = nil
            // Somewhere with enough photos to scroll well past the top.
            streets.select(atlas.mapPhotos, titled: "Everywhere", sections: nil)
            try? await Task.sleep(for: .seconds(1))
            await scroll(to: 640)
            try? await Task.sleep(for: .seconds(1))
            let lower = scrolled()
            /// The panel's photos, below the bar at the top.
            func shown() -> CGImage {
                let scale = Double(capture()!.width) / window.frame.width
                return capture()!.cropping(to: CGRect(x: (left + 8) * scale, y: 130 * scale, width: (PlacePanel.width - 16) * scale, height: 560 * scale))!
            }
            let looked = CommandLine.arguments.contains("--capture") ? shown() : nil
            atlas.adventures.snapshot = found
            try? await Task.sleep(for: .seconds(1))
            precondition(lower > 400, "The panel should be scrolled well down: \(lower)")
            if let looked {
                let moved = difference(looked, shown())
                precondition(moved < 2, "Adventures found late shouldn't move the photos: \(moved)")
            }
            await scroll(to: 0)
            await render("Adventure-place-days")
            await scroll(to: 0)
            await click(inPanel(PlacePanel.width - 27, 27))
            await wait("Close the place with its button") { streets.vicinity == nil }

            // A city shows its latest few, and the rest a level deeper.
            let shore = streets.catalog.cities.first { $0.id == "SyntheticShore" }!
            atlas.openEarth()
            await wait("Earth before the city rises") { atlas.sidebarCity == nil && !atlas.isFlying && map.safeAreaInsets.left == 303 }
            try? await Task.sleep(for: .milliseconds(450))
            /// Where a spot of the map is on screen. The sidebar changing shouldn't move it.
            func spot(_ place: CLLocationCoordinate2D) -> CGPoint { map.convert(place, toPointTo: map) }
            func holds(_ place: CLLocationCoordinate2D, _ before: CGPoint, _ what: String) {
                let now = spot(place)
                precondition(hypot(now.x - before.x, now.y - before.y) < 2, "\(what): the map moved from \(before) to \(now)")
            }
            /// The divider, dragged by hand. Distances are from the left of the window.
            func drag(from start: Double, to end: Double) async {
                func event(_ type: NSEvent.EventType, _ x: Double) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: .init(x: x, y: window.frame.height / 2), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                for step in 1...3 { app.postEvent(event(.leftMouseDragged, start + (end - start) * Double(step) / 3), atStart: false) }
                app.postEvent(event(.leftMouseUp, end), atStart: false)
                app.sendEvent(event(.leftMouseDown, start))
                try? await Task.sleep(for: .milliseconds(500))
            }
            var there = CGPoint.zero
            func isOneWidth(_ what: String) {
                precondition(abs(map.safeAreaInsets.left - 303) < 1 && !atlas.sidebarHidden, "\(what): \(map.safeAreaInsets.left)")
            }
            await drag(from: 303, to: 360)
            isOneWidth("The list can't be dragged wider")
            await drag(from: 303, to: 250)
            isOneWidth("Or narrower")
            await drag(from: 303, to: 20)
            print("Dragged toward the window's edge: hidden \(atlas.sidebarHidden), inset \(map.safeAreaInsets.left)")
            if atlas.sidebarHidden {
                withAnimation { atlas.sidebarHidden = false }
                await wait("Show what was dragged shut") { !atlas.sidebarHidden && abs(map.safeAreaInsets.left - 303) < 1 }
                try? await Task.sleep(for: .milliseconds(600))
            }
            // With its photos slow to come, a page is its name until everything can come in at once.
            PhotoLibrary.forget()
            PhotoLibrary.held = true
            atlas.open(shore)
            await wait("The city, without its thumbnails") { !atlas.isFlying && atlas.sidebarCity == shore && streets.cityPage?.isOrdered == true }
            try? await Task.sleep(for: .seconds(1))
            await render("one-panel/city-loading")
            PhotoLibrary.held = false
            await motion("city-arrive", delays: [10, 15, 15, 20, 25, 35, 50, 70, 100, 600])
            atlas.openEarth()
            await wait("Earth again before the city rises") { atlas.sidebarCity == nil && !atlas.isFlying }
            try? await Task.sleep(for: .milliseconds(600))
            atlas.open(shore)
            await motion("city-rise", delays: [8, 30, 45, 45, 55, 70, 90])
            // The sidebar widens a moment after it's asked, which skipping the pictures doesn't give it.
            await wait("Show the city's page") { !atlas.isFlying && atlas.sidebarCity == shore && streets.cityPage?.photos.isEmpty == false && !atlas.hasPanel && abs(map.safeAreaInsets.left - 303) < 1 }
            let days = atlas.adventures(in: shore)
            precondition(days.count == 7 && days.first?.id == other.id, "The city's days: \(days.map(\.id))")
            precondition(Atlas.recentAdventures(days).count == 3)
            let sidebar = map.safeAreaInsets.left
            precondition(abs(sidebar - 303) < 1, "The city page is 295 wide: \(sidebar)")
            await drag(from: 303, to: 270)
            isOneWidth("The city page can't be dragged")
            let page = try! requirePage()
            func requirePage() throws -> NSScrollView {
                guard let view = subview(NSScrollView.self, in: window.contentView!, where: {
                    $0 !== list && abs($0.frame.width - PlacePanel.width) < 2 && $0.convert($0.bounds, to: nil).midX < sidebar
                }) else { throw CocoaError(.coderInvalidValue) }
                return view
            }
            func scrollPage(_ y: Double) {
                page.contentView.scroll(to: CGPoint(x: 0, y: y - page.contentInsets.top))
                page.reflectScrolledClipView(page.contentView)
            }
            func pageOffset() -> Double { page.contentView.bounds.minY + page.contentInsets.top }
            await render("one-panel/02-city")
            scrollPage(312)
            await render("one-panel/03-city-scrolled")
            let cityOffset = pageOffset()
            precondition(cityOffset > 250, "The city page scrolled: \(cityOffset)")
            let camera = map.visibleMapRect
            streets.select(around: MKMapPoint(other.day.photos[2].coordinate), radius: 300)
            await motion("panel-slide")
            await render("one-panel/05-place")
            precondition(streets.vicinity != nil && atlas.sidebarCity == shore && abs(pageOffset() - cityOffset) < 2)
            await click(inPanel(PlacePanel.width - 27, 27))
            await wait("City remains when its place closes") { !atlas.hasPanel && atlas.sidebarCity == shore }
            let now = map.visibleMapRect
            precondition(abs(now.midX - camera.midX) < 1 && abs(now.midY - camera.midY) < 1 &&
                         abs(now.width - camera.width) < 1 && abs(pageOffset() - cityOffset) < 2)
            scrollPage(0)
            try? await Task.sleep(for: .milliseconds(300))
            // Under the city's trips.
            await click(CGPoint(x: sidebar / 2, y: window.frame.height - 558))
            await wait("Adventure from the city") { !atlas.isFlying && atlas.adventures.prepared?.day == other.id }
            await wait("Draw the city's adventure") { map.annotations.count { $0 is RouteEnd } == 2 }
            await render("one-panel/06-adventure")
            await escape()
            await wait("Close only the adventure") { !atlas.hasPanel && atlas.sidebarCity == shore }
            await click(CGPoint(x: sidebar / 2, y: window.frame.height - 706))
            await wait("List all of them") { panel() != nil && atlas.panelList == .city(shore) }
            await render("one-panel/07-all-adventures")
            await click(inPanel(160, 126))
            await wait("Open one of them") { !atlas.isFlying && atlas.adventures.day == other.id && atlas.adventures.prepared?.day == other.id }
            precondition(atlas.sidebarCity == shore && atlas.panelList == .city(shore) && atlas.adventureBack != nil)
            await render("one-panel/08-adventure-from-all")
            let field = searchField(window.contentView!.superview!)!
            window.makeFirstResponder(field)
            await wait("Type in search over an open adventure") { field.currentEditor() != nil }
            let editor = field.currentEditor() as! NSTextView
            let month = other.day.day.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US"),
                                                                 timeZone: other.day.timeZone).month(.wide).year())
            editor.insertText(month, replacementRange: editor.selectedRange())
            await render("one-panel/09-search")
            await escape()
            await wait("Esc clears only search") { field.stringValue.isEmpty && atlas.adventures.day == other.id }
            await click(inPanel(27, 27))
            await wait("Back to all of them") { atlas.adventures.day == nil && atlas.sidebarCity == shore && atlas.panelList == .city(shore) }
            await click(CGPoint(x: sidebar - 31, y: window.frame.height - 35))
            await motion("city-fall", delays: [8, 30, 45, 45, 55, 70, 90])
            await wait("City X closes both") { atlas.sidebarCity == nil && !atlas.hasPanel && streets.city == nil }
            await wait("The list is as wide as the page") { !atlas.isFlying && abs(map.safeAreaInsets.left - 303) < 1 }
            // Arrow keys in the list.
            let table = subview(NSTableView.self, in: window.contentView!, where: { _ in true })!
            window.makeFirstResponder(table)
            func arrow(_ code: UInt16, _ character: String) async {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    app.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: character,
                                                   charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!)
                    try? await Task.sleep(for: .milliseconds(90))
                }
            }
            await arrow(125, "\u{F701}")
            await wait("Arrow down opens the first city") { atlas.sidebarCity != nil && !atlas.isFlying }
            let first = atlas.sidebarCity!
            await arrow(125, "\u{F701}")
            await wait("Arrow down again, the next") { atlas.sidebarCity != nil && atlas.sidebarCity != first && !atlas.isFlying }
            await arrow(126, "\u{F700}")
            await wait("Arrow up, back") { atlas.sidebarCity == first && !atlas.isFlying }
            // Cities, Trips and Adventures are buttons above the list, so there's nothing farther up.
            await escape()
            await wait("Esc back to Earth") { atlas.sidebarCity == nil && !atlas.isFlying }
            window.makeFirstResponder(nil)
            let empty = streets.catalog.cities.first { $0.id == "SyntheticRidge" }!
            atlas.open(empty)
            await wait("A city without a photo") { atlas.sidebarCity == empty && streets.cityPage?.cover == nil && !atlas.isFlying }
            await render("one-panel/04-city-without-photo")
            atlas.open(shore)
            await wait("Back to the city") { atlas.sidebarCity == shore && !atlas.isFlying }
            try? await Task.sleep(for: .seconds(1))
            let center = map.centerCoordinate
            there = spot(center)
            withAnimation { atlas.sidebarHidden = true }
            await motion("sidebar-hide")
            await wait("Hide the sidebar") { map.safeAreaInsets.left < 2 }
            holds(center, there, "Hiding the sidebar")
            await render("one-panel/10-sidebar-hidden")
            withAnimation { atlas.sidebarHidden = false }
            await wait("Show it again") { abs(map.safeAreaInsets.left - 303) < 1 }
            holds(center, there, "Showing the sidebar")
            // The hidden sidebar's X is still in the window, but mustn't take clicks.
            withAnimation { atlas.sidebarHidden = true }
            await wait("Hide it again") { map.safeAreaInsets.left < 2 }
            try? await Task.sleep(for: .milliseconds(600))
            await click(CGPoint(x: sidebar - 31, y: window.frame.height - 35))
            try? await Task.sleep(for: .milliseconds(300))
            precondition(atlas.sidebarCity == shore, "A hidden button took a click")
            await escape()
            await wait("Esc closes the city with the sidebar hidden") { atlas.sidebarCity == nil && !atlas.hasPanel }
            withAnimation { atlas.sidebarHidden = false }
            await wait("Bring the sidebar back") { abs(map.safeAreaInsets.left - atlas.sidebarInset) < 1 && map.safeAreaInsets.left > 200 }
            precondition(abs(map.safeAreaInsets.left - 303) < 1, "Closed while hidden, the list comes back as wide: \(map.safeAreaInsets.left)")
            /// What a double click at an empty spot does, from the top left of the window.
            func doubleClick(_ x: Double, _ y: Double) async -> Bool {
                let frame = window.frame
                for count in [1, 2] {
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        let event = NSEvent.mouseEvent(with: type, location: .init(x: x, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
                        if type == .leftMouseDown { app.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: event.locationInWindow, modifierFlags: [], timestamp: event.timestamp,
                                                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!, atStart: false) }
                        if type == .leftMouseDown { app.sendEvent(event) }
                    }
                }
                try? await Task.sleep(for: .seconds(1))
                let zoomed = window.frame != frame
                if zoomed { window.setFrame(frame, display: true); try? await Task.sleep(for: .seconds(1)) }
                return zoomed
            }
            let onList = await doubleClick(160, 22)
            atlas.open(shore)
            await wait("The city again") { atlas.sidebarCity == shore && !atlas.isFlying }
            try? await Task.sleep(for: .seconds(1))
            let onPage = await doubleClick(160, 22)
            print("Double click at the top of the sidebar zooms the window: list \(onList), city page \(onPage), viewer open \(atlas.viewing != nil)")
            atlas.closeViewer()
            atlas.openEarth()
            await wait("Earth again") { atlas.sidebarCity == nil && !atlas.isFlying }
            window.setContentSize(minimumSize)
            atlas.open(streets.catalog.cities[0])
            await wait("Show the city") { !atlas.isFlying && streets.city != nil && map.safeAreaInsets.left == atlas.sidebarInset }
            try? await Task.sleep(for: .seconds(1.4))
            atlas.chooseAdventure(entry.id)
            await wait("Frame with less room") { !atlas.isFlying && atlas.adventures.route != nil && thumbnails() > 0 }
            precondition(MapRoom(map)!.visible(besidePanel: true).minX == 614)
            precondition(window.frame.size == minimumSize, "Small window: \(window.frame.size)")
            await wait("Draw the adventure in the smallest window") { map.annotations.count { $0 is RouteEnd } == 2 }
            await render("one-panel/11-smallest-window")
            precondition(atlas.sidebarCity == streets.catalog.cities[0], "The sidebar should hold still")
            for photo in entry.day.photos {
                let p = map.convert(photo.coordinate, toPointTo: map)
                precondition(p.x > map.safeAreaInsets.left + PlacePanel.width + 8 && p.x < map.bounds.maxX - 30)
            }
            if ProcessInfo.processInfo.environment["MAGRATHEA_FULL_SCREEN"] == "1" {
                window.collectionBehavior.insert(.fullScreenPrimary)
                window.toggleFullScreen(nil)
                await wait("Enter full screen") { window.styleMask.contains(.fullScreen) }
                try? await Task.sleep(for: .seconds(1))
                atlas.closeAdventure()
                atlas.open(shore)
                await wait("The city in full screen") { atlas.sidebarCity == shore && !atlas.isFlying }
                precondition(abs(map.safeAreaInsets.left - 303) < 1)
                await render("one-panel/21-full-screen-city")
                atlas.view(atlas.streets.cityPage!.photos[0], among: atlas.streets.cityPage!.photos)
                await render("one-panel/22-full-screen-viewer")
                atlas.closeViewer()
                atlas.openEarth()
                await wait("Earth in full screen") { atlas.sidebarCity == nil && !atlas.isFlying }
                await render("one-panel/23-full-screen-earth")
                let full = searchField(window.contentView!.superview!)!
                window.makeFirstResponder(full)
                await wait("Focus search in full screen") { full.currentEditor() != nil }
                await escape()
                try? await Task.sleep(for: .milliseconds(300))
                precondition(window.styleMask.contains(.fullScreen), "Esc leaves the field before full screen")
                window.toggleFullScreen(nil)
                await wait("Leave full screen") { !window.styleMask.contains(.fullScreen) }
            }
            await showSamples()
        }
        /// Quick random moves between cities and All Cities, with things changing underneath. However you get there,
        /// the streets of the city on the map should end up on it.
        @MainActor func stress(_ round: Int) async {
            var seed: UInt64 = 0x2545F4914F6CDD1D &+ UInt64(round - 1) &* 0x9E3779B97F4A7C15
            func random(_ count: Int) -> Int {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                return Int(seed % UInt64(count))
            }
            let names = ["SanFrancisco", "Boston", "MexicoCity", "Maui", "BigIsland"]
            let places = names.map { name in streets.catalog.cities.first { $0.id == name }! }
            @MainActor func around(_ city: City, _ span: Double) -> MKCoordinateRegion {
                // The middle of an island can be a mountain, but it's still the island.
                .init(center: city.region.center, span: .init(latitudeDelta: span, longitudeDelta: span))
            }
            var log: [String] = [], panels = 0
            /// Moves the map as a hand would. Going somewhere far begins with a moment's fade, which finishes where it
            /// was asked to whatever happens underneath, and nobody's quick enough to get in before that.
            @MainActor func move(_ map: MKMapView, to region: MKCoordinateRegion, animated: Bool) async {
                try? await Task.sleep(for: .milliseconds(100))
                let coordinator = map.delegate as! PhotoMap.Coordinator
                while coordinator.isTraveling, coordinator.flight == nil { try? await Task.sleep(for: .milliseconds(20)) }
                map.setRegion(region, animated: animated)
            }
            for step in 0..<24 {
                let city = places[random(places.count)], map = mapView()!
                switch random(8) {
                case 0: log.append("open \(city.id)"); atlas.open(city)
                case 1: log.append("all cities"); atlas.navigate(to: atlas.overview(of: places)!)
                case 2, 3:
                    // Zooming by hand, which tells nobody where it's going.
                    let span = [0.02, 0.08, 0.3, 1.2, 8, 40][random(6)], animated = random(2) == 0
                    log.append("zoom to \(city.id) \(span) \(animated)")
                    await move(map, to: around(city, span), animated: animated)
                case 4:
                    var region = map.region
                    let scale = [0.1, 0.4, 2.5, 10][random(4)]
                    region.span = .init(latitudeDelta: min(100, region.span.latitudeDelta * scale), longitudeDelta: min(150, region.span.longitudeDelta * scale))
                    log.append("zoom by \(scale)")
                    await move(map, to: region, animated: random(2) == 0)
                case 5: log.append("let go"); streets.letGo { _ in random(2) == 0 }
                case 6:
                    let window: [TimeWindow] = [.month, .year, .lifetime]
                    log.append("time"); streets.window = window[random(window.count)]
                default:
                    log.append("library")
                    if atlas.excluded.isEmpty, let photo = atlas.mapPhotos.first { atlas.exclude(photo) } else { atlas.restore() }
                }
                try? await Task.sleep(for: .milliseconds([0, 10, 60, 150, 400, 900, 2_200][random(7)]))
                guard step % 6 == 5 else { continue }
                // End somewhere in particular, close enough that it has to have streets.
                let target = places[random(places.count)], way = random(4)
                log.append("settle on \(target.id) \(way)")
                switch way {
                case 0: atlas.open(target)
                case 1: await move(map, to: around(target, 0.05), animated: false)
                case 2: await move(map, to: around(target, 0.05), animated: true)
                default:
                    atlas.navigate(to: atlas.overview(of: places)!)
                    try? await Task.sleep(for: .milliseconds(random(1_500)))
                    atlas.open(target)
                }
                let start = Date()
                // One that was picked has its panel open too, if there are photos of it.
                let opens = way != 1 && way != 2 && atlas.mapPhotos.contains { target.contains($0.coordinate) }
                if opens { panels += 1 }
                func arrived() -> Bool {
                    guard streets.city == target, streets.history?.city == target, let overlay = streets.overlay else { return false }
                    guard !opens || atlas.sidebarCity == target && !atlas.hasPanel else { return false }
                    return mapView()!.overlays.contains { $0 === overlay }
                }
                // Long enough to get there and stay there.
                var since: Date?
                while since.map({ Date().timeIntervalSince($0) < 2.2 }) ?? true {
                    if !arrived() { since = nil } else if since == nil { since = Date() }
                    if Date().timeIntervalSince(start) > 30 {
                        snapshot("Stress")
                        print("FAILED at Smoke.swift:\(#line). Stress, step \(step): no streets or page for \(target.id). Page \(atlas.sidebarCity?.id ?? "none"), city \(streets.city?.id ?? "none"), streets \(streets.history?.city.id ?? "none"), overlay \(streets.overlay != nil), \(describe())")
                        print(log.suffix(14).joined(separator: "\n"))
                        exit(1)
                    }
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
            atlas.restore()
            streets.window = .lifetime
            print("Stress passed, with \(panels) panels.")
        }
        func measureMemory() async {
            func read(_ stage: String) {
                var info = task_vm_info_data_t()
                var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
                let status = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                    }
                }
                precondition(status == KERN_SUCCESS)
                print("MEMORY \(started.duration(to: .now)) \(stage): \(info.phys_footprint / 1_000_000) MB, peak \(info.ledger_phys_footprint_peak / 1_000_000) MB")
            }
            func pause(_ seconds: Int) async { try? await Task.sleep(for: .seconds(seconds)) }
            func footprint() -> Int {
                var info = task_vm_info_data_t()
                var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
                _ = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
                }
                return Int(info.phys_footprint / 1_000_000)
            }
            /// Waits until cities have stopped being prepared, then reads. MAGRATHEA_SNAPSHOT=folder also keeps what holds it.
            func rest(_ stage: String) async {
                var recent: [Int] = []
                for _ in 0..<120 {
                    await pause(1)
                    recent = (recent + [footprint()]).suffix(10)
                    if recent.count == 10, recent.max()! - recent.min()! < 15 { break }
                }
                read(stage)
                guard let folder = ProcessInfo.processInfo.environment["MAGRATHEA_SNAPSHOT"] else { return }
                for (tool, arguments) in [("footprint", []), ("vmmap", ["-summary"]), ("heap", ["-sortBySize"])] {
                    let file = URL(filePath: folder).appending(path: "\(stage).\(tool)")
                    FileManager.default.createFile(atPath: file.path, contents: nil)
                    let process = Process()
                    process.executableURL = URL(filePath: "/usr/bin/\(tool)")
                    process.arguments = arguments + [String(getpid())]
                    process.standardOutput = try? FileHandle(forWritingTo: file)
                    try? process.run()
                    // Without blocking the main thread, which the tool may need to look at.
                    while process.isRunning { await pause(1) }
                }
            }
            let watch = Task {
                while !Task.isCancelled {
                    read("sample")
                    await pause(1)
                }
            }
            defer { watch.cancel() }
            await wait("Library ready") { atlas.progress == nil && atlas.total == 85_000 && !streets.visits.isEmpty }
            await rest("Earth at rest")
            let cities = streets.catalog.cities
            func open(_ id: String) async {
                atlas.open(cities.first { $0.id == id }!)
                await wait("Open \(id)") { settled(id) && !atlas.isFlying }
                read(id)
            }
            await open("SanFrancisco")
            let frames = Frames()
            let link = NSScreen.main!.displayLink(target: frames, selector: #selector(Frames.tick))
            link.add(to: .main, forMode: .common)
            let close = CLLocationCoordinate2D(latitude: 37.776, longitude: -122.425)
            atlas.navigate(to: MKCoordinateRegion(center: close, latitudinalMeters: 1_500, longitudinalMeters: 1_500))
            await wait("First close thumbnails") { thumbnails() > 1 && !atlas.isFlying }
            link.invalidate()
            let gaps = zip(frames.times, frames.times.dropFirst()).map { $1 - $0 }
            print("First zoom: \(gaps.count) intervals, \(gaps.count { $0 > 0.025 }) over 25 ms, worst \(Int((gaps.max() ?? 0) * 1_000)) ms")
            streets.select(around: MKMapPoint(close), radius: 500)
            if let photos = streets.vicinity?.photos, let first = photos.first {
                atlas.view(first, among: photos)
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(200))
                    atlas.step(1)
                }
                atlas.closeViewer()
            }
            await open("BayArea")
            await rest("Bay Area at rest")
            await open("Boston")
            await open("SanFrancisco")
            atlas.navigate(to: atlas.overview(of: streets.visits.map(\.city))!)
            await wait("Back on Earth") { streets.city == nil && streets.overlay == nil && !atlas.isFlying }
            await rest("Earth after use")
        }
        Task { @MainActor in
            if runs("memory") {
                await measureMemory()
                passed()
            }
            if welcomeOnly {
                await wait("Show the welcome screen") { atlas.access == .notDetermined && mapView() != nil }
                await render("Adventure-welcome")
                // Allowing access brings the sidebar in over the map, which has to make room for it. It's the same view as later launches
                // open on, whether that's been saved before or not.
                PhotoLibrary.access = .authorized
                atlas.activate()
                await wait("Ready after allowing access") { atlas.progress == nil && atlas.earthReady && atlas.sidebarShown }
                try? await Task.sleep(for: .seconds(3))
                if let map = mapView(), let room = MapRoom(map) {
                    let sight = room.visible(besidePanel: false), opening = Opening.region
                    let middle = map.convert(opening.center, toPointTo: map)
                    print("Opens on \(middle), in \(sight)")
                    guard sight.minX > 200 else { failed("The sidebar isn't there") }
                    guard abs(middle.x - sight.midX) < 25 else { failed("The map didn't make room for the sidebar") }
                    guard map.region.span.longitudeDelta > opening.span.longitudeDelta * 0.8 else { failed("The map opened too close") }
                }
                await render("Adventure-allowed")
                passed()
            }
            if adventureOnly {
                await checkAdventures()
                passed()
            }
            if runs("city") {
                try? await Task.sleep(for: .milliseconds(450))
                snapshot("Loading")
            }
            await wait("Index 85,000 photos") { atlas.progress == nil && atlas.total == 85_000 && atlas.mapPhotos.count == 85_000 }
            // The ring goes when cities, trips and adventures are all ready.
            if runs("city") { await motion("loading-done", delays: [1, 20, 30, 50, 80, 400]) }
            // On a new Mac the map moves to everywhere you've been once the photos show where that is.
            await wait("Open on Earth") { atlas.target != nil && !atlas.isFlying && atlas.region.map { $0.span.longitudeDelta > 20 } == true }
            try? await Task.sleep(for: .seconds(1))
            let list = CityList()
            await list.findFamiliar(atlas)
            await wait("Show the Earth sidebar") { atlas.earthReady }
            if runs("city") {
                let map = mapView()!, room = MapRoom(map)!.visible(besidePanel: false)
                let points = list.visited.map { map.convert($0.city.region.center, toPointTo: map) }
                guard streets.city == nil, streets.vicinity == nil, atlas.overview == .cities, points.count > 2,
                      abs(room.minX - 303) < 1, points.allSatisfy(room.insetBy(dx: 36, dy: 14).contains) else {
                    failed("Earth: \(points) in \(room), city \(streets.city?.id ?? "none")")
                }
                await render("Earth")
                await reopen(beside: map)
                await pinchIn(on: list.familiar.first(where: \.isHome)!.city)
            }
            // The rest starts at home, beside the sidebar and its photos.
            atlas.open(list.familiar.first(where: \.isHome)!.city)
            await wait("Go home") {
                guard let map = mapView(), let target = atlas.target else { return false }
                return streets.city != nil && streets.overlay != nil && !atlas.isFlying &&
                    map.region.span.latitudeDelta < target.region.span.latitudeDelta * 1.5 &&
                    MKMapPoint(map.centerCoordinate).distance(to: MKMapPoint(target.region.center)) < 2_000
            }
            try? await Task.sleep(for: .seconds(1))
            if runs("city") {
                let map = mapView()!, room = MapRoom(map)!.visible(besidePanel: false)
                let known = streets.city!.region(for: atlas.mapPhotos, shape: MapRoom(map)!.shape(besidePanel: false))
                let middle = map.convert(known.center, toPointTo: map)
                precondition(atlas.sidebarCity == streets.city && !atlas.hasPanel && abs(middle.x - room.midX) < 30, "Home: \(middle) in \(room)")
                await render("Home")
            }
            if runs("far") {
                let cities = ["Boston", "MexicoCity", "SanFrancisco"].map { id in streets.catalog.cities.first { $0.id == id }! }
                @MainActor func shows(_ city: City) -> Bool {
                    let map = mapView()!, point = map.convert(city.region.center, toPointTo: map)
                    return map.bounds.insetBy(dx: 20, dy: 20).contains(point) && point.x > map.safeAreaInsets.left
                }
                // The way out shouldn't stall. Loose, because a busy Mac drops frames of its own.
                let frames = Frames()
                let link = NSScreen.main!.displayLink(target: frames, selector: #selector(Frames.tick))
                link.add(to: .main, forMode: .common)
                // The city's page leaves the list and its totals in place underneath.
                @MainActor func table(_ view: NSView) -> NSTableView? { (view as? NSTableView) ?? view.subviews.compactMap(table).first }
                // With only the East Coast in view its cities come first, and from everywhere, home does again.
                atlas.navigate(to: MKCoordinateRegion(center: cities[0].region.center, span: .init(latitudeDelta: 6, longitudeDelta: 6)))
                try? await Task.sleep(for: .seconds(2))
                atlas.open(cities[0])
                await wait("Open a city that isn't home") { settled("Boston") && !atlas.isFlying }
                try? await Task.sleep(for: .seconds(1))
                let rows = table(host.view)!, scroller = rows.enclosingScrollView!
                var gapsAbove: [(time: Double, inset: Double, gap: Double)] = []
                atlas.openEarth()
                let leaving = Date()
                while Date().timeIntervalSince(leaving) < 2.5 {
                    let inset = scroller.contentInsets.top
                    gapsAbove.append((Date().timeIntervalSince(leaving), inset, rows.rect(ofRow: 0).minY - scroller.contentView.bounds.minY - inset))
                    try? await Task.sleep(for: .milliseconds(12))
                }
                link.invalidate()
                var said = ""
                for (i, now) in gapsAbove.enumerated() where i == 0 || abs(now.inset - gapsAbove[i - 1].inset) + abs(now.gap - gapsAbove[i - 1].gap) > 0.5 { said += " \(i):\(Int(now.inset))/\(Int(now.gap))" }
                print("Bar height and room above the first row:\(said)")
                precondition(gapsAbove.allSatisfy { abs($0.gap - gapsAbove[0].gap) < 1 && abs($0.inset - gapsAbove[0].inset) < 1 },
                             "The Earth list should be where it was")
                let gaps = zip(frames.times.dropFirst(), frames.times).map { ($0 - $1) * 1_000 }
                print("Zooming out: \(gaps.count { $0 > 25 }) slow frames of \(gaps.count), worst \(Int(gaps.max() ?? 0)) ms")
                precondition(gaps.count > 30 && gaps.max()! < 1_000 && gaps.count { $0 > 100 } < 10, "Zooming out stalled")
                await wait("Zoom out to every city") { streets.lights != nil && streets.city == nil && cities.allSatisfy(shows) }
                try? await Task.sleep(for: .seconds(1.5))
                precondition(streets.city == nil && cities.allSatisfy(shows))
                let wide = mapView()!, scale = wide.bounds.width / wide.drawnMapRect.width
                let lights = streets.lights!, counted = streets.visits.reduce(0) { $0 + $1.dates.count }
                // The Bay Area has one of its own, hidden behind San Francisco's from here.
                precondition(Set(lights.cities.map(\.id)).subtracting(["BayArea"]) == Set(cities.map(\.id)) && lights.dots.items.allSatisfy { $0.power != nil }, "One light for each city")
                precondition(counted > 0 && counted <= atlas.mapPhotos.count, "Only photos in cities count")
                // You see all of an island first, wherever you went. Anywhere else, at least all the usual spots.
                let island = streets.catalog.cities.first { $0.id == "BigIsland" }!, view = island.region(for: [Photo(id: "x", date: .now, latitude: 19.72, longitude: -155.09, kind: .image)])
                precondition(view.center.latitude - view.span.latitudeDelta / 2 < island.bounds.south && view.center.latitude + view.span.latitudeDelta / 2 > island.bounds.north)
                precondition(NightLights.distance(at: 1 / 1_500) == 1 && NightLights.distance(at: 1 / 1_500, leeway: 3) == 0, "Its streets show from farther out")
                // Names of places, from what Apple Maps says is there.
                @MainActor func landmark(_ areas: [String], radius: Double, photosAt offsets: [Double]) -> String? {
                    let photos = offsets.enumerated().map { Photo(id: "\($0)", date: .now, latitude: 40.79 + $1 / 111_000, longitude: -111.98, kind: .image) }
                    let middle = CLLocationCoordinate2D(latitude: 40.79, longitude: -111.98)
                    return Landmark(areas: areas, circle: CLCircularRegion(center: middle, radius: radius, identifier: ""), broad: ["Salt Lake City"],
                                    around: Vicinity(of: photos, around: MKMapPoint(middle), radius: 900, history: nil))?.name
                }
                precondition(landmark(["Terminal 2", "San Francisco International Airport"], radius: 90, photosAt: [0, 800, -900]) == "San Francisco Airport")
                precondition(landmark(["Oracle Park"], radius: 150, photosAt: [0, 90, 120, 3_000]) == "Oracle Park")
                precondition(landmark(["Oracle Park"], radius: 150, photosAt: [0, 900, 1_200, 3_000]) == nil, "Most photos have to be there")
                for vague in ["Hawaiian Islands", "Long Island", "Manhattan", "Church & Market/14th", "42 St–Bryant Pk", "Salt Lake City"] { precondition(landmark([vague], radius: 70, photosAt: [0]) == nil, vague) }
                for city in cities { precondition(lights.city(at: MKMapPoint(city.region.center), scale: scale)?.city == city) }
                // A light under the pointer shows it can be clicked, with its name by it.
                do {
                    let coordinator = wide.delegate as! PhotoMap.Coordinator, spot = wide.convert(cities[2].region.center, toPointTo: wide)
                    coordinator.pointerMoved(to: spot)
                    let label = coordinator.glancePosition
                    precondition(NSCursor.current == NSCursor.pointingHand && hypot(label.x - spot.x, label.y - spot.y) < 2, "Hover: \(label), light at \(spot)")
                    coordinator.pointerMoved(to: nil)
                    precondition(NSCursor.current == NSCursor.arrow)
                }
                precondition(atlas.overview == .cities)
                await render("Far")
                // Only what's in the time range is lit.
                streets.reference = Date(timeIntervalSince1970: 1_300_000_000 + 80_000 * 5_500)
                streets.window = .month
                await wait("Dim the past") { streets.lights!.dots.items.contains { $0.power == nil } }
                await render("Far-month")
                streets.window = .lifetime
                streets.reference = .now
                await wait("Light everything") { streets.lights!.dots.items.allSatisfy { $0.power != nil } }
                // A light opens its city, even if there wasn't room to keep its streets meanwhile.
                streets.letGo { _ in true }
                let light = wide.convert(wide.convert(cities[2].region.center, toPointTo: wide), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with: type, location: light, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                    try? await Task.sleep(for: .milliseconds(40))
                }
                await wait("Click a light") { settled("SanFrancisco") }
                await wait("Show the city in the sidebar") { atlas.sidebarCity?.id == "SanFrancisco" && !atlas.hasPanel }
                // The city's data can be ready while the camera is still on its way down.
                await wait("Land on the city") { !atlas.isFlying }
                precondition(wide.region.span.latitudeDelta < 0.5)
                // With its streets up, its light is put away, however far out you are while they show.
                let fog = (wide.delegate as! PhotoMap.Coordinator).atmosphere!
                await wait("Put its light away") { fog.hidden(at: 1 / 1_200).contains("SanFrancisco") }
                try? await Task.sleep(for: .seconds(1.5))
                checkTripLegs()


                // Counts on Adventures pop out as they popped in, and one click on a metropolitan area's count lists its adventures.
                /// How much each count shows: the badges are the layers with a z position.
                @MainActor func counts() -> [Float] {
                    guard let view = (mapView()?.delegate as? PhotoMap.Coordinator)?.overviewView,
                          let markers = view.subviews.first(where: { !($0 is TripLinesView) }) else { return [] }
                    return (markers.layer?.sublayers ?? []).filter { $0.zPosition >= 1 }.map(\.opacity)
                }
                atlas.pickOverview(.adventures)
                await wait("Show the adventure counts") { counts().contains { $0 > 0.9 } && !atlas.isFlying }
                try? await Task.sleep(for: .seconds(1.5))
                let shown = counts().count { $0 > 0.9 }
                streets.window = .year
                var partway = 0, began = Date()
                while Date().timeIntervalSince(began) < 1.5 {
                    partway = max(partway, counts().count { $0 > 0.05 && $0 < 0.9 })
                    try? await Task.sleep(for: .milliseconds(20))
                }
                precondition(partway >= 1, "Counts pop out, not vanish: none was part way, of \(shown) shown")
                streets.window = .lifetime
                try? await Task.sleep(for: .seconds(1.5))
                precondition(counts().count { $0 > 0.9 } >= shown, "Counts pop back in: \(counts().count { $0 > 0.9 }) of \(shown)")
                let overlay = (mapView()!.delegate as! PhotoMap.Coordinator).overviewView!, map = mapView()!
                let sf = streets.catalog.cities.first { $0.id == "SanFrancisco" }!
                let spot = overlay.convert(map.convert(sf.region.center, toPointTo: map), from: map)
                let under = overlay.point(at: spot)?.cities ?? []
                precondition(!under.isEmpty, "No count under San Francisco")
                print("Count under San Francisco: \(under.map(\.id))")
                if under.count == 1 { atlas.openAdventureCount(under[0]) } else { atlas.openAdventureCounts(under) }
                await wait("One click lists the adventures") { atlas.sidebarCity != nil && atlas.panelList == .city(atlas.sidebarCity!) && !atlas.isFlying }

                atlas.openEarth()
                await wait("Earth for the trips") { atlas.sidebarCity == nil && !atlas.isFlying }
                // Trips draw out when they open, draw back when the range gets shorter, and draw out again when it's longer.
                // Each sample has how much ink the lines have, and how long they're drawn, so a fade and a draw can be told apart.
                @MainActor func samples(_ seconds: Double) async -> [(ink: Double, length: Double)] {
                    var found: [(ink: Double, length: Double)] = [], began = Date()
                    while Date().timeIntervalSince(began) < seconds {
                        let now = drawnLines()
                        found.append((now?.ink ?? 0, now?.length ?? 0))
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    return found
                }
                atlas.pickOverview(.cities)
                await wait("Earth for Trips") { atlas.sidebarCity == nil && !atlas.isFlying }
                try? await Task.sleep(for: .milliseconds(300))
                atlas.pickOverview(.trips)
                let opening = await samples(1.6)
                let whole = opening.last!
                print("Opening, % of the whole length: \(opening.prefix(60).map { Int($0.length * 100 / max(1, whole.length)) })")
                precondition(whole.length > 0 && opening.count { $0.length > whole.length * 0.1 && $0.length < whole.length * 0.9 } >= 3,
                             "Trips draw out when they open: \(opening.count { $0.length > whole.length * 0.1 && $0.length < whole.length * 0.9 }) steps part way")
                await wait("Draw every trip") { (drawnLines()?.ink ?? 0) > 0 && !atlas.isFlying }
                try? await Task.sleep(for: .seconds(2))
                let full = drawnLines()!
                streets.window = .month
                let departing = await samples(1.8)
                print("Leaving, % of the whole length: \(departing.prefix(60).map { Int($0.length * 100 / full.length) })")
                let drawnBack = departing.count { $0.length > full.length * 0.1 && $0.length < full.length * 0.9 }
                precondition(drawnBack >= 3, "Lines that leave draw back over time: \(drawnBack) steps part way, of \(departing.count)")
                precondition(drawnLines()!.ink < full.ink * 0.02, "Lines that leave are gone: \(drawnLines()!.ink) of \(full.ink)")
                streets.window = .lifetime
                let returning = await samples(2.5)
                print("Coming back, % of the whole length: \(returning.prefix(60).map { Int($0.length * 100 / full.length) })")
                let drawnOut = returning.count { $0.length > full.length * 0.1 && $0.length < full.length * 0.9 }
                precondition(drawnOut >= 3, "Lines that come back draw out over time: \(drawnOut) steps part way")
                precondition(drawnLines()!.ink > full.ink * 0.95, "Lengthening the range brings them back: \(drawnLines()!.ink) of \(full.ink)")
                // Halfway back, the other way: turn around once the lines are half drawn, and they go on from where they are.
                streets.window = .month
                let turning = Date()
                while (drawnLines()?.length ?? 0) > full.length * 0.5, Date().timeIntervalSince(turning) < 1 {
                    try? await Task.sleep(for: .milliseconds(4))
                }
                let halfway = drawnLines()!
                precondition(halfway.length > full.length * 0.05 && halfway.length < full.length * 0.95,
                             "Halfway, the lines are part way drawn: \(halfway.length) of \(full.length)")
                streets.window = .lifetime
                _ = await samples(2.5)
                precondition(drawnLines()!.length > full.length * 0.95, "Lines drawn back halfway come back: \(drawnLines()!.length) of \(full.length)")

                // Trips hold still while the zoom changes: the same dots and lines in the same places as before, during a small zoom in
                // and after it's back. They're worked out again only once the zoom has stopped.
                atlas.pickOverview(.trips)
                await wait("Trips to hold still") { (drawnLines()?.length ?? 0) > 0 && !atlas.isFlying }
                try? await Task.sleep(for: .seconds(2))
                let chart = mapView()!, rest = chart.visibleMapRect
                let beforeZoom = tripsDrawing()!
                precondition(!beforeZoom.dots.isEmpty && !beforeZoom.pieces.isEmpty, "Trips draws dots and lines to hold still: \(beforeZoom.dots.count) dots, \(beforeZoom.pieces.count) pieces, \(drawnLines()?.lights ?? -1) lights")
                /// Whether what's drawn in the part of the map in sight is what it was before. Nearer than a few points is the same.
                @MainActor func unchanged(_ now: (dots: [MKMapPoint], pieces: [(MKMapPoint, MKMapPoint)], scale: Double), _ what: String) {
                    let tolerance = 2.5 / beforeZoom.scale, inner = chart.drawnMapRect.insetBy(dx: 30 / now.scale, dy: 30 / now.scale)
                    func distance(_ p: MKMapPoint, _ a: MKMapPoint, _ b: MKMapPoint) -> Double {
                        let x = b.x - a.x, y = b.y - a.y, length = x * x + y * y
                        let t = length > 0 ? min(1, max(0, ((p.x - a.x) * x + (p.y - a.y) * y) / length)) : 0
                        return hypot(a.x + x * t - p.x, a.y + y * t - p.y)
                    }
                    func middle(_ piece: (MKMapPoint, MKMapPoint)) -> MKMapPoint { MKMapPoint(x: (piece.0.x + piece.1.x) / 2, y: (piece.0.y + piece.1.y) / 2) }
                    let dotsWas = beforeZoom.dots.filter { inner.contains($0) }, dotsNow = now.dots.filter { inner.contains($0) }
                    precondition(dotsWas.allSatisfy { p in now.dots.contains { $0.distance(to: p) <= tolerance } }
                                 && dotsNow.allSatisfy { p in beforeZoom.dots.contains { $0.distance(to: p) <= tolerance } },
                                 "\(what): dots moved, \(dotsWas.count) before, \(dotsNow.count) now")
                    let wasLines = beforeZoom.pieces.filter { inner.contains(middle($0)) }, nowLines = now.pieces.filter { inner.contains(middle($0)) }
                    precondition(wasLines.allSatisfy { piece in now.pieces.contains { distance(middle(piece), $0.0, $0.1) <= tolerance } }
                                 && nowLines.allSatisfy { piece in beforeZoom.pieces.contains { distance(middle(piece), $0.0, $0.1) <= tolerance } },
                                 "\(what): lines moved or changed")
                }
                // Zoom in a little, a step at a time, and every step has to match.
                for step in 1...8 {
                    let factor = 1 - 0.2 * Double(step) / 8
                    chart.setVisibleMapRect(MKMapRect(x: rest.midX - rest.width * factor / 2, y: rest.midY - rest.height * factor / 2,
                                                    width: rest.width * factor, height: rest.height * factor), animated: false)
                    try? await Task.sleep(for: .milliseconds(50))
                    unchanged(tripsDrawing()!, "During the zoom, step \(step)")
                }
                chart.setVisibleMapRect(rest, animated: false)
                try? await Task.sleep(for: .milliseconds(1_500))
                unchanged(tripsDrawing()!, "After a small zoom in and back")

                // Several trips under a click are listed beside the map, which doesn't move for the panel.
                let listed = atlas.tripYears.flatMap(\.rows).prefix(2).map(\.id), still = chart.visibleMapRect
                atlas.showTrips(listed, titled: "Two trips")
                await wait("List trips from the map") { atlas.hasPanel && (drawnLines()?.length ?? 0) > 0 }
                try? await Task.sleep(for: .seconds(1))
                precondition(atlas.panelList == .picked(title: "Two trips", trips: listed) && abs(chart.visibleMapRect.minX - still.minX) < still.width / 500
                             && abs(chart.visibleMapRect.width - still.width) < still.width / 500, "The list leaves the map where it was")
                atlas.closePanel()

                // A row the arrows reach stops clear of Cities, Trips and Adventures above it, however far down the list.
                // Fourteen made-up towns with enough photos to be listed, so the Cities list is long enough to scroll.
                let base = atlas.mapPhotos.count
                let towns = streets.catalog.cities.filter { $0.id != "SanFrancisco" && $0.id != "BayArea" }.prefix(14)
                let extra = towns.enumerated().flatMap { k, city in
                    (0..<25).map { i in
                        Photo(id: "row-\(k)-\(i)", date: Date.now.addingTimeInterval(-86_400 * Double(400 + k * 30 + i)),
                              latitude: city.region.center.latitude, longitude: city.region.center.longitude, kind: .image)
                    }
                }
                PhotoLibrary.snapshot = atlas.mapPhotos + extra
                atlas.refresh()
                await wait("Add towns to the Cities list") { atlas.progress == nil && atlas.mapPhotos.count == base + extra.count }
                atlas.openEarth()
                await wait("Earth for the arrows") { atlas.sidebarCity == nil && !atlas.isFlying }
                try? await Task.sleep(for: .seconds(1))
                let keyRows = table(host.view)!
                window.makeFirstResponder(keyRows)
                /// One press of an arrow key, then a moment for the list and the map to settle.
                @MainActor func arrowKey(_ code: UInt16, _ character: String) async {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        app.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: window.windowNumber, context: nil, characters: character,
                                                       charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!)
                        try? await Task.sleep(for: .milliseconds(90))
                    }
                    await wait("Arrow settles") { !atlas.isFlying }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                // Down past the bottom of the window, so the list scrolls, then back up, so a row scrolls to the top.
                var deepest = -1
                for _ in 1...20 {
                    await arrowKey(125, "\u{F701}")
                    deepest = max(deepest, keyRows.selectedRow)
                }
                precondition(deepest >= 15, "The arrows should scroll the list: \(deepest)")
                var reached = -1
                for step in 1...20 {
                    await arrowKey(126, "\u{F700}")
                    let row = keyRows.selectedRow
                    guard row >= 0 else { continue }
                    reached = row
                    let line = keyRows.convert(keyRows.rect(ofRow: row), to: nil)
                    let top = window.frame.height - line.maxY
                    print("Up \(step): row \(row) starts \(Int(top)) points down")
                    precondition(top >= 204, "A row the arrows reach runs under Cities, Trips and Adventures: row \(row), \(top) points down")
                }
                precondition(reached <= 1, "The arrows should go back to the top: \(reached)")
                window.makeFirstResponder(nil)
                atlas.openEarth()
                await wait("Earth after the arrows") { atlas.sidebarCity == nil && !atlas.isFlying }
                passed()
            }

            // Most parts start on San Francisco's streets.
            atlas.navigate(to: City.sanFrancisco)
            await wait("Map SF streets") { settled("SanFrancisco") }
            let sfRegion = streets.city!.region
            let hayes = MKCoordinateRegion(center: .init(latitude: 37.7745, longitude: -122.428), latitudinalMeters: 2_200, longitudinalMeters: 2_200)
            let closeUp = mapView()!
            // Distances are from the top left of the window.
            @MainActor func mouse(_ type: NSEvent.EventType, _ y: Double, x: Double? = nil) async {
                let event = NSEvent.mouseEvent(with: type, location: .init(x: x ?? window.frame.width - 42, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
                try? await Task.sleep(for: .milliseconds(40))
            }
            let busiest = streets.history!.photos.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }!.key
            @MainActor func middle(of section: Int) -> MKMapPoint {
                let geometry = streets.history!.geometry, range = geometry.range(section)
                return geometry.points[range.lowerBound + range.count / 2]
            }
            @MainActor func click(_ x: Double, _ y: Double) async {
                await mouse(.leftMouseDown, y, x: x)
                await mouse(.leftMouseUp, y, x: x)
            }
            let open = CGRect(x: 420, y: 120, width: window.frame.width - 620, height: window.frame.height - 240)
            @MainActor func press(_ code: UInt16, _ characters: String, flags: NSEvent.ModifierFlags = [], delay: Duration = .milliseconds(60)) async {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    app.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: code > 100 ? [.function, .numericPad] : flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
                    try? await Task.sleep(for: delay)
                }
            }

            if runs("city") {
            /// Picking a city flies straight to a view beside the sidebar alone.
            @MainActor func checkCityPanel() async {
                func city(_ id: String) -> City { streets.catalog.cities.first { $0.id == id }! }
                /// Whether all of a region is in the part of the map in sight, with the sidebar and maybe a panel over it.
                // Apple's logo and the Legal link stay in sight, beside a panel that goes all the way down.
                @MainActor func credits(from left: Double) {
                    func find(_ view: NSView) -> [NSView] {
                        view.subviews.flatMap { ["MKAppleLogoLabel", "MKAttributionLabel"].contains(String(describing: type(of: $0))) ? [$0] : find($0) }
                    }
                    let map = mapView()!, found = find(map).map { $0.convert($0.bounds, to: map) }
                    let start = found.map(\.minX).min() ?? 0
                    precondition(found.count == 2 && abs(start - map.safeAreaInsets.left - 10 - left) < 1, "Logo and Legal at \(found), insets \(map.safeAreaInsets)")
                }
                @MainActor func inSight(_ region: MKCoordinateRegion, besidePanel: Bool, _ what: String) {
                    let map = mapView()!, room = MapRoom(map)!.visible(besidePanel: besidePanel).insetBy(dx: -3, dy: -3)
                    let corners = [(-0.5, -0.5), (0.5, 0.5)].map { (y: Double, x: Double) in
                        let point = map.convert(CLLocationCoordinate2D(latitude: region.center.latitude + y * region.span.latitudeDelta,
                                                                       longitude: region.center.longitude + x * region.span.longitudeDelta), toPointTo: map)
                        return CGPoint(x: point.x - map.bounds.minX, y: map.isFlipped ? point.y - map.bounds.minY : map.bounds.maxY - point.y)
                    }
                    precondition(corners.allSatisfy { room.contains($0) }, "\(what): \(corners) outside \(room), map \(map.bounds.size), insets \(map.safeAreaInsets)")
                }
                /// Picks a city and watches the map until it's been still for a second.
                @MainActor func pick(_ id: String, _ name: String) async {
                    let map = mapView()!
                    var last = map.visibleMapRect, moves = 0, still = Date.now.addingTimeInterval(-1)
                    atlas.open(city(id))
                    precondition(atlas.sidebarCity?.id == id && !atlas.hasPanel, "\(name): the page is there right away")
                    let start = Date.now
                    while Date().timeIntervalSince(start) < 3.5 || Date().timeIntervalSince(still) < 1 {
                        let now = map.visibleMapRect
                        if abs(now.minX - last.minX) + abs(now.minY - last.minY) + abs(now.width - last.width) > last.width * 0.002 {
                            // A new move, if it had come to rest.
                            if Date().timeIntervalSince(still) > 0.3 { moves += 1 }
                            still = .now
                        }
                        last = now
                        try? await Task.sleep(for: .milliseconds(15))
                    }
                    precondition(moves == 1, "\(name): the map moved \(moves) times")
                    await wait("\(name) photos") { streets.cityPage?.photos.isEmpty == false }
                    let spot = streets.cityPage!
                    precondition(spot.photos.count == atlas.mapPhotos.count { city(id).contains($0.coordinate) })
                    precondition(streets.city?.id == id && atlas.sidebarCity?.id == id, "\(name): \(streets.city?.id ?? "no city")")
                    inSight(city(id).region(for: atlas.mapPhotos, shape: MapRoom(map)!.shape(besidePanel: false)), besidePanel: false, name)
                    credits(from: 0)
                    await render(name)
                }
                // A small town and an island, which the usual made-up photos don't reach.
                func around(_ id: String, _ count: Int, _ reach: Double) -> [Photo] {
                    let middle = city(id).region.center
                    return (0..<count).map { (i: Int) -> Photo in
                        let turn = Double(i) * 2.4, taken = Date(timeIntervalSince1970: 1_400_000_000 + Double(i) * 90_000)
                        let north: Double = reach * sin(turn) * Double(i % 7) / 7, east: Double = reach * cos(turn) * Double(i % 5) / 5
                        return Photo(id: "\(id)-\(i)", date: taken, latitude: middle.latitude + north, longitude: middle.longitude + east, kind: .image)
                    }
                }
                let more = around("Deadwood", 40, 0.006) + around("Maui", 300, 0.12)
                PhotoLibrary.snapshot = atlas.mapPhotos + more
                atlas.refresh()
                await wait("Add a town and an island") { atlas.progress == nil && atlas.mapPhotos.count == 85_000 + more.count }

                atlas.openEarth()
                await wait("Back on Earth before the city flight") { atlas.sidebarCity == nil && !atlas.isFlying && (atlas.region?.span.longitudeDelta ?? 0) > 20 }
                await pick("SanFrancisco", "City-SF")
                // Esc goes back to Earth, and picking a city opens its page again.
                let map = mapView()!
                await press(53, "\u{1B}")
                await wait("Esc goes back to Earth") { atlas.sidebarCity == nil && streets.city == nil && !atlas.isFlying }
                credits(from: 0)
                atlas.open(city("SanFrancisco"))
                await wait("Open the city again") { atlas.sidebarCity?.id == "SanFrancisco" && streets.cityPage?.photos.isEmpty == false }
                // With a photo open beside the sidebar, picking a city closes it and opens the city.
                atlas.view(streets.cityPage!.photos[0], among: streets.cityPage!.photos)
                try? await Task.sleep(for: .seconds(1))
                await pick("BayArea", "City-BayArea")
                precondition(atlas.viewing == nil, "Picking a city leaves the photo")
                await pick("Deadwood", "City-town")
                await pick("Maui", "City-island")
                // Going far after a look around with nothing open, and no streets ready. While the map fades out it's
                // still in the last city, and hearing so would close the new one's panel.
                for id in ["SanFrancisco", "Deadwood", "MexicoCity"] {
                    await press(53, "\u{1B}")
                    await wait("Close the city before \(id)") { atlas.sidebarCity == nil && !atlas.hasPanel && !atlas.isFlying }
                    var beside = map.region
                    beside.center.longitude += beside.span.longitudeDelta * 0.1
                    map.setRegion(beside, animated: false)
                    try? await Task.sleep(for: .seconds(1))
                    streets.letGo { _ in true }
                    await pick(id, "City-far")
                }

                // The smallest the window can be.
                host.rootView = Explorer(atlas: atlas).frame(minWidth: 1_000, maxWidth: 1_000, minHeight: 640, maxHeight: 640)
                window.setContentSize(CGSize(width: 1_000, height: 640))
                try? await Task.sleep(for: .seconds(1))
                await pick("SanFrancisco", "City-smallest")
                await pick("Maui", "City-smallest-island")
                atlas.navigate(to: atlas.overview(of: [city("SanFrancisco"), city("Maui")])!)
                await wait("All Cities closes it") { atlas.sidebarCity == nil && !atlas.hasPanel }
            }
                precondition(streets.window == .lifetime, "The time range should start at All Time")
                let all = streets.coverage!.city.fraction
                precondition(all > 0 && all < 1 && streets.coverage!.districts.count >= 41)
                try? await Task.sleep(for: .milliseconds(500))
                precondition(thumbnails() == 0, "Photos should wait until you zoom in")
                await render("Map-glow")

                // Clouds return to places that haven't been visited within the time range.
                streets.reference = Date(timeIntervalSince1970: 1_300_000_000 + 80_000 * 5_500)
                streets.window = .lifetime
                await wait("Set the date") { streets.coverage!.city.fraction == all }
                await render("Map-fog")
                // It should visibly churn, even with nothing else going on.
                if let before = capture() {
                    try? await Task.sleep(for: .seconds(2))
                    let moved = difference(before, capture()!)
                    print("Fog moved: \(String(format: "%.1f", moved)) levels in 2 s")
                    snapshot("Map-fog-later")
                    precondition(moved > 0.2)
                }
                precondition(streets.coverage!.city.fraction == all)
                streets.window = .month
                await wait("Look back a month") { streets.coverage!.city.fraction < all }
                await render("Map-fog-month")
                streets.window = .lifetime
                await wait("Look back forever") { streets.coverage!.city.fraction == all }
                streets.reference = .now
                await checkCityPanel()
                passed()
            }

            if runs("clusters") {
                atlas.navigate(to: hayes)
                await wait("Show photos up close") { thumbnails() > 3 }
                precondition(thumbnails() <= 24, "\(thumbnails()) thumbnails")
                // Every photo near one of them is behind it.
                try? await Task.sleep(for: .seconds(1))
                do {
                    // Far enough into the part of the map that isn't under the sidebar or toolbar that its thumbnail must be
                    // there too: as far as a photo can be from it, and the margin where none are shown.
                    let map = mapView()!, shown = map.annotations.compactMap { $0 as? PhotoMarker }, edge = (PhotoMap.Coordinator.reach + 50) * map.drawnMapRect.width / map.bounds.width
                    let middle = map.visibleMapRect.insetBy(dx: edge, dy: edge)
                    let behind = shown.flatMap(\.group).map(\.id), once = Set(behind)
                    // Nor are there any under the time slider and its label.
                    let slider = TimeSlider.covered(streets.window, padding: 16).map { $0.insetBy(dx: -PhotoMap.Coordinator.reach - 50, dy: -PhotoMap.Coordinator.reach - 50) }
                    let corner = MKMapPoint(x: map.visibleMapRect.maxX, y: map.visibleMapRect.maxY), scale = map.bounds.width / map.drawnMapRect.width
                    let near = atlas.mapPhotos.filter { photo in
                        let point = MKMapPoint(photo.coordinate), back = CGPoint(x: (point.x - corner.x) * scale, y: (point.y - corner.y) * scale)
                        return middle.contains(point) && !slider.contains { $0.contains(back) }
                    }
                    precondition(near.count > 500 && near.allSatisfy { once.contains($0.id) },
                                 "Every photo should belong to a thumbnail: \(near.count { !once.contains($0.id) }) of \(near.count) don’t, with \(shown.count) thumbnails in \(map.bounds.size)")
                    precondition(once.count == behind.count, "And only to one, so the badges add up: \(behind.count) counted, \(once.count) photos")
                    // Steps in once what's on the map has settled, to come back to after zooming.
                    let spots = shown.map { map.convert($0.coordinate, toPointTo: map) }
                    for (i, a) in spots.enumerated() {
                        precondition(spots[..<i].allSatisfy { max(abs($0.x - a.x), abs($0.y - a.y)) > 150 }, "Thumbnails shouldn't bunch up: \(spots)")
                    }
                }
                await render("Close")
                // Thumbnails keep clear of the time slider and its label, as they do of the sidebar.
                do {
                    let map = mapView()!
                    let corner = CGPoint(x: map.bounds.width - map.safeAreaInsets.right, y: map.bounds.height - map.safeAreaInsets.bottom)
                    let slider = TimeSlider.covered(streets.window, padding: 16).map { $0.offsetBy(dx: corner.x, dy: corner.y) }
                    @MainActor func spot(_ marker: PhotoMarker) -> CGPoint {
                        var point = map.convert(marker.coordinate, toPointTo: map)
                        if !map.isFlipped { point.y = map.bounds.height - point.y }
                        return point
                    }
                    @MainActor func under() -> [CGPoint] {
                        map.annotations.compactMap { $0 as? PhotoMarker }.filter { (map.view(for: $0)?.alphaValue ?? 0) > 0.4 && $0.group.count > 0 }.map(spot)
                            .filter { point in slider.contains { $0.intersects(CGRect(x: point.x - 41, y: point.y - 41, width: 82, height: 82)) } }
                    }
                    precondition(under().isEmpty, "Thumbnails under the slider: \(under())")
                    // Put one there.
                    let viewed = map.visibleMapRect, scale = map.drawnMapRect.width / map.bounds.width
                    let marker = map.annotations.compactMap { $0 as? PhotoMarker }.first { $0.group.count > 0 }!
                    let from = spot(marker), to = CGPoint(x: slider[1].midX, y: slider[1].midY), id = marker.photo.id
                    map.setVisibleMapRect(viewed.offsetBy(dx: (from.x - to.x) * scale, dy: (from.y - to.y) * scale), animated: false)
                    try? await Task.sleep(for: .seconds(2))
                    precondition(under().isEmpty, "A thumbnail panned under the slider should leave: \(under())")
                    await render("Close-slider")
                    map.setVisibleMapRect(viewed, animated: false)
                    await wait("And come back once it's clear") { map.annotations.contains { ($0 as? PhotoMarker)?.photo.id == id } }
                    try? await Task.sleep(for: .seconds(1))
                }
                // Photos sit above the glow, and thin out as you zoom out instead of bunching up.
                let layers = closeUp.subviews
                precondition(layers.firstIndex { $0 is AtmosphereView }! < layers.firstIndex { $0.subviews.contains { $0 is MKAnnotationView } }!)
                @MainActor func visible() -> [CGPoint] {
                    closeUp.annotations.filter { (closeUp.view(for: $0)?.alphaValue ?? 0) > 0.4 }.map { closeUp.convert($0.coordinate, toPointTo: closeUp) }
                }
                var counts = [visible().count]
                for step in 0..<16 {
                    let rect = closeUp.visibleMapRect
                    closeUp.setVisibleMapRect(rect.insetBy(dx: -rect.width * 0.03, dy: -rect.height * 0.03), animated: false)
                    try? await Task.sleep(for: .milliseconds(30))
                    let points = visible()
                    counts.append(points.count)
                    if step % 4 == 3 {
                        // Wherever you stop, a photo is there or it isn't.
                        try? await Task.sleep(for: .milliseconds(450))
                        precondition(closeUp.annotations.compactMap { closeUp.view(for: $0)?.alphaValue }.allSatisfy { $0 < 0.01 || $0 > 0.99 }, "Photos shouldn't stay half faded")
                    }
                    for (i, a) in points.enumerated() {
                        precondition(points[..<i].allSatisfy { max(abs($0.x - a.x), abs($0.y - a.y)) > 100 }, "Photos should fade before they overlap")
                    }
                }
                print("Photos while zooming out: \(counts)")
                @MainActor func groupsOnMap() -> [String] {
                    closeUp.annotations.compactMap { $0 as? PhotoMarker }.map { "\($0.photo.id) \($0.group.count)" }.sorted()
                }
                precondition(counts.first! > 3 && counts.last! == 0)
                atlas.navigate(to: hayes)
                await wait("Zoom back in") { thumbnails() > 3 }
                try? await Task.sleep(for: .milliseconds(1_200))
                // The same view has the same groups and covers, after zooming out, in and back, or panning away and back.
                let groupedBefore = groupsOnMap(), viewed = closeUp.visibleMapRect
                for away in [viewed.insetBy(dx: viewed.width * 0.2, dy: viewed.height * 0.2), viewed.offsetBy(dx: viewed.width, dy: 0)] {
                    closeUp.setVisibleMapRect(away, animated: false)
                    try? await Task.sleep(for: .milliseconds(900))
                    closeUp.setVisibleMapRect(viewed, animated: false)
                    try? await Task.sleep(for: .milliseconds(900))
                    precondition(groupsOnMap() == groupedBefore, "Groups shouldn't depend on how you got there")
                }
                // Fog and streets must line up everywhere, including beside the sidebar.
                let map = mapView()!, drawn = map.drawnMapRect
                for corner in [CGPoint(x: 0, y: 0), CGPoint(x: map.bounds.maxX, y: map.bounds.maxY)] {
                    let truth = MKMapPoint(map.convert(corner, toCoordinateFrom: map))
                    let guess = MKMapPoint(x: drawn.minX + drawn.width * corner.x / map.bounds.width,
                                           y: drawn.minY + drawn.height * (map.isFlipped ? corner.y : map.bounds.height - corner.y) / map.bounds.height)
                    let off = hypot(truth.x - guess.x, truth.y - guess.y) / drawn.width * map.bounds.width
                    print("Fog alignment: \(String(format: "%.1f", off)) points off, insets \(map.safeAreaInsets)")
                    precondition(off < 3)
                }
                passed()
            }

            if runs("slider") {
                streets.focus(district: "Mission", in: atlas)
                streets.reference = Date(timeIntervalSince1970: 1_300_000_000 + 80_000 * 5_500)
                streets.window = .year
                await render("District")
                // Drag the time range past the bottom, then let go.
                streets.select(around: middle(of: busiest), radius: 80)
                precondition(streets.vicinity != nil)
                await mouse(.leftMouseDown, 789)
                await wait("Click a time range") { streets.window == .sixMonths }
                precondition(streets.vicinity != nil && streets.panel!.photos.allSatisfy { $0.date >= streets.cutoff! }, "The slider keeps the street, with only what's in its time range")
                streets.select(nil)
                for y in stride(from: 789.0, through: 717, by: -6) { await mouse(.leftMouseDragged, y) }
                await wait("Drag between stops") { streets.window == .threeYears }
                snapshot("Slider-between")
                for y in stride(from: 712.0, through: 502, by: -10) { await mouse(.leftMouseDragged, y) }
                await wait("Drag to the top") { streets.window == .lifetime }
                snapshot("Slider-stretched")
                for y in stride(from: 502.0, through: 882, by: 20) { await mouse(.leftMouseDragged, y) }
                await wait("Drag to the bottom") { streets.window == .month }
                await mouse(.leftMouseUp, 882)
                streets.window = .lifetime
                streets.reference = .now
                passed()
            }

            if runs("place") {
                // Clicking a group on the map shows its photos. MapKit's markers would swallow the click.
                atlas.navigate(to: hayes)
                try? await Task.sleep(for: .milliseconds(500))
                await wait("Return to the photos") { thumbnails() > 3 }
                try? await Task.sleep(for: .milliseconds(800))
                // Photos fill the window, and step in the order they're shown.
                let marks = closeUp.annotations.compactMap { closeUp.view(for: $0) }.filter { $0.image != nil && $0.alphaValue > 0.9 }
                precondition(marks.contains { !$0.subviews.isEmpty }, "Groups should have badges")
                let spots = marks.filter { !$0.subviews.isEmpty }.map { (view: NSView) -> CGPoint in view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }
                let spot = spots.first { open.contains($0) }!
                await click(spot.x, window.frame.height - spot.y)
                await wait("Click a group on the map") { streets.vicinity != nil }
                let group = streets.vicinity!
                precondition(group.isGroup && group.photos.count > 1 && atlas.viewing == nil, "A group opens its grid first")
                precondition(closeUp.annotations.compactMap { $0 as? PhotoMarker }.contains {
                    $0.photo == group.cover && MKMapPoint($0.coordinate).distance(to: group.center) < 1
                }, "The panel starts with the photo that was on the thumbnail")
                precondition(group.lastVisit! >= group.photos.map(\.date).max()!)
                await render("Group")
                streets.select(nil)

                // Clicking the city's name goes back out to all of it.
                let near = closeUp.region.span.latitudeDelta
                await click(150, 175)
                await wait("Click the city's name") { closeUp.region.span.latitudeDelta > near * 3 }
                precondition(streets.city?.id == "SanFrancisco")
                // All of the city's first view is beside the sidebar, not under it.
                try? await Task.sleep(for: .seconds(1.5))
                do {
                    let view = streets.city!.region(for: atlas.mapPhotos), map = closeUp
                    let corners = [(-0.5, -0.5), (0.5, 0.5)].map { (y: Double, x: Double) in
                        map.convert(CLLocationCoordinate2D(latitude: view.center.latitude + y * view.span.latitudeDelta,
                                                           longitude: view.center.longitude + x * view.span.longitudeDelta), toPointTo: map)
                    }
                    precondition(corners.allSatisfy { $0.x >= map.safeAreaInsets.left - 2 && map.bounds.insetBy(dx: -2, dy: -2).contains($0) }, "City view: \(corners), insets \(map.safeAreaInsets)")
                }
                atlas.navigate(to: hayes)
                try? await Task.sleep(for: .milliseconds(500))
                await wait("Come back to the photos") { thumbnails() > 3 }

                // A click between streets gathers what's around it, and looks farther from farther away.
                let inside = middle(of: busiest)
                streets.select(around: inside, radius: 80)
                let small = streets.vicinity!
                streets.select(around: inside, radius: 500)
                let large = streets.vicinity!
                precondition(!small.isGroup && small.photos.count > 10 && small.days > 0 && large.photos.count > small.photos.count)
                precondition(large.photos.allSatisfy { MKMapPoint($0.coordinate).distance(to: inside) < 510 })
                for step in 0..<40 {
                    // Spots on and off the streets. Every photo within reach counts, whatever street it's on.
                    let point = MKMapPoint(x: inside.x + Double(step % 8 - 4) * 900, y: inside.y + Double(step / 8 - 2) * 900)
                    let found = Vicinity(around: point, radius: 80, in: atlas.mapPhotos, history: streets.history)
                    let expected = atlas.mapPhotos.count { MKMapPoint($0.coordinate).distance(to: point) < 79 }
                    precondition((found?.photos.count ?? 0) >= expected)
                }
                streets.select(nil)
                // Now with the mouse, once the panel is out of the way, on a spot with no photo thumbnail.
                try? await Task.sleep(for: .seconds(1))
                let markers = closeUp.annotations.filter { (closeUp.view(for: $0)?.alphaValue ?? 0) > 0.3 }
                    .map { closeUp.convert(closeUp.convert($0.coordinate, toPointTo: closeUp), to: nil) }
                var free: CGPoint?
                for x in stride(from: open.minX, to: open.maxX, by: 23) where free == nil {
                    for y in stride(from: open.minY, to: open.maxY, by: 23) where free == nil {
                        guard markers.allSatisfy({ (mark: CGPoint) -> Bool in abs(mark.x - x) > 60 || abs(mark.y - y) > 60 }) else { continue }
                        let place = MKMapPoint(closeUp.convert(closeUp.convert(CGPoint(x: x, y: y), from: nil), toCoordinateFrom: closeUp))
                        let gap = 25 / MKMetersPerMapPointAtLatitude(place.coordinate.latitude)
                        if streets.overlay!.nearest(to: place, tolerance: gap) == nil, atlas.mapPhotos.contains(where: { MKMapPoint($0.coordinate).distance(to: place) < 80 }) { free = CGPoint(x: x, y: y) }
                    }
                }
                print("Clicking between streets at \(free!), on \(window.contentView!.hitTest(free!).map { String(describing: type(of: $0)) } ?? "nothing")")
                await click(free!.x, window.frame.height - free!.y)
                await wait("Click between streets") { streets.vicinity != nil }
                precondition(!streets.vicinity!.isGroup)
                try? await Task.sleep(for: .milliseconds(500))
                streets.select(nil)
                passed()
            }

            if runs("viewer") {
                /// What has the keyboard.
                @MainActor func focus() async -> String {
                    try? await Task.sleep(for: .milliseconds(300))
                    let responder = window.firstResponder
                    if responder is ViewerEvents.EventView { return "photo" }
                    if responder is NSText { return "text" }
                    return responder === window ? "window" : "other"
                }
                /// A click on one of AppKit's own controls, which waits inside the press for the release.
                @MainActor func tap(_ x: Double, _ y: Double) async {
                    func event(_ type: NSEvent.EventType) -> NSEvent {
                        NSEvent.mouseEvent(with: type, location: .init(x: x, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    }
                    app.postEvent(event(.leftMouseUp), atStart: false)
                    app.sendEvent(event(.leftMouseDown))
                    try? await Task.sleep(for: .milliseconds(300))
                }
                /// What's in the window's toolbar, besides the sidebar's own.
                @MainActor func toolbar() -> [String] { window.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [] }
                let plain = toolbar()
                print("Toolbar on the map: \(plain)")
                let opening = await focus()
                precondition(opening != "text", "Nothing should start in the search field")
                // A clicked spot gathers its photos.
                streets.select(around: middle(of: busiest), radius: 80)
                await wait("Name the place") { streets.place?.isEmpty == false }
                streets.window = .month
                precondition(streets.vicinity != nil && streets.place != nil, "It keeps its name in any time range")
                streets.window = .lifetime
                await render("Street")
                let shown = streets.vicinity!.photos
                let before = window.firstResponder
                await click(mapView()!.safeAreaInsets.left + 8 + PlacePanel.width / 6, 620)
                await wait("Click a photo") { atlas.viewing != nil }
                precondition(shown.contains(atlas.viewing!.photo) && atlas.viewing!.photos == shown && streets.vicinity != nil)
                precondition(atlas.viewing!.origin?.resolve() != nil, "A clicked street thumbnail provides its visible frame")
                let clicked = await focus()
                precondition(clicked == "photo", "An open photo has the keyboard: \(clicked)")
                await render("Viewer")
                let opened = atlas.viewing!.photo
                precondition(atlas.viewerPlace(for: opened) == streets.place)
                @MainActor func activePicture(_ view: NSView) -> PhotoScrollView? {
                    if let picture = view as? PhotoScrollView, picture.picture.animates { return picture }
                    return view.subviews.lazy.compactMap(activePicture).first
                }
                let picture = activePicture(host.view)!
                precondition(picture.zoomKey("+"))
                await wait("Zoom in") { picture.magnification >= 1.5 }
                precondition(picture.zoomKey("0"))
                await wait("Zoom to fit") { picture.magnification == 1 }
                await press(124, "\u{F703}")
                await wait("Next photo") { atlas.viewing?.photo != opened }
                precondition(atlas.viewing!.photo == shown[shown.firstIndex(of: opened)! + 1])
                await press(123, "\u{F702}")
                await wait("Previous photo") { atlas.viewing?.photo == opened }
                let start = shown.firstIndex(of: opened)!
                for _ in 0..<min(5, start) { await press(123, "\u{F702}", delay: .milliseconds(8)) }
                precondition(atlas.viewing?.photo == shown[max(0, start - 5)], "Rapid presses should advance once each")
                // Space leaves the street's panel up.
                await press(49, " ")
                await wait("Back to the street") { atlas.viewing == nil }
                try? await Task.sleep(for: .milliseconds(500))
                let closed = await focus()
                precondition(window.firstResponder === before, "Closing a photo hands the keyboard back to \(String(describing: before)), not \(closed) \(String(describing: window.firstResponder))")
                window.escapes = 0
                await press(53, "\u{1B}")
                await wait("Close the street") { streets.vicinity == nil }
                precondition(window.escapes == 0, "Esc only closes what's open")
                await press(53, "\u{1B}")
                await wait("Close the city") { atlas.sidebarCity == nil && streets.city == nil }
                precondition(window.escapes == 0, "The next Esc closes the city")
                await press(53, "\u{1B}")
                precondition(window.escapes == 1, "With nothing open, Esc is left for whoever else wants it")
                // ⌘F goes to search, and Esc or a click elsewhere leaves it.
                await press(3, "f", flags: .command)
                let finding = await focus()
                precondition(finding == "text", "⌘F should search: \(finding)")
                await press(53, "\u{1B}")
                let left = await focus()
                precondition(left != "text", "Esc should leave an empty search: \(left)")
                await press(3, "f", flags: .command)
                await tap(window.frame.width - 300, 300)
                let away = await focus()
                precondition(away != "text", "Clicking the map should leave search: \(away)")
                streets.select(nil)

                // A photo from a search result takes the keyboard from the field, and doesn't give it back.
                let field = searchField(window.contentView!.superview!)!
                await press(3, "f", flags: .command)
                let editor = field.currentEditor() as! NSTextView
                editor.insertText("October 2016", replacementRange: editor.selectedRange())
                try? await Task.sleep(for: .milliseconds(900))
                await click(118, 121)
                await wait("Open a search result") { atlas.viewing != nil }
                let picked = await focus()
                precondition(picked == "photo", "A search result's photo should have the keyboard: \(picked)")
                await press(53, "\u{1B}")
                await wait("Close the result") { atlas.viewing == nil }
                let after = await focus()
                precondition(after == "window", "Not back to the search field: \(after)")
                window.makeFirstResponder(nil)
                try? await Task.sleep(for: .milliseconds(600))

                // The photo has what's beside the sidebar and under the toolbar.
                atlas.view(opened, among: shown)
                try? await Task.sleep(for: .milliseconds(700))
                @MainActor func photoFrame() -> CGRect {
                    let picture = activePicture(host.view)!
                    return picture.convert(picture.bounds, to: nil)
                }
                let map = mapView()!, sidebar = map.safeAreaInsets.left, bar = map.safeAreaInsets.top
                var frame = photoFrame()
                precondition(sidebar > 200 && abs(frame.minX - sidebar) < 2 && abs(frame.maxX - window.frame.width) < 2 && abs(frame.maxY - (window.frame.height - bar)) < 2,
                             "Beside the sidebar, under the toolbar: \(frame) in \(window.frame.size), insets \(map.safeAreaInsets)")
                await render("Viewer-sidebar")
                snapshot("one-panel/18-viewer-earth")
                @MainActor func darkBehindSidebar() -> Bool {
                    guard let image = capture(always: true) else { return false }
                    let scale = Double(image.width) / window.frame.width
                    let pixels = NSBitmapImageRep(cgImage: image)
                    guard let color = pixels.colorAt(x: Int(4 * scale), y: Int(400 * scale))?.usingColorSpace(.deviceRGB) else { return false }
                    let channels = [color.redComponent, color.greenComponent, color.blueComponent]
                    return channels.max()! < 0.23 && channels.max()! - channels.min()! < 0.03
                }
                precondition(darkBehindSidebar(), "The viewer's backdrop fills the margin behind the sidebar")
                print("Toolbar on a photo: \(toolbar())")
                precondition(toolbar().count > plain.count, "A photo has its buttons in the window's toolbar")
                /// Points from the top left of the window.
                @MainActor func point(_ x: Double, _ y: Double, rest: Duration = .milliseconds(150)) async {
                    app.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: x, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
                    if rest > .zero { try? await Task.sleep(for: rest) }
                }
                precondition(!viewerArrowsShown, "No arrows while the pointer's still")
                // Right away: they leave again if the Mac's own pointer is somewhere else.
                await point(sidebar + 200, 400, rest: .zero)
                precondition(viewerArrowsShown, "Arrows while the pointer moves over the photo")
                await point(100, 400)
                precondition(!viewerArrowsShown, "No arrows over the sidebar")
                await point(sidebar + 210, 400)
                try? await Task.sleep(for: .milliseconds(2_300))
                precondition(!viewerArrowsShown, "Arrows leave a resting pointer")
                atlas.sidebarHidden = true
                try? await Task.sleep(for: .milliseconds(1_200))
                frame = photoFrame()
                precondition(abs(frame.minX) < 2 && abs(frame.maxX - window.frame.width) < 2, "The photo takes the sidebar's room: \(frame)")
                await render("Viewer-wide")
                // The toolbar moves with the photo when the sidebar is gone.
                await tap(113, bar / 2)
                await wait("Back works without the sidebar") { atlas.viewing == nil }
                atlas.view(opened, among: shown)
                atlas.sidebarHidden = false
                try? await Task.sleep(for: .milliseconds(1_200))
                // Back is the first thing in the toolbar beside the sidebar.
                let wide = atlas.sidebarInset
                precondition(abs(wide - 303) < 1 && abs(photoFrame().minX - wide) < 2 && darkBehindSidebar(), "\(photoFrame()) beside \(wide)")
                await tap(wide + 28, bar / 2)
                await wait("Go back beside the sidebar again") { atlas.viewing == nil }
                let backed = await focus()
                precondition(backed == "window", "Back hands the keyboard back: \(backed)")
                try? await Task.sleep(for: .milliseconds(500))
                precondition(toolbar() == plain, "The map's toolbar is empty again: \(toolbar()), was \(plain)")
                // Portrait, landscape and the arrows, to look at.
                let pictures = (0...1).map { Photo(id: "viewer-\($0)", date: opened.date, latitude: opened.latitude, longitude: opened.longitude, kind: .image) }
                for (picture, name) in zip(pictures, ["Viewer-landscape", "Viewer-portrait"]) {
                    atlas.view(picture, among: pictures)
                    await render(name)
                }
                await point(sidebar + 300, 400)
                try? await Task.sleep(for: .milliseconds(400))
                snapshot("Viewer-arrows")
                atlas.closeViewer()
                try? await Task.sleep(for: .milliseconds(500))
                let city = streets.catalog.cities.first { $0.id == "SanFrancisco" }!
                atlas.open(city)
                await wait("City page for the viewer") { settled(city.id) && atlas.sidebarCity == city && !atlas.isFlying && streets.cityPage?.photos.isEmpty == false }
                @MainActor func cityScroll(_ view: NSView) -> NSScrollView? {
                    if let scroll = view as? NSScrollView, abs(scroll.frame.width - PlacePanel.width) < 2,
                       scroll.convert(scroll.bounds, to: nil).midX < atlas.sidebarInset { return scroll }
                    return view.subviews.lazy.compactMap(cityScroll).first
                }
                await wait("Lay out the city page") { cityScroll(host.view) != nil }
                let page = cityScroll(host.view)!
                let pageID = streets.cityPage?.id
                let offset = 360.0
                page.contentView.scroll(to: .init(x: 0, y: offset - page.contentInsets.top))
                page.reflectScrolledClipView(page.contentView)
                streets.select(shown, titled: "San Francisco Photos", sections: nil)
                try? await Task.sleep(for: .milliseconds(500))
                let spot = streets.vicinity?.center
                await click(atlas.sidebarInset + 8 + PlacePanel.width / 6, 620)
                await wait("Open a photo with the city and place both open") { atlas.viewing != nil }
                precondition(atlas.viewing?.origin?.resolve() != nil)
                await render("one-panel/19-viewer-city")
                precondition(darkBehindSidebar() && abs(photoFrame().minX - atlas.sidebarInset) < 2)
                await press(124, "\u{F703}")
                await tap(atlas.sidebarInset + 28, bar / 2)
                await wait("Back works beside the city page") { atlas.viewing == nil }
                precondition(atlas.sidebarCity == city && streets.cityPage?.id == pageID && streets.vicinity?.center.x == spot?.x &&
                             abs(page.contentView.bounds.minY + page.contentInsets.top - offset) < 2)
                atlas.closePanel()
                // Choosing somewhere leaves the photo.
                atlas.view(opened, among: shown)
                try? await Task.sleep(for: .milliseconds(500))
                atlas.open(streets.city!)
                precondition(atlas.viewing == nil, "Going to a city closes the photo")
                try? await Task.sleep(for: .seconds(2))

                // On the map, a photo opens with the rest of its day.
                atlas.view(opened)
                await wait("Find the rest of the day") { atlas.viewing!.photos.count > 1 }
                precondition(zip(atlas.viewing!.photos, atlas.viewing!.photos.dropFirst()).allSatisfy { $0.date <= $1.date })
                await press(53, "\u{1B}")
                await wait("Close with Esc") { atlas.viewing == nil }
                atlas.view(shown.first!, among: shown)
                try? await Task.sleep(for: .milliseconds(350))
                await press(123, "\u{F702}")
                precondition(atlas.viewing?.photo == shown.first)
                atlas.view(shown.last!, among: shown)
                try? await Task.sleep(for: .milliseconds(350))
                await press(124, "\u{F703}")
                precondition(atlas.viewing?.photo == shown.last)
                await press(53, "\u{1B}")
                await wait("Stay within the first and last photo") { atlas.viewing == nil }
                // ⌘C copies the picture, and sharing hands over a JPEG, or the movie itself.
                viewerPasteboard = NSPasteboard.withUniqueName()
                atlas.view(opened, among: [opened])
                try? await Task.sleep(for: .milliseconds(400))
                await press(8, "c", flags: .command)
                await wait("Copy a photo") { viewerPasteboard.canReadObject(forClasses: [NSImage.self]) }
                await press(53, "\u{1B}")
                await wait("Close after copying") { atlas.viewing == nil }
                viewerPasteboard.releaseGlobally()
                PhotoLibrary.liveFiles = try! await makeLivePhoto(in: URL(filePath: ".build/Smoke"))
                PhotoLibrary.videoURL = PhotoLibrary.liveFiles[1]
                var shared: Data?
                _ = sharingItem(for: opened).loadDataRepresentation(for: .jpeg) { data, _ in Task { @MainActor in shared = data } }
                await wait("Share a photo") { shared != nil }
                precondition(shared!.starts(with: [0xFF, 0xD8]))
                let video = Photo(id: "viewer-video", date: .now, latitude: 0, longitude: 0, kind: .video)
                let movieSize = try! Data(contentsOf: PhotoLibrary.videoURL!).count
                var movie: Int?
                _ = sharingItem(for: video).loadFileRepresentation(for: .quickTimeMovie) { url, _, _ in
                    let size = url.flatMap { try? Data(contentsOf: $0).count } ?? -1
                    Task { @MainActor in movie = size }
                }
                await wait("Share a video") { movie != nil }
                precondition(movie == movieSize)

                @MainActor func playerView(_ view: NSView) -> AVPlayerView? {
                    view as? AVPlayerView ?? view.subviews.lazy.compactMap(playerView).first
                }
                atlas.view(video, among: [video, opened])
                try? await Task.sleep(for: .milliseconds(150))
                await press(49, " ")
                precondition(atlas.viewing?.photo == video, "Space during a video download should not close the viewer")
                // As after clicking the video's controls.
                await wait("Show the player") { playerView(host.view) != nil }
                await render("Viewer-video")
                try? await Task.sleep(for: .milliseconds(400))
                window.makeFirstResponder(playerView(host.view))
                await press(124, "\u{F703}")
                await wait("Page on from a focused video") { atlas.viewing?.photo == opened }
                await press(123, "\u{F702}")
                await wait("Show the player again") { playerView(host.view) != nil }
                window.makeFirstResponder(playerView(host.view))
                await press(53, "\u{1B}")
                await wait("Close a focused video") { atlas.viewing == nil }

                let live = Photo(id: "viewer-live", date: .now, latitude: 0, longitude: 0, kind: .live)
                atlas.view(opened, among: [opened, live])
                try? await Task.sleep(for: .milliseconds(400))
                precondition(PhotoLibrary.liveRequests.isEmpty, "Don't download motion for neighboring pages")
                await press(124, "\u{F703}")
                await wait("Load Live Photo") { PhotoLibrary.liveRequests == [live.id] }
                await wait("Keep the still offline") { activePicture(host.view)?.picture.image != nil }
                @MainActor func badge() -> NSView? {
                    activePicture(host.view)?.subviews.first { String(describing: type(of: $0)).contains("Badge") }
                }
                await wait("Show the Live badge") { badge()?.isHidden == false }
                await render("Live")
                precondition(activePicture(host.view)!.zoomKey("+"))
                await wait("Hide the badge while zoomed") { badge()?.isHidden == true }
                precondition(activePicture(host.view)!.zoomKey("0"))
                await wait("Bring the badge back") { badge()?.isHidden == false }
                await press(53, "\u{1B}")
                await wait("Close the Live Photo") { atlas.viewing == nil }
                passed()
            }

            if runs("search") {
                // Search from the sidebar's own field, which stays put over the list and over a city's page.
                @MainActor func field() -> NSSearchField { searchField(window.contentView!.superview!)! }
                @MainActor func fieldFrame() -> CGRect { field().convert(field().bounds, to: nil) }
                @MainActor func enter(_ text: String) async {
                    window.makeFirstResponder(field())
                    let editor = field().currentEditor() as! NSTextView
                    editor.selectAll(nil)
                    editor.insertText(text, replacementRange: editor.selectedRange())
                    try? await Task.sleep(for: .milliseconds(900))
                }
                /// The city's page, which scrolls on its own.
                @MainActor func page() -> NSScrollView? {
                    func find(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(find) }
                    return find(window.contentView!.superview!).first { scroll in
                        let frame = scroll.convert(scroll.bounds, to: nil)
                        return frame.minX < 20 && (280...310).contains(frame.width) && scroll.documentView.map { !($0 is NSTableView) } == true
                    }
                }
                @MainActor func offset() -> Double { page()!.contentView.bounds.minY }
                @MainActor func scroll(by distance: Double) async {
                    let page = page()!
                    page.contentView.scroll(to: CGPoint(x: 0, y: page.contentView.bounds.minY + distance))
                    page.reflectScrolledClipView(page.contentView)
                    try? await Task.sleep(for: .milliseconds(500))
                }
                @MainActor func city(_ id: String) -> City { streets.catalog.cities.first { $0.id == id }! }
                let unsearched = atlas.region!, home = atlas.sidebarCity!
                let resting = fieldFrame()
                @MainActor func stayedPut(_ what: String) {
                    let now = fieldFrame()
                    precondition(abs(now.minX - resting.minX) < 1 && abs(now.maxY - resting.maxY) < 1, "\(what): the field moved from \(resting) to \(now)")
                }

                atlas.openEarth()
                await wait("Back to the list") { atlas.sidebarCity == nil && !atlas.isFlying }
                window.makeFirstResponder(field())
                try? await Task.sleep(for: .milliseconds(300))
                precondition(atlas.sidebarCity == nil && field().currentEditor() != nil, "Focusing the empty field changes nothing")
                window.makeFirstResponder(nil)
                await render("one-panel/search-list")
                stayedPut("On the list")

                atlas.open(home)
                await motion("city-rise", delays: [8, 30, 45, 45, 55, 70, 90])
                await wait("Open the city") { atlas.sidebarCity == home && streets.cityPage?.photos.isEmpty == false && !atlas.isFlying }
                await render("one-panel/search-city")
                stayedPut("On the city's page")
                await scroll(by: 260)
                let read = offset()
                precondition(read > 100, "The page scrolled: \(read)")
                await render("one-panel/search-city-scrolled")
                stayedPut("Scrolled")

                // Results take the page's place, and clearing brings it back where it was, however you clear.
                await enter("October 2016")
                await render("one-panel/search-results")
                stayedPut("With results")
                let cell = field().cell as! NSSearchFieldCell
                let cancel = field().convert(cell.cancelButtonRect(forBounds: field().bounds), to: nil)
                app.postEvent(NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: cancel.midX, y: cancel.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                app.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: cancel.midX, y: cancel.midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                await wait("The clear button empties the field") { field().stringValue.isEmpty }
                try? await Task.sleep(for: .milliseconds(400))
                precondition(atlas.sidebarCity == home && abs(offset() - read) < 1, "The page is as it was: \(offset()), not \(read)")
                await enter("October 2016")
                await enter("")
                precondition(atlas.sidebarCity == home && abs(offset() - read) < 1, "Deleting the words brings the page back: \(offset())")
                await enter("October 2016")
                await press(53, "\u{1B}")
                await wait("Esc empties the field") { field().stringValue.isEmpty }
                try? await Task.sleep(for: .milliseconds(400))
                precondition(atlas.sidebarCity == home && abs(offset() - read) < 1, "Esc closes only search: \(offset())")
                await render("one-panel/search-cleared")

                await enter("October 2016")
                await click(118, 121)
                await wait("Open a month's photos") { atlas.viewing != nil }
                // It listens for keys once it's on screen, a moment after it's open.
                try? await Task.sleep(for: .milliseconds(600))
                let month = atlas.viewing!.photos
                precondition(month.count > 1 && month.allSatisfy { streets.city!.calendar.component(.year, from: $0.date) == 2016 && streets.city!.calendar.component(.month, from: $0.date) == 10 })
                precondition(atlas.viewing?.photo == month.first && zip(month, month.dropFirst()).allSatisfy { $0.date <= $1.date })
                await render("one-panel/search-photo")
                await press(53, "\u{1B}")
                await wait("Close the month") { atlas.viewing == nil }
                let named = streets.history!.photos.keys.map { streets.history!.segments[$0].name }.filter { $0.count > 6 }
                let common = Dictionary(grouping: named) { $0 }.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }!.key
                await enter(common)
                snapshot("one-panel/search-street")
                await click(118, 121)
                await wait("Show a street's photos") { streets.place == common && streets.vicinity?.photos.isEmpty == false }
                await render("one-panel/search-panel")
                precondition(streets.place == common, "The panel stays while the map gets there")
                // The two X's are level, with the page scrolled behind the field.
                await scroll(by: 260 - offset())
                await render("one-panel/search-city-scrolled-panel")
                @MainActor func buttons(_ view: NSView) -> [CGRect] {
                    view is UnderToolbar.Host ? [view.convert(view.bounds, to: nil)] : view.subviews.flatMap(buttons)
                }
                let close = buttons(window.contentView!.superview!).filter { !$0.isEmpty }
                let page = close.first { $0.maxX < SidebarWidth.column + 8 }!, panel = close.first { $0.minX > SidebarWidth.column + 8 }!
                precondition(abs(page.maxY - panel.maxY) < 0.5 && abs(window.frame.height - page.maxY - 16) < 0.5, "Both X's level: \(close)")
                precondition(abs(page.minY - fieldFrame().maxY - 10) < 3, "About 10 points from X to field: \(page), \(fieldFrame())")
                await enter("October 2016, November 2017, December 2018")
                precondition(streets.place == common, "An open panel stays until a result is picked")
                snapshot("one-panel/search-long")
                (field().currentEditor() as? NSTextView)?.selectAll(nil)
                try? await Task.sleep(for: .milliseconds(300))
                snapshot("one-panel/search-selection")
                await enter("")
                window.makeFirstResponder(nil)
                precondition(streets.place == common)
                streets.select(nil)

                await enter(city("Boston").title)
                await click(118, 121)
                await wait("A city opens its page") { atlas.sidebarCity?.id == "Boston" && field().stringValue.isEmpty && !atlas.isFlying }
                atlas.openEarth()
                await wait("Earth again") { atlas.sidebarCity == nil && !atlas.isFlying }

                // ⌘F brings a hidden sidebar back.
                withAnimation { atlas.sidebarHidden = true }
                await wait("Hide the sidebar") { mapView()!.safeAreaInsets.left < 2 }
                try? await Task.sleep(for: .milliseconds(600))
                precondition(field().currentEditor() == nil)
                await press(3, "f", flags: .command)
                await wait("⌘F shows the sidebar and focuses the field") { !atlas.sidebarHidden && mapView()!.safeAreaInsets.left > 200 && field().currentEditor() != nil }
                window.makeFirstResponder(nil)

                // A city with nothing to show, and a photo as bright as they come behind the field and buttons.
                atlas.open(city("Deadwood"))
                await wait("A city without a photo") { atlas.sidebarCity?.id == "Deadwood" && !atlas.isFlying }
                await render("one-panel/search-city-no-photo")
                stayedPut("Without a photo")
                PhotoLibrary.standIn = NSImage(size: CGSize(width: 900, height: 600), flipped: false) { bounds in
                    NSGradient(starting: NSColor(white: 0.86, alpha: 1), ending: .white)!.draw(in: bounds, angle: 90)
                    return true
                }
                atlas.open(home)
                await wait("A bright city") { atlas.sidebarCity == home && streets.cityPage?.photos.isEmpty == false && !atlas.isFlying }
                await render("one-panel/search-city-bright")
                await scroll(by: 20)
                await render("one-panel/search-city-bright-scrolling")
                await scroll(by: 240)
                await render("one-panel/search-city-bright-scrolled")
                PhotoLibrary.standIn = nil
                // A real click on the X, which lies under the toolbar.
                let cross = buttons(window.contentView!.superview!).first { !$0.isEmpty && $0.maxX < SidebarWidth.column + 8 }!
                app.sendEvent(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: cross.midX, y: cross.midY), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                await motion("city-fall", delays: [8, 30, 45, 45, 55, 70, 90])
                await wait("Close the bright city") { atlas.sidebarCity == nil && !atlas.isFlying }
                atlas.navigate(to: unsearched)
                await wait("Back from searching") { settled("SanFrancisco") }
                // Return opens the first result. The keyboard sends a carriage return, so the test does too.
                let boston = city("Boston")
                await enter(boston.title)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    app.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: "\r",
                                                   charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
                    try? await Task.sleep(for: .milliseconds(90))
                }
                await wait("Return opens the first city") { atlas.sidebarCity == boston && field().stringValue.isEmpty }

                // Trips are found by a word of their title, or by a place that isn't in it, and open as their row in Trips does.
                let trips = atlas.searchTripRows
                let input = Search.Input(photos: atlas.mapPhotos, catalog: streets.catalog.cities, city: nil, history: nil,
                                         familiar: list.familiar, tripRows: trips, tripPlaces: atlas.searchTripPlaces)
                func tripIDs(_ found: [Search.Match]) -> [TripList.Row.ID] {
                    found.compactMap { match in
                        if case .trip(let id) = match.action { return id }
                        return nil
                    }
                }
                /// Words from a trip's title.
                func titleWords(_ row: TripList.Row) -> [String] {
                    (row.title ?? "").split(separator: " ").map(String.init).filter { $0.count > 3 }
                }
                func isTrip(_ match: Search.Match) -> Bool {
                    if case .trip = match.action { return true }
                    return false
                }
                /// Words for the places a trip went to that no city goes by, so Return finds trips and nothing else.
                @MainActor func placeWords(_ row: TripList.Row) -> [String] {
                    (atlas.searchTripPlaces[row.id] ?? []).filter { word in
                        word.count > 3 && !streets.catalog.cities.contains { $0.names.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil } }
                    }
                }
                precondition(trips.contains { !titleWords($0).isEmpty }, "No trip has a title word to search")
                let titled = trips.first { !titleWords($0).isEmpty }!
                let word = titleWords(titled)[0]
                precondition(tripIDs(Search.matches(word, in: input)).contains(titled.id), "A trip by a word of its title: \(word)")
                var beyond: (row: TripList.Row, place: String)?
                for row in trips where beyond == nil {
                    if let place = (atlas.searchTripPlaces[row.id] ?? []).first(where: { $0.count > 3 && !(row.title ?? "").contains($0) }) {
                        beyond = (row, place)
                    }
                }
                precondition(beyond != nil, "No trip has a place that isn't in its title")
                let away = beyond!
                precondition(tripIDs(Search.matches(away.place, in: input)).contains(away.row.id), "A trip by a place that isn't in its title: \(away.place)")

                // One that's older than the time range opens, and the range goes back to All Time. A word that finds only it,
                // so Return has nothing else to pick.
                var alone: (row: TripList.Row, word: String)?
                for row in trips where alone == nil {
                    for candidate in placeWords(row) where alone == nil {
                        let found = Search.matches(candidate, in: input)
                        if found.count == 1, isTrip(found[0]), tripIDs(found).contains(row.id) {
                            alone = (row, candidate)
                        }
                    }
                }
                precondition(alone != nil, "No word finds only trips, one of them this one")
                let old = alone!
                streets.window = .month
                await enter(old.word)
                await press(36, "\r")
                await wait("Return opens an older trip") { atlas.openTrip?.row.id == old.row.id && !atlas.isFlying }
                precondition(streets.window == .lifetime, "An older trip sets the range to All Time: \(streets.window)")
                atlas.closeTrip()
                await wait("Close the trip") { atlas.openTrip == nil && !atlas.isFlying }

                // Down picks the second result, and Return opens it; the list underneath stays where it was.
                let pair = trips.lazy.flatMap { row in placeWords(row).map { (row, $0) } }.first { _, candidate in
                    let found = Search.matches(candidate, in: input)
                    return found.count > 1 && isTrip(found[1])
                }
                precondition(pair != nil, "No word finds a trip second")
                let word2 = pair!.1
                let second = Search.matches(word2, in: input)[1]
                atlas.openEarth()
                await wait("Earth before the second result") { atlas.sidebarCity == nil && !atlas.isFlying }
                await enter(word2)
                // The first Down highlights the first result, and the next the second.
                await press(125, "\u{F701}")
                await press(125, "\u{F701}")
                await press(36, "\r")
                if case .trip(let id) = second.action {
                    await wait("Return opens the second result") { atlas.openTrip?.row.id == id && !atlas.isFlying }
                }
                passed()
            }

            if runs("places") {
                try? await Task.sleep(for: .seconds(1))
                await wait("Choose city photos") { atlas.covers.photos.count == streets.lights!.cities.count }
                // Anywhere you've been leads to photos, even where you only passed through.
                let history = streets.history!
                let lit = Set(history.visits.map(\.segment)).sorted(), started = Date.now
                let samples = stride(from: 0, to: lit.count, by: max(1, lit.count / 100)).map { Vicinity(around: middle(of: lit[$0]), radius: 80, in: atlas.mapPhotos, history: history) }
                print("Looked around \(samples.count) streets, \(Int(Date.now.timeIntervalSince(started) * 1000) / samples.count) ms each")
                precondition(samples.allSatisfy { $0?.photos.isEmpty == false })
                // Nothing to see far from anywhere you've been.
                streets.select(around: middle(of: busiest), radius: 80)
                streets.select(around: MKMapPoint(CLLocationCoordinate2D(latitude: 37.70, longitude: -122.60)), radius: 80)
                precondition(streets.vicinity == nil)

                // A city opens on the part you know, with some room around it.
                let known = streets.city!.region(for: atlas.mapPhotos.filter { streets.city!.contains($0.coordinate) })
                print("SF opens \(Int(known.span.latitudeDelta * 111_000)) m tall, down from \(Int(sfRegion.span.latitudeDelta * 111_000)), around \(known.center.latitude)")
                let reach = (known.center.latitude - known.span.latitudeDelta / 2)...(known.center.latitude + known.span.latitudeDelta / 2)
                // Nearly all the synthetic photos are between these.
                precondition(known.span.latitudeDelta < sfRegion.span.latitudeDelta && reach.contains(37.766) && reach.contains(37.783))

                // Overlapping bounding boxes resolve to the city around the map center.
                for city in streets.catalog.cities {
                    let c = city.region.center
                    let box = Bounds(south: c.latitude - 0.02, north: c.latitude + 0.02, west: c.longitude - 0.02, east: c.longitude + 0.02)
                    streets.locate(box)
                    precondition(streets.city == city, "\(city.title) opened \(streets.city?.title ?? "nothing")")
                }
                // San Francisco up close, and the Bay Area from farther out.
                if let bay = streets.catalog.cities.first(where: { $0.id == "BayArea" }) {
                    streets.locate(Bounds(south: 37.70, north: 37.83, west: -122.52, east: -122.36))
                    precondition(streets.city?.id == "SanFrancisco")
                    streets.locate(Bounds(south: 37.42, north: 38.12, west: -122.80, east: -122.08))
                    precondition(streets.city == bay)
                }
                streets.locate(Bounds(south: 10, north: 11, west: -40, east: -39))
                precondition(streets.city == nil)

                let boston = streets.catalog.cities.first { $0.id == "Boston" }!
                // The time range reaches back to the last trip there, even if it was set to less.
                streets.window = .month
                atlas.navigate(to: boston.region)
                await wait("Open Boston") { settled("Boston") }
                let latest = streets.history!.visits.map(\.date).max()!
                precondition(streets.window != .month && streets.window.start(ending: .now, calendar: boston.calendar).map { $0 <= latest } ?? true)
                let visit = streets.history!.visits.first!
                let geometry = streets.history!.geometry, point = geometry.points[geometry.range(visit.segment)][geometry.range(visit.segment).lowerBound]
                precondition(streets.overlay!.nearest(to: point, tolerance: 1) != nil)
                streets.select(around: point, radius: 80)
                precondition(streets.vicinity != nil)

                await atlas.playDay(visit.date)
                precondition(atlas.flyby.isActive && atlas.flyby.current == atlas.selection && streets.vicinity == nil)
                if atlas.flyby.count > 1 {
                    atlas.flyby.togglePlayback()
                    atlas.flyby.next()
                    precondition(!atlas.flyby.isPlaying && atlas.flyby.position == 1)
                    atlas.flyby.previous()
                    precondition(atlas.flyby.position == 0)
                }
                await render("Photo")
                atlas.flyby.stop()
                precondition(!atlas.flyby.isActive)
                passed()
            }

            if runs("travel") {
                let history = streets.history!
                // Far-off cities fade in. Lone stops still show, on or off the streets.
                let mexico = streets.catalog.cities.first { $0.id == "MexicoCity" }!
                streets.window = .lifetime
                atlas.navigate(to: mexico.region)
                try? await Task.sleep(for: .milliseconds(300))
                snapshot("Jump")
                await wait("Open Mexico City") { settled("MexicoCity") }
                let lone = streets.overlay!.atmosphere.beacons.filter { $0.alone > 0.8 }.count
                print("Lone stops: \(lone) of \(streets.history!.places.spots.count) places")
                precondition(lone >= 4)
                let dots = streets.overlay!.atmosphere.dots!.items
                print("Dots: \(dots.count)")
                precondition(dots.count { $0.from == 0 } >= 4 && dots.allSatisfy { $0.power! > 0 && $0.power! <= 1 }, "Lone stops get a dot")
                precondition(dots.contains { $0.from > 0 && $0.light < 0.8 }, "A photo or two stays dark until you're close")
                await render("Mexico")
                atlas.navigate(to: MKCoordinateRegion(center: .init(latitude: 19.42, longitude: -99.1), latitudinalMeters: 62_000, longitudinalMeters: 62_000))
                await render("Mexico-wide")
                atlas.navigate(to: MKCoordinateRegion(center: .init(latitude: 19.257, longitude: -99.103), latitudinalMeters: 5_000, longitudinalMeters: 5_000))
                await render("Mexico-close")
                // Going back is instant, and a library that hasn't changed doesn't start over.
                let sf = streets.catalog.cities.first { $0.id == "SanFrancisco" }!, before = streets.history!.id
                atlas.navigate(to: sf.region)
                await wait("Return to SF") { streets.city == sf }
                precondition(streets.history?.id == history.id && streets.overlay != nil, "SF should still be ready")
                await render("SF-wide")
                atlas.navigate(to: mexico.region)
                await wait("Return to Mexico City") { streets.city == mexico }
                precondition(streets.history?.id == before && streets.overlay != nil)
                let version = atlas.libraryVersion
                atlas.refresh()
                await wait("Refresh") { atlas.progress == nil }
                precondition(atlas.libraryVersion == version && streets.history?.id == before)
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                print("Peak memory: \(usage.ru_maxrss / 1_048_576) MB")

                // A trip to several places opens on its journey. Picking a place flies there with its streets, and Esc goes back out.
                atlas.openEarth()
                await wait("Earth for the journey") { atlas.sidebarCity == nil && !atlas.isFlying }
                let row = atlas.searchTripRows.max { $0.places.count < $1.places.count }!
                precondition(row.places.count > 1, "The library has no trip to several places")
                atlas.openSearchedTrip(row.id)
                await wait("Open the trip") { atlas.openTrip?.row.id == row.id && !atlas.isFlying }
                let trip = atlas.openTrip!
                precondition(trip.journey != nil && atlas.tripPlace == nil, "A trip to several places opens on its journey")
                await wait("Draw the journey") { (drawnLines()?.ink ?? 0) > 0 && !atlas.isFlying }
                try? await Task.sleep(for: .seconds(3))
                let journey = drawnLines()!.ink
                // A photo or a few wait beside each place. Pointing at one points at the place, and a click goes there.
                @MainActor func tripPhotos() -> [PhotoMarker] {
                    let map = mapView()!
                    return map.annotations.compactMap { $0 as? PhotoMarker }.filter { !$0.spots.isEmpty && (map.view(for: $0)?.alphaValue ?? 0) > 0.99 }
                }
                let places = trip.groups.filter(\.isDestination).count
                await wait("Photos beside the journey") { Set(tripPhotos().map { $0.spots[0].x }).count > 1 }
                precondition(tripPhotos().count <= max(6, places), "\(tripPhotos().count) photos for \(places) places")
                await render("Trip-journey")
                @MainActor func clickPhoto(_ marker: PhotoMarker) async {
                    let thumb = mapView()!.view(for: marker)!, middle = thumb.convert(CGPoint(x: thumb.bounds.midX, y: thumb.bounds.midY), to: nil)
                    await click(middle.x, window.frame.height - middle.y)
                }
                let index = trip.groups.indices.first { trip.groups[$0].city != nil }!
                let guide = mapView()!.delegate as! PhotoMap.Coordinator
                let sign = tripPhotos().first { marker in trip.groups[index].photos.contains { $0.id == marker.photo.id } }!
                guide.pointerMoved(to: mapView()!.convert(sign.coordinate, toPointTo: mapView()!))
                precondition(guide.overviewHit?.hasPrefix("place ") == true, "Pointing at a city's photo points at its dot")
                guide.pointerMoved(to: nil)
                precondition(guide.overviewHit == nil)
                await clickPhoto(sign)
                precondition(atlas.viewing == nil, "A city's photo on a journey goes to the city")
                await wait("Fly to a place of the trip") { atlas.tripPlace == index && streets.city == trip.groups[index].city && !atlas.isFlying }
                await wait("The journey goes away") { (drawnLines()?.ink ?? 0) < journey * 0.02 }
                await wait("Photos in the city") { tripPhotos().contains { marker in trip.groups[index].photos.contains { $0.id == marker.photo.id } } }
                // There, a photo opens among the trip's.
                let picked = tripPhotos()[0]
                await clickPhoto(picked)
                await wait("Open a photo of the trip") { atlas.viewing?.photo == picked.photo }
                precondition(atlas.viewing!.photos.count > 1, "It opens among the rest of the trip's")
                await press(53, "\u{1B}")
                await wait("Back to the city") { atlas.viewing == nil && atlas.tripPlace == index }
                await render("Trip-place")
                // The city's page is beside Trips.
                precondition(atlas.tripPage?.place == index && atlas.hasPanel && atlas.sidebarCity == nil)
                await wait("The city's page fills in") { atlas.tripPage?.album.isOrdered == true && atlas.tripPage?.coverage != nil }
                // Through the app, as the buttons up here get their clicks before the window does.
                let corner = CGPoint(x: 311 + PlacePanel.width - 27, y: window.frame.height - 33)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    app.sendEvent(NSEvent.mouseEvent(with: type, location: corner, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                }
                await wait("Its close button goes back to the trip") { atlas.tripPlace == nil && atlas.openTrip?.row.id == row.id && !atlas.isFlying }
                precondition(!atlas.hasPanel, "A journey has the map to itself")
                atlas.showTripPlace(index)
                await wait("Once more") { atlas.tripPage != nil && !atlas.isFlying }
                await press(53, "\u{1B}")
                await wait("Esc goes back to the whole trip") { atlas.tripPlace == nil && atlas.openTrip?.row.id == row.id && !atlas.isFlying }
                await wait("The journey draws again") { (drawnLines()?.ink ?? 0) > journey * 0.95 }
                await press(53, "\u{1B}")
                await wait("Esc again goes to Trips") { atlas.openTrip == nil && atlas.overview == .trips && !atlas.isFlying }

                // Closing the panel of a dot outside your cities goes back out to them, even while the map's still on its way in.
                let base = atlas.mapPhotos.count, later = atlas.mapPhotos.map(\.date).max()!.addingTimeInterval(86_400 * 30)
                // Out on the plains, far from any city, and after everything else, or it looks like flying back and forth.
                let plains = (0..<12).map { i in
                    Photo(id: "plains-\(i)", date: later.addingTimeInterval(Double(i) * 600), latitude: 45, longitude: -101, kind: .image)
                }
                PhotoLibrary.snapshot = atlas.mapPhotos + plains
                atlas.refresh()
                await wait("Add a place on the plains") {
                    atlas.progress == nil && atlas.mapPhotos.count == base + plains.count && streets.remotePlaces.contains { $0.photoCount == plains.count }
                }
                atlas.pickOverview(.cities)
                await wait("Earth for a dot") { atlas.overview == .cities && !atlas.isFlying && !atlas.isMapMoving }
                try? await Task.sleep(for: .seconds(1))
                let map = mapView()!, coordinator = map.delegate as! PhotoMap.Coordinator, wide = map.visibleMapRect
                @MainActor func dot() -> CGPoint? {
                    let scale = map.bounds.width / map.drawnMapRect.width
                    for y in stride(from: 40.0, to: map.bounds.height - 40, by: 10) {
                        for x in stride(from: map.safeAreaInsets.left + 20, to: map.bounds.width - 20, by: 10) {
                            let at = CGPoint(x: x, y: y)
                            if let light = coordinator.light(at: MKMapPoint(map.convert(at, toCoordinateFrom: map)), scale: scale), light.city == nil { return at }
                        }
                    }
                    return nil
                }
                for seconds in [0.2, 0.5, 0.8, 1.1, 4] {
                    guard let at = dot() else { preconditionFailure("No dot outside the cities") }
                    coordinator.pick(at: at)
                    precondition(atlas.hasPanel, "A dot opens its panel")
                    try? await Task.sleep(for: .seconds(seconds))
                    if seconds == 4 { precondition(map.visibleMapRect.width < wide.width / 10, "A dot zooms in") }
                    atlas.closePlace()
                    try? await Task.sleep(for: .seconds(3))
                    await wait("Back out after \(seconds) s") {
                        !atlas.hasPanel && !atlas.isFlying && abs(map.visibleMapRect.width - wide.width) < wide.width * 0.02
                            && abs(map.visibleMapRect.midX - wide.midX) < wide.width * 0.02
                    }
                }
                passed()
            }

            for round in 1...5 where runs("stress\(round)") {
                await stress(round)
                passed()
            }

            print("No part of the test by that name.")
            exit(2)
        }
        app.run()
    }

    private static func makeAdventures() throws -> CityCatalog {
        let west = [(37.766, -122.480), (37.769, -122.472), (37.765, -122.465)]
        let east = [(37.761, -122.415), (37.763, -122.408), (37.767, -122.401)]
        let finishes = [(37.770, -122.394)]
        let folder = URL(filePath: ".build/Smoke")
        func makeCity(_ id: String, title: String, stops: [(Double, Double)]) throws -> City {
            let file = folder.appending(path: "\(id).json")
            let sections = zip(stops, stops.dropFirst()).enumerated().map { i, pair in
                let (a, b) = pair
                let points = [SIMD2(a.1, a.0), SIMD2((a.1 + b.1) / 2, (a.0 + b.0) / 2 + 0.0017), SIMD2(b.1, b.0)]
                let meters = MKMapPoint(.init(latitude: a.0, longitude: a.1)).distance(to: MKMapPoint(.init(latitude: b.0, longitude: b.1)))
                return StreetSegment(a: i, b: i + 1, name: "Shore Road", district: "", meters: meters, points: points)
            }
            try JSONEncoder().encode(sections).write(to: file)
            let bounds = Bounds(south: stops.map(\.0).min()! - 0.004, north: stops.map(\.0).max()! + 0.004,
                                west: stops.map(\.1).min()! - 0.003, east: stops.map(\.1).max()! + 0.003)
            let outline = [[bounds.west, bounds.south], [bounds.east, bounds.south],
                           [bounds.east, bounds.north], [bounds.west, bounds.north]]
            let record: [String: Any] = [
                "id": id, "title": title, "region": "California", "zone": "America/Los_Angeles",
                "center": [stops[1].0, stops[1].1], "bounds": [bounds.west, bounds.south, bounds.east, bounds.north],
                "outline": [outline]
            ]
            var city = try JSONDecoder().decode(City.self, from: JSONSerialization.data(withJSONObject: record))
            city.fileURL = file
            return city
        }
        let shore = [(38.015, -122.935), (38.08, -122.91), (38.145, -122.885)]
        let towns = try [makeCity("SyntheticShore", title: "Shoreline", stops: shore), makeCity("SyntheticPark", title: "Parkside", stops: west),
                         makeCity("SyntheticHarbor", title: "Harbor", stops: east)]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: .now)!
        let start = calendar.date(byAdding: .day, value: -5, to: morning)!
        func photos(_ stops: [(Double, Double)], start: Date, prefix: String) -> [Photo] {
            stops.enumerated().flatMap { i, stop in
                [0, 1].map { pass in
                    Photo(id: "adventure-\(prefix)-\(i)-\(pass)", date: start.addingTimeInterval(Double(i * 850 + pass * 115)),
                          latitude: stop.0, longitude: stop.1, kind: .image)
                }
            }
        }
        let hills = (0..<6).map { i -> (Double, Double) in
            let latitude = 38.02 + Double(i % 2) * 0.0015
            let longitude = -122.93 + Double(i) * 0.008
            return (latitude, longitude)
        }
        let other = City.bundled.first { $0.id == "Boston" }!
        let otherPlace = other.region.center
        let visits = (0..<13).map { i in
            Photo(id: "adventure-other-\(i)", date: start.addingTimeInterval(-Double(i + 1) * 86_400),
                  latitude: otherPlace.latitude, longitude: otherPlace.longitude, kind: .image)
        }
        let regularStops = [west[1], east[1]].enumerated().flatMap { j, stop in
            (0..<15).map { i in
                let seconds = Double(86_400 + j * 3600 + i * 15)
                return Photo(id: "adventure-regular-\(j)-\(i)", date: start.addingTimeInterval(seconds),
                             latitude: stop.0, longitude: stop.1, kind: .image)
            }
        }
        // Walks near the hills, each on new ground.
        let walks = (0..<6).flatMap { n -> [Photo] in
            let north = 0.02 * Double(n + 1), before = Double(40 + n * 70) * 86_400
            let stops = hills.map { stop -> (Double, Double) in (stop.0 + north, stop.1) }
            return photos(stops, start: start.addingTimeInterval(-before), prefix: "walk\(n)")
        }
        PhotoLibrary.snapshot = photos(west + east + finishes, start: start, prefix: "bay") + walks
            + photos(hills, start: start.addingTimeInterval(-18 * 86_400), prefix: "hike") + visits + regularStops
        let empty = try makeCity("SyntheticRidge", title: "Pine Ridge", stops: [(38.5, -122.5), (38.51, -122.5), (38.52, -122.5)])
        return CityCatalog(bundled: towns + [other, empty], directory: folder.appending(path: "SyntheticImports"))
    }
}
