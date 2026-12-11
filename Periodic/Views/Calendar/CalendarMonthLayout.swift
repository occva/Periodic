import SwiftUI

struct CalendarMonthLayout: Layout {
    private let minimumCalendarWidth: CGFloat = 590
    private let paymentsWidth: CGFloat = 330
    private let spacing: CGFloat = 16

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumCalendarWidth + spacing + paymentsWidth
        let sizes = sizes(width: width, subviews: subviews)
        return CGSize(
            width: width,
            height: sizes.isHorizontal
                ? max(sizes.calendar.height, sizes.payments.height)
                : sizes.calendar.height + spacing + sizes.payments.height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(width: bounds.width, subviews: subviews)
        subviews[0].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(sizes.calendar)
        )
        subviews[1].place(
            at: CGPoint(
                x: sizes.isHorizontal ? bounds.maxX - paymentsWidth : bounds.minX,
                y: sizes.isHorizontal ? bounds.minY : bounds.minY + sizes.calendar.height + spacing
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(sizes.payments)
        )
    }

    private func sizes(width: CGFloat, subviews: Subviews) -> (
        calendar: CGSize, payments: CGSize, isHorizontal: Bool
    ) {
        let isHorizontal = width >= minimumCalendarWidth + spacing + paymentsWidth
        let calendarWidth = isHorizontal ? width - spacing - paymentsWidth : width
        let calendar = subviews[0].sizeThatFits(ProposedViewSize(width: calendarWidth, height: nil))
        let payments = subviews[1].sizeThatFits(ProposedViewSize(
            width: isHorizontal ? paymentsWidth : width,
            height: nil
        ))
        return (
            CGSize(width: calendarWidth, height: calendar.height),
            CGSize(width: isHorizontal ? paymentsWidth : width, height: payments.height),
            isHorizontal
        )
    }
}
