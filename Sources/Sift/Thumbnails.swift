import AppKit
import QuickLookThumbnailing
import SiftCore

/// File icons, cached by type (or by path for folders/packages, which can have custom icons).
@MainActor
enum IconProvider {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for item: FileItem) -> NSImage {
        let byPath = item.isDirectory || item.isPackage || item.isAlias || item.isSymlink || item.contentType == nil
        let key = (byPath ? "p:" + item.path : "t:" + item.contentType!.identifier) as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let icon = byPath ? NSWorkspace.shared.icon(forFile: item.path)
                          : NSWorkspace.shared.icon(for: item.contentType!)
        cache.setObject(icon, forKey: key)
        return icon
    }
}

/// Quick Look thumbnails (images, video frames, PDFs, documents…), cached in memory.
@MainActor
final class ThumbnailProvider {
    static let shared = ThumbnailProvider()
    private let cache = NSCache<NSString, NSImage>()
    /// Keys that produced no thumbnail, so we don't ask again.
    private var misses = Set<NSString>()

    private init() {
        cache.countLimit = 3000
    }

    static func bucket(for pointSize: CGFloat) -> CGFloat {
        for b: CGFloat in [48, 96, 160, 256, 384] where pointSize <= b { return b }
        return 512
    }

    private func key(_ item: FileItem, _ bucket: CGFloat) -> NSString {
        "\(item.path)|\(Int(bucket))|\(item.modified?.timeIntervalSince1970 ?? 0)" as NSString
    }

    func cached(for item: FileItem, pointSize: CGFloat) -> NSImage? {
        cache.object(forKey: key(item, Self.bucket(for: pointSize)))
    }

    /// Calls `completion` on the main thread only if a real thumbnail was produced.
    @discardableResult
    func load(for item: FileItem, pointSize: CGFloat, scale: CGFloat,
              completion: @escaping (NSImage) -> Void) -> QLThumbnailGenerator.Request? {
        guard !item.isDirectory, !item.isPackage else { return nil }
        let bucket = Self.bucket(for: pointSize)
        let keyString = key(item, bucket) as String
        let k = keyString as NSString
        if let hit = cache.object(forKey: k) {
            completion(hit)
            return nil
        }
        if misses.contains(k) { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: bucket, height: bucket),
                                                   scale: scale, representationTypes: .thumbnail)
        // Photos and videos edge to edge; documents get Finder's page frame so text files don't look blank.
        request.iconMode = !(item.kind == .image || item.kind == .video)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            let image = rep?.nsImage
            DispatchQueue.main.async {
                let k = keyString as NSString
                guard let image else {
                    self.misses.insert(k)
                    return
                }
                self.cache.setObject(image, forKey: k)
                completion(image)
            }
        }
        return request
    }

    func cancel(_ request: QLThumbnailGenerator.Request?) {
        if let request { QLThumbnailGenerator.shared.cancel(request) }
    }
}
