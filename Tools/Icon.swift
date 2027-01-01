// Run `swift Tools/Icon.swift` to rebuild the macOS catalog from the restored artwork.
// `swift Tools/Icon.swift App/OriginalMagrathea.png` uses the original 128px artwork.
// `swift Tools/Icon.swift --phone` writes only the iPhone's icon and welcome artwork.
import AppKit
import CoreImage

let arguments = CommandLine.arguments.dropFirst().filter { $0 != "--phone" }
let phone = CommandLine.arguments.contains("--phone")
let destination = arguments.count > 1 ? arguments[1] : phone ? "Phone/Assets.xcassets" : "App/Assets.xcassets/AppIcon.appiconset"
let directory = URL(filePath: destination, directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
let source = arguments.first ?? "Tools/Magrathea-Retina.png"
guard let input = CIImage(contentsOf: URL(filePath: source)) else {
    fatalError("Cannot load \(source)")
}
precondition(input.extent.width == input.extent.height)
let ci = CIContext(options: [.useSoftwareRenderer: true])

// The old Finder artwork includes a black contact shadow baked into the PNG.
// Preserve the globe’s soft antialiased edge and the red trail above it.
let original: CIImage = {
    let n = Int(input.extent.width)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    var rgba = [UInt8](repeating: 0, count: n * n * 4)
    ci.render(input, toBitmap: &rgba, rowBytes: n * 4, bounds: input.extent, format: .RGBA8, colorSpace: colorSpace)
    for i in stride(from: (n * 4 / 5) * n * 4, to: rgba.count, by: 4) {
        let alpha = Int(rgba[i + 3])
        guard alpha > 0 else { continue }
        let peak = Int(max(rgba[i], rgba[i + 1], rgba[i + 2])) * 255 / alpha
        // Shadow pixels are neutral black; the darkest ocean is still deep blue.
        if peak < 24 {
            let weight = max(0, peak - 3)
            for c in 0..<4 { rgba[i + c] = UInt8(Int(rgba[i + c]) * weight / 21) }
        }
    }
    return CIImage(bitmapData: Data(rgba), bytesPerRow: n * 4, size: input.extent.size,
                   format: .RGBA8, colorSpace: colorSpace)
}()

// Keep the sky in the tile, independent of the original transparent artwork.
func hash(_ x: Int, _ y: Int) -> Double {
    var n = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263)
    n = (n ^ (n >> 13)) &* 1274126177
    return Double(n ^ (n >> 16)) / Double(UInt32.max)
}

func dust(_ x: Double, _ y: Double) -> Double {
    let ix = Int(floor(x)), iy = Int(floor(y))
    let u = x - Double(ix), v = y - Double(iy)
    let a = u * u * (3 - 2 * u), b = v * v * (3 - 2 * v)
    return (hash(ix, iy) * (1 - a) + hash(ix + 1, iy) * a) * (1 - b)
         + (hash(ix, iy + 1) * (1 - a) + hash(ix + 1, iy + 1) * a) * b
}

let sky: CGImage = {
    var pixels = [UInt8]()
    pixels.reserveCapacity(1024 * 1024 * 4)
    for row in 0..<1024 {
        for col in 0..<1024 {
            let x = Double(col) / 1024, y = Double(row) / 1024
            var cloud = 0.0, scale = 6.0, amount = 0.52
            for _ in 0..<6 {
                cloud += dust(x * scale, y * scale) * amount
                scale *= 2.1
                amount *= 0.53
            }
            let diagonal = y - 0.77 + x * 0.63 + (cloud - 0.5) * 0.33
            let nebula = exp(-diagonal * diagonal * 30) * (0.2 + cloud * cloud * 2)
            let violet = exp(-7 * ((x - 0.80) * (x - 0.80) + (y - 0.30) * (y - 0.30)))
            let blue = exp(-6 * ((x - 0.25) * (x - 0.25) + (y - 0.72) * (y - 0.72)))
            pixels.append(UInt8(min(255, 6 + 27 * violet + nebula * (14 + 44 * violet))))
            pixels.append(UInt8(min(255, 12 + 40 * blue + 8 * violet + nebula * (18 + 22 * blue))))
            pixels.append(UInt8(min(255, 37 + 58 * blue + 48 * violet + nebula * 66)))
            pixels.append(255)
        }
    }
    return CGImage(width: 1024, height: 1024, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4096,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                   shouldInterpolate: true, intent: .defaultIntent)!
}()

