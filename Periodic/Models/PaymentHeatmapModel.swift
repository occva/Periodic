import Foundation

struct PaymentHeatmapCell: Equatable, Sendable {
    let date: LocalDate
    let isInYear: Bool
    let isFuture: Bool
    let isReferenceDate: Bool
    let actualAmount: Decimal
    let actualPaymentCount: Int
    let forecastAmount: Decimal
    let forecastCount: Int
    let level: Int
}

struct PaymentHeatmapMonthLabel: Equatable, Sendable {
    let date: LocalDate
    let column: Int
}

struct PaymentHeatmapModel: Equatable, Sendable {
    static let empty = PaymentHeatmapModel(
        year: 1970,
        cells: [],
        monthLabels: [],
        columns: 53,
        actualPaymentDayCount: 0
    )

    let year: Int
    let cells: [PaymentHeatmapCell]
    let monthLabels: [PaymentHeatmapMonthLabel]
    let columns: Int
    let actualPaymentDayCount: Int

    static func make(
        year: Int,
        currency: CurrencyCode,
        actual: [PaymentDayTotal],
        forecasts: [RenewalForecastItem],
        referenceDate: LocalDate
    ) -> PaymentHeatmapModel {
        guard let first = LocalDate(year: year, month: 1, day: 1),
              let last = LocalDate(year: year, month: 12, day: 31) else {
            return .empty
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let leadingDays = (calendar.component(.weekday, from: first.date(calendar: calendar)) + 5) % 7
        let trailingDays = (7 - ((calendar.component(.weekday, from: last.date(calendar: calendar)) + 5) % 7) - 1) % 7
        guard let gridStart = first.addingDays(-leadingDays),
              let gridEnd = last.addingDays(trailingDays) else {
            return .empty
        }

        let cellCount = gridEnd.dayNumber - gridStart.dayNumber + 1
        var actualByIndex: [Int: PaymentDayTotal] = [:]
        actualByIndex.reserveCapacity(actual.count)
        for total in actual where total.date.year == year {
            let index = total.date.dayNumber - gridStart.dayNumber
            guard (0..<cellCount).contains(index) else { continue }
            actualByIndex[index] = total
        }

        struct ForecastAccumulator {
            var amount = Decimal.zero
            var count = 0
        }
        var forecastsByIndex: [Int: ForecastAccumulator] = [:]
        for forecast in forecasts where forecast.renewalDate.year == year
            && forecast.money.currency == currency {
            let index = forecast.renewalDate.dayNumber - gridStart.dayNumber
            guard (0..<cellCount).contains(index) else { continue }
            var accumulator = forecastsByIndex[index] ?? ForecastAccumulator()
            accumulator.amount += forecast.money.decimalValue
            accumulator.count += 1
            forecastsByIndex[index] = accumulator
        }

        let thresholds = quartileThresholds(actual.map(\.amount))
        let cells = (0..<cellCount).map { index in
            let date = LocalDate(dayNumber: gridStart.dayNumber + index)
            let actualTotal = actualByIndex[index]
            let forecast = forecastsByIndex[index]
            let isInYear = date.year == year
            let isFuture = date > referenceDate
            let amount = isInYear && !isFuture ? actualTotal?.amount ?? 0 : 0
            return PaymentHeatmapCell(
                date: date,
                isInYear: isInYear,
                isFuture: isFuture,
                isReferenceDate: date == referenceDate,
                actualAmount: amount,
                actualPaymentCount: isInYear && !isFuture ? actualTotal?.paymentCount ?? 0 : 0,
                forecastAmount: isInYear ? forecast?.amount ?? 0 : 0,
                forecastCount: isInYear ? forecast?.count ?? 0 : 0,
                level: GitHubContributionPalette.level(for: amount, thresholds: thresholds)
            )
        }
        let labels = (1...12).compactMap { month -> PaymentHeatmapMonthLabel? in
            guard let date = LocalDate(year: year, month: month, day: 1) else { return nil }
            return PaymentHeatmapMonthLabel(
                date: date,
                column: max(0, (date.dayNumber - gridStart.dayNumber) / 7)
            )
        }
        return PaymentHeatmapModel(
            year: year,
            cells: cells,
            monthLabels: labels,
            columns: max(53, cellCount / 7),
            actualPaymentDayCount: actual.count
        )
    }

    private static func quartileThresholds(_ amounts: [Decimal]) -> [Decimal] {
        let values = amounts.filter { $0 > 0 }.sorted()
        guard !values.isEmpty else { return [] }
        return [0.25, 0.5, 0.75, 1].map { fraction in
            values[min(values.count - 1, Int(Double(values.count - 1) * fraction))]
        }
    }
}
