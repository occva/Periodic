import SwiftUI

struct PaymentEventTimelineView: View {
    @Environment(\.currencyDisplayStyle) private var currencyDisplayStyle

    let snapshot: PaymentActivitySnapshot
    let subscriptionIDs: Set<UUID>
    let referenceDate: LocalDate
    let centerRequest: Int
    let onDetails: (UUID) -> Void

    @State private var visibleDayRange: ClosedRange<Int>?

    var body: some View {
        let layout = PaymentEventTimelineLayout(
            events: snapshot.timelineEvents(subscriptionIDs: subscriptionIDs),
            referenceDate: referenceDate
        )
        let visibleRange = resolvedVisibleRange(in: layout)
        let placementsByDate = layout.placements(in: visibleRange)
        let maximumLevel = placementsByDate.values.lazy
            .flatMap { $0 }
            .map(\.level)
            .max() ?? 0
        let trackHeight = max(
            220,
            CGFloat(maximumLevel + 1)
                * (PaymentEventTimelineLayout.iconWidth + PaymentEventTimelineLayout.iconSpacing)
                + 86
        )
        let axisY = trackHeight - 52

        if layout.events.isEmpty {
            ContentUnavailableView(
                AppLocalization.string("暂无付款时间线事件"),
                systemImage: "creditcard"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(layout.dates, id: \.dayNumber) { date in
                            dayColumn(
                                date,
                                placements: placementsByDate[date] ?? [],
                                axisY: axisY
                            )
                            .frame(
                                width: PaymentEventTimelineLayout.dayWidth,
                                height: trackHeight
                            )
                            .id(date.dayNumber)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 24)
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, 0, for: .scrollContent)
                .onScrollGeometryChange(for: ClosedRange<Int>.self) { geometry in
                    let range = layout.bufferedRange(
                        contentOffsetX: geometry.contentOffset.x,
                        viewportWidth: geometry.containerSize.width
                    )
                    return range.lowerBound.dayNumber...range.upperBound.dayNumber
                } action: { _, range in
                    visibleDayRange = range
                }
                .task {
                    await centerToday(using: proxy)
                }
                .onChange(of: centerRequest) { _, _ in
                    Task { await centerToday(using: proxy, animated: true) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("payment-event-timeline")
        }
    }

    private func resolvedVisibleRange(
        in layout: PaymentEventTimelineLayout
    ) -> ClosedRange<LocalDate> {
        if let visibleDayRange {
            let lower = max(layout.start.dayNumber, visibleDayRange.lowerBound)
            let upper = min(layout.end.dayNumber, visibleDayRange.upperBound)
            return LocalDate(dayNumber: lower)...LocalDate(dayNumber: max(lower, upper))
        }
        let lower = max(layout.start.dayNumber, referenceDate.dayNumber - 60)
        let upper = min(layout.end.dayNumber, referenceDate.dayNumber + 60)
        return LocalDate(dayNumber: lower)...LocalDate(dayNumber: upper)
    }

    private func dayColumn(
        _ date: LocalDate,
        placements: [PaymentTimelinePlacement],
        axisY: CGFloat
    ) -> some View {
        ZStack(alignment: .top) {
            axisTick(date, axisY: axisY)
            if date == referenceDate {
                todayMarker(axisY: axisY)
            }
            if date.day == 1, abs(date.dayNumber - referenceDate.dayNumber) > 5 {
                monthLabel(date, axisY: axisY)
            }
            ForEach(placements) { placement in
                eventButton(placement, axisY: axisY)
            }
        }
    }

    private func axisTick(_ date: LocalDate, axisY: CGFloat) -> some View {
        let isMonday = Calendar.current.component(.weekday, from: date.date()) == 2
        return VStack(spacing: 0) {
            Spacer().frame(height: axisY)
            Rectangle()
                .fill(.separator.opacity(isMonday ? 0.75 : 0.35))
                .frame(width: 1, height: isMonday ? 8 : 4)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.separator.opacity(0.5))
                .frame(width: PaymentEventTimelineLayout.dayWidth, height: 1)
                .offset(y: axisY)
        }
    }

    private func todayMarker(axisY: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Rectangle()
                .fill(.primary.opacity(0.75))
                .frame(width: 1, height: axisY)
                .offset(y: 4)
            Text(AppLocalization.string("今天"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.background)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.primary, in: Capsule())
                .fixedSize()
                .offset(y: axisY + 22)
        }
        .zIndex(2)
        .accessibilityHidden(true)
    }

