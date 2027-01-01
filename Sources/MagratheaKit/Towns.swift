import Foundation

/// The squares with something in them, busiest first, counting the eight around each. A busy block on its own isn't a
/// part of town.
public func busiest(_ weights: [SIMD2<Int>: Double]) -> [SIMD2<Int>] {
    weights.keys.map { cell in
        (cell, (-1...1).reduce(0.0) { sum, x in sum + (-1...1).reduce(0.0) { $0 + (weights[cell &+ SIMD2(x, $1)] ?? 0) } })
    }.sorted { ($0.1, $0.0.x, $0.0.y) > ($1.1, $1.0.x, $1.0.y) }.map(\.0)
}

/// The squares that belong to some other town than the one around `middle`. Squares are half a kilometer across. Towns
/// are the busiest ones, with most of the places, that are within 5 km of each other, which lets a town cross a river,
/// a harbor or a big park. Everywhere else goes with whichever town is nearest.
public func otherTowns(_ weights: [SIMD2<Int>: Double], around middle: SIMD2<Int>) -> [SIMD2<Int>] {
    let gap = 10, busy = busiest(weights), total = weights.values.reduce(0, +)
    var sum = 0.0, lively = Set<SIMD2<Int>>()
    for cell in busy where sum < 0.8 * total { lively.insert(cell); sum += weights[cell]! }
    var town: [SIMD2<Int>: Int] = [:], sizes: [Double] = [], queue: [SIMD2<Int>] = []
    for first in busy where lively.contains(first) && town[first] == nil {
        let id = sizes.count
        sizes.append(0)
        town[first] = id
        var next = [first]
        while let cell = next.popLast() {
            sizes[id] += weights[cell]!
            queue.append(cell)
            for x in -gap...gap {
                for y in -gap...gap {
                    let other = cell &+ SIMD2(x, y)
                    if lively.contains(other), town[other] == nil { town[other] = id; next.append(other) }
                }
            }
        }
    }
    guard sizes.count > 1 else { return [] }
    func far(_ cell: SIMD2<Int>) -> Double { hypot(Double(cell.x - middle.x), Double(cell.y - middle.y)) }
    // The biggest within 3 km of the center, or else the nearest.
    let around = Set(town.filter { far($0.key) <= 6 }.values)
    let home = around.max { sizes[$0] < sizes[$1] } ?? town.min { (far($0.key), $0.value) < (far($1.key), $1.value) }!.value
    // Spread out from all the towns at once, so the quiet squares join the nearest.
    var i = 0
    while i < queue.count {
        let cell = queue[i]
        i += 1
        for step in [SIMD2(1, 0), SIMD2(-1, 0), SIMD2(0, 1), SIMD2(0, -1)] {
            let other = cell &+ step
            if weights[other] != nil, town[other] == nil { town[other] = town[cell]; queue.append(other) }
        }
    }
    return weights.keys.filter { town[$0].map { $0 != home } ?? false }
}
