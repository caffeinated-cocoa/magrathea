#if os(macOS)
import AppKit
import MagratheaKit
import MapKit
import MetalKit
import SwiftUI
import simd

/// A day's line at every zoom, ready to draw.
struct AdventureRoute: Identifiable, Sendable {
    /// A place along the line, in map units from `origin`, and how far along the line it is.
    struct Place {
        var at: SIMD2<Float>
        /// `shown` is 0 if the piece from here to the next place runs along another one, and 1 if it's drawn.
        var along, shown: Float
    }

    let id = UUID()
    let origin: MKMapPoint
    /// Where the line is, and the photos it was drawn from.
    let bounds: MKMapRect
    /// Every drawing of the line in turn, closest first, each the same number of places.
    let places: [Place]
    /// Whether each piece between two places is ridden.
    let ridden: [Float]
    let levels: Int
    /// The zoom of the closest drawing, in meters per point.
    let finest: Double
    let photoPlaces: [Photo.ID: Double]
    let traceTimes: [Double]

    init(_ legs: [AdventureLeg], photos: [Photo] = [], streets: [[SIMD2<Double>]] = []) {
        let shape = RouteShape(legs, streets: streets)
        finest = shape.finest
        let world = MKMapSize.world.width
        let drawings = shape.levels.map { level in
            level.map { point in
                // The shape may have carried longitudes past the date line, so don't wrap them here.
                MKMapPoint(x: (point.x + 180) / 360 * world,
                           y: MKMapPoint(CLLocationCoordinate2D(latitude: point.y, longitude: 0)).y)
            }
        }
        var box = MKMapRect.null
        for point in drawings.first ?? [] { box = box.union(MKMapRect(origin: point, size: .init())) }
        for photo in photos where !box.isNull {
            var point = MKMapPoint(photo.coordinate)
            point.x = box.midX + remainder(point.x - box.midX, world)
            box = box.union(MKMapRect(origin: point, size: .init()))
        }
        bounds = box
        let origin = box.isNull ? MKMapPoint() : box.origin
        self.origin = origin
        levels = drawings.count
        places = zip(drawings, shape.doubled).flatMap { line, doubled in
            var along = 0.0, last = line.first ?? MKMapPoint()
            return line.enumerated().map { i, point in
                along += hypot(point.x - last.x, point.y - last.y)
                last = point
                return Place(at: SIMD2(Float(point.x - origin.x), Float(point.y - origin.y)), along: Float(along),
                             shown: i < doubled.count && doubled[i] ? 0 : 1)
            }
        }
        ridden = shape.ridden.map { $0 ? 1 : 0 }
        photoPlaces = Dictionary(zip(photos.map(\.id), shape.photoPlaces), uniquingKeysWith: { first, _ in first })
        traceTimes = shape.traceTimes
    }

    static func prepare(_ day: Adventure, cities: [City]) throws -> AdventureRoute {
        let direct = try day.route()
        let candidates = cities.filter { city in city.fileURL != nil && day.photos.contains { city.bounds.contains($0) } }
            .sorted { ($0.area, $0.id) < ($1.area, $1.id) }
        var packs: [[StreetSegment]] = []
        for city in candidates {
            try Task.checkCancellation()
            // StreetHistory keeps outlines, not the original route geometry.
            if let url = city.fileURL, let data = try? Data(contentsOf: url),
               let segments = try? StreetPack.segments(from: data) {
                packs.append(segments)
            }
        }
        let legs = packs.isEmpty ? direct : try day.route(in: packs)
        try Task.checkCancellation()
        return AdventureRoute(legs, photos: day.photos, streets: streets(beside: legs, in: packs))
    }

