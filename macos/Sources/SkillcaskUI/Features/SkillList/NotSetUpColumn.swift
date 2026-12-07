import SwiftUI

/// The list column of a scope with no skills to list: a project without skills.toml, a project whose folder is not
/// on disk, or the window before the CLI is ready. Empty, except for the failure banner of the last run, in the
/// place the skills list shows it: a Set Up that failed would otherwise be told only by the Activity drawer.
/// Retry shows only for a message that asks for it (`FailureBanner.showsRetry`): never for a folder that went
/// away (`CLIError.folderMissing` carries no remedy), where the Overview beside it offers Open Folder…. The Retry
/// of a failed Sync (another scope's, whose banner shows here too) asks as in the skills list
/// (`AppStore.retry(runner:)`).
struct NotSetUpColumn: View {
    /// Optional: the column is also drawn without the app's stores around it.
    @Environment(AppStore.self) private var app: AppStore?
    @Environment(ActionRunner.self) private var runner
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            if let message = runner.banner {
                FailureBanner(
                    message,
                    onDetails: { if let id = runner.bannerID { runner.showDetails(of: id) } },
                    onDismiss: { runner.dismissBanner() },
                    onRetry: {
                        guard let app else {
                            runner.retry()
                            return
                        }
                        app.retry(runner: runner)
                    },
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
