import Foundation
import Testing

@testable import SkillcaskCore

/// GitHub's rate limit is told from a network failure by the CLI's wording alone (D75 prints no kind), so the
/// messages here are the CLI's own (`src/http.rs` tests), and the contract test reads that source: a change of
/// wording there fails here. Times are fixed: the wait counts from the `receivedAt` passed in.
@Suite struct GitHubRateLimitTests {
    static let url = "https://api.github.com/repos/acme/skills/contents/SKILL.md"
    /// 2026-12-08T15:19:00Z.
    static let received = Date(timeIntervalSince1970: 1_796_743_140)
    /// 2026-12-08T15:23:00Z.
    static let reset = Date(timeIntervalSince1970: 1_796_743_380)

    func parse(_ tail: String, status: Int = 403) -> GitHubRateLimit? {
        GitHubRateLimit(message: "\(Self.url): HTTP \(status): \(tail)", receivedAt: Self.received)
    }

    @Test(.timeLimit(.minutes(1))) func readsASpentQuotaWithItsReset() throws {
        let limit = try #require(parse("GitHub API rate limit reached, it resets at 2026-12-08T15:23:00Z (in 4 min)"))
        #expect(!limit.isSecondary && !limit.tokenLiftsIt)
        #expect(limit.retryAt == nil && limit.resetsAt == Self.reset && limit.tryAgainAt == Self.reset)
    }

    /// The CLI prints `(in …)` only while the reset is ahead; without it the time had passed and is not kept.
    @Test(.timeLimit(.minutes(1))) func aResetThatHadPassedIsNotKept() throws {
        let limit = try #require(parse("GitHub API rate limit reached, it resets at 2026-12-08T15:00:00Z"))
        #expect(limit.resetsAt == nil && limit.tryAgainAt == nil)
    }

