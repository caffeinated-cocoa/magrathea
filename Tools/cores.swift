// Finds the key parts of each city: the smallest area with most of its restaurants, shops, sights and parks, weighted
// like the percentages. A city you haven't visited opens on this, and others lean toward it. Writes Tools/cores.json, which `cities.py index` adds to
// App/Cities.json. Only looks at packs that have changed. Run with `zsh Tools/cores.sh`, and delete cores.json first
// after changing this.
import Foundation
import MagratheaKit

struct Core: Codable { let box: [Double]; let size: Int }

let packs = URL(filePath: "App/Cities"), output = URL(filePath: "Tools/cores.json")
var cores = (try? JSONDecoder().decode([String: Core].self, from: Data(contentsOf: output))) ?? [:]
let files = try FileManager.default.contentsOfDirectory(at: packs, includingPropertiesForKeys: [.fileSizeKey]).filter { $0.pathExtension == "streets" }
let names = Set(files.map { $0.deletingPathExtension().lastPathComponent })
cores = cores.filter { names.contains($0.key) }
let stale = files.filter { file in
    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    return cores[file.deletingPathExtension().lastPathComponent]?.size != size
}

/// Each city's lively center, as latitude and longitude.
struct Entry: Decodable { let id: String; let center: [Double] }
let centers = Dictionary(uniqueKeysWithValues: try JSONDecoder().decode([Entry].self, from: Data(contentsOf: URL(filePath: "App/Cities.json"))).map { ($0.id, $0.center) })

typealias Cell = SIMD2<Int>

func core(of url: URL, center: [Double]?) throws -> [Double]? {
    let segments = try StreetPack.segments(from: Data(contentsOf: url, options: .mappedIfSafe)).filter { !$0.outside }
    guard let first = segments.first?.points.first else { return nil }
    let km = 0.5, tall = 111.2, wide = tall * max(0.2, cos(first[1] * .pi / 180))
    /// In cells from where the first street starts.
    func place(_ longitude: Double, _ latitude: Double) -> (x: Double, y: Double) {
        (remainder(longitude - first[0], 360) * wide / km, (latitude - first[1]) * tall / km)
    }
    // Some maps don't count places. Streets alone would follow the suburbs, so there, ones far from the center count less.
    let middle = segments.contains { $0.places != nil } ? nil : center.map { place($0[1], $0[0]) }
    var weights: [Cell: Double] = [:]
    for segment in segments {
        let middleOf = segment.points[segment.points.count / 2], point = place(middleOf[0], middleOf[1])
        let weight = segment.weight * (middle.map { exp(-hypot(point.x - $0.x, point.y - $0.y) * km / 8) } ?? 1)
        weights[Cell(Int(point.x.rounded(.down)), Int(point.y.rounded(.down))), default: 0] += weight
    }
    // A key part doesn't reach across to another town, like Cabo San Lucas to San José del Cabo.
    if let center {
        let middle = place(center[1], center[0])
        for cell in otherTowns(weights, around: Cell(Int(middle.x.rounded(.down)), Int(middle.y.rounded(.down)))) { weights[cell] = nil }
    }
    let total = weights.values.reduce(0, +)
    let busy = busiest(weights)
    /// The box around the busiest cells that add up to this share, without the outer few percent on each side.
    func box(_ share: Double, trim: Double = 0.03) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        var sum = 0.0, cells: [Cell] = []
        for cell in busy { cells.append(cell); sum += weights[cell]!; if sum >= share * total { break } }
        func range(_ axis: KeyPath<Cell, Int>) -> ClosedRange<Int> {
            var passed = 0.0, low: Int?, high = 0
            for cell in cells.sorted(by: { $0[keyPath: axis] < $1[keyPath: axis] }) {
                passed += weights[cell]!
                if low == nil, passed >= sum * trim { low = cell[keyPath: axis] }
                high = cell[keyPath: axis]
                if passed >= sum * (1 - trim) { break }
            }
            return min(low ?? high, high)...high
        }
        return (range(\.x), range(\.y))
    }
    var share = 0.7, found = box(share)
    // Down to 15 km if it shrinks to that. But late on, a step that lands under 10 km has dropped whole parts of town,
    // like all of Rome but its middle, or Scottsdale but Old Town. Then trim the outskirts bit by bit instead.
    while max(found.x.count, found.y.count) > Int(15 / km), share > 0.2 {
        let next = box(share - 0.05)
        if share < 0.55, max(next.x.count, next.y.count) < Int(10 / km) {
            for trim in [0.06, 0.09, 0.12, 0.15] where max(found.x.count, found.y.count) > Int(15 / km) { found = box(share, trim: trim) }
            break
        }
        share -= 0.05
        found = next
    }
    // And the center itself, which may be out on a point, like Old San Juan.
    if let middle {
        let x = Int(middle.x.rounded(.down)), y = Int(middle.y.rounded(.down))
        found = (min(found.x.lowerBound, x - 2)...max(found.x.upperBound, x + 2), min(found.y.lowerBound, y - 2)...max(found.y.upperBound, y + 2))
    }
    func round(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
    return [round(first[0] + Double(found.x.lowerBound) * km / wide), round(first[1] + Double(found.y.lowerBound) * km / tall),
            round(first[0] + Double(found.x.upperBound + 1) * km / wide), round(first[1] + Double(found.y.upperBound + 1) * km / tall)]
}

let lock = NSLock()
nonisolated(unsafe) var fresh: [String: Core] = [:]
DispatchQueue.concurrentPerform(iterations: stale.count) { i in
    autoreleasepool {
        let size = (try? stale[i].resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard let box = try? core(of: stale[i], center: centers[stale[i].deletingPathExtension().lastPathComponent]) else { return print("Couldn't read", stale[i].lastPathComponent) }
        lock.withLock { fresh[stale[i].deletingPathExtension().lastPathComponent] = Core(box: box, size: size) }
    }
}
cores.merge(fresh) { $1 }
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
try encoder.encode(cores).write(to: output)
print("\(cores.count) cores, \(fresh.count) new")
