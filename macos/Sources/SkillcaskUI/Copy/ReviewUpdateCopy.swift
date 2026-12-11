import Foundation
import SkillcaskDomain

/// The words of the Review Update sheet (S7: ReviewUpdate and ReviewUpdate-States boards).
///
/// Board strings are verbatim. Invented strings (no board draws them), every one declared here:
/// - `fetching(_:)` without a version: "Fetching changes for pdf…", and "Fetching changes…" for Update All (the
///   board's "Fetching changes for 1.4.0…" is used whenever the row offered a version)
/// - `upToDateBody` with a waiting version: for Update All the board's `notIncluded` sentence, for one package
///   `waitsInRange` ("4.3.0 is inside your range but waits for the minimum release age until 30 Oct 2026."),
///   replaces "Nothing newer exists …" (false then: `outdated` names a newer version in range that waits)
/// - `nothingToLockNow` "The command-line tool has nothing newer to lock now; 1.4.0 may still be inside the minimum
///   release age." when a row offered a version `diff` does not reach (GitHub/git sources: no cooldown note)
/// - `changesTitle` "Changes in jira-communication 4.3.0", the waiting read's title, with Done alone in the footer
/// - `waitingFootnote` "Update can lock 4.3.0 from 30 Oct 2026, once it is past the minimum release age." while
///   the sheet reads a waiting version with `diff --to` (the Versions cooldown's "Read the changes…")
///
/// Deviation from the boards: a failed update shows Details in the sheet's
/// banner, and Details discloses the run's command and transcript IN the sheet (selectable, with Copy), because
/// Activity cannot open over a modal sheet; the board's list banner sends Details to Activity. The run also stays
/// in Activity after the sheet closes. An integrity failure never offers Retry here either.
/// - `updatingAll` "Updating 2 packages…", `updatedAll` "Updated pdf and review-pr"
/// - `upToDateAllTitle` "Everything is up to date", `upToDateAllBody`
/// - `upToDateBody` without a known range ("… Nothing newer exists inside your range.") and without a known
///   version ("pdf matches skills.lock. …")
/// - `fetchFailedAll` "Couldn’t fetch the changes", `fetchFailed` without a version ("… for pdf")
/// - `flagged(_:)` "1 flagged line"; the plurals "2 risky patterns", "2 invisible characters"
///
/// Flags (Q11 interim): a pending update shows none, because `audit` describes only the installed version. The
/// flag words (`flagsCallout`, `nextFlagged`, `flagged`) are the planned capability's, used only once the CLI gives
/// findings of the new version; today only the `flags-planned` preview state draws them.
/// - `elsewhere(_:)` "Update locks 1.3.0, the newest version your range allows; 1.4.0 needs a range change."
/// - `footer` without agents, `footerAll` for three or more packages and its second clause (see `footerAll`)
/// - `findPrevious`, `findNext`, `matches(_:of:)` "2 of 5", `noMatches` "No matches"
/// - `wrapHelp`
/// - `couldNotUpdate(_:)` "Couldn’t update pdf." / "Couldn’t update the packages."
/// - `overwriteQuestion` "Update and replace edited files?", `overwriteLead`, `overwriteNote`: the question Update
///   asks when a skill changed on disk would be put back (no board draws it)
public enum ReviewUpdateCopy {
    // MARK: - Header

    /// `Update pdf`, or `Update pdf 1.2.0 → 1.4.0` once the versions are known (ReviewUpdate board).
    public static func title(package: String, from: String? = nil, to: String? = nil) -> String {
        guard let from, let to else { return "Update \(package)" }
        return "Update \(package) \(from) → \(to)"
    }

    /// `Changes in jira-communication 4.3.0`: the title while reading a version that waits (`diff --to`), which is a
    /// review, not an update. Invented.
    public static func changesTitle(_ name: String, version: String) -> String {
        "Changes in \(name) \(version)"
    }

    /// `1.2.0 → 1.4.0`, the mono part of the title; `1.4.0` for a package new to the lock.
    public static func versions(from: String?, to: String) -> String {
        guard let from else { return to }
        return "\(from) → \(to)"
    }

