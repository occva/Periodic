import Foundation

extension MCPMutationCoordinator {
    func initialPaymentArguments(_ arguments: MCPMutationArguments) throws -> MCPLinkedPaymentArguments? {
        if let record = arguments.recordInitialPayment, record != (arguments.initialPayment != nil) {
            throw MCPBusinessError(.invalidFieldValue, message: "recordInitialPayment 必须与是否提供 initialPayment 一致。")
        }
        return arguments.initialPayment
    }

    func linkedPayment(_ arguments: MCPLinkedPaymentArguments?) throws -> SubscriptionLinkedPaymentInput? {
        guard let arguments else { return nil }
        guard arguments.paymentDate <= .today else {
            throw MCPBusinessError(.invalidDate, message: "付款日期不能晚于今天。")
        }
        guard let currency = CurrencyCode(rawValue: arguments.currency) else {
            throw MCPBusinessError(.invalidMoney, message: "付款币种无效。")
        }
        let money: Money
        do {
            money = try Money.parse(arguments.amount, currency: currency)
        } catch {
            throw MCPBusinessError(.invalidMoney, message: "付款金额无效。")
        }
        return SubscriptionLinkedPaymentInput(paymentDate: arguments.paymentDate, money: money, note: arguments.note ?? "")
    }

    func linkedPaymentDetails(_ payment: SubscriptionLinkedPaymentInput?) -> [MCPPreviewDetail] {
        guard let payment else { return [] }
        return [
            MCPPreviewDetail("实付金额：\(payment.money.displayText)", requiring: [.paymentsRead]),
            MCPPreviewDetail("付款日：\(payment.paymentDate.iso8601Text)", requiring: [.paymentsRead]),
            MCPPreviewDetail("付款备注：\(payment.note.isEmpty ? "无" : payment.note)", requiring: [.paymentsRead, .notesRead])
        ]
    }

    func makeSubscriptionInput(
        _ arguments: MCPMutationArguments,
        id: UUID,
        iconURLString: String?
    ) throws -> SubscriptionCreateInput {
        let kind = try billingKind(arguments.billingKind)
        let input = SubscriptionCreateInput(
            id: id,
            name: try nonempty(arguments.name, field: "name"),
            symbolName: arguments.symbolName ?? "creditcard",
            iconResourceName: arguments.appleIconSelectionToken == nil ? arguments.iconResourceName : nil,
            iconURLString: iconURLString,
            category: try serviceCategory(arguments.category ?? ServiceCategory.other.rawValue),
            managementState: try managementState(arguments.managementState ?? ManagementState.active.rawValue),
            billingKind: kind,
            periodStart: arguments.periodStart,
            expiry: arguments.expiry,
            cycleMonths: arguments.cycleMonths,
            money: try arguments.money(),
            sharing: arguments.sharing,
            note: arguments.note ?? "",
            reminderEnabled: arguments.reminderEnabled ?? false,
            reminderAdvanceDays: arguments.reminderAdvanceDays ?? SubscriptionNotificationSchedule.defaultAdvanceDays,
            reminderMinuteOfDay: arguments.reminderMinuteOfDay ?? SubscriptionNotificationSchedule.defaultMinuteOfDay,
            automaticallyRenews: arguments.automaticallyRenews ?? false
        )
        return input
    }

    func makeUpdatedSubscriptionInput(
        _ arguments: MCPMutationArguments,
        current: SubscriptionDTO,
        iconURLString: String?
    ) throws -> SubscriptionCreateInput {
        let base = try makeSubscriptionInput(arguments, id: current.id, iconURLString: iconURLString)
        return base.replacingAssociationMetadata(
            accountLabel: current.accountLabel,
            managementURL: current.managementURL,
            associations: current.associations
        )
    }

