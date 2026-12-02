import Foundation
import SwiftData

@Model
final class SubscriptionAssociationRecord {
    @Attribute(.unique) var ownerKey: String
    var subscriptionID: UUID
    var formatVersion: Int
    var planData: Data
    var accountLabel: String?
    var managementURLString: String?

    init(
        subscriptionID: UUID,
        planData: Data,
        accountLabel: String? = nil,
        managementURLString: String? = nil
    ) {
        ownerKey = Self.key(subscriptionID: subscriptionID)
        self.subscriptionID = subscriptionID
        formatVersion = 1
        self.planData = planData
        self.accountLabel = accountLabel
        self.managementURLString = managementURLString
    }

    static func key(subscriptionID: UUID) -> String {
        "subscription:" + subscriptionID.uuidString
    }
}

