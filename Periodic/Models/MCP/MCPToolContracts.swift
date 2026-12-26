import Foundation

enum MCPToolName: String, CaseIterable, Codable, Sendable {
    case getCapabilities = "periodic_get_capabilities"
    case getOperation = "periodic_get_operation"
    case searchSubscriptions = "periodic_search_subscriptions"
    case getSubscription = "periodic_get_subscription"
    case getUpcoming = "periodic_get_upcoming"
    case getOverview = "periodic_get_overview"
    case listPeriods = "periodic_list_periods"
    case getPeriod = "periodic_get_period"
    case listPayments = "periodic_list_payments"
    case getPayment = "periodic_get_payment"
    case listTemplates = "periodic_list_templates"
    case getTemplate = "periodic_get_template"
    case searchAppleIcons = "periodic_search_apple_icons"
    case listTemplateCategories = "periodic_list_template_categories"
    case listBuiltinCategoryAssignments = "periodic_list_builtin_category_assignments"
    case prepareCreateSubscription = "periodic_prepare_create_subscription"
    case prepareCreateSubscriptionFromTemplate = "periodic_prepare_create_subscription_from_template"
    case prepareUpdateSubscription = "periodic_prepare_update_subscription"
    case prepareSetManagementState = "periodic_prepare_set_management_state"
    case prepareRenewSubscription = "periodic_prepare_renew_subscription"
    case prepareDeleteSubscriptions = "periodic_prepare_delete_subscriptions"
    case prepareCreatePeriod = "periodic_prepare_create_period"
    case prepareUpdatePeriod = "periodic_prepare_update_period"
    case prepareDeletePeriod = "periodic_prepare_delete_period"
    case prepareCreatePayment = "periodic_prepare_create_payment"
    case prepareUpdatePayment = "periodic_prepare_update_payment"
    case prepareDeletePayment = "periodic_prepare_delete_payment"
    case prepareCreateTemplate = "periodic_prepare_create_template"
    case prepareUpdateTemplate = "periodic_prepare_update_template"
    case prepareDeleteTemplate = "periodic_prepare_delete_template"
    case prepareCreateTemplateCategory = "periodic_prepare_create_template_category"
    case prepareUpdateTemplateCategory = "periodic_prepare_update_template_category"
    case prepareDeleteTemplateCategory = "periodic_prepare_delete_template_category"
    case prepareAssignBuiltinTemplateCategory = "periodic_prepare_assign_builtin_template_category"
    case prepareResetBuiltinTemplateCategory = "periodic_prepare_reset_builtin_template_category"
}

struct MCPToolContract: Sendable {
    let name: MCPToolName
    let description: String
    let requiredPermissions: Set<MCPPermission>
    let requiresFullMode: Bool
    let isDestructive: Bool

    var isReadOnly: Bool { !requiresFullMode }

    var isIdempotent: Bool {
        name != .searchAppleIcons
    }

    func isAvailable(under policy: MCPAccessPolicy) -> Bool {
        guard !requiresFullMode || policy.effectiveMode == .full else { return false }
        return requiredPermissions.isSubset(of: policy.effectivePermissions)
    }
}

enum MCPToolContracts {
    static let all: [MCPToolContract] = MCPToolName.allCases.map(contract(for:))

