import Foundation

/// Which photos are nearly the same shot, which one stands for a set, and what order to show them in.
/// Nothing is ever left out.
public enum Moments {
    /// Seconds from one frame to the next, and at most from the first, and meters from the first.
    private static let gap = 10.0, longest = 60.0, reach = 25.0

    /// Frames of what's nearly the same shot, in the order taken. Videos are only ever with videos.
    public static func bursts(_ photos: [Photo]) -> [[Photo]] {
        var bursts: [[Photo]] = []
        /// The burst still going for stills and the one for videos.
        var open: [Bool: Int] = [:]
        for photo in photos.sorted(by: { ($0.date, $0.id) < ($1.date, $1.id) }) {
            let video = photo.kind == .video
            if let i = open[video], let first = bursts[i].first, let last = bursts[i].last,
               photo.date.timeIntervalSince(last.date) <= gap, photo.date.timeIntervalSince(first.date) <= longest,
               distance(first, photo) <= reach {
                bursts[i].append(photo)
            } else {
                open[video] = bursts.count
                bursts.append([photo])
            }
        }
        return bursts
    }

    private static func distance(_ a: Photo, _ b: Photo) -> Double {
        let dy = a.latitude - b.latitude, dx = remainder(a.longitude - b.longitude, 360) * cos(a.latitude * .pi / 180)
        return (dx * dx + dy * dy).squareRoot() * 111_195
    }

    private struct Shot {
        let best: Photo
        let score: Float
        let others: [Photo]
        /// Photos' own scores, favorites included. Then what you kept shooting, then a still, then the latest.
        var rank: (Float, Int, Int, Date, String) { (score, others.count, best.kind == .video ? 0 : 1, best.date, best.id) }
    }

    private static func shots(_ photos: [Photo], _ scores: [Photo.ID: Float]) -> [Shot] {
        bursts(photos).map { burst in
            let best = burst.max { (scores[$0.id] ?? 0, $0.date, $0.id) < (scores[$1.id] ?? 0, $1.date, $1.id) }!
            return Shot(best: best, score: scores[best.id] ?? 0, others: burst.filter { $0.id != best.id })
        }
    }

    /// The one to stand for them all.
    public static func cover(_ photos: [Photo], scores: [Photo.ID: Float]) -> Photo? {
        shots(photos, scores).max { $0.rank < $1.rank }?.best
    }

    /// The latest day first. A day starts with its best shot, then one of everything else, latest first,
    /// and the rest of each burst comes after that.
    public static func ordered(_ photos: [Photo], scores: [Photo.ID: Float], calendar: Calendar) -> [Photo] {
        let days = Dictionary(grouping: shots(photos, scores)) { calendar.startOfDay(for: $0.best.date) }
        return days.sorted { $0.key > $1.key }.flatMap { day -> [Photo] in
            let best = day.value.max { $0.rank < $1.rank }!.best
            let shots = day.value.map(\.best).filter { $0.id != best.id }
            let others = day.value.flatMap(\.others)
            func latest(_ photos: [Photo]) -> [Photo] { photos.sorted { ($0.date, $0.id) > ($1.date, $1.id) } }
            return [best] + latest(shots) + latest(others)
        }
    }
}
