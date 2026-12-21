import Foundation
import ImageIO
import SwiftUI

struct ServiceIconView: View {
    @Environment(\.appleIconCache) private var iconCache
    @Environment(\.displayScale) private var displayScale

    let iconResourceName: String?
    let iconURLString: String?
    let fallbackSeed: String
    let size: CGFloat

    @State private var result: (request: Request, image: CGImage?)?

    var body: some View {
        let request = iconRequest
        Group {
            if let request {
                if let result, result.request == request {
                    if let image = result.image {
                        Image(decorative: image, scale: displayScale)
                            .resizable()
                            .scaledToFill()
                    } else {
                        unavailableIcon
                    }
                } else if request.store != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Color.clear
                }
            } else if iconURLString != nil {
                unavailableIcon
            } else {
                placeholderIcon
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: size * 0.22))
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .accessibilityHidden(true)
        .task(id: request) {
            guard let request else {
                result = nil
                return
            }
            let image = await request.image()
            guard !Task.isCancelled else { return }
            result = (request, image)
        }
    }

    private var iconRequest: Request? {
        let pixelSize = max(1, Int((size * displayScale).rounded(.up)))
        if let iconResourceName {
            return Request(reference: iconResourceName, store: nil, pixelSize: pixelSize)
        }
        guard let iconURLString, let iconCache else { return nil }
        return Request(reference: iconURLString, store: iconCache, pixelSize: pixelSize)
    }

    private var placeholderIcon: some View {
        Image(systemName: PlaceholderSymbolResolver.symbol(for: fallbackSeed))
            .resizable()
            .scaledToFit()
            .padding(size * 0.22)
            .foregroundStyle(.secondary)
    }

    private var unavailableIcon: some View {
        Rectangle()
            .fill(.clear)
            .overlay {
                Text("?")
                    .font(.system(size: size * 0.46, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
    }

    private struct Request: Equatable, Sendable {
        let reference: String
        let store: AppleIconCache?
        let pixelSize: Int

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.reference == rhs.reference && lhs.store === rhs.store && lhs.pixelSize == rhs.pixelSize
        }

        @MainActor
        func image() async -> CGImage? {
            if let store {
                return await ServiceIconImageCaches.stored.image(
                    for: "\(ObjectIdentifier(store)):\(reference)", pixelSize: pixelSize
                ) {
                    try? await store.data(for: reference)
                }
            }
            return await ServiceIconImageCaches.bundled.image(for: reference, pixelSize: pixelSize) {
                let resource = reference as NSString
                let basename = resource.deletingPathExtension
                let fileExtension = resource.pathExtension
                let url = Bundle.main.url(
                    forResource: basename,
                    withExtension: fileExtension,
                    subdirectory: "BuiltinTemplateIcons"
                ) ?? Bundle.main.url(forResource: basename, withExtension: fileExtension)
                guard let url else { return nil }
                return try? Data(contentsOf: url, options: .mappedIfSafe)
            }
        }
    }
}

@MainActor
final class IconDataTaskRegistry {
    struct Entry {
        let token: Int
        let task: Task<Data?, Never>
        fileprivate var consumers = 1
    }

    private var entries: [String: Entry] = [:]
    private var nextToken = 0

    func entry(
        for reference: String,
        load: @escaping @Sendable () async -> Data?
    ) -> Entry {
        if var entry = entries[reference] {
            entry.consumers += 1
            entries[reference] = entry
            return entry
        }
        nextToken &+= 1
        let entry = Entry(token: nextToken, task: Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil }
            return await load()
        })
        entries[reference] = entry
        return entry
    }

    func finish(_ entry: Entry, for reference: String) {
        guard var current = entries[reference], current.token == entry.token else { return }
        current.consumers -= 1
        if current.consumers == 0 {
            entries[reference] = nil
            current.task.cancel()
        } else {
            entries[reference] = current
        }
    }
}

@MainActor
enum ServiceIconImageCaches {
    fileprivate static let bundled = ServiceIconThumbnailCache(byteLimit: 4 * 1_024 * 1_024, countLimit: 96)
    fileprivate static let stored = ServiceIconThumbnailCache(byteLimit: 8 * 1_024 * 1_024, countLimit: 256)

    static func shrinkAll() {
        bundled.shrink()
        stored.shrink()
    }

    static func restoreLimits() {
        bundled.restoreLimit()
        stored.restoreLimit()
    }

    static func removeAll() {
        bundled.removeAll()
        stored.removeAll()
    }
}

@MainActor
final class ServiceIconThumbnailCache {
    private struct Key: Hashable {
        let reference: String
        let pixelSize: Int
    }