    /// Update All before the packages are known; `Update 2 packages` once they are (ReviewUpdate-States).
    public static let updateAllTitle = ShellCopy.updateAll

    /// `Update 2 packages` (ReviewUpdate-States).
    public static func updateAllTitle(count: Int) -> String {
        count == 1 ? "Update 1 package" : "Update \(count) packages"
    }

    /// `anthropics/skills · GitHub · 4 files · +31 −9` (ReviewUpdate board); the source is left out when unknown.
    public static func subtitle(
        package: String, source: String?, files: Int, additions: Int, deletions: Int
    )
        -> String
    {
        ([package, source, self.files(files)] + counts(additions: additions, deletions: deletions))
            .compactMap { $0 }.joined(separator: RowCopy.separator)
    }

    /// `api · pdf, review-pr · 7 files` (ReviewUpdate-States).
    public static func updateAllSubtitle(scope: String, names: [String], files: Int) -> String {
        [scope, names.joined(separator: ", "), self.files(files)].joined(separator: RowCopy.separator)
    }

    /// `4 files`, `1 file`.
    public static func files(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(count) files"
    }

    /// `+31 −9` as one item, nothing when both are zero.
    static func counts(additions: Int, deletions: Int) -> [String?] {
        let text = DiffCopy.counts(additions: additions, deletions: deletions)
        return [text.isEmpty ? nil : text]
    }

    /// The Wrap checkbox (ReviewUpdate board).
    public static let wrap = "Wrap"
    /// Its tooltip. Invented.
    public static let wrapHelp = "Wrap long lines instead of scrolling sideways"
    /// The find field's placeholder (ReviewUpdate board).
    public static let findPlaceholder = "Find in diff"
    /// The find buttons' labels and tooltips. Invented.
    public static let findPrevious = "Previous match"
    public static let findNext = "Next match"
    /// `2 of 5` beside the find field. Invented.
    public static func matches(_ index: Int, of count: Int) -> String {
        "\(index) of \(count)"
    }

    public static let noMatches = "No matches"

    // MARK: - Callouts

    /// The flag callout of the planned capability (findings of the new version), board wording: "The new version
    /// has 1 risky pattern and 1 invisible character; the flagged lines are outlined below." The board's last
    /// sentence ("The tag v1.4.0 has not moved since it was published.") is left out: the CLI can confirm it only
    /// for a GitHub tag.
    public static func flagsCallout(risky: Int, invisible: Int) -> String {
        let parts = [risky > 0 ? riskyPatterns(risky) : nil, invisible > 0 ? invisibleCharacters(invisible) : nil]
            .compactMap { $0 }
        return "The new version has \(OutcomeCopy.list(parts)); the flagged lines are outlined below."
    }

    /// `1 risky pattern`, the bold part of the callout (ReviewUpdate board).
    public static func riskyPatterns(_ count: Int) -> String {
        count == 1 ? "1 risky pattern" : "\(count) risky patterns"
    }

    /// `1 invisible character` (ReviewUpdate board).
    public static func invisibleCharacters(_ count: Int) -> String {
        count == 1 ? "1 invisible character" : "\(count) invisible characters"
    }

    /// The callout's link (ReviewUpdate board).
    public static let nextFlagged = "Next flagged line ↓"

    /// The row offered a version `update` does not reach: `update` takes no version and locks what `diff` shows.
    /// Invented.
    public static func elsewhere(locks: String, offered: String) -> String {
        "Update locks \(locks), the newest version your range allows; \(offered) needs a range change."
    }

    // MARK: - File list

    /// The file list's heading (ReviewUpdate board).
    public static let filesHeading = "Files"
    /// The file list's legend (ReviewUpdate board). The amber-dot clause shows only with findings of the new
    /// version (planned capability), since a pending update has no flags today (Q11 interim).
    public static func legend(withFlags: Bool) -> String {
        withFlags ? "Added · modified · removed. Amber dot = contains a flagged line." : "Added · modified · removed."
    }

