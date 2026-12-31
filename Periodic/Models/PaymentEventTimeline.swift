import CoreGraphics
import Foundation

enum PaymentTimelineEventKind: Equatable, Sendable {
    case actual
    case projectedRenewal
}

struct PaymentTimelineEvent: Identifiable, Equatable, Sendable {
    let id: String
    let subscriptionID: UUID
    let subscriptionName: String
    let iconResourceName: String?
    let iconURLString: String?
    let date: LocalDate
    let money: Money
    let kind: PaymentTimelineEventKind
    let periodStart: LocalDate?
    let periodEnd: LocalDate?

    var compactPeriodText: String? {
        guard let periodStart,
              let periodEnd,
              periodStart <= periodEnd else {
            return nil
        }
        if periodStart.year == periodEnd.year {
            return String(
                format: "%02d.%02d-%02d.%02d",
                periodStart.month,
                periodStart.day,
                periodEnd.month,
                periodEnd.day
            )
        }
        return String(
            format: "%02d.%02d.%02d-%02d.%02d.%02d",
            periodStart.year % 100,
            periodStart.month,
            periodStart.day,
            periodEnd.year % 100,
            periodEnd.month,
            periodEnd.day
        )
    }
}

enum PaymentTimelineSide: Equatable, Sendable {
    case above
    case below
}

struct PaymentTimelinePlacement: Identifiable, Equatable, Sendable {
    var id: String { event.id }

    let event: PaymentTimelineEvent
    let level: Int
    let side: PaymentTimelineSide
}

struct PaymentTimelineTrackGeometry: Equatable, Sendable {
    static let preferredAxisGap: CGFloat = 42
    static let nonOverlappingItemLimit = 8
    static let nonOverlappingVerticalStep = PaymentEventTimelineLayout.iconWidth + 4
    static let denseVerticalStep = PaymentEventTimelineLayout.iconWidth - 8

    let containerHeight: CGFloat
    let axisY: CGFloat
    let axisGap: CGFloat

    init(containerHeight: CGFloat) {
        let height = max(containerHeight, 1)
        let axisY = height / 2
        let gap = min(
            Self.preferredAxisGap,
            max(0, axisY - PaymentEventTimelineLayout.iconWidth)
        )
        let availableHeight = max(
            0,
            axisY - gap - PaymentEventTimelineLayout.iconWidth
        )

        self.containerHeight = height
        self.axisY = axisY
        axisGap = gap
        self.availableHeight = availableHeight
    }

    private let availableHeight: CGFloat

    func iconOriginY(
        for placement: PaymentTimelinePlacement,
        maximumLevel: Int
    ) -> CGFloat {
        let step = verticalStep(maximumLevel: maximumLevel)
        let levelOffset = CGFloat(placement.level) * step
        switch placement.side {
        case .above:
            return axisY - axisGap - PaymentEventTimelineLayout.iconWidth - levelOffset
        case .below:
            return axisY + axisGap + levelOffset
        }
    }

    func verticalStep(maximumLevel: Int) -> CGFloat {
        guard maximumLevel > 0 else { return Self.nonOverlappingVerticalStep }
        let itemCount = maximumLevel + 1
        let preferredStep = itemCount <= Self.nonOverlappingItemLimit
            ? Self.nonOverlappingVerticalStep
            : Self.denseVerticalStep
        return min(preferredStep, availableHeight / CGFloat(maximumLevel))
    }
}

struct PaymentEventTimelineLayout: Equatable, Sendable {
    static let defaultFutureMonths = 12
    static let dayWidth: CGFloat = 12
    static let iconWidth: CGFloat = 30
    static let horizontalIconSpacing: CGFloat = iconWidth / 2
    static let minimumEventColumnDistance = iconWidth + horizontalIconSpacing

