import SwiftUI

struct SubscriptionEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppServices.self) private var services
    @AppStorage(PreferenceKey.selectedCurrencies) private var selectedCurrenciesRaw = ""

    let subscription: SubscriptionDTO?
    let duplicate: SubscriptionDTO?
    let preset: SubscriptionTemplatePreset?
    private let initialNotificationSchedule: SubscriptionNotificationSchedule
    let availableSubscriptions: [SubscriptionDTO]
    private let initiallyShowsAccessMetadataInline: Bool
    let onSave: @MainActor (
        SubscriptionCreateInput,
        SubscriptionUpdateHistoryPolicy
    ) async throws -> Void
    @State private var isPresentingAssociationPicker = false
    @State private var childSubscriptionSearchText = ""
    @State private var isAccessMetadataExpanded = false
    @State private var selectedChildSubscriptionIDs: Set<UUID>
    @State private var availableChildSubscriptions: [SubscriptionDTO]
    let allowsChildSubscriptions: Bool
    private var canManageChildSubscriptions: Bool {
        guard allowsChildSubscriptions, duplicate == nil else { return false }
        guard let subscriptionID = subscription?.id else { return true }
        return !availableChildSubscriptions.contains { candidate in
            candidate.id != subscriptionID
                && (candidate.associations?.childSubscriptionIDs.contains(subscriptionID) == true)
        }
    }
    @State private var isPresentingChildSubscriptionEditor = false
    @State private var name = ""
    @State private var iconResourceName: String?
    @State private var iconURLString: String?
    @State private var category = ServiceCategory.other
    @State private var managementState = ManagementState.active
    @State private var billingKind = BillingKind.recurring
    @State private var billingCycle = BillingCycle.monthly
    @State private var sharingDraft: SubscriptionSharingDraft
    @State private var amountText = ""
    @State private var currency: CurrencyCode
    @State private var hasStartDate = false
    @State private var startDate = Date()
    @State private var hasExpiryDate = false
    @State private var expiryDate = Date()
    @State private var reminderEnabled = true
    @State private var reminderTiming = SubscriptionReminderTiming.oneDayBefore
    @State private var customReminderDate = Date()
    @State private var customReminderFollowsExpiry = true
    @State private var reminderMinuteOfDay = SubscriptionNotificationSchedule.defaultMinuteOfDay
    @State private var isReminderScheduleModified = false
    @State private var automaticallyRenews = false
    @State private var accountLabelText = ""
    @State private var managementURLText = ""
    @State private var note = ""
    @State private var isSaving = false
    @State private var isPresentingIconPicker = false
    @State private var isPresentingPeriodRecordChoice = false
    @State private var pendingSaveInput: SubscriptionCreateInput?
    @State private var error: PresentedError?
    @State private var initialDraft: SubscriptionEditorDraftSnapshot?
    @State private var isPresentingDiscardConfirmation = false
    @State private var stagedIconWrites: [AppleIconCache.ImportedImageWrite] = []

    init(
        subscription: SubscriptionDTO? = nil,
        duplicate: SubscriptionDTO? = nil,
        preset: SubscriptionTemplatePreset? = nil,
        allowsChildSubscriptions: Bool = true,
        availableSubscriptions: [SubscriptionDTO] = [],
        onSave: @escaping @MainActor (
            SubscriptionCreateInput,
            SubscriptionUpdateHistoryPolicy
        ) async throws -> Void
    ) {
        self.subscription = subscription
        self.duplicate = duplicate
        self.preset = preset
        self.allowsChildSubscriptions = allowsChildSubscriptions
        self.availableSubscriptions = availableSubscriptions
        self.onSave = onSave
        let source = subscription ?? duplicate
        initiallyShowsAccessMetadataInline = source?.accountLabel != nil
            || source?.managementURL != nil
        _sharingDraft = State(initialValue: SubscriptionSharingDraft(
            plan: duplicate?.sharing?.copyingMembers() ?? subscription?.sharing
        ))
        _selectedChildSubscriptionIDs = State(initialValue: duplicate == nil
            ? Set(source?.associations?.childSubscriptionIDs ?? [])
            : [])
        _availableChildSubscriptions = State(initialValue: availableSubscriptions)
        _accountLabelText = State(initialValue: source?.accountLabel ?? "")
        _managementURLText = State(initialValue: source?.managementURL?.rawValue ?? "")
        _name = State(
            initialValue: duplicate.map { $0.name + AppLocalization.string(" 副本") }
                ?? subscription?.name
                ?? preset?.name
                ?? ""
        )
        _iconResourceName = State(initialValue: source?.iconResourceName ?? preset?.iconResourceName)
        _iconURLString = State(initialValue: source?.iconURLString ?? preset?.iconURLString)
        _category = State(initialValue: source?.category ?? preset?.category ?? .other)
        _managementState = State(initialValue: source?.managementState ?? .active)
        _billingKind = State(initialValue: source?.billingKind ?? preset?.billingKind ?? .recurring)
        let cycleMonths = source?.cycleMonths ?? preset?.cycleMonths
        _billingCycle = State(initialValue: cycleMonths.flatMap(BillingCycle.init(rawValue:)) ?? .monthly)
        _amountText = State(initialValue: source?.money.inputText ?? preset?.money?.inputText ?? "")
        _currency = State(
            initialValue: source?.money.currency
                ?? preset?.money?.currency
                ?? preset?.currency
                ?? AppPreferenceValues.defaultCurrency
        )
        _hasStartDate = State(initialValue: source?.periodStart != nil)
        _startDate = State(initialValue: source?.periodStart?.date() ?? Date())
        let initialExpiryDate = source?.expiry?.date() ?? Date()
        _hasExpiryDate = State(initialValue: source?.expiry != nil)
        _expiryDate = State(initialValue: initialExpiryDate)
        _reminderEnabled = State(initialValue: source?.reminderEnabled ?? true)
        let initialAdvanceDays = source?.reminderAdvanceDays
            ?? SubscriptionNotificationSchedule.defaultAdvanceDays
        let initialMinuteOfDay = source?.reminderMinuteOfDay
            ?? SubscriptionNotificationSchedule.defaultMinuteOfDay
        let initialSchedule = SubscriptionNotificationSchedule(
            advanceDays: initialAdvanceDays,
            minuteOfDay: initialMinuteOfDay
        )
        initialNotificationSchedule = initialSchedule
        _reminderTiming = State(
            initialValue: SubscriptionReminderTiming(
                advanceDays: initialAdvanceDays,
                minuteOfDay: initialMinuteOfDay
            )
        )
        _customReminderDate = State(
            initialValue: initialSchedule.reminderDate(relativeTo: initialExpiryDate)
        )
        _customReminderFollowsExpiry = State(initialValue: true)
        _reminderMinuteOfDay = State(initialValue: initialMinuteOfDay)
        _automaticallyRenews = State(initialValue: source?.automaticallyRenews ?? false)
        _note = State(initialValue: source?.note ?? "")
    }
    private var selectedChildSubscriptions: [SubscriptionDTO] {
        availableChildSubscriptions.filter { selectedChildSubscriptionIDs.contains($0.id) }
    }
    private var eligibleChildSubscriptions: [SubscriptionDTO] {
        let linkedElsewhere = Set(availableChildSubscriptions
            .filter { $0.id != subscription?.id }
            .flatMap { $0.associations?.childSubscriptionIDs ?? [] })
        return availableChildSubscriptions.filter { child in
            let isAlreadySelected = selectedChildSubscriptionIDs.contains(child.id)
            return child.id != subscription?.id
                && (!linkedElsewhere.contains(child.id) || isAlreadySelected)
                && (child.associations == nil || isAlreadySelected)
        }
    }

    private var filteredEligibleChildSubscriptions: [SubscriptionDTO] {
        let query = childSubscriptionSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = query.isEmpty ? eligibleChildSubscriptions : eligibleChildSubscriptions.filter { child in
            child.name.localizedCaseInsensitiveContains(query)
                || child.accountLabel?.localizedCaseInsensitiveContains(query) == true
                || child.category.title.localizedCaseInsensitiveContains(query)
        }
        return candidates.sorted { lhs, rhs in
            let lhsSelected = selectedChildSubscriptionIDs.contains(lhs.id)
            let rhsSelected = selectedChildSubscriptionIDs.contains(rhs.id)
            if lhsSelected != rhsSelected { return lhsSelected }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame
                ? lhs.id.uuidString < rhs.id.uuidString
                : comparison == .orderedAscending
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(AppLocalization.string(editorTitle))
                    .font(.title2.weight(.semibold))
                Spacer()
            }
            .padding(20)

            Divider()

            Form {
                Section(AppLocalization.string("基本信息")) {
                    TextField(AppLocalization.string("名称"), text: $name, prompt: Text(AppLocalization.string("例如：哔哩哔哩大会员")))
                        .accessibilityIdentifier("subscription-name")

                    Picker(AppLocalization.string("服务类型"), selection: $category) {
                        ForEach(ServiceCategory.allCases) { category in
                            Text(AppLocalization.string(category.title)).tag(category)
                        }
                    }

                    if canManageChildSubscriptions {
                        HStack {
                            Text(AppLocalization.string("子订阅"))
                            Spacer()
                            Button {
                                childSubscriptionSearchText = ""
                                isPresentingAssociationPicker = true
                            } label: {
                                Image(systemName: "plus")
                            }
                            .buttonStyle(.borderless)
                            .help(AppLocalization.string("选择子订阅"))
                            .accessibilityLabel(AppLocalization.string("选择子订阅"))
                        }
                        if !selectedChildSubscriptions.isEmpty {
                            HStack(spacing: 4) {
                                ForEach(selectedChildSubscriptions) { child in
                                    ServiceIconView(
                                        iconResourceName: child.iconResourceName,
                                        iconURLString: child.iconURLString,
                                        fallbackSeed: child.name,
                                        size: 20
                                    )
                                    .help(child.name)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(AppLocalization.format("已选择 %d 个子订阅", selectedChildSubscriptions.count))
                        }
                    }

                    Picker(AppLocalization.string("管理状态"), selection: $managementState) {
                        ForEach(ManagementState.allCases) { state in
                            Text(AppLocalization.string(state.title)).tag(state)
                        }
                    }
                }

                if initiallyShowsAccessMetadataInline {
                    Section {
                        accessMetadataFields
                    }
                } else {
                    Section {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isAccessMetadataExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isAccessMetadataExpanded ? "chevron.down" : "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(AppLocalization.string("更多"))
                                Spacer()
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(AppLocalization.string(isAccessMetadataExpanded ? "收起更多信息" : "展开更多信息"))

                        if isAccessMetadataExpanded {
                            accessMetadataFields
                        }
                    }
                }

                Section(AppLocalization.string("图标")) {
                    HStack(spacing: 12) {
                        ServiceIconView(
                            iconResourceName: iconResourceName,
                            iconURLString: iconURLString,
                            fallbackSeed: name,
                            size: 44
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(iconDescription)
                        Spacer()
                        if iconResourceName != nil || iconURLString != nil {
                            Button(AppLocalization.string("移除图片")) {
                                iconResourceName = nil
                                iconURLString = nil
                            }
                        }
                        LocalIconPickerButton { write in
                            stagedIconWrites.append(write)
                            iconResourceName = nil
                            iconURLString = write.reference
                        }
                        Button(AppLocalization.string("Apple 搜索")) { isPresentingIconPicker = true }
                            .accessibilityIdentifier("search-apple-icon")
                    }
                }

                Section(AppLocalization.string("计费与价格")) {
                    Picker(AppLocalization.string("计费类型"), selection: $billingKind) {
                        ForEach(BillingKind.allCases) { kind in
                            Text(AppLocalization.string(kind.title)).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    if billingKind == .recurring {
                        Picker(AppLocalization.string("周期"), selection: $billingCycle) {
                            ForEach(BillingCycle.allCases) { cycle in
                                Text(AppLocalization.string(cycle.title)).tag(cycle)
                            }
                        }
                    }

                    Toggle(AppLocalization.string("多人拼车"), isOn: $sharingDraft.isEnabled)
                        .accessibilityIdentifier("subscription-sharing-enabled")

                    if !sharingDraft.isEnabled {
                        LabeledContent(AppLocalization.string(billingKind == .recurring ? "周期价格" : "一次性价格")) {
                            HStack(spacing: 8) {
                                TextField(AppLocalization.string("金额"), text: $amountText, prompt: Text("0.00"))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                                    .frame(width: 150)
                                    .accessibilityIdentifier("subscription-amount")
                                Picker(AppLocalization.string("币种"), selection: $currency) {
                                    ForEach(CurrencyPreferences.availableCurrencies(
                                        from: selectedCurrenciesRaw,
                                        including: currency
                                    )) { currency in
                                        Text(currency.rawValue).tag(currency)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 92)
                                .accessibilityIdentifier("subscription-currency")
                            }
                        }
                    }
                }

                if sharingDraft.isEnabled {
                    SubscriptionSharingEditorSection(
                        draft: $sharingDraft,
                        myAmountText: $amountText,
                        currency: $currency,
                        availableCurrencies: CurrencyPreferences.availableCurrencies(
                            from: selectedCurrenciesRaw,
                            including: currency
                        )
                    )
                }

                Section(AppLocalization.string("有效期")) {
                    if billingKind == .recurring {
                        Text(AppLocalization.string("开始日期为连续订阅的首日，到期日期为连续订阅的最后一天。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Toggle(AppLocalization.string("设置开始日期"), isOn: $hasStartDate)
                    if hasStartDate {
                        DatePicker(AppLocalization.string("开始日期"), selection: $startDate, displayedComponents: .date)
                            .environment(\.locale, AppLocalization.activeLocale)
                    }

                    if billingKind == .recurring {
                        Toggle(AppLocalization.string("设置到期日期"), isOn: $hasExpiryDate)
                            .accessibilityIdentifier("subscription-expiry-enabled")
                        if hasExpiryDate {
                            DatePicker(AppLocalization.string("到期日期"), selection: $expiryDate, displayedComponents: .date)
                                .environment(\.locale, AppLocalization.activeLocale)
                                .accessibilityIdentifier("subscription-expiry")
                        }
                    } else {
                        LabeledContent(AppLocalization.string("有效期"), value: AppLocalization.string("永久有效"))
                    }
                }

                Section(AppLocalization.string("提醒与备注")) {
                    if billingKind == .recurring {
                        Toggle(AppLocalization.string("到期提醒"), isOn: $reminderEnabled)
                        Toggle(AppLocalization.string(sharingDraft.isEnabled ? "拼车续期确认" : "服务商自动续费"), isOn: $automaticallyRenews)
                            .disabled(managementState != .active)
                            .accessibilityHint("到期日提醒确认，Periodic 不会自动扣款或延长周期")

                        if reminderEnabled && !automaticallyRenews {
                            Picker(AppLocalization.string("提醒时间"), selection: reminderTimingBinding) {
                                ForEach(SubscriptionReminderTiming.allCases) { timing in
                                    Text(AppLocalization.string(timing.title)).tag(timing)
                                }
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("subscription-reminder-timing")

                            if reminderTiming == .custom {
                                DatePicker(
                                    "自定义提醒时间",
                                    selection: customReminderDateBinding,
                                    in: ...customReminderLatestDate,
                                    displayedComponents: [.date, .hourAndMinute]
                                )
                                .disabled(!hasExpiryDate)

                                if !hasExpiryDate {
                                    Text("请先设置到期日期，再选择自定义提醒时间。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if automaticallyRenews {
                            DatePicker(
                                "提醒时间",
                                selection: reminderTimeBinding,
                                displayedComponents: .hourAndMinute
                            )
                        }

                        Text(reminderExplanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    TextField(AppLocalization.string("备注"), text: $note, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .onChange(of: expiryDate) { previousExpiryDate, expiryDate in
                customReminderDate = SubscriptionNotificationSchedule
                    .adjustedCustomReminderDate(
                        current: customReminderDate,
                        previousExpiryDate: previousExpiryDate,
                        expiryDate: expiryDate,
                        followsExpiry: customReminderFollowsExpiry
                    )
            }

            Divider()

            HStack {
                Spacer()
                Button(AppLocalization.string("取消"), action: requestDismiss)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                    .buttonStyle(.glass)
                Button {
                    save()
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(AppLocalization.string("保存"))
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(isSaving)
                .accessibilityIdentifier("save-subscription")
                .buttonStyle(.glassProminent)
            }
            .padding(16)
        }
        .frame(minWidth: 620, maxWidth: 720, minHeight: 660, maxHeight: 740)
        .onAppear {
            if initialDraft == nil { initialDraft = draftSnapshot }
        }
        .onDisappear {
            let writes = stagedIconWrites
            Task { await services.discardUncommittedIcons(writes) }
        }
        .interactiveDismissDisabled(isSaving || hasUnsavedChanges)
        .confirmationDialog(
            "放弃未保存的修改？",
            isPresented: $isPresentingDiscardConfirmation,
            titleVisibility: .visible
        ) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("尚未保存的订阅修改将丢失。")
        }
        .onChange(of: billingKind) { _, kind in
            if kind == .lifetime {
                hasExpiryDate = false
                reminderEnabled = false
                automaticallyRenews = false
            } else {
                reminderEnabled = true
            }
        }
        .onChange(of: automaticallyRenews) { _, isEnabled in
            if isEnabled {
                hasExpiryDate = true
            }
        }
        .onChange(of: managementState) { _, state in
            if state != .active {
                automaticallyRenews = false
            }
        }
        .errorAlert($error)
        .sheet(isPresented: $isPresentingIconPicker) {
            AppleIconPickerView(initialQuery: name) { write in
                stagedIconWrites.append(write)
                iconResourceName = nil
                iconURLString = write.reference
            }
        }
        .sheet(isPresented: $isPresentingAssociationPicker) {
            childSubscriptionPicker
        }
        .confirmationDialog(
            canAddPendingPeriodRecord ? "是否添加周期记录？" : "日期不完整",
            isPresented: $isPresentingPeriodRecordChoice,
            titleVisibility: .visible
        ) {
            if canAddPendingPeriodRecord {
                Button("更新并添加周期记录") {
                    savePendingInput(historyPolicy: .appendPeriodRecord)
                }
                .accessibilityIdentifier("save-and-add-period")
            }
            Button("仅更新当前设置") {
                savePendingInput(historyPolicy: .currentOnly)
            }
            .accessibilityIdentifier("save-current-only")
            Button("返回编辑", role: .cancel) {
                pendingSaveInput = nil
            }
        } message: {
            Text(periodRecordChoiceMessage)
        }
    }

    @ViewBuilder
    private var accessMetadataFields: some View {
        LabeledContent(AppLocalization.string("账号标识")) {
            TextField(AppLocalization.string("邮箱、手机号或工作号"), text: $accountLabelText)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 320)
        }
        LabeledContent(AppLocalization.string("管理网址（HTTPS）")) {
            TextField("https://", text: $managementURLText)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 320)
        }
    }

    private var childSubscriptionPicker: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Text(AppLocalization.string("选择子订阅"))
                    .font(.title2.weight(.semibold))
                Spacer(minLength: 24)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(AppLocalization.string("搜索订阅"), text: $childSubscriptionSearchText)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("child-subscription-search")
                    if !childSubscriptionSearchText.isEmpty {
                        Button {
                            childSubscriptionSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(AppLocalization.string("清除搜索"))
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: 320, height: 32)
                .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(.separator.opacity(0.55), lineWidth: 0.5)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider()

            Group {
                if filteredEligibleChildSubscriptions.isEmpty {
                    if childSubscriptionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView(
                            AppLocalization.string("暂无可关联订阅"),
                            systemImage: "square.stack.3d.up.slash",
                            description: Text(AppLocalization.string("可以从左下角新建一条订阅"))
                        )
                    } else {
                        ContentUnavailableView.search(text: childSubscriptionSearchText)
                    }
                } else {
                    List(filteredEligibleChildSubscriptions) { child in
                        let isSelected = selectedChildSubscriptionIDs.contains(child.id)
                        Button {
                            if isSelected {
                                selectedChildSubscriptionIDs.remove(child.id)
                            } else {
                                selectedChildSubscriptionIDs.insert(child.id)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ServiceIconView(
                                    iconResourceName: child.iconResourceName,
                                    iconURLString: child.iconURLString,
                                    fallbackSeed: child.name,
                                    size: 30
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(child.name)
                                        .font(.body.weight(.medium))
                                    HStack(spacing: 6) {
                                        Text(child.category.title)
                                        if let accountLabel = child.accountLabel {
                                            Text("·")
                                            Text(accountLabel)
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            }
                            .padding(.vertical, 5)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(isSelected ? Color.accentColor.opacity(0.08) : Color.clear)
                    }
                    .listStyle(.inset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(spacing: 12) {
                Button(AppLocalization.string("新建订阅"), systemImage: "plus.circle") {
                    isPresentingChildSubscriptionEditor = true
                }
                .buttonStyle(.glass)
                Text(AppLocalization.format("已选择 %d 项", selectedChildSubscriptionIDs.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(AppLocalization.string("完成")) { isPresentingAssociationPicker = false }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 600, minHeight: 480)
        .sheet(isPresented: $isPresentingChildSubscriptionEditor) {
            SubscriptionEditorView(
                allowsChildSubscriptions: false,
                availableSubscriptions: availableChildSubscriptions
            ) { input, _ in
                try await createChildSubscription(input)
            }
        }
    }

    @MainActor
    private func createChildSubscription(_ input: SubscriptionCreateInput) async throws {
        let id = try await services.subscriptionMutations.create(input)
        let created = try await services.automationQueries.subscription(id: id).subscription
        selectedChildSubscriptionIDs.insert(id)
        availableChildSubscriptions.append(created)
    }

    private var iconDescription: String {
        if iconResourceName != nil { return "使用内置品牌图标" }
        if iconURLString != nil { return "已设置自定义品牌图标" }
        return "未设置品牌图标，当前使用占位图标"
    }

    private var editorTitle: String {
        if subscription != nil { return AppLocalization.string("编辑订阅") }
        if duplicate != nil { return AppLocalization.string("复制订阅") }
        return AppLocalization.string("新建订阅")
    }

    private var reminderExplanation: String {
        if automaticallyRenews {
            return AppLocalization.string(sharingDraft.isEnabled
                ? "拼车续期只在到期日提醒确认，不会自动支付或延长周期。"
                : "服务商自动续费只在到期日提醒一次，避免与普通到期提醒重复。"
            )
        }
        return AppLocalization.string(
            "预设提醒会在本地时间 09:00 发送；自定义可选择具体日期和时间。"
        )
    }

    private var reminderTimeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    byAdding: .minute,
                    value: reminderMinuteOfDay,
                    to: Calendar.current.startOfDay(for: Date())
                ) ?? Date()
            },
            set: { date in
                let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                let minuteOfDay = (components.hour ?? 9) * 60 + (components.minute ?? 0)
                guard reminderMinuteOfDay != minuteOfDay else { return }
                reminderMinuteOfDay = minuteOfDay
                isReminderScheduleModified = true
            }
        )
    }

    private var reminderTimingBinding: Binding<SubscriptionReminderTiming> {
        Binding(
            get: { reminderTiming },
            set: { timing in
                guard reminderTiming != timing else { return }
                reminderTiming = timing
                isReminderScheduleModified = true
            }
        )
    }

    private var customReminderDateBinding: Binding<Date> {
        Binding(
            get: { customReminderDate },
            set: { date in
                guard customReminderDate != date else { return }
                customReminderDate = date
                customReminderFollowsExpiry = false
                isReminderScheduleModified = true
            }
        )
    }

    private func save() {
        do {
            let input = try validatedInput()
            if shouldAskForPeriodRecord(for: input) {
                pendingSaveInput = input
                isPresentingPeriodRecordChoice = true
            } else {
                persist(input, historyPolicy: .currentOnly)
            }
        } catch {
            self.error = PresentedError(error, title: "请检查表单")
        }
    }

    private var draftSnapshot: SubscriptionEditorDraftSnapshot {
        SubscriptionEditorDraftSnapshot(
            name: name,
            iconResourceName: iconResourceName,
            iconURLString: iconURLString,
            category: category,
            managementState: managementState,
            billingKind: billingKind,
            billingCycle: billingCycle,
            sharing: sharingDraft,
            amountText: amountText,
            accountLabelText: accountLabelText,
            managementURLText: managementURLText,
            currency: currency,
            hasStartDate: hasStartDate,
            startDate: LocalDate(startDate),
            hasExpiryDate: hasExpiryDate,
            expiryDate: LocalDate(expiryDate),
            reminderEnabled: reminderEnabled,
            reminderTiming: reminderTiming,
            customReminderDate: LocalDate(customReminderDate),
            customReminderFollowsExpiry: customReminderFollowsExpiry,
            reminderMinuteOfDay: reminderMinuteOfDay,
            isReminderScheduleModified: isReminderScheduleModified,
            automaticallyRenews: automaticallyRenews,
            note: note,
            childSubscriptionIDs: selectedChildSubscriptions.map(\.id)
        )
    }

    private var hasUnsavedChanges: Bool {
        initialDraft.map { $0 != draftSnapshot } ?? false
    }

    private func requestDismiss() {
        guard !isSaving else { return }
        if hasUnsavedChanges {
            isPresentingDiscardConfirmation = true
        } else {
            dismiss()
        }
    }

    private var canAddPendingPeriodRecord: Bool {
        guard let input = pendingSaveInput else { return false }
        return input.periodStart != nil && input.expiry != nil
    }

    private var periodRecordChoiceMessage: String {
        if canAddPendingPeriodRecord {
            return AppLocalization.string("是否将填写的日期和报价保存为一条周期记录？相连的周期会合并计算订阅有效期。")
        }
        return AppLocalization.string("订阅缺少开始日期或到期日期。可以仅更新当前设置，或返回补充日期。")
    }

    private func shouldAskForPeriodRecord(for input: SubscriptionCreateInput) -> Bool {
        guard let subscription,
              input.billingKind == .recurring else {
            return false
        }
        return subscription.billingKind != input.billingKind
            || subscription.periodStart != input.periodStart
            || subscription.expiry != input.expiry
            || subscription.cycleMonths != input.cycleMonths
    }

    private func savePendingInput(historyPolicy: SubscriptionUpdateHistoryPolicy) {
        guard let input = pendingSaveInput else { return }
        pendingSaveInput = nil
        persist(input, historyPolicy: historyPolicy)
    }

    private func persist(
        _ input: SubscriptionCreateInput,
        historyPolicy: SubscriptionUpdateHistoryPolicy
    ) {
        isSaving = true
        Task { @MainActor in
            do {
                try await onSave(input, historyPolicy)
                await services.finalizeCommittedIcons(
                    stagedIconWrites,
                    retainedReferences: Set([input.iconURLString].compactMap { $0 })
                )
                dismiss()
            } catch {
                self.error = PresentedError(error, title: "无法保存订阅")
                isSaving = false
            }
        }
    }

    private func validatedInput() throws -> SubscriptionCreateInput {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw EditorValidationError.emptyName }
        let money = try Money.parse(amountText, currency: currency)
        let start = hasStartDate ? LocalDate(startDate) : nil
        let expiry = billingKind == .recurring && hasExpiryDate
            ? LocalDate(expiryDate)
            : nil
        if let start, let expiry, start > expiry {
            throw EditorValidationError.invalidDateRange
        }
        let managementURL: SubscriptionManagementURL?
        let rawManagementURL = managementURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawManagementURL.isEmpty {
            managementURL = nil
        } else if let value = SubscriptionManagementURL(rawValue: rawManagementURL) {
            managementURL = value
        } else {
            throw SubscriptionAssociationError.invalidManagementURL
        }
        let notificationSchedule = billingKind == .recurring
            ? try notificationSchedule(expiry: expiry)
            : .default

        let childSubscriptionIDs = selectedChildSubscriptions.map(\.id)
        let associationPlan = childSubscriptionIDs.isEmpty
            ? nil
            : try SubscriptionAssociationPlan(childSubscriptionIDs: childSubscriptionIDs)
        return SubscriptionCreateInput(
            id: subscription?.id ?? UUID(),
            name: trimmedName,
            symbolName: PlaceholderSymbolResolver.symbol(for: trimmedName),
            iconResourceName: iconResourceName,
            iconURLString: iconURLString,
            category: category,
            managementState: managementState,
            billingKind: billingKind,
            periodStart: start,
            expiry: expiry,
            cycleMonths: billingKind == .recurring ? billingCycle.rawValue : nil,
            money: money,
            accountLabel: accountLabelText,
            managementURL: managementURL,
            associations: associationPlan,
            sharing: try sharingDraft.plan(myMoney: money),
            note: note,
            reminderEnabled: billingKind == .recurring && reminderEnabled,
            reminderAdvanceDays: notificationSchedule.advanceDays,
            reminderMinuteOfDay: notificationSchedule.minuteOfDay,
            automaticallyRenews: billingKind == .recurring
                && managementState == .active
                && hasExpiryDate
                && automaticallyRenews
        )
    }

    private var customReminderLatestDate: Date {
        Calendar.current.date(
            bySettingHour: 23,
            minute: 59,
            second: 59,
            of: expiryDate
        ) ?? expiryDate
    }

    private func notificationSchedule(
        expiry: LocalDate?
    ) throws -> SubscriptionNotificationSchedule {
        if automaticallyRenews {
            return SubscriptionNotificationSchedule(
                advanceDays: [0],
                minuteOfDay: reminderMinuteOfDay
            )
        }
        guard reminderEnabled, isReminderScheduleModified else {
            return initialNotificationSchedule
        }
        let editedSchedule: SubscriptionNotificationSchedule
        if let advanceDays = reminderTiming.advanceDays {
            editedSchedule = SubscriptionNotificationSchedule(
                advanceDays: [advanceDays],
                minuteOfDay: SubscriptionNotificationSchedule.defaultMinuteOfDay
            )
        } else {
            guard let expiry else {
                throw EditorValidationError.customReminderRequiresExpiry
            }
            guard let schedule = SubscriptionNotificationSchedule(
                reminderDate: customReminderDate,
                expiry: expiry
            ) else {
                throw EditorValidationError.customReminderAfterExpiry
            }
            editedSchedule = schedule
        }
        return SubscriptionNotificationSchedule.resolvingEditorSchedule(
            initial: initialNotificationSchedule,
            edited: editedSchedule,
            isModified: isReminderScheduleModified
        )
    }
}

private enum EditorValidationError: LocalizedError {
    case emptyName
    case invalidDateRange
    case customReminderRequiresExpiry
    case customReminderAfterExpiry

    var errorDescription: String? {
        switch self {
        case .emptyName: "请输入订阅名称。"
        case .invalidDateRange: "到期日期不能早于开始日期。"
        case .customReminderRequiresExpiry: "请先设置到期日期，再选择自定义提醒时间。"
        case .customReminderAfterExpiry: "自定义提醒时间不能晚于到期日期。"
        }
    }
}

enum SubscriptionReminderTiming: String, CaseIterable, Identifiable {
    case oneDayBefore
    case threeDaysBefore
    case sevenDaysBefore
    case custom

    var id: Self { self }

    init(advanceDays: [Int], minuteOfDay: Int) {
        guard advanceDays.count == 1,
              minuteOfDay == SubscriptionNotificationSchedule.defaultMinuteOfDay else {
            self = .custom
            return
        }
        self = switch advanceDays[0] {
        case 1: .oneDayBefore
        case 3: .threeDaysBefore
        case 7: .sevenDaysBefore
        default: .custom
        }
    }

    var advanceDays: Int? {
        switch self {
        case .oneDayBefore: 1
        case .threeDaysBefore: 3
        case .sevenDaysBefore: 7
        case .custom: nil
        }
    }

    var title: String {
        switch self {
        case .oneDayBefore: AppLocalization.string("提前 1 天")
        case .threeDaysBefore: AppLocalization.string("提前 3 天")
        case .sevenDaysBefore: AppLocalization.string("提前 7 天")
        case .custom: AppLocalization.string("自定义时间")
        }
    }
}

#Preview {
    SubscriptionEditorView { _, _ in }
}