    /// `4 files · +31 −9 · 2 flagged lines` under a package in Update All (ReviewUpdate-States); without the flag
    /// count (nil) while no findings of the new version exist, so "no flagged lines" never claims a check.
    public static func sectionSummary(files: Int, additions: Int, deletions: Int, flagged: Int?) -> String {
        ([self.files(files)] + counts(additions: additions, deletions: deletions) + [flagged.map(self.flagged)])
            .compactMap { $0 }.joined(separator: RowCopy.separator)
    }

    /// `2 flagged lines`, `no flagged lines` (ReviewUpdate-States); `1 flagged line` invented.
    public static func flagged(_ count: Int) -> String {
        switch count {
        case 0: "no flagged lines"
        case 1: "1 flagged line"
        default: "\(count) flagged lines"
        }
    }

    /// `jira-syntax and jira-communication are not included: 4.3.0 is still inside the minimum release age.`
    /// (ReviewUpdate-States); `is` for one skill.
    public static func notIncluded(_ skills: [String], version: String?) -> String {
        let verb = skills.count == 1 ? "is" : "are"
        let reason =
            version.map { "\($0) is still inside the minimum release age." }
            ?? "the newer version is still inside the minimum release age."
        return "\(OutcomeCopy.list(skills)) \(verb) not included: \(reason)"
    }

    // MARK: - States

    /// The loading line while `diff` downloads: `Fetching changes for 1.4.0…` (Flow-F3); the package's name when
    /// no version was offered, nothing after "changes" for Update All (both invented).
    public static func fetching(_ what: String?) -> String {
        what.map { "Fetching changes for \($0)…" } ?? "Fetching changes…"
    }

    /// The button under the in-sheet transcript of a failed run; Activity's own word.
    public static let copyTranscript = ActivityCopy.copy

    /// `pdf is up to date` (ReviewUpdate-States).
    public static func upToDateTitle(_ name: String) -> String {
        "\(name) is up to date"
    }

    /// `1.4.0 is installed and matches skills.lock. Nothing newer exists inside your range ^1.2.` (ReviewUpdate-
    /// States); without a range or version the sentence shortens (invented). When the newest version in range
    /// waits for the minimum release age, `waiting` (the `notIncluded` sentences) replaces the second sentence,
    /// which would be false then.
    public static func upToDateBody(name: String, version: String?, range: String?, waiting: [String] = []) -> String {
        let installed = version.map { "\($0) is installed and matches skills.lock." } ?? "\(name) matches skills.lock."
        guard waiting.isEmpty else { return ([installed] + waiting).joined(separator: " ") }
        let newer =
            range.map { "Nothing newer exists inside your range `\($0)`." }
            ?? "Nothing newer exists inside your range."
        return installed + " " + newer
    }

    /// One package's up-to-date state when its newest version in range waits: `4.3.0 is inside your range but
    /// waits for the minimum release age until 30 Oct 2026.` Invented; without a date it ends at "age".
    public static func waitsInRange(_ version: String, eligible: Date?, timeZone: TimeZone = .current) -> String {
        let until = eligible.map { " until \(Formatters.dayMonthYear($0, timeZone: timeZone))" } ?? ""
        return "\(version) is inside your range but waits for the minimum release age\(until)."
    }

    /// The row offered `offered` but `diff` finds nothing to lock: on a GitHub or git source `outdated` ignores the
    /// minimum release age and prints no cooldown note (src/github.rs 285–297). Invented.
    public static func nothingToLockNow(offered: String) -> String {
        "The command-line tool has nothing newer to lock now; \(offered) may still be inside the minimum release age."
    }

    /// The footer while reading a version that waits (`diff --to`): `Update can lock 4.3.0 from 30 Oct 2026, once
    /// it is past the minimum release age.` Invented.
    public static func waitingFootnote(_ version: String, eligible: Date?, timeZone: TimeZone = .current) -> String {
        guard let eligible else { return "Update can lock \(version) once it is past the minimum release age." }
        return
            "Update can lock \(version) from \(Formatters.dayMonthYear(eligible, timeZone: timeZone)), once it is past the minimum "
            + "release age."
    }

