import SkillcaskDomain
import SwiftUI

/// One sidebar row (Main board, Components "Project row"): the scope glyph in the Iris accent (a person for My
/// Skills, a folder for a project), the name in `textPrimary`, the path under it in `textSecondary` 11 pt for a
/// project, and the `ScopeBadge` at the trailing end. 30 pt tall, 40 with the subtitle (`Size.sidebarRow*`).
/// A project whose folder has no skills.toml yet draws the dashed `textTertiary` folder and "Not set up" in its
/// subtitle's place (the board's `infra-playbooks` row), the same dashed vocabulary as `StatusDot.notSetUp`.
/// Selection is drawn by the `List`, never here. The system fills the selected row with the accent while the
/// sidebar has the keyboard in the key window; the sidebar says so with `isEmphasized`, and the name, the subtitle
/// and the glyph are then white (`macos/DESIGN.md` G20): the greys and the Iris glyph measured 1.1:1 to 1.9:1 on
/// that fill. `backgroundProminence` is honoured too (in the key window only, like `isEmphasized`) but not
/// relied on: it was observed to stay `.standard` on such a row (macOS 27). The grey fill of a sidebar without
/// the keyboard keeps the normal colours.
struct ScopeRow: View {
    let item: AppStore.ScopeItem
    /// The scope's attention once it was visited; nil draws no badge.
    let attention: Attention?
    /// The row is the selection of a sidebar that has the keyboard (`SidebarView`).
    var isEmphasized = false

    /// The board's `stroke-dasharray="2 2"` on the not-set-up folder glyph.
    nonisolated static let dash: [CGFloat] = [2, 2]
    nonisolated static let dashWidth: CGFloat = 1.5

    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.controlActiveState) private var controlActiveState

    var body: some View {
        HStack(spacing: Spacing.s) {
            glyph
                .frame(width: Size.iconSidebar, height: Size.iconSidebar)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name)
                    .font(item.subtitle == nil ? Font.Token.body : Font.Token.bodyMedium)
                    .foregroundStyle(Self.nameColor(onSelection: onSelection))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(Font.Token.caption)
                        .foregroundStyle(Self.subtitleColor(isSetUp: item.isSetUp, onSelection: onSelection))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let attention {
                ScopeBadge(attention)
            }
        }
        .frame(height: item.subtitle == nil ? Size.sidebarRow : Size.sidebarRowSubtitle)
        .accessibilityElement(children: .combine)
        .accessibilityValue(ShellCopy.rowState(isSetUp: item.isSetUp, isMissing: item.isMissing) ?? "")
    }

    // MARK: - Derived

    /// The row lies on the selection's accent fill.
    private var onSelection: Bool {
        Self.isOnAccent(
            isEmphasized: isEmphasized || prominence == .increased, isKey: controlActiveState == .key)
    }

    /// The accent fill is drawn for the selection of the list with the keyboard, in the key window only: under a
    /// sheet, or in a window behind another, the fill is grey and the text keeps its colours.
    nonisolated static func isOnAccent(isEmphasized: Bool, isKey: Bool) -> Bool {
        isEmphasized && isKey
    }

    /// The name: `textPrimary`, white on the selection.
    static func nameColor(onSelection: Bool) -> Color {
        onSelection ? SkillRow.selectedPrimary : Color.textPrimary
    }

    /// The path in `textSecondary`, "Not set up" in `textTertiary`; white on the selection, where neither grey
    /// reads. Opaque white, not the skill row's 82 %: on the system blue that is 3.1:1 in light and 3.9:1 in
    /// dark, against 3.9:1 and 5.0:1 for opaque white, so only this reaches 4.5:1 in dark; the 11 pt regular
    /// against the name's 13 pt medium keeps the two apart.
    static func subtitleColor(isSetUp: Bool, onSelection: Bool) -> Color {
        if onSelection {
            return SkillRow.selectedPrimary
        }
        return isSetUp ? Color.textSecondary : Color.textTertiary
    }

    /// The glyph: the Iris accent, the dashed folder in `textTertiary`; white on the selection.
    static func glyphColor(isSetUp: Bool, onSelection: Bool) -> Color {
        if onSelection {
            return SkillRow.selectedPrimary
        }
        return isSetUp ? Color.accent : Color.textTertiary
    }

    /// The path, or "Not set up" in its place for a folder without skills.toml.
    private var subtitle: String? {
        guard item.subtitle != nil else { return nil }
        return ShellCopy.rowState(isSetUp: item.isSetUp, isMissing: item.isMissing) ?? item.subtitle
    }

    // MARK: - Subviews

    @ViewBuilder private var glyph: some View {
        let color = Self.glyphColor(isSetUp: item.scope.isPersonal || item.isSetUp, onSelection: onSelection)
        if item.scope.isPersonal {
            Image(systemName: "person.crop.circle")
                .resizable()
                .scaledToFit()
                .foregroundStyle(color)
        } else if item.isSetUp {
            Image(systemName: "folder")
                .resizable()
                .scaledToFit()
                .foregroundStyle(color)
        } else {
            FolderOutline()
                .stroke(color, style: StrokeStyle(lineWidth: Self.dashWidth, dash: Self.dash))
        }
    }
}

/// The board's folder path (`M1.5 4.5 … z` on a 16-unit box), scaled to its frame, so the dashed stroke matches
/// the dashed status dot rather than an SF Symbol's filled outline.
private struct FolderOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 16
        var path = Path()
        path.move(to: CGPoint(x: 1.5, y: 4.5))
        path.addQuadCurve(to: CGPoint(x: 3, y: 3), control: CGPoint(x: 1.5, y: 3))
        path.addLine(to: CGPoint(x: 6, y: 3))
        path.addLine(to: CGPoint(x: 7.5, y: 4.5))
        path.addLine(to: CGPoint(x: 13, y: 4.5))
        path.addQuadCurve(to: CGPoint(x: 14.5, y: 6), control: CGPoint(x: 14.5, y: 4.5))
        path.addLine(to: CGPoint(x: 14.5, y: 12))
        path.addQuadCurve(to: CGPoint(x: 13, y: 13.5), control: CGPoint(x: 14.5, y: 13.5))
        path.addLine(to: CGPoint(x: 3, y: 13.5))
        path.addQuadCurve(to: CGPoint(x: 1.5, y: 12), control: CGPoint(x: 1.5, y: 13.5))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: unit, y: unit).translatedBy(x: rect.minX, y: rect.minY))
    }
}
