import MagratheaKit
import MapKit
import MetalKit
import MetalPerformanceShaders

/// What the fog and the light need to know about a city.
struct Atmosphere: Sendable {
    /// A lit piece of street, relative to `origin`.
    struct Strand {
        var ax: Float, ay: Float, bx: Float, by: Float
        /// 0 to 1 for how well you know it, 2 when it's selected, -1 when it's faded.
        var warmth: Float
        var seed: Float
    }

    /// Somewhere you took photos that the streets don't show well, relative to `origin`. It clears the fog and glows.
    struct Beacon {
        var x: Float, y: Float
        /// How far it clears, in map units.
        var reach: Float
        var clear: Float
        var warmth: Float
        /// 1 when nowhere else you've been is close.
        var alone: Float
        /// The share of its surroundings you've also been to.
        var crowd: Float
        var glow: Float
    }

    /// Clearing and memory, one byte each.
    let pixels: Data
    let width: Int, height: Int
    let origin: MKMapPoint
    let size: MKMapSize
    let strands: [Strand]
    let beacons: [Beacon]
    /// The city it's of.
    var city: City?

    /// Clearing and memory part way from one grid to another of the same size.
    static func blend(_ from: Data, _ to: Data, _ amount: Float) -> Data {
        Data(zip(from, to).map { UInt8(Float($0) + (Float($1) - Float($0)) * amount) })
    }

    /// How much of the fog the city's streets have cleared at a place, up to 1.
    func clearing(at place: MKMapPoint) -> Double {
        guard size.width > 0, size.height > 0 else { return 0 }
        let across = remainder(place.x - origin.x - size.width / 2, MKMapSize.world.width) + size.width / 2
        let x = Int((across / size.width * Double(width)).rounded(.down))
        let y = Int(((place.y - origin.y) / size.height * Double(height)).rounded(.down)), at = (y * width + x) * 2
        guard (0..<width).contains(x), (0..<height).contains(y), at < pixels.count else { return 0 }
        return Double(pixels[pixels.startIndex + at]) / 255
    }

    /// 1 if there's hardly anything lit in a part of the map, and 0 if there are plenty of streets or dots.
    func loneliness(in rect: MKMapRect, scale: Double) -> Float {
        // Faint ones count for less.
        let shown = dots?.items.reduce(0) { $0 + ($1.power != nil && scale > $1.from && rect.shows($1.place) ? $1.light : 0) } ?? 0
        let near = rect.beside(origin.x + size.width / 2)
        let left = Float(near.minX - origin.x), right = Float(near.maxX - origin.x), top = Float(rect.minY - origin.y), bottom = Float(rect.maxY - origin.y)
        // Points of lit street on screen.
        var length: Float = 0
        for strand in strands where strand.warmth > 0 && strand.ax > left && strand.ax < right && strand.ay > top && strand.ay < bottom {
            length += hypot(strand.bx - strand.ax, strand.by - strand.ay) * Float(scale)
            if length > 600 { return 0 }
        }
        return (1 - smooth(120, 600, length)) * (1 - smooth(2, 8, shown))
    }

    /// Places worth finding from across the city: where you took a lot of photos, and where there's nothing else around.
    var dots: NeonDots?

    static let empty = Atmosphere(pixels: Data(count: 2), width: 1, height: 1, origin: .init(),
                                  size: .init(width: 1, height: 1), strands: [], beacons: [])
}

extension MKMapRect {
    /// The same part of the map, counted around whichever copy of the world puts its middle nearest `x`. The map says
    /// where it is in one copy, and a place just across the date line is a whole world off in it.
    func beside(_ x: Double) -> MKMapRect {
        let world = MKMapSize.world.width
        return offsetBy(dx: -((midX - x) / world).rounded() * world, dy: 0)
    }

    /// Where a place is on a view of this part of the map, at so many points per map unit.
    func point(of place: MKMapPoint, scale: Double) -> CGPoint {
        let rect = beside(place.x)
        return CGPoint(x: (place.x - rect.minX) * scale, y: (place.y - rect.minY) * scale)
    }

    /// `contains`, on either side of the date line.
    func shows(_ place: MKMapPoint) -> Bool { beside(place.x).contains(place) }
}

extension MKMapView {
    /// The map under the whole view. `visibleMapRect` leaves out whatever the sidebar covers.
    /// Worked out by hand, because converting points during an animated move cancels the move.
    var drawnMapRect: MKMapRect {
        let visible = visibleMapRect, insets = safeAreaInsets
        let width = bounds.width - insets.left - insets.right, height = bounds.height - insets.top - insets.bottom
        guard width > 0, height > 0 else { return visible }
        let x = visible.width / width, y = visible.height / height
        return MKMapRect(x: visible.minX - insets.left * x, y: visible.minY - insets.top * y,
                         width: bounds.width * x, height: bounds.height * y)
    }
}

/// What the fog drifts by. Only time moves it, whatever else changes.
struct Drift {
    private(set) var time: Double
    private var last = 0.0

    init(time: Double) { self.time = time }

    /// After a rest, so it doesn't count.
    mutating func resume(at now: Double) { last = now }

    /// Returns the seconds since the last frame, never many, so a stall can't make the fog leap.
    mutating func advance(to now: Double, still: Bool = false) -> Double {
        let elapsed = min(0.1, max(0, now - last))
        last = now
        if !still { time += elapsed * 0.85 }
        return elapsed
    }
}

/// Where the fog's pattern is read from, across. The map counts from the date line, so it says a view has leapt a whole
/// world as its left edge crosses, and the pattern doesn't repeat there. This carries on counting instead, and goes
/// back to the map's own number when you cross back or jump elsewhere.
struct Ground {
    private var last: (x: Double, width: Double)?

    mutating func x(of rect: MKMapRect) -> Double {
        var x = rect.minX
        if let last {
            let world = MKMapSize.world.width
            let near = x + ((last.x - x) / world).rounded() * world
            // After a jump there's nothing on screen to carry on from.
            if abs(near - last.x) < max(rect.width, last.width) { x = near }
        }
        last = (x, rect.width)
        return x
    }
}

/// Cross-fades from what's showing to what's next, even when the next comes in the middle of a fade, as it does with
/// quick steps of the time slider.
struct Fade<Layer> {
    struct Part {
        var layer: Layer
        /// Its share of what was showing when the next one came along.
        var weight: Float = 1
    }
    /// Oldest first.
    private(set) var parts: [Part] = []
    private var changed = 0.0

    var newest: Layer? { parts.last?.layer }
    /// What the newest is fading in over.
    var under: Layer? { parts.count > 1 ? parts[parts.count - 2].layer : newest }

    /// How far the newest has faded in.
    func mix(at time: Double) -> Float {
        guard parts.count > 1 else { return 1 }
        let t = Float(min(1, max(0, (time - changed) / 0.9)))
        return t * t * (3 - 2 * t)
    }

