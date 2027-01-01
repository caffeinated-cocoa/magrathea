import AVFoundation
import CoreLocation
import Photos
import MagratheaKit
#if os(macOS)
import AppKit
#endif

@MainActor
final class PhotoLibrary: NSObject, PhotoSourceLibrary {
    private var observer: ChangeObserver?
    private static let thumbnails: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
#if os(macOS)
        cache.totalCostLimit = 160 * 1024 * 1024
#else
        cache.totalCostLimit = 60 * 1024 * 1024
#endif
        return cache
    }()

#if os(iOS)
    static func forgetThumbnails() { thumbnails.removeAllObjects() }
#endif

    var status: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func requestAccess() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func observeChanges(_ changed: @escaping @MainActor () -> Void) {
        guard observer == nil else { return }
        let observer = ChangeObserver(changed: changed)
        self.observer = observer
        PHPhotoLibrary.shared().register(observer)
    }

    deinit {
        if let observer {
            PHPhotoLibrary.shared().unregisterChangeObserver(observer)
        }
    }

    func scan(progress: @escaping @MainActor (Int, Int, ArraySlice<Photo>) -> Void) async throws -> ([Photo], [Photo.ID: Float]) {
#if DEBUG && os(iOS)
        if let count = SyntheticLibrary.count {
            let made = await Task.detached { SyntheticLibrary.scan() }.value
            progress(count, count, made.0[...])
            return made
        }
#endif
        let task = Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.includeHiddenAssets = false
            // Exclude assets originating in shared albums.
            options.includeAssetSourceTypes = .typeUserLibrary
            let assets = PHAsset.fetchAssets(with: options)
            let total = assets.count
            var result: [Photo] = []
            var scores: [Photo.ID: Float] = [:]
            var sent = 0
            result.reserveCapacity(total)
            for index in 0..<total {
                try Task.checkCancellation()
                // Keep the value we need, without holding Photos' temporary objects for the whole scan.
                let record: (Photo, Float)? = autoreleasepool {
                    let asset = assets.object(at: index)
                    guard !asset.isHidden, !asset.mediaSubtypes.contains(.photoScreenshot),
                          !asset.mediaSubtypes.contains(.videoScreenRecording), let date = asset.creationDate,
                          let coordinate = asset.location?.coordinate, CLLocationCoordinate2DIsValid(coordinate) else { return nil }
                    let kind: Photo.Kind?
                    switch asset.mediaType {
                    case .image:
                        kind = asset.mediaSubtypes.contains(.photoLive) ? .live : .image
                    case .video:
                        kind = .video
                    default:
                        kind = nil
                    }
                    guard let kind else { return nil }
                    return (Photo(id: asset.localIdentifier, date: date, latitude: coordinate.latitude,
                                  longitude: coordinate.longitude, kind: kind), quality(of: asset))
                }
                if let (photo, score) = record {
                    result.append(photo)
                    scores[photo.id] = score
                }
                if (index + 1).isMultiple(of: 5000) {
                    let completed = index + 1
                    await progress(completed, total, result[sent...])
                    sent = result.count
                }
            }
            try Task.checkCancellation()
            await progress(total, total, result[sent...])
            appLog.notice("Photo scores: \(Set(scores.values).count) distinct values, highest \(scores.values.max() ?? 0)")
            return (result, scores)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// With `preview`, a soft version comes first if Photos has one at hand.
    static func image(for id: String, pixels: Int, network: Bool,
                      preview: (@MainActor (PlatformImage) -> Void)? = nil) async -> PlatformImage? {
        await requestImage(for: id, pixels: pixels, network: network, preview: preview)
    }

    static func cachedImage(for id: String, pixels: Int) -> PlatformImage? {
        thumbnails.object(forKey: "\(id):\(pixels)" as NSString)
    }

    static func viewerImage(for id: String, preview: @escaping @MainActor (PlatformImage) -> Void,
                            progress: @escaping @MainActor (Double) -> Void) async -> PlatformImage? {
        await requestImage(for: id, pixels: 3200, network: true, preview: preview, progress: progress)
    }

#if os(macOS)
    static func fullImage(for id: String) async -> PlatformImage? {
        guard let asset = await asset(for: id) else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return await PhotoRequest<PlatformImage>().value { finish in
            PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize,
                                                   contentMode: .default, options: options) { image, _ in finish(image) }
        }
    }

    /// The photo's file as it looks now, for sharing.
    static func imageData(for id: String) async -> Data? {
        guard let asset = await asset(for: id) else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        return await PhotoRequest<Data>().value { finish in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in finish(data) }
        }
    }

    static func exportVideo(for id: String, to url: URL) async throws {
        guard let asset = await asset(for: id) else { throw CocoaError(.fileReadNoSuchFile) }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        let session = await PhotoRequest<AVAssetExportSession>().value { finish in
            PHImageManager.default().requestExportSession(forVideo: asset, options: options,
                                                          exportPreset: AVAssetExportPresetHighestQuality) { session, _ in finish(session) }
        }
        guard let session else { throw CocoaError(.fileReadUnknown) }
        try await session.export(to: url, as: .mov)
    }

    static func livePhoto(for id: String) async -> PHLivePhoto? {
        guard let asset = await asset(for: id) else { return nil }
        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return await PhotoRequest<PHLivePhoto>().value { finish in
            PHImageManager.default().requestLivePhoto(for: asset, targetSize: CGSize(width: 3200, height: 3200),
                                                       contentMode: .aspectFit, options: options) { photo, info in
                if info?[PHImageErrorKey] != nil || info?[PHImageCancelledKey] as? Bool == true {
                    finish(nil)
                } else if info?[PHImageResultIsDegradedKey] as? Bool != true {
                    finish(photo)
                }
            }
        }
    }
