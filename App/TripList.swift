#if os(macOS)
import MagratheaKit
import MapKit
import SwiftUI

enum TripList {
    struct Row: Identifiable, Sendable {
        var id: DateInterval { trip }
        let trip: DateInterval
        let title: String?
        /// As in "Oct 9 – 12", for under the year.
        let days: String
        /// The same with the year.
        let dates: String
        let year: Int
        let cover: Photo
        let region: MKCoordinateRegion
        /// Where it's named for, in the order of the title.
        let places: [Place]
    }

    /// One of the main places on a trip, and where its light is.
    struct Place: Sendable, Equatable {
        let title: String
        let latitude, longitude: Double
        let photos: Int
        var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    }

    struct Year: Identifiable, Sendable {
        var id: Int { year }
        let year: Int
        var rows: [Row]
    }

    /// Use the same photos and eligibility as the map, including the small stops that have no city light.
    static func remoteLights(for photos: [Photo], cities: [City], catalog: PlaceNames.Catalog) -> [Photo.ID: RemotePlace] {
        let lookup = CityLookup(cities)
        var own = [[Photo]](repeating: [], count: cities.count), outside: [Photo] = []
        for photo in photos where CLLocationCoordinate2DIsValid(photo.coordinate) {
            let city = lookup.near(latitude: photo.latitude, longitude: photo.longitude)
                .filter { cities[$0].contains(photo.coordinate) }.min { cities[$0].area < cities[$1].area }
            if let city { own[city].append(photo) }
            else { outside.append(photo) }
        }
        let eligible = RemotePlace.eligible(outside: outside, own: own, cities: cities)
        return byPhoto(RemotePlace.find(outside: eligible, among: photos, catalog: catalog))
    }

    static func byPhoto(_ remote: [RemotePlace]) -> [Photo.ID: RemotePlace] {
        var result: [Photo.ID: RemotePlace] = [:]
        for place in remote {
            for photo in place.photos { result[photo.id] = place }
        }
        return result
    }

    static func prepare(_ trips: [DateInterval], photos: [Photo], cities: [City], home: [City],
                        scores: [Photo.ID: Float]) throws -> [Year] {
        let photos = photos.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        guard !trips.isEmpty else { return [] }
        let catalog = PlaceNames.Catalog(cities)
        let remote = remoteLights(for: photos, cities: cities, catalog: catalog)
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        let short = DateIntervalFormatter()
        short.dateTemplate = "MMMd"
        var years: [Int: [Row]] = [:]
        var start = 0, end = 0
        for trip in trips.sorted(by: { $0.start < $1.start }) {
            try Task.checkCancellation()
            while start < photos.count, photos[start].date < trip.start { start += 1 }
            end = max(start, end)
            while end < photos.count, photos[end].date <= trip.end { end += 1 }
            // Trips don't overlap, and come from these same photos.
            let during = photos[start..<end]
            guard let first = during.first, let last = during.last else { continue }
            let away = during.filter { photo in !home.contains { $0.contains(photo.coordinate) } }
            let showing = away.isEmpty ? during : away[...]
            let ranked = Array(destinations(in: showing, catalog: catalog, remote: remote).prefix(3))
            let shown = ranked.sorted { $0.first < $1.first }
            let places = shown.map { stop in
                let center = stop.center
                return Place(title: stop.name.text, latitude: center.latitude, longitude: center.longitude, photos: stop.photos.count)
            }
            let firstZone = PhotoZones.zone(at: first.coordinate), lastZone = PhotoZones.zone(at: last.coordinate)
            let calendar = Calendar.gregorian(in: firstZone)
            let year = calendar.component(.year, from: trip.start)
            // Each end by the clock there, as one clock, so that they still read as a range.
            let shift = Double(lastZone.secondsFromGMT(for: trip.end) - firstZone.secondsFromGMT(for: trip.end))
            let end = trip.end + shift, range = calendar.startOfDay(for: end) < calendar.startOfDay(for: trip.start) ? (end, trip.start) : (trip.start, end)
            formatter.timeZone = firstZone
            short.timeZone = firstZone
            let dates = formatter.string(from: range.0, to: range.1), days = short.string(from: range.0, to: range.1)
            let kept = ranked.flatMap(\.photos)
            let cover = kept.max { (scores[$0.id] ?? 0, $0.date) < (scores[$1.id] ?? 0, $1.date) } ?? first
            let title = places.map(\.title).joined(separator: " · ")
            years[year, default: []].append(Row(trip: trip, title: title, days: days, dates: dates, year: year, cover: cover, region: Search.region(showing: kept), places: places))
        }
        return years.keys.sorted(by: >).map { Year(year: $0, rows: years[$0]!.reversed()) }
    }

    static func visible(_ years: [Year], since: Date?, until: Date) -> [Year] {
        years.compactMap { year in
            let rows = year.rows.filter { $0.trip.end >= (since ?? .distantPast) && $0.trip.end <= until }
            return rows.isEmpty ? nil : Year(year: year.year, rows: rows)
        }
    }
}

/// The small pictures beside trips and adventures. They're shrunk, rounded and decoded off the main thread, mostly
/// before they scroll into view, so scrolling only has to put them up.
@MainActor
enum RowPictures {
    /// A few hundred at 80 pixels square is a few megabytes.
    private static var made: [Photo.ID: CGImage] = [:]

    static func cached(_ id: Photo.ID) -> CGImage? { made[id] }

