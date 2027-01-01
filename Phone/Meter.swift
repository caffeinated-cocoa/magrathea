#if DEBUG
import MapKit
import SwiftUI

/// Measures the app from inside, only in debug builds. `-meter FILE` notes there when the map, your photos and the neon
/// show up, and once a second what it's costing. With `-exercise` it then pans, zooms and scrolls on its own, and says
/// how smooth that was. UI tests can't: asking them what's on screen would slow it down.
@MainActor
final class Meter: NSObject {
    /// Frames of fog drawn so far.
    static var fogFrames = 0

    private static var shared: Meter?
    private let atlas: Atlas, panel: PanelState
    private let file: FileHandle
    private let started: Date
    private var link: CADisplayLink?
    private var previous = 0.0
    private var gaps: [Double] = []
    private var frame: (() -> Void)?

    static func start(atlas: Atlas, panel: PanelState) {
        let arguments = ProcessInfo.processInfo.arguments
        guard shared == nil, let flag = arguments.firstIndex(of: "-meter"), flag + 1 < arguments.count else { return }
        let path = arguments[flag + 1]
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let file = FileHandle(forWritingAtPath: path) else { return }
        shared = Meter(atlas: atlas, panel: panel, file: file)
        Task { await shared?.run(exercising: arguments.contains("-exercise")) }
    }