    /// The streets along the way, so that a calmer drawing of it can keep to them.
    private static func streets(beside legs: [AdventureLeg], in packs: [[StreetSegment]]) -> [[SIMD2<Double>]] {
        guard !packs.isEmpty else { return [] }
        /// About 200 meters across.
        func square(_ point: SIMD2<Double>) -> SIMD2<Int32> {
            SIMD2(Int32((point.x / 0.002).rounded(.down)), Int32((point.y / 0.002).rounded(.down)))
        }
        var near: Set<SIMD2<Int32>> = []
        for leg in legs {
            for (a, b) in zip(leg.points, leg.points.dropFirst()) {
                let steps = max(1, Int(max(abs(b.x - a.x), abs(b.y - a.y)) / 0.002))
                for step in 0...steps {
                    let here = square(a + (b - a) * (Double(step) / Double(steps)))
                    for x: Int32 in -2...2 { for y: Int32 in -2...2 { near.insert(SIMD2(here.x &+ x, here.y &+ y)) } }
                }
            }
        }
        return packs.joined().compactMap { street in
            guard street.points.count > 1, near.contains(square(street.points[0]))
                    || near.contains(square(street.points[street.points.count - 1])) else { return nil }
            return street.points
        }
    }

    /// The line as it's drawn at a zoom, in map units per point. It carries on past the date line.
    func line(scale: Double) -> [MKMapPoint] {
        guard levels > 0, !places.isEmpty else { return [] }
        let (level, toward) = Self.blend(scale: scale, at: bounds.midY, finest: finest, levels: levels)
        let count = places.count / levels, near = places[count * level..<count * (level + 1)]
        let next = min(levels - 1, level + 1), far = places[count * next..<count * (next + 1)]
        return zip(near, far).map { a, b in
            let at = a.at + (b.at - a.at) * Float(toward)
            return MKMapPoint(x: origin.x + Double(at.x), y: origin.y + Double(at.y))
        }
    }

    var ends: (start: MKMapPoint, end: MKMapPoint)? {
        guard levels > 0, !places.isEmpty else { return nil }
        func point(_ place: Place) -> MKMapPoint { MKMapPoint(x: origin.x + Double(place.at.x), y: origin.y + Double(place.at.y)) }
        return (point(places[0]), point(places[places.count / levels - 1]))
    }

    /// The two drawings for a zoom, and how far between them.
    static func blend(scale: Double, at y: Double, finest: Double, levels: Int) -> (level: Int, toward: Double) {
        let latitude = MKMapPoint(x: 0, y: min(MKMapSize.world.height, max(0, y))).coordinate.latitude
        return RouteShape.blend(metersPerPoint: MKMetersPerMapPointAtLatitude(latitude) * scale, finest: finest, levels: levels)
    }

    var framingBounds: MKMapRect {
        let latitude = MKMapPoint(x: wrappedX(bounds.midX), y: bounds.midY).coordinate.latitude
        let minimum = 600 / MKMetersPerMapPointAtLatitude(latitude)
        let width = max(minimum, bounds.width), height = max(minimum, bounds.height)
        return MKMapRect(x: wrappedX(bounds.midX) - width / 2, y: bounds.midY - height / 2,
                         width: width, height: height)
    }
}

struct AdventureTrace {
    /// Belongs to an opening of a day, so changing the map or rebuilding its route doesn't replay it.
    @MainActor final class Opening {
        private(set) var pending = true
        func began() { pending = false }
    }

    private var route: AdventureRoute.ID?
    private var began: Double?
    /// The front of the line, as a place in the route. Nil draws the whole thing.
    private(set) var head: Double?
    /// How bright the light at the front is, from 0 to 1.
    private(set) var spark = 0.0
    /// The last part of the way, which it slows down over until it stops. That part takes twice as long.
    private static let slowing = 0.45

    /// A zero-length line hasn't reached even its first photo. Nil means the whole route is drawn.
    static func reached(_ place: Double?, through head: Double?) -> Bool {
        guard let head else { return true }
        guard let place, head > 0 else { return false }
        return place <= head
    }

