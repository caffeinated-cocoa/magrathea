#if os(macOS)
import MagratheaKit
import SwiftUI

struct AdventurePanel: View {
    let atlas: Atlas

    var body: some View {
        let detail = atlas.adventures.detail
        ZStack {
            if let detail {
                AdventureDetail(atlas: atlas, entry: detail)
                    .id(detail.id)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            HStack {
                switch atlas.adventureBack {
                case .place: PanelButton(symbol: "chevron.left", title: "Back to Place", atlas: atlas, action: atlas.backToPlace)
                case .list: PanelButton(symbol: "chevron.left", title: "Back to Adventures", atlas: atlas, action: atlas.backToAllAdventures)
                case .trip: PanelButton(symbol: "chevron.left", title: "Back to Trip", atlas: atlas, action: atlas.backToTrip)
                case nil: EmptyView()
                }
                Spacer()
                PanelButton(symbol: "xmark", title: "Close", atlas: atlas, action: atlas.closeAdventure)
            }
            .padding(.horizontal, 10).padding(.top, PanelButton.topInset)
        }
        .animation(.smooth(duration: 0.2), value: detail?.id)
        .modifier(PlacePanelGlass())
    }
}

struct AllAdventuresPanel: View {
    let atlas: Atlas
    let city: City

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Adventures").font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(city.title).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.trailing, 40)
                AdventureRows(atlas: atlas, entries: atlas.adventures(in: city), byYear: true, open: atlas.chooseListedAdventure)
            }
            .padding(.horizontal, 14).padding(.top, 13).padding(.bottom, 16)
        }
        .modifier(PanelScroller())
        .overlay(alignment: .topTrailing) {
            if atlas.adventures.detail == nil {
                PanelButton(symbol: "xmark", title: "Close", atlas: atlas, action: atlas.closePanel)
                    .padding(.trailing, 10).padding(.top, PanelButton.topInset)
            }
        }
        .modifier(PlacePanelGlass())
    }
}

struct AdventureRows: View {
    let atlas: Atlas
    let entries: [AdventureBrowse.Entry]
    var byYear = false
    let open: (Adventure.ID) -> Void

    var body: some View {
        ForEach(AdventureDate.groups(entries, reference: atlas.streets.reference, byYear: byYear), id: \.title) { group in
            Text(group.title).font(.headline).padding(.top, 14).accessibilityAddTraits(.isHeader)
            ForEach(group.entries) { entry in
                AdventureRow(atlas: atlas, entry: entry) { open(entry.id) }
            }
        }
    }
}

/// A day in a list: a photo, where it went and when.
struct AdventureRow: View {
    let atlas: Atlas
    let entry: AdventureBrowse.Entry
    var onCityPage = false
    let open: () -> Void

    var body: some View {
        let date = AdventureDate.title(entry.day, reference: atlas.streets.reference)
        Button(action: open) {
            AdventureRowLabel(title: entry.label ?? date, date: entry.label == nil ? nil : date,
                              area: nil, cover: atlas.best(atlas.adventurePhotos(entry)), waitForMap: onCityPage ? atlas : nil)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(entry.label ?? "")
    }
}

private struct AdventureRowLabel: View {
    let title: String
    let date, area: String?
    let cover: Photo?
    let waitForMap: Atlas?

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                if let cover {
                    Picture(photo: cover, pixels: 100, waitForMap: waitForMap)
                        .frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 9)).accessibilityHidden(true)
                }
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                // Two lines before anything gets smaller: "A to B" runs long.
                Text(title).font(.body.weight(.medium)).foregroundStyle(Color.primary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let area { Text(area).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                if let date { Text(date).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 3)
    }
}

private struct AdventureDetail: View {
    let atlas: Atlas
    let entry: AdventureBrowse.Entry
    @State private var position: Photo.ID?

