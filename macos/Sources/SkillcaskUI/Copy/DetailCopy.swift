import Foundation
import SkillcaskDomain

/// The words of the skill detail header (Main and Detail-States boards): tab titles, the action buttons, the
/// quiet texts that stand in for a button, and the update strip. Views never spell these themselves.
public enum DetailCopy {
    // MARK: - Tabs

    /// The title of a detail section: always the plain word, never with a count (Q9: the board's "Versions 1"
    /// badge has no place in a system segmented control; see `DetailTabs`).
    public static func tab(_ tab: DetailTab) -> String {
        switch tab {
        case .overview: "Overview"
        case .contents: "Contents"
        case .security: "Security"
        case .versions: "Versions"
        }
    }

    /// The accessibility label of the segmented control (the board's `aria-label`).
    public static let sections = "Detail sections"

    // MARK: - State line

    /// The header's state line of a row with an update; the versions sit in the title row and on the button.
    public static let updateAvailable = "Update available"

    /// The third line of a not managed skill whose source nothing recorded (Detail-States).
    public static let noPackageRecorded = "No package recorded"

    // MARK: - Actions

    /// `Update to 1.4.0…`, the primary button when a newer version sits inside the range.
    public static func update(to version: String) -> String {
        "Update to \(version)…"
    }

    /// The primary button of an adoptable skill; without a recorded source only the menus offer it.
    public static let adopt = "Adopt…"

    /// The primary button of a skill that is not installed (`Sync`) or has a link to repair (`Repair`): the
    /// toolbar's and the Scope menu's words, since it starts their run for the whole scope. Nil for any other run.
    public static func fix(_ action: ActionRunner.Action) -> String? {
        switch action {
        case .sync: ShellCopy.sync
        case .repair: ShellCopy.repair
        case .check, .setUp, .restoreFromLock: nil
        }
    }

    /// That button's help: it acts on the whole scope, then what the run does. `resolves` is
    /// `ActionRunner.syncResolves`, as for the toolbar's Sync. Invented.
    public static func fixHelp(_ action: ActionRunner.Action, resolves: Bool) -> String? {
        switch action {
        case .sync where resolves:
            "Sync the whole scope, not only this skill: resolve skills.toml, update skills.lock and install"
        case .sync: "Sync the whole scope, not only this skill: install exactly what skills.lock pins"
        case .repair: "Repair the whole scope, not only this skill: fix links, the git index and .gitignore"
        case .check, .setUp, .restoreFromLock: nil
        }
    }

    // MARK: - Sync confirmation

    /// The title of the question the header's Sync asks when it would touch more than its skill. Not the Security
    /// tab's "Install … from the lock?": that one runs `install --frozen`, this one plain `install`. Invented.
    public static let syncQuestion = "Sync the whole scope?"

    /// Its first sentence while skills.toml and skills.lock agree. Invented, after `ShellCopy.syncHelp`.
    public static let syncInstallsLock =
        "Sync installs exactly what skills.lock pins, in the whole scope, not only this skill."

    /// Its first sentences when a row needs sync: plain `install` resolves skills.toml and rewrites the lock before
    /// it installs, so nothing is promised about the version now pinned. `status` prints such a package as one row
    /// without its skills, so an edited skill of it cannot be named: the last sentence warns of it instead.
    /// Invented, after `ShellCopy.resolveHelp`.
    public static let syncResolvesFirst =
        "Sync resolves skills.toml and updates skills.lock, then installs, in the whole scope, not only this skill. "
        + "A package that needs sync can add, remove or change the version of its skills. Edits inside those skills "
        + "may be replaced and are not kept."

    /// Its warning when a skill changed on disk is restored. Invented, after `SecurityCopy.reinstallNote` (Q15).
    public static let syncReplacesNote =
        "Sync replaces the edited files with the locked version. Your changes are not kept; copy them first if you "
        + "need them."

