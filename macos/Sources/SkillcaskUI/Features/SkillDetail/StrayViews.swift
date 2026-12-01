import SwiftUI

/// Subviews a layout has no cell for: in `AgentLines` a view after the last whole agent, in `VersionRows` a view
/// without `versionCell(_:)`. Either is a mistake in the caller, so a debug build stops at it. A release build
/// draws such a view on a line of its own under the layout's content: a subview that nothing places is drawn
/// centred over the others.
enum StrayViews {
    /// Told of the mistake: `assertionFailure`, which a release build ignores. A test replaces it to see the
    /// views placed.
    nonisolated(unsafe) static var report: (String) -> Void = { assertionFailure($0) }

    /// The tops of lines `heights` tall under content that ends at `bottom`, and where the last line ends. The
    /// lines are `spacing` apart and that far from the content; the first has no gap over it without content.
    static func lines(
        under bottom: CGFloat, heights: [CGFloat], spacing: CGFloat
    ) -> (tops: [CGFloat], bottom: CGFloat) {
        var y = bottom
        var tops: [CGFloat] = []
        for height in heights {
            if y > 0 {
                y += spacing
            }
            tops.append(y)
            y += height
        }
        return (tops, y)
    }
}
