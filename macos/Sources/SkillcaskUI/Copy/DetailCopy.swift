import Foundation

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

    /// The primary button of a not managed skill.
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

    /// One more paragraph of the header Sync's confirmation when a row needs sync: plain `install` resolves
    /// skills.toml and rewrites the lock before it installs. Invented, after `ShellCopy.resolveHelp`.
    public static let syncAlsoResolves = "Sync also resolves skills.toml and updates skills.lock."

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