#endif

    static func playerItem(for id: String, progress: @escaping @MainActor (Double) -> Void) async -> AVPlayerItem? {
        guard let asset = await asset(for: id) else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        options.progressHandler = { fraction, _, _, _ in Task { @MainActor in progress(fraction) } }
        return await PhotoRequest<AVPlayerItem>().value { finish in
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in finish(item) }
        }
    }

    private static func asset(for id: String) async -> PHAsset? {
        guard !Task.isCancelled else { return nil }
#if DEBUG && os(iOS)
        if SyntheticLibrary.count != nil { return SyntheticLibrary.asset(for: id) }
#endif
        let asset = await Task.detached(priority: .userInitiated) {
            PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
        }.value
        return Task.isCancelled ? nil : asset
    }

    private static func requestImage(for id: String, pixels: Int, network: Bool,
                                     preview: (@MainActor (PlatformImage) -> Void)? = nil,
                                     progress: (@MainActor (Double) -> Void)? = nil) async -> PlatformImage? {
        guard pixels > 0, !Task.isCancelled else { return nil }
        if let cached = cachedImage(for: id, pixels: pixels) { return cached }
        guard let asset = await asset(for: id) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = preview == nil ? .highQualityFormat : .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = network
        if let progress {
            options.progressHandler = { fraction, _, _, _ in Task { @MainActor in progress(fraction) } }
        }
        let image = await PhotoRequest<PlatformImage>().value { finish in
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: pixels, height: pixels),
                contentMode: .aspectFit, options: options
            ) { image, info in
                if info?[PHImageErrorKey] != nil || (info?[PHImageCancelledKey] as? Bool) == true {
                    finish(nil)
                } else if (info?[PHImageResultIsDegradedKey] as? Bool) == true {
                    if let preview, let image { Task { @MainActor in preview(image) } }
                } else {
                    finish(image)
                }
            }
        }
        guard !Task.isCancelled, let image else { return nil }
        let key = "\(id):\(pixels)" as NSString
#if os(iOS)
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(image.size.width * image.size.height * image.scale * image.scale) * 4
#else
        let cost = image.representations.compactMap { $0 as? NSBitmapImageRep }
            .reduce(0) { $0 + $1.bytesPerRow * $1.pixelsHigh }
#endif
        thumbnails.setObject(image, forKey: key, cost: max(cost, Int(image.size.width * image.size.height) * 4))
        return image
    }
}

/// How good Photos thinks a photo is. Reads private scores where this version of macOS has them, and never writes.
private func quality(of asset: PHAsset) -> Float {
    func score(_ key: String) -> Float {
        guard asset.responds(to: Selector((key))), let value = asset.value(forKey: key) as? NSNumber,
              value.floatValue.isFinite else { return 0 }
        return max(-1, min(1, value.floatValue))
    }
    return score("curationScore") + 0.6 * score("overallAestheticScore") + (asset.isFavorite ? 0.6 : 0)
}

extension PhotoLibrary {
    /// Which of these are pictures of people, as far as Photos can tell. Private and read-only, like the scores.
    nonisolated static func people(among photos: [Photo.ID]) -> Set<Photo.ID> {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited, !photos.isEmpty else { return [] }
        var found = Set<Photo.ID>()
        PHAsset.fetchAssets(withLocalIdentifiers: photos, options: nil).enumerateObjects { asset, _, _ in
            func number(_ key: String) -> Double {
                asset.responds(to: Selector((key))) ? (asset.value(forKey: key) as? NSNumber)?.doubleValue ?? 0 : 0
            }
            // Someone small in front of a bridge is fine.
            let faces = (number("faceAreaMaxX") - number("faceAreaMinX")) * (number("faceAreaMaxY") - number("faceAreaMinY"))
            if number("hasPeopleSceneMidOrGreaterConfidence") > 0 || faces > 0.02 { found.insert(asset.localIdentifier) }
        }
        return found
    }
}

private final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver {
    let changed: @MainActor () -> Void

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in changed() }
    }
}

private final class PhotoRequest<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?
    private var requestID: PHImageRequestID?
    private var finished = false

    @MainActor
    func value(start: (@escaping (Value?) -> Void) -> PHImageRequestID) async -> Value? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request(continuation, start: start)
            }
        } onCancel: {
            cancel()
        }
    }

    private func request(_ continuation: CheckedContinuation<Value?, Never>,
                         start: (@escaping (Value?) -> Void) -> PHImageRequestID) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()

        let id = start { [self] in finish($0) }
        lock.lock()
        if finished {
            lock.unlock()
            PHImageManager.default().cancelImageRequest(id)
        } else {
            requestID = id
            lock.unlock()
        }
    }

    func cancel() {
        lock.lock()
        let id = requestID
        lock.unlock()
        finish(nil)
        if let id { PHImageManager.default().cancelImageRequest(id) }
    }

    private func finish(_ value: Value?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
