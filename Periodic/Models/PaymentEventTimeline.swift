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
}


struct PaymentTimelinePlacement: Identifiable, Equatable, Sendable {
    var id: String { event.id }

    let event: PaymentTimelineEvent
    let level: Int
}

struct PaymentEventTimelineLayout: Equatable, Sendable {
    static let dayWidth: CGFloat = 12
    static let iconWidth: CGFloat = 30
    static let iconSpacing: CGFloat = 4
    static let viewportChunkDays = 30
    static let viewportPrefetchDays = 30

    let start: LocalDate
    let end: LocalDate
    let events: [PaymentTimelineEvent]

    init(
        events: [PaymentTimelineEvent],
        referenceDate: LocalDate,
        futureMonths: Int = 12
    ) {
        let earliestEvent = events.map(\.date).min()
        let baseline = earliestEvent.map { min($0, referenceDate.addingDays(-30) ?? referenceDate) }
            ?? (referenceDate.addingDays(-30) ?? referenceDate)
        let resolvedStart = baseline.addingDays(-30) ?? baseline
        let resolvedEnd = referenceDate.addingMonths(futureMonths) ?? referenceDate
        self.events = events
            .filter { $0.date >= resolvedStart && $0.date <= resolvedEnd }
            .sorted(by: Self.eventAscending)
        start = resolvedStart
        end = resolvedEnd
    }

    var dayCount: Int {
        max(1, end.dayNumber - start.dayNumber + 1)
    }

    var dates: [LocalDate] {
        (start.dayNumber...end.dayNumber).map(LocalDate.init(dayNumber:))
    }

    func placements(in visibleRange: ClosedRange<LocalDate>) -> [LocalDate: [PaymentTimelinePlacement]] {
        let minimumDayDistance = Int(ceil((Self.iconWidth + Self.iconSpacing) / Self.dayWidth))
        var lastDayByLevel: [Int] = []
        var placements: [PaymentTimelinePlacement] = []

        for event in events where visibleRange.contains(event.date) {
            let level = lastDayByLevel.firstIndex {
                event.date.dayNumber - $0 >= minimumDayDistance
            } ?? lastDayByLevel.count
            if level == lastDayByLevel.count {
                lastDayByLevel.append(event.date.dayNumber)
            } else {
                lastDayByLevel[level] = event.date.dayNumber
            }
            placements.append(PaymentTimelinePlacement(event: event, level: level))
        }
        return Dictionary(grouping: placements, by: { $0.event.date })
    }

    func bufferedRange(
        contentOffsetX: CGFloat,
        viewportWidth: CGFloat
    ) -> ClosedRange<LocalDate> {
        let relativeStart = max(
            0,
            Int(floor(max(0, contentOffsetX) / Self.dayWidth))
        )
        let visibleDays = max(1, Int(ceil(viewportWidth / Self.dayWidth)))
        let chunkOffset = (relativeStart / Self.viewportChunkDays) * Self.viewportChunkDays
        let chunkStart = start.dayNumber + chunkOffset
        let lower = max(start.dayNumber, chunkStart - Self.viewportPrefetchDays)
        let upper = min(
            end.dayNumber,
            chunkStart + visibleDays + Self.viewportPrefetchDays * 2
        )
        return LocalDate(dayNumber: lower)...LocalDate(dayNumber: upper)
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
    func timelineEvents(subscriptionIDs: Set<UUID>) -> [PaymentTimelineEvent] {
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
                kind: .actual
            )
        }
        let projected = renewalForecasts.compactMap { item -> PaymentTimelineEvent? in
            guard subscriptionIDs.contains(item.subscriptionID) else { return nil }
            return PaymentTimelineEvent(
                id: "projected-\(item.id)",
                subscriptionID: item.subscriptionID,
                subscriptionName: item.subscriptionName,
                iconResourceName: item.iconResourceName,
                iconURLString: item.iconURLString,
                date: item.renewalDate,
                money: item.money,
                kind: .projectedRenewal
            )
        }
        return actual + projected
    }
}
