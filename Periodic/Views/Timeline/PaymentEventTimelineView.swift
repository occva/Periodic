import SwiftUI

private enum PaymentTimelineStyle {
    static let eventDayLabelOffsetY: CGFloat = 18
    static let monthTickHeight: CGFloat = 10
    static let connectorWidth: CGFloat = 1
    static let todayConnectorWidth: CGFloat = 2
    static let markerDiameter: CGFloat = 7
    static let hoverScale: CGFloat = 1.12
    static let hoverOffsetY: CGFloat = -8
    static let hoverCardContentWidth: CGFloat = 148
    static let hoverCardHorizontalPadding: CGFloat = 10
    static let hoverCardVerticalPadding: CGFloat = 8
    static let hoverCardOuterWidth = hoverCardContentWidth + hoverCardHorizontalPadding * 2
    static let hoverCardSpacing: CGFloat = 8
    static let hoverCardViewportPadding: CGFloat = 8
}

private enum PaymentTimelineCoordinateSpace {
    static let name = "payment-event-timeline"
}

private struct PaymentTimelineLayoutRequest: Hashable {
    let snapshotRevision: Int
    let subscriptionIDs: Set<UUID>
    let referenceDate: LocalDate
}

struct PaymentEventTimelineView: View {
    let feature: PaymentActivityFeature
    let subscriptionIDs: Set<UUID>
    let referenceDate: LocalDate
    let containerHeight: CGFloat
    let onDetails: (UUID) -> Void

    @State private var layout: PaymentEventTimelineLayout?
    @State private var resolvedRequest: PaymentTimelineLayoutRequest?

    init(
        feature: PaymentActivityFeature,
        subscriptionIDs: Set<UUID>,
        referenceDate: LocalDate,
        containerHeight: CGFloat,
        onDetails: @escaping (UUID) -> Void
    ) {
        self.feature = feature
        self.subscriptionIDs = subscriptionIDs
        self.referenceDate = referenceDate
        self.containerHeight = containerHeight
        self.onDetails = onDetails
        let cachedLayout = feature.cachedTimelineLayout(
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        )
        _layout = State(initialValue: cachedLayout)
        _resolvedRequest = State(initialValue: cachedLayout == nil ? nil : PaymentTimelineLayoutRequest(
            snapshotRevision: feature.snapshotRevision,
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        ))
    }

