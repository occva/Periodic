import Foundation
import Testing
@testable import Periodic

struct PaymentEventTimelineTests {
    @Test func sparseEventsKeepIndividualPlacementsOnLowestAvailableLevel() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let events = [
            event(id: "a", date: referenceDate.addingDays(-4)!),
            event(id: "b", date: referenceDate),
            event(id: "c", date: referenceDate.addingDays(4)!),
        ]

        let layout = PaymentEventTimelineLayout(
            events: events,
            referenceDate: referenceDate
        )
        let rangeStart = try #require(referenceDate.addingDays(-10))
        let rangeEnd = try #require(referenceDate.addingDays(10))
        let range = rangeStart...rangeEnd
        let placements = layout.placements(in: range)
        let levels = placements.keys.sorted().flatMap {
            placements[$0, default: []].map(\.level)
        }
        #expect(levels == [0, 0, 0])
        #expect(layout.start == referenceDate.addingDays(-60))
        #expect(layout.end == referenceDate.addingMonths(12))
    }

    @Test func denseEventsKeepEveryItemAndAddAsManyLevelsAsNeeded() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let date = try #require(referenceDate.addingDays(2))
        let events = (0..<20).map {
            event(id: "event-\($0)", date: date, minorUnits: Int64($0 + 1))
        }
        let layout = PaymentEventTimelineLayout(
            events: events,
            referenceDate: referenceDate
        )
        let placements = layout.placements(in: date...date)[date, default: []]

        #expect(placements.count == 20)
        #expect(Set(placements.map(\.event.id)) == Set(events.map(\.id)))
        #expect(placements.map(\.level) == Array(0..<20))
    }

    @Test func viewportRangeUsesChunksAndPrefetchesWithoutScanningWholeTimeline() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let layout = PaymentEventTimelineLayout(events: [], referenceDate: referenceDate)
        let first = layout.bufferedRange(contentOffsetX: 0, viewportWidth: 1_200)
        let sameChunk = layout.bufferedRange(
            contentOffsetX: PaymentEventTimelineLayout.dayWidth * 29,
            viewportWidth: 1_200
        )
        let nextChunk = layout.bufferedRange(
            contentOffsetX: PaymentEventTimelineLayout.dayWidth * 30,
            viewportWidth: 1_200
        )

        #expect(first == sameChunk)
        #expect(first != nextChunk)
        #expect(first.lowerBound == layout.start)
        #expect(first.upperBound < layout.end)
    }

    @Test func snapshotProjectionFiltersSubscriptionsAndKeepsActualSeparateFromProjected() throws {
        let includedID = UUID()
        let excludedID = UUID()
        let actualDate = try LocalDate(iso8601Text: "2026-11-20")
        let projectedDate = try LocalDate(iso8601Text: "2026-12-01")
        let snapshot = PaymentActivitySnapshot(
            items: [activity(subscriptionID: includedID, date: actualDate)],
            invalidRecordCount: 0,
            referenceDate: try LocalDate(iso8601Text: "2026-11-27"),
            renewalForecasts: [
                forecast(subscriptionID: includedID, date: projectedDate),
                forecast(subscriptionID: excludedID, date: projectedDate),
            ]
        )

        let events = snapshot.timelineEvents(subscriptionIDs: [includedID])

        #expect(events.count == 2)
        #expect(events.map(\.kind) == [.actual, .projectedRenewal])
        #expect(events.map(\.date) == [actualDate, projectedDate])
        #expect(events.allSatisfy { $0.subscriptionID == includedID })
    }

    private func event(
        id: String,
        date: LocalDate,
        minorUnits: Int64 = 100,
        kind: PaymentTimelineEventKind = .actual
    ) -> PaymentTimelineEvent {
        PaymentTimelineEvent(
            id: id,
            subscriptionID: UUID(),
            subscriptionName: id,
            iconResourceName: nil,
            iconURLString: nil,
            date: date,
            money: Money(minorUnits: minorUnits, currency: .cny),
            kind: kind
        )
    }

    private func activity(
        subscriptionID: UUID,
        date: LocalDate
    ) -> PaymentActivityItem {
        PaymentActivityItem(
            payment: SubscriptionPaymentActivityDTO(
                id: UUID(),
                subscriptionID: subscriptionID,
                kind: .manual,
                paymentDate: date,
                money: Money(minorUnits: 100, currency: .cny),
                periodStart: nil,
                periodEnd: nil,
                note: "",
                attachmentCount: 0,
                createdAt: date.date()
            ),
            subscription: subscription(id: subscriptionID)
        )
    }

    private func forecast(
        subscriptionID: UUID,
        date: LocalDate
    ) -> RenewalForecastItem {
        RenewalForecastItem(
            subscriptionID: subscriptionID,
            subscriptionName: "Forecast",
            iconResourceName: nil,
            iconURLString: nil,
            renewalDate: date,
            money: Money(minorUnits: 200, currency: .cny)
        )
    }

    private func subscription(id: UUID) -> SubscriptionDTO {
        SubscriptionDTO(
            id: id,
            name: "Subscription",
            symbolName: "calendar",
            iconResourceName: nil,
            iconURLString: nil,
            category: .tools,
            managementState: .active,
            billingKind: .recurring,
            periodStart: nil,
            expiry: nil,
            cycleMonths: 1,
            money: Money(minorUnits: 100, currency: .cny),
            note: "",
            reminderEnabled: false,
            revision: 1,
            createdAt: .distantPast,
            updatedAt: .distantPast
        )
    }
}