    /// `halfway` makes the layer that's the given way from one to another, which the next fades in over.
    mutating func add(_ layer: Layer, at time: Double, delay: Double = 0, halfway: (Layer, Layer, Float) -> Layer) {
        let shown = mix(at: time)
        if var last = parts.last {
            if shown < 1 {
                last.layer = halfway(parts[parts.count - 2].layer, last.layer, shown)
                last.weight = shown
                parts = parts.dropLast().compactMap { part in
                    var part = part
                    part.weight *= 1 - shown
                    return part.weight > 0.04 ? part : nil
                } + [last]
            } else {
                last.weight = 1
                parts = [last]
            }
        }
        parts.append(Part(layer: layer))
        changed = time + delay
    }

    /// Once the newest is all there is.
    mutating func settle() { parts = parts.suffix(1).map { Part(layer: $0.layer) } }
    mutating func removeAll() { parts = [] }

    /// How strongly to draw a part's lights. Lights that add up share between them. Streets keep the brightest of the
    /// parts, so the ones in both mustn't dip halfway.
    func share(_ index: Int, mix: Float, brightest: Bool) -> Float {
        let newest = index == parts.count - 1
        let share = newest ? mix : 1 - mix
        return (newest ? 1 : parts[index].weight) * (brightest ? min(1, 2 * share) : share)
    }
}

/// Neon light and drifting fog over the map. The map draws the crisp lines; this adds everything soft or moving:
/// the glow, fog lit from below, and streets bending where fog crosses them. It never takes clicks.
final class AtmosphereView: MTKView, MTKViewDelegate {
    private struct Scene {
        var grid: any MTLTexture
        var pixels: Data
        let strands, beacons: (any MTLBuffer)?
        let place: Atmosphere
    }

    private weak var map: MKMapView?
    private let queue: any MTLCommandQueue
    private let lightPipeline, beaconPipeline, dotPipeline, fogPipeline, finalPipeline, corePipeline, cityPipeline: any MTLRenderPipelineState
    private let nearBlur, wideBlur: MPSImageGaussianBlur
    /// The current scene, over the ones it's replacing.
    private var scenes = Fade<Scene>()
    private var drift = Drift(time: .random(in: 0..<2_000))
    private var ground = Ground()
    private var fog: Float = 0, fogGoal: Float = 0
    /// Your cities from far away, and the one under the pointer.
    var lights: NightLights? { didSet { counted = .null } }
    var hovering: City.ID?
    /// The map is out of sight, jumping somewhere. What has to leave can just be gone.
    var veiled = false
    /// The open city, once there are streets to show for it, and the lights they stand in for.
    private var open: (city: City, lights: UUID, covered: Set<City.ID>)?
    /// How much of its streets to show, from 0 once they're too small to be more than a light.
    private(set) var streets: Float = 1
    /// The streets have faded, or a light has come or gone.
    var onHandover: (() -> Void)?
    private var handedOver: Set<City.ID> = []
    /// Places whose clearings wait for the lines that are leaving them.
    var held: [MKMapPoint] = []
#if os(macOS)
    var adventureFocus = false
    /// Trips and Adventures clear the fog where the lights would be, but have marks of their own there.
    var isOverview = false
    /// The ones to keep clear while something's pointed at.
    var focus: Set<String>?
    private var lit: Float = 1
    /// The map steps back under the lines, so they and their names are what you read.
    var isHushed = false
    private var hush: Float = 0
    private let groundPipeline: (any MTLRenderPipelineState)?
    private var neon: Float = 1
    var showsRemoteStops = true
    var photographedStops: Set<String> = []
    var hiddenStops: Set<String> { stops.hidden }
    private var stops = RemoteLights.Field()
#endif
    /// All of the island you're on, if it is one. Its streets show until you're well past seeing all of it.
    var whole: MKMapRect?
    /// How much farther out streets show because of that, in doublings.
    private(set) var leeway: Float = 0
    /// 1 when there's hardly anything lit on screen.
    private var lonely: Float = 0, lonelyGoal: Float = 0
    /// The same from far away, among your cities.
    private var apart: Float = 0, apartGoal: Float = 0
    private var counted = MKMapRect.null
    /// The city whose dots were last counted.
    private var countedCity: City.ID?
    private var lamps = NeonDots.Field(), marks = NeonDots.Field()
    /// Zooming in or out between a city and the whole map. MapKit only has rough shapes to show for part of the way,
    /// so you go through clouds there.
    enum Climb { case up, down }
    var climb: Climb?
    private var cloud: Float = 0
    private var lastRect = MKMapRect.null
    private var tick = 0
    private var light, lightSmall, near, wide, mist: (any MTLTexture)?

    init?(map: MKMapView) {
        guard let device = MTLCreateSystemDefaultDevice(), MPSSupportsMTLDevice(device), let queue = device.makeCommandQueue(),
              let library = try? Self.shaderLibrary(in: device) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, blend: MTLBlendOperation? = nil, over: Bool = false) -> (any MTLRenderPipelineState)? {
            let description = MTLRenderPipelineDescriptor()
            description.vertexFunction = library.makeFunction(name: vertex)
            description.fragmentFunction = library.makeFunction(name: fragment)
            let color = description.colorAttachments[0]!
            color.pixelFormat = format
            if let blend {
                color.isBlendingEnabled = true
                color.rgbBlendOperation = blend
                color.alphaBlendOperation = blend
                color.destinationRGBBlendFactor = over ? .oneMinusSourceAlpha : .one
                color.destinationAlphaBlendFactor = over ? .oneMinusSourceAlpha : .one
            }
            return try? device.makeRenderPipelineState(descriptor: description)
        }
        // Keep the brightest strand, so joints don't turn into beads. Beacons add up, so neighbors run together.
        guard let light = pipeline("strandVertex", "strandFragment", .rgba16Float, blend: .max),
              let beacon = pipeline("beaconVertex", "beaconFragment", .rgba16Float, blend: .add),
              let dot = pipeline("dotVertex", "dotFragment", .rgba16Float, blend: .add),
              let fog = pipeline("screenVertex", "fogFragment", .rgba16Float),
              let final = pipeline("screenVertex", "finalFragment", .bgra8Unorm),
              let core = pipeline("dotVertex", "coreFragment", .bgra8Unorm, blend: .add, over: true),
              let city = pipeline("dotVertex", "cityFragment", .bgra8Unorm, blend: .add, over: true) else { return nil }
        self.queue = queue
        lightPipeline = light
        beaconPipeline = beacon
#if os(macOS)
        groundPipeline = pipeline("beaconVertex", "beaconFragment", .rgba16Float, blend: .max)
#endif
        dotPipeline = dot
        fogPipeline = fog
        finalPipeline = final
        corePipeline = core
        cityPipeline = city
        nearBlur = MPSImageGaussianBlur(device: device, sigma: 1.6)
        wideBlur = MPSImageGaussianBlur(device: device, sigma: 6.5)
        nearBlur.edgeMode = .clamp
        wideBlur.edgeMode = .clamp
        self.map = map
        super.init(frame: map.bounds, device: device)
        colorPixelFormat = .bgra8Unorm
#if os(macOS)
        layer?.isOpaque = false
#else
        layer.isOpaque = false
        isOpaque = false
        isUserInteractionEnabled = false
#endif
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        // One pixel per point. Nothing here is sharp.
        autoResizeDrawable = false
#if os(macOS)
        autoresizingMask = [.width, .height]
#else
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
#endif
        isPaused = true
        isHidden = true
        delegate = self
#if os(macOS)
        setAccessibilityElement(false)
#else
        isAccessibilityElement = false
#endif
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

#if os(macOS)
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
#endif