    let start: LocalDate
    let end: LocalDate
    let dates: [LocalDate]
    let events: [PaymentTimelineEvent]
    let placementsByDate: [LocalDate: [PaymentTimelinePlacement]]
    let placementsByID: [String: PaymentTimelinePlacement]
    private let columnWidths: [CGFloat]
    private let columnPositions: [CGFloat]

    init(
        events: [PaymentTimelineEvent],
        referenceDate: LocalDate,
        futureMonths: Int = Self.defaultFutureMonths
    ) {
        let earliestEvent = events.lazy.map(\.date).min()
        let baseline = earliestEvent.map { min($0, referenceDate.addingDays(-30) ?? referenceDate) }
            ?? (referenceDate.addingDays(-30) ?? referenceDate)
        let resolvedStart = baseline.addingDays(-30) ?? baseline
        let resolvedEnd = referenceDate.addingMonths(futureMonths) ?? referenceDate
        let resolvedEvents = events
            .filter { $0.date >= resolvedStart && $0.date <= resolvedEnd }
            .sorted(by: Self.eventAscending)
        start = resolvedStart
        end = resolvedEnd
        dates = (resolvedStart.dayNumber...resolvedEnd.dayNumber)
            .map(LocalDate.init(dayNumber:))
        self.events = resolvedEvents
        let placementsByDate = Self.makePlacements(events: resolvedEvents)
        self.placementsByDate = placementsByDate
        var placementsByID: [String: PaymentTimelinePlacement] = [:]
        placementsByID.reserveCapacity(resolvedEvents.count)
        for placements in placementsByDate.values {
            for placement in placements {
                placementsByID[placement.id] = placement
            }
        }
        self.placementsByID = placementsByID
        columnWidths = Self.makeColumnWidths(
            start: resolvedStart,
            end: resolvedEnd,
            eventDays: placementsByDate.keys.map(\.dayNumber).sorted()
        )
        columnPositions = Self.makeColumnPositions(widths: columnWidths)
    }

    var dayCount: Int {
        max(1, end.dayNumber - start.dayNumber + 1)
    }

    func monthMarker(for date: LocalDate) -> CalendarMonth? {
        guard date.day == 1 else { return nil }
        return CalendarMonth(containing: date)
    }

    func columnWidth(for date: LocalDate) -> CGFloat {
        let index = date.dayNumber - start.dayNumber
        guard columnWidths.indices.contains(index) else { return Self.dayWidth }
        return columnWidths[index]
    }

    func columnPosition(for date: LocalDate) -> CGFloat {
        let index = date.dayNumber - start.dayNumber
        guard columnPositions.indices.contains(index) else { return 0 }
        return columnPositions[index]
    }

    var contentWidth: CGFloat {
        (columnPositions.last ?? 0) + (columnWidths.last ?? 0)
    }

    func centeredScrollOffset(for date: LocalDate, viewportWidth: CGFloat, padding: CGFloat) -> CGFloat {
        let maximumOffset = max(0, contentWidth + padding * 2 - viewportWidth)
        let centeredOffset = padding + columnPosition(for: date) + columnWidth(for: date) / 2
            - viewportWidth / 2
        return min(maximumOffset, max(0, centeredOffset))
    }

    /// Exact column positions keep rendering bounded by the viewport without truncating history.
    func visibleDateIndices(
        contentOffset: CGFloat,
        viewportWidth: CGFloat,
        overscan: CGFloat = 120
    ) -> Range<Int> {
        let lowerPosition = min(contentWidth, max(0, contentOffset - overscan))
        let upperPosition = min(contentWidth, max(0, contentOffset + viewportWidth + overscan))
        let lowerIndex = max(0, columnIndex(atOrAfter: lowerPosition) - 1)
        let upperIndex = min(dates.count, columnIndex(atOrAfter: upperPosition) + 1)
        return lowerIndex..<max(lowerIndex, upperIndex)
    }