    func subscriptionInput(
        from template: ServiceTemplateDTO,
        arguments: MCPMutationArguments,
        id: UUID,
        iconURLString: String? = nil
    ) throws -> SubscriptionCreateInput {
        let money: Money
        if arguments.amountMinor != nil || arguments.currency != nil {
            money = try arguments.money()
        } else if let suggested = template.suggestedMoney {
            money = suggested
        } else {
            throw MCPBusinessError(
                .invalidMoney,
                message: "模板没有建议金额，必须明确提供 amount 与 currency。"
            )
        }
        return SubscriptionCreateInput(
            id: id,
            name: arguments.name ?? template.name,
            symbolName: arguments.symbolName ?? template.symbolName,
            iconResourceName: arguments.appleIconSelectionToken == nil ? template.iconResourceName : nil,
            iconURLString: iconURLString ?? (arguments.appleIconSelectionToken == nil ? template.iconURLString : nil),
            category: arguments.category.flatMap(ServiceCategory.init(rawValue:)) ?? template.category,
            managementState: try managementState(arguments.managementState ?? ManagementState.active.rawValue),
            billingKind: arguments.billingKind.flatMap(BillingKind.init(rawValue:)) ?? template.suggestedBillingKind,
            periodStart: arguments.periodStart,
            expiry: arguments.expiry,
            cycleMonths: arguments.cycleMonths ?? template.suggestedCycleMonths,
            money: money,
            sharing: arguments.sharing,
            note: arguments.note ?? "",
            reminderEnabled: arguments.reminderEnabled ?? false,
            reminderAdvanceDays: arguments.reminderAdvanceDays ?? SubscriptionNotificationSchedule.defaultAdvanceDays,
            reminderMinuteOfDay: arguments.reminderMinuteOfDay ?? SubscriptionNotificationSchedule.defaultMinuteOfDay,
            automaticallyRenews: arguments.automaticallyRenews ?? false
        )
    }

    func makePeriodInput(
        _ arguments: MCPMutationArguments,
        id: UUID,
        subscriptionID: UUID
    ) throws -> SubscriptionPeriodCreateInput {
        SubscriptionPeriodCreateInput(
            id: id,
            subscriptionID: subscriptionID,
            billingKind: try billingKind(arguments.billingKind),
            cycleMonths: arguments.cycleMonths,
            start: try arguments.require(arguments.start, field: "start"),
            end: arguments.end,
            money: try arguments.optionalMoney(),
            sharing: arguments.sharing,
            note: arguments.note ?? "",
            source: .manual
        )
    }

    func makeRenewalInput(
        _ arguments: MCPMutationArguments,
        subscription: SubscriptionDTO,
        referenceDate: LocalDate = .today
    ) throws -> (preview: SubscriptionRenewalPreview, request: SubscriptionRenewalRequest) {
        let expectedExpiry = try arguments.require(arguments.expiry, field: "expiry")
        guard subscription.expiry == expectedExpiry else {
            throw MCPBusinessError(.revisionConflict, message: "订阅到期日已变化。")
        }
        let preview = try SubscriptionRenewalRule.preview(
            subscription: subscription,
            referenceDate: referenceDate,
            cycleMonths: arguments.cycleMonths,
            money: try arguments.optionalMoney()
        )
        let paymentMoney = arguments.paymentAmountMinor.map {
            Money(minorUnits: $0, currency: preview.money.currency)
        } ?? preview.defaultPaymentMoney
        let paymentDate = try arguments.require(arguments.paymentDate, field: "paymentDate")
        let paymentNote = arguments.paymentNote ?? arguments.note ?? ""
        try validatePayment(SubscriptionPaymentCreateInput(
            id: subscription.id,
            subscriptionID: subscription.id,
            periodRecordID: nil,
            kind: .renewal,
            paymentDate: paymentDate,
            money: paymentMoney,
            periodStart: preview.nextStart,
            periodEnd: preview.nextExpiry,
            note: paymentNote,
            attachmentReferences: []
        ))
        return (preview, SubscriptionRenewalRequest(
            subscriptionID: subscription.id,
            expectedRevision: try arguments.require(arguments.expectedRevision, field: "expectedRevision"),
            expectedExpiry: expectedExpiry,
            cycleMonths: preview.cycleMonths,
            quotedMoney: preview.money,
            paymentDate: paymentDate,
            paymentMoney: paymentMoney,
            paymentNote: paymentNote,
            expectedNextStart: preview.nextStart
        ))
    }