    mutating func prepare(_ next: AdventureRoute.ID?, animate: Bool) {
        guard route != next else { return }
        route = next
        began = nil
        spark = 0
        head = next != nil && animate ? 0 : nil
    }

    /// Whether it's ready to go and hasn't set off.
    func isWaiting(_ route: AdventureRoute.ID) -> Bool { self.route == route && head != nil && began == nil }

    mutating func start(_ route: AdventureRoute.ID, at time: Double) -> Bool {
        guard self.route == route, head != nil, began == nil else { return false }
        began = time
        return true
    }

    /// False for a stale frame or once the trace is complete.
    mutating func advance(_ route: AdventureRoute.ID, at time: Double, times: [Double]) -> Bool {
        guard self.route == route, let began, head != nil else { return false }
        let elapsed = max(0, time - began), length = times.last ?? 0, end = length * (1 + Self.slowing)
        guard elapsed < end else {
            (head, spark) = (nil, 0)
            return false
        }
        // Gone by the time the red dot is there.
        spark = min(1, elapsed / 0.12, (end - elapsed) / 0.3)
        let played = Self.eased(elapsed, length: length)
        var lower = 0, upper = times.count - 1
        while lower + 1 < upper {
            let mid = (lower + upper) / 2
            if times[mid] <= played { lower = mid } else { upper = mid }
        }
        let span = times[upper] - times[lower]
        head = Double(lower) + (span > 0 ? min(1, (played - times[lower]) / span) : 1)
        return true
    }

    private static func eased(_ elapsed: Double, length: Double) -> Double {
        let tail = slowing * length, steady = length - tail
        guard elapsed > steady, tail > 0 else { return elapsed }
        let t = min(1, (elapsed - steady) / (2 * tail))
        return steady + tail * t * (2 - t)
    }
}

/// Draws the day's line in neon above the fog, without taking any clicks. Where it passes over itself it gets no
/// brighter, so it never burns out to white.
final class AdventureRouteView: MTKView, MTKViewDelegate {
    /// The route's green, as in the shader's halo, for symbols elsewhere.
    static let green = Color(red: 0.25, green: 0.9, blue: 0)
    private struct Uniforms {
        var offset, size: SIMD2<Float>
        /// Points per map unit.
        var scale: Float
        /// How far the blend is from the first drawing bound to the next.
        var toward: Float
        /// Width of the line, in points, and strength of the light around it.
        var width, glow: Float
        /// The last place to draw, including the fraction of the last piece.
        var head: Float
        /// The length along the whole drawn line, in points.
        var end: Float
        /// How far along the front is while it's being traced, in points, and how bright the light there is.
        var front, spark: Float
    }

    private weak var map: MKMapView?
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var places, ridden: (any MTLBuffer)?
    private(set) var route: AdventureRoute?
    var tracedThrough: Double? { didSet { needsDisplay = true } }
    /// Shows where the front is, even when the line passes over itself.
    var spark = 0.0
    /// The one wanted. An old line stays drawn while it fades out.
    private var wanted: AdventureRoute.ID?