    /// The title of the question the Sync of the whole scope asks (the toolbar, the Scope menu, the Overview), which
    /// is asked only when a skill changed on disk is restored. Invented.
    public static let scopeSyncQuestion = "Sync and replace edited files?"

    /// `syncInstallsLock` and `syncResolvesFirst` for the Sync of the whole scope, which never named one skill.
    /// Invented.
    public static let scopeSyncInstallsLock = "Sync installs exactly what skills.lock pins, in the whole scope."
    public static let scopeSyncResolvesFirst =
        "Sync resolves skills.toml and updates skills.lock, then installs, in the whole scope. "
        + "A package that needs sync can add, remove or change the version of its skills. Edits inside those skills "
        + "may be replaced and are not kept."

    /// The question's message: what Sync does, then the names `status` gives by what happens to them (`resolved`:
    /// the packages that need sync; `restores`: the locked skills put back), then the warning when a named skill's
    /// edits are lost. Not a full list: a dependency that resolving adds or drops is not named. `wholeScope` is the
    /// toolbar's Sync, whose first sentences leave "not only this skill" out. Invented.
    public static func syncMessage(restores: [LockRestore], resolved: [String], wholeScope: Bool = false) -> String {
        let installs = wholeScope ? scopeSyncInstallsLock : syncInstallsLock
        let resolves = wholeScope ? scopeSyncResolvesFirst : syncResolvesFirst
        var names = [resolved.isEmpty ? installs : resolves]
        if !resolved.isEmpty {
            names.append("Needs sync: \(resolved.joined(separator: ", ")).")
        }
        names += restoreLines(restores)
        let replaces = restores.contains { $0.reason == .changed }
        let parts = [names.joined(separator: "\n")] + (replaces ? [syncReplacesNote] : [])
        return parts.joined(separator: "\n\n")
    }

    /// The restored skills by what happens to them, one line each: `Changed on disk: …`, `Not installed: …`; a line
    /// without names is left out. Shared with Update's question (`ReviewUpdateCopy.overwriteMessage`).
    public static func restoreLines(_ restores: [LockRestore]) -> [String] {
        let changed = restores.filter { $0.reason == .changed }.map(\.skill)
        let missing = restores.filter { $0.reason == .notInstalled }.map(\.skill)
        var lines: [String] = []
        if !changed.isEmpty {
            lines.append("Changed on disk: \(changed.joined(separator: ", ")).")
        }
        if !missing.isEmpty {
            lines.append("Not installed: \(missing.joined(separator: ", ")).")
        }
        return lines
    }

    /// The question's confirming button: the header button's own word.
    public static let syncConfirm = ShellCopy.sync

    /// The text in the button's place when the lock is current.
    public static let upToDate = "Up to date"

    /// The text in the button's place when `outdated` has not answered (offline).
    public static let updatesUnknown = "Updates unknown"

    /// The note in the actions' place of a project skill.
    public static let editInRepository = "Edit it in the repository"

    /// The trailing destructive button.
    public static let remove = "Remove…"

    // MARK: - Update strip

    /// `1.4.0 is available`, the bold start of the strip sentence.
    public static func available(_ version: String) -> String {
        "\(version) is available"
    }

    /// The rest of the strip sentence: `inside your allowed range ^1.2.` with the constraint from `info`'s `why`
    /// line, or `inside your allowed range.` when it is not known.
    public static func insideRange(_ range: String?) -> String {
        guard let range, !range.isEmpty else { return "inside your allowed range." }
        return "inside your allowed range \(range)."
    }

    /// `Released 24 Oct 2026, 3 days ago.`
    public static func released(_ date: Date, now: Date, timeZone: TimeZone = .current) -> String {
        let day = Formatters.dayMonthYear(date, timeZone: timeZone)
        return "Released \(day), \(Formatters.daysAgo(date, now: now, timeZone: timeZone))."
    }

    /// The strip's link to the Review Update sheet.
    public static let reviewChanges = "Review changes…"
}
