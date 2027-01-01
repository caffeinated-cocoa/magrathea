import Foundation
import Testing
import MagratheaKit

/// Written by `encode` in Tools/cities.py.
private let sample = "4d41473163e60a2a4d5538dc999b9993ca6c985ac412905892c1c400868c8c6bd98c9898f79f7b5972a0ed97f205fe17ec17d67694ff68bac87582918161fed409b100"

private func bytes(_ hex: String) -> Data {
    Data(stride(from: 0, to: hex.count, by: 2).map { i in
        let start = hex.index(hex.startIndex, offsetBy: i)
        return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    })
}

@Test func readsPacksFromTheGenerator() throws {
    let segments = try StreetPack.segments(from: bytes(sample))
    #expect(segments.map(\.name) == ["Rue Émile", "Path"])
    #expect(segments.allSatisfy { $0.district == "1er" })
    #expect(segments.map(\.meters) == [81.3, 5])
    #expect(segments[0].b == segments[1].a && segments[0].a != segments[1].b)
    #expect(segments[0].points == [[-122.5, 37.7], [-122.499, 37.7005]])
    #expect(segments[1].points == [[2.35, 48.85], [2.3501, 48.85], [2.3501, -48.8]])
}

@Test func stillReadsPlainJSON() throws {
    let segments = try StreetPack.segments(from: bytes(sample))
    #expect(try StreetPack.segments(from: JSONEncoder().encode(segments)).map(\.points) == segments.map(\.points))
}

@Test func compactSectionsMatchTheOriginalDecoder() throws {
    let data = bytes(sample)
    let original = try StreetPack.segments(from: data)
    var packed = try StreetPack.compactSegments(from: data)
    #expect(packed.count == original.count)
    for (expected, actual) in zip(original, packed) {
        #expect(actual.a == expected.a && actual.b == expected.b)
        #expect(actual.name == expected.name && actual.district == expected.district)
        #expect(actual.meters == expected.meters && actual.weight == expected.weight)
        #expect(actual.outside == expected.outside && actual.places == expected.places)
        #expect(Array(actual.points) == expected.points)
    }
    packed.removePoints()
    #expect(packed.pointCount == 0 && packed.allSatisfy { $0.points.isEmpty })
    #expect(packed.map(\.name) == original.map(\.name))
    let json = try StreetPack.compactSegments(from: JSONEncoder().encode(original))
    #expect(json.map { Array($0.points) } == original.map(\.points))
}

@Test func rejectsDamagedPacks() throws {
    let data = bytes(sample)
    for length in [0, 4, 5, data.count / 2] {
        #expect(throws: (any Error).self) { try StreetPack.segments(from: data.prefix(length)) }
    }
    // Valid compression around counts that promise more than there is.
    let body = try (Data([1, 1, 65, 255, 255, 255, 255, 127]) as NSData).compressed(using: .zlib) as Data
    #expect(throws: (any Error).self) { try StreetPack.segments(from: Data("MAG1".utf8) + body) }
}

@Test func rejectsOverflowingDeltas() throws {
    // Each delta fits on its own. Their running total doesn't.
    let large = [UInt8](repeating: 254, count: 7) + [127]
    for header: [UInt8] in [[0, 130, 1], [1, 0, 1, 0, 0, 0, 0, 1, 130, 2]] {
        let deltas = Array(repeating: large, count: 520).flatMap { $0 }
        let body = try (Data(header + deltas) as NSData).compressed(using: .zlib) as Data
        #expect(throws: StreetPack.Failure.malformed) { try StreetPack.segments(from: Data("MAG1".utf8) + body) }
    }
}

@Test func tellsNeighboringTownsFromTheCity() throws {
    let segments = try StreetPack.segments(from: bytes("4d41473163e5f14f4e4dcc53702c4bcd2b4d650b4bcdcb4c4ee5d50e4ecc2b4954f0cd07f2125902124b3218b5991998c09081999189a5857d015b2d1313d3ff8fff0a1a366d5338cfff829d8101421e67640000"))
    #expect(segments.map(\.district) == ["Venice", "Santa Monica", ""])
    #expect(segments.map(\.outside) == [false, true, true])
    // Walks can cross the city limits.
    #expect(segments[0].b == segments[1].a && segments[1].b == segments[2].a)
    #expect(segments[1].outlined.outside)
}

@Test func countsPlacesNearby() throws {
    let segments = try StreetPack.segments(from: bytes("4d41473163e6f04dcc494d3ebc398fcd3935afa4289f25283f318589010c19195bd817b03131dddfb53665c1fbcbc2e7f95fb0333080c809cc0c00"))
    #expect(segments.map(\.places) == [400, 0])
    #expect(segments[0].outlined.places == 400)
    // Older packs don't say, so every street counts the same.
    #expect(try StreetPack.segments(from: bytes(sample)).allSatisfy { $0.places == nil && $0.weight == $0.meters })
}

@Test func aPackThatUnpacksTooBigIsTurnedDown() throws {
    let body = try (Data(count: 4_000_000) as NSData).compressed(using: .zlib) as Data
    let pack = Data("MAG1".utf8) + body
    #expect(pack.count < 100_000)
    #expect(try StreetPack.unpacks(pack, within: 4_000_000))
    #expect(try !StreetPack.unpacks(pack, within: 3_999_999))
    #expect(throws: (any Error).self) { try StreetPack.unpacks(Data("MAG1 not a map".utf8), within: 1000) }
}
