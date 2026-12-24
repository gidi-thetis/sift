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
///
/// Grid cells ask for thumbnails as they appear and cancel when they're reused for another file.
/// Cells asking for the same thumbnail share one Quick Look request, which is only cancelled once
/// nobody is waiting for it. A cancelled request is not a failure, and a real failure is retried once,
/// so a file scrolled past before its thumbnail was ready still gets one when it comes back into view.
@MainActor
final class ThumbnailProvider {
    static let shared = ThumbnailProvider()

    /// Identifies one waiting caller, for `cancel`.
    struct Ticket {
        fileprivate let key: NSString
        fileprivate let id: Int
    }

    /// What to ask Quick Look for (kept so a failed request can be repeated).
    private struct Spec {
        let url: URL
        let size: CGFloat
        let scale: CGFloat
        let iconMode: Bool
    }

    private struct Pending {
        let attempt: Int
        let request: QLThumbnailGenerator.Request
        let spec: Spec
        var waiters: [Int: (NSImage) -> Void]
    }

    private let cache = NSCache<NSString, NSImage>()
    private var pending: [NSString: Pending] = [:]
    /// Failed attempts per key (cancellations don't count); after `maxAttempts` the icon stays.
    private var failures: [NSString: Int] = [:]
    private let maxAttempts = 2
    private var nextID = 0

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
              completion: @escaping (NSImage) -> Void) -> Ticket? {
        guard !item.isDirectory, !item.isPackage else { return nil }
        let bucket = Self.bucket(for: pointSize)
        let k = key(item, bucket)
        if let hit = cache.object(forKey: k) {
            completion(hit)
            return nil
        }
        if failures[k, default: 0] >= maxAttempts { return nil }
        nextID += 1
        let ticket = Ticket(key: k, id: nextID)
        if pending[k] != nil {
            pending[k]?.waiters[ticket.id] = completion
            return ticket
        }
        // Photos and videos edge to edge; documents get Finder's page frame so text files don't look blank.
        let spec = Spec(url: item.url, size: bucket, scale: scale, iconMode: !(item.kind == .image || item.kind == .video))
        start(spec, key: k, waiters: [ticket.id: completion])
        return ticket
    }

    private func start(_ spec: Spec, key k: NSString, waiters: [Int: (NSImage) -> Void]) {
        nextID += 1
        let attempt = nextID
        let request = QLThumbnailGenerator.Request(fileAt: spec.url, size: CGSize(width: spec.size, height: spec.size),
                                                   scale: spec.scale, representationTypes: .thumbnail)
        request.iconMode = spec.iconMode
        pending[k] = Pending(attempt: attempt, request: request, spec: spec, waiters: waiters)
        let keyString = k as String
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, error in
            let image = rep?.nsImage
            let cancelled = (error as? QLThumbnailError)?.code == .requestCancelled
            DispatchQueue.main.async {
                self.finished(key: keyString as NSString, attempt: attempt, image: image, cancelled: cancelled)
            }
        }
    }

    private func finished(key k: NSString, attempt: Int, image: NSImage?, cancelled: Bool) {
        // After a cancel, a newer attempt for the same key may be the pending one: leave it alone.
        var current: Pending?
        if let p = pending[k], p.attempt == attempt {
            current = p
            pending[k] = nil
        }
        if let image {
            cache.setObject(image, forKey: k)
            failures[k] = nil
            for completion in current?.waiters.values.map({ $0 }) ?? [] { completion(image) }
        } else if !cancelled {
            failures[k, default: 0] += 1
            // Quick Look can fail under load: ask once more for cells still showing this file.
            if let current, !current.waiters.isEmpty, failures[k, default: 0] < maxAttempts {
                start(current.spec, key: k, waiters: current.waiters)
            }
        }
    }

    /// The caller no longer needs the thumbnail (its cell shows another file now).
    func cancel(_ ticket: Ticket?) {
        guard let ticket, var p = pending[ticket.key] else { return }
        p.waiters[ticket.id] = nil
        if p.waiters.isEmpty {
            pending[ticket.key] = nil
            QLThumbnailGenerator.shared.cancel(p.request)
        } else {
            pending[ticket.key] = p
        }
    }
}
