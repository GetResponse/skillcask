import Foundation

/// A GitHub API rate limit the CLI reported (spec D75): exit 3 when a token does not lift it (a spent quota on a
/// request that carried one, any secondary limit), exit 2 when one would (a spent quota without a token). Exit 3
/// alone reads as a network failure; the network is fine here and waiting is the remedy.
///
/// The CLI prints no machine-readable kind for it, so this reads its message as `src/http.rs` (`Limited::error`)
/// shapes it, end to end: `<url>: HTTP 403|429: GitHub API rate limit reached[, retry in <wait>][, it resets at
/// <time>[ (in <wait>)]][; set <how> for a far higher limit]`, or `<url>: HTTP 403|429: GitHub API secondary rate
/// limit reached; retry in <wait>`, where a wait is `45s`, `2 min` or (secondary only) `a minute or later`. A git
/// server's own text, which `src/git.rs` prints after `git: <url>: `, is never read as one. The words are checked
/// against that source by `GitHubRateLimitTests`, so a change of wording fails a test.
public struct GitHubRateLimit: Hashable, Sendable {
    public let isSecondary: Bool
    /// The CLI's exit was 2: the request carried no token, and one lifts the limit far higher.
    public let tokenLiftsIt: Bool
    /// When the wait the CLI named (`retry in …`, `Retry-After`) ends: the time the error was received plus that
    /// wait; nil when it named none or the receipt time is unknown.
    public let retryAt: Date?
    /// `it resets at …`: when a spent quota comes back; nil when the message names none, and when that time had
    /// passed as the CLI printed it (it then prints no `(in …)`).
    public let resetsAt: Date?

    public init(isSecondary: Bool = false, tokenLiftsIt: Bool = false, retryAt: Date? = nil, resetsAt: Date? = nil) {
        self.isSecondary = isSecondary
        self.tokenLiftsIt = tokenLiftsIt
        self.retryAt = retryAt
        self.resetsAt = resetsAt
    }

    /// When trying again can work: for a secondary limit its wait; for a spent quota the later of the wait and
    /// the reset, since the quota is spent until the reset whatever the wait. Nil when the message named neither.
    public var tryAgainAt: Date? {
        isSecondary ? retryAt : [retryAt, resetsAt].compactMap { $0 }.max()
    }

    /// The limit `message` (the CLI's `error:` line) reports; nil when it reports none. Only its first line is
    /// read: a limit hit on a dependency carries `required by: …` on the next (`required_by`, `src/commands.rs`).
    /// - Parameters:
    ///   - receivedAt: When the run ended, which the wait counts from; nil leaves `retryAt` nil.
    ///   - tokenLiftsIt: The CLI exited 2.
    public init?(message: String, receivedAt: Date?, tokenLiftsIt: Bool = false) {
        // The shape `Limited::error` prints after `{shown}: HTTP {status}: ` (`src/http.rs`), to the end. A local:
        // `Regex` is not `Sendable`, so it cannot be a static.
        let shape =
            #/(?<before>.*?)https?://\S+: HTTP (?:403|429): GitHub API (?:secondary rate limit reached; retry in (?<secondary>\d+s|\d+ min|a minute or later)|rate limit reached(?:, retry in (?<after>\d+s|\d+ min))?(?:, it resets at (?<reset>\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)(?<left> \(in (?:\d+s|\d+ min)\))?)?(?:; set .+ for a far higher limit)?)/#
        let firstLine = message.prefix { !$0.isNewline }
        guard let match = firstLine.wholeMatch(of: shape), !match.before.contains("git: ") else { return nil }
        let wait = (match.secondary ?? match.after).flatMap { Self.seconds(String($0)) }
        let reset = match.left == nil ? nil : match.reset.flatMap { try? Date(String($0), strategy: .iso8601) }
        self.init(
            isSecondary: match.secondary != nil, tokenLiftsIt: tokenLiftsIt,
            retryAt: wait.flatMap { seconds in receivedAt?.addingTimeInterval(seconds) }, resetsAt: reset)
    }

    /// The limit `error` reports: a CLI failure with the network exit (no token lifts it) or the sign-in exit (a
    /// token would) whose message names one; nil for anything else.
    public init?(_ error: CLIError?) {
        guard case .failed(let code, let message, _, _, let receivedAt) = error, code == .network || code == .signIn
        else {
            return nil
        }
        self.init(message: message, receivedAt: receivedAt.date, tokenLiftsIt: code == .signIn)
    }

    /// `45s`, `2 min` (rounded up by the CLI) or `a minute or later`, as `wait_shown` in `src/http.rs` prints them.
    static func seconds(_ text: String) -> TimeInterval? {
        if text == "a minute or later" { return 60 }
        if text.hasSuffix(" min"), let minutes = Int(text.dropLast(4)) { return TimeInterval(minutes * 60) }
        if text.hasSuffix("s"), let seconds = Int(text.dropLast()) { return TimeInterval(seconds) }
        return nil
    }
}
