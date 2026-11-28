import AppKit
import SwiftUI

struct ServiceIconView: View {
    @Environment(\.appleIconCache) private var iconCache

    let iconResourceName: String?
    let iconURLString: String?
    let fallbackSeed: String
    let size: CGFloat

    @State private var remoteImage: NSImage?
    @State private var isLoadingRemoteImage = false

    var body: some View {
        Group {
            if let iconResourceName {
                if let image = bundledImage(named: iconResourceName) {
                    rendered(image)
                } else {
                    unavailableIcon
                }
            } else if iconURLString != nil {
                if let remoteImage {
                    rendered(remoteImage)
                } else if isLoadingRemoteImage {
                    ProgressView().controlSize(.small)
                } else {
                    unavailableIcon
                }
            } else {
                placeholderIcon
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: size * 0.22))
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .accessibilityHidden(true)
        .task(id: iconURLString) {
            remoteImage = nil
            isLoadingRemoteImage = false
            guard iconResourceName == nil,
                  let iconURLString,
                  let iconCache else { return }
            isLoadingRemoteImage = true
            defer { isLoadingRemoteImage = false }
            let image = await StoredServiceIconImageCache.shared.image(
                for: iconURLString,
                using: iconCache
            )
            guard !Task.isCancelled else { return }
            remoteImage = image
        }
    }

    private func rendered(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFill()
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

    @MainActor
    private func bundledImage(named resourceName: String) -> NSImage? {
        BundledServiceIconCache.shared.image(named: resourceName)
    }
}

@MainActor
final class IconDataTaskRegistry {
    struct Entry {
        let token: Int
        let task: Task<Data?, Never>
    }

    private var entries: [String: Entry] = [:]
    private var nextToken = 0

    func entry(
        for reference: String,
        load: @escaping @Sendable () async -> Data?
    ) -> Entry {
        if let entry = entries[reference] {
            return entry
        }
        nextToken &+= 1
        let entry = Entry(token: nextToken, task: Task { await load() })
        entries[reference] = entry
        return entry
    }

    func finish(_ entry: Entry, for reference: String) {
        guard entries[reference]?.token == entry.token else { return }
        entries.removeValue(forKey: reference)
    }
}

@MainActor
private final class StoredServiceIconImageCache {
    static let shared = StoredServiceIconImageCache()

    private let images: NSCache<NSString, NSImage>
    private let dataTasks = IconDataTaskRegistry()

    private init() {
        images = NSCache<NSString, NSImage>()
        images.countLimit = 256
    }

    func image(for reference: String, using iconCache: AppleIconCache) async -> NSImage? {
        let key = reference as NSString
        if let image = images.object(forKey: key) {
            return image
        }

        let entry = dataTasks.entry(for: reference) {
            try? await iconCache.data(for: reference)
        }
        guard let data = await entry.task.value else {
            dataTasks.finish(entry, for: reference)
            return nil
        }
        dataTasks.finish(entry, for: reference)
        if let image = images.object(forKey: key) {
            return image
        }
        guard let image = NSImage(data: data) else { return nil }
        images.setObject(image, forKey: key)
        return image
    }
}

@MainActor
private final class BundledServiceIconCache {
    static let shared = BundledServiceIconCache()

    private let images: NSCache<NSString, NSImage>

    private init() {
        images = NSCache<NSString, NSImage>()
        images.countLimit = 96
    }

    func image(named resourceName: String) -> NSImage? {
        let cacheKey = resourceName as NSString
        if let image = images.object(forKey: cacheKey) {
            return image
        }

        let resource = resourceName as NSString
        let basename = resource.deletingPathExtension
        let fileExtension = resource.pathExtension
        let url = Bundle.main.url(
            forResource: basename,
            withExtension: fileExtension,
            subdirectory: "BuiltinTemplateIcons"
        ) ?? Bundle.main.url(forResource: basename, withExtension: fileExtension)
        guard let url, let image = NSImage(contentsOf: url) else { return nil }
        images.setObject(image, forKey: cacheKey)
        return image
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