    func makePaymentInput(
        _ arguments: MCPMutationArguments,
        id: UUID,
        subscriptionID: UUID,
        existingKind: SubscriptionPaymentKind? = nil,
        attachmentReferences: [String] = []
    ) throws -> SubscriptionPaymentCreateInput {
        let kind: SubscriptionPaymentKind
        if let existingKind {
            kind = existingKind
        } else {
            kind = .manual
        }
        return SubscriptionPaymentCreateInput(
            id: id,
            subscriptionID: subscriptionID,
            periodRecordID: arguments.periodRecordID,
            kind: kind,
            paymentDate: try arguments.require(arguments.paymentDate, field: "paymentDate"),
            money: try arguments.money(),
            periodStart: arguments.periodStart,
            periodEnd: arguments.periodEnd,
            note: arguments.note ?? "",
            attachmentReferences: attachmentReferences
        )
    }

    func makeTemplateInput(
        _ arguments: MCPMutationArguments,
        id: UUID,
        expectedRevision: Int64?,
        iconURLString: String? = nil
    ) throws -> ServiceTemplateInput {
        let currencyRaw = try arguments.require(arguments.currency, field: "currency")
        guard let currency = CurrencyCode(rawValue: currencyRaw) else {
            throw MCPBusinessError(.invalidMoney, message: "currency 无效。")
        }
        return ServiceTemplateInput(
            id: id,
            expectedRevision: expectedRevision,
            name: try nonempty(arguments.name, field: "name"),
            aliases: arguments.aliases ?? [],
            category: try serviceCategory(arguments.category),
            customCategoryID: arguments.customCategoryID,
            symbolName: arguments.symbolName ?? "creditcard",
            iconResourceName: arguments.appleIconSelectionToken == nil ? arguments.iconResourceName : nil,
            iconURLString: iconURLString,
            suggestedBillingKind: try billingKind(arguments.billingKind),
            suggestedCycleMonths: arguments.cycleMonths,
            suggestedMoney: try arguments.optionalMoney(),
            currency: currency
        )
    }

    func validateSubscription(_ input: SubscriptionCreateInput) throws {
        do {
            try input.validateBusinessRules()
        } catch let error as SubscriptionInputValidationError {
            switch error {
            case .invalidAmount:
                throw MCPBusinessError(.invalidMoney, message: error.localizedDescription)
            case .invalidDateRange:
                throw MCPBusinessError(.invalidDate, message: error.localizedDescription)
            case .emptyName, .invalidCycle:
                throw MCPBusinessError(.invalidFieldValue, message: error.localizedDescription)
            }
        } catch {
            throw MCPBusinessError(.invalidFieldValue, message: error.localizedDescription)
        }
    }

    func validatePeriod(_ input: SubscriptionPeriodCreateInput) throws {
        guard let end = input.end, input.start <= end else {
            throw MCPBusinessError(.invalidDate, message: "周期结束日不能为空或早于开始日。")
        }
        switch input.billingKind {
        case .recurring:
            guard let cycle = input.cycleMonths, BillingCycle(rawValue: cycle) != nil else {
                throw MCPBusinessError(.invalidFieldValue, message: "周期记录缺少有效周期月数。")
            }
        case .lifetime:
            guard input.cycleMonths == nil else {
                throw MCPBusinessError(.invalidFieldValue, message: "终生周期不能设置周期月数。")
            }
        }
        if let money = input.money, money.minorUnits < 0 {
            throw MCPBusinessError(.invalidMoney, message: "周期报价不能为负数。")
        }
        if let sharing = input.sharing {
            guard let money = input.money else {
                throw MCPBusinessError(.invalidMoney, message: "拼车周期必须有报价。")
            }
            try sharing.validate(myMoney: money)
        }
    }

