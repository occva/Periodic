import Foundation

extension MCPMutationCoordinator {
    func validateAndDescribe(
        tool: MCPToolName,
        arguments: MCPMutationArguments,
        context: MCPAccessContext,
        expectedSourceRevision: Int64? = nil
    ) async throws -> MCPMutationPlan {
        if let minuteOfDay = arguments.reminderMinuteOfDay,
           !(0...1439).contains(minuteOfDay) {
            throw MCPBusinessError(
                .invalidFieldValue,
                message: "reminderMinuteOfDay 必须在 0...1439。"
            )
        }
        if let advanceDays = arguments.reminderAdvanceDays,
           advanceDays.contains(where: { $0 < 0 }) {
            throw MCPBusinessError(
                .invalidFieldValue,
                message: "reminderAdvanceDays 不能包含负数。"
            )
        }
        if let token = arguments.appleIconSelectionToken {
            try await services.mcpQueries.validateAppleIconToken(token, credentialID: context.credential.id)
        }

        switch tool {
        case .prepareCreateSubscription:
            let input = try makeSubscriptionInput(arguments, id: UUID(), iconURLString: nil)
            try validateSubscription(input)
            let payment = try authorizedLinkedPayment(initialPaymentArguments(arguments), context: context)
            return MCPMutationPlan(
                summary: "创建订阅“\(input.name)”",
                afterDetails: applyingIconIntent(
                    to: subscriptionDetails(input),
                    arguments: arguments
                ) + linkedPaymentDetails(payment),
                impactDetails: subscriptionCreationImpacts(input, arguments: arguments)
                    + linkedPaymentImpact(payment, initial: true),
                warnings: subscriptionNormalizationWarnings(arguments, input: input),
                sourceRevision: nil
            )
        case .prepareCreateSubscriptionFromTemplate:
            let template = try await template(key: try arguments.require(arguments.templateKey, field: "templateKey"))
            if let expectedSourceRevision, template.revision != expectedSourceRevision {
                throw MCPBusinessError(.revisionConflict, message: "来源模板已变化，请重新发起提案。")
            }
            let input = try subscriptionInput(from: template, arguments: arguments, id: UUID())
            try validateSubscription(input)
            let payment = try authorizedLinkedPayment(initialPaymentArguments(arguments), context: context)
            return MCPMutationPlan(
                summary: "从模板创建订阅“\(input.name)”",
                afterDetails: applyingIconIntent(
                    to: subscriptionDetails(input),
                    arguments: arguments
                ) + linkedPaymentDetails(payment),
                impactDetails: ["来源模板：\(template.name)"]
                    + subscriptionCreationImpacts(input, arguments: arguments)
                    + linkedPaymentImpact(payment, initial: true),
                warnings: subscriptionNormalizationWarnings(arguments, input: input),
                sourceRevision: template.revision
            )
        case .prepareUpdateSubscription:
            let id = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
            let expected = try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            let current = try await subscription(id: id)
            try requireRevision(current.subscription.revision, expected: expected)
            let input = try makeUpdatedSubscriptionInput(
                arguments,
                current: current.subscription,
                iconURLString: current.subscription.iconURLString
            )
            try validateSubscription(input)
            let coverage = arguments.historyPolicy == "appendPeriodRecord" && input.billingKind == .recurring
                ? current.extendedCoverage(start: input.periodStart, end: input.expiry) : nil
            return MCPMutationPlan(
                summary: "更新订阅“\(current.subscription.name)”",
                beforeDetails: subscriptionDetails(current.subscription),
                afterDetails: applyingIconIntent(
                    to: subscriptionDetails(input, coverage: coverage),
                    arguments: arguments
                ),
                impactDetails: [
                    arguments.historyPolicy == "appendPeriodRecord"
                        ? "更新当前设置，并追加一条周期记录。"
                        : "仅更新当前设置，不新增周期记录。"
                ] + iconChangeImpacts(arguments),
                warnings: subscriptionNormalizationWarnings(arguments, input: input),
                sourceRevision: nil
            )
        case .prepareSetManagementState:
            let current = try await checkedSubscription(arguments)
            let state = try managementState(arguments.managementState)
            return MCPMutationPlan(
                summary: "将订阅“\(current.name)”设为\(state.title)",
                beforeDetails: ["管理状态：\(current.managementState.title)"],
                afterDetails: ["管理状态：\(state.title)"],
                impactDetails: state == .inactive && current.automaticallyRenews
                    ? ["自动续费确认将关闭，相关通知会重新核对。"]
                    : ["相关通知会重新核对。"],
                sourceRevision: nil
            )
        case .prepareRenewSubscription:
            let current = try await checkedSubscription(arguments)
            let (preview, request) = try makeRenewalInput(arguments, subscription: current)
            return MCPMutationPlan(
                summary: "确认续费“\(current.name)”",
                beforeDetails: [
                    "当前到期日：\(current.expiry?.iso8601Text ?? "无")",
                    "当前金额：\(current.money.displayText)"
                ],
                afterDetails: [
                    "新周期：\(preview.nextStart.iso8601Text) 至 \(preview.nextExpiry.iso8601Text)",
                    "报价：\(preview.money.displayText)",
                    MCPPreviewDetail("实付金额：\(request.paymentMoney.displayText)", requiring: [.paymentsRead]),
                    MCPPreviewDetail("付款日：\(request.paymentDate.iso8601Text)", requiring: [.paymentsRead]),
                    MCPPreviewDetail(
                        "付款备注：\(request.paymentNote.isEmpty ? "无" : request.paymentNote)",
                        requiring: [.paymentsRead, .notesRead]
                    )
                ],
                impactDetails: [
                    "将更新当前订阅日期。",
                    "将创建一条 renewal 周期记录和一条 renewal 付款记录。"
                ],
                sourceRevision: nil,
                renewalRequest: request
            )
        case .prepareDeleteSubscriptions:
            let targets = try await deletionTargets(arguments)
            let preview = try await services.subscriptionMutations.previewDeletion(targets)
            var snapshots: [SubscriptionDetailSnapshot] = []
            snapshots.reserveCapacity(targets.count)
            for target in targets {
                snapshots.append(
                    try await services.automationQueries.subscription(id: target.id)
                )
            }
            let attachmentCount = snapshots.reduce(0) {
                $0 + $1.payments.reduce(0) { $0 + $1.attachmentReferences.count }
            }
            let customIconCount = snapshots.count { $0.subscription.iconURLString != nil }
            let sharingCount = snapshots.count { $0.subscription.sharing != nil }
            return MCPMutationPlan(
                summary: "删除 \(preview.subscriptionCount) 条订阅",
                beforeDetails: snapshots.map {
                    "\($0.subscription.name)（\($0.subscription.id.uuidString.prefix(8))）"
                },
                impactDetails: [
                    "周期记录：\(preview.periodCount)",
                    "付款记录：\(preview.paymentCount)",
                    "付款附件：\(attachmentCount)",
                    "拼车配置：\(sharingCount)",
                    "自定义图标候选：\(customIconCount)",
                    "相关通知将取消，本地资源会按引用关系清理。"
                ],
                warnings: ["此操作不可撤销。"],
                sourceRevision: nil
            )
        case .prepareCreatePeriod:
            let current = try await checkedDetail(arguments, expectedField: .expectedSubscriptionRevision)
            let input = try makePeriodInput(arguments, id: UUID(), subscriptionID: current.subscription.id)
            try validatePeriod(input)
            let payment = try authorizedLinkedPayment(arguments.payment, context: context)
            var impacts = ["父订阅 revision 将更新。"]
            if input.billingKind == .recurring,
               let coverage = current.extendedCoverage(start: input.start, end: input.end) {
                impacts.append("订阅有效期将更新为 \(coverage.start.iso8601Text) 至 \(coverage.end.iso8601Text)。")
            }
            return MCPMutationPlan(
                summary: "为“\(current.subscription.name)”新增周期",
                afterDetails: periodDetails(input) + linkedPaymentDetails(payment),
                impactDetails: impacts + linkedPaymentImpact(payment, initial: false),
                sourceRevision: nil
            )
        case .prepareUpdatePeriod, .prepareDeletePeriod:
            let subscription = try await checkedSubscription(arguments, expectedField: .expectedSubscriptionRevision)
            let period = try await checkedPeriod(arguments, subscriptionID: subscription.id)
            if tool == .prepareDeletePeriod {
                let linkedPaymentCount = try await services.automationQueries
                    .payments(subscriptionID: subscription.id)
                    .count { $0.periodRecordID == period.id }
                return MCPMutationPlan(
                    summary: "删除“\(subscription.name)”的周期记录",
                    beforeDetails: periodDetails(period),
                    impactDetails: [
                        "关联付款：\(linkedPaymentCount) 条；只解除周期关联，付款记录保留。",
                        "父订阅 revision 将更新。"
                    ],
                    warnings: ["此操作不可撤销。"],
                    sourceRevision: nil
                )
            }
            let input = try makePeriodInput(arguments, id: period.id, subscriptionID: subscription.id)
            try validatePeriod(input)
            return MCPMutationPlan(
                summary: "更新“\(subscription.name)”的周期记录",
                beforeDetails: periodDetails(period),
                afterDetails: periodDetails(input),
                impactDetails: ["不会修改付款快照或当前订阅设置；父订阅 revision 将更新。"],
                sourceRevision: nil
            )
        case .prepareCreatePayment:
            let subscription = try await checkedSubscription(arguments, expectedField: .expectedSubscriptionRevision)
            let input = try makePaymentInput(arguments, id: UUID(), subscriptionID: subscription.id)
            try validatePayment(input)
            return MCPMutationPlan(
                summary: "为“\(subscription.name)”新增付款",
                afterDetails: paymentDetails(input),
                impactDetails: [
                    "付款来源固定为 manual，不会伪造首次付款或续费。",
                    "不会修改当前订阅日期；父订阅 revision 将更新。"
                ],
                sourceRevision: nil
            )
        case .prepareUpdatePayment, .prepareDeletePayment:
            let subscription = try await checkedSubscription(arguments, expectedField: .expectedSubscriptionRevision)
            let payment = try await checkedPayment(arguments, subscriptionID: subscription.id)
            if tool == .prepareDeletePayment {
                return MCPMutationPlan(
                    summary: "删除“\(subscription.name)”的付款记录",
                    beforeDetails: paymentDetails(payment),
                    impactDetails: [
                        "将清理不再被引用的 \(payment.attachmentReferences.count) 个附件。",
                        "不会删除周期或修改当前订阅日期；父订阅 revision 将更新。"
                    ],
                    warnings: ["此操作不可撤销。"],
                    sourceRevision: nil
                )
            }
            let input = try makePaymentInput(
                arguments,
                id: payment.id,
                subscriptionID: subscription.id,
                existingKind: payment.kind,
                attachmentReferences: payment.attachmentReferences
            )
            try validatePayment(input)
            return MCPMutationPlan(
                summary: "更新“\(subscription.name)”的付款记录",
                beforeDetails: paymentDetails(payment),
                afterDetails: paymentDetails(input),
                impactDetails: [
                    "付款类型保持为 \(payment.kind.rawValue)，不能改写为首次付款或续费。",
                    "不会修改当前订阅日期；父订阅 revision 将更新。"
                ],
                sourceRevision: nil
            )
        case .prepareCreateTemplate:
            let input = try makeTemplateInput(arguments, id: UUID(), expectedRevision: nil)
            try validateTemplate(input)
            return MCPMutationPlan(
                summary: "创建模板“\(input.name)”",
                afterDetails: applyingIconIntent(
                    to: templateDetails(input),
                    arguments: arguments
                ),
                sourceRevision: nil
            )
        case .prepareUpdateTemplate:
            let id = try arguments.require(arguments.templateID, field: "templateID")
            let expected = try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            let current = try await userTemplate(id: id)
            try requireRevision(current.revision, expected: expected)
            let input = try makeTemplateInput(arguments, id: id, expectedRevision: expected)
            try validateTemplate(input)
            return MCPMutationPlan(
                summary: "更新模板“\(current.name)”",
                beforeDetails: templateDetails(current),
                afterDetails: applyingIconIntent(
                    to: templateDetails(input),
                    arguments: arguments
                ),
                impactDetails: iconChangeImpacts(arguments),
                sourceRevision: nil
            )
        case .prepareDeleteTemplate:
            let id = try arguments.require(arguments.templateID, field: "templateID")
            let expected = try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            let current = try await userTemplate(id: id)
            try requireRevision(current.revision, expected: expected)
            return MCPMutationPlan(
                summary: "删除模板“\(current.name)”",
                beforeDetails: templateDetails(current),
                impactDetails: ["不会修改已经从此模板创建的订阅。"],
                warnings: ["此操作不可撤销。"],
                sourceRevision: nil
            )
        case .prepareCreateTemplateCategory:
            let name = try nonempty(arguments.name, field: "name")
            return MCPMutationPlan(
                summary: "创建模板分类“\(name)”",
                afterDetails: ["名称：\(name)"],
                sourceRevision: nil
            )
        case .prepareUpdateTemplateCategory, .prepareDeleteTemplateCategory:
            let id = try arguments.require(arguments.categoryID, field: "categoryID")
            let expected = try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            guard let current = try await services.automationQueries.categories().first(where: { $0.id == id }) else {
                throw MCPBusinessError(.entityNotFound, message: "模板分类不存在。")
            }
            try requireRevision(current.revision, expected: expected)
            if tool == .prepareDeleteTemplateCategory {
                let impact = try await services.templateMutations.categoryDeletionImpact(id: id)
                return MCPMutationPlan(
                    summary: "删除模板分类“\(current.name)”",
                    beforeDetails: ["名称：\(current.name)"],
                    impactDetails: [
                        "自建模板回到“其他”：\(impact.templateRevisions.count) 个",
                        "内置模板分类覆盖回到“其他”：\(impact.builtinAssignmentRevisions.count) 个"
                    ],
                    warnings: ["此操作不可撤销。"],
                    sourceRevision: nil,
                    categoryDeletionImpact: impact
                )
            }
            let name = try nonempty(arguments.name, field: "name")
            return MCPMutationPlan(
                summary: "更新模板分类“\(current.name)”",
                beforeDetails: ["名称：\(current.name)"],
                afterDetails: ["名称：\(name)"],
                sourceRevision: nil
            )
        case .prepareAssignBuiltinTemplateCategory:
            let key = try arguments.require(arguments.templateKey, field: "templateKey")
            _ = try await builtinTemplate(key: key)
            let assignment = try categoryAssignment(arguments)
            let existing = try await services.automationQueries.builtinAssignments()
                .first { $0.templateKey == key }
            if let expected = arguments.expectedRevision {
                try requireRevision(existing?.revision, expected: expected)
            } else if existing != nil {
                throw MCPBusinessError(.revisionConflict, message: "内置模板分类覆盖已存在。")
            }
            return MCPMutationPlan(
                summary: "设置内置模板分类",
                beforeDetails: existing.map {
                    ["模板：\(key)", "分类：\(categoryAssignmentDescription($0.assignment))"]
                } ?? ["模板：\(key)", "分类：未覆盖"],
                afterDetails: ["模板：\(key)", "分类：\(categoryAssignmentDescription(assignment))"],
                sourceRevision: nil
            )
        case .prepareResetBuiltinTemplateCategory:
            let key = try arguments.require(arguments.templateKey, field: "templateKey")
            let expected = try arguments.require(arguments.expectedRevision, field: "expectedRevision")
            guard let existing = try await services.automationQueries.builtinAssignments()
                .first(where: { $0.templateKey == key }) else {
                throw MCPBusinessError(.entityNotFound, message: "内置模板没有分类覆盖。")
            }
            try requireRevision(existing.revision, expected: expected)
            return MCPMutationPlan(
                summary: "重置内置模板分类",
                beforeDetails: ["模板：\(key)", "分类：\(categoryAssignmentDescription(existing.assignment))"],
                afterDetails: ["恢复内置分类"],
                sourceRevision: nil
            )
        default:
            throw MCPBusinessError(.toolNotAllowed, message: "此工具不是写提案工具。")
        }
    }

