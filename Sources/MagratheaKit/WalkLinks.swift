import Foundation

/// Connects a stretch you only passed through to the places on the same walks where you took photos.
public struct WalkLinks: Sendable {
    private let segments: StreetSegments
    private let joined: [Int: [Int]]

    /// Only sections in `walked` can lead anywhere.
    public init(segments: [StreetSegment], walked: some Sequence<Int>) {
        self.init(segments: StreetSegments(segments), walked: walked)
    }

    public init(segments: StreetSegments, walked: some Sequence<Int>) {
        self.segments = segments
        var joined: [Int: [Int]] = [:]
        for i in walked {
            let segment = segments[i]
            joined[segment.a, default: []].append(i)
            if segment.b != segment.a { joined[segment.b, default: []].append(i) }
        }
        self.joined = joined
    }

    /// The way from `sections` to the nearest photo in each direction, following only what was walked that day.
    /// Looks at the most recent `days` walks. `visits` is by segment.
    public func toPhotos(from sections: Set<Int>, visits: [Int: [StreetVisit]], calendar: Calendar, days: Int = 6) -> Set<Int> {
        let walks = Set(sections.flatMap { visits[$0] ?? [] }.map { calendar.startOfDay(for: $0.date) })
        var result: Set<Int> = []
        for day in walks.sorted(by: >).prefix(days) {
            guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            /// Nil if you weren't there that day, otherwise whether you took a photo.
            func photographed(_ segment: Int) -> Bool? {
                let that = (visits[segment] ?? []).filter { $0.date >= day && $0.date < end }
                return that.isEmpty ? nil : that.contains { !$0.inferred }
            }
            var distance: [Int: Double] = [:], previous: [Int: Int] = [:], done: Set<Int> = []
            for section in sections where photographed(section) != nil { distance[section] = 0 }
            var open = Set(distance.keys), found = 0
            while found < 2, let next = open.min(by: { (distance[$0]!, $0) < (distance[$1]!, $1) }) {
                open.remove(next)
                done.insert(next)
                if photographed(next) == true {
                    found += 1
                    var step: Int? = next
                    while let segment = step, !sections.contains(segment) {
                        result.insert(segment)
                        step = previous[segment]
                    }
                    continue
                }
                for node in [segments[next].a, segments[next].b] {
                    for other in joined[node] ?? [] where !done.contains(other) && photographed(other) != nil {
                        let length = distance[next]! + segments[other].meters
                        if length < distance[other] ?? .infinity {
                            distance[other] = length
                            previous[other] = next
                            open.insert(other)
                        }
                    }
                }
            }
        }
        return result
    }
}
