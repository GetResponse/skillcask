import SkillcaskDomain
import SwiftUI

extension PreviewRegistry {
    /// The filter bar with the api scope's counts plus one idle and one active chip, the bar wrapping in a narrow
    /// list column, and the pills:
    /// sources in board order, the agent pill and two reach groups from the pdf audit row.
    static let chips: [Entry] = [
        Entry(id: "P2-3", state: "chips", size: CGSize(width: 640, height: 150)) { AnyView(ChipsSample()) },
        Entry(id: "P2-3", state: "chips-narrow", size: CGSize(width: 640, height: 500)) {
            AnyView(NarrowChipsSample())
        },
        Entry(id: "P2-3", state: "pills", size: CGSize(width: 640, height: 220)) { AnyView(PillsSample()) },
    ]
}

/// The list header's filter bar bound to the api scope's attention, then a default and an active chip.
private struct ChipsSample: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            FilterChipBarSample(selection: .needsAttention, attention: DesignFixtures.api.attention)
            HStack(spacing: Spacing.inline) {
                FilterChip("Updates", count: 2, countSeverity: .update, isActive: false) {}
                FilterChip("Updates", count: 2, countSeverity: .update, isActive: true) {}
            }
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.surfaceWindow)
    }
}

/// The filter bar at the usable widths of a 300 pt and a 360 pt list column (12 pt padding a side) on the grouped
/// ground: with the api scope's counts, with two-digit counts and with none, whose lines match (G21).
private struct NarrowChipsSample: View {
    static let widths: [CGFloat] = [Size.listMinWidth - 2 * Spacing.m, Size.listWidth - 2 * Spacing.m]
    static let attentions = [
        DesignFixtures.api.attention, Attention(errors: 40, warnings: 2, updates: 17), Attention(),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            ForEach(Self.widths, id: \.self) { width in
                HStack(alignment: .top, spacing: Spacing.l) {
                    Text(verbatim: "\(Int(width))")
                        .font(Font.Token.caption)
                        .foregroundStyle(Color.textSecondary)
                        .frame(width: Spacing.xxl, alignment: .trailing)
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        ForEach(Self.attentions.indices, id: \.self) { index in
                            FilterChipBarSample(selection: .updates, attention: Self.attentions[index])
                                .background(Color.surfaceGrouped)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                }
            }
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.surfaceWindow)
    }
}

/// Source pills in the board's order, the agent pill and the pdf row's reach groups (an empty group proves
/// it hides).
private struct PillsSample: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                Pill(source: SourceKind(parsing: "packagist"))
                Pill(source: SourceKind(parsing: "github:anthropics/skills"))
                Pill(source: .git)
                Pill(source: .skillsSh)
                Pill(source: SourceKind(parsing: "acme"))
            }
            HStack(spacing: Spacing.s) {
                Pill(source: .project)
                Pill(source: .local)
                Pill(blocked: .github)
                Pill("Claude Code", style: .agent)
            }
            if let pdf = DesignFixtures.apiAudit.skills.first(where: { $0.skill == "pdf" }) {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ChipGroup(
                        label: ReachCopy.label(.commands), items: pdf.commands, labelWidth: chipGroupPreviewLabelWidth)
                    ChipGroup(
                        label: ReachCopy.label(.network), items: pdf.network, labelWidth: chipGroupPreviewLabelWidth)
                    ChipGroup(label: ReachCopy.label(.env), items: pdf.env, labelWidth: chipGroupPreviewLabelWidth)
                }
            }
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.surfaceWindow)
    }
}