    /// Lights that aren't showing at a zoom, because their streets are.
    func hidden(at scale: Double) -> Set<City.ID> {
        guard let open, NightLights.shape(of: open.city, scale: scale) > 0.5 else { return [] }
        return open.covered
    }

    /// Dissolves to a new city or time range, and rolls the fog in or out.
    func show(_ next: Atmosphere?) {
        fogGoal = next != nil ? 1 : 0
        guard next != nil || scenes.newest != nil, let device else { return }
        let next = next ?? .empty
        func texture(_ pixels: Data, _ width: Int, _ height: Int) -> (any MTLTexture)? {
            let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: width, height: height, mipmapped: false)
            guard let grid = device.makeTexture(descriptor: description) else { return nil }
            pixels.withUnsafeBytes {
                grid.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 2)
            }
            return grid
        }
        guard let grid = texture(next.pixels, next.width, next.height) else { return }
        func upload<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
            values.isEmpty ? nil : values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
        }
        // Arriving somewhere, let the fog roll in before the lights come up through it.
        let arriving = next.width > 1 && fog < 0.7 && scenes.newest?.beacons == nil && scenes.newest?.strands == nil && !next.beacons.isEmpty
        let now = CACurrentMediaTime()
        func halfway(_ under: Scene, _ last: Scene, _ shown: Float) -> Scene {
            guard under.place.width == last.place.width, under.place.height == last.place.height,
                  under.place.origin.x == last.place.origin.x, under.place.origin.y == last.place.origin.y else { return last }
            var blended = last
            blended.pixels = Atmosphere.blend(under.pixels, last.pixels, shown)
            guard let grid = texture(blended.pixels, last.place.width, last.place.height) else { return last }
            blended.grid = grid
            return blended
        }
        if arriving, scenes.newest == nil {
            scenes.add(Scene(grid: grid, pixels: next.pixels, strands: nil, beacons: nil, place: .empty), at: now, halfway: halfway)
        }
        scenes.add(Scene(grid: grid, pixels: next.pixels, strands: upload(next.strands), beacons: upload(next.beacons), place: next),
                   at: now, delay: arriving ? 0.6 : 0, halfway: halfway)
        if isPaused { drift.resume(at: now) }
        isHidden = false
        isPaused = false
    }

#if os(macOS)
    override func layout() {
        super.layout()
        resize()
    }
    private var isOnScreen: Bool { window?.occlusionState.contains(.visible) == true }
    /// Whether the fog is still getting out of the way: a flight's clouds parting, or a new clearing fading in. Never
    /// while it isn't drawing, because then nothing would change.
    var isClearing: Bool {
        !isPaused && isOnScreen && (climb != nil || cloud > 0.05 || scenes.mix(at: CACurrentMediaTime()) < 0.9)
    }
#else
    override func layoutSubviews() {
        super.layoutSubviews()
        resize()
    }
    /// Set while a photo fills the screen, when there's no point drawing fog under it.
    static var covered = false
    private var isOnScreen: Bool { window != nil && !Self.covered && UIApplication.shared.applicationState != .background }
