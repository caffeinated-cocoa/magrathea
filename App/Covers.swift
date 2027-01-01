import MagratheaKit
import MapKit
import Observation
import SwiftUI
import Vision

/// Picks a photo to stand for each city: a good one of a landmark, if you have one, and never of a person if there's any
/// other. Everything happens on this device.
@MainActor @Observable
final class Covers {
    private let defaults: UserDefaults
    private(set) var photos: [City.ID: Photo.ID]
    /// The cities whose photo is only the likeliest one, until the others have been looked at. Those aren't saved.
    @ObservationIgnored private var guesses: Set<City.ID> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        photos = defaults.dictionary(forKey: "cityPhotos") as? [City.ID: Photo.ID] ?? [:]
    }

    /// [latitude, longitude, meters], most iconic first. Written by Tools/landmarks.py.
    private static let landmarks: [City.ID: [[Double]]] = Bundle.main.url(forResource: "Landmarks", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([City.ID: [[Double]]].self, from: $0) } ?? [:]

    struct Candidate: Sendable {
        let id: Photo.ID
        /// 0 to 1 for how close it is to how famous a landmark.
        let fame: Double
        /// 0 to 1 for where it ranks among the candidates' photo scores.
        let standing: Double
        /// How likely it is to win, before anyone's looked at it.
        var promise: Double { standing * 0.4 + fame * 0.8 }
    }

    private func choose(_ photo: Photo.ID?, for city: City.ID, isGuess: Bool = false) {
        if isGuess { guesses.insert(city) } else { guesses.remove(city) }
        photos[city] = photo
        if !isGuess { defaults.set(photos.filter { !guesses.contains($0.key) }, forKey: "cityPhotos") }
    }

    /// Fills in the cities without a photo. Looking at the candidates takes minutes on a slower Mac, so each city gets
    /// its likeliest one first, and then the best one. `best` lists your photos, best first.
    /// Tests judge candidates their own way.
    func find(for cities: [City], best: [Photo], waiting: () async -> Void = {},
              judge: ((Candidate) async -> Double?)? = nil) async {
        var open: [(city: City.ID, candidates: [Candidate])] = [], changed = 0
        for city in cities {
            await waiting()
            let spots = Self.landmarks[city.id] ?? [], current = guesses.contains(city.id) ? nil : photos[city.id]
            let candidates: [Candidate]? = await Task.detached(priority: .utility) {
                Self.candidates(for: city, best: best, near: spots, keeping: current)
            }.value
            // A newer search may have started while this one looked.
            guard !Task.isCancelled else { return }
            guard let candidates else { continue }
            if photos[city.id] == nil, let likeliest = candidates.max(by: { $0.promise < $1.promise }) {
                choose(likeliest.id, for: city.id, isGuess: true)
            }
            open.append((city.id, candidates))
        }
        if !guesses.isEmpty { appLog.notice("City photos: \(self.guesses.count) likeliest ones") }
        for (city, candidates) in open {
            await waiting()
            var winner: (id: Photo.ID, score: Double)?
            for candidate in candidates {
                let score = if let judge { await judge(candidate) } else { await Self.score(candidate) }
                // Checked after the last one too, so an abandoned search never publishes.
                guard !Task.isCancelled else { return }
                if let score, score > winner?.score ?? -.infinity { winner = (candidate.id, score) }
            }
            // None are on this device yet, so the likeliest one stands in, and next time they're looked at again.
            guard let winner else { continue }
            if winner.id != photos[city] {
                changed += 1
                // Its icon comes first, so the row goes straight from one picture to the other.
                if judge == nil { await CityIcon.prepare(winner.id) }
                guard !Task.isCancelled else { return }
            }
            choose(winner.id, for: city)
        }
        appLog.notice("City photos: \(self.photos.count), looked at \(open.count), changed \(changed)")
    }

    private static func score(_ candidate: Candidate) async -> Double? {
        guard let image = await PhotoLibrary.image(for: candidate.id, pixels: 360, network: false)?.pixels else { return nil }
        let look = await Task.detached(priority: .utility) { await Self.look(of: image) }.value
        // A landmark nearby only counts for much if the photo looks like one.
        return look.quality * 0.5 + candidate.standing * 0.4 + candidate.fame * (0.3 + 1.1 * look.iconic) + look.iconic * 0.5 - look.dull
    }

    /// The best few near each landmark, then the best few anywhere.
    nonisolated static func candidates(for city: City, best: [Photo], near spots: [[Double]], keeping current: Photo.ID?,
                                       people: ([Photo.ID]) -> Set<Photo.ID> = PhotoLibrary.people) -> [Candidate]? {
        let local = best.filter { $0.kind != .video && city.contains($0.coordinate) }
            + (spots.isEmpty ? [] : best.filter { $0.kind != .video && !city.contains($0.coordinate) && city.surroundings.contains($0) && Self.fame(of: $0, among: spots) > 0.2 })
        let kept = local.contains { $0.id == current }
        if kept, let current, people([current]).isEmpty { return nil }
        // Only the best of each burst, or one evening's could take every place.
        let order = Dictionary(local.enumerated().map { ($1.id, $0) }, uniquingKeysWith: min)
        let extras = Set(Moments.bursts(local).flatMap { burst in
            burst.sorted { order[$0.id]! < order[$1.id]! }.dropFirst().map(\.id)
        })
        var shots = local.filter { !extras.contains($0.id) }
        // Looking through all of a city's would take too long, and the best are where the picture comes from.
        let top = Set(shots.prefix(300).map(\.id) + shots.lazy.filter { Self.fame(of: $0, among: spots) > 0.3 }.prefix(300).map(\.id))
        let portraits = people(Array(top))
        if portraits.count < top.count { shots.removeAll { portraits.contains($0.id) || !top.contains($0.id) } } else if kept { return nil }
        var picked: [Int] = []
        for spot in spots {
            picked += shots.indices.lazy.filter { fame(of: shots[$0], among: [spot]) > 0.3 }.prefix(12)
        }
        picked += shots.indices.prefix(24)
        var seen = Set<Int>()
        picked = picked.filter { seen.insert($0).inserted }
        return picked.map { Candidate(id: shots[$0].id, fame: fame(of: shots[$0], among: spots), standing: 1 - Double($0) / Double(max(1, shots.count))) }
    }

    nonisolated private static func fame(of photo: Photo, among spots: [[Double]]) -> Double {
        spots.enumerated().map { rank, spot in
            let dy = (photo.latitude - spot[0]) * 111_195, dx = (photo.longitude - spot[1]) * 111_195 * cos(spot[0] * .pi / 180)
            return max(0.4, 1 - 0.07 * Double(rank)) * exp(-(dx * dx + dy * dy) / (spot[2] * spot[2]))
        }.max() ?? 0
    }

    nonisolated private static let iconic: [String: Double] = [
        "bridge": 1, "tower": 1, "monument": 1, "castle": 1, "clock_tower": 1, "belltower": 1, "dome": 1, "ruins": 1, "pyramid": 1, "arch": 0.9,
        "skyscraper": 0.9, "cityscape": 1, "statue": 0.8, "ferris_wheel": 0.9, "lighthouse": 1, "fountain": 0.6, "harbour": 0.7, "building": 0.4,
        "mountain": 0.5, "beach": 0.5, "palm_tree": 0.5, "ocean": 0.4, "cliff": 0.5, "sunset_sunrise": 0.5, "stadium": 0.4, "pier": 0.6, "canyon": 0.6
    ]
    nonisolated private static let dull: Set<String> = [
        "people", "adult", "child", "baby", "food", "document", "screenshot", "sign", "interior_room", "interior_shop", "cat", "dog", "clothing", "drink", "receipt", "automobile"
    ]

    /// What Vision makes of a photo. `quality` is from -1 to 1, the others from 0 up.
    nonisolated private static func look(of image: CGImage) async -> (quality: Double, iconic: Double, dull: Double) {
        async let labels = try? ClassifyImageRequest().perform(on: image)
        async let aesthetics = try? CalculateImageAestheticsScoresRequest().perform(on: image)
        async let faces = try? DetectFaceRectanglesRequest().perform(on: image)
        var icon = 0.0, dullness = 0.0
        for label in await labels ?? [] where label.confidence > 0.1 {
            icon = max(icon, Double(label.confidence) * (iconic[label.identifier] ?? 0))
            if dull.contains(label.identifier) { dullness = max(dullness, Double(label.confidence) * 0.7) }
        }
        let quality = await aesthetics
        if quality?.isUtility == true { dullness += 0.8 }
        // A face in the distance is fine. A portrait isn't.
        let largest = await (faces ?? []).map { $0.boundingBox.width * $0.boundingBox.height }.max() ?? 0
        return (Double(quality?.overallScore ?? 0), icon, dullness + min(1, Double(largest) * 25))
    }
}

