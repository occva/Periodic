import Charts
import SwiftUI

struct SubscriptionCurrentPeriodProgressView: View {
    let analytics: SubscriptionDetailAnalytics

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(AppLocalization.string("当前周期"))
                    .font(.headline)
                Spacer()
                if let progress = analytics.currentPeriodProgress {
                    let urgency = PeriodUrgency(progress: progress)
                    HStack(spacing: 8) {
                        Text(urgency.title)
                            .fontWeight(.medium)
                        Text(urgency.remaining, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(AppLocalization.format(
                        "%@，剩余 %d%%",
                        urgency.title,
                        Int(urgency.remaining * 100)
                    ))
                }
            }
            if let start = analytics.subscription.periodStart,
               let end = analytics.subscription.expiry,
               let progress = analytics.currentPeriodProgress {
                let urgency = PeriodUrgency(progress: progress)
                ProgressView(value: progress)
                    .tint(urgency.color)
                HStack {
                    Text(start.displayText)
                    Spacer()
                    Text(end.displayText)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            } else {
                Text(AppLocalization.string("当前订阅没有完整的开始和到期日期。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .center)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}
private struct PeriodUrgency {
    let remaining: Double

    init(progress: Double) {
        remaining = max(0, min(1, 1 - progress))
    }

    var title: String {
        let key = switch remaining {
        case 0: "到期"
        case ...0.10: "临近到期"
        case ...0.30: "紧张"
        default: "充足"
        }
        return AppLocalization.string(key)
    }

    var color: Color {
        switch remaining {
        case 0: Color(red: 229 / 255, green: 57 / 255, blue: 53 / 255)
        case ...0.10: Color(red: 245 / 255, green: 108 / 255, blue: 108 / 255)
        case ...0.30: Color(red: 255 / 255, green: 187 / 255, blue: 68 / 255)
        default: Color(red: 54 / 255, green: 207 / 255, blue: 201 / 255)
        }
    }
}


struct SubscriptionPaymentTrendView: View {
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle
    let analytics: SubscriptionDetailAnalytics

    @State private var selectedCurrency: CurrencyCode?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(AppLocalization.string("月度支出走势"))
                    .font(.headline)
                if let currency = resolvedCurrency {
                    Text(currency.rawValue)
                        .font(.headline)
                }
                Spacer()
                if analytics.paymentCurrencies.count > 1 {
                    Picker("币种", selection: $selectedCurrency) {
                        ForEach(analytics.paymentCurrencies) { value in
                            Text(value.rawValue).tag(Optional(value))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if let currency = resolvedCurrency {
                let points = analytics.monthlyPaymentPoints(currency: currency)
                GeometryReader { geometry in
                    let monthWidth = max(64, geometry.size.width / 12)
                    let currentYearEnd = CalendarMonth(
                        year: analytics.referenceDate.year,
                        month: 12
                    )
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                MonthlyPaymentTrendChart(
                                    points: points,
                                    currency: currency,
                                    currencyDisplayStyle: currencyDisplayStyle,
                                    barWidth: monthWidth * 0.72
                                )
                                .frame(
                                    width: max(
                                        geometry.size.width,
                                        CGFloat(points.count) * monthWidth
                                    ),
                                    height: 260
                                )
                                Color.clear
                                    .frame(width: 1, height: 1)
                                    .id(currentYearEnd)
                            }
                        }
                        .defaultScrollAnchor(.trailing)
                        .scrollIndicators(.hidden)
                        .task(id: currentYearEnd) {
                            await Task.yield()
                            proxy.scrollTo(currentYearEnd, anchor: .trailing)
                        }
                    }
                }
                .frame(height: 260)
            } else {
                ContentUnavailableView(AppLocalization.string("暂无付款币种"), systemImage: "chart.bar")
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
            Text(AppLocalization.string("从首次订阅月显示到今年 12 月；默认定位本年，空月按 0 显示。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .onAppear { normalizeCurrency() }
        .onChange(of: analytics.paymentCurrencies) { _, _ in normalizeCurrency() }
    }

    private var resolvedCurrency: CurrencyCode? {
        if let selectedCurrency, analytics.paymentCurrencies.contains(selectedCurrency) {
            return selectedCurrency
        }
        return analytics.paymentCurrencies.first
    }

    private func normalizeCurrency() {
        if resolvedCurrency != selectedCurrency {
            selectedCurrency = resolvedCurrency
        }
    }
}

private struct MonthlyPaymentTrendChart: View {
    let points: [DetailMonthlyPaymentPoint]
    let currency: CurrencyCode
    let currencyDisplayStyle: CurrencyDisplayStyle
    let barWidth: CGFloat

    @State private var hoveredMonth: CalendarMonth?

    var body: some View {
        Chart {
            ForEach(points) { point in
                BarMark(
                    x: .value("月份", point.month.firstDay.date()),
                    y: .value("实际付款", point.doubleAmount),
                    width: .fixed(barWidth)
                )
                .foregroundStyle(Color.primary.opacity(0.78))
                .cornerRadius(4)
                .accessibilityLabel(point.accessibilityLabel(
                    currency: currency,
                    style: currencyDisplayStyle
                ))
            }
            if let hoveredMonth {
                RuleMark(x: .value("月份", hoveredMonth.firstDay.date()))
                    .foregroundStyle(.secondary.opacity(0.45))
            }
        }
        .chartXAxis {
            AxisMarks(values: points.map { $0.month.firstDay.date() }) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.month(.abbreviated))
            }
        }
        .chartXScale(range: .plotDimension(padding: 28))
        .chartYAxis { AxisMarks(position: .leading) }
        .chartYScale(domain: 0...maximum)
        .chartOverlay { proxy in hoverOverlay(proxy: proxy) }
        .overlay(alignment: .topLeading) {
            if let hoveredPoint {
                tooltip(hoveredPoint)
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    private var hoveredPoint: DetailMonthlyPaymentPoint? {
        guard let hoveredMonth else { return nil }
        return points.first { $0.month == hoveredMonth }
    }

    private var maximum: Double {
        max(1, points.map(\.doubleAmount).max() ?? 0) * 1.08
    }

    private func hoverOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard let plotFrame = proxy.plotFrame else { return }
                        let x = location.x - geometry[plotFrame].origin.x
                        guard let date = proxy.value(atX: x, as: Date.self) else {
                            hoveredMonth = nil
                            return
                        }
                        hoveredMonth = points.min {
                            abs($0.month.firstDay.date().timeIntervalSince(date))
                                < abs($1.month.firstDay.date().timeIntervalSince(date))
                        }?.month
                    case .ended:
                        hoveredMonth = nil
                    }
                }
        }
    }

    private func tooltip(_ point: DetailMonthlyPaymentPoint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(point.month.title)
                .font(.caption.weight(.semibold))
            Text(AppLocalization.format(
                "%@ · %d 笔",
                Money.display(point.amount, currency: currency, style: currencyDisplayStyle),
                point.paymentCount
            ))
                .font(.caption2)
        }
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
    }

}

private extension DetailMonthlyPaymentPoint {
    var doubleAmount: Double { NSDecimalNumber(decimal: amount).doubleValue }

    func accessibilityLabel(
        currency: CurrencyCode,
        style: CurrencyDisplayStyle
    ) -> String {
        AppLocalization.format(
            "%@，%@，%d 笔",
            month.title,
            Money.display(amount, currency: currency, style: style),
            paymentCount
        )
    }
}
