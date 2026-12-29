import SkillcaskCore
import SwiftUI

/// The Overview header's warning when a read failed while a snapshot stays on screen: a refresh that read `status`
/// but not `audit` or `doctor` (`ScopeStore.partialFailure`), one that failed entirely (`refreshError`) or a failed
/// check (`checkError`). One compact strip and a Details link that shows the failure under it (the error's
/// sentences and the CLI's stderr), selectable, as a banner's Details would. A failed check has Open Settings before
/// it when the token there can help, and shows in a selected skill's header too.
struct PartialRefreshStrip: View {
    let text: String
    let error: CLIError
    /// Opens Settings › Updates; nil draws no link.
    let onOpenSettings: (() -> Void)?
    @State private var showsDetails: Bool

    /// - Parameter showsDetails: Starts with the details open (previews).
    init(_ failure: ScopeStore.PartialFailure, showsDetails: Bool = false) {
        self.init(StripCopy.partialRefresh(failure), error: failure.error, showsDetails: showsDetails)
    }

    /// A failed check for updates; `openSettings` is offered only where it can help.
    init(_ notice: CheckFailureNotice, showsDetails: Bool = false, openSettings: @escaping () -> Void) {
        self.init(
            notice.text, error: notice.error, showsDetails: showsDetails,
            onOpenSettings: notice.offersSettings ? openSettings : nil)
    }

    init(
        _ text: String, error: CLIError, showsDetails: Bool = false, onOpenSettings: (() -> Void)? = nil
    ) {
        self.text = text
        self.error = error
        self.onOpenSettings = onOpenSettings
        _showsDetails = State(initialValue: showsDetails)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            MessageStrip(
                .warning, text: text, density: .compact,
                secondary: onOpenSettings.map { .link(OutcomeCopy.openSettings, action: $0) },
                trailing: .link(showsDetails ? StripCopy.hideDetails : OutcomeCopy.details) {
                    showsDetails.toggle()
                })
            if showsDetails {
                // The headers do not scroll and the CLI's stderr has no limit: past the height it scrolls here.
                ContentHeight(max: Self.maxDetailsHeight) {
                    ScrollView { detailsText }
                        .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
    }

    private var detailsText: some View {
        Text(Self.details(of: error))
            .font(Font.Token.monoSmall)
            .foregroundStyle(Color.textSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The Details of a failed update's sheet have the same: about eight lines.
    static let maxDetailsHeight = ReviewRunDetails.maxHeight

    /// What Details shows: the message's sentences, then the transcript when there is one.
    static func details(of error: CLIError) -> String {
        let message = ErrorCopy.message(for: error)
        return [message.title, message.reason, message.action, message.details].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Its one subview, a scroll view, as tall as the content and at most `max`: a `frame(maxHeight:)` would take all of
/// it for a line of text.
private struct ContentHeight: Layout {
    let max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, max))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
