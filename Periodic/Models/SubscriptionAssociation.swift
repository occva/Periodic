import Foundation

struct SubscriptionManagementURL: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    init?(rawValue: String) {
        guard let components = URLComponents(string: rawValue),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.port.map({ (1...65_535).contains($0) }) ?? true,
              URL(string: rawValue) != nil else {
            return nil
        }
        self.rawValue = rawValue
    }

    var url: URL? { URL(string: rawValue) }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let validated = Self(rawValue: value) else {
            throw SubscriptionAssociationError.invalidManagementURL
        }
        self = validated
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct SubscriptionAssociationPlan: Codable, Hashable, Sendable {
    let childSubscriptionIDs: [UUID]

    init(childSubscriptionIDs: [UUID]) throws {
        try Self.validate(childSubscriptionIDs)
        self.childSubscriptionIDs = childSubscriptionIDs
    }

    func validate(parentID: UUID) throws {
        try Self.validate(childSubscriptionIDs)
        guard !childSubscriptionIDs.contains(parentID) else {
            throw SubscriptionAssociationError.invalidAssociation
        }
    }

    private static func validate(_ childSubscriptionIDs: [UUID]) throws {
        guard !childSubscriptionIDs.isEmpty,
              Set(childSubscriptionIDs).count == childSubscriptionIDs.count else {
            throw SubscriptionAssociationError.invalidPlan
        }
    }
}

enum SubscriptionAssociationGraph {
    static func validate(
        plansByParentID: [UUID: SubscriptionAssociationPlan],
        knownSubscriptionIDs: Set<UUID>
    ) throws {
        let parentIDs = Set(plansByParentID.keys)
        guard parentIDs.isSubset(of: knownSubscriptionIDs) else {
            throw SubscriptionAssociationError.invalidAssociation
        }

        var allChildIDs = Set<UUID>()
        for (parentID, plan) in plansByParentID {
            try plan.validate(parentID: parentID)
            guard plan.childSubscriptionIDs.allSatisfy(knownSubscriptionIDs.contains) else {
                throw SubscriptionAssociationError.invalidAssociation
            }
            for childID in plan.childSubscriptionIDs {
                guard allChildIDs.insert(childID).inserted else {
                    throw SubscriptionAssociationError.invalidAssociation
                }
            }
        }

        guard parentIDs.isDisjoint(with: allChildIDs) else {
            throw SubscriptionAssociationError.invalidAssociation
        }
    }
}

enum SubscriptionAssociationError: LocalizedError, Equatable {
    case invalidPlan
    case invalidManagementURL
    case invalidAssociation

    var errorDescription: String? {
        switch self {
        case .invalidPlan:
            AppLocalization.string("子订阅列表无效，请重新选择后再试。")
        case .invalidManagementURL:
            AppLocalization.string("管理网址无效。仅支持包含有效主机名且不含账号凭据的 HTTPS 地址。")
        case .invalidAssociation:
            AppLocalization.string("父子订阅关系无效，请检查是否存在重复、循环、嵌套或已删除的订阅。")
        }
    }
}
