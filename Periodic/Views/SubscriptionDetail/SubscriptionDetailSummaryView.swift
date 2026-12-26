import SwiftUI

struct SubscriptionDetailSummaryView: View {
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle

    let analytics: SubscriptionDetailAnalytics

    var body: some View {
        let monthly = analytics.actualMonthly
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                metric(
                    title: AppLocalization.string(
                        analytics.subscription.billingKind == .recurring ? "当前到期" : "购买类型"
                    ),
                    value: analytics.nextDate?.displayText ?? analytics.subscription.billingKind.title,
                    detail: nextDateDetail
                )
                verticalSeparator
                metric(
                    title: AppLocalization.string("已管理"),
                    value: analytics.managedDurationText,
                    detail: AppLocalization.format(
                        "自 %@\n%d 个周期",
                        analytics.firstManagedDate.displayText,
                        analytics.periods.count
                    )
                )
                verticalSeparator
                metric(
                    title: AppLocalization.string("累计实付"),
                    value: totalsText(analytics.totalSpent),
                    detail: AppLocalization.format("%d 笔付款", analytics.payments.count)
                )
                verticalSeparator
                metric(
                    title: AppLocalization.string("实际月均"),
                    value: totalsText(monthly),
                    detail: monthlyDetail(monthly)
                )
            }
        }
        .padding(.vertical, 18)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }

    private func metric(
        title: String,
        value: String,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .lineLimit(2)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 94, alignment: .topLeading)
        .padding(.horizontal, 20)
    }
    private var verticalSeparator: some View {
        Rectangle()
            .fill(.secondary.opacity(0.18))
            .frame(width: 1, height: 94)
            .gridCellUnsizedAxes(.horizontal)
            .accessibilityHidden(true)
    }


    private var nextDateDetail: String {
        guard let nextDate = analytics.nextDate else {
            return AppLocalization.string("不续费、不提醒")
        }
        let days = nextDate.dayNumber - analytics.referenceDate.dayNumber
        return switch days {
        case ..<0: AppLocalization.format("已过期 %d 天", -days)
        case 0: AppLocalization.string("今天到期")
        case 1: AppLocalization.string("还有 1 天")
        default: AppLocalization.format("还有 %d 天", days)
        }
    }

    private func monthlyDetail(_ monthly: [DetailMoneyTotal]) -> String {
        guard analytics.subscription.billingKind == .recurring else {
            return AppLocalization.string("终生购买不折算月均")
        }
        let excluded = analytics.payments.count - monthly.reduce(0) { $0 + $1.paymentCount }
        if excluded > 0 {
            return AppLocalization.format("按关联周期折算\n未计入 %d 笔付款", excluded)
        }
        return AppLocalization.string("按关联周期折算")
    }

    private func totalsText(_ totals: [DetailMoneyTotal]) -> String {
        guard !totals.isEmpty else { return "—" }
        if totals.count == 1, let total = totals.first {
            return Money.display(total.amount, currency: total.currency, style: currencyDisplayStyle)
        }
        return totals.map {
            Money.display($0.amount, currency: $0.currency, style: currencyDisplayStyle)
        }.joined(separator: " · ")
    }
}
