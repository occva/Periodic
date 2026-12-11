import Charts
import SwiftUI

struct ReportView: View {
    @Bindable var session: WindowSession
    @Environment(AppServices.self) private var services
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle
    @AppStorage(PreferenceKey.exchangeRateBaseCurrency) private var baseCurrency = CurrencyCode.cny
    @State private var selectedYear: Int?
    @State private var selectedPaymentMonth: CalendarMonth
    @State private var report = PaymentReportSnapshot.empty
    @State private var displayedYear: Int?
    @State private var paymentMonthGroups: [PaymentMonthGroup] = []
    @State private var exchangeRateQuote: ExchangeRateQuote?
    @State private var exchangeRateError: PresentedError?
    @State private var isPresentingPaymentDetails = false
    @State private var reportGeneration = 0
    @State private var isBuildingReport = false
    @State private var hasBuiltReport: Bool

    init(session: WindowSession) {
        self.session = session
        let year = session.referenceDate.year
        let baseCurrency = AppPreferenceValues.exchangeRateBaseCurrency
        let cachedReport = session.paymentActivity.cachedReport(
            year: year,
            baseCurrency: baseCurrency
        )
        _selectedYear = State(initialValue: year)
        _selectedPaymentMonth = State(initialValue: CalendarMonth(containing: session.referenceDate))
        _report = State(initialValue: cachedReport ?? .empty)
        _displayedYear = State(initialValue: year)
        _paymentMonthGroups = State(initialValue: cachedReport?.monthGroups ?? [])
        _hasBuiltReport = State(initialValue: cachedReport != nil)
    }

    private var feature: PaymentActivityFeature { session.paymentActivity }
    private var chartCurrency: CurrencyCode? { report.currency }
    private var paymentActivityLoadRequest: PaymentActivityLoadRequest {
        feature.loadRequest(using: services, referenceDate: session.referenceDate)
    }

