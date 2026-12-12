import Foundation
import AppKit
import ImageIO

/// Shared by a view task and its blocking transfer worker.
final class PreviewCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    func check() throws {
        lock.lock(); let value = stopped; lock.unlock()
        if value { throw CancellationError() }
    }
}

/// Cache decoded preview content, rather than decoding during every body evaluation.
final class PreviewContent: @unchecked Sendable {
    let image: NSImage?
    let text: String?
    init(data: Data, extension ext: String, fullResolution: Bool = false) {
        if ["png", "jpg", "jpeg", "gif", "tiff", "tif", "bmp", "heic", "webp"].contains(ext) {
            if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) {
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
                let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
                let pixels = width * height
                let frames = CGImageSourceGetCount(source)
                if pixels > 0 && ((ext == "gif" && pixels * Double(frames) <= 32_000_000) || (fullResolution && ext != "gif" && pixels <= 16_000_000)) {
                    image = NSImage(data: data)
                } else if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: fullResolution ? 4096 : 2400,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary) {
                    let bitmap = NSBitmapImageRep(cgImage: thumbnail)
                    let preview = NSImage(size: bitmap.size)
                    preview.addRepresentation(bitmap)
                    image = preview
                } else { image = nil }
            } else { image = nil }
            text = nil
        } else {
            image = nil
            text = data.contains(0) ? nil : String(data: data, encoding: .utf8)
        }
    }
}