    func validatePayment(_ input: SubscriptionPaymentCreateInput) throws {
        guard input.paymentDate <= .today else {
            throw MCPBusinessError(.invalidDate, message: "付款日期不能晚于今天。")
        }
        guard input.money.minorUnits >= 0 else {
            throw MCPBusinessError(.invalidMoney, message: "付款金额不能为负数。")
        }
        let hasValidPeriod = input.periodStart.map({ start in
            input.periodEnd.map { start <= $0 } ?? false
        }) ?? true
        guard (input.periodStart == nil) == (input.periodEnd == nil), hasValidPeriod else {
            throw MCPBusinessError(.relationshipInvalid, message: "付款覆盖周期无效。")
        }
        if input.kind == .renewal, input.periodStart == nil {
            throw MCPBusinessError(.relationshipInvalid, message: "续费付款必须设置覆盖周期。")
        }
    }

    func validateTemplate(_ input: ServiceTemplateInput) throws {
        guard !input.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPBusinessError(.invalidFieldValue, message: "模板名称不能为空。")
        }
        if input.suggestedBillingKind == .recurring,
           let cycle = input.suggestedCycleMonths,
           BillingCycle(rawValue: cycle) == nil {
            throw MCPBusinessError(.invalidFieldValue, message: "模板周期月数无效。")
        }
        if input.suggestedBillingKind == .lifetime, input.suggestedCycleMonths != nil {
            throw MCPBusinessError(.invalidFieldValue, message: "终生模板不能设置周期月数。")
        }
    }

    func categoryAssignment(_ arguments: MCPMutationArguments) throws -> TemplateCategoryAssignment {
        if let customID = arguments.customCategoryID {
            return .custom(customID)
        }
        return .builtin(try serviceCategory(arguments.category))
    }

    func billingKind(_ raw: String?) throws -> BillingKind {
        guard let raw, let value = BillingKind(rawValue: raw) else {
            throw MCPBusinessError(.invalidFieldValue, message: "billingKind 无效。")
        }
        return value
    }

    func managementState(_ raw: String?) throws -> ManagementState {
        guard let raw, let value = ManagementState(rawValue: raw) else {
            throw MCPBusinessError(.invalidFieldValue, message: "managementState 无效。")
        }
        return value
    }

    func serviceCategory(_ raw: String?) throws -> ServiceCategory {
        guard let raw, let value = ServiceCategory(rawValue: raw) else {
            throw MCPBusinessError(.invalidFieldValue, message: "category 无效。")
        }
        return value
    }

    func nonempty(_ value: String?, field: String) throws -> String {
        guard let value else {
            throw MCPBusinessError(.invalidFieldValue, message: "缺少必填字段 \(field)。")
        }
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else {
            throw MCPBusinessError(.invalidFieldValue, message: "\(field) 不能为空。")
        }
        return result
    }

    func subscriptionDetails(
        _ input: SubscriptionCreateInput,
        coverage: SubscriptionCoverage? = nil
    ) -> [MCPPreviewDetail] {
        let reminder = reminderDescription(
            enabled: input.reminderEnabled,
            advanceDays: input.reminderAdvanceDays,
            minuteOfDay: input.reminderMinuteOfDay
        )
        let icon = iconDescription(
            resourceName: input.iconResourceName,
            urlString: input.iconURLString
        )
        return [
            "名称：\(input.name)",
            "分类：\(input.category.title)",
            "类型：\(input.billingKind.title)",
            "周期月数：\(input.cycleMonths.map(String.init) ?? "无")",
            "金额：\(input.money.displayText)",
            "状态：\(input.managementState.title)",
            "开始日：\((coverage?.start ?? input.periodStart)?.iso8601Text ?? "无")",
            "到期日：\((coverage?.end ?? input.expiry)?.iso8601Text ?? "无")",
            "拼车：\(sharingDescription(input.sharing))",
            "提醒：\(reminder)",
            "自动续费确认：\(input.automaticallyRenews ? "开启" : "关闭")",
            "图标：\(icon)",
            MCPPreviewDetail("备注：\(input.note.isEmpty ? "无" : input.note)", requiring: [.notesRead]),
            MCPPreviewDetail("账号标识：\(input.accountLabel ?? "无")", requiring: [.notesRead]),
            MCPPreviewDetail("管理网址：\(input.managementURL?.rawValue ?? "无")", requiring: [.notesRead]),
            "子订阅：\(associationDescription(input.associations))"
        ]
    }

    func subscriptionDetails(_ value: SubscriptionDTO) -> [MCPPreviewDetail] {
        let reminder = reminderDescription(
            enabled: value.reminderEnabled,
            advanceDays: value.reminderAdvanceDays,
            minuteOfDay: value.reminderMinuteOfDay
        )
        let icon = iconDescription(
            resourceName: value.iconResourceName,
            urlString: value.iconURLString
        )
        return [
            "名称：\(value.name)",
            "分类：\(value.category.title)",
            "类型：\(value.billingKind.title)",
            "周期月数：\(value.cycleMonths.map(String.init) ?? "无")",
            "金额：\(value.money.displayText)",
            "状态：\(value.managementState.title)",
            "开始日：\(value.periodStart?.iso8601Text ?? "无")",
            "到期日：\(value.expiry?.iso8601Text ?? "无")",
            "拼车：\(sharingDescription(value.sharing))",
            "提醒：\(reminder)",
            "自动续费确认：\(value.automaticallyRenews ? "开启" : "关闭")",
            "图标：\(icon)",
            MCPPreviewDetail("备注：\(value.note.isEmpty ? "无" : value.note)", requiring: [.notesRead]),
            MCPPreviewDetail("账号标识：\(value.accountLabel ?? "无")", requiring: [.notesRead]),
            MCPPreviewDetail("管理网址：\(value.managementURL?.rawValue ?? "无")", requiring: [.notesRead]),
            "子订阅：\(associationDescription(value.associations))"
        ]
    }

    private func associationDescription(_ plan: SubscriptionAssociationPlan?) -> String {
        guard let plan else { return "无" }
        return plan.childSubscriptionIDs.map(\.uuidString).joined(separator: "、")
    }

    func periodDetails(_ input: SubscriptionPeriodCreateInput) -> [MCPPreviewDetail] {
        [
            "类型：\(input.billingKind.title)",
            "周期月数：\(input.cycleMonths.map(String.init) ?? "无")",
            "开始日：\(input.start.iso8601Text)",
            "结束日：\(input.end?.iso8601Text ?? "无")",
            "报价：\(input.money?.displayText ?? "未知")",
            "拼车快照：\(sharingDescription(input.sharing))",
            MCPPreviewDetail("备注：\(input.note.isEmpty ? "无" : input.note)", requiring: [.notesRead])
        ]
    }

    func periodDetails(_ value: SubscriptionPeriodDTO) -> [MCPPreviewDetail] {
        [
            "类型：\(value.billingKind.title)",
            "周期月数：\(value.cycleMonths.map(String.init) ?? "无")",
            "开始日：\(value.start.iso8601Text)",
            "结束日：\(value.end?.iso8601Text ?? "无")",
            "报价：\(value.money?.displayText ?? "未知")",
            "拼车快照：\(sharingDescription(value.sharing))",
            "来源：\(value.source.rawValue)",
            MCPPreviewDetail("备注：\(value.note.isEmpty ? "无" : value.note)", requiring: [.notesRead])
        ]
    }

    func paymentDetails(_ input: SubscriptionPaymentCreateInput) -> [MCPPreviewDetail] {
        [
            MCPPreviewDetail("类型：\(input.kind.rawValue)", requiring: [.paymentsRead]),
            MCPPreviewDetail("付款日：\(input.paymentDate.iso8601Text)", requiring: [.paymentsRead]),
            MCPPreviewDetail("金额：\(input.money.displayText)", requiring: [.paymentsRead]),
            MCPPreviewDetail("关联周期：\(input.periodRecordID?.uuidString ?? "无")", requiring: [.paymentsRead]),
            MCPPreviewDetail("覆盖开始：\(input.periodStart?.iso8601Text ?? "无")", requiring: [.paymentsRead]),
            MCPPreviewDetail("覆盖结束：\(input.periodEnd?.iso8601Text ?? "无")", requiring: [.paymentsRead]),
            MCPPreviewDetail("附件：\(input.attachmentReferences.count) 个", requiring: [.paymentsRead]),
            MCPPreviewDetail("备注：\(input.note.isEmpty ? "无" : input.note)", requiring: [.paymentsRead, .notesRead])
        ]
    }

    func paymentDetails(_ value: SubscriptionPaymentDTO) -> [MCPPreviewDetail] {
        [
            MCPPreviewDetail("类型：\(value.kind.rawValue)", requiring: [.paymentsRead]),
            MCPPreviewDetail("付款日：\(value.paymentDate.iso8601Text)", requiring: [.paymentsRead]),
            MCPPreviewDetail("金额：\(value.money.displayText)", requiring: [.paymentsRead]),
            MCPPreviewDetail("关联周期：\(value.periodRecordID?.uuidString ?? "无")", requiring: [.paymentsRead]),
            MCPPreviewDetail("覆盖开始：\(value.periodStart?.iso8601Text ?? "无")", requiring: [.paymentsRead]),
            MCPPreviewDetail("覆盖结束：\(value.periodEnd?.iso8601Text ?? "无")", requiring: [.paymentsRead]),
            MCPPreviewDetail("附件：\(value.attachmentReferences.count) 个", requiring: [.paymentsRead]),
            MCPPreviewDetail("备注：\(value.note.isEmpty ? "无" : value.note)", requiring: [.paymentsRead, .notesRead])
        ]
    }

    func templateDetails(_ input: ServiceTemplateInput) -> [MCPPreviewDetail] {
        let icon = iconDescription(
            resourceName: input.iconResourceName,
            urlString: input.iconURLString
        )
        return [
            "名称：\(input.name)",
            "别名：\(input.aliases.isEmpty ? "无" : input.aliases.joined(separator: "、"))",
            "分类：\(input.category.title)",
            "类型：\(input.suggestedBillingKind.title)",
            "周期月数：\(input.suggestedCycleMonths.map(String.init) ?? "无")",
            "建议金额：\(input.suggestedMoney?.displayText ?? "未知")",
            "币种：\(input.currency.rawValue)",
            "图标：\(icon)"
        ]
    }

    func templateDetails(_ value: ServiceTemplateDTO) -> [MCPPreviewDetail] {
        let icon = iconDescription(
            resourceName: value.iconResourceName,
            urlString: value.iconURLString
        )
        return [
            "名称：\(value.name)",
            "别名：\(value.aliases.isEmpty ? "无" : value.aliases.joined(separator: "、"))",
            "分类：\(value.category.title)",
            "类型：\(value.suggestedBillingKind.title)",
            "周期月数：\(value.suggestedCycleMonths.map(String.init) ?? "无")",
            "建议金额：\(value.suggestedMoney?.displayText ?? "未知")",
            "币种：\(value.currency.rawValue)",
            "图标：\(icon)"
        ]
    }

    private func sharingDescription(_ value: SubscriptionSharingPlan?) -> String {
        guard let value else { return "无" }
        return "\(value.role.rawValue)，\(value.members.count) 位成员"
    }

    private func reminderDescription(
        enabled: Bool,
        advanceDays: [Int],
        minuteOfDay: Int
    ) -> String {
        guard enabled else { return "关闭" }
        let hour = minuteOfDay / 60
        let minute = minuteOfDay % 60
        return "开启，提前 \(advanceDays.map(String.init).joined(separator: "、")) 天，\(String(format: "%02d:%02d", hour, minute))"
    }

    private func iconDescription(
        resourceName: String?,
        urlString: String?
    ) -> String {
        if resourceName != nil { return "内置图标" }
        if urlString != nil { return "自定义图标" }
        return "默认图标"
    }
}
