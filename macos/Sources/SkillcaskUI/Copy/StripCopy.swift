import Foundation
import SkillcaskCore

/// The words of the one-line message strips (`MessageStrip`): the offline line in the list header (List-States),
/// the not-managed banner on first launch (Components, Overview-States), the invisible-character warning above a
/// file (Contents), and the abandoned and offline lines of the Overview tab (Detail-States). Views never spell
/// these themselves.
public enum StripCopy {
    // MARK: - S2 list header (List-States "Updates unavailable (offline)")

    /// The info strip under the list header while offline.
    public static let offlineHeader = "Offline: updates can’t be checked. Lock status is current."

    // MARK: - Components "Progress block, toast, banners"

    /// The bold lead of the Components board's info strip.
    public static let offlineTitle = "Offline."
    /// The sentence after `offlineTitle` on the Components board.
    public static let offlineBody = "Updates and details need a network connection; what the lock knows is shown."

    // MARK: - S1 Overview header: a refresh that read status but not audit or doctor

    /// The warning under the Overview's counts when `audit` or `doctor` failed while `status` answered
    /// (`ScopeStore.partialFailure`). Invented (no board draws it). One sentence per failed read: `Security findings
    /// are from an earlier check: audit failed.` while the previous document stands in, `Security findings are
    /// missing: audit failed.` when there was none; `Health …` for `doctor`.
    public static func partialRefresh(_ failure: ScopeStore.PartialFailure) -> String {
        failure.failed
            .map { read in
                let what = read == .audit ? "Security findings" : "Health"
                let command = read == .audit ? "audit" : "doctor"
                return failure.kept.contains(read)
                    ? "\(what) \(read == .audit ? "are" : "is") from an earlier check: \(command) failed."
                    : "\(what) \(read == .audit ? "are" : "is") missing: \(command) failed."
            }
            .joined(separator: " ")
    }

    /// The same strip when the whole refresh failed and the last snapshot stays (`ScopeStore.refreshError`).
    /// Invented.
    public static let refreshFailed = "Couldn’t refresh: this is what the last refresh read."
    /// The lead of every failed check but the rate limit's. Invented.
    static let couldNotCheck = "Couldn’t check for updates"
    /// The same strip when GitHub refused the token (HTTP 401) and it may be the stored one; its link is Open
    /// Settings. Invented.
    public static let checkTokenRefused =
        couldNotCheck + ": GitHub refused the stored token. Replace or remove it in Settings."
    /// The same after a token refused before was replaced in Settings this session: the CLI may be sending another
    /// one. Invented.
    public static let checkTokenRefusedAgain =
        couldNotCheck + ": GitHub refused the token again. It may come from \(otherTokenSources), which is sent before "
        + "the one saved in Settings."
    /// The same after Settings removed its token this session: the refused one is another. git's credential helper
    /// can still answer, with a login under another username or a token stored from a terminal. Invented.
    public static let checkTokenRefusedElsewhere =
        couldNotCheck + ": GitHub refused a token that is not saved in Settings. It may come from "
        + "auth.json, COMPOSER_AUTH, GITHUB_TOKEN, GH_TOKEN or git’s credential helper."
    /// The same when the CLI gave a hint, which follows: it knows which token it sent. Invented.
    static let checkTokenRefusedHinted = couldNotCheck + ": GitHub refused the token it was sent."
    /// The same strip for GitHub's HTTP 403, which a valid token gets too, and a request without one. Invented.
    public static let checkAccessDenied =
        couldNotCheck + ": GitHub denied access. " + deniedCause
    /// `ErrorCopy.saveTokenAction` after a 403, which a new token need not lift. Invented.
    static let checkOrSaveToken = "Check it on GitHub, or save another one in Settings."
    /// Why GitHub answers 403. Invented.
    static let deniedCause =
        "The token it was sent, if any, may lack access to a repository or need SSO authorisation."
    /// Where the CLI looks for a token before git's credential helper, which Settings writes to (`src/http.rs`
    /// `Auth::load`). Invented.
    static let otherTokenSources = "auth.json, COMPOSER_AUTH, GITHUB_TOKEN or GH_TOKEN"

    /// The refusal's sentence for the token it may be about.
    static func tokenRefused(_ token: CLISettingsStore.RefusedToken) -> String {
        switch token {
        case .stored: checkTokenRefused
        case .again: checkTokenRefusedAgain
        case .elsewhere: checkTokenRefusedElsewhere
        }
    }

    /// The same strip when `outdated` met GitHub's rate limit (D75): not offline, so the list has no strip. Invented.
    public static let checkRateLimited = "GitHub’s rate limit was reached: updates are from the last check."
    /// `checkRateLimited` before any check succeeded. Invented.
    public static let checkRateLimitedFirst = "GitHub’s rate limit was reached: updates could not be checked."
    /// Closes the sentence of a failed check when an earlier one succeeded: the updates shown are that one's.
    static let fromLastCheck = "Updates are from the last check."

