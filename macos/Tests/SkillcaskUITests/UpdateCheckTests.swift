import AppKit
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskCore
@testable import SkillcaskUI

/// What the app says of a check for updates: when the last one succeeded, why one failed, what Settings knows of a
/// refused token, why Update All is disabled, and where a check can be started.
@Suite @MainActor struct UpdateCheckTests {
    let client = FakeCLIClient()
    let scope = Scope.project(URL(fileURLWithPath: "/tmp/update-check-tests"))
    let capabilities = Capabilities(version: Capabilities.minimum)

    static let start = Date(timeIntervalSince1970: 1_796_743_380)  // 2026-12-08T15:23:00Z
    static let offline = CLIError.failed(code: .network, message: "no route", hint: nil, stderr: "")
    static let refused = DesignFixtures.tokenRefused
    static let registry = CLIError.failed(
        code: .signIn, message: "https://git.acme.example/packages.json: HTTP 401; check auth.json", hint: nil,
        stderr: "")
    static let denied = CLIError.failed(
        code: .signIn, message: "https://api.github.com/repos/acme/skills/tags: HTTP 403; check auth.json", hint: nil,
        stderr: "")
    static let malformed = CLIError.failed(
        code: .signIn, message: "COMPOSER_AUTH: invalid auth JSON", hint: nil, stderr: "")
    static let broken = CLIError.failed(code: .problem, message: "it broke", hint: nil, stderr: "")
    static let current =
        #"{"packages":[{"package":"acme/pdf","locked":"1.2.0","within":"1.2.0","latest":"1.2.0"}],"behind":[]}"#

    /// The same with the GitHub package `refused` and `denied` are about.
    static let currentOnGitHub =
        #"{"packages":[{"package":"acme/skills","locked":"1.0.0","within":"1.0.0","latest":"1.0.0"}],"behind":[]}"#

    func scriptTrio() async {
        await ScopeStoreTests.script(client, in: scope, status: ScopeStoreTests.status([("pdf", "1.2.0")]))
    }

    /// A store refreshed once, its clock at `start`.
    func loadedStore() async -> ScopeStore {
        await scriptTrio()
        let store = ScopeStore(scope: scope, client: client, capabilities: capabilities) { _ in
            SkillText.parse("# fake")
        }
        store.now = { Self.start }
        await store.refresh()
        return store
    }

    func check(_ store: ScopeStore, _ error: CLIError) async {
        await client.script(.outdated, in: scope, .error(error))
        await store.checkUpdates()
    }

    func app() -> AppStore {
        AppStore(settings: SettingsTests.settings(), client: client, capabilities: capabilities)
    }

    /// `app`'s store of `scope`, refreshed once.
    func loadedStore(of app: AppStore, _ scope: Scope) async throws -> ScopeStore {
        await ScopeStoreTests.script(client, in: scope, status: ScopeStoreTests.status([("pdf", "1.2.0")]))
        let store = try #require(app.store(for: scope))
        await store.refresh()
        return store
    }