    private init(atlas: Atlas, panel: PanelState, file: FileHandle) {
        self.atlas = atlas
        self.panel = panel
        self.file = file
        // When the process began, so that times count from your tap on the icon.
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&name, 4, &info, &size, nil, 0)
        let time = info.kp_proc.p_starttime
        started = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
        super.init()
    }

    private func note(_ text: String) {
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: Data((String(format: "%7.2f  ", -started.timeIntervalSinceNow) + text + "\n").utf8))
    }

    private func run(exercising: Bool) async {
        note("launched")
        Task { await watch() }
        await until { !self.atlas.mapPhotos.isEmpty }
        note("photos on the map: \(atlas.mapPhotos.count)")
        await until { self.atlas.streets.overlay != nil }
        note("neon streets: \(atlas.streets.city?.title ?? "")")
        // To see what it costs with a photo over the whole screen.
        if ProcessInfo.processInfo.arguments.contains("-viewing") {
            await pause(3)
            atlas.view(atlas.mapPhotos[0], among: atlas.mapPhotos)
            note("a photo open")
        }
        guard exercising else { return }
        await exercise()
        note("done")
    }

    /// Once a second.
    private func watch() async {
        var fog = Self.fogFrames, spent = Self.cpu
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            let now = Self.cpu, state = UIApplication.shared.applicationState
            note("fog \(Self.fogFrames - fog) fps, cpu \(Int((now - spent) * 100))%, \(Self.memory)\(state == .background ? ", in the background" : "")")
            (fog, spent) = (Self.fogFrames, now)
        }
    }

    private static var cpu: Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    static var memory: String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return "\(info.phys_footprint / 1_000_000) MB, peak \(info.ledger_phys_footprint_peak / 1_000_000) MB"
    }

    private func until(_ done: @escaping () -> Bool) async {
        while !done() { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    // MARK: - Smoothness

    @objc private func step(_ link: CADisplayLink) {
        if previous > 0 { gaps.append(link.timestamp - previous) }
        previous = link.timestamp
        frame?()
    }

    /// Runs `each` on every frame for a while, and reports how many came late.
    private func measure(_ name: String, seconds: Double, _ each: @escaping (Double) -> Void) async {
        gaps = []
        previous = 0
        let start = CACurrentMediaTime()
        frame = { each(min(1, (CACurrentMediaTime() - start) / seconds)) }
        link = CADisplayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
        await pause(seconds)
        link?.invalidate()
        frame = nil
        let total = gaps.reduce(0, +), late = gaps.filter { $0 > 0.025 }
        note(String(format: "%@: %.0f fps, %d late frames, %.0f ms late per second, worst %.0f ms", name, Double(gaps.count) / max(0.001, total),
                    late.count, late.reduce(0) { $0 + ($1 - 1 / 60) * 1000 } / max(0.001, total), (gaps.max() ?? 0) * 1000))
    }

    private func find<T: UIView>(_ type: T.Type) -> [T] {
        func search(_ view: UIView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap(search) }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).flatMap(search)
    }

    private func exercise() async {
        let bay = ProcessInfo.processInfo.arguments.contains("-exercise-bay")
        if bay, let city = atlas.streets.catalog.cities.first(where: { $0.id == "BayArea" }) {
            let start = ContinuousClock.now
            atlas.open(city)
            await until { self.atlas.streets.city == city && self.atlas.streets.overlay != nil }
            note("Bay Area streets in \(start.duration(to: .now)), \(Self.memory)")
        }
        guard let map = find(MKMapView.self).first, let city = atlas.streets.city else { return }
        await pause(6)
        note("at home: \(Self.memory)")

        /// Moves the map as a finger would, a frame at a time.
        func glide(_ name: String, to scale: Double, across: Double, down: Double, seconds: Double) async {
            let from = map.visibleMapRect
            await measure(name, seconds: seconds) { t in
                let eased = t * t * (3 - 2 * t), size = pow(scale, eased)
                map.visibleMapRect = MKMapRect(x: from.midX + across * from.width * eased - from.width * size / 2,
                                               y: from.midY + down * from.height * eased - from.height * size / 2,
                                               width: from.width * size, height: from.height * size)
            }
            await pause(1.5)
        }
        await glide("zoom in", to: 0.12, across: 0, down: 0, seconds: 3)
        await glide("pan close up", to: 1, across: 3, down: 1, seconds: 4)
        await glide("pan back", to: 1, across: -3, down: -1, seconds: 4)
        await glide("zoom out", to: 8, across: 0, down: 0, seconds: 3)
        await glide("zoom far out", to: 40, across: 0, down: 0, seconds: 3)
        atlas.open(city)
        await pause(5)

        panel.level = .large
        await pause(1.5)
        await scroll("scroll the city list")
        panel.level = .collapsed
        await pause(1.5)

        // The biggest pile of photos on the map, close up.
        let close = bay ? CLLocationCoordinate2D(latitude: 37.808, longitude: -122.270)
                        : CLLocationCoordinate2D(latitude: 37.776, longitude: -122.425)
        atlas.navigate(to: MKCoordinateRegion(center: close, latitudinalMeters: 1_500, longitudinalMeters: 1_500))
        await pause(5)
        note("first close-up: \(map.annotations.count { $0 is PhotoMarker }) thumbnails, \(Self.memory)")
        let groups = map.annotations.compactMap { $0 as? PhotoMarker }.max { $0.group.count < $1.group.count }
        if let groups {
            let began = Date.now
            atlas.streets.select(PhotoGroup(photos: groups.group, center: MKMapPoint(groups.coordinate), radius: groups.spread))
            panel.showPlace()
            panel.level = .large
            await pause(2)
            note("a place with \(atlas.streets.vicinity?.photos.count ?? 0) photos, opened in \(Int(-began.timeIntervalSinceNow * 1000 - 2000)) ms")
            await scroll("scroll its photos")
            if let photos = atlas.streets.vicinity?.photos, photos.count > 3 {
                atlas.view(photos[0], among: photos)
                await pause(1.5)
                await measure("page through the viewer", seconds: 4) { [atlas] t in
                    let next = min(photos.count - 1, Int(t * 24))
                    if let current = atlas.viewing, current.position != next { atlas.step(next - current.position) }
                }
                atlas.closeViewer()
                await pause(1.5)
            }
            atlas.streets.select(nil)
        }
        panel.level = .collapsed
        await pause(2)
        note("after all that: \(Self.memory)")
        if let earth = atlas.overview(of: atlas.streets.visits.map(\.city)) {
            atlas.navigate(to: earth)
            await pause(10)
            note("back on Earth: \(Self.memory)")
        }
    }

    /// Flicks down the tallest thing that scrolls in the sheet.
    private func scroll(_ name: String) async {
        guard let list = find(UIScrollView.self).filter({ !($0.superview is MKMapView) && $0.window != nil && $0.contentSize.height > $0.bounds.height })
            .max(by: { $0.contentSize.height < $1.contentSize.height }) else { return note("\(name): nothing to scroll") }
        let top = list.contentOffset.y
        // A few thousand points a second, down and back, like impatient flicking.
        let far = min(list.contentSize.height - list.bounds.height - top, 9_000)
        await measure(name, seconds: 4) { t in list.contentOffset.y = top + far * (t < 0.5 ? t * 2 : 2 - t * 2) }
    }
}
#endif
