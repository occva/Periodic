import Foundation

/// Date ticks and their text are independent of the viewport's pixel dimensions.
@MainActor
final class ExpirationTimelineAxisCache {
    private struct Key: Equatable {
        let centerDate: Date
        let range: TimelineRange
        let calendar: Calendar
        let locale: Locale
    }

    private var key: Key?
    private var cachedSnapshot: ExpirationTimelineAxisSnapshot?

    func snapshot(
        centerDate: Date,
        range: TimelineRange,
        calendar: Calendar,
        locale: Locale
    ) -> ExpirationTimelineAxisSnapshot {
        let requestedKey = Key(
            centerDate: centerDate,
            range: range,
            calendar: calendar,
            locale: locale
        )
        if key == requestedKey, let cachedSnapshot {
            return cachedSnapshot
        }

        let snapshot = ExpirationTimelineAxisSnapshot(
            layout: TimelineAxisLayout(centerDate: centerDate, range: range, calendar: calendar),
            locale: locale
        )
        key = requestedKey
        cachedSnapshot = snapshot
        return snapshot
    }
}

struct ExpirationTimelineAxisSnapshot {
    struct Tick: Identifiable {
        let index: Int
        let date: LocalDate
        let label: String

        var id: Int { date.dayNumber }
    }

    let layout: TimelineAxisLayout
    let majorTicks: [Tick]
    let minorTicks: [Tick]

    init(layout: TimelineAxisLayout, locale: Locale) {
        self.layout = layout
        majorTicks = layout.majorTicks.enumerated().map { index, date in
            Tick(index: index, date: date, label: layout.majorLabel(for: date, locale: locale))
        }
        minorTicks = layout.minorTicks.enumerated().map { index, date in
            Tick(index: index, date: date, label: layout.minorLabel(for: date))
        }
    }
}