    private struct Thumbnail {
        let image: CGImage
        var lastUse: Int

        var cost: Int { image.bytesPerRow * image.height }
    }

    private struct PendingThumbnail {
        let read: IconDataTaskRegistry.Entry
        let task: Task<Void, Never>
        let generation: Int
        var consumers: [Int: CheckedContinuation<CGImage?, Never>] = [:]
    }

    private let fullByteLimit: Int
    private let countLimit: Int
    private var byteLimit: Int
    private var byteCount = 0
    private var useCounter = 0
    private var images: [Key: Thumbnail] = [:]
    private var tasks: [Key: PendingThumbnail] = [:]
    private var nextConsumer = 0
    private var generation = 0
    private let dataTasks = IconDataTaskRegistry()

    init(byteLimit: Int, countLimit: Int) {
        fullByteLimit = byteLimit
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    func image(
        for reference: String,
        pixelSize: Int,
        load: @escaping @Sendable () async -> Data?
    ) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = Key(reference: reference, pixelSize: pixelSize)
        if var cached = images[key] {
            useCounter &+= 1
            cached.lastUse = useCounter
            images[key] = cached
            return cached.image
        }
        if tasks[key] == nil {
            let read = dataTasks.entry(for: reference, load: load)
            let task = Task { @MainActor in
                let image = await Self.thumbnail(from: read.task, pixelSize: pixelSize)
                guard !Task.isCancelled else { return }
                finish(key, image: image)
            }
            tasks[key] = PendingThumbnail(read: read, task: task, generation: generation)
        }

        nextConsumer &+= 1
        let consumer = nextConsumer
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                tasks[key]?.consumers[consumer] = continuation
            }
        } onCancel: {
            Task { @MainActor in self.cancel(consumer, for: key) }
        }
    }

    @concurrent private static func thumbnail(
        from read: Task<Data?, Never>, pixelSize: Int
    ) async -> CGImage? {
        guard !Task.isCancelled, let data = await read.value, !Task.isCancelled else { return nil }
        return ServiceIconThumbnail.decode(data, pixelSize: pixelSize)
    }

    private func cancel(_ consumer: Int, for key: Key) {
        guard let waiter = tasks[key]?.consumers.removeValue(forKey: consumer) else { return }
        waiter.resume(returning: nil)
        guard tasks[key]?.consumers.isEmpty == true,
              let pending = tasks.removeValue(forKey: key) else { return }
        pending.task.cancel()
        dataTasks.finish(pending.read, for: key.reference)
    }

    private func finish(_ key: Key, image: CGImage?) {
        guard let pending = tasks.removeValue(forKey: key) else { return }
        dataTasks.finish(pending.read, for: key.reference)
        for waiter in pending.consumers.values { waiter.resume(returning: image) }
        // Visible menu items may still need an image after the foreground cache shrinks.
        guard pending.generation == generation, let image else { return }
        useCounter &+= 1
        let thumbnail = Thumbnail(image: image, lastUse: useCounter)
        if thumbnail.cost <= byteLimit {
            images[key] = thumbnail
            byteCount += thumbnail.cost
            trim()
        }
    }

    func shrink() {
        generation &+= 1
        byteLimit = fullByteLimit / 8
        trim()
    }

    func restoreLimit() {
        byteLimit = fullByteLimit
    }

    func removeAll() {
        generation &+= 1
        images.removeAll()
        byteCount = 0
    }

    private func trim() {
        while byteCount > byteLimit || images.count > countLimit {
            guard let oldest = images.min(by: { $0.value.lastUse < $1.value.lastUse }) else { break }
            images[oldest.key] = nil
            byteCount -= oldest.value.cost
        }
    }
}

enum ServiceIconThumbnail {
    static func decode(_ data: Data, pixelSize: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }

        // ImageIO limits the long edge. A square scaledToFill needs the short edge at display size.
        let shortEdge = min(width, height)
        let longEdge = max(width, height)
        let scale = min(1, Double(pixelSize) / Double(shortEdge))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int((Double(longEdge) * scale).rounded(.up))
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

enum PlaceholderSymbolResolver {
    private static let symbols = [
        "circle.grid.2x2.fill",
        "sparkles",
        "shippingbox.fill",
        "bolt.fill",
        "bookmark.fill",
        "leaf.fill",
        "star.fill",
        "square.stack.3d.up.fill",
        "hexagon.fill",
        "paperplane.fill"
    ]

    static func symbol(for seed: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return symbols[Int(hash % UInt64(symbols.count))]
    }
}
