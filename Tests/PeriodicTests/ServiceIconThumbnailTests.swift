import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Periodic

@MainActor
struct ServiceIconThumbnailTests {
    @Test func rectangularImageFillsSquareAfterApplyingOrientation() throws {
        let data = try jpeg(orientation: .right)
        let thumbnail = try #require(ServiceIconThumbnail.decode(data, pixelSize: 48))
        #expect(thumbnail.width == 48)
        #expect(thumbnail.height == 96)
    }

    @Test func smallerSourceIsNotEnlargedAndCorruptDataFails() throws {
        let data = try jpeg()
        let thumbnail = try #require(ServiceIconThumbnail.decode(data, pixelSize: 512))
        #expect(thumbnail.width == 256)
        #expect(thumbnail.height == 128)
        #expect(ServiceIconThumbnail.decode(Data([0, 1, 2]), pixelSize: 32) == nil)
    }

    @Test func overlappingSizesShareOneReadButCacheDistinctThumbnails() async throws {
        let cache = ServiceIconThumbnailCache(byteLimit: 1_024 * 1_024, countLimit: 8)
        let data = try jpeg()
        let (reads, reader) = AsyncStream.makeStream(of: CheckedContinuation<Data?, Never>.self)
        let first = Task {
            await cache.image(for: "icon", pixelSize: 32) {
                await withCheckedContinuation { reader.yield($0) }
            }
        }
        var iterator = reads.makeAsyncIterator()
        let read = try #require(await iterator.next())
        // Resume on the next main-actor turn, after the second request has joined the read.
        Task { @MainActor in read.resume(returning: data) }
        let large = await cache.image(for: "icon", pixelSize: 64) { nil }
        let small = await first.value
        #expect(large?.height == 64)
        #expect(small?.height == 32)
        let reused = await cache.image(for: "icon", pixelSize: 32) { nil }
        #expect(reused === small)
    }

    @Test func cancellingLastConsumerStopsTheReadAndAllowsRetry() async throws {
        let cache = ServiceIconThumbnailCache(byteLimit: 1_024 * 1_024, countLimit: 8)
        let (started, start) = AsyncStream<Void>.makeStream()
        let (blocked, release) = AsyncStream<Void>.makeStream()
        let (stopped, stop) = AsyncStream<Bool>.makeStream()
        defer { release.finish() }
        let consumer = Task {
            await cache.image(for: "icon", pixelSize: 32) {
                start.finish()
                for await _ in blocked {}
                stop.yield(Task.isCancelled)
                stop.finish()
                return nil
            }
        }
        for await _ in started {}
        consumer.cancel()
        let cancelled = await consumer.value
        #expect(cancelled == nil)
        var iterator = stopped.makeAsyncIterator()
        let readWasCancelled = await iterator.next()
        #expect(readWasCancelled == true)
        let data = try jpeg()
        let retry = await cache.image(for: "icon", pixelSize: 32) { data }
        #expect(retry?.height == 32)
    }

    @Test(arguments: [32, 64])
    func cancellationPreservesAnotherVisibleConsumer(pixelSize: Int) async throws {
        let cache = ServiceIconThumbnailCache(byteLimit: 1_024 * 1_024, countLimit: 8)
        let data = try jpeg()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (blocked, release) = AsyncStream<Void>.makeStream()
        let first = Task {
            await cache.image(for: "icon", pixelSize: 32) {
                start.finish()
                for await _ in blocked {}
                return Task.isCancelled ? nil : data
            }
        }
        for await _ in started {}
        // The second consumer registers before the next main-actor turn.
        let cancellation = Task { @MainActor in
            first.cancel()
            let result = await first.value
            release.finish()
            return result
        }
        let visible = await cache.image(for: "icon", pixelSize: pixelSize) { nil }
        let cancelled = await cancellation.value
        #expect(cancelled == nil)
        #expect(visible?.height == pixelSize)
    }

    @Test func shrinkingKeepsRecentlyUsedIconsAndRestoringAllowsMoreBytes() async throws {
        let data = try jpeg()
        let image = try #require(ServiceIconThumbnail.decode(data, pixelSize: 32))
        let cost = image.bytesPerRow * image.height
        let cache = ServiceIconThumbnailCache(byteLimit: cost * 8, countLimit: 8)
        let first = await cache.image(for: "first", pixelSize: 32) { data }
        _ = await cache.image(for: "second", pixelSize: 32) { data }
        _ = await cache.image(for: "first", pixelSize: 32) { nil }
        cache.shrink()
        let evicted = await cache.image(for: "second", pixelSize: 32) { nil }
        #expect(evicted == nil)
        cache.restoreLimit()
        let second = await cache.image(for: "second", pixelSize: 32) { data }
        let retained = await cache.image(for: "first", pixelSize: 32) { nil }
        #expect(retained != nil && retained === first)
        let restored = await cache.image(for: "second", pixelSize: 32) { nil }
        #expect(restored != nil && restored === second)
    }

    @Test(arguments: [true, false])
    func evictionDuringReadCannotRepopulateCache(shrink: Bool) async throws {
        let cache = ServiceIconThumbnailCache(byteLimit: 1_024 * 1_024, countLimit: 8)
        let data = try jpeg()
        let original = await cache.image(for: "icon", pixelSize: 32) {
            if shrink {
                await cache.shrink()
                await cache.restoreLimit()
            } else {
                await cache.removeAll()
            }
            return data
        }
        let cached = await cache.image(for: "icon", pixelSize: 32) { nil }
        #expect(original?.height == 32)
        #expect(cached == nil)
    }

    private func jpeg(orientation: CGImagePropertyOrientation = .up) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ))
        let options = [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