func space(in context: CGContext, pixels: Int) {
    context.draw(sky, in: .init(x: 0, y: 0, width: 1024, height: 1024))
    if pixels < 48 { return }
    for i in 0..<(pixels < 128 ? 115 : 1300) {
        let x = 92 + 840 * hash(i, 13), y = 92 + 840 * hash(i, 17)
        let light = pow(hash(i, 37), 5)
        let r = (0.6 + 1.9 * light) * (pixels < 128 ? 2.1 : 1)
        context.setFillColor(CGColor(srgbRed: 0.82, green: 0.90, blue: 1, alpha: 0.36 + light * 0.62))
        context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    for (x, y, radius) in [(222.0, 772.0, 17.0), (365, 866, 10), (148, 388, 10),
                           (804, 249, 14), (877, 407, 8), (677, 851, 8), (261, 227, 7)] {
        let r = pixels < 128 ? radius * 1.3 : radius
        context.saveGState()
        context.setShadow(offset: .zero, blur: r * 1.4, color: NSColor.cyan.cgColor)
        NSColor.white.setFill()
        let star = NSBezierPath()
        star.move(to: .init(x: x, y: y + r))
        for (dx, dy) in [(0.15, 0.17), (0.76, 0), (0.15, -0.17), (0, -1),
                         (-0.15, -0.17), (-0.76, 0), (-0.15, 0.17)] {
            star.line(to: .init(x: x + dx * r, y: y + dy * r))
        }
        star.close()
        star.fill()
        context.restoreGState()
    }
}

func icon(_ size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let tile = NSBezierPath(roundedRect: NSRect(x: 92, y: 92, width: 840, height: 840), xRadius: 192, yRadius: 192)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: NSColor.black.withAlphaComponent(0.27).cgColor)
    tile.fill()
    ctx.restoreGState()
    tile.addClip()
    space(in: ctx, pixels: size)
    tile.lineWidth = 10
    NSColor.white.withAlphaComponent(0.23).setStroke()
    tile.stroke()

    // The globe, print, dashed trail and pushpin are a single preserved source image.
    let side: CGFloat = size < 64 ? 802 : 734
    let factor = CGFloat(size) * side / 1024 / original.extent.width
    var art = original.applyingFilter("CILanczosScaleTransform",
                                      parameters: [kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1])
    if factor > 1.2 {
        art = art.applyingFilter("CIUnsharpMask", parameters: [
            kCIInputRadiusKey: factor * 0.75, kCIInputIntensityKey: 0.36
        ])
    }
    let image = ci.createCGImage(art, from: CGRect(x: 0, y: 0, width: original.extent.width * factor, height: original.extent.height * factor))!
    ctx.interpolationQuality = .high
    ctx.setShadow(offset: .zero, blur: 23, color: NSColor.systemCyan.withAlphaComponent(0.36).cgColor)
    ctx.draw(image, in: CGRect(x: 512 - side / 2, y: 520 - side / 2, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// iPhone rounds the corners itself, so the sky runs right to the edges.
func phoneIcon() -> Data {
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    // The part of the sky inside the Mac's tile.
    context.saveGState()
    context.scaleBy(x: 1024 / 840, y: 1024 / 840)
    context.translateBy(x: -92, y: -92)
    space(in: context, pixels: 1024)
    context.restoreGState()
    let side: CGFloat = 870, factor = side / original.extent.width
    let art = original.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1])
    let image = ci.createCGImage(art, from: CGRect(x: 0, y: 0, width: side, height: side))!
    context.interpolationQuality = .high
    context.setShadow(offset: .zero, blur: 28, color: NSColor.systemCyan.withAlphaComponent(0.36).cgColor)
    context.draw(image, in: CGRect(x: 512 - side / 2, y: 522 - side / 2, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

func write(_ json: [String: Any], to folder: URL) throws {
    try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appending(path: "Contents.json"))
}

if phone {
    let info: [String: Any] = ["version": 1, "author": "xcode"]
    let appIcon = directory.appending(path: "AppIcon.appiconset"), artwork = directory.appending(path: "Artwork.imageset")
    for folder in [appIcon, artwork] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    try write(["info": info], to: directory)
    try phoneIcon().write(to: appIcon.appending(path: "Phone.png"))
    try write(["images": [["filename": "Phone.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]], "info": info], to: appIcon)
    // The welcome panel shows it at 128 points, like the Mac's.
    try icon(384).write(to: artwork.appending(path: "Artwork.png"))
    try write(["images": [["filename": "Artwork.png", "idiom": "universal", "scale": "3x"]], "info": info], to: artwork)
    exit(0)
}

var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "Map-\(size)@\(scale)x.png"
        try icon(size * scale).write(to: directory.appending(path: name))
        images.append(["size": "\(size)x\(size)", "idiom": "mac", "scale": "\(scale)x", "filename": name])
    }
}
let catalog: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys])
    .write(to: directory.appending(path: "Contents.json"))
