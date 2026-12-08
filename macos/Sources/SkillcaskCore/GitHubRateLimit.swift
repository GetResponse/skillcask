import Foundation

/// A GitHub API rate limit the CLI reported (spec D75): exit 3 when a token does not lift it (a spent quota on a
/// request that carried one, any secondary limit), exit 2 when one would (a spent quota without a token). Exit 3
/// alone reads as a network failure; the network is fine here and waiting is the remedy.
///
/// The CLI prints no machine-readable kind for it, so this reads the stable part of its message (`src/http.rs`,
/// `Limited::error`): `GitHub API rate limit reached` or `GitHub API secondary rate limit reached`, then the wait it
/// names, `retry in 45s` / `2 min` / `a minute or later` and `it resets at 2026-12-08T15:23:00Z`. The words are
/// checked against that source by `GitHubRateLimitTests`, so a change of wording fails a test.
public struct GitHubRateLimit: Hashable, Sendable {
    /// The `Retry-After` wait the message names.
    public enum Wait: Hashable, Sendable {
        case seconds(Int)
        /// Rounded up by the CLI.
        case minutes(Int)
        /// A secondary limit without a usable `Retry-After`.
        case aMinuteOrLater
    }

    /// The marker of a spent quota.
    static let primaryMarker = "GitHub API rate limit reached"
    /// The marker of a secondary limit.
    static let secondaryMarker = "GitHub API secondary rate limit reached"

    public let isSecondary: Bool
    /// `retry in …`, which GitHub asks to honour before the reset; nil when the message names none.
    public let retryIn: Wait?
    /// `it resets at …`: when a spent quota comes back; nil when the message names none (or the time has passed).
    public let resetsAt: Date?

    public init(isSecondary: Bool = false, retryIn: Wait? = nil, resetsAt: Date? = nil) {
        self.isSecondary = isSecondary
        self.retryIn = retryIn
        self.resetsAt = resetsAt
    }

    /// The limit `message` (the CLI's `error:` line) reports; nil when it reports none.
    public init?(message: String) {
        let secondary = message.contains(Self.secondaryMarker)
        guard secondary || message.contains(Self.primaryMarker) else { return nil }
        isSecondary = secondary
        retryIn = message.firstMatch(of: #/retry in (?<wait>a minute or later|\d+s|\d+ min)\b/#)
            .flatMap { Wait(String($0.wait)) }
        resetsAt = message.firstMatch(of: #/it resets at (?<at>\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)/#)
            .flatMap { try? Date(String($0.at), strategy: .iso8601) }
    }

    /// The limit `error` reports: a CLI failure with the network exit (no token lifts it) or the sign-in exit (a
    /// token would) whose message names one; nil for anything else.
    public init?(_ error: CLIError?) {
        guard case .failed(let code, let message, _, _) = error, code == .network || code == .signIn else {
            return nil
        }
        self.init(message: message)
    }
}

extension GitHubRateLimit.Wait {
    /// `45s`, `2 min` or `a minute or later`, as `wait_shown` in `src/http.rs` prints them.
    init?(_ text: String) {
        if text == "a minute or later" {
            self = .aMinuteOrLater
        } else if text.hasSuffix(" min"), let minutes = Int(text.dropLast(4)) {
            self = .minutes(minutes)
        } else if text.hasSuffix("s"), let seconds = Int(text.dropLast()) {
            self = .seconds(seconds)
        } else {
            return nil
        }
    }
}