    /// Update All with nothing in range. Invented.
    public static let upToDateAllTitle = "Everything is up to date"
    public static let upToDateAllBody = "Nothing newer exists inside the ranges in skills.toml."

    /// `Couldn’t fetch the changes for 1.4.0` (ReviewUpdate-States); `for pdf` when no version was offered and
    /// plain for Update All (invented).
    public static func fetchFailed(version: String?, name: String) -> String {
        "Couldn’t fetch the changes for \(version ?? name)"
    }

    public static let fetchFailedAll = "Couldn’t fetch the changes"

    /// `Nothing was changed; pdf 1.2.0 stays installed.` (ReviewUpdate-States), appended to the CLI's sentence.
    public static func nothingChanged(name: String, version: String?) -> String {
        "Nothing was changed; \([name, version].compactMap { $0 }.joined(separator: " ")) stays installed."
    }

    // MARK: - Footer

    /// The primary button (ReviewUpdate board); `Update 2` for Update All (ReviewUpdate-States).
    public static let update = "Update"
    public static func updateAll(_ count: Int) -> String {
        "Update \(count)"
    }

    /// The up-to-date state's button (ReviewUpdate-States).
    public static let done = "Done"

    /// `Updating writes the new version to skills.lock and relinks pdf for Claude Code and Cursor. You can cancel
    /// while it runs.` (ReviewUpdate board); without agents the `for …` part is left out (invented).
    public static func footer(name: String, agents: [String]) -> String {
        let relinks = agents.isEmpty ? "relinks \(name)" : "relinks \(name) for \(OutcomeCopy.list(agents))"
        return "Updating writes the new version to skills.lock and \(relinks). You can cancel while it runs."
    }

    /// Update All's footer. The board's "Both packages are updated in one run; a failure stops before the next
    /// one." does not match the CLI: `update` resolves every package first and writes skills.lock once
    /// (`src/commands.rs` `update`), so a failure while resolving changes nothing. The second clause is invented;
    /// `All 3 packages` is invented too.
    public static func footerAll(count: Int) -> String {
        let subject = count == 2 ? "Both packages are" : count == 1 ? "The package is" : "All \(count) packages are"
        return "\(subject) updated in one run; a failure before skills.lock is written changes nothing."
    }

    // MARK: - Run

    /// `Updating pdf to 1.4.0…` (ReviewUpdate-States progress).
    public static func updating(_ name: String, to version: String) -> String {
        "Updating \(name) to \(version)…"
    }

    /// `Updating 2 packages…`. Invented.
    public static func updatingAll(_ count: Int) -> String {
        count == 1 ? "Updating 1 package…" : "Updating \(count) packages…"
    }

    // MARK: - Overwrite confirmation

    /// The title of the question Update and Update All ask when the run would put back a skill changed on disk.
    /// Invented, after `DetailCopy.scopeSyncQuestion`.
    public static let overwriteQuestion = "Update and replace edited files?"

    /// Its first sentence: `update` ends as `install` does, re-placing every locked skill whose folder differs from
    /// skills.lock (`src/commands.rs` `materialize`), also in packages it does not update. Invented.
    public static let overwriteLead =
        "Update also restores every skill in the scope that differs from skills.lock, not only what it updates."

    /// Its warning. Invented, after `DetailCopy.syncReplacesNote` (Q15); "the version skills.lock pins" is the new
    /// one for a skill of an updated package.
    public static let overwriteNote =
        "Update replaces the edited files with the version skills.lock pins. Your changes are not kept; copy them "
        + "first if you need them."

    /// The question's message: what Update also does, the restored skills by what happens to them
    /// (`DetailCopy.restoreLines`), then the warning. Invented.
    public static func overwriteMessage(_ restores: [LockRestore]) -> String {
        let names = [overwriteLead] + DetailCopy.restoreLines(restores)
        return [names.joined(separator: "\n"), overwriteNote].joined(separator: "\n\n")
    }