#endif

    private func resize() {
        let width = max(16, Int(bounds.width)), height = max(16, Int(bounds.height))
        guard let device, light?.width != width || light?.height != height else { return }
        drawableSize = CGSize(width: width, height: height)
        func target(_ width: Int, _ height: Int, _ usage: MTLTextureUsage, levels: Int = 1) -> (any MTLTexture)? {
            let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            description.mipmapLevelCount = levels
            description.usage = usage
            description.storageMode = .private
            return device.makeTexture(descriptor: description)
        }
        lastRect = .null
        light = target(width, height, [.renderTarget, .shaderRead, .pixelFormatView], levels: 4)
        // An eighth of the size, which is plenty for a blur.
        lightSmall = light?.makeTextureView(pixelFormat: .rgba16Float, textureType: .type2D, levels: 3..<4, slices: 0..<1)
        near = target(width / 8, height / 8, [.shaderRead, .shaderWrite])
        wide = target(width / 8, height / 8, [.shaderRead, .shaderWrite])
        mist = target(width / 3, height / 3, [.renderTarget, .shaderRead])
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private struct StrandUniforms {
        /// Points per map unit, then the origin of the strands in points.
        var place = SIMD4<Float>()
        var size = SIMD2<Float>()
        var width: Float = 1, time: Float = 0, weight: Float = 1, distance: Float = 0
    }

    private struct SkyUniforms {
        /// Origin and span of the view, in units of each grid.
        var newer = SIMD4<Float>(), older = SIMD4<Float>()
        /// Origin and span of the view in two noise scales, wrapped so that floats stay precise.
        var small = SIMD4<Float>(), large = SIMD4<Float>()
        var size = SIMD2<Float>()
        var blend: Float = 0, time: Float = 0, mix: Float = 1, fog: Float = 0, distance: Float = 0, cloud: Float = 0
        var neon: Float = 1, hush: Float = 0
    }

    func draw(in view: MTKView) {
        guard let map, let current = scenes.newest, let under = scenes.under, bounds.width > 0, isOnScreen,
              let light, let lightSmall, let near, let wide, let mist, let buffer = queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let elapsed = drift.advance(to: now, still: Platform.reduceMotion)
        let step = Float(elapsed / 1.2)
#if os(macOS)
        let neonGoal: Float = adventureFocus ? 0.12 : 1
        let dissolve = Float(elapsed / 0.35)
        neon = neon < neonGoal ? min(neonGoal, neon + dissolve) : max(neonGoal, neon - dissolve)
        lit = isOverview ? max(0, lit - dissolve) : min(1, lit + dissolve)
        hush = isHushed ? min(1, hush + dissolve) : max(0, hush - dissolve)
        let changing = lit != (isOverview ? 0 : 1) || hush != (isHushed ? 1 : 0)
        let focus = focus
#else
        let neon: Float = 1, lit: Float = 1, hush: Float = 0, changing = false
        let focus: Set<String>? = nil
#endif
        fog = fogGoal > fog ? min(fogGoal, fog + step) : max(fogGoal, fog - step)
        func eased(_ t: Float) -> Float { t * t * (3 - 2 * t) }
        let mix = scenes.mix(at: now)

        let rect = map.drawnMapRect
        // Keep up with the map while it moves. Otherwise fog is slow enough for fewer frames.
        let moving = rect.origin.x != lastRect.origin.x || rect.width != lastRect.width || rect.origin.y != lastRect.origin.y
        let scale = bounds.width / rect.width
        let room = whole.map { max(0, Float(log2(max($0.width / bounds.width, $0.height / bounds.height))) + 0.7 - 8.4) } ?? 0
        leeway = room > leeway ? min(room, leeway + step * 4) : max(room, leeway - step * 4)
        let distance = NightLights.distance(at: scale, leeway: leeway)
        // Zoomed out, the open city's streets give way to its light and those of the cities in it, if they have any.
        if let city = current.place.city, let lights {
            if open?.city != city || open?.lights != lights.id { open = (city, lights.id, lights.covered(by: city)) }
        } else {
            open = nil
        }
        let shrunk = open.flatMap { $0.covered.isEmpty ? nil : $0.city }
        let showing = shrunk.map { NightLights.streets(of: $0, scale: scale, leeway: leeway) } ?? 1
        let shape = shrunk.map { NightLights.shape(of: $0, scale: scale) } ?? 1
        // The dots in a city leave as your photos come in.
        let tall = rect.height * MKMetersPerMapPointAtLatitude(MKMapPoint(x: 0, y: min(MKMapSize.world.height, max(0, rect.midY))).coordinate.latitude)
        let inCity = smooth(1_500, 2_600, Float(tall)) * showing
        // Counted a few times a second while the map moves, and eased, so dots grow and shrink without popping.
        let arrived = current.place.city?.id != countedCity
        if arrived || tick % 6 == 0 && (counted.origin.x != rect.origin.x || counted.origin.y != rect.origin.y || counted.width != rect.width || scenes.parts.count > 1) {
            counted = rect
            countedCity = current.place.city?.id
            lonelyGoal = current.place.loneliness(in: map.visibleMapRect, scale: scale)
            let view = map.visibleMapRect
            let cities = lights?.dots.items.reduce(0) { $0 + ($1.power != nil && view.shows($1.place) ? $1.light : 0) } ?? 0
            apartGoal = 1 - smooth(1, 5, cities)
        }
        let growing = lonely != lonelyGoal && inCity > 0 || apart != apartGoal && distance > 0
        apart = apartGoal > apart ? min(apartGoal, apart + step * 2) : max(apartGoal, apart - step * 2)
        lonely = lonelyGoal > lonely ? min(lonelyGoal, lonely + step * 2) : max(lonelyGoal, lonely - step * 2)
        // A city's dots come in the size they'll be, instead of shrinking once they're there.
        if arrived || cloud > 0 { lonely = lonelyGoal }
        // They come in with its streets, which wait for the fog to roll in.
        let settled = under.place.city == current.place.city ? 1 : mix
        // A light leaves as its streets come in, and the other way around.
        let covered = open?.covered ?? [], cover = shape * settled
        // A light nobody saw mustn't turn up only to fade from the streets it arrives with.
        let unseen = veiled && shape > 0.5
        if unseen { lamps.putOut(covered) }
        let lampsEasing = lamps.ease(toward: lights?.dots, hovering: hovering, scale: scale, by: elapsed,
                                     share: { (covered.contains($0) ? unseen ? 0 : 1 - cover : 1) * (focus?.contains($0) == false ? 0.4 : 1) },
                                     keeping: held)
        let hidden = shape > 0.5 ? covered : []
        let marksEasing = marks.ease(toward: current.place.dots, hovering: nil, scale: scale, by: elapsed, lonely: eased(lonely), share: { _ in settled })
        // There's more to see around where a line goes than under a light.
        let wider = 1 + 0.45 * (1 - lit)
        // Busier cities last, so they're on top where two touch, and in the same order every frame.
        let far = fog > 0 ? lamps.visible(in: rect, scale: scale, strength: distance, clearing: 20 * wider...58 * wider, lonely: eased(apart) * lit, faintOnly: true)
            .sorted { ($0.power, $0.seed) < ($1.power, $1.seed) } : []
        let close = fog > 0 ? marks.visible(in: rect, scale: scale, strength: inCity * lit, clearing: 18...30, lonely: eased(lonely)) : []
        var easing = (lampsEasing && distance > 0) || (marksEasing && inCity > 0) || growing
        var handover = showing != streets || hidden != handedOver
        (streets, handedOver) = (showing, hidden)
        let remote: [NeonDots.Dot]
        let groundShare: Float
#if os(macOS)
        let wasHidden = hiddenStops
        let stops = stops.draw(showsRemoteStops ? lights?.remote : nil, in: rect, sight: map.visibleMapRect, scale: scale, by: elapsed,
                               hovering: hovering, cityStops: isOverview ? [] : close, cityLights: isOverview ? [] : far, cityDensity: (1 - apartGoal) * distance * 4,
                               cityLoneliness: 1 - (1 - lonelyGoal) * inCity, photographed: photographedStops, height: tall)
        handover = handover || wasHidden != hiddenStops
        easing = easing || stops.easing
        remote = fog > 0 ? stops.dots : []
        groundShare = groundPipeline != nil ? stops.share : 0
#else
        remote = []
        groundShare = 0
#endif
        if handover { onHandover?() }
        let height = Float(log2(1 / scale))
        let cloudGoal: Float = switch climb {
        case .down: 1 - smooth(12.4, 14.2, height)
        case .up: smooth(8.4, 10.4, height) * (1 - smooth(12.8, 14.2, height))
        case nil: 0
        }
        cloud = cloudGoal > cloud ? min(cloudGoal, cloud + Float(elapsed / 0.25)) : max(cloudGoal, cloud - Float(elapsed / 0.6))
        let rate = moving || scenes.parts.count > 1 || fog != fogGoal || easing || changing || cloud > 0 || leeway != room ? 60 : Platform.restingFrameRate
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
        lastRect = rect
        let size = SIMD2(Float(light.width), Float(light.height))

        func pass(_ texture: any MTLTexture) -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            return pass
        }
        // 1. Lit streets, and a softer copy of them at two distances. They change slowly, and cost the most in a
        // well-walked city, so while the map is still they skip frames.
        tick += 1
        if moving || scenes.parts.count > 1 || easing || tick % 3 == 0 {
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass(light)) else { return }
            for (i, part) in scenes.parts.enumerated() {
                let scene = part.layer, origin = scene.place.origin
                var uniforms = StrandUniforms()
                let near = rect.beside(origin.x + scene.place.size.width / 2)
                // The last is how far the open city's streets have faded.
                uniforms.place = SIMD4(Float(scale), Float((origin.x - near.minX) * scale), Float((origin.y - near.minY) * scale),
                                       i == scenes.parts.count - 1 ? 1 - showing : 0)
                uniforms.size = size
                uniforms.width = Float(StreetOverlay.baseWidth(zoomScale: scale))
                uniforms.time = Float(drift.time)
                uniforms.distance = distance
                for (pipeline, instances, count) in [(lightPipeline, scene.strands, scene.place.strands.count),
                                                     (beaconPipeline, scene.beacons, scene.place.beacons.count)] where count > 0 {
                    uniforms.weight = scenes.share(i, mix: mix, brightest: pipeline === lightPipeline)
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrandUniforms>.stride, index: 1)
                    encoder.setVertexBuffer(instances, offset: 0, index: 0)
                    encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StrandUniforms>.stride, index: 0)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
                }
            }
            for (dots, isCity, isRemote) in [(remote, false, true), (far, true, false), (close, false, false)] where !dots.isEmpty {
                guard let instances = dots.withUnsafeBytes({ device?.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) else { continue }
                var uniforms = StrandUniforms()
                uniforms.size = size
                uniforms.time = Float(drift.time)
                uniforms.weight = eased(fog) * (isCity || isRemote ? 1 : 1 - eased(cloud))
                uniforms.distance = isCity ? 1 : 0
                uniforms.width = isRemote ? 1 : NeonDots.proportion(at: scale)
                uniforms.place.w = isRemote ? groundShare : 0
                uniforms.place.z = isCity || isRemote ? 1 - lit : 0
                encoder.setRenderPipelineState(dotPipeline)
                encoder.setVertexBuffer(instances, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrandUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StrandUniforms>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dots.count)
            }
#if os(macOS)
            if fog > 0, let groundPipeline, !stops.ground.isEmpty,
               let instances = stops.ground.withUnsafeBytes({ device?.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) {
                var uniforms = StrandUniforms()
                uniforms.place = SIMD4(1, 0, 0, -1)
                uniforms.size = size
                uniforms.weight = eased(fog)
                encoder.setRenderPipelineState(groundPipeline)
                encoder.setVertexBuffer(instances, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrandUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<StrandUniforms>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: stops.ground.count)
            }
#endif
            encoder.endEncoding()
            if let blit = buffer.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: light)
                blit.endEncoding()
            }
            nearBlur.encode(commandBuffer: buffer, sourceTexture: lightSmall, destinationTexture: near)
            wideBlur.encode(commandBuffer: buffer, sourceTexture: lightSmall, destinationTexture: wide)
        }

        var sky = SkyUniforms()
        func placed(_ scene: Scene) -> SIMD4<Float> {
            let place = scene.place, near = rect.beside(place.origin.x + place.size.width / 2)
            return SIMD4(Float((near.minX - place.origin.x) / place.size.width), Float((rect.minY - place.origin.y) / place.size.height),
                         Float(rect.width / place.size.width), Float(rect.height / place.size.height))
        }
        sky.newer = placed(current)
        sky.older = placed(under)
        // Two scales a factor of two apart, blended, so zooming never jumps and the fog stays put on the ground.
        let level = log2(1 / scale)
        let across = ground.x(of: rect)
        func noise(_ power: Double) -> SIMD4<Float> {
            let cell = exp2(power) * 760
            return SIMD4(Float((across / cell).truncatingRemainder(dividingBy: 256)), Float((rect.minY / cell).truncatingRemainder(dividingBy: 256)),
                         Float(rect.width / cell), Float(rect.height / cell))
        }
        sky.small = noise(level.rounded(.down))
        sky.large = noise(level.rounded(.down) + 1)
        sky.blend = Float(level - level.rounded(.down))
        sky.time = Float(drift.time)
        sky.mix = mix
        sky.fog = eased(fog)
        sky.size = size
        sky.distance = distance
        sky.cloud = eased(cloud)
        sky.neon = neon
        sky.hush = eased(hush) * distance

        // 2. The shape of the fog.
        if fog > 0, let encoder = buffer.makeRenderCommandEncoder(descriptor: pass(mist)) {
            encoder.setRenderPipelineState(fogPipeline)
            encoder.setFragmentBytes(&sky, length: MemoryLayout<SkyUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }

        // 3. Everything together.
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(finalPipeline)
        encoder.setFragmentBytes(&sky, length: MemoryLayout<SkyUniforms>.stride, index: 0)
        for (i, texture) in [current.grid, under.grid, light, near, wide, mist].enumerated() {
            encoder.setFragmentTexture(texture, index: i)
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        // Streets only glow here, because the map draws them. Dots have nobody else to draw them, and are drawn over the
        // fog so they stay sharp.
        for (dots, pipeline, isCity, isRemote) in [(remote, corePipeline, false, true), (far, cityPipeline, true, false), (close, corePipeline, false, false)] where !dots.isEmpty {
            guard let instances = dots.withUnsafeBytes({ device?.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) else { continue }
            var uniforms = StrandUniforms()
            uniforms.size = size
            // A city's own dots stay behind the clouds with its streets. Your cities shine through.
            uniforms.weight = eased(fog) * (1 - eased(cloud) * (isCity || isRemote ? 0.6 : 1)) * neon * (isCity || isRemote ? lit : 1)
            uniforms.distance = isCity ? 1 : 0
            uniforms.width = isRemote ? 1 : NeonDots.proportion(at: scale)
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(instances, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<StrandUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dots.count)
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
#if DEBUG && os(iOS)
        Meter.fogFrames += 1
#endif

        if mix >= 1 {
            scenes.settle()
            if current.strands == nil, current.beacons == nil, fog == 0, fogGoal == 0 {
                scenes.removeAll()
                isPaused = true
                isHidden = true
            }
        }
    }

    /// The shader can be compiled without opening a map.
    static func shaderLibrary(in device: any MTLDevice) throws -> any MTLLibrary {
        try device.makeLibrary(source: shader, options: nil)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    // Gradient noise that repeats every 256 cells at every octave. Turning the gradients over time
    // makes shapes form and dissolve in place, with no overall direction.
    static float2 slope(int2 p, float time) {
        uint h = uint(p.x & 255) * 374761393u + uint(p.y & 255) * 668265263u;
        h = (h ^ (h >> 13)) * 1274126177u;
        h ^= h >> 16;
        float turn = (float((h >> 8) & 0xffu) / 255 - 0.5) * 2;
        float a = float(h & 0xffu) * 0.0246399 + time * (turn + (turn < 0 ? -0.4 : 0.4));
        return float2(cos(a), sin(a));
    }
    static float noise(float2 p, float time) {
        int2 i = int2(floor(p));
        float2 f = fract(p), u = f * f * f * (f * (f * 6 - 15) + 10);
        return mix(mix(dot(slope(i, time), f), dot(slope(i + int2(1, 0), time), f - float2(1, 0)), u.x),
                   mix(dot(slope(i + int2(0, 1), time), f - float2(0, 1)), dot(slope(i + int2(1, 1), time), f - float2(1, 1)), u.x), u.y);
    }

    // ---- Streets

    struct Strand { packed_float2 a, b; float warmth, seed; };
    struct StrandUniforms { float4 place; float2 size; float width, time, weight, distance; };
    struct Lit { float4 position [[position]]; float2 spot; float reach [[flat]]; float half_ [[flat]]; float3 color [[flat]]; };

    static float3 neon(float t) {
        constexpr float3 stops[5] = { float3(0.00, 0.85, 1.00), float3(0.16, 0.45, 1.00), float3(0.55, 0.25, 1.00),
                                      float3(1.00, 0.18, 0.78), float3(1.00, 0.36, 0.42) };
        t = clamp(t, 0.0, 0.9999) * 4;
        int i = int(t);
        return mix(stops[i], stops[i + 1], t - i);
    }
    // Dots stop at the magenta of a busy street. The coral past it looks angry in a spot of light.
    static float3 dotNeon(float t) { return neon(min(t, 0.75)); }

    vertex Lit strandVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                            const device Strand *strands [[buffer(0)]], constant StrandUniforms &u [[buffer(1)]]) {
        Strand s = strands[instance];
        float2 a = float2(s.a) * u.place.x + u.place.yz, b = float2(s.b) * u.place.x + u.place.yz;
        float reach = length(b - a);
        float2 along = reach > 0.001 ? (b - a) / reach : float2(1, 0), across = float2(-along.y, along.x);
        float warmth = clamp(s.warmth, 0.0, 1.0);
        float half_ = u.width * (0.55 + 1.75 * warmth) * 0.5;
        float pad = half_ + 1.5;
        float2 spot = float2((id & 1) ? reach + pad : -pad, (id >> 1) ? pad : -pad);
        float2 p = a + along * spot.x + across * spot.y;

        // Current wanders through the grid: whole districts swell slowly while single blocks hum.
        float2 ground = float2(s.a + s.b) * 0.5;
        float swell = noise(ground / 9000 + 40, u.time * 0.55) + 0.7 * noise(ground / 2100 + 90, u.time * 0.9);
        float hum = sin(u.time * (1.1 + s.seed * 2.3) + s.seed * 40) * 0.10;
        float power = (0.62 + 1.15 * warmth) * clamp(1 + swell * 1.5 + hum, 0.35, 1.5);
        float3 color = neon(s.warmth) * power;
        if (s.warmth > 1.5) color = float3(0.40, 0.44, 0.56);
        if (s.warmth < 0) color = float3(0.30, 0.38, 0.55) * 0.35;
        Lit out;
        out.position = float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1);
        out.spot = spot;
        out.reach = reach;
        out.half_ = half_;
        // Strands thinner than a pixel get dimmer instead. From far away a whole city's worth lands on a few pixels,
        // and would burn out to white.
        out.color = color * u.weight * (1 - u.place.w) * min(1.0, half_ * 2) * mix(1.0, 0.36 - 0.22 * warmth, u.distance);
        return out;
    }
    fragment float4 strandFragment(Lit in [[stage_in]]) {
        float distance = length(float2(in.spot.x - clamp(in.spot.x, 0.0, in.reach), in.spot.y));
        // Alpha is how much fog to clear, which is up to the beacons.
        return float4(in.color * clamp(max(in.half_, 0.5) + 0.5 - distance, 0.0, 1.0), 0);
    }

    // ---- Places

    struct Beacon { packed_float2 at; float reach, clear, warmth, alone, crowd, glow; };
    struct Spot { float4 position [[position]]; float2 offset; float spread [[flat]]; float clear [[flat]]; float3 color [[flat]]; float2 seed [[flat]]; };

    vertex Spot beaconVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                             const device Beacon *beacons [[buffer(0)]], constant StrandUniforms &u [[buffer(1)]]) {
        Beacon b = beacons[instance];
        float ground = b.reach * u.place.x;
        if (u.place.w < 0) {
            float2 offset = (float2(id & 1, id >> 1) * 2 - 1) * ground * 1.5;
            float2 p = float2(b.at) + offset;
            return {float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1),
                    offset, ground, b.clear * u.weight, float3(0), float2(b.warmth, b.alone)};
        }
        // Never too small to find from far away.
        float spread = max(ground * 0.6, mix(5.0, 13.0, b.alone));
        float2 offset = float2((id & 1) ? 3.6 : -3.6, (id >> 1) ? 3.6 : -3.6) * spread;
        float2 p = float2(b.at) * u.place.x + u.place.yz + offset;
        // Neighbors overlap more the farther away you are. Share the light out, so they add up to one glow.
        float overlap = 1 + b.crowd * 6.28 * spread * spread / max(1.0, ground * ground);
        // Up close, the streets and photos speak for themselves.
        float far = 1 - smoothstep(30.0, 160.0, ground);
        float breath = 1 + 0.12 * sin(u.time * 0.9 + fract(float2(b.at).x * 0.013) * 6.28);
        Spot out;
        out.position = float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1);
        out.offset = offset;
        out.spread = spread;
        out.clear = b.clear * u.weight;
        out.color = dotNeon(b.warmth) * b.glow * far * breath * (0.9 + 0.6 * b.warmth) * u.weight * (1 - u.place.w) / overlap;
        out.seed = fract(float2(b.at) * 0.00137) * 200;
        return out;
    }
    fragment float4 beaconFragment(Spot in [[stage_in]], constant StrandUniforms &u [[buffer(0)]]) {
        float2 p = in.offset / in.spread;
        if (u.place.w < 0) {
            // The reach wanders around 200 m, with a torn, soft edge fixed to the ground.
            float edge = 0.21 * noise(p * 1.2 + in.seed, 0) + 0.11 * noise(p * 2.8 + in.seed + 61, 0);
            float clear = 1 - smoothstep(0.64, 1.2, length(p) + edge);
            return float4(0, 0, 0, clear * in.clear);
        }
        // Light in fog is never round. It reaches farther here and falls short there.
        p += float2(noise(p * 0.75 + in.seed, u.time * 0.10), noise(p * 0.75 + in.seed + 37, u.time * 0.11)) * 1.5;
        float patchy = noise(p * 0.9 + in.seed + 71, u.time * 0.12) + 0.5 * noise(p * 2.1 + in.seed + 13, u.time * 0.16);
        float soft = exp(-0.5 * dot(p, p) * exp(patchy * 1.3)) * smoothstep(3.6, 2.2, length(in.offset) / in.spread);
        return float4(in.color * soft * 0.5, soft * in.clear);
    }

    // ---- Cities from far away

    struct Dot { packed_float2 at; float light, power, swell, clearing, grow, seed, calm, warmth, body, clears; };
    struct Bulb { float4 position [[position]]; float2 offset; float clears [[flat]]; float size [[flat]]; float light [[flat]]; float swell [[flat]]; float city [[flat]]; float clearing [[flat]]; float calm [[flat]]; float3 color [[flat]]; float3 street [[flat]]; float2 seed [[flat]]; };

    vertex Bulb dotVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                          const device Dot *dots [[buffer(0)]], constant StrandUniforms &u [[buffer(1)]]) {
        Dot d = dots[instance];
        Bulb out;
        // More photos make it bigger, and a little brighter.
        // Your cities have to look like something to click, so even a day's visit is more than a speck.
        float base = u.distance > 0.5 ? mix(3.2, 8.2, pow(d.power, 1.5)) * mix(0.8, 1.0, d.body) : mix(2.6, 8.6, pow(d.power, 1.5)) * mix(0.6, 1.0, d.body);
        // Inside a city they shrink along with the streets as you zoom out, but never to less than you could find.
        if (u.distance < 0.5) base = max(base * u.width, min(base, 2.2));
        out.size = base * (1 + 0.4 * d.swell) * d.grow;
        out.swell = d.swell;
        out.city = u.distance;
        out.offset = (float2(id & 1, id >> 1) * 2 - 1) * max(out.size * 7, d.clearing * 3);
        out.clearing = d.clearing;
        out.clears = d.clears;
        float2 p = float2(d.at) + out.offset;
        out.position = float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1);
        out.light = d.light * u.weight * mix(0.72, 1.0, d.power) * (1 + 0.35 * d.swell);
        // Your cities run from a quiet street's blue to a busy one's pink, as the streets look on screen.
        out.color = u.distance > 0.5 ? mix(dotNeon(0.2 + 0.7 * d.power), float3(1), 0.26) : dotNeon(0.02 + 0.66 * d.power);
        out.seed = d.seed;
        // Where the streets around it glow, it takes their color.
        out.calm = d.calm;
        out.street = dotNeon(d.warmth);
        out.color = mix(out.color, out.street, d.calm);
        return out;
    }
    static float3 bulb(Bulb in) {
        float r = length(in.offset) / in.size, edge = 0.75 / in.size;
        float core = 1 - smoothstep(1 - edge, 1 + edge, r);
        // Paler in the middle, like the gas in a tube, but still its own color.
        return mix(in.color, float3(1), 0.5 * (1 - smoothstep(0.05, 0.95, r))) * core;
    }
    // On its own, over everything else.
    fragment float4 coreFragment(Bulb in [[stage_in]]) {
        float r = length(in.offset) / in.size;
        // The glow fills in around the middle without adding to it, or it would burn out to white.
        float3 lamp = bulb(in);
        float3 color = lamp + in.color * exp(-0.5 * r * r / 2.2) * 0.34 * smoothstep(7.0, 4.0, r) * (1 - lamp);
        float4 bright = float4(color, max(color.r, max(color.g, color.b)));
        // Among glowing streets it's only a warm spot in their color, soft enough that they show through.
        float soft = (1 - smoothstep(0.4, 1.6, r)) * 0.7;
        float4 spot = float4(mix(in.street, float3(1), mix(0.45, 0.25, smoothstep(0.0, 0.9, r))) * soft, soft);
        return mix(bright, spot, in.calm) * min(1.0, in.light);
    }
    // A city from far away: a small light, bright in the middle and soon gone, with no edge or shade around it. It reads
    // as a point to click and not a button, and neighbors stay apart.
    fragment float4 cityFragment(Bulb in [[stage_in]]) {
        float r = length(in.offset) / in.size;
        float core = 1 - smoothstep(0.55, 1.3, r);
        // Passing through is a little dimmer, not see-through.
        float there = smoothstep(0.0, 0.2, in.light), dim = mix(0.86, 1.0, smoothstep(0.25, 0.85, in.light));
        // Paler in the middle, like the gas in a street.
        float3 fill = mix(in.color, float3(1), mix(0.5, 0.0, smoothstep(0.0, 0.9, r)) + 0.2 * in.swell) * mix(dim, 1.0, in.swell);
        // Only adds light, so there's never a darker step between the middle and the fog.
        float halo = exp(-0.5 * r * r / mix(1.3, 1.9, in.swell)) * mix(0.3, 0.46, in.swell) * smoothstep(3.6, 2.4, r) * dim;
        float3 color = fill * core + in.color * halo * (1 - core);
        return float4(color, core + (1 - core) * halo * 0.4) * there;
    }
    fragment float4 dotFragment(Bulb in [[stage_in]], constant StrandUniforms &u [[buffer(0)]]) {
        float2 p = in.offset / in.size;
        float r = length(p);
        // A city is drawn over the fog, so here there's only its light on the fog, kept close.
        float3 color = in.city > 0.5 ? float3(0) : bulb(in);
        // The fog around it glows, more here and less there, and thins enough for the dot to show.
        float2 q = p + float2(noise(p * 0.45 + in.seed, u.time * 0.10), noise(p * 0.45 + in.seed + 37, u.time * 0.11)) * 1.3;
        float end = smoothstep(7.0, 4.0, r);
        float halo = in.city > 0.5 ? exp(-0.5 * r * r / 2.2) * 0.34 : exp(-0.5 * r * r / 2.2) * 0.30 + exp(-0.5 * dot(q, q) / 6.5) * 0.17;
        color += in.color * halo * end;
        // Its light on the fog dims with it. The fog still opens as far.
        color *= 1 - 0.7 * in.calm;
        // You know the country around a city, too. The fog opens there, farther one way than another.
        float2 w = in.offset / in.clearing;
        w += float2(noise(w * 0.8 + in.seed + 11, u.time * 0.05), noise(w * 0.8 + in.seed + 53, u.time * 0.05)) * 0.9;
        float open = exp(-0.5 * dot(w, w) * exp(noise(w * 1.7 + in.seed + 91, u.time * 0.07) * 0.8)) * smoothstep(3.0, 1.9, length(in.offset) / in.clearing);
        return float4(color * (1 - u.place.z), open * 1.6 * (1 - u.place.w) * in.clears) * in.light;
    }

    // ---- Fog

    struct Sky { float4 newer, older, small, large; float2 size; float blend, time, mix, fog, distance, cloud, neon, hush; };
    struct Screen { float4 position [[position]]; float2 uv; };

    vertex Screen screenVertex(uint id [[vertex_id]]) {
        float2 uv = float2(id & 1, id >> 1);
        return { float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv };
    }

    static float billow(float2 p, float time) {
        // A breeze that keeps changing its mind.
        p += 0.55 * float2(sin(time * 0.031) + 0.5 * sin(time * 0.071 + 2), cos(time * 0.027) + 0.5 * sin(time * 0.059));
        // Bend the shapes only gently. Any more combs the fine detail into hair.
        float2 fold = float2(noise(p * 0.8 + float2(53, 17), time * 0.14), noise(p * 0.8 + float2(7, 131), time * 0.15));
        float2 q = p + fold * 0.56;
        float sum = 0, size = 0.56;
        for (int i = 0; i < 6; i++) {
            // It churns in place more than it travels.
            float n = noise(q, time * (0.12 + 0.09 * i));
            // Rounded billows on the middle sizes, plain wisps on the rest.
            sum += (i == 1 || i == 2 ? mix(n, 0.26 - abs(n) * 1.3, 0.35) : n) * size;
            // Turn each size a little, so they never line up.
            q = float2x2(1.6, 1.2, -1.2, 1.6) * q + float2(19, 47);
            size *= 0.44;
        }
        return clamp(0.5 + sum * 1.35, 0.0, 1.0);
    }
    static float layered(constant Sky &u, float2 uv) {
        return mix(billow(u.small.xy + uv * u.small.zw, u.time), billow(u.large.xy + uv * u.large.zw + 61, u.time), u.blend);
    }
    // Thickness, which way it slopes, and broad banks that ignore the ground entirely.
    fragment float4 fogFragment(Screen in [[stage_in]], constant Sky &u [[buffer(0)]]) {
        float2 step = 7 / u.size;
        float here = layered(u, in.uv);
        float bank = mix(noise((u.small.xy + in.uv * u.small.zw) * 0.35 + 31, u.time * 0.07),
                         noise((u.large.xy + in.uv * u.large.zw) * 0.35 + 31, u.time * 0.07), u.blend);
        return float4(here, layered(u, in.uv + float2(step.x, 0)) - here, layered(u, in.uv + float2(0, step.y)) - here, bank);
    }

    fragment float4 finalFragment(Screen in [[stage_in]], constant Sky &u [[buffer(0)]],
                                  texture2d<float> newer [[texture(0)]], texture2d<float> older [[texture(1)]],
                                  texture2d<float> light [[texture(2)]], texture2d<float> near [[texture(3)]],
                                  texture2d<float> wide [[texture(4)]], texture2d<float> mist [[texture(5)]]) {
        constexpr sampler ground(filter::linear, address::clamp_to_zero);
        constexpr sampler screen(filter::linear, address::clamp_to_edge);
        float alpha = 0, thick = 0.4;
        // How much there is in the air to glow.
        float air = 0;
        float2 tilt = 0;
        float3 color = 0;
        if (u.fog > 0) {
            float4 fog = mist.sample(screen, in.uv);
            thick = fog.x;
            tilt = fog.yz;
            // Look the ground up through the billows, so nothing in the fog traces a coast or a street.
            float2 bend = (float2(thick - 0.5, 0.5 - thick) * 60 + tilt * 520) / u.size;
            float2 known = newer.sample(ground, u.newer.xy + (in.uv + bend) * u.newer.zw).xy;
            if (u.mix < 1) known = mix(older.sample(ground, u.older.xy + (in.uv + bend) * u.older.zw).xy, known, u.mix);
            float bank = thick + fog.w * 0.25;                                // Broad banks, thicker here and thinner there.
            float unseen = mix(0.87, 1.0, smoothstep(0.18, 0.68, bank));      // Fog is the default, over streets, water and hills.
            unseen = mix(unseen, mix(0.76, 0.96, smoothstep(0.20, 0.62, bank)), u.distance); // From high up it thins, so coasts show.
            float wisps = smoothstep(0.55, 0.95, thick) * 0.25;               // Places you know: a stray wisp.
            float cover = mix(unseen, wisps, known.x) * (1 - 0.12 * known.y);
            air += cover * 0.88 * u.fog;
            // Everywhere you took photos clears too, streets or not. Bend these less, or the small ones would blow away.
            // They still glow like the fog around them, or they'd look like holes with bright rims.
            float spared = 1 - exp(-1.3 * light.sample(screen, in.uv + bend * 0.3).a);
            alpha = mix(cover, wisps, spared * 0.9) * 0.88;
            // Thin fog only looks like a smudge up close, so there it's fog or nothing. From high up, thin is all there is.
            alpha *= mix(smoothstep(0.26, 0.54, alpha), 1.0, u.distance) * u.fog;
            float shade = clamp(smoothstep(0.22, 0.86, thick) * 0.85 - dot(tilt, float2(0.6, 0.8)) * 2.4, 0.0, 1.0);
            // One billow can cover blocks, or states. If it's darker than the map, it's a stain and not fog.
            shade = mix(0.42, 1.0, shade);
            // Moonlit blue, about as bright as the map. Gray turns muddy over blue water, and navy hides everything.
            color = mix(float3(0.088, 0.105, 0.178), float3(0.248, 0.288, 0.430), shade);
            // Clouds close in from the thickest parts, and open up from the thinnest.
            alpha = mix(alpha, 0.985, smoothstep(0.0, 1.0, u.cloud * 1.8 - (1 - thick) * 0.8) * u.fog);
        }
        // Fog bends the light passing through it, blue more than red.
        float2 lens = tilt * 100 / u.size;
        float3 bent = float3(light.sample(screen, in.uv + lens * 0.88).r, light.sample(screen, in.uv + lens).g,
                             light.sample(screen, in.uv + lens * 1.14).b);
        float3 close = near.sample(screen, in.uv + lens * 0.5).rgb, far = wide.sample(screen, in.uv + lens).rgb;
        float3 glow = close * 0.35 + far * 0.32;
        glow += (bent * 0.46 + close * 0.52 + far * 1.15 * (0.4 + thick)) * air;
        // The map draws streets sharp. Nothing else draws the lights.
        // Whole cities stay sharp, and bring a glow of their own.
        glow *= 1 - 0.7 * u.distance;
        glow += light.sample(screen, in.uv + lens * 0.12).rgb * 1.0 * u.distance;
        // Where a lot of light piles up it levels off, and keeps more of its color instead of burning out to white.
        float peak = max(max(glow.r, glow.g), max(glow.b, 1e-4));
        glow = mix(1 - exp(-glow * 1.25), glow / peak * (1 - exp(-peak * 1.25)), 0.55);
        glow *= 1 - 0.34 * smoothstep(0.35, 1.0, max(max(glow.r, glow.g), glow.b));
        // Dither, because dark gradients band.
        float grain = fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453) - 0.5;
        // Dusk over all of the map. The fog keeps its color, and what's clear stays the brighter part.
        float dusk = 0.42 * u.hush * (1 - alpha);
        color = color * alpha * (1 - 0.3 * u.hush) + float3(0.020, 0.030, 0.070) * dusk;
        alpha += dusk;
        // Where there's no fog at all, light still needs a little to land on, or the system leaves it out.
        return float4(color + glow * u.neon + grain / 255, max(alpha, u.fog * 1.5 / 255));
    }
    """
}
