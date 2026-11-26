import Foundation

#if DEBUG || TEST_SUPPORT
struct DevelopmentSubscriptionHistory: Sendable {
    let periods: [SubscriptionPeriodCreateInput]
    let payments: [SubscriptionPaymentCreateInput]
}
#endif