/// A globe among the stars, in the same shape as the cities below it and no brighter than their photos.
struct AllCitiesIcon: View {
    /// Across, down, size and brightness. Thick on one side and thin on the other, as they are.
    private static let stars: [(x: Double, y: Double, size: Double, light: Double)] = [
        (29.6, 4.2, 1.9, 1), (33.8, 7.6, 0.9, 0.6), (25.2, 6.4, 0.8, 0.5), (36.9, 3.1, 0.8, 0.55), (37.2, 12.7, 1.3, 0.8), (31.9, 10.9, 0.7, 0.45),
        (21.3, 2.6, 0.7, 0.45), (34.9, 18.4, 0.7, 0.5), (9.1, 5.7, 1.1, 0.7), (3.4, 19.8, 0.8, 0.5), (4.9, 30.6, 1.6, 0.9), (8.3, 34.9, 0.8, 0.55),
        (2.7, 36.4, 0.9, 0.5), (17.6, 37.3, 0.8, 0.5), (36.1, 32.8, 0.9, 0.6)
    ]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.13, green: 0.12, blue: 0.22), Color(red: 0.27, green: 0.23, blue: 0.38)],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
            Canvas { context, _ in
                for star in Self.stars {
                    let dot = CGRect(x: star.x - star.size / 2, y: star.y - star.size / 2, width: star.size, height: star.size)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(star.light * 0.8)))
                }
            }
            Image(systemName: "globe.americas.fill").font(.system(size: 25, weight: .light)).foregroundStyle(.white)
        }
        .modifier(CityShape())
    }
}

