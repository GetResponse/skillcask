import SkillcaskCore

/// Why the last check for updates (`outdated`) failed, as the failed-check strip and Update All's tooltip tell it
/// apart. Read from `ScopeStore.checkError`; nothing else is asked.
enum CheckFailure: Hashable {
    /// GitHub refused the token it was sent (HTTP 401).
    case tokenRefused
    /// GitHub denied access (HTTP 403): not a word about the token itself.
    case accessDenied
    /// GitHub's rate limit (`GitHubRateLimit`): not offline.
    case rateLimited
    /// Another host, a private registry say, answered 401.
    case hostRefused(String)
    /// Another host answered 403.
    case hostDenied(String)
    /// The network exit: the scope is offline and the list says so.
    case offline
    /// Anything else, with its first sentence (`ErrorCopy`): an `auth.json` that does not read, a timeout.
    case other(String)

    init(_ error: CLIError) {
        let signIn = SignInFailure(error)
        switch signIn {
        case .refused(let host): self = signIn?.isGitHub == true ? .tokenRefused : .hostRefused(host)
        case .denied(let host): self = signIn?.isGitHub == true ? .accessDenied : .hostDenied(host)
        case .invalidCredentials, nil:
            if GitHubRateLimit(error) != nil {
                self = .rateLimited
            } else if case .failed(.network, _, _, _, _) = error {
                self = .offline
            } else {
                self = .other(ErrorCopy.message(for: error).title)
            }
        }
    }

    /// Open Settings beside the failure, only where the token stored there can help: GitHub's API answered 401 or
    /// 403 and the CLI's hint, if it gave one, is what Settings does, or its rate limit is one a token lifts.
    static func offersSettings(_ error: CLIError) -> Bool {
        if SignInFailure(error)?.isGitHub == true {
            return ErrorCopy.action(forHint: error.hint).map { $0 == ErrorCopy.saveTokenAction } ?? true
        }
        return GitHubRateLimit(error)?.tokenLiftsIt == true
    }
}

/// The failed check as a strip says it, in the Overview header and in a selected skill's header, so a check shows
/// its failure wherever it was started.
public struct CheckFailureNotice: Hashable, Sendable {
    let text: String
    let error: CLIError
    let offersSettings: Bool

    init(_ error: CLIError, hadCheck: Bool, token: CLISettingsStore.RefusedToken) {
        text = StripCopy.checkFailure(error, hadCheck: hadCheck, token: token)
        self.error = error
        offersSettings = CheckFailure.offersSettings(error)
    }

    /// Nil without a failed check or a snapshot to show it over, and while offline, which the list's strip says.
    @MainActor init?(_ store: ScopeStore, settings: CLISettingsStore) {
        guard let error = store.checkError, let snapshot = store.snapshot, !store.isOffline else { return nil }
        self.init(error, hadCheck: snapshot.updatesCheckedAt != nil, token: settings.refusedToken(in: store.scope))
    }
}
