import SwiftUI

struct MenuBarForecastSection: View {
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle
    @Environment(\.locale) private var locale

    let forecasts: [CurrencyForecast]
    let quote: ExchangeRateQuote?
    let isLoading: Bool
    let exchangeRateError: PresentedError?

    var body: some View {
        let breakdown = quote?.monthlyBreakdown(forecasts: forecasts)
        VStack(alignment: .leading, spacing: 8) {
            ForecastChart(entries: entries(for: breakdown))

            if let quote, let breakdown {
                let total = Money.display(breakdown.total, currency: quote.baseCurrency, style: currencyDisplayStyle)
                Text(AppLocalization.format("本月花费约 %@", total))
                    .help(quote.disclosure)
            } else if isLoading {
                Text("正在更新汇率…")
            } else {
                Text("汇率暂不可用")
                    .help(exchangeRateError?.message ?? "")
            }
        }
    }

    private func entries(for breakdown: MonthlyForecastBreakdown?) -> [ForecastEntry] {
        let palette = ForecastEntry.palette
        return forecasts.enumerated().map { index, forecast in
            let share = breakdown?.share(for: forecast.currency)
            return ForecastEntry(
                id: forecast.currency,
                color: palette[index % palette.count],
                label: currencyDisplayStyle.label(for: forecast.currency),
                amount: Money.displayNumber(forecast.monthly, currency: forecast.currency),
                fraction: share.map { CGFloat(NSDecimalNumber(decimal: $0).doubleValue) } ?? 0,
                percent: share.map(percentage)
            )
        }
    }

    private func percentage(_ share: Decimal) -> String {
        let format = Decimal.FormatStyle.Percent(locale: locale).precision(.fractionLength(0...1))
        let minimum = Decimal(1) / 1_000
        return share > 0 && share < minimum ? "<\(minimum.formatted(format))" : share.formatted(format)
    }
}

private struct ForecastEntry: Identifiable {
    static let palette: [Color] = [.purple, .green, .blue, .yellow, .orange, .teal, .pink, .indigo, .mint, .brown]
    let id: CurrencyCode
    let color: Color
    let label: String
    let amount: String
    let fraction: CGFloat
    let percent: String?

    var detail: String {
        guard let percent else { return "\(id.rawValue) \(amount)" }
        return AppLocalization.format("%@ · 月均 %@ · 占比 %@", id.rawValue, amount, percent)
    }
}

struct ForecastBarScale {
    private let minimumWidth: CGFloat
    private let pointsPerShare: CGFloat

    init(width: CGFloat, fractions: some Sequence<CGFloat>) {
        var positive = fractions.filter { $0 > 0 }
        minimumWidth = min(6, width / CGFloat(max(positive.count, 1)))

        // Pin the smallest segments first. Each pin can push another one below the minimum.
        positive.sort()
        var available = width
        var remaining = positive.reduce(0, +)
        for fraction in positive.dropLast() {
            guard fraction * available < minimumWidth * remaining else { break }
            available -= minimumWidth
            remaining -= fraction
        }
        pointsPerShare = remaining > 0 ? available / remaining : 0
    }

    func width(for fraction: CGFloat) -> CGFloat {
        fraction > 0 ? max(minimumWidth, fraction * pointsPerShare) : 0
    }
}

private struct ForecastChart: View {
    let entries: [ForecastEntry]
    @State private var hoveredCurrency: CurrencyCode?

    var body: some View {
        let showsBar = entries.contains { $0.fraction > 0 }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("月均").font(.headline).fixedSize()
                Spacer(minLength: 0)
                if let hoveredCurrency, let entry = entries.first(where: { $0.id == hoveredCurrency }) {
                    hoverSummary(entry)
                }
            }
            .padding(.bottom, showsBar ? 1 : 5)

            if showsBar { bar }
            ForecastLegendLayout {
                ForEach(entries, content: legendItem)
            }
            .padding(.horizontal, -7)
            .padding(.bottom, -3)
        }
    }

    private var bar: some View {
        GeometryReader { geometry in
            let scale = ForecastBarScale(width: geometry.size.width, fractions: entries.lazy.map(\.fraction))
            HStack(spacing: 0) {
                ForEach(entries) { entry in
                    if entry.fraction > 0 {
                        Rectangle().fill(entry.color)
                            .frame(width: scale.width(for: entry.fraction))
                            .opacity(opacity(for: entry))
                            .contentShape(Rectangle())
                            .onHover { hover(entry.id, inside: $0) }
                    }
                }
            }
        }
        // Keep the full tracking area while drawing only the thin bar.
        .frame(height: 21)
        .mask(Capsule().frame(height: 7))
        .accessibilityHidden(true)
    }

    private func legendItem(_ entry: ForecastEntry) -> some View {
        HStack(spacing: 4) {
            dot(entry)
            Text(entry.label).foregroundStyle(hoveredCurrency == entry.id ? .primary : .secondary)
            Text(entry.amount).fontWeight(.medium).monospacedDigit()
        }
        .font(.caption)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover { hover(entry.id, inside: $0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.detail)
    }

    private func hoverSummary(_ entry: ForecastEntry) -> some View {
        HStack(spacing: 5) {
            dot(entry)
            Text("\(entry.id.rawValue) \(entry.amount)").foregroundStyle(.secondary)
            if let percent = entry.percent {
                Text(percent).fontWeight(.semibold).fixedSize()
            }
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityHidden(true)
    }

    private func opacity(for entry: ForecastEntry) -> Double {
        hoveredCurrency == nil || hoveredCurrency == entry.id ? 1 : 0.35
    }

    private func dot(_ entry: ForecastEntry) -> some View {
        Circle().fill(entry.color).frame(width: 7, height: 7).opacity(opacity(for: entry))
    }

    private func hover(_ currency: CurrencyCode, inside: Bool) {
        if inside {
            hoveredCurrency = currency
        } else if hoveredCurrency == currency {
            hoveredCurrency = nil
        }
    }
}
