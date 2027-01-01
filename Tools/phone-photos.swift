// Makes a made-up photo library for trying the iPhone app in a simulator: JPEGs with places and dates, from walks
// around San Francisco and trips to a few bundled cities, and a video. The pictures are crops of the Mac's desktop pictures.
//
//     swift Tools/phone-photos.swift .build/phone/photos
//     xcrun simctl addmedia SIMULATOR .build/phone/photos/*
//
// Only ever add these to a simulator.
import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

let folder = URL(filePath: CommandLine.arguments.dropFirst().first ?? ".build/phone/photos", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
var random = Random(state: 2007)

let desktop = URL(filePath: "/System/Library/Desktop Pictures")
let pictures: [CGImage] = ([".wallpapers/Sonoma Horizon/Sonoma Horizon.heic"] + ["Big Sur Road", "Catalina Shoreline", "Big Sur Aerial", "Catalina Evening",
    "Catalina Sunset", "Big Sur Mountains", "Catalina Silhouette", "Iridescence", "Big Sur Waters Edge"].map { ".thumbnails/\($0).heic" }).compactMap { name in
    guard let source = CGImageSourceCreateWithURL(desktop.appending(path: name) as CFURL, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                           kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary)
}
precondition(!pictures.isEmpty, "No desktop pictures to crop")

var count = 0
func photo(_ latitude: Double, _ longitude: Double, _ date: Date, zone: String) {
    let source = pictures.randomElement(using: &random)!
    let tall = Double.random(in: 0..<1, using: &random) < 0.35
    let size = tall ? CGSize(width: 900, height: 1200) : CGSize(width: 1200, height: 900)
    let share = Double.random(in: 0.45...0.95, using: &random)
    var width = Double(source.width) * share, height = width * size.height / size.width
    if height > Double(source.height) * share { height = Double(source.height) * share; width = height * size.width / size.height }
    let crop = CGRect(x: .random(in: 0...(Double(source.width) - width), using: &random),
                      y: .random(in: 0...(Double(source.height) - height), using: &random), width: width, height: height)
    let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(source.cropping(to: crop)!, in: CGRect(origin: .zero, size: size))
    // A wash of color, so neighbors don't look alike.
    context.setBlendMode(.softLight)
    context.setFillColor(NSColor(hue: .random(in: 0...1, using: &random), saturation: 0.85, brightness: 0.9, alpha: 0.6).cgColor)
    context.fill(CGRect(origin: .zero, size: size))

    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: zone)!
    format.dateFormat = "yyyy:MM:dd HH:mm:ss"
    let local = format.string(from: date)
    format.dateFormat = "xxx"
    let offset = format.string(from: date)
    let properties: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: 0.72,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: local, kCGImagePropertyExifDateTimeDigitized: local,
                                         kCGImagePropertyExifOffsetTimeOriginal: offset, kCGImagePropertyExifOffsetTimeDigitized: offset],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFDateTime: local, kCGImagePropertyTIFFMake: "Example", kCGImagePropertyTIFFModel: "Synthetic"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: abs(latitude), kCGImagePropertyGPSLatitudeRef: latitude < 0 ? "S" : "N",
                                        kCGImagePropertyGPSLongitude: abs(longitude), kCGImagePropertyGPSLongitudeRef: longitude < 0 ? "W" : "E"]
    ]
    count += 1
    let url = folder.appending(path: String(format: "example-%04d.jpg", count))
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
    precondition(CGImageDestinationFinalize(destination))
}

func day(_ text: String, hour: Int, zone: String) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    let parts = text.split(separator: "-").map { Int($0)! }
    return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: hour))!
}