    static func strip(_ store: ScopeStore, minutes: Double) throws -> String? {
        OverviewStrip.ready(try #require(store.snapshot), now: start.addingTimeInterval(minutes * 60)).checked
    }

    // MARK: - The check's time

    @Test(.timeLimit(.minutes(1))) func aLocalRefreshLeavesTheCheckTimeAlone() async throws {
        let store = await loadedStore()
        #expect(store.snapshot?.updatesCheckedAt == nil)
        #expect(try Self.strip(store, minutes: 0) == "Updates not checked")
        await client.json(.outdated, in: scope, Self.current)
        await store.checkUpdates()
        #expect(store.snapshot?.updatesCheckedAt == Self.start)

        store.now = { Self.start.addingTimeInterval(4 * 60) }
        await scriptTrio()
        await store.refreshAfterChange()
        #expect(await client.commands.filter { $0 == .status }.count == 2)
        #expect(store.snapshot?.updatesCheckedAt == Self.start, "a file change")
        await scriptTrio()
        await store.refresh()
        #expect(store.snapshot?.updatesCheckedAt == Self.start, "a refresh the user started")
        #expect(try Self.strip(store, minutes: 4) == "Checked 4 min ago")

        await check(store, Self.broken)
        #expect(store.snapshot?.updatesCheckedAt == Self.start, "a failed check")
        await client.json(.outdated, in: scope, Self.current)
        await store.checkUpdates()
        #expect(store.snapshot?.updatesCheckedAt == Self.start.addingTimeInterval(4 * 60))
    }

    @Test(.timeLimit(.minutes(1))) func noCheckTimeWhenNoCheckSucceeded() async throws {
        let store = await loadedStore()
        for error in [Self.refused, Self.broken, Self.offline] {
            await check(store, error)
            await scriptTrio()
            await store.refresh()
            #expect(store.snapshot?.updatesCheckedAt == nil)
            #expect(try Self.strip(store, minutes: 4) == "Updates not checked")
        }
    }

    /// The other way round: a check reads nothing on disk, so Health's and Security's time stays.
    @Test(.timeLimit(.minutes(1))) func aCheckLeavesTheReadTimeAlone() async {
        let store = await loadedStore()
        let read = store.snapshot?.checkedAt
        await client.json(.outdated, in: scope, Self.current)
        await store.checkUpdates()
        #expect(read != nil && store.snapshot?.checkedAt == read)
    }

    // MARK: - The failed-check strip

    @Test func theStripSaysWhatHappenedAndNamesALastCheckOnlyWhenThereWasOne() {
        let refusal =
            "Couldn’t check for updates: GitHub refused the stored token. Replace or remove it in Settings."
        #expect(StripCopy.checkFailure(Self.refused, hadCheck: false) == refusal)
        #expect(StripCopy.checkFailure(Self.refused, hadCheck: true) == refusal + " Updates are from the last check.")
        #expect(
            StripCopy.checkFailure(Self.refused, hadCheck: false, token: .again)
                == "Couldn’t check for updates: GitHub refused the token again. It may come from auth.json, "
                + "COMPOSER_AUTH, GITHUB_TOKEN or GH_TOKEN, which is sent before the one saved in Settings.")
        #expect(
            StripCopy.checkFailure(Self.refused, hadCheck: false, token: .elsewhere)
                == "Couldn’t check for updates: GitHub refused a token that is not saved in Settings. It may come "
                + "from auth.json, COMPOSER_AUTH, GITHUB_TOKEN, GH_TOKEN or git’s credential helper.")
        #expect(
            StripCopy.checkFailure(Self.denied, hadCheck: false)
                == "Couldn’t check for updates: GitHub denied access. The token it was sent, if any, may lack access "
                + "to a repository or need SSO authorisation.")
        #expect(
            StripCopy.checkFailure(Self.malformed, hadCheck: false)
                == "Couldn’t check for updates. COMPOSER_AUTH: invalid auth JSON.")
        for token in [CLISettingsStore.RefusedToken.stored, .again, .elsewhere] {
            for error in [Self.refused, Self.denied, Self.hinted(401), Self.hinted(403)] {
                #expect(
                    StripCopy.checkFailure(error, hadCheck: true, token: token)
                        == StripCopy.checkFailure(error, hadCheck: false, token: token)
                        + " Updates are from the last check.")
            }
        }
        let first = "Couldn’t check for updates: git.acme.example needs you to sign in."
        #expect(StripCopy.checkFailure(Self.registry, hadCheck: false) == first)
        #expect(StripCopy.checkFailure(Self.registry, hadCheck: true) == first + " Updates are from the last check.")
        #expect(StripCopy.checkFailure(Self.broken, hadCheck: false) == "Couldn’t check for updates. It broke.")
        #expect(
            StripCopy.checkFailure(Self.offline, hadCheck: false)
                == "Couldn’t check for updates: the network or a source can’t be reached.")
        #expect(
            StripCopy.checkFailure(ErrorCopyTests.secondaryLimit, hadCheck: false)
                == "GitHub’s rate limit was reached: updates could not be checked.")
        let errors = [Self.refused, Self.registry, Self.broken, Self.offline, ErrorCopyTests.secondaryLimit]
        for error in errors {
            #expect(!StripCopy.checkFailure(error, hadCheck: false).contains("last check"))
        }
    }

    /// GitHub's answer when the CLI knows which token it sent.
    static func hinted(_ status: Int, _ hint: String = "replace it in GITHUB_TOKEN; \(sentFirst)") -> CLIError {
        .failed(
            code: .signIn,
            message: "https://api.github.com/repos/acme/skills/tags: HTTP \(status); check auth.json / COMPOSER_AUTH "
                + "for api.github.com; the refused token came from GITHUB_TOKEN",
            hint: hint, stderr: "")
    }

    static let sentFirst = "it is sent before a token stored with `skillcask auth set`"
    static let setInSettings = "`skillcask auth set api.github.com --username oauth2`"

    /// One instruction, the CLI's: what this session knows of the token is a guess beside it.
    @Test func theCLIsHintReplacesTheGuess() {
        let lead = "Couldn’t check for updates: GitHub refused the token it was sent. "
        let denied =
            "Couldn’t check for updates: GitHub denied access. The token it was sent, if any, may lack access to a "
            + "repository or need SSO authorisation. "
        let named = "Replace it in GITHUB_TOKEN; \(Self.sentFirst)."
        for token in [CLISettingsStore.RefusedToken.stored, .again, .elsewhere] {
            #expect(StripCopy.checkFailure(Self.hinted(401), hadCheck: false, token: token) == lead + named)
            #expect(StripCopy.checkFailure(Self.hinted(403), hadCheck: false, token: token) == denied + named)
        }
        let settings = "\(Self.setInSettings) replaces it, `skillcask auth remove api.github.com` deletes it"
        #expect(
            StripCopy.checkFailure(Self.hinted(401, settings), hadCheck: false)
                == lead + "Save a new token in Settings.")
        #expect(
            StripCopy.checkFailure(Self.hinted(403, settings), hadCheck: false)
                == denied + "Check it on GitHub, or save another one in Settings.")
        // The strip's Details and a failed run's banner give the same instruction.
        for error in [Self.hinted(401), Self.hinted(403), Self.hinted(401, settings), Self.hinted(403, settings)] {
            let action = ErrorCopy.message(for: error).action ?? "none"
            #expect(StripCopy.checkFailure(error, hadCheck: false).hasSuffix(" " + action))
            #expect(PartialRefreshStrip.details(of: error).contains(action))
        }
    }

    /// Open Settings only beside a hint that starts with the command Settings runs, not one that mentions it.
    @Test func aHintThatPointsElsewhereHasNoOpenSettings() {
        let otherUsername =
            "`skillcask auth remove api.github.com` deletes it, then \(Self.setInSettings) stores one that GitHub reads"
        for status in [401, 403] {
            for (hint, offers) in [
                ("replace it in GITHUB_TOKEN; \(Self.sentFirst)", false), (otherUsername, false),
                ("\(Self.setInSettings) stores a token that is sent instead", true), (" ", true),
            ] {
                let error = Self.hinted(status, hint)
                #expect(CheckFailureNotice(error, hadCheck: false, token: .stored).offersSettings == offers, "\(hint)")
                #expect((ErrorCopy.message(for: error).remedy == .signIn) == offers, "\(hint)")
            }
        }
    }

    /// Only where the GitHub token can help: not every exit 2.
    @Test func openSettingsShowsOnlyWhereItsTokenCanHelp() {
        #expect(CheckFailure.offersSettings(Self.refused))
        #expect(CheckFailure.offersSettings(Self.denied))
        #expect(!CheckFailure.offersSettings(Self.registry))
        #expect(!CheckFailure.offersSettings(Self.malformed))
        #expect(CheckFailure.offersSettings(ErrorCopyTests.spentQuotaWithoutToken))
        #expect(!CheckFailure.offersSettings(ErrorCopyTests.secondaryLimit))
        #expect(!CheckFailure.offersSettings(Self.broken))
        #expect(!CheckFailure.offersSettings(Self.offline))
        for error in [Self.refused, Self.denied, Self.registry, Self.malformed] {
            let notice = CheckFailureNotice(error, hadCheck: false, token: .stored)
            #expect((PartialRefreshStrip(notice) {}.onOpenSettings != nil) == CheckFailure.offersSettings(error))
            #expect(!PartialRefreshStrip.details(of: error).contains("Add a GitHub token"))
            // The failure banner agrees with the strip.
            #expect((ErrorCopy.message(for: error).remedy == .signIn) == CheckFailure.offersSettings(error))
        }
    }

    @Test func whatToDoFitsWhoAnswered() {
        #expect(
            ErrorCopy.message(for: Self.refused).action
                == "Replace or remove the GitHub token in Settings, or where else it comes from (auth.json, "
                + "COMPOSER_AUTH, GITHUB_TOKEN, GH_TOKEN or git’s credential helper), then try again.")
        #expect(ErrorCopy.message(for: Self.denied).action == ErrorCopy.deniedAction)
        #expect(
            ErrorCopy.message(for: Self.registry).action
                == "Check your credentials for git.acme.example in auth.json, COMPOSER_AUTH or git’s credential "
                + "helper, then try again.")
        #expect(ErrorCopy.message(for: Self.malformed).action == "Correct it, then try again.")
        // The CLI's own hint stands.
        let hinted = CLIError.failed(
            code: .signIn, message: "https://api.github.com/user: HTTP 401; check auth.json",
            hint: "replace it in GITHUB_TOKEN", stderr: "")
        #expect(ErrorCopy.message(for: hinted).action == "Replace it in GITHUB_TOKEN.")
        #expect(ErrorCopy.message(for: hinted).remedy == nil)
    }

    /// GitHub answered, so a refusal after an offline check is online again and the Overview can name it; the network
    /// exit stays on the offline path.
    @Test(.timeLimit(.minutes(1))) func aRefusalIsNotOffline() async {
        let store = await loadedStore()
        await check(store, Self.offline)
        #expect(store.isOffline)
        await check(store, Self.refused)
        #expect(!store.isOffline && store.checkError == Self.refused)
        // Any later failure has a reason of its own, which the offline strip would hide.
        await check(store, Self.offline)
        #expect(store.isOffline)
        await check(store, Self.broken)
        #expect(!store.isOffline)
        await scriptTrio()
        await store.refresh()
        #expect(!store.isOffline && store.checkError == Self.broken)
    }

    /// Both headers draw this: the Overview's, and a selected skill's wherever its check was started.
    @Test(.timeLimit(.minutes(1))) func theNoticeSaysWhetherACheckEverSucceeded() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        func notice() -> CheckFailureNotice? { CheckFailureNotice(store, settings: app.cliSettings) }
        #expect(notice() == nil)
        await check(store, Self.broken)
        #expect(notice()?.text == "Couldn’t check for updates. It broke.")
        await client.json(.outdated, in: scope, Self.current)
        await store.checkUpdates()
        #expect(notice() == nil)
        await check(store, Self.broken)
        #expect(notice()?.text == "Couldn’t check for updates. It broke. Updates are from the last check.")
        await check(store, Self.offline)
        #expect(notice() == nil, "the list says it")
    }

    // MARK: - Settings

    @Test(.timeLimit(.minutes(1))) func openSettingsLandsOnUpdates() {
        let app = app()
        #expect(app.settingsTab == .general)
        var opened: [SettingsView.Tab] = []
        app.showSettings(.updates) { opened.append(app.settingsTab) }
        #expect(opened == [.updates], "the tab is selected before the window opens")
    }

    @Test func theTokenFieldHidesOnlyBesideATokenThatWorks() {
        typealias Status = CLISettingsStore.TokenStatus
        let all: [Status] = [.unknown, .signedIn, .signedOut, .refused(.stored), .denied]
        #expect(all.filter { !$0.showsTokenField } == [.signedIn])
        #expect(
            all.map(SettingsCopy.gitHubState)
                == ["Unknown", "Signed in", "Signed out", "Token refused", "Access denied"])
    }

    @Test func theNoteSaysWhichTokenAndForWhichScope() {
        let order =
            " A token from auth.json, COMPOSER_AUTH, GITHUB_TOKEN or GH_TOKEN is sent before "
            + "the one saved here."
        #expect(
            SettingsCopy.tokenNote(.refused(.stored), scopes: ["api"])
                == "GitHub refused the token it was sent for api. It may have expired or been revoked. Enter a new "
                + "one below, or remove it." + order)
        #expect(
            SettingsCopy.tokenNote(.refused(.again), scopes: ["api", "website"])
                == "GitHub refused the token it was sent for api and website, also after a new one was saved "
                + "here." + order)
        #expect(
            SettingsCopy.tokenNote(.refused(.elsewhere), scopes: ["api"])
                == "GitHub refused the token it was sent for api. It is not one saved here; git’s credential "
                + "helper may hold another." + order)
        #expect(
            SettingsCopy.tokenNote(.denied, scopes: ["api"])
                == "GitHub denied access for api. The token it was sent, if any, may lack access to a repository or "
                + "need SSO authorisation." + order)
        let many = SettingsCopy.tokenNote(.denied, scopes: ["api", "docs", "infra", "web", "website"])
        #expect(many?.hasPrefix("GitHub denied access for api, docs and 3 more. ") == true)
        #expect(SettingsCopy.tokenNote(.signedIn, scopes: []) == nil)
        // The CLI knows where the token came from: nothing is guessed, whatever this session did.
        let hint = "replace it in GITHUB_TOKEN"
        #expect(
            SettingsCopy.tokenNote(.refused(.stored), scopes: ["api"], hint: hint)
                == "GitHub refused the token it was sent for api. Replace it in GITHUB_TOKEN.")
        #expect(
            SettingsCopy.tokenNote(.denied, scopes: ["api"], hint: hint)
                == "GitHub denied access for api. The token it was sent, if any, may lack access to a repository or "
                + "need SSO authorisation. Replace it in GITHUB_TOKEN.")
        let here = "\(Self.setInSettings) replaces it"
        for token in [CLISettingsStore.RefusedToken.stored, .again, .elsewhere] {
            #expect(
                SettingsCopy.tokenNote(.refused(token), scopes: ["api"], hint: here)
                    == "GitHub refused the token it was sent for api. Enter a new one below.")
        }
        #expect(
            SettingsCopy.tokenNote(.denied, scopes: ["api"], hint: here)
                == "GitHub denied access for api. The token it was sent, if any, may lack access to a repository or "
                + "need SSO authorisation. Check it on GitHub, or enter another one below.")
    }

    /// The pane itself: the secure field is there exactly when the status says so.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func thePaneShowsTheFieldBesideARefusedToken(
        isRefused: Bool
    ) {
        _ = NSApplication.shared
        let stores = Boot.fixtures()
        stores.app.cliSettings.preload(
            skillsSh: .on, gitHub: .signedIn, tokenStorage: .keychain,
            refusals: isRefused ? [Boot.apiScope: .refused(host: SignInFailure.gitHubHost)] : [:])
        let host = NSHostingView(
            rootView: UpdatesPane()
                .skillcaskEnvironment(
                    app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client))
        host.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        host.layoutSubtreeIfNeeded()
        func fields(_ view: NSView) -> Int {
            (view is NSSecureTextField ? 1 : 0) + view.subviews.map(fields).reduce(0, +)
        }
        #expect(fields(host) == (isRefused ? 1 : 0))
    }

    /// Signed in, then refused: the field shows without Sign Out. A check of another scope that succeeds may never
    /// have tried the token, so it does not speak for it; a new token does, for every scope, and nothing is checked.
    @Test(.timeLimit(.minutes(1))) func aRefusedTokenIsToldUntilItIsReplaced() async throws {
        let app = app()
        let context = try #require(app.cliContext)
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: context)
        #expect(app.cliSettings.tokenStatus == .signedIn)

        let store = try await loadedStore(of: app, scope)
        await client.json(.outdated, in: scope, Self.current)
        await store.checkUpdates()
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.stored))
        let other = try await loadedStore(of: app, .personal)
        await client.json(.outdated, in: .personal, Self.current)
        await other.checkUpdates()
        #expect(app.cliSettings.tokenStatus == .refused(.stored))

        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token-2", in: context)
        #expect(app.cliSettings.tokenStatus == .signedIn)
        #expect(store.checkError == nil && store.snapshot?.updatesCheckedAt != nil)
        #expect(await client.commands.filter { $0 == .outdated }.count == 3, "no check by itself")
    }

    /// After a relaunch the app does not know a token is stored: the refusal says so. Once it is removed here, a
    /// further refusal is of another token: no Remove Token, and no advice to remove it again.
    @Test(.timeLimit(.minutes(1))) func aRefusalAfterRemoveTokenIsAnotherTokens() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        await check(store, Self.broken)
        #expect(app.cliSettings.tokenStatus == .unknown, "not every failure is the token's")
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.stored) && app.cliSettings.showsRemoveToken)
        try await removeToken(app)
        #expect(app.cliSettings.tokenStatus == .signedOut && store.checkError == nil)
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.elsewhere) && !app.cliSettings.showsRemoveToken)
        #expect(
            CheckFailureNotice(store, settings: app.cliSettings)?.text == StripCopy.checkTokenRefusedElsewhere)
        await client.json(.outdated, in: scope, Self.currentOnGitHub)
        await store.checkUpdates()
        #expect(app.cliSettings.tokenStatus == .signedOut, "the scope's next check succeeded")
    }

    func removeToken(_ app: AppStore) async throws {
        let remove = Invocation.Command.authRemove(
            host: CLISettingsStore.gitHubHost, username: CLISettingsStore.gitHubUsername)
        await client.lines(remove, in: .personal, [])
        await app.cliSettings.signOut(in: try #require(app.cliContext))
    }

    /// Refused, replaced, refused again: the CLI may be sending another token. A check of that scope that succeeds
    /// shows the new one works, so a later refusal is the stored one's again.
    @Test(.timeLimit(.minutes(1))) func aRefusalAfterANewTokenMayBeAnotherTokens() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        await check(store, Self.refused)
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: try #require(app.cliContext))
        let other = try await loadedStore(of: app, .personal)
        await client.json(.outdated, in: .personal, Self.current)
        await other.checkUpdates()
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.again), "another scope's check tells nothing")
        #expect(app.cliSettings.tokenNote?.contains("for update-check-tests, also after") == true)
        await client.json(.outdated, in: scope, Self.currentOnGitHub)
        await store.checkUpdates()
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.stored))
    }

    /// Two projects refused, the token replaced: the first one's accepted check says nothing of the second's history.
    @Test(.timeLimit(.minutes(1))) func oneScopesSuccessKeepsTheHistoryOfTheOthers() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let other = try await loadedStore(of: app, .personal)
        func checkOther(_ error: CLIError) async {
            await client.script(.outdated, in: .personal, .error(error))
            await other.checkUpdates()
        }
        await check(store, Self.refused)
        await checkOther(Self.refused)
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: try #require(app.cliContext))
        await client.json(.outdated, in: scope, Self.currentOnGitHub)
        await store.checkUpdates()
        await checkOther(Self.refused)
        #expect(CheckFailureNotice(other, settings: app.cliSettings)?.text == StripCopy.checkTokenRefusedAgain)
        #expect(app.cliSettings.tokenStatus == .refused(.again))
        // Nor does the second one's history speak for the first.
        await check(store, Self.refused)
        #expect(
            CheckFailureNotice(store, settings: app.cliSettings)?.text.hasPrefix(StripCopy.checkTokenRefused) == true)
    }

    /// Listed is not answered: a document can name a package that could not be checked, and one of the same name from
    /// a registry has a release time.
    @Test(
        .timeLimit(.minutes(1)),
        arguments: [
            #""within":null,"latest":null,"error":{"code":2,"message":"HTTP 401","hint":null}"#,
            #""within":"1.0.0","latest":"1.0.0","latest-released":"2026-10-26T21:44:27Z""#,
        ])
    func aRowGitHubDidNotAnswerLeavesTheRefusal(row: String) async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        await check(store, Self.refused)
        await client.json(
            .outdated, in: scope,
            #"{"packages":[{"package":"acme/skills","locked":"1.0.0",\#(row)}],"behind":[]}"#)
        await store.checkUpdates()
        #expect(app.cliSettings.tokenStatus == .refused(.stored))
    }

    /// An add is refused, a good token saved, and GitHub answers the checks: a refusal much later is the saved
    /// token's, not a repeated one. A registry's package of that name proves nothing.
    @Test(.timeLimit(.minutes(1))) func anAnsweredCheckEndsTheHistoryOfARefusedRun() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let runner = ActionRunner(queue: MutationQueue())
        await client.script(.install(frozen: false), in: scope, .error(Self.refused))
        await scriptTrio()
        await runner.sync(in: store)
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: try #require(app.cliContext))
        await client.json(
            .outdated, in: scope,
            Self.currentOnGitHub.replacing(
                #""latest":"1.0.0""#, with: #""latest":"1.0.0","latest-released":"2026-10-26T21:44:27Z""#))
        await store.checkUpdates()
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.again))
        await client.json(.outdated, in: scope, Self.currentOnGitHub)
        await store.checkUpdates()
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.stored))
    }

    /// The same without a check in between that was refused: only the run's repository ends it.
    @Test(.timeLimit(.minutes(1))) func aRunsRepositoryAloneEndsItsHistory() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let runner = ActionRunner(queue: MutationQueue())
        await client.script(.install(frozen: false), in: scope, .error(Self.refused))
        await scriptTrio()
        await runner.sync(in: store)
        await client.json(.outdated, in: scope, Self.currentOnGitHub)
        await store.checkUpdates()
        #expect(app.cliSettings.tokenStatus == .refused(.stored), "a check does not end a run's refusal")
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: try #require(app.cliContext))
        await client.json(.outdated, in: scope, Self.currentOnGitHub)
        await store.checkUpdates()
        await check(store, Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.stored))
    }

    /// Another CLI binary drops the scope stores, and with them what they were refused before.
    @Test func forgottenChecksAreNotRefusedBefore() async {
        let settings = CLISettingsStore()
        let refusal = ScopeStore.TokenAnswer.failed(
            .refused(host: SignInFailure.gitHubHost), hint: nil, .run)
        settings.note(refusal, in: scope)
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await settings.signIn(token: "example-token", in: .init(client: client, capabilities: capabilities))
        settings.note(refusal, in: scope)
        #expect(settings.tokenStatus == .refused(.again))
        settings.forgetChecks()
        settings.note(refusal, in: scope)
        #expect(settings.tokenStatus == .refused(.stored))
    }

    /// Settings repeats the CLI's hint only while it is true of every scope the note names.
    @Test(.timeLimit(.minutes(1))) func theNoteGivesAHintAllRefusedScopesShare() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let other = try await loadedStore(of: app, .personal)
        await check(store, Self.hinted(401, "replace it in GITHUB_TOKEN"))
        #expect(app.cliSettings.tokenNote?.hasSuffix("for update-check-tests. Replace it in GITHUB_TOKEN.") == true)
        await client.script(.outdated, in: .personal, .error(Self.refused))
        await other.checkUpdates()
        #expect(app.cliSettings.tokenNote?.contains("Replace it in GITHUB_TOKEN") == false)
    }

    /// The package GitHub refused a check for left the project: the next check succeeds without asking GitHub.
    @Test(.timeLimit(.minutes(1))) func aCheckThatNoLongerAsksGitHubLeavesTheRefusal() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        await check(store, Self.refused)
        await client.json(.outdated, in: scope, Self.current)
        await store.checkUpdates()
        #expect(store.checkError == nil && app.cliSettings.tokenStatus == .refused(.stored))
        await client.json(.outdated, in: scope, Self.currentOnGitHub)
        await store.checkUpdates()
        #expect(app.cliSettings.tokenStatus == .unknown, "GitHub was asked for the same repository")
    }

    /// Only a check that succeeded ends a refusal: offline, a timeout or a limit says nothing about the token.
    @Test(.timeLimit(.minutes(1))) func anotherFailureLeavesTheRefusal() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        await check(store, Self.refused)
        let others = [
            Self.offline, .timedOut(after: .seconds(120)), ErrorCopyTests.secondaryLimit, Self.registry, Self.broken,
        ]
        for error in others {
            await check(store, error)
            #expect(app.cliSettings.tokenStatus == .refused(.stored), "\(error)")
        }
        await check(store, Self.denied)
        #expect(app.cliSettings.tokenStatus == .denied, "GitHub's newer answer")
    }

    /// A banner's Open Settings lands on a pane that says the same, and an answer about a replaced token does not.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aRunsRefusalReachesSettings(tokenReplaced: Bool) async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let runner = ActionRunner(queue: MutationQueue())
        let gate = Gate()
        await client.script(.install(frozen: false), in: scope, .error(Self.refused), gate: gate)
        await scriptTrio()
        let sync = Task { await runner.sync(in: store) }
        await gate.arrived()
        if tokenReplaced {
            await client.lines(SettingsTests.authSet, in: .personal, [])
            await app.cliSettings.signIn(token: "example-token", in: try #require(app.cliContext))
        }
        await gate.open()
        await sync.value
        #expect(app.cliSettings.tokenStatus == (tokenReplaced ? .signedIn : .refused(.stored)))
        #expect(store.checkError == nil, "no check failed")
    }

    /// `outdated` of a Composer registry succeeds without the GitHub token its downloads need, and the runner checks
    /// again after a run when a check succeeded before: that success does not speak for the run.
    @Test(.timeLimit(.minutes(1))) func theCheckAfterARefusedRunLeavesItsRefusal() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        await client.json(.outdated, in: scope, Self.current)
        await store.checkUpdates()
        let runner = ActionRunner(queue: MutationQueue())
        func sync(_ error: CLIError?) async {
            if let error {
                await client.script(.install(frozen: false), in: scope, .error(error))
            } else {
                await client.lines(.install(frozen: false), in: scope, [])
            }
            await scriptTrio()
            await client.json(.outdated, in: scope, Self.current)
            await runner.sync(in: store)
        }
        await sync(Self.refused)
        #expect(await client.commands.filter { $0 == .outdated }.count == 2)
        #expect(store.checkError == nil)
        #expect(app.cliSettings.tokenStatus == .refused(.stored) && app.cliSettings.tokenStatus.showsTokenField)
        await sync(Self.offline)
        #expect(app.cliSettings.tokenStatus == .refused(.stored), "another failure")
        // A run that downloads nothing tells nothing either.
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
        await scriptTrio()
        await client.json(.outdated, in: scope, Self.current)
        await runner.check(in: store)
        #expect(app.cliSettings.tokenStatus == .refused(.stored), "Check")
    }

    /// A run that succeeds does not tell whether it sent the token: a Sync that matches the lock contacts no host,
    /// and a package from Packagist needs none. Only a new token, or its removal, ends the refusal of an add.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func noRunsSuccessEndsARefusal(tokenRemoved: Bool) async throws {
        let app = app()
        let context = try #require(app.cliContext)
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: context)
        let store = try await loadedStore(of: app, scope)
        let runner = ActionRunner(queue: MutationQueue())
        func add(_ spec: String, _ error: CLIError?) async {
            let command = Invocation.Command.add(spec: spec, repository: nil, adopt: false, rename: [:], skills: [])
            if let error {
                await client.script(command, in: scope, .error(error))
            } else {
                await client.lines(command, in: scope, [])
            }
            await scriptTrio()
            await runner.run(command, title: "Adding", outcome: { _ in "Added" }, in: store)
        }
        await add("github:acme/skills", Self.refused)
        #expect(app.cliSettings.tokenStatus == .refused(.stored))
        await client.lines(.install(frozen: false), in: scope, [])
        await scriptTrio()
        await runner.sync(in: store)
        #expect(app.cliSettings.tokenStatus == .refused(.stored), "a sync with nothing to download")
        await add("acme/pdf", nil)
        #expect(app.cliSettings.tokenStatus == .refused(.stored), "a package from Packagist")
        #expect(app.cliSettings.tokenStatus.showsTokenField)

        if tokenRemoved {
            try await removeToken(app)
        } else {
            await client.lines(SettingsTests.authSet, in: .personal, [])
            await app.cliSettings.signIn(token: "example-token-2", in: context)
        }
        #expect(app.cliSettings.tokenStatus == (tokenRemoved ? .signedOut : .signedIn))
    }

    /// A run that waited for its turn is sent the token stored when it starts, not when it was asked for.
    @Test(.timeLimit(.minutes(1))) func aQueuedRunSpeaksForTheTokenItStartsWith() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let queue = MutationQueue()
        let gate = Gate()
        let first = Task { try await queue.enqueue(in: scope) { await gate.wait() } }
        await gate.arrived()
        await client.script(.install(frozen: false), in: scope, .error(Self.refused))
        await scriptTrio()
        let runner = ActionRunner(queue: queue)
        let sync = Task { await runner.sync(in: store) }
        while await queue.pending(in: scope) < 2, !Task.isCancelled {
            await Task.yield()
        }
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: try #require(app.cliContext))
        await gate.open()
        try await first.value
        await sync.value
        #expect(app.cliSettings.tokenStatus == .refused(.stored), "the new token was sent")
    }

    /// A project that left the sidebar no longer makes another's first refusal a repeated one, and two projects of
    /// one name are named once.
    @Test func aForgottenScopeIsNotRefusedBefore() async throws {
        let settings = CLISettingsStore()
        let context = CLISettingsStore.Context(client: client, capabilities: capabilities)
        let refusal = ScopeStore.TokenAnswer.failed(
            .refused(host: SignInFailure.gitHubHost), hint: nil, .check)
        let twin = Scope.project(URL(fileURLWithPath: "/tmp/other/update-check-tests"))
        settings.note(refusal, in: scope)
        settings.note(refusal, in: twin)
        #expect(settings.tokenNote?.contains("for update-check-tests. ") == true)
        settings.note(.forgotten, in: twin)
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await settings.signIn(token: "example-token", in: context)
        settings.note(refusal, in: twin)
        #expect(settings.tokenStatus == .refused(.stored))
        settings.note(refusal, in: scope)
        #expect(settings.tokenStatus == .refused(.again))
        settings.note(.forgotten, in: scope)
        #expect(settings.tokenStatus == .refused(.stored))
    }

    /// The project lost its skills.toml: nothing said about it stays, in Settings neither.
    @Test(.timeLimit(.minutes(1))) func aProjectThatIsGoneTakesItsRefusalAlong() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        await check(store, Self.refused)
        await client.script(.status, in: scope, .error(GuardedClient.notSetUp))
        await client.json(.audit, in: scope, ScopeStoreTests.emptyAudit)
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
        await store.refresh()
        #expect(store.presentation == .noManifest && store.checkError == nil)
        #expect(app.cliSettings.tokenStatus == .unknown)
    }

    /// The answer about the old token lands after the new one was saved.
    @Test(.timeLimit(.minutes(1))) func aCheckStartedWithTheOldTokenSaysNothingOfTheNewOne() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let gate = Gate()
        await client.script(.outdated, in: scope, .error(Self.refused), gate: gate)
        let started = Task { await store.checkUpdates() }
        await gate.arrived()
        await client.lines(SettingsTests.authSet, in: .personal, [])
        await app.cliSettings.signIn(token: "example-token", in: try #require(app.cliContext))
        await gate.open()
        await started.value
        #expect(app.cliSettings.tokenStatus == .signedIn && store.checkError == nil && !store.isCheckingUpdates)
    }

    // MARK: - Update All

    static func snapshot(_ packages: String?) throws -> ScopeSnapshot {
        let status = ScopeStoreTests.status([("pdf", "1.0.0"), ("docx", "1.0.0"), ("notes", "1.0.0")])
        let decoder = JSONDecoder()
        return ScopeSnapshot(
            status: try decoder.decode(StatusDocument.self, from: Data(status.utf8)), audit: nil, doctor: nil,
            outdated: try packages.map {
                try decoder.decode(OutdatedDocument.self, from: Data(#"{"packages":[\#($0)],"behind":[]}"#.utf8))
            },
            checkedAt: start.addingTimeInterval(3600), updatesCheckedAt: start)
    }

    static func row(_ name: String, within: String, latest: String, note: String? = nil) -> String {
        let noted = note.map { #","note":"\#($0)""# } ?? ""
        return
            #"{"package":"acme/\#(name)","locked":"1.0.0","within":"\#(within)","latest":"\#(latest)"\#(noted)}"#
    }

    static func help(
        _ snapshot: ScopeSnapshot?, isBusy: Bool = false, isChecking: Bool = false, checkError: CLIError? = nil
    ) -> String {
        ShellCopy.updateAllHelp(
            ToolbarRules.updateAllState(
                snapshot, isBusy: isBusy, isChecking: isChecking, checkError: checkError), timeZone: .gmt)
    }

    @Test func updateAllExplainsEachState() throws {
        let available = "Update every package with a newer version inside its range"
        #expect(Self.help(nil) == available)
        let unchecked = try Self.snapshot(nil)
        let notChecked = "Updates not checked yet. Scope › Check Skills for Updates looks for newer versions."
        #expect(Self.help(unchecked) == notChecked)
        #expect(Self.help(unchecked, isChecking: true) == "Checking for updates…")
        #expect(
            Self.help(unchecked, checkError: Self.offline)
                == "Couldn’t check for updates: the network or a source can’t be reached.")
        #expect(Self.help(unchecked, checkError: Self.refused) == StripCopy.checkTokenRefused)

        let upToDate = try Self.snapshot(Self.row("pdf", within: "1.0.0", latest: "1.0.0"))
        #expect(Self.help(upToDate) == "No newer versions as of 8 Dec, 15:23.")
        #expect(Self.help(upToDate, checkError: Self.refused) == StripCopy.checkTokenRefused)

        let outside = Self.row("pdf", within: "1.0.0", latest: "2.0.0")
        let cooldown = Self.row(
            "notes", within: "1.1.0", latest: "1.1.0", note: "1.1.0 eligible 2026-12-10T09:14:00Z")
        #expect(
            try Self.help(Self.snapshot(outside))
                == "Nothing to update as of 8 Dec, 15:23: 1 package has a newer version outside its range.")
        #expect(
            try Self.help(Self.snapshot(cooldown))
                == "Nothing to update as of 8 Dec, 15:23: 1 package has a newer version inside the minimum release age."
        )
        let several = [outside, Self.row("docx", within: "1.0.0", latest: "3.0.0"), cooldown].joined(separator: ",")
        #expect(
            try Self.help(Self.snapshot(several))
                == "Nothing to update as of 8 Dec, 15:23: 2 packages have newer versions outside their ranges, "
                + "1 package has a newer version inside the minimum release age.")

        // The button is enabled: its help is what it does, whatever a check in flight or the last one says.
        let update = try Self.snapshot(Self.row("pdf", within: "1.1.0", latest: "1.1.0"))
        #expect(Self.help(update) == available)
        #expect(Self.help(update, isChecking: true, checkError: Self.offline) == available)
        #expect(Self.help(update, isBusy: true) == "A command is running.")
    }

    /// The button's own tooltip, over the fixtures.
    @Test func theToolbarSaysWhyUpdateAllIsDisabled() {
        let stores = Boot.fixtures()
        func help(_ scope: Scope) -> String {
            ScopeToolbar(app: stores.app, runner: stores.runner, store: stores.app.store(for: scope)).updateAllHelp
        }
        #expect(help(Boot.apiScope) == ShellCopy.updateAllHelp)
        #expect(help(Boot.infraScope) == ShellCopy.updateAllHelp, "nothing read")
        let store = stores.app.store(for: Boot.apiScope)
        store?.preload(snapshot: DesignFixtures.apiOffline)
        #expect(help(Boot.apiScope) == ShellCopy.updateAllHelp(.notChecked))
        store?.preload(checkError: Self.refused)
        #expect(help(Boot.apiScope) == StripCopy.checkTokenRefused)
        stores.app.cliSettings.preload(skillsSh: .on, gitHub: .signedOut)
        #expect(help(Boot.apiScope) == StripCopy.checkTokenRefusedElsewhere)
        stores.runner.preloadRunning(title: "Sync", in: Boot.apiScope)
        #expect(help(Boot.apiScope) == "A command is running.")
    }

    @Test func updateAndUpdateAllAreDisabledWhileACommandRuns() {
        #expect(ToolbarRules.canUpdateAll(DesignFixtures.api, isBusy: false))
        #expect(!ToolbarRules.canUpdateAll(DesignFixtures.api, isBusy: true))
        #expect(ToolbarRules.canUpdate(DesignFixtures.pdf, isBusy: false))
        #expect(!ToolbarRules.canUpdate(DesignFixtures.pdf, isBusy: true))
        #expect(!ToolbarRules.canUpdate(DesignFixtures.commitMessage, isBusy: false), "no update")
        #expect(!ToolbarRules.canUpdate(nil, isBusy: false))
    }

    // MARK: - Starting a check

    /// The rule Scope › Check Skills for Updates and every Check Now share; the selection has no part in it.
    @Test(.timeLimit(.minutes(1))) func aCheckMayStartOnceTheScopeIsReadAndNoneIsInFlight() async {
        #expect(ShellCopy.checkSkillsForUpdates == "Check Skills for Updates")
        let empty = ScopeStore(scope: scope, client: client, capabilities: capabilities)
        #expect(!empty.canCheckUpdates)
        let store = await loadedStore()
        #expect(store.canCheckUpdates)
        store.selection = "pdf"
        #expect(store.canCheckUpdates)
        let gate = Gate()
        await client.json(.outdated, in: scope, Self.current, gate: gate)
        let started = Task { await store.checkUpdates() }
        await gate.arrived()
        #expect(!store.canCheckUpdates)
        await gate.open()
        await started.value
        #expect(store.canCheckUpdates)
    }

    /// Check Now where a check may tell: not beside a dependency once one succeeded, since `outdated` lists only
    /// what skills.toml names.
    @Test func checkNowShowsWhereACheckMayTell() throws {
        let entry = DesignFixtures.commitMessageOffline
        #expect(DetailActions.offersCheck(entry, snapshot: DesignFixtures.apiOffline))
        let dependency = SkillEntry(
            id: "safe", name: "safe", kind: .dependency("acme/safe", via: ["acme/pdf"]), source: nil, version: "1.0.0",
            state: .ok, health: .installed, update: nil, findings: [], path: nil, description: nil)
        #expect(DetailActions.offersCheck(dependency, snapshot: DesignFixtures.apiOffline))
        #expect(!DetailActions.offersCheck(dependency, snapshot: DesignFixtures.api))

        for (offers, link) in [(true, VersionsContent.Link.checkNow), (false, nil)] {
            let content = VersionsContent(
                model: VersionsModel(entry: entry, policy: [], allowedRange: nil), versions: nil, agents: [],
                checkedAt: nil, now: Self.start, offersCheck: offers)
            let callout = try #require(content.callout)
            #expect(callout.title == "Updates not checked." && callout.link == link)
        }
    }

    /// A check started with a skill selected shows there: in flight and failed, in the header and in Versions.
    @Test(.timeLimit(.minutes(1))) func aSelectedSkillShowsTheCheckAndItsFailure() async throws {
        let app = app()
        let store = try await loadedStore(of: app, scope)
        let entry = try #require(store.snapshot?.entry(id: "pdf"))
        let runner = ActionRunner(queue: MutationQueue())
        func header() -> DetailHeader {
            SkillDetailView.header(
                for: entry, store: store, runner: runner, tab: .constant(.versions), app: app, request: { _ in })
        }
        func callout() -> VersionsContent.Callout? {
            VersionsTab(
                entry: entry, store: store, manifest: scope.root, onReview: {}, onEmptyClick: {}
            )
            .content.callout
        }
        #expect(!header().isCheckingUpdates && header().checkFailure == nil && callout()?.link == .checkNow)
        let gate = Gate()
        await client.script(.outdated, in: scope, .error(Self.refused), gate: gate)
        let started = Task { await store.checkUpdates() }
        await gate.arrived()
        #expect(header().isCheckingUpdates)
        #expect(callout()?.title == "Checking for updates…" && callout()?.link == nil)
        await gate.open()
        await started.value
        #expect(!header().isCheckingUpdates && callout()?.link == .checkNow)
        #expect(header().checkFailure?.text == StripCopy.checkTokenRefused)
        #expect(header().checkFailure?.offersSettings == true)
        header().onOpenSettings()
        #expect(app.settingsTab == .updates)
    }

    /// Both tabs read the check's time, not the files'.
    @Test func theTabsSayWhenUpdatesWereChecked() throws {
        let stores = Boot.fixtures()
        let store = try #require(stores.app.store(for: Boot.apiScope))
        let day: TimeInterval = 24 * 60 * 60
        let snapshot = ScopeSnapshot(
            status: DesignFixtures.decode(StatusDocument.self, "status.api"), audit: nil, doctor: nil,
            outdated: DesignFixtures.decode(OutdatedDocument.self, "outdated.api"), checkedAt: Date(),
            updatesCheckedAt: Date(timeIntervalSinceNow: -3 * day))
        store.preload(snapshot: snapshot)
        let entry = try #require(snapshot.entry(id: "commit-message"))
        let tab = VersionsTab(
            entry: entry, store: store, manifest: Boot.apiScope.root, onReview: {}, onEmptyClick: {})
        let checked = try #require(snapshot.updatesCheckedAt)
        #expect(tab.content.callout?.text == VersionsCopy.checked(checked, now: Date()))
        #expect(tab.content.callout?.text != VersionsCopy.checked(snapshot.checkedAt, now: Date()))
        let overview = SkillDetailView.overviewTab(
            for: entry, store: store, runner: stores.runner, tab: .constant(.overview), request: { _ in })
        #expect(overview.checkedAt == checked)
    }

    /// The Details of a long stderr scroll: in the narrowest column of the smallest window the name and the tabs stay
    /// on screen and the tab keeps room.
    @Test(.timeLimit(.minutes(1)), arguments: [2, 20, 200])
    func longDetailsLeaveTheTabItsRoom(lines: Int) throws {
        _ = NSApplication.shared
        let stderr = (1...lines).map { "warning: skipping acme/commit 1.0.\($0): no zip dist" }.joined(separator: "\n")
        let error = CLIError.failed(
            code: .signIn, message: "https://api.github.com/repos/acme/skills/tags: HTTP 401; check auth.json",
            hint: nil, stderr: stderr)
        var header = DetailHeader(
            entry: DesignFixtures.commitMessageOffline, selectedTab: .constant(.overview),
            snapshot: DesignFixtures.apiOffline, onCheckUpdates: {},
            checkFailure: CheckFailureNotice(error, hadCheck: false, token: .stored))
        header.showsFailureDetails = true
        final class Frames {
            var header = CGRect.zero
            var tab = CGRect.zero

            func reader(_ frame: ReferenceWritableKeyPath<Frames, CGRect>) -> some View {
                GeometryReader { proxy in self.probe(frame, proxy.frame(in: .global)) }
            }

            private func probe(_ frame: ReferenceWritableKeyPath<Frames, CGRect>, _ value: CGRect) -> Color {
                self[keyPath: frame] = value
                return Color.clear
            }
        }
        let frames = Frames()
        let height: CGFloat = 548
        let pane = VStack(spacing: 0) {
            header.background(frames.reader(\.header))
            frames.reader(\.tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: Size.detailMinWidth, height: height)
        let host = NSHostingView(rootView: pane)
        host.frame = CGRect(x: 0, y: 0, width: Size.detailMinWidth, height: height)
        host.layoutSubtreeIfNeeded()
        let folded = CheckFailureNotice(error, hadCheck: false, token: .stored)
        let closed = NarrowDetailLayoutTests.size(PartialRefreshStrip(folded) {}, width: Size.detailMinWidth).height
        let opened =
            NarrowDetailLayoutTests.size(
                PartialRefreshStrip(folded, showsDetails: true) {}, width: Size.detailMinWidth
            )
            .height
        #expect(opened > closed + 20, "the Details show")
        #expect(frames.header.minY >= 0, "the header starts at \(frames.header.minY)")
        #expect(frames.tab.height >= 100, "the tab has \(frames.tab.height) pt")
        #expect(frames.tab.maxY <= height)
        let strip = PartialRefreshStrip("Couldn’t refresh.", error: error, showsDetails: true)
        let tall = NarrowDetailLayoutTests.size(strip, width: Size.detailMinWidth).height
        #expect(tall <= PartialRefreshStrip.maxDetailsHeight + 60, "the strip is \(tall) pt tall")
    }

    /// Short Details take their own height, also where there is more to take.
    @Test(.timeLimit(.minutes(1))) func shortDetailsTakeNoMoreThanTheirLines() {
        let strip = PartialRefreshStrip("Couldn’t refresh.", error: Self.broken, showsDetails: true)
        _ = NSApplication.shared
        let height = NSHostingController(rootView: strip)
            .sizeThatFits(in: CGSize(width: 600, height: 548)).height
        #expect(height <= 60, "one line of Details makes the strip \(height) pt tall")
    }

    /// "Updates unknown", Check Now and Remove… need no more width than the narrowest detail column.
    @Test(.timeLimit(.minutes(1))) func theHeaderWithCheckNowFitsTheMinimumColumn() {
        let header = DetailHeader(
            entry: DesignFixtures.commitMessageOffline, selectedTab: .constant(.overview),
            snapshot: DesignFixtures.apiOffline, onCheckUpdates: {})
        _ = NSApplication.shared
        let minimum = NSHostingController(rootView: header).sizeThatFits(in: .zero)
        #expect(minimum.width <= Size.detailMinWidth, "the header needs \(minimum.width) pt")
        let failed = DetailHeader(
            entry: DesignFixtures.commitMessageOffline, selectedTab: .constant(.overview),
            snapshot: DesignFixtures.apiOffline, isCheckingUpdates: true,
            checkFailure: CheckFailureNotice(Self.refused, hadCheck: false, token: .again))
        let width = NSHostingController(rootView: failed).sizeThatFits(in: .zero).width
        #expect(width <= Size.detailMinWidth, "with a check in flight and a failed one the header needs \(width) pt")
    }
}
