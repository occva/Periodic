import SwiftUI

struct ForecastLegendLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity, origin: nil)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(subviews, width: bounds.width, origin: bounds.origin)
    }

    private func arrange(_ subviews: Subviews, width: CGFloat, origin: CGPoint?) -> CGSize {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var contentWidth: CGFloat = 0
        let proposal = ProposedViewSize(width: width.isFinite ? width : nil, height: nil)
        for subview in subviews {
            let size = subview.sizeThatFits(proposal)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight
                rowHeight = 0
            }
            if let origin {
                subview.place(
                    at: CGPoint(x: origin.x + x, y: origin.y + y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width
            contentWidth = max(contentWidth, x)
        }
        return CGSize(width: contentWidth, height: y + rowHeight)
    }
}