    private enum SubscriptionRevisionField {
        case expectedRevision
        case expectedSubscriptionRevision
    }

    private func checkedSubscription(
        _ arguments: MCPMutationArguments,
        expectedField: SubscriptionRevisionField = .expectedRevision
    ) async throws -> SubscriptionDTO {
        try await checkedDetail(arguments, expectedField: expectedField).subscription
    }

    private func checkedDetail(
        _ arguments: MCPMutationArguments,
        expectedField: SubscriptionRevisionField
    ) async throws -> SubscriptionDetailSnapshot {
        let id = try arguments.require(arguments.subscriptionID, field: "subscriptionID")
        let expected: Int64 = try arguments.require(
            expectedField == .expectedRevision
                ? arguments.expectedRevision
                : arguments.expectedSubscriptionRevision,
            field: expectedField == .expectedRevision ? "expectedRevision" : "expectedSubscriptionRevision"
        )
        let current = try await subscription(id: id)
        try requireRevision(current.subscription.revision, expected: expected)
        return current
    }

    private func checkedPeriod(
        _ arguments: MCPMutationArguments,
        subscriptionID: UUID
    ) async throws -> SubscriptionPeriodDTO {
        let id = try arguments.require(arguments.periodID, field: "periodID")
        let expected = try arguments.require(arguments.expectedPeriodRevision, field: "expectedPeriodRevision")
        guard let period = try await services.automationQueries.periods(subscriptionID: subscriptionID)
            .first(where: { $0.id == id }) else {
            throw MCPBusinessError(.entityNotFound, message: "周期记录不存在。")
        }
        try requireRevision(period.revision, expected: expected)
        return period
    }

