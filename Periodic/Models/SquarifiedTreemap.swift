import CoreGraphics
import Foundation

struct SquarifiedTreemapRect: Equatable, Sendable {
    let index: Int
    let rect: CGRect
}

enum SquarifiedTreemap {
    private struct Item {
        let area: CGFloat
        let index: Int
    }

    static func layout(values: [Decimal], in bounds: CGRect) -> [SquarifiedTreemapRect] {
        let numericValues = values.map { max(0, NSDecimalNumber(decimal: $0).doubleValue) }
        let total = numericValues.reduce(0, +)
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return [] }
        var items = numericValues.enumerated().compactMap { index, value -> Item? in
            guard value > 0 else { return nil }
            return Item(
                area: CGFloat(value / total) * bounds.width * bounds.height,
                index: index
            )
        }
        items.sort {
            if $0.area != $1.area { return $0.area > $1.area }
            return $0.index < $1.index
        }

        var output: [SquarifiedTreemapRect] = []
        output.reserveCapacity(items.count)
        var remaining = bounds
        var row: [Item] = []

        func worst(_ row: [Item], side: CGFloat) -> CGFloat {
            guard side > 0,
                  let maximum = row.map(\.area).max(),
                  let minimum = row.map(\.area).min(),
                  minimum > 0 else {
                return .greatestFiniteMagnitude
            }
            let sum = row.reduce(CGFloat.zero) { $0 + $1.area }
            return max(
                side * side * maximum / (sum * sum),
                sum * sum / (side * side * minimum)
            )
        }

        func layoutRow(_ values: [Item]) {
            let sum = values.reduce(CGFloat.zero) { $0 + $1.area }
            if remaining.width >= remaining.height {
                guard remaining.height > 0 else { return }
                let columnWidth = sum / remaining.height
                var y = remaining.minY
                for item in values {
                    let height = item.area / columnWidth
                    output.append(SquarifiedTreemapRect(
                        index: item.index,
                        rect: CGRect(x: remaining.minX, y: y, width: columnWidth, height: height)
                    ))
                    y += height
                }
                remaining = CGRect(
                    x: remaining.minX + columnWidth,
                    y: remaining.minY,
                    width: max(0, remaining.width - columnWidth),
                    height: remaining.height
                )
            } else {
                guard remaining.width > 0 else { return }
                let rowHeight = sum / remaining.width
                var x = remaining.minX
                for item in values {
                    let width = item.area / rowHeight
                    output.append(SquarifiedTreemapRect(
                        index: item.index,
                        rect: CGRect(x: x, y: remaining.minY, width: width, height: rowHeight)
                    ))
                    x += width
                }
                remaining = CGRect(
                    x: remaining.minX,
                    y: remaining.minY + rowHeight,
                    width: remaining.width,
                    height: max(0, remaining.height - rowHeight)
                )
            }
        }

        for item in items {
            let side = min(remaining.width, remaining.height)
            if row.isEmpty || worst(row + [item], side: side) <= worst(row, side: side) {
                row.append(item)
            } else {
                layoutRow(row)
                row = [item]
            }
        }
        if !row.isEmpty { layoutRow(row) }
        return output
    }
}