    /// Compiling the shader takes long enough to see, so it's done once, off the main thread, before it's wanted.
    private nonisolated static let made: (device: any MTLDevice, pipeline: any MTLRenderPipelineState)? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeLibrary(source: shader, options: nil) else { return nil }
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library.makeFunction(name: "routeVertex")
        description.fragmentFunction = library.makeFunction(name: "routeFragment")
        let color = description.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.rgbBlendOperation = .max
        color.alphaBlendOperation = .max
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: description) else { return nil }
        return (device, pipeline)
    }()

    static func prepare() {
        Task.detached(priority: .utility) { _ = made }
    }

    init?(map: MKMapView) {
        guard let (device, pipeline) = Self.made, let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        self.pipeline = pipeline
        self.map = map
        super.init(frame: map.bounds, device: device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        autoresizingMask = [.width, .height]
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
        alphaValue = 0
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Fades a line in or out, or swaps in a newer one.
    func show(_ next: AdventureRoute?) {
        guard next?.id != wanted else { return }
        let had = wanted != nil
        wanted = next?.id
        if let next {
            route = next
            places = next.ridden.isEmpty ? nil : next.places.withUnsafeBytes {
                device?.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
            }
            ridden = next.ridden.isEmpty ? nil : next.ridden.withUnsafeBytes {
                device?.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
            }
            needsDisplay = true
        }
        guard had != (next != nil) else { return }
        NSAnimationContext.runAnimationGroup {
            $0.duration = Platform.reduceMotion ? 0 : next == nil ? 0.3 : 0.45
            $0.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().alphaValue = next == nil ? 0 : 1
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.wanted == nil else { return }
                self.route = nil
                (self.places, self.ridden) = (nil, nil)
                self.needsDisplay = true
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let map, bounds.width > 0, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let rect = map.drawnMapRect
        let scale = bounds.width / rect.width
        if let route, let places, let ridden, scale.isFinite, scale > 0, tracedThrough != 0 {
            let shift = remainder(route.bounds.midX - rect.midX, MKMapSize.world.width) + rect.midX - route.bounds.midX
            // Far out, the whole day is a few points across, and a full glow would make it a blob.
            let across = Float(max(route.bounds.width, route.bounds.height) * scale)
            let room = smooth(30, 220, across)
            let (level, toward) = AdventureRoute.blend(scale: 1 / scale, at: rect.midY, finest: route.finest, levels: route.levels)
            let count = route.places.count / route.levels
            let next = min(route.levels - 1, level + 1)
            let length = route.places[(level + 1) * count - 1].along
            let longer = route.places[(next + 1) * count - 1].along
            let head = tracedThrough ?? Double(count - 1), piece = min(count - 2, Int(head)), part = Float(head - Double(piece))
            func reached(_ level: Int) -> Float {
                let a = route.places[level * count + piece].along, b = route.places[level * count + piece + 1].along
                return a + (b - a) * part
            }
            let front = reached(level)
            var uniforms = Uniforms(offset: SIMD2(Float((route.origin.x + shift - rect.minX) * scale),
                                                  Float((route.origin.y - rect.minY) * scale)),
                                    size: SIMD2(Float(bounds.width), Float(bounds.height)), scale: Float(scale),
                                    toward: Float(toward),
                                    width: Float(StreetOverlay.baseWidth(zoomScale: scale) * 1.1 + 1.2) * (0.65 + 0.35 * room),
                                    glow: 0.4 + 0.6 * room, head: Float(head),
                                    end: (length + (longer - length) * Float(toward)) * Float(scale),
                                    front: (front + (reached(next) - front) * Float(toward)) * Float(scale),
                                    spark: tracedThrough == nil ? 0 : Float(spark))
            encoder.setRenderPipelineState(pipeline)
            let stride = MemoryLayout<AdventureRoute.Place>.stride * count
            encoder.setVertexBuffer(places, offset: stride * level, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setVertexBuffer(places, offset: stride * next, index: 2)
            encoder.setVertexBuffer(ridden, offset: 0, index: 3)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            let instances = tracedThrough.map { Int($0.rounded(.up)) } ?? route.ridden.count
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    private nonisolated static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Place { float2 at; float along, shown; };
    struct Uniforms { float2 offset, size; float scale, toward, width, glow, head, end, front, spark; };
    struct Spot { float4 position [[position]]; float2 at; float reach [[flat]]; float along [[flat]]; float ride [[flat]]; float shown [[flat]]; };

    vertex Spot routeVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                            const device Place *near [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                            const device Place *far [[buffer(2)]], const device float *ridden [[buffer(3)]]) {
        float2 a = mix(near[instance].at, far[instance].at, u.toward) * u.scale + u.offset;
        float2 b = mix(near[instance + 1].at, far[instance + 1].at, u.toward) * u.scale + u.offset;
        b = mix(a, b, clamp(u.head - float(instance), 0.0, 1.0));
        float reach = length(b - a);
        float2 ahead = reach > 0.001 ? (b - a) / reach : float2(1, 0), across = float2(-ahead.y, ahead.x);
        float along = mix(near[instance].along, far[instance].along, u.toward) * u.scale;
        // The light at the front reaches farther than the line's own.
        bool lit = u.spark > 0 && u.front - along - reach < 150;
        float pad = u.width * (lit ? 9 : 4) + 1;
        float2 at = float2((id & 1) ? reach + pad : -pad, (id >> 1) ? pad : -pad);
        float2 p = a + ahead * at.x + across * at.y;
        Spot out;
        out.position = float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1);
        out.at = at;
        out.reach = reach;
        out.along = along;
        out.ride = ridden[instance];
        out.shown = mix(near[instance].shown, far[instance].shown, u.toward);
        return out;
    }

    // The line's colors, from the light around it to the gas inside. Green, like a route in Apple's Workout app.
    constant float3 halo_color = float3(0.25, 0.9, 0.0);
    constant float3 inner_color = float3(0.4, 1.0, 0.0);
    constant float3 line_color = float3(0.65, 1.0, 0.05);
    constant float3 dashed_color = float3(0.6, 0.95, 0.2);
    constant float3 center_color = float3(0.88, 1.0, 0.62);
    constant float3 spark_color = float3(0.5, 1.0, 0.2);

    static float4 over(float4 top, float4 under) { return top + under * (1 - top.a); }
    static float4 paint(float3 color, float alpha) { return float4(color * alpha, alpha); }

    fragment float4 routeFragment(Spot in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
        float nearest = clamp(in.at.x, 0.0, in.reach);
        float away = length(float2(in.at.x - nearest, in.at.y));
        bool ride = in.ride > 0.5;
        float width = ride ? u.width * 0.68 : u.width;
        // Rides are dashed, with round ends, and dimmer.
        float tube = away;
        if (ride) {
            float period = width * 4.2, dash = width * 1.5;
            float along = in.along + nearest;
            float t = fmod(along, period);
            float gap = t <= dash ? 0 : min(t - dash, period - t);
            // A dash gap must not separate the completed stroke from either end dot.
            gap = min(gap, max(0.0, min(along, u.end - along) - 1.0));
            tube = length(float2(gap, away));
        }
        float soft = max(fwidth(away), 0.35);
        float spread = u.width * 1.35;
        float halo = exp(-0.5 * away * away / (spread * spread));
        float inner = exp(-0.5 * away * away / (width * width * 0.5));
        float4 color = paint(halo_color, halo * u.glow * (ride ? 0.2 : 0.42));
        color = over(paint(inner_color, inner * u.glow * (ride ? 0.25 : 0.55)), color);
        color = over(paint(ride ? dashed_color : line_color,
                           clamp((width * 0.5 - tube) / soft + 0.5, 0.0, 1.0) * (ride ? 0.95 : 1.0)), color);
        // The bright gas inside the tube.
        if (!ride) color = over(paint(center_color, clamp((width * 0.2 - tube) / soft + 0.5, 0.0, 1.0) * 0.92), color);
        color *= in.shown;
        // While it's being traced, the front burns bright and cools down behind, also where the line is already there.
        float heat = u.spark * exp(-max(0.0, u.front - in.along - nearest) / 30.0);
        if (heat > 0.005) {
            float wide = u.width * (1.1 + 1.5 * heat);
            float4 light = paint(spark_color, exp(-0.5 * away * away / (wide * wide)) * 0.8 * heat);
            light = over(paint(float3(1.0), exp(-away * away / (u.width * u.width)) * heat), light);
            color = over(light, color);
        }
        return color;
    }
    """
}
#endif