    private func checkedPayment(
        _ arguments: MCPMutationArguments,
        subscriptionID: UUID
    ) async throws -> SubscriptionPaymentDTO {
        let id = try arguments.require(arguments.paymentID, field: "paymentID")
        let expected = try arguments.require(arguments.expectedPaymentRevision, field: "expectedPaymentRevision")
        guard let payment = try await services.automationQueries.payments(subscriptionID: subscriptionID)
            .first(where: { $0.id == id }) else {
            throw MCPBusinessError(.entityNotFound, message: "付款记录不存在。")
        }
        try requireRevision(payment.revision, expected: expected)
        return payment
    }

    private func deletionTargets(_ arguments: MCPMutationArguments) async throws -> [SubscriptionMutationTarget] {
        let ids = try arguments.require(arguments.subscriptionIDs, field: "subscriptionIDs")
        let revisions = try arguments.require(arguments.expectedRevisions, field: "expectedRevisions")
        guard !ids.isEmpty else {
            throw MCPBusinessError(.invalidFieldValue, message: "至少需要一个订阅 ID。")
        }
        guard ids.count <= 100 else {
            throw MCPBusinessError(.invalidFieldValue, message: "单次最多删除 100 条订阅。")
        }
        var targets: [SubscriptionMutationTarget] = []
        targets.reserveCapacity(ids.count)
        for id in ids {
            guard let expected = revisions[id.uuidString] else {
                throw MCPBusinessError(.invalidFieldValue, message: "缺少订阅 \(id) 的 expectedRevision。")
            }
            let current = try await subscription(id: id).subscription
            try requireRevision(current.revision, expected: expected)
            targets.append(SubscriptionMutationTarget(id: id, expectedRevision: expected))
        }
        return targets
    }