    private func monthLabel(_ date: LocalDate, axisY: CGFloat) -> some View {
        Text(monthText(date))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .fixedSize()
            .offset(y: axisY + 18)
    }

    private func eventButton(_ placement: PaymentTimelinePlacement, axisY: CGFloat) -> some View {
        let levelOffset = CGFloat(placement.level)
            * (PaymentEventTimelineLayout.iconWidth + PaymentEventTimelineLayout.iconSpacing)
        let top = axisY - 12 - PaymentEventTimelineLayout.iconWidth - levelOffset
        return PaymentTimelineEventButton(
            placement: placement,
            currencyDisplayStyle: currencyDisplayStyle,
            stemHeight: 12 + levelOffset,
            isPast: placement.event.date < referenceDate,
            onDetails: onDetails
        )
        .frame(
            width: PaymentEventTimelineLayout.iconWidth,
            height: PaymentEventTimelineLayout.iconWidth
        )
        .offset(y: top)
        .zIndex(3 + Double(placement.level))
    }

    private func monthText(_ date: LocalDate) -> String {
        let format = date.month == 1
            ? Date.FormatStyle.dateTime.year().month(.abbreviated)
            : Date.FormatStyle.dateTime.month(.abbreviated)
        return date.date().formatted(format.locale(AppLocalization.activeLocale))
    }

    @MainActor
    private func centerToday(
        using proxy: ScrollViewProxy,
        animated: Bool = false
    ) async {
        await Task.yield()
        if animated {
            withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo(referenceDate.dayNumber, anchor: .center)
            }
        } else {
            proxy.scrollTo(referenceDate.dayNumber, anchor: .center)
        }
    }
}

private struct PaymentTimelineEventButton: View {
    let placement: PaymentTimelinePlacement
    let currencyDisplayStyle: CurrencyDisplayStyle
    let stemHeight: CGFloat
    let isPast: Bool
    let onDetails: (UUID) -> Void

    var body: some View {
        Button {
            onDetails(placement.event.subscriptionID)
        } label: {
            ServiceIconView(
                iconResourceName: placement.event.iconResourceName,
                iconURLString: placement.event.iconURLString,
                fallbackSeed: placement.event.subscriptionName,
                size: PaymentEventTimelineLayout.iconWidth
            )
            .saturation(placement.event.kind == .projectedRenewal ? 0 : 1)
            .opacity(placement.event.kind == .projectedRenewal ? 0.46 : isPast ? 0.55 : 1)
            .background(.background, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(.separator.opacity(0.55), lineWidth: 0.5)
            }
            .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(eventHelp(placement.event))
        .background(alignment: .bottom) {
            Rectangle()
                .fill(.secondary.opacity(0.32))
                .frame(width: 1, height: stemHeight)
                .offset(y: stemHeight)
        }
        .overlay(alignment: .bottom) {
            Circle()
                .fill(.background)
                .stroke(.secondary.opacity(0.75), lineWidth: 1)
                .frame(width: 7, height: 7)
                .offset(y: stemHeight + 3.5)
        }
    }

    private func eventHelp(_ event: PaymentTimelineEvent) -> String {
        [
            event.date.displayText,
            event.subscriptionName,
            event.money.displayText(style: currencyDisplayStyle),
            event.kind == .actual
                ? AppLocalization.string("实际付款")
                : AppLocalization.string("预计自动续费"),
        ].joined(separator: "\n")
    }
}
