import SwiftUI

/// The list column of a scope with no skills to list: a project without skills.toml, a project whose folder is not
/// on disk, or the window before the CLI is ready. Empty, except for the failure banner of the last run, in the
/// place the skills list shows it: a Set Up that failed would otherwise be told only by the Activity drawer.
struct NotSetUpColumn: View {
    @Environment(ActionRunner.self) private var runner
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            if let message = runner.banner {
                FailureBanner(
                    message,
                    onDetails: { if let id = runner.bannerID { runner.showDetails(of: id) } },
                    onDismiss: { runner.dismissBanner() },
                    onRetry: { runner.retry() },
                    onSignIn: { openSettings() }
                )
                .padding(.horizontal, Spacing.s)
                .padding(.top, Spacing.s)
            }
            Color.surfaceWindow
        }
        .background(Color.surfaceWindow)
    }
}
