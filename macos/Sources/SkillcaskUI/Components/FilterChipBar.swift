import SkillcaskDomain
import SwiftUI

/// The segmented filter above the list: one `FilterChip` per `Filter`, titles from `FilterCopy`, exactly one
/// active. "Needs attention" counts in the error colour, "Updates" in the update colour, the rest carry no badge.
/// A dimmed chip (List-States offline: "Updates" at 50 %) stays selectable but reads as unavailable.
///
/// The chips wrap rather than scroll or hide (`StableFlowLayout`, G21): five of them outgrow the 360 pt list
/// column. Line breaks count every chip that can carry a count as if it showed a two-digit badge, so the bar's
/// height changes only with the column's width, never with the counts; it is one line only where all five fit
/// with those reserved badges, a few points more than the drawn chips need.
public struct FilterChipBar: View {
    public let filters: [Filter]
    public let counts: [Filter: Int]
    public let dimmed: Set<Filter>
    @Binding public var selection: Filter

    /// List-States offline draws the Updates chip at `opacity: 0.5`.
    public static let dimmedOpacity: Double = 0.5

    public init(
        filters: [Filter] = Filter.allCases, counts: [Filter: Int] = [:], dimmed: Set<Filter> = [],
        selection: Binding<Filter>
    ) {
        self.filters = filters
        self.counts = counts
        self.dimmed = dimmed
        _selection = selection
    }

    /// The bar for a scope: counts from its `Attention` (rows needing a decision, rows with updates).
    public init(filters: [Filter] = Filter.allCases, attention: Attention, selection: Binding<Filter>) {
        self.init(filters: filters, counts: Self.counts(for: attention), selection: selection)
    }

    /// The chip counts an `Attention` yields: "Needs attention" is red plus amber, "Updates" the update count.
    nonisolated public static func counts(for attention: Attention) -> [Filter: Int] {
        [.needsAttention: attention.needing, .updates: attention.updates]
    }

    /// The badge colour of a filter's count.
    nonisolated public static func countSeverity(_ filter: Filter) -> Severity {
        switch filter {
        case .needsAttention: .error
        case .updates: .update
        case .all, .notManaged, .projectSkills: .neutral
        }
    }

    /// The count a chip's line break allows for (`StableFlowLayout`): a two-digit badge of the widest digits.
    nonisolated public static let reservedCount = 88

    /// Whether a filter's chip can carry a count, and so reserves the room of one when lines break.
    nonisolated public static func reservesCount(_ filter: Filter) -> Bool {
        countSeverity(filter) != .neutral
    }

    public var body: some View {
        StableFlowLayout(spacing: Spacing.inline) {
            ForEach(filters, id: \.self) { filter in
                FilterChip(
                    FilterCopy.title(filter), count: counts[filter], countSeverity: Self.countSeverity(filter),
                    isActive: selection == filter
                ) {
                    selection = filter
                }
                .opacity(dimmed.contains(filter) ? Self.dimmedOpacity : 1)
                if Self.reservesCount(filter) {
                    FilterChipSizer(title: FilterCopy.title(filter), count: Self.reservedCount)
                        .flowBreakTemplate()
                }
            }
        }
    }
}

/// Holds the selection the previews and the render tool bind to.
struct FilterChipBarSample: View {
    @State private var selection: Filter
    private let attention: Attention

    init(selection: Filter, attention: Attention) {
        _selection = State(initialValue: selection)
        self.attention = attention
    }

    var body: some View {
        FilterChipBar(attention: attention, selection: $selection)
    }
}

#Preview("FilterChipBar, light") {
    FilterChipBarSample(selection: .all, attention: Attention(errors: 3, warnings: 2, updates: 2))
        .padding(Spacing.l)
        .background(Color.surfaceWindow)
}

#Preview("FilterChipBar, dark") {
    FilterChipBarSample(selection: .needsAttention, attention: Attention(errors: 3, warnings: 2, updates: 2))
        .padding(Spacing.l)
        .background(Color.surfaceWindow)
        .preferredColorScheme(.dark)
}