    static func contract(for name: MCPToolName) -> MCPToolContract {
        let readDescription: String
        let permission: Set<MCPPermission>
        let requiresFull: Bool
        let destructive: Bool

        switch name {
        case .getCapabilities:
            (readDescription, permission, requiresFull, destructive) =
                ("Return Periodic MCP capabilities and the effective global access mode.", [], false, false)
        case .getOperation:
            (readDescription, permission, requiresFull, destructive) =
                ("Return the status and receipt of one operation owned by this credential generation.", [], false, false)
        case .searchSubscriptions:
            (readDescription, permission, requiresFull, destructive) =
                ("""
                Search subscriptions by name, category or account label. Use noteQuery for notes and currencies for \
                current price codes. Filters combine with AND, values within a list with OR. Expiry is independent \
                of management state. For today's active subscriptions use managementStates=["active"] and \
                expiryStatuses=["dueToday"]. Remaining days are inclusive, negative when expired, relative to \
                referenceDate (default local today). Use isPendingRenewal for automatic renewals awaiting action.
                """, [.recordsRead], false, false)
        case .getSubscription:
            (readDescription, permission, requiresFull, destructive) =
                ("Return one subscription and authorized detail fields.", [.recordsRead], false, false)
        case .getUpcoming:
            (readDescription, permission, requiresFull, destructive) =
                ("Return subscriptions expiring within 7, 15, or 30 days.", [.recordsRead], false, false)
        case .getOverview:
            (readDescription, permission, requiresFull, destructive) =
                ("Return Periodic overview counts and per-currency forecasts.", [.recordsRead], false, false)
        case .listPeriods:
            (readDescription, permission, requiresFull, destructive) =
                ("""
                Search period history across subscriptions or by subscriptionID. Start and end ranges are inclusive. \
                Filter by billingKinds, cycleMonths, sources or hasPayment (explicit link). isCurrent tests coverage \
                on referenceDate (default local today). Sort by createdAt (default ascending) or start.
                """, [.recordsRead], false, false)
        case .getPeriod:
            (readDescription, permission, requiresFull, destructive) =
                ("Read subscription period history.", [.recordsRead], false, false)
        case .listPayments:
            (readDescription, permission, requiresFull, destructive) =
                ("""
                Search actual payments across subscriptions or by subscriptionID. query and categories match the \
                current subscription name and category. Filter by inclusive payment dates, currencies, kinds, \
                noteQuery, hasAttachments or hasPeriod (explicit link). Sort by createdAt (default ascending), \
                paymentDate or amount. Amount sorting and inclusive decimal-string bounds require one currency in currencies.
                """, [.paymentsRead], false, false)
        case .getPayment:
            (readDescription, permission, requiresFull, destructive) =
                ("Read authorized subscription payment history.", [.paymentsRead], false, false)
        case .listTemplates:
            (readDescription, permission, requiresFull, destructive) =
                ("""
                Search template names and aliases by source, effective categories or customCategoryIDs, billingKinds, \
                cycleMonths, currencies and hasPrice. Zero counts as a configured price. Includes category overrides.
                """, [.recordsRead], false, false)
        case .getTemplate:
            (readDescription, permission, requiresFull, destructive) =
                ("Read built-in and user templates.", [.recordsRead], false, false)
        case .searchAppleIcons:
            (readDescription, permission, requiresFull, destructive) =
                ("Search controlled Apple artwork candidates and issue short-lived selection tokens.", [.appleIconsSearch], true, false)
        case .listTemplateCategories, .listBuiltinCategoryAssignments:
            (readDescription, permission, requiresFull, destructive) =
                ("Read template categories and built-in category overrides.", [.recordsRead], false, false)
        case .prepareRenewSubscription:
            (readDescription, permission, requiresFull, destructive) =
                ("""
                Renew an active recurring subscription with native approval. Supply the existing expiry. \
                Manual renewals extend from that date, or start today if expired. Automatic renewals can only \
                be confirmed on or after expiry. Adds a period and linked payment and updates subscription dates.
                """, [.recordsPropose], true, false)
        case .prepareCreatePayment, .prepareUpdatePayment:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare a payment mutation for native approval in Periodic.", [.paymentsPropose], true, false)
        case .prepareDeletePayment:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare payment deletion for native approval in Periodic.", [.paymentsPropose, .destructivePropose], true, true)
        case .prepareDeleteSubscriptions, .prepareDeletePeriod,
             .prepareDeleteTemplate, .prepareDeleteTemplateCategory,
             .prepareResetBuiltinTemplateCategory:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare a destructive Periodic mutation for native approval.", [.recordsPropose, .destructivePropose], true, true)
        default:
            (readDescription, permission, requiresFull, destructive) =
                ("Prepare a Periodic mutation for native approval in the app.", [.recordsPropose], true, false)
        }

        return MCPToolContract(
            name: name,
            description: readDescription,
            requiredPermissions: permission,
            requiresFullMode: requiresFull,
            isDestructive: destructive
        )
    }
}