    var body: some View {
        let photos = atlas.adventurePhotos(entry)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                let date = AdventureDate.title(entry.day, reference: atlas.streets.reference)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.label ?? date).font(.system(size: titleSize, weight: .bold)).accessibilityAddTraits(.isHeader)
                    if entry.label != nil { Text(date).font(.callout).foregroundStyle(.secondary) }
                }
                // On a line with the buttons.
                .padding(.trailing, 40).padding(.leading, atlas.adventureBack == nil ? 0 : 40)
                Color.clear.frame(height: 4)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(photos) { photo in
                        PlacePhotoTile(photo: photo, zone: entry.day.timeZone, atlas: atlas, photos: photos, open: atlas.viewAdventurePhoto)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
                .scrollTargetLayout()
            }
            .padding(.horizontal, 14)
            .padding(.top, 13).padding(.bottom, 16)
        }
        .modifier(PanelScroller())
        .scrollPosition(id: $position, anchor: .top)
        .environment(\.timeZone, entry.day.timeZone)
    }

    /// Smaller if that's what keeps a long name, like Vondelparkbuurt, on one line.
    private var titleSize: Double {
        let room = PlacePanel.width - 28 - 40 - (atlas.adventureBack == nil ? 0 : 40)
        let font = NSFont.systemFont(ofSize: 24, weight: .bold)
        let widest = (entry.label ?? "").split(separator: " ").map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return widest < room ? 24 : max(15, (24 * (room - 2) / widest).rounded(.down))
    }
}

enum AdventureDate {
    /// As in "Dec 27", for under the year.
    static func short(_ day: Adventure) -> String {
        day.day.formatted(Date.FormatStyle(calendar: .gregorian(in: day.timeZone), timeZone: day.timeZone).month(.abbreviated).day())
    }

    static func absolute(_ day: Adventure) -> String {
        day.day.formatted(Date.FormatStyle(calendar: .gregorian(in: day.timeZone), timeZone: day.timeZone).month(.abbreviated).day().year())
    }

    private static func local(_ day: Adventure, relativeTo reference: Date) -> (Calendar, Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = day.timeZone
        let age = calendar.dateComponents([.day], from: day.day, to: calendar.startOfDay(for: reference)).day ?? 0
        return (calendar, age)
    }

    static func title(_ day: Adventure, reference: Date) -> String {
        let (calendar, age) = local(day, relativeTo: reference)
        switch age {
        case 0: return "Today"
        case 1: return "Yesterday"
        case 2...6: return "Last \(day.day.formatted(Date.FormatStyle(calendar: calendar, timeZone: day.timeZone).weekday(.wide)))"
        default: return absolute(day)
        }
    }

    static func groups(_ entries: [AdventureBrowse.Entry], reference: Date, byYear: Bool = false) -> [(title: String, entries: [AdventureBrowse.Entry])] {
        var keys: [Int] = []
        var buckets: [Int: (title: String, entries: [AdventureBrowse.Entry])] = [:]
        for entry in entries {
            let day = entry.day
            let (calendar, age) = local(day, relativeTo: reference)
            let year = calendar.component(.year, from: day.day)
            let key: Int
            let title: String
            if byYear {
                (key, title) = (year, String(year))
            } else {
                switch age {
                case 0...6: (key, title) = (Int.max, "Past Week")
                case 7...29: (key, title) = (Int.max - 1, "Past Month")
                default:
                    if calendar.component(.year, from: reference) == year {
                        key = 10_000 + calendar.component(.month, from: day.day)
                        title = day.day.formatted(Date.FormatStyle(calendar: calendar, timeZone: day.timeZone).month(.wide))
                    } else {
                        (key, title) = (year, String(year))
                    }
                }
            }
            if buckets[key] == nil {
                keys.append(key)
                buckets[key] = (title, [])
            }
            buckets[key]?.entries.append(entry)
        }
        return keys.sorted(by: >).compactMap { buckets[$0] }
    }
}
#endif