    /// A spent quota stays spent until its reset: the later of the wait and the reset.
    @Test(.timeLimit(.minutes(1))) func aSpentQuotaWaitsForTheLaterOfWaitAndReset() throws {
        let both = try #require(
            parse(
                "GitHub API rate limit reached, retry in 30s, it resets at 2026-12-08T15:23:00Z (in 4 min); set "
                    + "GITHUB_TOKEN for a far higher limit"))
        #expect(both.retryAt == Self.received.addingTimeInterval(30) && both.resetsAt == Self.reset)
        #expect(both.tryAgainAt == Self.reset)
        let longWait = try #require(
            parse("GitHub API rate limit reached, retry in 10 min, it resets at 2026-12-08T15:23:00Z (in 4 min)"))
        #expect(longWait.tryAgainAt == Self.received.addingTimeInterval(600))
        let waitOnly = try #require(parse("GitHub API rate limit reached, retry in 2 min", status: 429))
        #expect(waitOnly.tryAgainAt == Self.received.addingTimeInterval(120))
        let bare = try #require(parse("GitHub API rate limit reached"))
        #expect(bare.retryAt == nil && bare.resetsAt == nil && bare.tryAgainAt == nil)
    }

    @Test(.timeLimit(.minutes(1))) func readsASecondaryLimitAsATime() throws {
        let timed = try #require(parse("GitHub API secondary rate limit reached; retry in 45s"))
        #expect(timed.isSecondary && timed.tryAgainAt == Self.received.addingTimeInterval(45))
        let open = try #require(
            parse("GitHub API secondary rate limit reached; retry in a minute or later", status: 429))
        #expect(open.isSecondary && open.tryAgainAt == Self.received.addingTimeInterval(60))
        let unknownReceipt = try #require(
            GitHubRateLimit(
                message: "\(Self.url): HTTP 403: GitHub API secondary rate limit reached; retry in 45s", receivedAt: nil
            ))
        #expect(unknownReceipt.tryAgainAt == nil, "no receipt time, no time to name")
    }

    /// A limit hit while resolving a dependency: `resolve` appends `required by: …` on a line of its own
    /// (`src/commands.rs`), which `StderrReport` keeps in the error. Only the first line is the limit's.
    @Test(.timeLimit(.minutes(1))) func aLimitOnADependencyIsStillALimit() throws {
        let requiredBy = "\n  required by: acme/app (^1), acme/tools (^2)"
        let primary = try #require(
            parse("GitHub API rate limit reached, it resets at 2026-12-08T15:23:00Z (in 4 min)" + requiredBy))
        #expect(!primary.isSecondary && primary.tryAgainAt == Self.reset)
        let secondary = try #require(parse("GitHub API secondary rate limit reached; retry in 45s" + requiredBy))
        #expect(secondary.isSecondary && secondary.tryAgainAt == Self.received.addingTimeInterval(45))
        #expect(parse("GitHub API rate limit reached, and more words" + requiredBy) == nil, "the first line decides")
        let invocation = try Invocation(.outdated, in: .personal, capabilities: Fixture.capabilities)
        let result = RunResult(
            invocation: invocation, status: .exited(2), stdout: Data(),
            stderr: "error: \(Self.url): HTTP 403: GitHub API rate limit reached, retry in 2 min; set GITHUB_TOKEN for "
                + "a far higher limit\n  required by: acme/app (^1)\n  hint: run `skillcask auth set api.github.com`\n",
            receivedAt: Self.received)
        let viaStderr = try #require(GitHubRateLimit(result.failure()))
        #expect(viaStderr.tokenLiftsIt && viaStderr.tryAgainAt == Self.received.addingTimeInterval(120))
    }

    @Test(.timeLimit(.minutes(1))) func otherFailuresAreNotALimit() {
        #expect(parse("Service Unavailable", status: 503) == nil)
        #expect(
            GitHubRateLimit(message: "https://repo.packagist.org/p2/acme/x.json: connection refused", receivedAt: nil)
                == nil)
        #expect(
            GitHubRateLimit(
                message:
                    "\(Self.url): HTTP 403; check auth.json / COMPOSER_AUTH for api.github.com or run `skillcask auth set "
                    + "api.github.com` (GitHub: GITHUB_TOKEN, also for the anonymous rate limit)", receivedAt: nil)
                == nil)
        #expect(parse("GitHub API rate limit reached, and more words") == nil, "only the CLI's own tail")
        #expect(parse("GitHub API rate limit reached", status: 500) == nil)
    }

    /// `src/git.rs` prints a git server's own text with exit 3 after `git: <url>: `; that text may quote anything.
    @Test(.timeLimit(.minutes(1))) func aGitServersOwnTextIsNotALimit() {
        for text in [
            "GitHub API rate limit reached",
            "\(Self.url): HTTP 403: GitHub API rate limit reached",
            "https://api.github.com/x: HTTP 429: GitHub API secondary rate limit reached; retry in 45s",
        ] {
            let message = "git: https://git.example/acme/skills.git: \(text)"
            #expect(GitHubRateLimit(message: message, receivedAt: Self.received) == nil, "\(message)")
            #expect(GitHubRateLimit(.failed(code: .network, message: message, hint: nil, stderr: "")) == nil)
        }
    }

    /// Only the network exit (no token lifts it) and the sign-in exit (a token would) carry one; the error's
    /// receipt time is what the wait counts from.
    @Test(.timeLimit(.minutes(1))) func onlyTheNetworkAndSignInExitsCarryALimit() {
        let message = "\(Self.url): HTTP 403: GitHub API secondary rate limit reached; retry in 45s"
        let network = GitHubRateLimit(
            .failed(code: .network, message: message, hint: nil, stderr: "", receivedAt: .init(Self.received)))
        #expect(network?.tokenLiftsIt == false && network?.tryAgainAt == Self.received.addingTimeInterval(45))
        #expect(GitHubRateLimit(.failed(code: .signIn, message: message, hint: nil, stderr: ""))?.tokenLiftsIt == true)
        #expect(GitHubRateLimit(.failed(code: .problem, message: message, hint: nil, stderr: "")) == nil)
        #expect(GitHubRateLimit(.timedOut(after: .seconds(120))) == nil)
        #expect(GitHubRateLimit(nil) == nil)
        let earlier = CLIError.failed(
            code: .network, message: message, hint: nil, stderr: "", receivedAt: .init(.distantPast))
        #expect(
            earlier == .failed(code: .network, message: message, hint: nil, stderr: ""), "the time is not the failure")
    }

    /// A failed run carries the time it ended, so a wait names a time that does not move.
    @Test(.timeLimit(.minutes(1))) func aFailedRunCarriesItsReceiptTime() throws {
        let invocation = try Invocation(.outdated, in: .personal, capabilities: Fixture.capabilities)
        let result = RunResult(
            invocation: invocation, status: .exited(3), stdout: Data(),
            stderr: "error: \(Self.url): HTTP 403: GitHub API secondary rate limit reached; retry in 2 min\n",
            receivedAt: Self.received)
        #expect(GitHubRateLimit(result.failure())?.tryAgainAt == Self.received.addingTimeInterval(120))
    }

    /// The contract: every phrase the parser reads is still in the CLI source that prints it (`Limited::error`,
    /// `wait_shown`, and the `git: <url>: ` lead of a git server's text). Read from the repository this package
    /// lives in.
    @Test(.timeLimit(.minutes(1))) func theCLIStillPrintsTheWordsThisReads() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let http = try String(contentsOf: root.appending(path: "src/http.rs"), encoding: .utf8)
        for phrase in [
            "\"{shown}: HTTP {status}: {msg}\"",
            "\"GitHub API rate limit reached{}{}{token}\"",
            "\"GitHub API secondary rate limit reached; retry in {}\"",
            "\"GitHub API secondary rate limit reached; retry in a minute or later\"",
            "\", retry in {}\"",
            "\", it resets at {t}{}\"",
            "\" (in {})\"",
            "\"; set {h} for a far higher limit\"",
            "\"{secs}s\"",
            "\"{} min\"",
        ] {
            #expect(http.contains(phrase), "src/http.rs no longer prints \(phrase)")
        }
        let git = try String(contentsOf: root.appending(path: "src/git.rs"), encoding: .utf8)
        #expect(git.contains("\"git: {url}: {}\""), "src/git.rs no longer leads a server's text with git: <url>: ")
    }
}