    var body: some View {
        Group {
            if let layout = currentLayout {
                if layout.events.isEmpty {
                    ContentUnavailableView(
                        AppLocalization.string("暂无付款时间线事件"),
                        systemImage: "creditcard"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    PaymentEventTimelineTrack(
                        layout: layout,
                        referenceDate: referenceDate,
                        containerHeight: containerHeight,
                        onDetails: onDetails
                    )
                    .id(layoutRequest)
                }
            } else {
                ProgressView(AppLocalization.string("正在生成付款时间轴…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: layoutRequest) {
            let request = layoutRequest
            guard resolvedRequest != request else { return }
            if let cachedLayout = feature.cachedTimelineLayout(
                subscriptionIDs: subscriptionIDs,
                referenceDate: referenceDate
            ) {
                layout = cachedLayout
                resolvedRequest = request
                return
            }
            guard let nextLayout = try? await feature.timelineLayout(
                subscriptionIDs: subscriptionIDs,
                referenceDate: referenceDate
            ), !Task.isCancelled, request == layoutRequest else { return }
            layout = nextLayout
            resolvedRequest = request
        }
    }

    private var currentLayout: PaymentEventTimelineLayout? {
        if resolvedRequest == layoutRequest { return layout }
        return feature.cachedTimelineLayout(
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        )
    }

    private var layoutRequest: PaymentTimelineLayoutRequest {
        PaymentTimelineLayoutRequest(
            snapshotRevision: feature.snapshotRevision,
            subscriptionIDs: subscriptionIDs,
            referenceDate: referenceDate
        )
    }
}

private struct PaymentEventTimelineTrack: View {
    let layout: PaymentEventTimelineLayout
    let referenceDate: LocalDate
    let containerHeight: CGFloat
    let onDetails: (UUID) -> Void

    @State private var hoveredEventID: String?
    @State private var hoveredEventFrame: CGRect?
    @State private var visibleDateIndices: Range<Int>?

    var body: some View {
        let geometry = PaymentTimelineTrackGeometry(containerHeight: containerHeight)
        let hoveredDate = hoveredEventID.flatMap {
            layout.placementsByID[$0]?.event.date
        }

        GeometryReader { viewport in
            let horizontalPadding: CGFloat = 24
            let initialOffset = layout.centeredScrollOffset(
                for: referenceDate,
                viewportWidth: viewport.size.width,
                padding: horizontalPadding
            )
            let maximumOffset = max(1, layout.contentWidth + horizontalPadding * 2 - viewport.size.width)
            let indices = visibleDateIndices ?? layout.visibleDateIndices(
                contentOffset: initialOffset - horizontalPadding,
                viewportWidth: viewport.size.width
            )
            let leadingWidth = layout.columnPosition(for: layout.dates[indices.lowerBound])
            let trailingPosition = indices.upperBound < layout.dates.count
                ? layout.columnPosition(for: layout.dates[indices.upperBound])
                : layout.contentWidth

            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                        .frame(width: leadingWidth)
                    ForEach(layout.dates[indices], id: \.dayNumber) { date in
                        let columnWidth = layout.columnWidth(for: date)
                        let placements = layout.placementsByDate[date] ?? []
                        let month = layout.monthMarker(for: date)
                        dayColumn(
                            date,
                            month: month,
                            placements: placements,
                            geometry: geometry,
                            columnWidth: columnWidth
                        )
                        .frame(
                            width: columnWidth,
                            height: geometry.containerHeight,
                            alignment: .topLeading
                        )
                        .zIndex(date == hoveredDate ? 1_000 : (month == nil ? 0 : 1))
                    }
                    Spacer(minLength: 0)
                        .frame(width: max(0, layout.contentWidth - trailingPosition))
                }
                .frame(width: layout.contentWidth, height: geometry.containerHeight, alignment: .leading)
                .padding(.horizontal, horizontalPadding)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .defaultScrollAnchor(
                UnitPoint(x: initialOffset / maximumOffset, y: 0.5),
                for: .initialOffset
            )
            .onScrollGeometryChange(for: Range<Int>.self) { scrollGeometry in
                layout.visibleDateIndices(
                    contentOffset: scrollGeometry.contentOffset.x - horizontalPadding,
                    viewportWidth: scrollGeometry.containerSize.width
                )
            } action: { _, indices in
                visibleDateIndices = indices
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(name: PaymentTimelineCoordinateSpace.name)
        .overlay(alignment: .topLeading) {
            hoverCardOverlay(
                iconFrame: hoveredEventFrame,
                placementsByID: layout.placementsByID
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("payment-event-timeline")
    }

    private func dayColumn(
        _ date: LocalDate,
        month: CalendarMonth?,
        placements: [PaymentTimelinePlacement],
        geometry: PaymentTimelineTrackGeometry,
        columnWidth: CGFloat
    ) -> some View {
        let maximumLevel = max(0, placements.count - 1)
        return ZStack(alignment: .topLeading) {
            axisTick(date, axisY: geometry.axisY, columnWidth: columnWidth)
            if let side = placements.first?.side {
                eventConnector(
                    side: side,
                    geometry: geometry,
                    isToday: date == referenceDate
                )
                eventDayLabel(date, axisY: geometry.axisY)
            }
            if let month {
                monthLabel(month, alignment: monthLabelAlignment(for: date), axisY: geometry.axisY)
                    .zIndex(2)
            }
            ForEach(placements) { placement in
                eventButton(
                    placement,
                    geometry: geometry,
                    maximumLevel: maximumLevel
                )
            }
        }
        .frame(
            width: columnWidth,
            height: geometry.containerHeight,
            alignment: .topLeading
        )
    }

    private func axisTick(
        _ date: LocalDate,
        axisY: CGFloat,
        columnWidth: CGFloat
    ) -> some View {
        let isMonday = Calendar.current.component(.weekday, from: date.date()) == 2
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.separator.opacity(0.5))
                .frame(width: columnWidth, height: 1)
                .offset(y: axisY)
            Rectangle()
                .fill(.separator.opacity(isMonday ? 0.75 : 0.35))
                .frame(width: 1, height: isMonday ? 8 : 4)
                .offset(x: -0.5, y: axisY)
        }
        .frame(
            width: columnWidth,
            height: axisY + 8,
            alignment: .topLeading
        )
        .accessibilityHidden(true)
    }

    private func eventConnector(
        side: PaymentTimelineSide,
        geometry: PaymentTimelineTrackGeometry,
        isToday: Bool
    ) -> some View {
        let connectorWidth = isToday
            ? PaymentTimelineStyle.todayConnectorWidth
            : PaymentTimelineStyle.connectorWidth
        let connectorY = side == .above
            ? geometry.axisY - geometry.axisGap
            : geometry.axisY
        let markerOffset = PaymentTimelineStyle.markerDiameter / 2

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.secondary.opacity(0.32))
                .frame(width: connectorWidth, height: geometry.axisGap)
                .offset(
                    x: -connectorWidth / 2,
                    y: connectorY
                )
            Circle()
                .fill(.background)
                .stroke(.secondary.opacity(0.75), lineWidth: 1)
                .frame(
                    width: PaymentTimelineStyle.markerDiameter,
                    height: PaymentTimelineStyle.markerDiameter
                )
                .offset(
                    x: -markerOffset,
                    y: geometry.axisY - markerOffset
                )
        }
        .frame(
            width: 0,
            height: geometry.containerHeight,
            alignment: .topLeading
        )
        .zIndex(1)
        .accessibilityHidden(true)
    }

    private func eventDayLabel(
        _ date: LocalDate,
        axisY: CGFloat
    ) -> some View {
        Text(String(date.day))
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.primary)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(.background)
            .fixedSize()
            .frame(width: 0, alignment: .center)
            .offset(y: axisY + PaymentTimelineStyle.eventDayLabelOffsetY)
            .zIndex(2)
            .accessibilityHidden(true)
    }

    private func monthLabel(_ month: CalendarMonth, alignment: Alignment, axisY: CGFloat) -> some View {
        let tickHeight = PaymentTimelineStyle.monthTickHeight
        let markerRadius = PaymentTimelineStyle.markerDiameter / 2
        return ZStack(alignment: .bottom) {
            Rectangle()
                .fill(.secondary.opacity(0.5))
                .frame(width: 1, height: tickHeight - markerRadius)
                .padding(.bottom, markerRadius)
                .accessibilityHidden(true)
            Text(month.title)
                .font(.caption.weight(month.month == 1 ? .semibold : .regular))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal, 3)
                .background(.background)
                .frame(width: 0, alignment: alignment)
                .padding(.bottom, tickHeight + 2)
        }
        .frame(width: 0, height: axisY, alignment: .bottom)
        .allowsHitTesting(false)
    }

    private func monthLabelAlignment(for date: LocalDate) -> Alignment {
        let x = layout.columnPosition(for: date)
        let edgeInset = PaymentEventTimelineLayout.minimumEventColumnDistance
        if x < edgeInset { return .leading }
        if layout.contentWidth - x < edgeInset { return .trailing }
        return .center
    }

    private func eventButton(
        _ placement: PaymentTimelinePlacement,
        geometry: PaymentTimelineTrackGeometry,
        maximumLevel: Int
    ) -> some View {
        return PaymentTimelineEventButton(
            placement: placement,
            isHovered: hoveredEventID == placement.id,
            onHoverChange: { isHovered in
                if isHovered {
                    hoveredEventID = placement.id
                } else if hoveredEventID == placement.id {
                    hoveredEventID = nil
                    hoveredEventFrame = nil
                }
            },
            onFrameChange: { iconFrame in
                guard hoveredEventID == placement.id else { return }
                hoveredEventFrame = iconFrame
            },
            onDetails: onDetails
        )
        .frame(
            width: PaymentEventTimelineLayout.iconWidth,
            height: PaymentEventTimelineLayout.iconWidth
        )
        .offset(
            x: -PaymentEventTimelineLayout.iconWidth / 2,
            y: geometry.iconOriginY(
                for: placement,
                maximumLevel: maximumLevel
            )
        )
        .zIndex(
            hoveredEventID == placement.id
                ? 1_000
                : 3 + Double(placement.level)
        )
    }

    @ViewBuilder
    private func hoverCardOverlay(
        iconFrame: CGRect?,
        placementsByID: [String: PaymentTimelinePlacement]
    ) -> some View {
        GeometryReader { proxy in
            if let hoveredEventID,
               let iconFrame,
               let placement = placementsByID[hoveredEventID] {
                let preferredX = placement.event.date > referenceDate
                    ? iconFrame.minX
                        - PaymentTimelineStyle.hoverCardOuterWidth
                        - PaymentTimelineStyle.hoverCardSpacing
                    : iconFrame.maxX + PaymentTimelineStyle.hoverCardSpacing
                let maximumX = max(
                    PaymentTimelineStyle.hoverCardViewportPadding,
                    proxy.size.width
                        - PaymentTimelineStyle.hoverCardOuterWidth
                        - PaymentTimelineStyle.hoverCardViewportPadding
                )
                let cardX = min(
                    max(PaymentTimelineStyle.hoverCardViewportPadding, preferredX),
                    maximumX
                )
                let cardY = max(
                    PaymentTimelineStyle.hoverCardViewportPadding,
                    iconFrame.minY + (placement.side == .below ? -44 : 0)
                )

                PaymentTimelineHoverCard(event: placement.event)
                    .offset(x: cardX, y: cardY)
                    .transition(.opacity.combined(with: .scale(
                        scale: 0.96,
                        anchor: placement.event.date > referenceDate
                            ? .trailing
                            : .leading
                    )))
            }
        }
        .allowsHitTesting(false)
    }

}

private struct PaymentTimelineEventButton: View {
    let placement: PaymentTimelinePlacement
    let isHovered: Bool
    let onHoverChange: (Bool) -> Void
    let onFrameChange: (CGRect) -> Void
    let onDetails: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    var body: some View {
        buttonContent
            .onGeometryChange(for: CGRect?.self) { geometry in
                isHovered
                    ? geometry.frame(in: .named(PaymentTimelineCoordinateSpace.name))
                    : nil
            } action: { iconFrame in
                guard let iconFrame else { return }
                onFrameChange(iconFrame)
            }
    }

