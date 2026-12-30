import SwiftUI

/// The line at the top of a sheet that covers the skills list, and so the strip of a link that waits there: which
/// link, and why it does not open (`LinkOffer.note`). No buttons: the sheet is to be finished first.
private struct WaitingLinkNote: ViewModifier {
    /// Nil in previews and tests that host a sheet alone.
    @Environment(AppStore.self) private var app: AppStore?
    @Environment(ActionRunner.self) private var runner: ActionRunner?

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if let offer, let note = offer.note {
                MessageStrip(.info, text: note, monoFragment: offer.package, density: .sheet)
                    .padding(.vertical, Spacing.cardGap)
                    .padding(.horizontal, Spacing.xl)
                Rectangle()
                    .fill(Color.separator)
                    .frame(height: Size.hairline)
            }
            content
        }
        .background(Color.surfaceWindow)
    }

    private var offer: LinkOffer? {
        guard let app, let runner else { return nil }
        return app.linkOffer(runner: runner)
    }
}

extension View {
    /// Says at the top of this sheet that a link waits for it to close.
    func waitingLinkNote() -> some View {
        modifier(WaitingLinkNote())
    }
}
