import SwiftUI

struct DashboardSpendingCard: View {
    let payments: PaymentActivityFeature
    let rates: DashboardExchangeRates
    let referenceDate: LocalDate
    let baseCurrency: CurrencyCode
    let refreshRevision: Int

    @Environment(AppServices.self) private var services
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle

    var body: some View {
        let request = payments.loadRequest(using: services, referenceDate: referenceDate)
        Group {
            if let spending = payments.monthToDateSpending(for: request) {
                let rateRequest = DashboardExchangeRateRequest(
                    baseCurrency: baseCurrency,
                    currencies: spending.currencies,
                    referenceDate: referenceDate,
                    refreshRevision: refreshRevision
                )
                spendingContent(spending, request: rateRequest)
                    .task(id: rateRequest) {
                        await rates.loadExchangeRates(using: services.exchangeRates, request: rateRequest)
                    }
            } else if let error = payments.error, !payments.isLoading {
                retryCard(detail: "读取失败，点击重试", error: error) {
                    payments.reload(using: services, request: request)
                }
            } else {
                card(detail: "正在读取付款记录…")
            }
        }
        .task(id: request) {
            await payments.load(using: services, request: request)
        }
    }

    @ViewBuilder
    private func spendingContent(
        _ spending: MonthToDateSpending,
        request: DashboardExchangeRateRequest
    ) -> some View {
        let quote = rates.exchangeRateQuote
        if let total = spending.total(in: baseCurrency, using: quote) {
            let converted = request.currencies.contains { $0 != baseCurrency }
            let amount = Money.display(total, currency: baseCurrency, style: currencyDisplayStyle)
            let invalidCount = payments.snapshot.invalidRecordCount
            let detail = spending.paymentCount == 0
                ? AppLocalization.string("本月暂无付款记录")
                : AppLocalization.format("%d 笔付款", spending.paymentCount)
            card(
                value: converted ? AppLocalization.format("约 %@", amount) : amount,
                detail: invalidCount > 0 ? "部分记录未计入" : detail
            )
            .help([
                AppLocalization.string("仅统计本月 1 日至今天的付款记录，不含预计续费。"),
                converted ? quote?.disclosure : nil,
                invalidCount > 0 ? AppLocalization.format("有 %d 条付款记录无法读取，合计可能不完整。", invalidCount) : nil,
            ].compactMap { $0 }.joined(separator: "\n"))
        } else if let error = rates.exchangeRateError {
            retryCard(detail: "汇率不可用，点击重试", error: error) {
                Task { await rates.loadExchangeRates(using: services.exchangeRates, request: request) }
            }
        } else {
            card(detail: "正在更新汇率…")
        }
    }

    private func card(value: String = "—", detail: String) -> some View {
        SummaryMetricCard(title: "本月花费", value: value, detail: detail, symbol: "banknote")
    }

    private func retryCard(detail: String, error: PresentedError, action: @escaping () -> Void) -> some View {
        Button(action: action) { card(detail: detail) }
            .buttonStyle(.plain)
            .help(error.message)
    }
}
