import Foundation

enum SubscriptionReminderScope: String, CaseIterable, Identifiable, Sendable {
    case all
    case today
    case pendingRenewal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: AppLocalization.string("全部提醒")
        case .today: AppLocalization.string("今日到期")
        case .pendingRenewal: AppLocalization.string("待续费")
        }
    }
}

struct SubscriptionRenewalRequest: Sendable {
    let subscriptionID: UUID
    let expectedRevision: Int64
    let expectedExpiry: LocalDate
    let cycleMonths: Int
    let quotedMoney: Money
    let paymentDate: LocalDate
    let paymentMoney: Money
    let paymentNote: String
    var expectedNextStart: LocalDate? = nil
}

struct SubscriptionNonRenewalRequest: Sendable {
    let subscriptionID: UUID
    let expectedRevision: Int64
    let expectedExpiry: LocalDate
}

struct SubscriptionRenewalPreview: Equatable, Sendable {
    let subscriptionID: UUID
    let expectedRevision: Int64
    let previousExpiry: LocalDate
    let nextStart: LocalDate
    let nextExpiry: LocalDate
    let cycleMonths: Int
    let money: Money
    var sharing: SubscriptionSharingPlan? = nil

    var defaultPaymentMoney: Money {
        sharing?.defaultPaymentMoney(myMoney: money) ?? money
    }

    func currentTermsDescription(style: CurrencyDisplayStyle) -> String {
        let cycle = BillingCycle(rawValue: cycleMonths)?.title ?? AppLocalization.string("自定义")
        let amount = defaultPaymentMoney.displayText(style: style)
        let terms = sharing?.role == .organizer
            ? AppLocalization.format("当前方案为 %@，将按订阅总价 %@ 记录实付。", cycle, amount)
            : AppLocalization.format("当前方案为 %@，%@。", cycle, amount)
        let coverage = AppLocalization.format("覆盖 %@ 至 %@", nextStart.displayText, nextExpiry.displayText)
        return "\(terms)\n\(coverage)"
    }

    func currentTermsRequest(paymentDate: LocalDate) -> SubscriptionRenewalRequest {
        SubscriptionRenewalRequest(
            subscriptionID: subscriptionID,
            expectedRevision: expectedRevision,
            expectedExpiry: previousExpiry,
            cycleMonths: cycleMonths,
            quotedMoney: money,
            paymentDate: paymentDate,
            paymentMoney: defaultPaymentMoney,
            paymentNote: "",
            expectedNextStart: nextStart
        )
    }
}

extension SubscriptionRenewalPreview: Identifiable {
    var id: UUID { subscriptionID }
}

enum SubscriptionRenewalRule {
    enum RuleError: LocalizedError {
        case unavailable
        case notDue
        case invalidCycle
        case invalidDate

        var errorDescription: String? {
            switch self {
            case .unavailable:
                AppLocalization.string("只有已设置到期日的使用中周期订阅才能续费。")
            case .notDue:
                AppLocalization.string("尚未到续费确认日期。")
            case .invalidCycle:
                AppLocalization.string("订阅周期无效，无法计算下一周期。")
            case .invalidDate:
                AppLocalization.string("无法计算下一周期日期。")
            }
        }
    }

    static func nextExpiry(start: LocalDate, previousExpiry: LocalDate, cycleMonths: Int) -> LocalDate? {
        guard let anniversary = start.addingMonths(cycleMonths) else { return nil }
        // An early manual renewal shares the previous expiry day and extends it by whole months.
        return start == previousExpiry ? anniversary : anniversary.addingDays(-1)
    }

    static func preview(
        subscription: SubscriptionDTO,
        referenceDate: LocalDate,
        cycleMonths requestedCycleMonths: Int? = nil,
        money requestedMoney: Money? = nil
    ) throws -> SubscriptionRenewalPreview {
        guard subscription.managementState == .active,
              subscription.billingKind == .recurring,
              let expiry = subscription.expiry else {
            throw RuleError.unavailable
        }
        if subscription.automaticallyRenews && referenceDate < expiry { throw RuleError.notDue }
        guard let cycleMonths = requestedCycleMonths ?? subscription.cycleMonths,
              BillingCycle(rawValue: cycleMonths) != nil else {
            throw RuleError.invalidCycle
        }
        let nextStart: LocalDate
        if subscription.automaticallyRenews {
            guard let dayAfterExpiry = expiry.addingDays(1) else { throw RuleError.invalidDate }
            nextStart = dayAfterExpiry
        } else {
            nextStart = max(expiry, referenceDate)
        }
        guard let nextExpiry = nextExpiry(start: nextStart, previousExpiry: expiry, cycleMonths: cycleMonths) else {
            throw RuleError.invalidDate
        }
        return SubscriptionRenewalPreview(
            subscriptionID: subscription.id,
            expectedRevision: subscription.revision,
            previousExpiry: expiry,
            nextStart: nextStart,
            nextExpiry: nextExpiry,
            cycleMonths: cycleMonths,
            money: requestedMoney ?? subscription.money,
            sharing: try subscription.sharing?.prorated(
                from: subscription.cycleMonths ?? cycleMonths,
                to: cycleMonths
            )
        )
    }
}