    static func make(_ id: Photo.ID, network: Bool) async -> CGImage? {
        if let image = made[id] { return image }
        guard let picture = await PhotoLibrary.image(for: id, pixels: 160, network: network),
              let full = picture.cgImage(forProposedRect: nil, context: nil, hints: nil), !Task.isCancelled else { return nil }
        let corners = RoundedRectangle(cornerRadius: 18).path(in: CGRect(x: 0, y: 0, width: 80, height: 80)).cgPath
        let small = await Task.detached(priority: .userInitiated) { square(full, clippedTo: corners) }.value
        made[id] = small
        return small
    }

    /// The middle of it, as the row shows it.
    private nonisolated static func square(_ image: CGImage, clippedTo corners: CGPath) -> CGImage? {
        guard let context = CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.addPath(corners)
        context.clip()
        context.interpolationQuality = .high
        let scale = 80 / Double(max(1, min(image.width, image.height)))
        let width = Double(image.width) * scale, height = Double(image.height) * scale
        context.draw(image, in: CGRect(x: (80 - width) / 2, y: (80 - height) / 2, width: width, height: height))
        return context.makeImage()
    }

    /// Trips and adventures from the top, whatever's on this device, while the map holds still.
    static func prepare(_ photos: [Photo], in atlas: Atlas) async {
        for photo in photos where made[photo.id] == nil {
            await atlas.mapRest()
            guard !Task.isCancelled else { return }
            _ = await make(photo.id, network: false)
        }
    }
}

struct RowPicture: View {
    let atlas: Atlas
    let photo: Photo
    /// What it asked for and got. Nothing means there's no picture to be had.
    @State private var loaded: (id: Photo.ID, image: CGImage?)?

    var body: some View {
        ZStack {
            if let image = RowPictures.cached(photo.id) ?? (loaded?.id == photo.id ? loaded?.image : nil) {
                Image(decorative: image, scale: 2)
            } else {
                RoundedRectangle(cornerRadius: 9).fill(.secondary.opacity(0.1))
                if loaded?.id == photo.id {
                    Image(systemName: "icloud.slash").foregroundStyle(.secondary).accessibilityLabel("Preview unavailable")
                } else {
                    LoadingRing(size: 22)
                }
            }
        }
        .frame(width: 40, height: 40).accessibilityHidden(true)
        .task(id: photo.id) {
            guard RowPictures.cached(photo.id) == nil else { return }
            await atlas.mapRest()
            guard !Task.isCancelled else { return }
            let image = await RowPictures.make(photo.id, network: true)
            guard !Task.isCancelled else { return }
            loaded = (photo.id, image)
        }
    }
}

struct TripsPanel<Row: View>: View {
    let atlas: Atlas
    let title: String
    let subtitle: String
    let years: [TripList.Year]
    @ViewBuilder let row: (TripList.Row) -> Row

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.trailing, 40)
                if years.isEmpty {
                    Text("No trips in this time range.").font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                }
                ForEach(years) { year in
                    Text(String(year.year)).font(.headline).padding(.top, 14).accessibilityAddTraits(.isHeader)
                    ForEach(year.rows) { row($0) }
                }
            }
            .padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 16)
        }
        .modifier(PanelScroller())
        .overlay(alignment: .topTrailing) {
            // Also beside a journey picked from it. A trip's place, over it, has a button of its own.
            if atlas.tripPage == nil {
                PanelButton(symbol: "xmark", title: "Close", atlas: atlas) {
                    if atlas.openTrip == nil { atlas.closePanel() } else { atlas.closeTrip() }
                }
                .padding(.trailing, 10).padding(.top, PanelButton.topInset)
            }
        }
        .modifier(PlacePanelGlass())
    }
}

struct CityTripRow: View {
    let atlas: Atlas
    let city: City
    let row: TripList.Row
    let open: () -> Void

    var body: some View {
        let local = atlas.cityTrip(row, in: city)
        let count = local.map { "\($0.count.formatted()) \($0.count == 1 ? "photo" : "photos")" }
        let others = local.flatMap { $0.elsewhere.isEmpty ? nil : "Also \($0.elsewhere.joined(separator: " · "))" }
        let detail = [count, others].compactMap { $0 }.joined(separator: " · ")
        TripBrowseRow(atlas: atlas, title: local?.dates ?? row.dates, detail: detail.isEmpty ? nil : detail,
                      photo: local?.cover, selected: atlas.openTrip?.row.id == row.id, open: open)
            .equatable()
    }
}

struct TripBrowseRow: View, Equatable {
    let atlas: Atlas
    let title: String
    let detail: String?
    let photo: Photo?
    var selected = false
    let open: () -> Void

    /// A row's button always does the same, so only what it shows says whether to draw it again. Without this, every
    /// change to the sidebar drew all the rows of every list over.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.detail == b.detail && a.photo?.id == b.photo?.id && a.selected == b.selected
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 11) {
                ZStack {
                    if let photo, !atlas.excluded.contains(photo.id) {
                        RowPicture(atlas: atlas, photo: photo)
                    }
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.body.weight(.medium))
                        .foregroundStyle(Color.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 3).padding(.horizontal, 4)
        }
        .buttonStyle(BrowseButtonStyle(radius: 9, selected: selected))
        .help(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Keeps the label's own colors while giving a button hover, press and selection feedback.
struct BrowseButtonStyle: ButtonStyle {
    let radius: CGFloat
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Highlight(configuration: configuration, radius: radius, selected: selected)
    }

    private struct Highlight: View {
        let configuration: Configuration
        let radius: CGFloat
        let selected: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius)
            configuration.label
                .background {
                    if selected { shape.fill(.primary.opacity(0.12)) }
                    if enabled, hovering || focused || configuration.isPressed {
                        shape.fill(.primary.opacity(configuration.isPressed ? 0.12 : 0.07))
                    }
                }
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}
#endif