    private var buttonContent: some View {
        ZStack(alignment: .topLeading) {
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
                .opacity(placement.event.kind == .projectedRenewal ? 0.46 : 1)
                .background(.background, in: .rect(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(.separator.opacity(0.55), lineWidth: 0.5)
                }
                .contentShape(.rect(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .scaleEffect(isHovered ? PaymentTimelineStyle.hoverScale : 1)
            .offset(y: isHovered ? PaymentTimelineStyle.hoverOffsetY : 0)
            .shadow(
                color: .black.opacity(isHovered ? 0.24 : 0),
                radius: isHovered ? 8 : 0,
                y: isHovered ? 4 : 0
            )
            .onHover(perform: onHoverChange)
            .accessibilityLabel(placement.event.subscriptionName)
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(AppLocalization.string("打开订阅详情"))
        }
        .frame(
            width: PaymentEventTimelineLayout.iconWidth,
            height: PaymentEventTimelineLayout.iconWidth,
            alignment: .topLeading
        )
        .animation(
            accessibilityReduceMotion
                ? nil
                : .spring(duration: 0.28, bounce: 0.24),
            value: isHovered
        )
    }

    private var accessibilityValue: String {
        [
            placement.event.date.displayText,
            placement.event.money.displayText,
            placement.event.compactPeriodText ?? AppLocalization.string("周期未记录"),
        ].joined(separator: "，")
    }
}

private struct PaymentTimelineHoverCard: View {
    let event: PaymentTimelineEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(event.subscriptionName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(event.money.displayText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary.opacity(0.86))
                .monospacedDigit()
            Text(event.compactPeriodText ?? "—")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .frame(
            width: PaymentTimelineStyle.hoverCardContentWidth,
            alignment: .leading
        )
        .padding(.horizontal, PaymentTimelineStyle.hoverCardHorizontalPadding)
        .padding(.vertical, PaymentTimelineStyle.hoverCardVerticalPadding)
        .background(.background.opacity(0.96), in: .rect(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(.separator.opacity(0.65), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 7, y: 2)
        .accessibilityHidden(true)
    }
}
