import SwiftUI

private struct PaymentTimelineLoadID: Hashable {
    let presentation: String
    let paymentActivityRequest: PaymentActivityLoadRequest
}

struct TimelineView: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @Environment(AppServices.self) private var services
    @Bindable var session: WindowSession
    @AppStorage(PreferenceKey.timelineSortField) private var timelineSortFieldRaw =
        TimelinePreferences.defaultSortField.rawValue
    @AppStorage(PreferenceKey.timelineSortDirection) private var timelineSortDirectionRaw =
        TimelinePreferences.defaultSortDirection.rawValue
    @AppStorage(PreferenceKey.timelineUpcomingExpanded) private var isUpcomingExpanded =
        TimelinePreferences.defaultUpcomingExpanded

    @State private var presentation = TimelinePresentation.expiration
    @State private var expirationFeature = ExpirationTimelineFeature()
    @State private var expirationAxisCache = ExpirationTimelineAxisCache()
    @State private var centerDate = Date()
    @State private var pendingHorizontalDayOffset = 0.0
    @State private var specialCollection: TimelineSpecialCollection?

    private var paymentFeature: PaymentActivityFeature { session.paymentActivity }
    private var paymentActivityLoadRequest: PaymentActivityLoadRequest {
        paymentFeature.loadRequest(using: services, referenceDate: session.referenceDate)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if presentation == .expiration {
                    TimelineGridView(
                        items: sortedDatedItems,
                        centerDate: centerDate,
                        range: session.timelineRange,
                        referenceDate: session.referenceDate,
                        axisCache: expirationAxisCache,
                        onEdit: session.presentEditor(for:),
                        onDetails: session.presentDetails(for:),
                        onCenter: { centerTimeline(on: $0.date()) },
                        onHorizontalScroll: panTimeline
                    )
                } else {
                    paymentTimelineContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
            upcomingSection
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .toolbar { toolbarContent }
        .sheet(item: $specialCollection) { collection in
            TimelineCollectionListView(
                title: collection.title,
                items: collection == .undated ? session.undatedItems : session.lifetimeItems,
                onDetails: { openFromSpecialCollection(id: $0, editing: false) },
                onEdit: { openFromSpecialCollection(id: $0, editing: true) }
            )
        }
        .accessibilityIdentifier("timeline-page")
        .onChange(of: session.timelineRange) { _, _ in
            pendingHorizontalDayOffset = 0
        }
        .task(id: paymentTimelineLoadID) {
            guard presentation == .paymentActivity else { return }
            await paymentFeature.load(using: services, request: paymentActivityLoadRequest)
        }
    }

    @ViewBuilder
    private var paymentTimelineContent: some View {
        if !paymentFeature.hasLoaded, paymentFeature.error == nil {
            ProgressView(AppLocalization.string("正在读取付款时间轴…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = paymentFeature.error, !paymentFeature.hasLoaded {
            ContentUnavailableView {
                Label(error.title, systemImage: "exclamationmark.triangle")
            } description: {
                Text(error.message)
            } actions: {
                Button("重试") { reloadPaymentTimeline() }
            }
        } else {
            VStack(spacing: 0) {
                if let error = paymentFeature.error {
                    HStack(spacing: 10) {
                        Label(error.message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("重试") { reloadPaymentTimeline() }
                    }
                    .font(.callout)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    Divider()
                }
                GeometryReader { proxy in
                    PaymentEventTimelineView(
                        feature: paymentFeature,
                        subscriptionIDs: session.timelineItemIDs,
                        referenceDate: session.referenceDate,
                        containerHeight: proxy.size.height,
                        onDetails: session.presentDetails(for:)
                    )
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var paymentTimelineLoadID: PaymentTimelineLoadID {
        PaymentTimelineLoadID(
            presentation: presentation.rawValue,
            paymentActivityRequest: paymentActivityLoadRequest
        )
    }

    private func reloadPaymentTimeline() {
        Task {
            await paymentFeature.load(
                using: services,
                request: paymentActivityLoadRequest,
                force: true
            )
        }
    }

    private var upcomingSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    toggleUpcomingSection()
                } label: {
                    HStack(spacing: 8) {
                        Label("即将到期", systemImage: "clock.badge.exclamationmark")
                            .font(.headline)
                        Text(session.upcomingItems.count, format: .number)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                        Image(systemName: isUpcomingExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalization.string(
                    isUpcomingExpanded ? "收起即将到期" : "展开即将到期"
                ))

                Spacer(minLength: 12)

                if isUpcomingExpanded {
                    horizonPicker
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            if isUpcomingExpanded {
                Divider()
                Group {
                    if session.upcomingItems.isEmpty {
                        ContentUnavailableView(
                            "当前条件下无临期订阅",
                            systemImage: "checkmark.circle",
                            description: Text("未来 \(session.dueHorizon.rawValue) 天内的项目会显示在这里。")
                        )
                        .frame(maxWidth: .infinity, minHeight: 112)
                    } else {
                        ScrollView(.horizontal) {
                            GlassEffectContainer(spacing: 10) {
                                HStack(spacing: 10) {
                                    ForEach(session.upcomingItems) { item in
                                        VStack(alignment: .leading, spacing: 8) {
                                            HStack(spacing: 9) {
                                                Button {
                                                    session.presentDetails(for: item.id)
                                                } label: {
                                                    ServiceIconView(
                                                        iconResourceName: item.iconResourceName,
                                                        iconURLString: item.iconURLString,
                                                        fallbackSeed: item.name,
                                                        size: 28
                                                    )
                                                }
                                                .buttonStyle(.plain)
                                                .help("查看订阅详情")
                                                .accessibilityLabel("查看 \(item.name) 的订阅详情")

                                                Text(item.name)
                                                    .font(.headline)
                                                    .lineLimit(1)
                                                Spacer(minLength: 0)
                                            }
                                            HStack(spacing: 6) {
                                                Text(item.expiryDate)
                                                Text(item.expiryStatus(relativeTo: session.referenceDate))
                                                    .fontWeight(.medium)
                                                    .foregroundStyle(.primary)
                                            }
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                        }
                                        .frame(width: 210, alignment: .leading)
                                        .padding(12)
                                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 14))
                                        .contentShape(.rect(cornerRadius: 14))
                                        .onTapGesture(count: 2) {
                                            session.presentDetails(for: item.id)
                                        }
                                        .contextMenu {
                                            Button("订阅详情") {
                                                session.presentDetails(for: item.id)
                                            }
                                            Button("编辑订阅") {
                                                session.presentEditor(for: item.id)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(10)
                        }
                        .scrollIndicators(.hidden)
                    }
                }
            }
        }
        .overlay(alignment: .top) { Divider() }
    }

    private func toggleUpcomingSection() {
        guard !accessibilityReduceMotion else {
            isUpcomingExpanded.toggle()
            return
        }
        withAnimation(.snappy(duration: 0.22)) {
            isUpcomingExpanded.toggle()
        }
    }

    private var horizonPicker: some View {
        HStack(spacing: 8) {
            Text("临期范围")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            Picker("临期范围", selection: $session.dueHorizon) {
                ForEach(DueHorizon.allCases) { horizon in
                    Text(horizon.title).tag(horizon)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 92)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if presentation == .expiration {
            ToolbarItemGroup(placement: .navigation) {
                Button("前一范围", systemImage: "chevron.left") { shiftRange(by: -1) }
                    .labelStyle(.iconOnly)
                Button("今天") { centerTimeline(on: Date()) }
                Button("后一范围", systemImage: "chevron.right") { shiftRange(by: 1) }
                    .labelStyle(.iconOnly)
            }

            ToolbarSpacer(.fixed, placement: .navigation)

            ToolbarItem(placement: .navigation) {
                Picker("时间范围", selection: $session.timelineRange) {
                    ForEach(TimelineRange.allCases) { range in
                        Text(range.title).tag(range)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            ToolbarItem(placement: .navigation) {
                sortMenu
                    .labelStyle(.iconOnly)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Picker("时间轴样式", selection: $presentation) {
                ForEach(TimelinePresentation.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()

            Menu {
                Picker("服务类型", selection: $session.timelineCategory) {
                    Text("全部服务类型").tag(nil as ServiceCategory?)
                    ForEach(ServiceCategory.allCases) { category in
                        Text(category.title).tag(Optional(category))
                    }
                }
                Picker("管理状态", selection: $session.timelineManagementState) {
                    Text("全部管理状态").tag(nil as ManagementState?)
                    ForEach(ManagementState.allCases) { state in
                        Text(state.title).tag(Optional(state))
                    }
                }
                Picker("计费类型", selection: $session.timelineBillingKind) {
                    Text("全部计费类型").tag(nil as BillingKind?)
                    ForEach(BillingKind.allCases) { kind in
                        Text(kind.title).tag(Optional(kind))
                    }
                }
                if session.hasTimelineFilters {
                    Divider()
                    Button("清除筛选") { session.clearTimelineFilters() }
                }
            } label: {
                Label("筛选", systemImage: session.hasTimelineFilters
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
            }
            .labelStyle(.iconOnly)
            Menu {
                Button("空白新建") {
                    session.presentNewSubscription()
                }
                Button("从服务模板新建") {
                    session.presentTemplateLibrary()
                }
            } label: {
                Label("新建", systemImage: "plus")
            }
            .labelStyle(.iconOnly)

            reminderAndSpecialItemsMenu
                .labelStyle(.iconOnly)

            ToolbarSearchButton(
                text: $session.searchText,
                prompt: "搜索订阅名称"
            )
            .labelStyle(.iconOnly)
        }
    }

    private var reminderAndSpecialItemsMenu: some View {
        Menu {
            Button(AppLocalization.format("订阅提醒 %d", session.reminderCenterItemCount)) {
                session.presentReminderCenter(scope: .all)
            }
            Divider()
            Button(AppLocalization.format("无日期 %d", session.undatedCount)) {
                specialCollection = .undated
            }
            .disabled(session.undatedCount == 0)
            Button(AppLocalization.format("终生 %d", session.lifetimeCount)) {
                specialCollection = .lifetime
            }
            .disabled(session.lifetimeCount == 0)
        } label: {
            Label(
                "提醒与特殊项目",
                systemImage: "tray.full"
            )
        }
    }

    private var sortMenu: some View {
        Menu {
            Section("时间") {
                sortFieldButton(.expiry)
                sortFieldButton(.remainingDays)
                sortFieldButton(.periodStart)
            }
            Section("费用") {
                sortFieldButton(.amount)
                sortFieldButton(.monthlyEstimate)
                sortFieldButton(.annualEstimate)
            }
            Section("资料") {
                sortFieldButton(.name)
                sortFieldButton(.category)
                sortFieldButton(.billingCycle)
                sortFieldButton(.note)
            }
            Section("状态") {
                sortFieldButton(.expiryStatus)
                sortFieldButton(.managementState)
            }
            Divider()
            Picker("排序方向", selection: sortDirectionBinding) {
                ForEach(TimelineSortDirection.allCases) { direction in
                    Label(direction.title, systemImage: direction.symbolName)
                        .tag(direction)
                }
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down.circle")
        }
        .help(String(
            format: AppLocalization.string("排序：%@ · %@"),
            timelineSortField.title,
            timelineSortDirection.title
        ))
    }

    private func sortFieldButton(_ field: TimelineSortField) -> some View {
        Button {
            timelineSortFieldRaw = field.rawValue
        } label: {
            Label(
                field.title,
                systemImage: field == timelineSortField ? "checkmark" : field.symbolName
            )
        }
    }

    private var sortedDatedItems: [SubscriptionListItem] {
        expirationFeature.items(
            for: session,
            field: timelineSortField,
            direction: timelineSortDirection
        )
    }

    private var timelineSortField: TimelineSortField {
        TimelinePreferences.sortField(for: timelineSortFieldRaw)
    }

    private var timelineSortDirection: TimelineSortDirection {
        TimelinePreferences.sortDirection(for: timelineSortDirectionRaw)
    }

    private var sortDirectionBinding: Binding<TimelineSortDirection> {
        Binding(
            get: { timelineSortDirection },
            set: { timelineSortDirectionRaw = $0.rawValue }
        )
    }

    private func shiftRange(by direction: Int) {
        pendingHorizontalDayOffset = 0
        centerDate = Calendar.current.date(
            byAdding: .month,
            value: session.timelineRange.rawValue * direction,
            to: centerDate
        ) ?? centerDate
    }

    private func centerTimeline(on date: Date) {
        pendingHorizontalDayOffset = 0
        centerDate = date
    }

    private func panTimeline(
        deltaX: CGFloat,
        viewportWidth: CGFloat,
        layout: TimelineAxisLayout
    ) {
        pendingHorizontalDayOffset += layout.dayOffset(
            forHorizontalScroll: deltaX,
            viewportWidth: viewportWidth
        )
        let wholeDays = Int(pendingHorizontalDayOffset.rounded(.towardZero))
        guard wholeDays != 0 else { return }
        pendingHorizontalDayOffset -= Double(wholeDays)
        centerDate = Calendar.current.date(
            byAdding: .day,
            value: wholeDays,
            to: centerDate
        ) ?? centerDate
    }

    private func openFromSpecialCollection(id: UUID, editing: Bool) {
        specialCollection = nil
        Task { @MainActor in
            await Task.yield()
            if editing {
                session.presentEditor(for: id)
            } else {
                session.presentDetails(for: id)
            }
        }
    }
}

#Preview {
    NavigationStack {
        TimelineView(session: WindowSession())
    }
    .frame(width: 1100, height: 760)
}