    private func subscription(id: UUID) async throws -> SubscriptionDetailSnapshot {
        try await services.automationQueries.subscription(id: id)
    }

    private func template(key: String) async throws -> ServiceTemplateDTO {
        guard let value = try await services.automationQueries.templates().templates.first(where: { $0.key.stableID == key }) else {
            throw MCPBusinessError(.entityNotFound, message: "模板不存在。")
        }
        return value
    }

    private func builtinTemplate(key: String) async throws -> ServiceTemplateDTO {
        let value = try await template(key: key)
        guard value.source == .builtin else {
            throw MCPBusinessError(.invalidFieldValue, message: "templateKey 不是内置模板。")
        }
        return value
    }

    private func userTemplate(id: UUID) async throws -> ServiceTemplateDTO {
        let value = try await template(key: "user.\(id.uuidString)")
        guard value.source == .user else {
            throw MCPBusinessError(.invalidFieldValue, message: "只能修改用户模板。")
        }
        return value
    }

    private func requireRevision(_ actual: Int64?, expected: Int64) throws {
        guard actual == expected else {
            throw MCPBusinessError(.revisionConflict, message: "记录 revision 已变化，请重新读取。")
        }
    }

    private func authorizedLinkedPayment(
        _ arguments: MCPLinkedPaymentArguments?, context: MCPAccessContext
    ) throws -> SubscriptionLinkedPaymentInput? {
        if arguments != nil, !context.policy.allows(.paymentsPropose) {
            throw MCPBusinessError(.sensitiveScopeDenied, message: "当前全局模式不允许登记付款提案。")
        }
        return try linkedPayment(arguments)
    }

