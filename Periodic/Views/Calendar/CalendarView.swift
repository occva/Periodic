import SwiftUI

struct CalendarView: View {
    @Bindable var session: WindowSession
    @Environment(AppServices.self) private var services
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var mode = CalendarDisplayMode.month
    @State private var visibleMonth: CalendarMonth
    @State private var selectedDate: LocalDate?

    init(session: WindowSession) {
        self.session = session
        _visibleMonth = State(initialValue: CalendarMonth(containing: session.referenceDate))
        _selectedDate = State(initialValue: session.referenceDate)
    }

    private var feature: PaymentActivityFeature { session.paymentActivity }
    private var paymentActivityLoadRequest: PaymentActivityLoadRequest {
        feature.loadRequest(using: services, referenceDate: session.referenceDate)
    }

    var body: some View {
        Group {
            if feature.isLoading, !feature.hasLoaded {
                ProgressView("正在读取付款记录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = feature.error, !feature.hasLoaded {
                ContentUnavailableView {
                    Label(error.title, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.message)
                } actions: {
                    Button("重试") { reload() }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        pageHeader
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
                        if mode == .month {
                            monthContent
                        } else {
                            yearContent
                        }
                        if feature.snapshot.invalidRecordCount > 0 {
                            Label(
                                AppLocalization.format(
                                    "有 %d 条付款记录无法读取，未计入日历。",
                                    feature.snapshot.invalidRecordCount
                                ),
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
            }
        }
        .toolbar { toolbarContent }
        .task(id: paymentActivityLoadRequest) {
            await feature.load(using: services, request: paymentActivityLoadRequest)
        }
        .accessibilityIdentifier("calendar-page")
    }

    private var pageHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(mode == .month ? visibleMonth.title : String(visibleMonth.year))
                    .font(.largeTitle.weight(.semibold))
                Text(headerSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var monthContent: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) {
                    monthGrid
                        .fixedSize(horizontal: false, vertical: true)
                    selectedDayCard
                }
                .frame(minWidth: 590, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                monthPaymentsCard
                    .frame(width: 330, alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .top)
            VStack(spacing: 16) {
                monthGrid
                    .fixedSize(horizontal: false, vertical: true)
                selectedDayCard
                monthPaymentsCard
            }
        }
    }

    private var monthGrid: some View {
        VStack(spacing: 0) {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    ForEach(weekdaySymbols, id: \.self) { symbol in
                        Text(symbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                }
                ForEach(0..<6, id: \.self) { row in
                    GridRow {
                        ForEach(0..<7, id: \.self) { column in
                            dayCell(monthDates[row * 7 + column])
                        }
                    }
                }
            }
        }
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppLocalization.format("%@付款日历", visibleMonth.title))
    }

    private func dayCell(_ date: LocalDate) -> some View {
        let payments = paymentsByDay[date] ?? []
        let forecasts = forecastsByDay[date] ?? []
        let isSelected = selectedDate == date
        let isToday = session.referenceDate == date
        let isCurrentMonth = date.year == visibleMonth.year && date.month == visibleMonth.month
        return Button {
            select(date)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(date.day, format: .number)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isToday ? Color.white : Color.primary)
                    .frame(width: 26, height: 26)
                    .background(isToday ? Color.red : Color.clear, in: Circle())
                if !payments.isEmpty {
                    Text(dayAmountText(payments))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    paymentIcons(payments)
                } else if !forecasts.isEmpty {
                    Text(AppLocalization.format("自动续费 %d 项", forecasts.count))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    forecastIcons(forecasts)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 78, maxHeight: 78, alignment: .topLeading)
            .padding(6)
            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect(cornerRadius: 10))
            .opacity(isCurrentMonth ? 1 : 0.34)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dayAccessibilityLabel(date, payments: payments, forecasts: forecasts))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func paymentIcons(_ payments: [PaymentActivityItem]) -> some View {
        HStack(spacing: -7) {
            ForEach(Array(payments.prefix(3))) { payment in
                ServiceIconView(
                    iconResourceName: payment.iconResourceName,
                    iconURLString: payment.iconURLString,
                    fallbackSeed: payment.subscriptionName,
                    size: 20
                )
                .background(.background, in: Circle())
                .accessibilityHidden(true)
            }
            if payments.count > 3 {
                Text("+\(payments.count - 3)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 10)
            }
        }
    }

    private func forecastIcons(_ forecasts: [RenewalForecastItem]) -> some View {
        HStack(spacing: -7) {
            ForEach(Array(forecasts.prefix(3))) { forecast in
                ServiceIconView(
                    iconResourceName: forecast.iconResourceName,
                    iconURLString: forecast.iconURLString,
                    fallbackSeed: forecast.subscriptionName,
                    size: 20
                )
                .saturation(0)
                .opacity(0.48)
                .background(.background, in: Circle())
                .accessibilityHidden(true)
            }
            if forecasts.count > 3 {
                Text("+\(forecasts.count - 3)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 10)
            }
        }
    }

    private var selectedDayCard: some View {
        CalendarSectionCard(
            title: selectedDate.map(dateHeading) ?? AppLocalization.string("选择一天"),
            symbol: "calendar.badge.clock"
        ) {
            if selectedDayPayments.isEmpty, selectedDayForecasts.isEmpty {
                Text(AppLocalization.string(
                    selectedDate == nil
                        ? "选择日期查看付款对应的订阅。"
                        : "当天没有付款或预计自动续费。"
                ))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 74, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if !selectedDayPayments.isEmpty {
                        currencyTotals(feature.snapshot.totals(for: selectedDayPayments))
                        Divider()
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
                            ForEach(selectedDayPayments) { payment in selectedPaymentCard(payment) }
                        }
                    }
                    if !selectedDayForecasts.isEmpty {
                        if !selectedDayPayments.isEmpty { Divider() }
                        Label("服务商自动续费", systemImage: "arrow.clockwise")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
                            ForEach(selectedDayForecasts) { forecast in forecastCard(forecast) }
                        }
                    }
                }
            }
        }
    }