private struct CityShape: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
    }
}

/// A city in the sidebar: your photo of it, or a building until there is one.
struct CityIcon: View {
    let photo: Photo.ID?
    let isHome: Bool
    /// With the photo it's of. When a better one's picked, this stays until that's here to fade in over it.
    @State private var shown: (id: Photo.ID, image: PlatformImage)?
    /// Kept while they're some city's photo, so rows never load twice. They're small.
    @MainActor private static var loaded: [Photo.ID: PlatformImage] = [:]

    /// Before they scroll into view. `photos` are every city's, so any others can go.
    @MainActor static func load(_ photos: [Photo.ID], using image: ((Photo.ID) async -> PlatformImage?)? = nil) async {
        let wanted = Set(photos)
        loaded = loaded.filter { wanted.contains($0.key) }
        for photo in photos where loaded[photo] == nil && !Task.isCancelled {
            loaded[photo] = if let image { await image(photo) } else { await PhotoLibrary.image(for: photo, pixels: 160, network: true) }
        }
    }

    /// If it's on this device.
    @MainActor static func prepare(_ photo: Photo.ID) async {
        guard loaded[photo] == nil, let image = await PhotoLibrary.image(for: photo, pixels: 160, network: false) else { return }
        loaded[photo] = image
    }

    @MainActor static func cached(_ photo: Photo.ID) -> PlatformImage? { loaded[photo] }

    var body: some View {
        ZStack {
            if let image = photo.flatMap({ Self.loaded[$0] ?? shown?.image }) {
                FadingImage(image: image).transition(.opacity)
            } else {
                Rectangle().fill(Color.blue.gradient)
                Image(systemName: "building.2.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .modifier(CityShape())
        .overlay(alignment: .bottomTrailing) {
            if isHome {
                Image(systemName: "house.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 17, height: 17).background(.blue.gradient, in: .circle)
                    .offset(x: 4, y: 4)
                    .accessibilityLabel("Home")
            }
        }
        .task(id: photo) {
            guard let photo else { shown = nil; return }
            if let loaded = Self.loaded[photo] { shown = (photo, loaded); return }
            // From iCloud, the sharp one can take a while, or never come. What's on this device does until then.
            let sharp = await PhotoLibrary.image(for: photo, pixels: 160, network: true) { soft in
                if Self.loaded[photo] == nil { withAnimation(.smooth) { shown = (photo, soft) } }
            }
            guard !Task.isCancelled else { return }
            // The last one was another photo's, and has had its turn.
            guard let loaded = sharp else { if shown?.id != photo { withAnimation(.smooth) { shown = nil } }; return }
            withAnimation(.smooth) {
                Self.loaded[photo] = loaded
                shown = (photo, loaded)
            }
        }
    }
}