    var body: some View {
        Group {
            if let error = feature.error, !feature.hasLoaded {
                ContentUnavailableView {
                    Label(error.title, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.message)
                } actions: {
                    Button("重试") { reload() }
                }
            } else if !hasBuiltReport {
                ProgressView("正在生成报告…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            if let error = feature.error {
                                HStack(spacing: 10) {
                                    Label(error.message, systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("重试") { reload() }
                                }
                                .font(.callout)
                                .padding(12)
                                .glassEffect(.regular, in: .rect(cornerRadius: 12))
                            }
                            if let error = exchangeRateError {
                                HStack(spacing: 10) {
                                    Label(error.message, systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("重试") { reload() }
                                }
                                .font(.callout)
                                .padding(12)
                                .glassEffect(.regular, in: .rect(cornerRadius: 12))
                            }
                            heroCard
                            statusStrip
                            trendCard
                            if let displayedYear {
                                dailyHeatmapCard(year: displayedYear)
                            }
                            insightCard
                            subscriptionTreemapCard
                            Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                                GridRow {
                                    categoryCard
                                    paymentKindCard
                                }
                                GridRow {
                                    currencyCard
                                    topSubscriptionsCard
                                }
                                GridRow {
                                    checkupCard
                                        .gridCellColumns(2)
                                }
                            }
                            paymentDetailsCard
                            if feature.snapshot.invalidRecordCount > 0 {
                                Label(
                                    "有 \(feature.snapshot.invalidRecordCount) 条付款记录无法读取，未计入报告。",
                                    systemImage: "exclamationmark.triangle"
                                )
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            }
                        }
                    .padding(20)
                    .frame(maxWidth: 1280, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollIndicators(.hidden)
                .overlay {
                    if isBuildingReport {
                        ProgressView("正在生成报告…")
                            .padding(14)
                            .background(.regularMaterial, in: .rect(cornerRadius: 12))
                    }
                }
                .allowsHitTesting(!isBuildingReport)
            }
        }
        .toolbar { toolbarContent }
        .task(id: paymentActivityLoadRequest) {
            await feature.load(using: services, request: paymentActivityLoadRequest)
            guard feature.hasLoaded else { return }
            await rebuildReport()
        }
        .onChange(of: selectedYear) { _, _ in
            Task { await rebuildReport() }
        }
        .onChange(of: baseCurrency) { _, _ in
            Task { await rebuildReport() }
        }
        .accessibilityIdentifier("report-page")
        .sheet(isPresented: $isPresentingPaymentDetails) {
            ReportPaymentDetailsView(
                selectedMonth: $selectedPaymentMonth,
                monthOptions: paymentMonthOptions,
                monthGroups: paymentMonthGroups,
                session: session
            )
        }
    }


    private var heroCard: some View {
        ReportCard(title: displayedYear == nil ? "累计实际支出" : "年度实际支出", symbol: "chart.bar.fill") {
            if report.items.isEmpty {
                ContentUnavailableView("所选期间没有付款", systemImage: "banknote")
                    .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 28) {
                        heroSummary
                            .frame(width: 360, alignment: .topLeading)
                        cumulativeTrendChart
                            .frame(maxWidth: .infinity)
                    }
                    VStack(alignment: .leading, spacing: 20) {
                        heroSummary
                        cumulativeTrendChart
                    }
                }
            }
        }
    }

    private var heroSummary: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AppLocalization.format("%d 笔付款", report.items.count))
                .font(.title2.weight(.semibold))
            if let chartCurrency {
                Text("≈ \(Money.display(report.currencyAmount, currency: chartCurrency, style: currencyDisplayStyle))")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .help(exchangeRateQuote?.disclosure ?? "按基准货币折算")
            }
            Text(periodDescription)
                .font(.callout)
                .foregroundStyle(.secondary)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 145), spacing: 10)],
                spacing: 10
            ) {
                ForEach(report.currencyTotals) { total in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(currencyDisplayStyle.label(for: total.currency))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(totalText(total))
                            .font(.system(.title2, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                        Text(AppLocalization.format("%d 笔", total.paymentCount))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
                }
            }
        }
    }

    private var cumulativeTrendChart: some View {
        ReportTrendChart(
            actual: cumulativeTrendPoints,
            projected: [],
            currency: chartCurrency,
            currencyDisplayStyle: currencyDisplayStyle,
            presentation: .cumulative
        )
        .frame(height: 230)
        .accessibilityLabel("累计实际支出走势")
    }

    private var statusStrip: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 12) {
                ReportMetric(
                    title: "当前有效",
                    value: String(session.analytics.effectiveRecurringCount + session.analytics.effectiveLifetimeCount),
                    detail: AppLocalization.format(
                        "周期 %d · 终生 %d",
                        session.analytics.effectiveRecurringCount,
                        session.analytics.effectiveLifetimeCount
                    ),
                    symbol: "checkmark.circle"
                )
                ReportMetric(
                    title: "已过期",
                    value: String(session.analytics.expiredCount),
                    detail: "按今天计算",
                    symbol: "exclamationmark.circle"
                )
                ReportMetric(
                    title: "待续费",
                    value: String(session.automaticRenewalDueItems.count),
                    detail: "已到确认日期",
                    symbol: "arrow.clockwise.circle"
                )
                ReportMetric(
                    title: "付款记录",
                    value: String(report.items.count),
                    detail: displayedYear.map { AppLocalization.format("%d 年", $0) }
                        ?? AppLocalization.string("全部历史"),
                    symbol: "creditcard"
                )
            }
        }
    }

    private var insightCard: some View {
        ReportCard(
            title: "支出洞察",
            symbol: "sparkles",
            minimumHeight: nil,
            expandsVertically: false
        ) {
            if let chartCurrency {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        insightMetrics(currency: chartCurrency)
                    }
                    .frame(minWidth: 796, maxWidth: .infinity)

                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(minimum: 190), spacing: 12),
                            count: 2
                        ),
                        spacing: 12
                    ) {
                        insightMetrics(currency: chartCurrency)
                    }
                    .frame(minWidth: 392)

                    VStack(spacing: 12) {
                        insightMetrics(currency: chartCurrency)
                    }
                }
            } else {
                ContentUnavailableView("暂无洞察数据", systemImage: "sparkles")
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
    }

    private func dailyHeatmapCard(year: Int) -> some View {
        ReportCard(
            title: "每日支出",
            symbol: "calendar.day.timeline.leading",
            headerAccessory: { reportCurrencyBadge }
        ) {
            if let heatmap = report.heatmap, let chartCurrency {
                ReportDailyHeatmap(
                    model: heatmap,
                    currency: chartCurrency,
                    currencyDisplayStyle: currencyDisplayStyle
                )
            } else {
                ContentUnavailableView("暂无每日支出", systemImage: "calendar")
                    .frame(maxWidth: .infinity, minHeight: 180)
            }
        }
    }
    @ViewBuilder
    private func insightMetrics(currency: CurrencyCode) -> some View {
        insightMetric(
            title: displayedYear == nil ? "单笔平均" : "较上年",
            value: comparisonText(currency: currency),
            detail: nil,
            symbol: "arrow.up.right"
        )
        insightMetric(
            title: "支出最高期间",
            value: peakPeriodText(currency: currency),
            detail: "按当前报告粒度",
            symbol: "chart.bar.fill"
        )
        insightMetric(
            title: "最高订阅",
            value: topSubscriptionText,
            detail: nil,
            symbol: "crown"
        )
        insightMetric(
            title: "有付款日期",
            value: String(report.uniquePaymentDayCount),
            detail: AppLocalization.format("共 %d 笔付款", report.items.count),
            symbol: "calendar.badge.checkmark"
        )
    }

    private func insightMetric(
        title: String,
        value: String,
        detail: String?,
        symbol: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(AppLocalization.string(title), systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .lineLimit(1)
            if let detail {
                Text(AppLocalization.string(detail))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(
            minWidth: 190,
            maxWidth: .infinity,
            minHeight: 86,
            alignment: .topLeading
        )
        .padding(14)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 12))
    }

    private var trendCard: some View {
        ReportCard(
            title: displayedYear == nil ? "年度支出走势" : "月度支出走势",
            symbol: "chart.xyaxis.line",
            headerAccessory: { reportCurrencyBadge }
        ) {
            let projections = displayedYear == nil ? [] : projectedTrendPoints
            if chartCurrency != nil,
               trendPoints.contains(where: { $0.amount != 0 })
                || projections.contains(where: { $0.amount != 0 }) {
                ReportTrendChart(
                    actual: trendPoints,
                    projected: projections,
                    currency: chartCurrency,
                    currencyDisplayStyle: currencyDisplayStyle,
                    presentation: .periodic
                )
                .frame(height: 250)
            } else {
                ContentUnavailableView("该币种没有实际或预计支出", systemImage: "chart.bar")
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
        }
    }

    private var categoryCard: some View {
        ReportCard(title: "支出构成", symbol: "chart.pie.fill") {
            if let chartCurrency, !categoryTotals.isEmpty {
                VStack(spacing: 16) {
                    ReportCompositionChart(
                        values: categoryTotals.map {
                            ReportCompositionValue(
                                id: $0.category.rawValue,
                                label: $0.category.title,
                                amount: $0.amount,
                                count: $0.paymentCount
                            )
                        },
                        currency: chartCurrency,
                        currencyDisplayStyle: currencyDisplayStyle
                    )
                    .frame(height: 230)
                    VStack(spacing: 8) {
                        ForEach(categoryTotals) { total in
                            HStack {
                                Text(total.category.title)
                                Spacer()
                                Text(Money.display(
                                    total.amount,
                                    currency: chartCurrency,
                                    style: currencyDisplayStyle
                                ))
                                .monospacedDigit()
                                Text(AppLocalization.format("%d 笔", total.paymentCount))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 56, alignment: .trailing)
                            }
                            .font(.callout)
                            .help("\(total.category.title) · \(Money.display(total.amount, currency: chartCurrency, style: currencyDisplayStyle)) · \(total.paymentCount) 笔")
                        }
                    }
                }
            } else {
                ContentUnavailableView("暂无构成数据", systemImage: "chart.pie")
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
        }
        .frame(minWidth: 360)
    }

    private var paymentKindCard: some View {
        ReportCard(title: "付款类型", symbol: "square.stack.3d.up.fill") {
            if let chartCurrency, !kindTotals.isEmpty {
                VStack(spacing: 16) {
                    ReportCompositionChart(
                        values: kindTotals.map {
                            ReportCompositionValue(
                                id: $0.kind.rawValue,
                                label: $0.kind.title,
                                amount: $0.amount,
                                count: $0.paymentCount
                            )
                        },
                        currency: chartCurrency,
                        currencyDisplayStyle: currencyDisplayStyle
                    )
                    .frame(height: 230)
                    totalRows(kindTotals.map {
                        ($0.kind.title, $0.amount, $0.paymentCount)
                    }, currency: chartCurrency)
                }
            } else {
                ContentUnavailableView("暂无付款类型数据", systemImage: "square.stack.3d.up")
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
        }
        .frame(minWidth: 360)
    }

    private var currencyCard: some View {
        ReportCard(title: "币种分布", symbol: "coloncurrencysign.circle") {
            if selectedTotals.isEmpty {
                ContentUnavailableView("暂无币种数据", systemImage: "coloncurrencysign.circle")
                    .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                VStack(spacing: 0) {
                    ForEach(selectedTotals) { total in
                        HStack(spacing: 12) {
                            Text(currencyDisplayStyle.label(for: total.currency))
                                .font(.headline)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(totalText(total))
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                Text(AppLocalization.format("%d 笔", total.paymentCount))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 10)
                        .help("\(currencyDisplayStyle.label(for: total.currency)) · \(totalText(total)) · \(total.paymentCount) 笔 · 不换汇")
                        if total.id != selectedTotals.last?.id { Divider() }
                    }
                }
            }
        }
        .frame(minWidth: 360)
    }

    private var topSubscriptionsCard: some View {
        ReportCard(title: "订阅支出排行", symbol: "list.number") {
            if let chartCurrency, !subscriptionTotals.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(subscriptionTotals.prefix(10).enumerated()), id: \.element.id) { index, total in
                        Button {
                            session.presentDetails(for: total.subscriptionID)
                        } label: {
                            HStack(spacing: 10) {
                                Text(index + 1, format: .number)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)
                                ServiceIconView(
                                    iconResourceName: total.iconResourceName,
                                    iconURLString: total.iconURLString,
                                    fallbackSeed: total.subscriptionName,
                                    size: 28
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(total.subscriptionName).lineLimit(1)
                                    Text(AppLocalization.format("%d 笔", total.paymentCount))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Text(originalPaymentTotalsText(
                                    total.originalTotals,
                                    style: currencyDisplayStyle
                                ))
                                    .fontWeight(.medium)
                                    .monospacedDigit()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("打开订阅详情")
                        .help("第 \(index + 1) 名 · \(total.subscriptionName) · \(originalPaymentTotalsText(total.originalTotals, style: currencyDisplayStyle)) · 折算约 \(Money.display(total.amount, currency: chartCurrency, style: currencyDisplayStyle)) · \(total.paymentCount) 笔")
                        if total.id != subscriptionTotals.prefix(10).last?.id { Divider() }
                    }
                }
            } else {
                ContentUnavailableView("暂无订阅排行", systemImage: "list.number")
                    .frame(maxWidth: .infinity, minHeight: 180)
            }
        }
        .frame(minWidth: 360)
    }


    private var subscriptionTreemapCard: some View {
        ReportCard(title: "钱花在哪里", symbol: "rectangle.3.group.fill") {
            if let chartCurrency, !subscriptionTotals.isEmpty {
                ReportTreemap(
                    totals: subscriptionTotals,
                    currency: chartCurrency,
                    currencyDisplayStyle: currencyDisplayStyle,
                    onOpen: session.presentDetails(for:)
                )
            } else {
                ContentUnavailableView("暂无订阅构成", systemImage: "rectangle.3.group")
                    .frame(maxWidth: .infinity, minHeight: 240)
            }
        }
    }

    private var checkupCard: some View {
        ReportCard(title: "体检", symbol: "stethoscope") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(reportCheckups) { checkup in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(checkup.color)
                            .frame(width: 8, height: 8)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(AppLocalization.string(checkup.title)).font(.callout.weight(.semibold))
                            Text(AppLocalization.string(checkup.detail)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 9)
                    if checkup.id != reportCheckups.last?.id { Divider() }
                }
            }
        }
        .frame(minWidth: 360)
    }

    private var reportCheckups: [ReportCheckup] {
        var values: [ReportCheckup] = []
        if session.analytics.expiredCount > 0 {
            values.append(.init(id: "expired", title: AppLocalization.format("%d 项订阅已过期", session.analytics.expiredCount), detail: "检查是否需要续费、停用或修正到期日期。", color: .orange))
        }
        if session.analytics.unknownDateCount > 0 {
            values.append(.init(id: "unknown", title: AppLocalization.format("%d 项周期订阅缺少日期", session.analytics.unknownDateCount), detail: "补充日期后才能进入到期提醒和成本预估。", color: .orange))
        }
        if !session.automaticRenewalDueItems.isEmpty {
            values.append(.init(id: "renewal", title: AppLocalization.format("%d 项待确认续费", session.automaticRenewalDueItems.count), detail: "这些项目已到自动续费确认日期。", color: .red))
        }
        if report.items.isEmpty {
            values.append(.init(id: "payments", title: "所选期间尚无付款记录", detail: "当前价格不会自动成为实际支出。", color: .secondary))
        }
        if values.isEmpty {
            values.append(.init(id: "healthy", title: "当前未发现需要处理的问题", detail: "日期、续费确认和付款记录状态正常。", color: .green))
        }
        return values
    }

    private var paymentDetailsCard: some View {
        let items = selectedPaymentMonthItems
        let previewItems = items.prefix(10)
        return ReportCard(
            title: "付款明细",
            symbol: "list.bullet.rectangle",
            headerAccessory: { paymentMonthPicker }
        ) {
            VStack(alignment: .leading, spacing: 0) {
                if items.isEmpty {
                    ContentUnavailableView(
                        "所选月份没有付款",
                        systemImage: "calendar.badge.checkmark",
                        description: Text(monthGroupTitle(selectedPaymentMonth))
                    )
                    .frame(maxWidth: .infinity, minHeight: 180)
                } else {
                    HStack {
                        Text(monthGroupTitle(selectedPaymentMonth))
                            .font(.headline)
                        Spacer()
                        Text(AppLocalization.format("%d 笔", items.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 6)
                    ForEach(previewItems) { payment in
                        ReportPaymentDetailRow(payment: payment) {
                            session.presentDetails(for: $0)
                        }
                        if payment.id != previewItems.last?.id { Divider() }
                    }
                }
                Divider()
                    .padding(.top, 8)
                HStack {
                    Spacer()
                    Button {
                        isPresentingPaymentDetails = true
                    } label: {
                        Label("打开付款明细", systemImage: "rectangle.on.rectangle")
                    }
                    .buttonStyle(.glass)
                }
                .padding(.top, 12)
            }
        }
    }

    private var paymentMonthPicker: some View {
        Picker(AppLocalization.string("付款月份"), selection: $selectedPaymentMonth) {
            ForEach(paymentMonthOptions, id: \.self) { month in
                Text(monthGroupTitle(month)).tag(month)
            }
        }
        .fixedSize()
        .accessibilityLabel(AppLocalization.string("付款明细月份"))
    }

    @ViewBuilder
    private var reportCurrencyBadge: some View {
        if let chartCurrency {
            Text("≈ \(currencyDisplayStyle.label(for: chartCurrency))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .help(exchangeRateQuote?.disclosure ?? "按基准货币折算")
                .accessibilityLabel("统计基准货币：\(currencyDisplayStyle.label(for: chartCurrency))")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { stepYear(-1) } label: {
                Label("上一年", systemImage: "chevron.left")
            }
            .disabled(!canStepYear(-1))
            Picker("报告期间", selection: $selectedYear) {
                Text("全部").tag(Optional<Int>.none)
                ForEach(availableYears, id: \.self) { year in
                    Text(String(year)).tag(Optional(year))
                }
            }
            .fixedSize()
            .accessibilityLabel("报告期间")
            Button { stepYear(1) } label: {
                Label("下一年", systemImage: "chevron.right")
            }
            .disabled(!canStepYear(1))
            Button { reload() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .help("刷新报告")
        }
    }


    private var selectedTotals: [PaymentCurrencyTotal] {
        report.currencyTotals
    }

    private var availableYears: [Int] {
        feature.snapshot.availableYears(including: session.referenceDate.year)
    }


    private var categoryTotals: [PaymentCategoryTotal] {
        report.categoryTotals
    }

    private var kindTotals: [PaymentKindTotal] {
        report.kindTotals
    }

    private var subscriptionTotals: [PaymentSubscriptionTotal] {
        report.subscriptionTotals
    }

    private var paymentMonthOptions: [CalendarMonth] {
        if let displayedYear {
            return (1...12).reversed().map { CalendarMonth(year: displayedYear, month: $0) }
        }
        let current = CalendarMonth(containing: session.referenceDate)
        return Set(paymentMonthGroups.map(\.month) + [current]).sorted {
            if $0.year != $1.year { return $0.year > $1.year }
            return $0.month > $1.month
        }
    }

    private var selectedPaymentMonthItems: [PaymentActivityItem] {
        paymentMonthGroups.first { $0.month == selectedPaymentMonth }?.items ?? []
    }

    private var trendPoints: [ReportTrendPoint] {
        if displayedYear != nil {
            return report.monthlyTotals.map { total in
                ReportTrendPoint(
                    id: String(total.month),
                    label: monthLabel(total.month),
                    amount: total.amount,
                    paymentCount: total.paymentCount,
                    originalTotals: originalTotals(
                        for: report.items.filter { $0.paymentDate.month == total.month }
                    )
                )
            }
        }
        return report.yearlyTotals.map { total in
            ReportTrendPoint(
                id: String(total.year),
                label: String(total.year),
                amount: total.amount,
                paymentCount: total.paymentCount,
                originalTotals: originalTotals(
                    for: report.items.filter { $0.paymentDate.year == total.year }
                )
            )
        }
    }

    private var cumulativeTrendPoints: [ReportTrendPoint] {
        var cumulativeAmount = Decimal.zero
        var cumulativeCount = 0
        var cumulativeOriginals: [CurrencyCode: PaymentCurrencyTotal] = [:]
        return trendPoints.map { point in
            cumulativeAmount += point.amount
            cumulativeCount += point.paymentCount
            for total in point.originalTotals {
                let previous = cumulativeOriginals[total.currency]
                cumulativeOriginals[total.currency] = PaymentCurrencyTotal(
                    currency: total.currency,
                    amount: (previous?.amount ?? 0) + total.amount,
                    paymentCount: (previous?.paymentCount ?? 0) + total.paymentCount
                )
            }
            return ReportTrendPoint(
                id: point.id,
                label: point.label,
                amount: cumulativeAmount,
                paymentCount: cumulativeCount,
                originalTotals: cumulativeOriginals.values.sorted {
                    $0.currency.rawValue < $1.currency.rawValue
                }
            )
        }
    }

    private var projectedTrendPoints: [ReportTrendPoint] {
        if displayedYear != nil {
            return report.projectedMonthlyTotals.map {
                ReportTrendPoint(
                    id: "projected-\($0.month)",
                    label: monthLabel($0.month),
                    amount: $0.amount,
                    paymentCount: $0.paymentCount,
                    originalTotals: []
                )
            }
        }
        return report.projectedYearlyTotals.map {
            ReportTrendPoint(
                id: "projected-\($0.year)",
                label: String($0.year),
                amount: $0.amount,
                paymentCount: $0.renewalCount,
                originalTotals: []
            )
        }
    }

    private func originalTotals(for items: [PaymentActivityItem]) -> [PaymentCurrencyTotal] {
        Dictionary(grouping: items, by: { $0.money.currency }).map { currency, values in
            PaymentCurrencyTotal(
                currency: currency,
                amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
                paymentCount: values.count
            )
        }.sorted { $0.currency.rawValue < $1.currency.rawValue }
    }


    private func defaultPaymentMonth(for year: Int?) -> CalendarMonth {
        if let year {
            return CalendarMonth(year: year, month: session.referenceDate.month)
        }
        return CalendarMonth(containing: session.referenceDate)
    }

    private func monthGroupTitle(_ month: CalendarMonth) -> String {
        AppLocalization.yearMonth(month.firstDay.date())
    }

    private var periodDescription: String {
        displayedYear.map { AppLocalization.format("%d 年 1 月 1 日至 12 月 31 日", $0) }
            ?? AppLocalization.string("从第一笔付款至今")
    }

    private func totalText(_ total: PaymentCurrencyTotal) -> String {
        Money.display(total.amount, currency: total.currency, style: currencyDisplayStyle)
    }

    private func monthLabel(_ month: Int) -> String {
        guard let date = LocalDate(year: 2000, month: month, day: 1) else { return String(month) }
        return date.date().formatted(
            .dateTime.month(.abbreviated).locale(AppLocalization.activeLocale)
        )
    }
    private func comparisonText(currency: CurrencyCode) -> String {
        let currentAmount = report.currencyAmount
        guard displayedYear != nil else {
            guard report.currencyPaymentCount > 0 else { return "—" }
            return Money.display(
                currentAmount / Decimal(report.currencyPaymentCount),
                currency: currency,
                style: currencyDisplayStyle
            )
        }
        guard let previousAmount = report.previousYearAmount,
              previousAmount != 0 else {
            return AppLocalization.string("无上年数据")
        }
        let percent = NSDecimalNumber(
            decimal: (currentAmount - previousAmount) / previousAmount * 100
        ).doubleValue
        return String(format: "%+.1f%%", percent)
    }

    private func peakPeriodText(currency: CurrencyCode) -> String {
        guard let peak = trendPoints.max(by: { $0.amount < $1.amount }), peak.amount > 0 else {
            return "—"
        }
        return "\(peak.label) · \(Money.display(peak.amount, currency: currency, style: currencyDisplayStyle))"
    }

    private var topSubscriptionText: String {
        guard let top = subscriptionTotals.first else { return "—" }
        return "\(top.subscriptionName) · \(originalPaymentTotalsText(top.originalTotals, style: currencyDisplayStyle))"
    }

    private func totalRows(
        _ rows: [(label: String, amount: Decimal, count: Int)],
        currency: CurrencyCode
    ) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack {
                    Text(row.label)
                    Spacer()
                    Text(Money.display(row.amount, currency: currency, style: currencyDisplayStyle))
                        .monospacedDigit()
                    Text(AppLocalization.format("%d 笔", row.count))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                }
                .font(.callout)
            }
        }
    }


    private func canStepYear(_ direction: Int) -> Bool {
        guard let selectedYear else { return false }
        return availableYears.contains(selectedYear + direction)
    }

    private func stepYear(_ direction: Int) {
        guard let selectedYear, canStepYear(direction) else { return }
        self.selectedYear = selectedYear + direction
    }

    private func rebuildReport() async {
        reportGeneration &+= 1
        let currentGeneration = reportGeneration
        let year = selectedYear
        let requestedBaseCurrency = baseCurrency
        isBuildingReport = true
        defer {
            if currentGeneration == reportGeneration { isBuildingReport = false }
        }
        do {
            let currencies = feature.snapshot.reportCurrencies(year: year)
            let quote: ExchangeRateQuote
            if currencies.isEmpty || currencies == Set([requestedBaseCurrency]) {
                quote = ExchangeRateQuote(
                    baseCurrency: requestedBaseCurrency,
                    date: session.referenceDate.displayText,
                    ratesPerBaseUnit: [requestedBaseCurrency: 1],
                    isStale: false,
                    source: .identity
                )
            } else {
                quote = try await services.exchangeRates.latestQuote(
                    baseCurrency: requestedBaseCurrency,
                    currencies: currencies
                )
            }
            let next = try await feature.report(
                year: year,
                baseCurrency: requestedBaseCurrency,
                exchangeRateQuote: quote
            )
            guard !Task.isCancelled, currentGeneration == reportGeneration else { return }
            exchangeRateQuote = quote
            exchangeRateError = nil
            applyReport(next, year: year)
        } catch {
            let next = await feature.reportWithoutConversion(
                year: year,
                baseCurrency: requestedBaseCurrency
            )
            guard !Task.isCancelled, currentGeneration == reportGeneration else { return }
            exchangeRateQuote = nil
            exchangeRateError = PresentedError(error, title: "无法换算报告")
            applyReport(next, year: year)
        }
    }

    private func applyReport(_ next: PaymentReportSnapshot, year: Int?) {
        report = next
        paymentMonthGroups = next.monthGroups
        displayedYear = year
        selectedPaymentMonth = defaultPaymentMonth(for: year)
        hasBuiltReport = true
    }

    private func reload() {
        Task {
            await feature.load(
                using: services,
                request: paymentActivityLoadRequest,
                force: true
            )
            guard feature.hasLoaded else { return }
            await rebuildReport()
        }
    }
}
private func originalPaymentTotalsText(
    _ totals: [PaymentCurrencyTotal],
    style: CurrencyDisplayStyle
) -> String {
    totals.map {
        Money.display($0.amount, currency: $0.currency, style: style)
    }.joined(separator: " · ")
}

