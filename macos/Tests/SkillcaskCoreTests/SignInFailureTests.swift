import Foundation
import Testing

@testable import SkillcaskCore

/// What a host answered with exit 2 is read from the CLI's wording (it prints no kind), so the messages here are the
/// CLI's own and the contract test reads the source that prints them.
@Suite struct SignInFailureTests {
    static let url = "https://api.github.com/repos/acme/skills/tags"

    static func line(_ url: String = url, host: String = "api.github.com", status: Int = 401) -> String {
        "\(url): HTTP \(status); check auth.json / COMPOSER_AUTH for \(host) or run `skillcask auth set \(host)`"
    }

    static func read(_ message: String, code: ExitCode = .signIn) -> SignInFailure? {
        SignInFailure(.failed(code: code, message: message, hint: nil, stderr: ""))
    }

    @Test(.timeLimit(.minutes(1))) func readsWhatGitHubAnsweredFromTheCLIsOutput() throws {
        let invocation = try Invocation(.outdated, in: .personal, capabilities: Fixture.capabilities)
        for tail in [" (GitHub: GITHUB_TOKEN, also for the anonymous rate limit)", "\n  required by: acme/app (^1)"] {
            let result = RunResult(
                invocation: invocation, status: .exited(2), stdout: Data(), stderr: "error: \(Self.line())\(tail)\n")
            #expect(SignInFailure(result.failure()) == .refused(host: "api.github.com"))
        }
        // Valid tokens get a 403 too: its own case.
        #expect(Self.read(Self.line(status: 403)) == .denied(host: "api.github.com"))
        #expect(Self.read(Self.line())?.isGitHub == true && Self.read(Self.line(status: 403))?.isGitHub == true)
        // Only the status and the semicolon are read; what follows may be reworded.
        #expect(Self.read("\(Self.url): HTTP 401; the token was refused") == .refused(host: "api.github.com"))
    }

    @Test(.timeLimit(.minutes(1))) func namesAnyOtherHost() {
        let registry = Self.line("https://git.acme.example/packages.json", host: "git.acme.example")
        #expect(Self.read(registry) == .refused(host: "git.acme.example"))
        #expect(Self.read(registry)?.isGitHub == false)
        let port = Self.line("https://git.acme.example:8443/p.json", host: "git.acme.example:8443", status: 403)
        #expect(Self.read(port) == .denied(host: "git.acme.example:8443"))
        let lookalike = Self.line("https://api.github.com.acme.example/x", host: "api.github.com.acme.example")
        #expect(Self.read(lookalike)?.isGitHub == false)
    }

    @Test(.timeLimit(.minutes(1))) func aGitServersTextIsNotRead() {
        #expect(Self.read("git: https://git.acme.example/x.git: \(Self.line())") == nil)
        #expect(Self.read("acme/skills: git: https://git.acme.example/x.git: \(Self.line())") == nil)
        #expect(Self.read("acme/legit: \(Self.line())") == .refused(host: "api.github.com"), "a package's name")
        let registry = Self.line("https://git.acme.example/packages.json", host: "git.acme.example")
        #expect(
            Self.read("repository git: \(registry)") == .refused(host: "git.acme.example"), "a repository's name")
    }

    /// The CLI redacts userinfo; the host, which the app shows, could not carry it anyway.
    @Test(.timeLimit(.minutes(1))) func userinfoIsNeverTheHost() {
        for userinfo in ["user:secret@", "secret@", "user:se@cret@"] {
            let failure = Self.read("https://\(userinfo)git.acme.example/packages.json: HTTP 401; check auth.json")
            #expect(failure == .refused(host: "git.acme.example"))
        }
        #expect(Self.read("https://user:sec/ret@git.acme.example/x: HTTP 401; check auth.json") == nil)
        let tag = "https://api.github.com/repos/acme/skills/zipball/refs/tags/pdf@1.0.0: HTTP 401; check auth.json"
        #expect(Self.read(tag) == .refused(host: "api.github.com"), "an @ in the path")
        #expect(Self.read("https://[::1]:8443/x: HTTP 403; check auth.json") == .denied(host: "[::1]:8443"))
        #expect(Self.read("https://git.acme.example: HTTP 401; x") == .refused(host: "git.acme.example"))
    }

    @Test(.timeLimit(.minutes(1))) func readsACredentialsFileThatDoesNot() {
        for source in ["COMPOSER_AUTH", "/Users/me/.composer/auth.json"] {
            let failure = Self.read("\(source): invalid auth JSON")
            #expect(failure == .invalidCredentials && failure?.isGitHub == false)
        }
    }

    @Test(.timeLimit(.minutes(1))) func otherFailuresAreNone() {
        #expect(SignInFailure(nil) == nil)
        #expect(SignInFailure(.cancelled) == nil)
        #expect(Self.read(Self.line(), code: .network) == nil)
        #expect(Self.read("git has no credential helper") == nil)
        let quota = "\(Self.url): HTTP 403: GitHub API rate limit reached; set GITHUB_TOKEN for a far higher limit"
        #expect(Self.read(quota) == nil, "a rate limit")
    }

    /// A check that asks for the same repository again and succeeds shows that GitHub accepted the token.
    @Test(.timeLimit(.minutes(1))) func namesTheRepositoryGitHubWasAskedFor() {
        func repository(_ message: String) -> String? {
            SignInFailure.gitHubRepository(of: .failed(code: .signIn, message: message, hint: nil, stderr: ""))
        }
        #expect(repository(Self.line()) == "acme/skills")
        #expect(repository("acme/app: \(Self.line(Self.url + "?per_page=100&page=1"))") == "acme/skills")
        #expect(repository(Self.line("https://api.github.com/repos/acme/my.skills/commits/main")) == "acme/my.skills")
        #expect(repository(Self.line("https://api.github.com/repositories/42/tags")) == nil)
        #expect(repository(Self.line("https://git.acme.example/repos/acme/skills/tags")) == nil)
        #expect(SignInFailure.gitHubRepository(of: .cancelled) == nil)
    }

    /// The contract: the words are still in the CLI source that prints them.
    @Test(.timeLimit(.minutes(1))) func theCLIStillPrintsTheWordsThisReads() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let http = try String(contentsOf: root.appending(path: "src/http.rs"), encoding: .utf8)
        #expect(http.contains("\"{shown}: HTTP {status}; "))
        #expect(http.contains("\"{source}: invalid auth JSON\""))
        let github = try String(contentsOf: root.appending(path: "src/github.rs"), encoding: .utf8)
        #expect(github.contains("\"https://\(SignInFailure.gitHubHost)\""))
    }
}
