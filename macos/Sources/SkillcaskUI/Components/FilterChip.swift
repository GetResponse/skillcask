import SkillcaskDomain
import SwiftUI

/// One filter chip of the list header (Components board, "Filter chips and buttons"): a 22 pt capsule
/// (`Size.chip`, `Radius.pill`) in `calloutMedium`. Idle it is `textSecondary` on a transparent fill with a
/// `separatorStrong` hairline; active it is `accent` on `accentSoft` with no border. An optional count sits
/// in the small `CountBadge` (`Size.badgeSmall`, 16 pt) filled with the severity's dot colour, and an optional SF
/// Symbol before the title (the Add Skill sheet's source glyphs, `Pill.symbol(of:)`).
///
/// It is a `Button` with a custom style, so the focus ring, keyboard activation and the accessibility
/// button trait come from the system; only the drawing is custom.
public struct FilterChip: View {
    public let title: String
    /// The number in the badge; `nil` or `0` draws no badge (the board shows none on "Not managed").
    public let count: Int?
    /// The badge fill: `.error` for "Needs attention", `.update` for "Updates", `.neutral` otherwise.
    public let countSeverity: Severity
    public let isActive: Bool
    /// The glyph before the title; nil draws none (the list's filter chips).
    public let symbol: String?
    public let action: () -> Void

    public init(
        _ title: String, symbol: String? = nil, count: Int? = nil, countSeverity: Severity = .neutral,
        isActive: Bool, action: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = symbol
        self.count = count
        self.countSeverity = countSeverity
        self.isActive = isActive
        self.action = action
    }

    /// The badge text of a count: `nil` for no count or zero, otherwise the number in the user's locale.
    nonisolated public static func countText(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return count.formatted()
    }

    public var body: some View {
        Button(action: action) {
            FilterChipLabel(title: title, symbol: symbol, count: count, countSeverity: countSeverity)
        }
        .buttonStyle(ChipButtonStyle(isActive: isActive))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// What a chip holds: the optional glyph, the title and the count's badge.
private struct FilterChipLabel: View {
    let title: String
    let symbol: String?
    let count: Int?
    let countSeverity: Severity

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if let symbol {
                Image(systemName: symbol)
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            Text(title)
            if let count {
                CountBadge(count, severity: countSeverity, variant: .small)
            }
        }
    }
}

/// A chip's label at the chip's size with no button and no drawing: what `FilterChipBar` measures to reserve
/// the room of a count (G21). Not a control, so the keyboard and the pointer have nothing to reach.
struct FilterChipSizer: View {
    let title: String
    let count: Int?

    var body: some View {
        FilterChipLabel(title: title, symbol: nil, count: count, countSeverity: .neutral)
            .chipMetrics()
    }
}

extension View {
    /// The type and box of a chip's label: what sets a chip's size.
    fileprivate func chipMetrics() -> some View {
        font(Font.Token.calloutMedium)
            .lineLimit(1)
            .padding(.horizontal, Spacing.m)
            .frame(height: Size.chip)
    }
}

/// The chip's drawing: capsule, hairline when idle, `accentSoft` when active; the label dims while pressed.
private struct ChipButtonStyle: ButtonStyle {
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isActive ? Color.accent : Color.textSecondary)
            .chipMetrics()
            .background(isActive ? Color.accentSoft : Color.clear, in: Capsule())
            .overlay {
                CapsuleRing(width: Size.hairline)
                    .fill(isActive ? Color.clear : Color.separatorStrong, style: FillStyle(eoFill: true))
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? Self.pressedOpacity : 1)
    }

    /// Press feedback; the board has no pressed state, so this is the system push button's dimming.
    private static let pressedOpacity = 0.6
}

/// The idle hairline as a filled ring (the capsule minus the capsule inset by `width`), not a stroke: the
/// preview renderer's `cacheDisplay` draws a stroked 22 pt capsule with stray vertical bars at both ends
/// (the chip previews), while fills come out exact there and on screen alike.
struct CapsuleRing: Shape {
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Capsule().path(in: rect)
        path.addPath(Capsule().path(in: rect.insetBy(dx: width, dy: width)))
        return path
    }
}

#Preview("FilterChip, light") {
    HStack(spacing: Spacing.s) {
        FilterChip("All", isActive: true) {}
        FilterChip("Needs attention", count: 5, countSeverity: .error, isActive: false) {}
        FilterChip("Updates", count: 2, countSeverity: .update, isActive: false) {}
        FilterChip("Not managed", isActive: false) {}
    }
    .padding(Spacing.l)
    .background(Color.surfaceWindow)
}

#Preview("FilterChip, dark") {
    HStack(spacing: Spacing.s) {
        FilterChip("All", isActive: true) {}
        FilterChip("Needs attention", count: 5, countSeverity: .error, isActive: false) {}
        FilterChip("Updates", count: 2, countSeverity: .update, isActive: false) {}
        FilterChip("Not managed", isActive: false) {}
    }
    .padding(Spacing.l)
    .background(Color.surfaceWindow)
    .preferredColorScheme(.dark)
}