private struct ReportPaymentDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selectedMonth: CalendarMonth

    let monthOptions: [CalendarMonth]
    let monthGroups: [PaymentMonthGroup]
    @Bindable var session: WindowSession

    private var items: [PaymentActivityItem] {
        monthGroups.first { $0.month == selectedMonth }?.items ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(AppLocalization.string("付款明细"), systemImage: "list.bullet.rectangle")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text(AppLocalization.string("付款月份"))
                    .font(.callout)
                Picker(AppLocalization.string("付款月份"), selection: $selectedMonth) {
                    ForEach(monthOptions, id: \.self) { month in
                        Text(AppLocalization.yearMonth(month.firstDay.date()))
                            .tag(month)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            Divider()

            if items.isEmpty {
                ContentUnavailableView(
                    "所选月份没有付款",
                    systemImage: "calendar.badge.checkmark",
                    description: Text(monthTitle)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text(monthTitle)
                            .font(.headline)
                        Spacer()
                        Text(AppLocalization.format("%d 笔", items.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { payment in
                                ReportPaymentDetailRow(payment: payment) { id in
                                    dismiss()
                                    Task { @MainActor in
                                        await Task.yield()
                                        session.presentDetails(for: id)
                                    }
                                }
                                if payment.id != items.last?.id { Divider() }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .scrollIndicators(.automatic)
                }
            }

            Divider()
            HStack {
                Text(AppLocalization.format("%d 笔付款", items.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glass)
            }
            .padding(16)
        }
        .frame(minWidth: 760, idealWidth: 900, minHeight: 560, idealHeight: 720)
        .presentationSizing(.fitted)
    }

    private var monthTitle: String {
        AppLocalization.yearMonth(selectedMonth.firstDay.date())
    }
}

private struct ReportPaymentDetailRow: View {
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle

    let payment: PaymentActivityItem
    let onOpen: @MainActor (UUID) -> Void

    var body: some View {
        Button {
            onOpen(payment.subscriptionID)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ServiceIconView(
                    iconResourceName: payment.iconResourceName,
                    iconURLString: payment.iconURLString,
                    fallbackSeed: payment.subscriptionName,
                    size: 32
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(payment.subscriptionName)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Text(payment.kind.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(payment.paymentDate.displayText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let coverageText {
                        Text(coverageText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !payment.note.isEmpty {
                        Text(payment.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(payment.money.displayText(style: currencyDisplayStyle))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    if payment.attachmentCount > 0 {
                        Label("\(payment.attachmentCount)", systemImage: "photo.on.rectangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 9)
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开订阅详情")
        .help(hoverText)
    }

    private var hoverText: String {
        var values = [
            payment.subscriptionName,
            payment.paymentDate.displayText,
            payment.kind.title,
            payment.money.displayText(style: currencyDisplayStyle),
        ]
        if let coverageText { values.append(coverageText) }
        if !payment.note.isEmpty { values.append(payment.note) }
        if payment.attachmentCount > 0 {
            values.append(AppLocalization.format("%d 张消费截图", payment.attachmentCount))
        }
        return values.joined(separator: " · ")
    }

    private var coverageText: String? {
        switch (payment.periodStart, payment.periodEnd) {
        case let (start?, end?): AppLocalization.format("覆盖 %@ 至 %@", start.displayText, end.displayText)
        case let (start?, nil): AppLocalization.format("覆盖开始 %@", start.displayText)
        case let (nil, end?): AppLocalization.format("覆盖至 %@", end.displayText)
        case (nil, nil): nil
        }
    }
}


private struct ReportCompositionValue: Identifiable {
    let id: String
    let label: String
    let amount: Decimal
    let count: Int

    var doubleAmount: Double { NSDecimalNumber(decimal: amount).doubleValue }
}

private struct ReportCompositionChart: View {
    let values: [ReportCompositionValue]
    let currency: CurrencyCode
    let currencyDisplayStyle: CurrencyDisplayStyle

    @State private var hoveredID: String?

    var body: some View {
        Chart(values) { value in
            SectorMark(
                angle: .value("金额", value.doubleAmount),
                innerRadius: .ratio(0.62),
                angularInset: 1.5
            )
            .foregroundStyle(by: .value("分类", value.label))
            .opacity(hoveredID == nil || hoveredID == value.id ? 1 : 0.32)
            .cornerRadius(3)
        }
        .chartLegend(position: .bottom, alignment: .leading, spacing: 10)
        .chartOverlay { proxy in hoverOverlay(proxy: proxy) }
        .overlay(alignment: .topTrailing) {
            if let value = values.first(where: { $0.id == hoveredID }) {
                tooltip(value)
            }
        }
    }

    private func hoverOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard let plotFrame = proxy.plotFrame else { return }
                        let frame = geometry[plotFrame]
                        let center = CGPoint(x: frame.midX, y: frame.midY)
                        let dx = location.x - center.x
                        let dy = location.y - center.y
                        let radius = hypot(dx, dy)
                        guard radius >= min(frame.width, frame.height) * 0.22,
                              radius <= min(frame.width, frame.height) * 0.52 else {
                            hoveredID = nil
                            return
                        }
                        var angle = atan2(dx, -dy)
                        if angle < 0 { angle += 2 * .pi }
                        hoveredID = value(at: angle / (2 * .pi))?.id
                    case .ended:
                        hoveredID = nil
                    }
                }
        }
    }

    private func value(at fraction: Double) -> ReportCompositionValue? {
        let total = values.reduce(Decimal.zero) { $0 + $1.amount }
        guard total > 0 else { return nil }
        let target = total * Decimal(fraction)
        var running = Decimal.zero
        for value in values {
            running += value.amount
            if target <= running { return value }
        }
        return values.last
    }

    private func tooltip(_ value: ReportCompositionValue) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value.label).font(.caption.weight(.semibold))
            Text(AppLocalization.format(
                "%@ · %d 笔",
                Money.display(value.amount, currency: currency, style: currencyDisplayStyle),
                value.count
            ))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
    }
}

private enum ReportTrendPresentation {
    case periodic
    case cumulative
}

private struct ReportTrendChart: View {
    let actual: [ReportTrendPoint]
    let projected: [ReportTrendPoint]
    let currency: CurrencyCode?
    let currencyDisplayStyle: CurrencyDisplayStyle
    let presentation: ReportTrendPresentation

    @State private var hoveredLabel: String?

    var body: some View {
        Chart {
            if presentation == .cumulative {
                ForEach(actual) { point in
                    AreaMark(x: .value("期间", point.label), y: .value("实际累计", point.doubleAmount))
                        .foregroundStyle(Color.primary.opacity(0.10))
                    LineMark(x: .value("期间", point.label), y: .value("实际累计", point.doubleAmount))
                        .foregroundStyle(Color.primary)
                        .lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                ForEach(projected) { point in
                    LineMark(x: .value("期间", point.label), y: .value("含预计累计", point.doubleAmount))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(.init(lineWidth: 2, dash: [7, 5]))
                }
            } else {
                ForEach(actual) { point in
                    BarMark(x: .value("期间", point.label), y: .value("实际", point.doubleAmount))
                        .foregroundStyle(Color.primary.opacity(0.78))
                        .cornerRadius(4)
                }
                ForEach(projected) { point in
                    BarMark(x: .value("期间", point.label), y: .value("预计自动续费", point.doubleAmount))
                        .foregroundStyle(Color.accentColor.opacity(0.40))
                        .cornerRadius(4)
                }
            }
            if let hoveredLabel {
                RuleMark(x: .value("期间", hoveredLabel))
                    .foregroundStyle(.secondary.opacity(0.45))
            }
        }
        .chartLegend(position: .bottom, alignment: .leading, spacing: 12)
        .chartYAxis { AxisMarks(position: .leading) }
        .chartYScale(domain: 0...maximum)
        .chartOverlay { proxy in hoverOverlay(proxy: proxy) }
        .overlay(alignment: .topLeading) {
            if let hoveredLabel {
                tooltip(label: hoveredLabel)
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    private var maximum: Double {
        max(1, (actual + projected).map(\.doubleAmount).max() ?? 0) * 1.08
    }

    private func hoverOverlay(proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard let plotFrame = proxy.plotFrame else { return }
                        let x = location.x - geometry[plotFrame].origin.x
                        hoveredLabel = proxy.value(atX: x, as: String.self)
                    case .ended:
                        hoveredLabel = nil
                    }
                }
        }
    }

    private func tooltip(label: String) -> some View {
        let actualPoint = actual.first { $0.label == label }
        let projectedPoint = projected.first { $0.label == label }
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.semibold))
            if let currency, let actualPoint {
                if actualPoint.originalTotals.count > 1 {
                    Text(AppLocalization.format(
                        "换算总费用 ≈ %@ · %d 笔",
                        Money.display(actualPoint.amount, currency: currency, style: currencyDisplayStyle),
                        actualPoint.paymentCount
                    ))
                        .font(.caption2)
                    ForEach(actualPoint.originalTotals) { total in
                        Text(AppLocalization.format(
                            "%@ 实际支出 %@ · %d 笔",
                            total.currency.rawValue,
                            Money.display(total.amount, currency: total.currency, style: currencyDisplayStyle),
                            total.paymentCount
                        ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if let total = actualPoint.originalTotals.first {
                    Text(AppLocalization.format(
                        "实际 %@ · %d 笔",
                        Money.display(total.amount, currency: total.currency, style: currencyDisplayStyle),
                        total.paymentCount
                    ))
                        .font(.caption2)
                }
            }
            if let currency, let projectedPoint, projectedPoint.amount > 0 {
                Text(AppLocalization.format(
                    "预计自动续费 %@ · %d 项",
                    Money.display(projectedPoint.amount, currency: currency, style: currencyDisplayStyle),
                    projectedPoint.paymentCount
                ))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
    }
}

private struct ReportCheckup: Identifiable {
    let id: String
    let title: String
    let detail: String
    let color: Color
}

private struct ReportTreemap: View {
    let totals: [PaymentSubscriptionTotal]
    let currency: CurrencyCode
    let currencyDisplayStyle: CurrencyDisplayStyle
    let onOpen: (UUID) -> Void

    private var visible: [PaymentSubscriptionTotal] { Array(totals.prefix(30)) }
    private var totalAmount: Decimal { visible.reduce(Decimal.zero) { $0 + $1.amount } }
    private var groups: [TreemapGroup] {
        Dictionary(grouping: visible, by: \.category).map { category, values in
            TreemapGroup(
                category: category,
                values: values.sorted { $0.amount > $1.amount },
                amount: values.reduce(Decimal.zero) { $0 + $1.amount }
            )
        }.sorted {
            if $0.amount != $1.amount { return $0.amount > $1.amount }
            return $0.category.rawValue < $1.category.rawValue
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let groupRects = SquarifiedTreemap.layout(
                values: groups.map(\.amount),
                in: bounds
            )
            ZStack(alignment: .topLeading) {
                ForEach(groupRects, id: \.index) { layout in
                    if groups.indices.contains(layout.index) {
                        groupView(groups[layout.index], rect: layout.rect.insetBy(dx: 2, dy: 2))
                    }
                }
            }
        }
        .frame(height: 400)
    }

    private func groupView(_ group: TreemapGroup, rect: CGRect) -> some View {
        let showsHeader = rect.width > 100 && rect.height > 76
        let headerHeight: CGFloat = showsHeader ? 25 : 0
        let contentBounds = CGRect(
            x: 0,
            y: headerHeight,
            width: rect.width,
            height: max(0, rect.height - headerHeight)
        )
        let itemRects = SquarifiedTreemap.layout(
            values: group.values.map(\.amount),
            in: contentBounds
        )
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(categoryColor(group.category).opacity(0.14))
            if showsHeader {
                HStack(spacing: 6) {
                    Image(systemName: categorySymbol(group.category))
                    Text(group.category.title)
                        .fontWeight(.semibold)
                    Spacer(minLength: 4)
                    Text(Money.display(group.amount, currency: currency, style: currencyDisplayStyle))
                        .monospacedDigit()
                }
                .font(.caption)
                .padding(.horizontal, 8)
                .frame(width: rect.width, height: headerHeight)
            }
            ForEach(itemRects, id: \.index) { layout in
                if group.values.indices.contains(layout.index) {
                    tile(
                        group.values[layout.index],
                        rect: layout.rect.insetBy(dx: 1.5, dy: 1.5),
                        color: categoryColor(group.category)
                    )
                }
            }
        }
        .frame(width: rect.width, height: rect.height)
        .clipShape(.rect(cornerRadius: 10))
        .offset(x: rect.minX, y: rect.minY)
        .help(groupHoverText(group))
    }

    private func tile(
        _ total: PaymentSubscriptionTotal,
        rect: CGRect,
        color: Color
    ) -> some View {
        let side = min(rect.width, rect.height)
        let showsText = rect.width > 96 && rect.height > 68
        let iconSize = min(38, max(14, side * (showsText ? 0.32 : 0.55)))
        return Button {
            onOpen(total.subscriptionID)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ServiceIconView(
                    iconResourceName: total.iconResourceName,
                    iconURLString: total.iconURLString,
                    fallbackSeed: total.subscriptionName,
                    size: iconSize
                )
                if showsText {
                    Text(total.subscriptionName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if rect.height > 100 {
                        Text(originalPaymentTotalsText(
                            total.originalTotals,
                            style: currencyDisplayStyle
                        ))
                            .font(.caption2)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
            .padding(7)
            .frame(width: rect.width, height: rect.height, alignment: .topLeading)
            .background(color.opacity(0.24), in: .rect(cornerRadius: 7))
            .contentShape(.rect(cornerRadius: 7))
            .clipped()
        }
        .buttonStyle(.plain)
        .offset(x: rect.minX, y: rect.minY)
        .help(tileHoverText(total))
        .accessibilityLabel("\(total.subscriptionName)，\(originalPaymentTotalsText(total.originalTotals, style: currencyDisplayStyle))")
    }

    private func groupHoverText(_ group: TreemapGroup) -> String {
        let share = totalAmount > 0
            ? NSDecimalNumber(decimal: group.amount / totalAmount * 100).doubleValue
            : 0
        return AppLocalization.format(
            "%@ · %@ · %d 项 · %.1f%%",
            group.category.title,
            Money.display(group.amount, currency: currency, style: currencyDisplayStyle),
            group.values.count,
            share
        )
    }

    private func tileHoverText(_ total: PaymentSubscriptionTotal) -> String {
        let groupAmount = groups.first { $0.category == total.category }?.amount ?? 0
        let reportShare = totalAmount > 0
            ? NSDecimalNumber(decimal: total.amount / totalAmount * 100).doubleValue
            : 0
        let groupShare = groupAmount > 0
            ? NSDecimalNumber(decimal: total.amount / groupAmount * 100).doubleValue
            : 0
        return AppLocalization.format(
            "%@ · %@ · 折算约 %@ · %d 笔 · 占分类 %.1f%% · 占总支出 %.1f%%",
            total.subscriptionName,
            originalPaymentTotalsText(total.originalTotals, style: currencyDisplayStyle),
            Money.display(total.amount, currency: currency, style: currencyDisplayStyle),
            total.paymentCount,
            groupShare,
            reportShare
        )
    }

    private func categoryColor(_ category: ServiceCategory) -> Color {
        switch category {
        case .workStudy: .blue
        case .tools: .indigo
        case .vps: .teal
        case .media: .purple
        case .household: .orange
        case .communication: .cyan
        case .food: .green
        case .other: .gray
        }
    }

    private func categorySymbol(_ category: ServiceCategory) -> String {
        switch category {
        case .workStudy: "book.closed"
        case .tools: "wrench.and.screwdriver"
        case .vps: "server.rack"
        case .media: "play.rectangle"
        case .household: "house"
        case .communication: "message"
        case .food: "fork.knife"
        case .other: "square.grid.2x2"
        }
    }
}

private struct TreemapGroup {
    let category: ServiceCategory
    let values: [PaymentSubscriptionTotal]
    let amount: Decimal
}

private struct ReportTrendPoint: Identifiable {
    let id: String
    let label: String
    let amount: Decimal
    let paymentCount: Int
    let originalTotals: [PaymentCurrencyTotal]

    var doubleAmount: Double { NSDecimalNumber(decimal: amount).doubleValue }

    func accessibilityLabel(
        currency: CurrencyCode,
        style: CurrencyDisplayStyle
    ) -> String {
        AppLocalization.format(
            "%@，%@，%d 笔",
            label,
            Money.display(amount, currency: currency, style: style),
            paymentCount
        )
    }
}

private extension PaymentCategoryTotal {
    var doubleAmount: Double { NSDecimalNumber(decimal: amount).doubleValue }
}

private extension PaymentKindTotal {
    var doubleAmount: Double { NSDecimalNumber(decimal: amount).doubleValue }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            opacity: 1
        )
    }
}

private struct ReportDailyHeatmap: View {
    let model: PaymentHeatmapModel
    let currency: CurrencyCode
    let currencyDisplayStyle: CurrencyDisplayStyle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private let labelWidth: CGFloat = 36
    private let topHeight: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let cell = min(
                    18,
                    max(5, (proxy.size.width - labelWidth) / CGFloat(model.columns))
                )
                let gridHeight = topHeight + cell * 7
                ZStack(alignment: .topLeading) {
                    HeatmapCanvas(
                        model: model,
                        palette: palette,
                        cellSize: cell,
                        labelWidth: labelWidth,
                        topHeight: topHeight,
                        borderLineWidth: borderLineWidth
                    )
                    HeatmapHoverOverlay(
                        model: model,
                        currency: currency,
                        currencyDisplayStyle: currencyDisplayStyle,
                        cellSize: cell,
                        labelWidth: labelWidth,
                        topHeight: topHeight
                    )
                }
                .frame(width: labelWidth + CGFloat(model.columns) * cell, height: gridHeight)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 150)
            heatmapLegend
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AppLocalization.format("%d 年每日支出热力图", model.year))
        .accessibilityValue(AppLocalization.format(
            "%d 个付款日期，币种 %@",
            model.actualPaymentDayCount,
            currency.rawValue
        ))
    }

    private var palette: GitHubContributionPalette {
        GitHubContributionPalette(
            appearance: colorScheme == .dark ? .dark : .light,
            contrast: colorSchemeContrast == .increased ? .increased : .standard
        )
    }

    private var borderLineWidth: CGFloat {
        colorSchemeContrast == .increased ? 1 : 0.5
    }

    private var heatmapLegend: some View {
        HStack(spacing: 5) {
            Spacer()
            Text("少")
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(rgb: palette.color(at: level)))
                    .overlay {
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(
                                Color(rgb: palette.border).opacity(palette.borderAlpha),
                                lineWidth: borderLineWidth
                            )
                    }
                    .frame(width: 12, height: 12)
            }
            Text("多")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityLabel("支出热力等级，从少到多")
    }
}

private struct HeatmapCanvas: View {
    let model: PaymentHeatmapModel
    let palette: GitHubContributionPalette
    let cellSize: CGFloat
    let labelWidth: CGFloat
    let topHeight: CGFloat
    let borderLineWidth: CGFloat

    var body: some View {
        Canvas { context, _ in
            for label in model.monthLabels {
                context.draw(
                    Text(label.date.date().formatted(
                        .dateTime.month(.abbreviated).locale(AppLocalization.activeLocale)
                    ))
                        .font(.caption)
                        .foregroundStyle(.secondary),
                    at: CGPoint(x: labelWidth + CGFloat(label.column) * cellSize, y: 8),
                    anchor: .leading
                )
            }
            for (row, key) in [(0, "周一"), (2, "周三"), (4, "周五")] {
                context.draw(
                    Text(AppLocalization.string(key)).font(.caption2).foregroundStyle(.secondary),
                    at: CGPoint(
                        x: 0,
                        y: topHeight + (CGFloat(row) + 0.5) * cellSize
                    ),
                    anchor: .leading
                )
            }
            for (index, cell) in model.cells.enumerated() {
                draw(cell, at: index, context: &context)
            }
        }
    }

    private func draw(
        _ cell: PaymentHeatmapCell,
        at index: Int,
        context: inout GraphicsContext
    ) {
        let inset = max(1, cellSize * 0.10)
        let rect = CGRect(
            x: labelWidth + CGFloat(index / 7) * cellSize + inset,
            y: topHeight + CGFloat(index % 7) * cellSize + inset,
            width: cellSize - inset * 2,
            height: cellSize - inset * 2
        )
        let path = Path(roundedRect: rect, cornerRadius: min(2, cellSize * 0.15))
        context.fill(
            path,
            with: .color(
                Color(rgb: palette.color(at: cell.level)).opacity(cell.isInYear ? 1 : 0.35)
            )
        )
        if cell.isInYear {
            context.stroke(
                path,
                with: .color(Color(rgb: palette.border).opacity(palette.borderAlpha)),
                lineWidth: borderLineWidth
            )
        }
        if cell.isReferenceDate {
            context.stroke(path, with: .color(.orange), lineWidth: max(1, cellSize * 0.12))
        }
    }
}

private struct HeatmapHoverOverlay: View {
    let model: PaymentHeatmapModel
    let currency: CurrencyCode
    let currencyDisplayStyle: CurrencyDisplayStyle
    let cellSize: CGFloat
    let labelWidth: CGFloat
    let topHeight: CGFloat

    @State private var hoveredIndex: Int?

    var body: some View {
        Rectangle()
            .fill(.clear)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoveredIndex = index(at: point)
                case .ended: hoveredIndex = nil
                }
            }
            .overlay(alignment: .topTrailing) {
                if let hoveredCell {
                    tooltip(hoveredCell).allowsHitTesting(false)
                }
            }
    }

    private var hoveredCell: PaymentHeatmapCell? {
        guard let hoveredIndex, model.cells.indices.contains(hoveredIndex) else { return nil }
        return model.cells[hoveredIndex]
    }

    private func index(at point: CGPoint) -> Int? {
        guard point.x >= labelWidth, point.y >= topHeight else { return nil }
        let column = Int((point.x - labelWidth) / cellSize)
        let row = Int((point.y - topHeight) / cellSize)
        guard column >= 0, column < model.columns, row >= 0, row < 7 else { return nil }
        let index = column * 7 + row
        guard model.cells.indices.contains(index), model.cells[index].isInYear else { return nil }
        return index
    }

    private func tooltip(_ cell: PaymentHeatmapCell) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(cell.date.displayText).font(.caption.weight(.semibold))
            Text(cell.actualPaymentCount > 0
                ? AppLocalization.format(
                    "实际 %@ · %d 笔",
                    Money.display(cell.actualAmount, currency: currency, style: currencyDisplayStyle),
                    cell.actualPaymentCount
                )
                : AppLocalization.string("实际无付款"))
                .font(.caption2)
            if cell.forecastCount > 0 {
                Text(AppLocalization.format(
                    "预计自动续费 %@ · %d 项",
                    Money.display(cell.forecastAmount, currency: currency, style: currencyDisplayStyle),
                    cell.forecastCount
                ))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
    }
}

private struct ReportMetric: View {
    let title: String
    let value: String
    let detail: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(AppLocalization.string(title), systemImage: symbol)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .monospacedDigit()
            Text(AppLocalization.string(detail))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}

private struct ReportCard<Content: View, HeaderAccessory: View>: View {
    let title: String
    let symbol: String
    let headerAccessory: HeaderAccessory
    let content: Content
    let minimumHeight: CGFloat?
    let expandsVertically: Bool

    init(
        title: String,
        symbol: String,
        minimumHeight: CGFloat? = 190,
        expandsVertically: Bool = true,
        @ViewBuilder content: () -> Content
    ) where HeaderAccessory == EmptyView {
        self.title = title
        self.symbol = symbol
        self.minimumHeight = minimumHeight
        self.expandsVertically = expandsVertically
        headerAccessory = EmptyView()
        self.content = content()
    }

    init(
        title: String,
        symbol: String,
        minimumHeight: CGFloat? = 190,
        expandsVertically: Bool = true,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.minimumHeight = minimumHeight
        self.expandsVertically = expandsVertically
        self.headerAccessory = headerAccessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label(AppLocalization.string(title), systemImage: symbol)
                    .font(.headline)
                Spacer(minLength: 12)
                headerAccessory
            }
            content
        }
        .frame(
            maxWidth: .infinity,
            minHeight: minimumHeight,
            maxHeight: expandsVertically ? .infinity : nil,
            alignment: .topLeading
        )
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

#Preview {
    NavigationStack {
        ReportView(session: WindowSession())
    }
    .environment(AppServices(inMemory: true))
    .frame(width: 1100, height: 760)
}
