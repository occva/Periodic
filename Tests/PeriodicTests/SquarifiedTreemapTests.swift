import Foundation
import CoreGraphics
import Testing
@testable import Periodic

struct SquarifiedTreemapTests {
    @Test func layoutUsesBalancedNonOverlappingRectangles() {
        let bounds = CGRect(x: 0, y: 0, width: 1_000, height: 420)
        let values = [100, 90, 80, 70, 60, 50, 40, 30, 20, 10].map { Decimal($0) }
        let layouts = SquarifiedTreemap.layout(values: values, in: bounds)

        #expect(layouts.count == values.count)
        #expect(Set(layouts.map(\.index)).count == values.count)
        #expect(layouts.allSatisfy { bounds.contains($0.rect) })
        #expect(layouts.allSatisfy { $0.rect.width > 0 && $0.rect.height > 0 })
        for left in layouts.indices {
            for right in layouts.indices where left < right {
                let intersection = layouts[left].rect.intersection(layouts[right].rect)
                #expect(intersection.isNull || intersection.width == 0 || intersection.height == 0)
            }
        }
        let worstRatio = layouts.map {
            max($0.rect.width / $0.rect.height, $0.rect.height / $0.rect.width)
        }.max() ?? .infinity
        #expect(worstRatio < 8)
    }

    @Test func layoutPreservesInputIndicesAfterAmountSort() {
        let layouts = SquarifiedTreemap.layout(
            values: [1, 100, 10],
            in: CGRect(x: 0, y: 0, width: 600, height: 300)
        )
        let areas = Dictionary(uniqueKeysWithValues: layouts.map {
            ($0.index, $0.rect.width * $0.rect.height)
        })

        #expect(areas[1, default: 0] > areas[2, default: 0])
        #expect(areas[2, default: 0] > areas[0, default: 0])
    }
}