    private func columnIndex(atOrAfter position: CGFloat) -> Int {
        var lower = 0
        var upper = columnPositions.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if columnPositions[middle] < position {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    func placements() -> [LocalDate: [PaymentTimelinePlacement]] {
        placementsByDate
    }

    private static func makePlacements(
        events: [PaymentTimelineEvent]
    ) -> [LocalDate: [PaymentTimelinePlacement]] {
        var placementsByDate: [LocalDate: [PaymentTimelinePlacement]] = [:]
        var previousDate: LocalDate?
        var side = PaymentTimelineSide.below
        var level = 0
        for event in events {
            if event.date != previousDate {
                side = side == .above ? .below : .above
                previousDate = event.date
                level = 0
            }
            placementsByDate[event.date, default: []].append(PaymentTimelinePlacement(
                event: event,
                level: level,
                side: side
            ))
            level += 1
        }
        return placementsByDate
    }

    private static func makeColumnWidths(
        start: LocalDate,
        end: LocalDate,
        eventDays: [Int]
    ) -> [CGFloat] {
        let count = max(1, end.dayNumber - start.dayNumber + 1)
        var widths = Array(repeating: dayWidth, count: count)

        for pair in zip(eventDays, eventDays.dropFirst()) {
            let naturalDistance = CGFloat(pair.1 - pair.0) * dayWidth
            let requiredExtra = max(0, minimumEventColumnDistance - naturalDistance)
            guard requiredExtra > 0 else { continue }

            let index = pair.0 - start.dayNumber
            if widths.indices.contains(index) {
                widths[index] += requiredExtra
            }
        }
        return widths
    }

    private static func makeColumnPositions(widths: [CGFloat]) -> [CGFloat] {
        var positions: [CGFloat] = []
        positions.reserveCapacity(widths.count)
        var position: CGFloat = 0
        for width in widths {
            positions.append(position)
            position += width
        }
        return positions
    }

    private static func eventAscending(
        _ lhs: PaymentTimelineEvent,
        _ rhs: PaymentTimelineEvent
    ) -> Bool {
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        if lhs.kind != rhs.kind { return lhs.kind == .actual }
        if lhs.subscriptionName != rhs.subscriptionName {
            return lhs.subscriptionName.localizedStandardCompare(rhs.subscriptionName)
                == .orderedAscending
        }
        return lhs.id < rhs.id
    }
}

extension PaymentActivitySnapshot {
    func timelineEvents(
        subscriptionIDs: Set<UUID>,
        projectedThrough latestProjectedDate: LocalDate? = nil
    ) -> [PaymentTimelineEvent] {
        let actual = items.compactMap { item -> PaymentTimelineEvent? in
            guard subscriptionIDs.contains(item.subscriptionID) else { return nil }
            return PaymentTimelineEvent(
                id: "actual-\(item.id.uuidString)",
                subscriptionID: item.subscriptionID,
                subscriptionName: item.subscriptionName,
                iconResourceName: item.iconResourceName,
                iconURLString: item.iconURLString,
                date: item.paymentDate,
                money: item.money,
                kind: .actual,
                periodStart: item.periodStart ?? item.currentPeriodStart,
                periodEnd: item.periodEnd ?? item.currentPeriodEnd
            )
        }
        let projected = renewalForecasts.compactMap { item -> PaymentTimelineEvent? in
            guard subscriptionIDs.contains(item.subscriptionID),
                  latestProjectedDate.map({ item.renewalDate <= $0 }) ?? true else {
                return nil
            }
            return PaymentTimelineEvent(
                id: "projected-\(item.id)",
                subscriptionID: item.subscriptionID,
                subscriptionName: item.subscriptionName,
                iconResourceName: item.iconResourceName,
                iconURLString: item.iconURLString,
                date: item.renewalDate,
                money: item.money,
                kind: .projectedRenewal,
                periodStart: item.periodStart,
                periodEnd: item.periodEnd
            )
        }
        return actual + projected
    }
}
