import Foundation

/// Why the CLI exited 2, when its message says: a host answered 401 or 403, or a credentials file does not read. A
/// spent GitHub quota without a token also exits 2 and is `GitHubRateLimit`, not this.
///
/// - 401: the host refused the credentials it was sent, or asks for some.
/// - 403: the host denied access. That is not a refused token: a valid one may lack SSO authorisation or access to the
///   repository, an IP allow list may stand in the way, and a blocked repository answers 403 without any token.
///
/// The CLI prints no machine-readable kind for it, so this reads the first line of its message as `src/http.rs`
/// shapes it: `<url>: HTTP 401|403; …` (a rate limit has a colon there) and `<source>: invalid auth JSON`. A git
/// server's own text (`git: <url>: …`) is never read as one. The words are checked against that source by
/// `SignInFailureTests`.
public enum SignInFailure: Hashable, Sendable {
    /// HTTP 401 from `host` (`host:port` for a port the URL names).
    case refused(host: String)
    /// HTTP 403 from `host`.
    case denied(host: String)
    /// An `auth.json` or `COMPOSER_AUTH` is not valid: nothing was asked.
    case invalidCredentials

    /// GitHub's API, the host the app stores its token for (`auth set api.github.com`). Any other host (a private
    /// registry, a GitHub Enterprise server) has credentials that token has no part in.
    public static let gitHubHost = "api.github.com"

    public init?(_ error: CLIError?) {
        guard case .failed(.signIn, let message, _, _, _) = error else { return nil }
        let firstLine = message.prefix { !$0.isNewline }
        // Locals: `Regex` is not `Sendable`, so it cannot be a static.
        // The CLI redacts userinfo; were it there all the same, it is skipped and never part of `host`.
        let answer =
            #/(?<before>.*?)https?://(?:[^/\s?#]*@)?(?<host>(?:[\w.\-]+|\[[0-9A-Fa-f:.]+\])(?::\d+)?)(?:[/?#]\S*)?: HTTP (?<status>401|403);.*/#
        // `git: ` where the CLI starts it: `acme/legit: ` is a package, `repository git: ` a Composer repository.
        let fromGit = #/(?:^|: )git: /#
        if let match = firstLine.wholeMatch(of: answer), !match.before.contains(fromGit) {
            let host = String(match.host)
            self = match.status == "401" ? .refused(host: host) : .denied(host: host)
        } else if firstLine.hasSuffix(": invalid auth JSON") {
            self = .invalidCredentials
        } else {
            return nil
        }
    }

    /// GitHub's API answered: the token in Settings may be the one it was sent.
    public var isGitHub: Bool {
        switch self {
        case .refused(let host), .denied(let host): host == Self.gitHubHost
        case .invalidCredentials: false
        }
    }

    /// The `owner/repo` whose API request `error` names, which is also the name of a GitHub package; nil for any other
    /// address.
    public static func gitHubRepository(of error: CLIError) -> String? {
        guard case .failed(_, let message, _, _, _) = error else { return nil }
        let request = #/https://api\.github\.com/repos/(?<name>[^/\s?#]+/[^/\s?#:]+)/.*/#
        return message.prefix { !$0.isNewline }.firstMatch(of: request).map { String($0.name) }
    }
}
