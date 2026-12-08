import Foundation
import Testing

@testable import SkillcaskCore

/// GitHub's rate limit is told from a network failure by the CLI's wording alone (D75 prints no kind), so the
/// messages here are the CLI's own (`src/http.rs` tests), and the contract test reads that source: a change of
/// wording there fails here.
@Suite struct GitHubRateLimitTests {
    static let url = "https://api.github.com/repos/acme/skills/contents/SKILL.md"

    @Test(.timeLimit(.minutes(1))) func readsASpentQuotaWithItsReset() throws {
        let limit = try #require(
            GitHubRateLimit(
                message:
                    "\(Self.url): HTTP 403: GitHub API rate limit reached, it resets at 2026-12-08T15:23:00Z (in 4 min)"
            ))
        #expect(!limit.isSecondary)
        #expect(limit.retryIn == nil)
        #expect(limit.resetsAt == Date(timeIntervalSince1970: 1_796_743_380))
    }

    @Test(.timeLimit(.minutes(1))) func readsTheRetryAfterBeforeTheReset() throws {
        let limit = try #require(
            GitHubRateLimit(
                message:
                    "\(Self.url): HTTP 403: GitHub API rate limit reached, retry in 30s, it resets at 2026-12-08T15:23:00Z "
                    + "(in 4 min); set GITHUB_TOKEN for a far higher limit"))
        #expect(limit.retryIn == .seconds(30))
        #expect(limit.resetsAt == Date(timeIntervalSince1970: 1_796_743_380))
        #expect(
            GitHubRateLimit(message: "x: HTTP 429: GitHub API rate limit reached, retry in 2 min")?.retryIn
                == .minutes(2))
        let bare = try #require(GitHubRateLimit(message: "x: HTTP 403: GitHub API rate limit reached"))
        #expect(bare.retryIn == nil && bare.resetsAt == nil)
    }

    @Test(.timeLimit(.minutes(1))) func readsASecondaryLimit() throws {
        let timed = try #require(
            GitHubRateLimit(message: "\(Self.url): HTTP 403: GitHub API secondary rate limit reached; retry in 45s"))
        #expect(timed.isSecondary && timed.retryIn == .seconds(45) && timed.resetsAt == nil)
        let open = try #require(
            GitHubRateLimit(
                message: "\(Self.url): HTTP 429: GitHub API secondary rate limit reached; retry in a minute or later"))
        #expect(open.isSecondary && open.retryIn == .aMinuteOrLater)
    }

    @Test(.timeLimit(.minutes(1))) func otherFailuresAreNotALimit() {
        #expect(GitHubRateLimit(message: "\(Self.url): HTTP 503") == nil)
        #expect(GitHubRateLimit(message: "https://repo.packagist.org/p2/acme/x.json: connection refused") == nil)
        #expect(
            GitHubRateLimit(
                message:
                    "\(Self.url): HTTP 403; check auth.json / COMPOSER_AUTH for api.github.com or run `skillcask auth set "
                    + "api.github.com` (GitHub: GITHUB_TOKEN, also for the anonymous rate limit)") == nil)
    }

    /// Only the network exit (no token lifts it) and the sign-in exit (a token would) carry one.
    @Test(.timeLimit(.minutes(1))) func onlyTheNetworkAndSignInExitsCarryALimit() {
        let message = "x: HTTP 403: GitHub API secondary rate limit reached; retry in a minute or later"
        #expect(GitHubRateLimit(.failed(code: .network, message: message, hint: nil, stderr: "")) != nil)
        #expect(GitHubRateLimit(.failed(code: .signIn, message: message, hint: nil, stderr: "")) != nil)
        #expect(GitHubRateLimit(.failed(code: .problem, message: message, hint: nil, stderr: "")) == nil)
        #expect(GitHubRateLimit(.timedOut(after: .seconds(120))) == nil)
        #expect(GitHubRateLimit(nil) == nil)
    }

    /// The contract: every phrase the parser reads is still in the CLI source that prints it (`Limited::error`,
    /// `wait_shown`). Read from the repository this package lives in.
    @Test(.timeLimit(.minutes(1))) func theCLIStillPrintsTheWordsThisReads() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "src/http.rs")
        let text = try String(contentsOf: source, encoding: .utf8)
        for phrase in [
            "\"\(GitHubRateLimit.primaryMarker){}{}{token}\"",
            "\"\(GitHubRateLimit.secondaryMarker); retry in {}\"",
            "\"\(GitHubRateLimit.secondaryMarker); retry in a minute or later\"",
            "\", retry in {}\"",
            "\", it resets at {t}{}\"",
            "\"{secs}s\"",
            "\"{} min\"",
        ] {
            #expect(text.contains(phrase), "src/http.rs no longer prints \(phrase)")
        }
    }
}