    private var monthPaymentsCard: some View {
        CalendarSectionCard(title: "本月付款", symbol: "list.bullet.rectangle") {
            if monthPayments.isEmpty {
                ContentUnavailableView("本月没有付款", systemImage: "calendar.badge.checkmark")
                    .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    currencyTotals(feature.snapshot.totals(for: monthPayments))
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(monthDayGroups, id: \.date) { group in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 8) {
                                        Text(group.date.day, format: .number)
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 24, height: 24)
                                            .background(.quaternary, in: Circle())
                                        Rectangle()
                                            .fill(.separator.opacity(0.45))
                                            .frame(height: 1)
                                    }
                                    ForEach(group.items) { payment in
                                        paymentRow(payment)
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: 500)
                    .scrollIndicators(.hidden)
                }
            }
        }
    }

    private var yearContent: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 230), spacing: 14, alignment: .top)],
            spacing: 14
        ) {
            ForEach(1...12, id: \.self) { month in
                let calendarMonth = CalendarMonth(year: visibleMonth.year, month: month)
                YearMonthCard(
                    month: calendarMonth,
                    paymentsByDay: paymentsByDay,
                    forecastsByDay: forecastsByDay,
                    currencyDisplayStyle: currencyDisplayStyle,
                    onOpenMonth: { openMonth(calendarMonth) },
                    onSelectDate: { openDate($0) }
                )
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("日历模式", selection: $mode) {
                ForEach(CalendarDisplayMode.allCases) { mode in
                    Text(AppLocalization.string(mode.titleKey)).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .onChange(of: mode) { _, newValue in changeMode(newValue) }

            Button { shift(-1) } label: { Label("上一页", systemImage: "chevron.left") }
                .help(AppLocalization.string(mode == .month ? "上个月" : "上一年"))
            Button("今天") { goToToday() }
            Button { shift(1) } label: { Label("下一页", systemImage: "chevron.right") }
                .help(AppLocalization.string(mode == .month ? "下个月" : "下一年"))
            Button { reload() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .help("刷新付款日历")
        }
    }

    private var monthDates: [LocalDate] { visibleMonth.gridDates() }

    private var paymentsByDay: [LocalDate: [PaymentActivityItem]] {
        feature.snapshot.itemsByDate
    }

    private var forecastsByDay: [LocalDate: [RenewalForecastItem]] {
        feature.snapshot.renewalForecastsByDate
    }

    private var monthPayments: [PaymentActivityItem] {
        feature.snapshot.items(in: visibleMonth)
    }

    private var selectedDayPayments: [PaymentActivityItem] {
        selectedDate.map(feature.snapshot.items(on:)) ?? []
    }

    private var selectedDayForecasts: [RenewalForecastItem] {
        selectedDate.flatMap { forecastsByDay[$0] } ?? []
    }

    private var monthDayGroups: [(date: LocalDate, items: [PaymentActivityItem])] {
        Dictionary(grouping: monthPayments, by: \.paymentDate)
            .map { (date: $0.key, items: $0.value) }
            .sorted { $0.date < $1.date }
    }

    private var headerSummary: String {
        let totals = feature.snapshot.totals(
            for: mode == .month ? monthPayments : feature.snapshot.items(in: visibleMonth.year)
        )
        let count = totals.reduce(0) { $0 + $1.paymentCount }
        guard count > 0 else { return AppLocalization.string("没有已记录付款") }
        return AppLocalization.format(
            "%d 笔 · %@",
            count,
            totals.map(totalText).joined(separator: " · ")
        )
    }

    private var weekdaySymbols: [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = AppLocalization.activeLocale
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return Array(symbols[1...]) + [symbols[0]]
    }

    private func dayAmountText(_ payments: [PaymentActivityItem]) -> String {
        let totals = feature.snapshot.totals(for: payments)
        return totals.count == 1
            ? totalText(totals[0])
            : AppLocalization.format("%d 笔", payments.count)
    }

    private func forecastAmountText(_ forecasts: [RenewalForecastItem]) -> String {
        AppLocalization.format("自动续费 %d 项", forecasts.count)
    }

    private func totalText(_ total: PaymentCurrencyTotal) -> String {
        Money.display(total.amount, currency: total.currency, style: currencyDisplayStyle)
    }

    private func currencyTotals(_ totals: [PaymentCurrencyTotal]) -> some View {
        VStack(spacing: 8) {
            ForEach(totals) { total in
                HStack {
                    Text(currencyDisplayStyle.label(for: total.currency))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(totalText(total))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
            }
        }
    }

    private func selectedPaymentCard(_ payment: PaymentActivityItem) -> some View {
        Button {
            session.presentDetails(for: payment.subscriptionID)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ServiceIconView(
                        iconResourceName: payment.iconResourceName,
                        iconURLString: payment.iconURLString,
                        fallbackSeed: payment.subscriptionName,
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(payment.subscriptionName)
                            .font(.headline)
                            .lineLimit(1)
                        Text(payment.kind.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(payment.money.displayText(style: currencyDisplayStyle))
                        .font(.headline)
                        .monospacedDigit()
                }
                if let coverage = coverageText(payment) {
                    Label(coverage, systemImage: "calendar.day.timeline.leading")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !payment.note.isEmpty {
                    Label(payment.note, systemImage: "note.text")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if payment.attachmentCount > 0 {
                    Label(AppLocalization.format("%d 张消费截图", payment.attachmentCount), systemImage: "photo.on.rectangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
            .padding(12)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开订阅详情")
    }

    private func coverageText(_ payment: PaymentActivityItem) -> String? {
        switch (payment.periodStart, payment.periodEnd) {
        case let (start?, end?): AppLocalization.format("覆盖 %@ 至 %@", start.displayText, end.displayText)
        case let (start?, nil): AppLocalization.format("覆盖开始 %@", start.displayText)
        case let (nil, end?): AppLocalization.format("覆盖至 %@", end.displayText)
        case (nil, nil): nil
        }
    }

    private func forecastCard(_ forecast: RenewalForecastItem) -> some View {
        Button {
            session.presentDetails(for: forecast.subscriptionID)
        } label: {
            HStack(spacing: 10) {
                ServiceIconView(
                    iconResourceName: forecast.iconResourceName,
                    iconURLString: forecast.iconURLString,
                    fallbackSeed: forecast.subscriptionName,
                    size: 36
                )
                .saturation(0)
                .opacity(0.58)
                VStack(alignment: .leading, spacing: 2) {
                    Text(forecast.subscriptionName).font(.headline).lineLimit(1)
                    Text("服务商自动续费 · 当前报价")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(forecast.money.displayText(style: currencyDisplayStyle))
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help(AppLocalization.format(
            "%@ · 服务商自动续费 · 当前报价 %@",
            forecast.subscriptionName,
            forecast.money.displayText(style: currencyDisplayStyle)
        ))
    }

    private func paymentRow(_ payment: PaymentActivityItem) -> some View {
        Button {
            session.presentDetails(for: payment.subscriptionID)
        } label: {
            HStack(spacing: 9) {
                ServiceIconView(
                    iconResourceName: payment.iconResourceName,
                    iconURLString: payment.iconURLString,
                    fallbackSeed: payment.subscriptionName,
                    size: 24
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(payment.subscriptionName)
                        .lineLimit(1)
                    Text(payment.kind.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(payment.money.displayText(style: currencyDisplayStyle))
                    .fontWeight(.medium)
                    .monospacedDigit()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开订阅详情")
    }

    private func dateHeading(_ date: LocalDate) -> String {
        date.date().formatted(
            .dateTime.year().month(.wide).day().weekday(.wide)
                .locale(AppLocalization.activeLocale)
        )
    }

    private func dayAccessibilityLabel(
        _ date: LocalDate,
        payments: [PaymentActivityItem],
        forecasts: [RenewalForecastItem]
    ) -> String {
        let dateText = dateHeading(date)
        var values: [String] = []
        if !payments.isEmpty {
            values.append(AppLocalization.format("%d 笔付款，%@", payments.count, dayAmountText(payments)))
        }
        if !forecasts.isEmpty {
            values.append(AppLocalization.format("%d 项预计自动续费，%@", forecasts.count, forecastAmountText(forecasts)))
        }
        return values.isEmpty
            ? AppLocalization.format("%@，没有付款或预计自动续费", dateText)
            : AppLocalization.format("%@，%@", dateText, values.joined(separator: AppLocalization.string("；")))
    }
    private func openMonth(_ month: CalendarMonth) {
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18)) {
            visibleMonth = month
            selectedDate = nil
            mode = .month
        }
    }

    private func openDate(_ date: LocalDate) {
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18)) {
            visibleMonth = CalendarMonth(containing: date)
            selectedDate = date
            mode = .month
        }
    }


    private func select(_ date: LocalDate) {
        withAnimation(accessibilityReduceMotion ? nil : .easeOut(duration: 0.16)) {
            selectedDate = selectedDate == date ? nil : date
        }
    }

    private func shift(_ amount: Int) {
        let step = mode == .month ? amount : amount * 12
        guard let target = visibleMonth.addingMonths(step) else { return }
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18)) {
            visibleMonth = target
            selectedDate = nil
        }
    }

    private func goToToday() {
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18)) {
            visibleMonth = CalendarMonth(containing: session.referenceDate)
            selectedDate = mode == .month ? session.referenceDate : nil
        }
    }

    private func changeMode(_ newMode: CalendarDisplayMode) {
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18)) {
            mode = newMode
            if newMode == .year { selectedDate = nil }
        }
    }

    private func reload() {
        Task {
            await feature.load(
                using: services,
                request: paymentActivityLoadRequest,
                force: true
            )
        }
    }
}

private enum CalendarDisplayMode: String, CaseIterable, Identifiable {
    case month
    case year

    var id: String { rawValue }
    var titleKey: String { self == .month ? "月" : "年" }
}

private struct CalendarSectionCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    init(title: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppLocalization.string(title), systemImage: symbol)
                .font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}

private struct YearMonthCard: View {
    let month: CalendarMonth
    let paymentsByDay: [LocalDate: [PaymentActivityItem]]
    let forecastsByDay: [LocalDate: [RenewalForecastItem]]
    let currencyDisplayStyle: CurrencyDisplayStyle
    let onOpenMonth: @MainActor () -> Void
    let onSelectDate: @MainActor (LocalDate) -> Void
    @State private var hoveredDate: LocalDate?


    private var dates: [LocalDate] { month.gridDates() }
    private var monthPayments: [PaymentActivityItem] {
        dates.flatMap { date -> [PaymentActivityItem] in
            guard date.year == month.year, date.month == month.month else { return [] }
            return paymentsByDay[date] ?? []
        }
    }

    var body: some View {
        ZStack {
            Button(action: onOpenMonth) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect(cornerRadius: 16))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(month.firstDay.date().formatted(
                .dateTime.year().month(.wide).locale(AppLocalization.activeLocale)
            ))
            .accessibilityHint("打开该月")

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(month.firstDay.date().formatted(
                        .dateTime.month(.wide).locale(AppLocalization.activeLocale)
                    ))
                        .font(.headline)
                    Spacer()
                    Text(AppLocalization.format("%d 笔", monthPayments.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7),
                    spacing: 4
                ) {
                    ForEach(dates, id: \.dayNumber) { date in
                        dayDot(date)
                    }
                }
                Group {
                    if let total = singleCurrencyTotal {
                        Text(Money.display(
                            total.amount,
                            currency: total.currency,
                            style: currencyDisplayStyle
                        ))
                    } else if !monthPayments.isEmpty {
                        Text("多币种付款")
                    } else {
                        Text(" ")
                            .accessibilityHidden(true)
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(height: 16, alignment: .leading)
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, minHeight: 168, maxHeight: 168, alignment: .topLeading)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
        .contentShape(.rect(cornerRadius: 16))
        .overlay(alignment: .topTrailing) {
            if let hoveredDate {
                Text(dayHoverText(
                    hoveredDate,
                    payments: paymentsByDay[hoveredDate] ?? [],
                    forecastCount: forecastsByDay[hoveredDate]?.count ?? 0
                ))
                .font(.caption)
                .multilineTextAlignment(.leading)
                .fixedSize()
                .padding(8)
                .background(.regularMaterial, in: .rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(8)
                .allowsHitTesting(false)
            }
        }
        .onDisappear { hoveredDate = nil }
    }
    @ViewBuilder
    private func dayDot(_ date: LocalDate) -> some View {
        let payments = paymentsByDay[date] ?? []
        let forecastCount = forecastsByDay[date]?.count ?? 0
        let isCurrentMonth = date.year == month.year && date.month == month.month
        if isCurrentMonth {
            Button {
                onSelectDate(date)
            } label: {
                dotCircle(paymentCount: payments.count, forecastCount: forecastCount)
            }
            .buttonStyle(.plain)
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    hoveredDate = date
                case .ended:
                    if hoveredDate == date { hoveredDate = nil }
                }
            }
            .accessibilityLabel(dayHoverText(
                date,
                payments: payments,
                forecastCount: forecastCount
            ))
            .accessibilityHint("打开该日")
        } else {
            dotCircle(paymentCount: payments.count, forecastCount: forecastCount)
                .opacity(0.2)
                .accessibilityHidden(true)
        }
    }

    private func dotCircle(paymentCount: Int, forecastCount: Int) -> some View {
        Circle()
            .fill(
                paymentCount > 0
                    ? Color.primary.opacity(min(0.28 + Double(paymentCount) * 0.16, 0.9))
                    : forecastCount > 0
                        ? Color.accentColor.opacity(0.26)
                        : Color.secondary.opacity(0.10)
            )
            .frame(width: 10, height: 10)
            .contentShape(Circle())
    }

    private func dayHoverText(
        _ date: LocalDate,
        payments: [PaymentActivityItem],
        forecastCount: Int
    ) -> String {
        var lines = [date.date().formatted(
            .dateTime.year().month(.wide).day().weekday(.wide)
                .locale(AppLocalization.activeLocale)
        )]
        if payments.isEmpty {
            lines.append(AppLocalization.string("无实际付款"))
        } else {
            lines.append(AppLocalization.format("%d 笔实际付款", payments.count))
            let groups = Dictionary(grouping: payments, by: { $0.money.currency })
            for currency in groups.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                guard let values = groups[currency] else { continue }
                let amount = values.reduce(Decimal.zero) { $0 + $1.money.decimalValue }
                lines.append(Money.display(amount, currency: currency, style: currencyDisplayStyle))
            }
        }
        if forecastCount > 0 {
            lines.append(AppLocalization.format("自动续费 %d 项", forecastCount))
        }
        return lines.joined(separator: "\n")
    }


    private var singleCurrencyTotal: PaymentCurrencyTotal? {
        let groups = Dictionary(grouping: monthPayments, by: { $0.money.currency })
        guard groups.count == 1, let (currency, values) = groups.first else { return nil }
        return PaymentCurrencyTotal(
            currency: currency,
            amount: values.reduce(Decimal.zero) { $0 + $1.money.decimalValue },
            paymentCount: values.count
        )
    }
}

#Preview {
    NavigationStack {
        CalendarView(session: WindowSession())
    }
    .environment(AppServices(inMemory: true))
    .frame(width: 1100, height: 760)
}