    /// The failed-check strip's sentence for `error`: what happened, and that the updates shown are older only when
    /// a check ever succeeded (`hadCheck`). For GitHub's 401 and 403 the CLI's hint is the instruction; without one
    /// `token` is what this session knows of a refused token (`CLISettingsStore.refusedToken(in:)`).
    public static func checkFailure(
        _ error: CLIError, hadCheck: Bool, token: CLISettingsStore.RefusedToken = .stored
    ) -> String {
        let hint = ErrorCopy.action(forHint: error.hint)
        let cause: String
        switch CheckFailure(error) {
        case .tokenRefused: cause = hint.map { checkTokenRefusedHinted + " " + $0 } ?? tokenRefused(token)
        case .accessDenied:
            let action = hint == ErrorCopy.saveTokenAction ? checkOrSaveToken : hint
            cause = action.map { checkAccessDenied + " " + $0 } ?? checkAccessDenied
        case .rateLimited: return hadCheck ? checkRateLimited : checkRateLimitedFirst
        case .hostRefused(let host): cause = couldNotCheck + ": \(host) needs you to sign in."
        case .hostDenied(let host): cause = couldNotCheck + ": \(host) denied access."
        case .offline: cause = couldNotCheck + ": the network or a source can’t be reached."
        case .other(let sentence): cause = couldNotCheck + ". " + sentence
        }
        return hadCheck ? cause + " " + fromLastCheck : cause
    }

    /// The partial-refresh strip's link once its details show. Invented (its other state is `OutcomeCopy.details`).
    public static let hideDetails = "Hide details"

    // MARK: - S1 not managed (Components, Overview-States)

    /// `12 skills on this Mac are not managed yet.`: the bold lead of the amber banner. The boards only draw a
    /// plural count; one skill reads `1 skill on this Mac is not managed yet.`
    public static func notManagedTitle(count: Int) -> String {
        count == 1
            ? "1 skill on this Mac is not managed yet."
            : "\(count) skills on this Mac are not managed yet."
    }

    /// The sentence after `notManagedTitle(count:)`; `them` becomes `it` for one skill.
    public static func notManagedBody(count: Int) -> String {
        count == 1
            ? "Adopt it to get updates and security checks."
            : "Adopt them to get updates and security checks."
    }

    /// The banner's button: applies the Not managed chip and selects its first row (Flow-F1 step 3), where each
    /// row offers Adopt….
    public static let review = "Review"

    // MARK: - S4 Contents

    /// The escaped right-to-left override the warning names, drawn in mono.
    public static let escapedOverride = "‹U+202E›"
    /// The warning strip above a file with invisible-character findings (Contents).
    public static let invisibleCharacters =
        "This file contains invisible or direction-changing characters; they are shown escaped as "
        + escapedOverride + ". An agent reads them; you would not."
    /// The strip's trailing link to the Security tab (Contents).
    public static let seeSecurity = "See Security"

    // MARK: - S3 Overview tab (Detail-States)

    /// `This package is abandoned. Use acme/lint2 instead.`; without a replacement only the first sentence.
    public static func abandoned(replacement: String?) -> String {
        guard let replacement, !replacement.isEmpty else { return "This package is abandoned." }
        return "This package is abandoned. Use \(replacement) instead."
    }

    /// The abandoned strip's sentence for `info.abandoned`; nil when the package is maintained.
    public static func abandoned(_ abandoned: InfoDocument.Abandoned?) -> String? {
        switch abandoned {
        case nil: nil
        case .withoutReplacement: Self.abandoned(replacement: nil)
        case .replacedBy(let name): Self.abandoned(replacement: name)
        }
    }

    /// `Add acme/lint2…`: the abandoned strip's button; no button without a replacement.
    public static func addReplacement(_ replacement: String) -> String {
        "Add \(replacement)…"
    }

    /// The Overview tab's info strip when `info` met GitHub's rate limit (D75) instead of the network; its button
    /// is `OutcomeCopy.retry`. Invented: `… will load when you try again after 16:23.`, and when a token would lift
    /// the limit `… after 16:23, or add a GitHub token in Settings for a far higher limit.`
    public static func detailsRateLimited(_ limit: GitHubRateLimit, timeZone: TimeZone = .current) -> String {
        let wait = ErrorCopy.rateLimitWait(limit, timeZone: timeZone) ?? "later"
        let token = limit.tokenLiftsIt ? ", or add a GitHub token in Settings for a far higher limit" : ""
        return "GitHub’s rate limit was reached. Description, license, versions and dependencies will load when you "
            + "try again \(wait)\(token)."
    }

    /// The Overview tab's info strip while offline; its button is `OutcomeCopy.retry`.
    public static let detailsOffline =
        "Details need a network connection. Description, license, versions and dependencies will load when you "
        + "are back online."
}