/// A few seconds of one picture drifting by, as a video with a place and date.
func video(_ latitude: Double, _ longitude: Double, _ date: Date) {
    let writer = try! AVAssetWriter(outputURL: folder.appending(path: "example-video.mov"), fileType: .mov)
    func metadata(_ key: AVMetadataKey, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = key as NSString
        item.value = value as NSString
        return item
    }
    let format = ISO8601DateFormatter()
    writer.metadata = [metadata(.quickTimeMetadataKeyLocationISO6709, String(format: "%+08.4f%+09.4f/", latitude, longitude)),
                       metadata(.quickTimeMetadataKeyCreationDate, format.string(from: date))]
    let width = 1280, height = 720
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
    writer.add(input)
    precondition(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let source = pictures[0], tall = Double(width) * Double(source.height) / Double(source.width)
    for frame in 0..<120 {
        while !input.isReadyForMoreMediaData { usleep(1_000) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.draw(source, in: CGRect(x: 0, y: -Double(frame) * max(0, tall - Double(height)) / 120, width: Double(width), height: tall))
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        precondition(adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    precondition(writer.status == .completed)
}

typealias Point = (Double, Double)

/// A walk along a line of corners, with a photo every so often.
func walk(_ route: [Point], on date: String, hour: Int = 11, every spacing: Double = 110, zone: String) {
    var time = day(date, hour: hour, zone: zone)
    var carried = 0.0
    for (from, to) in zip(route, route.dropFirst()) {
        let dy = (to.0 - from.0) * 111_195, dx = (to.1 - from.1) * 111_195 * cos(from.0 * .pi / 180)
        let length = hypot(dx, dy)
        var along = carried
        while along < length {
            let t = along / length, jitter = 0.000_05
            photo(from.0 + (to.0 - from.0) * t + .random(in: -jitter...jitter, using: &random),
                  from.1 + (to.1 - from.1) * t + .random(in: -jitter...jitter, using: &random), time, zone: zone)
            let step = spacing * .random(in: 0.7...1.4, using: &random)
            along += step
            time += step / 1.2 + .random(in: 0...60, using: &random)
        }
        carried = along - length
    }
}

let pacific = "America/Los_Angeles"
// The same few made-up walks, again and again.
let hayes: [Point] = [(37.77615, -122.4194), (37.77680, -122.4246), (37.77615, -122.4296), (37.77545, -122.4340)]
let fell: [Point] = [(37.77545, -122.4340), (37.77380, -122.4330), (37.77465, -122.4260), (37.77615, -122.4194)]
let alamo: [Point] = [(37.77615, -122.4296), (37.77625, -122.4329), (37.77700, -122.4346), (37.77575, -122.4355), (37.77545, -122.4340)]
for (i, date) in ["2025-02-08", "2025-05-17", "2025-09-20", "2026-01-18", "2026-02-14", "2026-03-07", "2026-04-11", "2026-05-02", "2026-06-13",
                  "2026-07-25", "2026-08-30", "2026-10-03", "2026-11-14", "2026-12-05", "2026-12-26"].enumerated() {
    walk(i % 3 == 0 ? hayes : i % 3 == 1 ? fell : alamo, on: date, every: 130, zone: pacific)
}
// And once a month for years, or the days away would look like where you live.
for year in 2019...2025 {
    for month in 1...12 {
        walk([(37.77615, -122.4194), (37.77655, -122.4226)], on: String(format: "%d-%02d-21", year, month), every: 75, zone: pacific)
    }
}
// Outings.
let outings: [(String, [Point])] = [
    ("2026-09-12", [(37.76500, -122.42190), (37.75850, -122.42135), (37.75220, -122.42070)]),                   // Valencia
    ("2026-03-21", [(37.76135, -122.42160), (37.76160, -122.42590), (37.75960, -122.42700), (37.75790, -122.42770)]), // 18th and Dolores Park
    ("2026-07-04", [(37.79540, -122.39370), (37.79950, -122.39780), (37.80460, -122.40370), (37.80850, -122.41300), (37.80800, -122.41600)]), // Embarcadero
    ("2025-11-08", [(37.78790, -122.40750), (37.79080, -122.40560), (37.79750, -122.40690), (37.79980, -122.40990), (37.80560, -122.41870)]), // Chinatown, North Beach
    ("2026-05-30", [(37.77160, -122.45460), (37.77180, -122.46100), (37.77080, -122.46960), (37.76980, -122.48250), (37.76960, -122.49700), (37.76940, -122.51040)]), // Golden Gate Park
    ("2024-10-05", [(37.76250, -122.43510), (37.76720, -122.42900), (37.76950, -122.42950), (37.77210, -122.43120)]), // Castro to Duboce
    ("2023-08-19", [(37.80010, -122.43400), (37.80080, -122.44230), (37.80380, -122.44770), (37.80470, -122.46600), (37.80980, -122.47620)]), // Marina and Crissy Field
    ("2022-04-02", [(37.75250, -122.43400), (37.75140, -122.44270), (37.75440, -122.44710)]),                   // Twin Peaks
    ("2021-06-19", [(37.78590, -122.40130), (37.78260, -122.39230), (37.77860, -122.38930)]),                   // South Beach
    ("2026-10-24", [(37.78060, -122.41470), (37.78750, -122.40750), (37.79450, -122.39500)])                    // Market
]
for (date, route) in outings { walk(route, on: date, every: 120, zone: pacific) }

// Trips. Each is a few days of walking somewhere far away.
let trips: [(zone: String, dates: [String], routes: [[Point]])] = [
    ("America/New_York", ["2024-05-10", "2024-05-11", "2024-05-12"], [
        [(40.7580, -73.9855), (40.7648, -73.9810), (40.7712, -73.9742), (40.7794, -73.9632)],
        [(40.7308, -73.9973), (40.7359, -73.9911), (40.7411, -73.9897), (40.7484, -73.9857)],
        [(40.7061, -74.0087), (40.7127, -74.0134), (40.7193, -74.0022)]]),
    ("America/Chicago", ["2023-09-15", "2023-09-16"], [
        [(41.8827, -87.6226), (41.8888, -87.6245), (41.8955, -87.6244), (41.9001, -87.6237)],
        [(41.8827, -87.6279), (41.8757, -87.6244), (41.8676, -87.6170)]]),
    ("America/Mexico_City", ["2025-11-01", "2025-11-02", "2025-11-03"], [
        [(19.4326, -99.1332), (19.4340, -99.1412), (19.4352, -99.1470), (19.4270, -99.1677)],
        [(19.4200, -99.1620), (19.4125, -99.1700), (19.4140, -99.1760)],
        [(19.3500, -99.1620), (19.3550, -99.1590), (19.3467, -99.1617)]]),
    ("Europe/Paris", ["2022-06-18", "2022-06-19", "2022-06-20"], [
        [(48.8530, 2.3499), (48.8566, 2.3414), (48.8606, 2.3376), (48.8635, 2.3275), (48.8656, 2.3212)],
        [(48.8867, 2.3431), (48.8840, 2.3380), (48.8835, 2.3320)],
        [(48.8584, 2.2945), (48.8556, 2.2986), (48.8530, 2.3020)]]),
    ("Europe/London", ["2019-07-13", "2019-07-14"], [
        [(51.5007, -0.1246), (51.5055, -0.1291), (51.5080, -0.1281), (51.5117, -0.1232)],
        [(51.5076, -0.0994), (51.5055, -0.0865), (51.5081, -0.0759)]]),
    ("America/Los_Angeles", ["2026-08-07", "2026-08-08"], [
        [(47.6097, -122.3422), (47.6075, -122.3380), (47.6038, -122.3330), (47.6015, -122.3345)],
        [(47.6205, -122.3493), (47.6150, -122.3450), (47.6097, -122.3422)]])
]
for trip in trips {
    for (i, date) in trip.dates.enumerated() {
        walk(trip.routes[i % trip.routes.count], on: date, every: 115, zone: trip.zone)
        walk(trip.routes[(i + 1) % trip.routes.count], on: date, hour: 16, every: 190, zone: trip.zone)
    }
}
// Two days in Los Angeles, and a quick stop in Portland, where there's next to nothing.
walk([(34.0407, -118.2468), (34.0505, -118.2500), (34.0577, -118.2440)], on: "2025-03-14", every: 115, zone: pacific)
walk([(33.9850, -118.4695), (33.9925, -118.4785), (34.0094, -118.4973)], on: "2025-03-15", every: 130, zone: pacific)
walk([(45.5190, -122.6790), (45.5230, -122.6765), (45.5265, -122.6830)], on: "2024-07-20", every: 55, zone: pacific)
// One video, on a day of its own.
video(37.75960, -122.42700, day("2026-12-20", hour: 15, zone: pacific))
// A few from the road, between cities.
for (i, point) in [(37.3, -121.9), (36.6, -121.9), (34.05, -118.25), (21.2793, -157.8294)].enumerated() {
    photo(point.0, point.1, day("2025-0\(i + 3)-12", hour: 13, zone: pacific), zone: pacific)
}
print("\(count) photos and a video in \(folder.path(percentEncoded: false))")