    /// The question's message with a CLI that leaves the edited skills of packages it does not update (D76): the
    /// edited skills of the updated packages, then the warning. Invented.
    public static func overwriteOwnMessage(_ restores: [LockRestore]) -> String {
        [DetailCopy.restoreLines(restores).joined(separator: "\n"), overwriteOwnNote].joined(separator: "\n\n")
    }

    /// Its warning. The yes names these skills to the CLI (`--force=`), which replaces one the new version still
    /// has and deletes one it no longer has (`src/commands.rs` `kept`); the app cannot tell which before the
    /// run, so the warning covers both. Invented.
    public static let overwriteOwnNote =
        "Update replaces the edited files with the version skills.lock pins, and removes a skill the new version "
        + "no longer has. Your changes are not kept; copy them first if you need them."

    /// The question's confirming button: the sheet button's own word.
    public static let overwriteConfirm = ReviewUpdateCopy.update

    /// The title of a failed or refused update in the sheet's banner: `Couldn’t update pdf.`, `Couldn’t update the
    /// packages.` Invented, in the voice of the Running board's `Couldn’t sync sql-review.`
    public static func couldNotUpdate(_ name: String?) -> String {
        OutcomeCopy.couldNot("update \(name ?? "the packages")")
    }

    /// One package the sheet reviewed: its name for the toast and the versions the diff showed.
    public struct Reviewed: Hashable, Sendable {
        public let package: String
        public let name: String
        public let from: String?
        public let to: String

        public init(package: String, name: String, from: String?, to: String) {
            self.package = package
            self.name = name
            self.from = from
            self.to = to
        }
    }

    /// A reviewed package `update` did not lock at the reviewed version: `locked` is what it locked instead, nil
    /// when it updated nothing for it.
    public struct Locked: Hashable, Sendable {
        public let reviewed: Reviewed
        public let locked: String?

        public init(_ reviewed: Reviewed, locked: String?) {
            self.reviewed = reviewed
            self.locked = locked
        }

        /// `pdf is at 1.4.1, not the reviewed 1.4.0`, `pdf was not updated; it stays at 1.2.0`.
        var sentence: String {
            let name = reviewed.name
            guard let locked else {
                return reviewed.from.map { "\(name) was not updated; it stays at \($0)" } ?? "\(name) was not updated"
            }
            return "\(name) is at \(locked), not the reviewed \(reviewed.to)"
        }
    }

    /// The update toast when the CLI did not lock what the sheet reviewed, in the warning tone. Invented. One
    /// package: `Updated pdf to 1.4.1, not the reviewed 1.4.0`, `pdf was not updated; it stays at 1.2.0`. Update
    /// All names only what did move, then each exception: `Updated review-pr · pdf was not updated; it stays at
    /// 1.2.0`; `Nothing was updated · pdf was not updated; …` when none moved.
    public static func updatedOther(_ reviewed: [Reviewed], _ locked: [Locked], single: Bool) -> String {
        if single, locked.count == 1 {
            let only = locked[0]
            guard let version = only.locked else { return only.sentence }
            return "\(OutcomeCopy.updated(only.reviewed.name, to: version)), not the reviewed \(only.reviewed.to)"
        }
        let stayed = Set(locked.filter { $0.locked == nil }.map(\.reviewed.package))
        let moved = reviewed.filter { !stayed.contains($0.package) }.map(\.name)
        let head = moved.isEmpty ? nothingUpdated : updatedAll(moved)
        return head + " · " + locked.map(\.sentence).joined(separator: "; ")
    }

    /// The head of Update All's toast when the CLI moved none of the reviewed packages. Invented.
    public static let nothingUpdated = "Nothing was updated"

    /// `Updated pdf and review-pr`, the toast of Update All. Invented, in the voice of `OutcomeCopy.updated`.
    public static func updatedAll(_ names: [String]) -> String {
        "Updated \(OutcomeCopy.list(names))"
    }
}