    private func linkedPaymentImpact(_ payment: SubscriptionLinkedPaymentInput?, initial: Bool) -> [String] {
        guard payment != nil else { return [] }
        return [initial ? "确认后同事务登记首次付款。" : "确认后同事务登记付款并关联本次周期。"]
    }

    private func subscriptionCreationImpacts(
        _ input: SubscriptionCreateInput,
        arguments: MCPMutationArguments
    ) -> [String] {
        var impacts: [String] = []
        if input.billingKind == .lifetime
            || (input.periodStart != nil && input.expiry != nil) {
            impacts.append("确认后会同时创建 initial 周期记录。")
        } else {
            impacts.append("当前日期不完整，不会创建 initial 周期记录。")
        }
        impacts.append(contentsOf: iconChangeImpacts(arguments))
        return impacts
    }

    private func subscriptionNormalizationWarnings(
        _ arguments: MCPMutationArguments,
        input: SubscriptionCreateInput
    ) -> [String] {
        guard input.billingKind == .lifetime else { return [] }
        var fields: [String] = []
        if arguments.expiry != nil { fields.append("到期日") }
        if arguments.cycleMonths != nil { fields.append("周期月数") }
        if arguments.reminderEnabled == true { fields.append("提醒") }
        if arguments.automaticallyRenews == true { fields.append("自动续费确认") }
        guard !fields.isEmpty else { return [] }
        return ["终生项目不支持\(fields.joined(separator: "、"))，这些字段将被清空或关闭。"]
    }

    private func iconChangeImpacts(_ arguments: MCPMutationArguments) -> [String] {
        if arguments.removeIcon == true {
            return ["自定义图标将移除，并回退到默认图标。"]
        }
        if arguments.appleIconSelectionToken != nil {
            return ["将使用用户已选择的 Apple 图标；下载或校验失败时不会提交数据库变更。"]
        }
        return []
    }

    private func applyingIconIntent(
        to details: [MCPPreviewDetail],
        arguments: MCPMutationArguments
    ) -> [MCPPreviewDetail] {
        let replacement: MCPPreviewDetail?
        if arguments.removeIcon == true {
            replacement = "图标：默认图标"
        } else if arguments.appleIconSelectionToken != nil {
            replacement = "图标：已选择 Apple 图标"
        } else {
            replacement = nil
        }
        guard let replacement else { return details }
        return details.map { $0.text.hasPrefix("图标：") ? replacement : $0 }
    }

    private func categoryAssignmentDescription(_ assignment: TemplateCategoryAssignment) -> String {
        switch assignment {
        case .builtin(let category): category.title
        case .custom(let id): "自定义分类（\(id.uuidString)）"
        }
    }
}
