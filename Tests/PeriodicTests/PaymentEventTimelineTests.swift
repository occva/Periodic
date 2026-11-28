import Foundation
import Testing
@testable import Periodic

struct PaymentEventTimelineTests {
    @Test func sparseEventsKeepIndividualPlacementsOnLowestAvailableLevel() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let earlierDate = try #require(referenceDate.addingDays(-4))
        let laterDate = try #require(referenceDate.addingDays(4))
        let events = [
            event(id: "a", date: earlierDate),
            event(id: "b", date: referenceDate),
            event(id: "c", date: laterDate),
        ]

        let layout = PaymentEventTimelineLayout(
            events: events,
            referenceDate: referenceDate
        )
        let rangeStart = try #require(referenceDate.addingDays(-10))
        let rangeEnd = try #require(referenceDate.addingDays(10))
        let range = rangeStart...rangeEnd
        let placements = layout.placements().filter { range.contains($0.key) }
        let orderedPlacements = placements.keys.sorted().flatMap {
            placements[$0, default: []]
        }
        #expect(orderedPlacements.map(\.level) == [0, 0, 0])
        #expect(orderedPlacements.map(\.side) == [.above, .below, .above])
        #expect(layout.start == referenceDate.addingDays(-60))
        #expect(layout.end == referenceDate.addingMonths(12))
    }

    @Test func horizontalSpacingKeepsAtLeastHalfAnIconBetweenItems() {
        #expect(
            PaymentEventTimelineLayout.horizontalIconSpacing
                == PaymentEventTimelineLayout.iconWidth / 2
        )
    }

    @Test func trackGeometryCentersAxisAndCompressesDenseColumns() {
        let geometry = PaymentTimelineTrackGeometry(containerHeight: 300)
        let event = event(id: "edge", date: .today)
        let top = PaymentTimelinePlacement(event: event, level: 9, side: .above)
        let bottom = PaymentTimelinePlacement(event: event, level: 9, side: .below)

        #expect(geometry.axisY == 150)
        #expect(geometry.iconOriginY(for: top, maximumLevel: 9) >= 0)
        #expect(
            geometry.iconOriginY(for: bottom, maximumLevel: 9)
                + PaymentEventTimelineLayout.iconWidth
                <= geometry.containerHeight
        )
    }

    @Test func stacksOfEightOrFewerDoNotOverlapWhenSpaceAllows() {
        let geometry = PaymentTimelineTrackGeometry(containerHeight: 800)

        #expect(geometry.axisY == 400)
        #expect(
            PaymentTimelineTrackGeometry.nonOverlappingVerticalStep
                > PaymentEventTimelineLayout.iconWidth
        )
        #expect(
            geometry.verticalStep(maximumLevel: 7)
                == PaymentTimelineTrackGeometry.nonOverlappingVerticalStep
        )
    }

    @Test func stacksAboveEightUseOverlappingStep() {
        let geometry = PaymentTimelineTrackGeometry(containerHeight: 800)

        #expect(PaymentTimelineTrackGeometry.nonOverlappingItemLimit == 8)
        #expect(
            geometry.verticalStep(maximumLevel: 8)
                == PaymentTimelineTrackGeometry.denseVerticalStep
        )
    }

    @Test func denseOneSidedStacksStayInsideContainerEdge() {
        let geometry = PaymentTimelineTrackGeometry(containerHeight: 300)
        let event = event(id: "edge", date: .today)
        let bottom = PaymentTimelinePlacement(event: event, level: 19, side: .below)

        #expect(geometry.axisY == 150)
        #expect(
            geometry.iconOriginY(for: bottom, maximumLevel: 19)
                + PaymentEventTimelineLayout.iconWidth
                <= geometry.containerHeight
        )
    }

    @Test func eventDateColumnsKeepHalfIconHorizontalGap() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let events = try (0..<30).map { offset in
            event(
                id: "event-\(offset)",
                date: try #require(referenceDate.addingDays(offset))
            )
        }
        let layout = PaymentEventTimelineLayout(events: events, referenceDate: referenceDate)
        let firstDate = try #require(events.first?.date)
        let lastDate = try #require(events.last?.date)
        let eventDates = Array(Set(events.map(\.date))).sorted()

        for pair in zip(eventDates, eventDates.dropFirst()) {
            let distance = layout.columnPosition(for: pair.1)
                - layout.columnPosition(for: pair.0)
            #expect(distance >= PaymentEventTimelineLayout.minimumEventColumnDistance)
        }

        #expect(layout.columnPosition(for: firstDate) < layout.columnPosition(for: lastDate))
    }

    @Test func sameDateEventsStayTogetherOnOneSideAndStackAsNeeded() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let date = try #require(referenceDate.addingDays(2))
        let events = (0..<20).map {
            event(id: "event-\($0)", date: date, minorUnits: Int64($0 + 1))
        }
        let layout = PaymentEventTimelineLayout(
            events: events,
            referenceDate: referenceDate
        )
        let placements = layout.placements()[date, default: []]

        #expect(placements.count == 20)
        #expect(Set(placements.map(\.event.id)) == Set(events.map(\.id)))
        #expect(Set(placements.map(\.side)) == Set<PaymentTimelineSide>([.above]))
        #expect(placements.map(\.level) == Array(0..<20))
    }

    @Test func placementsIncludeEventsAcrossTheEntireScrollableTimeline() throws {
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let farPast = try LocalDate(iso8601Text: "2023-11-27")
        let future = try #require(referenceDate.addingMonths(10))
        let events = [
            event(id: "past", date: farPast),
            event(id: "today", date: referenceDate),
            event(id: "future", date: future),
        ]
        let placements = PaymentEventTimelineLayout(
            events: events,
            referenceDate: referenceDate
        ).placements()

        #expect(Set(placements.values.flatMap { $0 }.map(\.event.id)) == Set(events.map(\.id)))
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
    @Test func snapshotProjectionStopsAtTimelineHorizon() throws {
        let subscriptionID = UUID()
        let referenceDate = try LocalDate(iso8601Text: "2026-11-27")
        let horizon = try #require(referenceDate.addingMonths(12))
        let beyondHorizon = try #require(horizon.addingDays(1))
        let snapshot = PaymentActivitySnapshot(
            items: [],
            invalidRecordCount: 0,
            referenceDate: referenceDate,
            renewalForecasts: [
                forecast(subscriptionID: subscriptionID, date: horizon),
                forecast(subscriptionID: subscriptionID, date: beyondHorizon),
            ]
        )

        let events = snapshot.timelineEvents(
            subscriptionIDs: [subscriptionID],
            projectedThrough: horizon
        )

        #expect(events.map(\.date) == [horizon])
    }


    @Test func compactPeriodTextOmitsRepeatedYearAndKeepsCrossYearContext() throws {
        let sameYear = event(
            id: "same-year",
            date: .today,
            periodStart: try LocalDate(iso8601Text: "2026-10-30"),
            periodEnd: try LocalDate(iso8601Text: "2026-11-30")
        )
        let crossYear = event(
            id: "cross-year",
            date: .today,
            periodStart: try LocalDate(iso8601Text: "2025-11-30"),
            periodEnd: try LocalDate(iso8601Text: "2026-11-30")
        )

        #expect(sameYear.compactPeriodText == "10.30-11.30")
        #expect(crossYear.compactPeriodText == "25.11.30-26.11.30")
    }

    private func event(
        id: String,
        date: LocalDate,
        minorUnits: Int64 = 100,
        kind: PaymentTimelineEventKind = .actual,
        periodStart: LocalDate? = nil,
        periodEnd: LocalDate? = nil
    ) -> PaymentTimelineEvent {
        PaymentTimelineEvent(
            id: id,
            subscriptionID: UUID(),
            subscriptionName: id,
            iconResourceName: nil,
            iconURLString: nil,
            date: date,
            money: Money(minorUnits: minorUnits, currency: .cny),
            kind: kind,
            periodStart: periodStart,
            periodEnd: periodEnd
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
            money: Money(minorUnits: 200, currency: .cny),
            periodStart: date.addingMonths(-1),
            periodEnd: date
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
