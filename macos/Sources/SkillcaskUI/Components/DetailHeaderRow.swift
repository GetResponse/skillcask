import SwiftUI

/// The detail header's first row: the name block (state line, name, version) and the actions, two subviews in
/// that order. While both fit at their own widths the actions sit at the trailing edge, `actionsTop` down, beside
/// the name (Main board). In a narrower column (the detail at the window's minimum width with an Update button)
/// the actions go under the name, at the leading edge, so the name has the column's width and no button's title
/// is cut.
///
/// One layout for both arrangements (`macos/DESIGN.md`, Layout): the buttons are the same views either way.
struct DetailHeaderRow: Layout {
    /// The least gap between the name and the actions beside it.
    let spacing: CGFloat
    /// How far under the row's top the actions sit beside the name: level with the name, under the state line.
    let actionsTop: CGFloat
    /// The gap between the name and the actions under it.
    let stackGap: CGFloat

    /// The actions go under the name: a name block `name` wide and actions `actions` wide do not fit in `width`.
    /// A header without actions never stacks.
    static func isStacked(width: CGFloat, name: CGFloat, actions: CGFloat, spacing: CGFloat) -> Bool {
        actions > 0 && name + spacing + actions > width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let name = subviews[0].sizeThatFits(.unspecified)
        let actions = subviews[1].sizeThatFits(.unspecified)
        guard let width = proposal.width, width.isFinite else {
            return CGSize(
                width: name.width + (actions.width > 0 ? spacing + actions.width : 0),
                height: max(name.height, actions.height > 0 ? actionsTop + actions.height : 0))
        }
        return CGSize(width: width, height: frames(subviews, width: width, name: name, actions: actions).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let frames = frames(
            subviews, width: bounds.width, name: subviews[0].sizeThatFits(.unspecified),
            actions: subviews[1].sizeThatFits(.unspecified))
        for (subview, frame) in zip(subviews, [frames.name, frames.actions]) {
            // A subview that has its own width is offered no width at all, as a stack offers it: offered that
            // very width, a row of a text and a button was seen to cut the button's title.
            let fits = frame.width >= subview.sizeThatFits(.unspecified).width
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                proposal: fits ? .unspecified : ProposedViewSize(width: frame.width, height: nil))
        }
    }

    /// The two frames in a row `width` wide (each subview is offered its frame's width), and the row's height.
    private func frames(
        _ subviews: Subviews, width: CGFloat, name: CGSize, actions: CGSize
    ) -> (name: CGRect, actions: CGRect, height: CGFloat) {
        guard Self.isStacked(width: width, name: name.width, actions: actions.width, spacing: spacing) else {
            // Beside: the actions at their own width; the name has the rest, and is cut only without actions.
            let nameWidth = min(name.width, max(width - (actions.width > 0 ? spacing + actions.width : 0), 0))
            return (
                CGRect(x: 0, y: 0, width: nameWidth, height: name.height),
                CGRect(x: width - actions.width, y: actionsTop, width: actions.width, height: actions.height),
                max(name.height, actions.height > 0 ? actionsTop + actions.height : 0)
            )
        }
        // Under: both at the column's width at most; what is wider is cut on its one line.
        let nameWidth = min(name.width, width)
        let actionsWidth = min(actions.width, width)
        let nameHeight = subviews[0].sizeThatFits(ProposedViewSize(width: nameWidth, height: nil)).height
        let actionsHeight = subviews[1].sizeThatFits(ProposedViewSize(width: actionsWidth, height: nil)).height
        return (
            CGRect(x: 0, y: 0, width: nameWidth, height: nameHeight),
            CGRect(x: 0, y: nameHeight + stackGap, width: actionsWidth, height: actionsHeight),
            nameHeight + stackGap + actionsHeight
        )
    }
}
