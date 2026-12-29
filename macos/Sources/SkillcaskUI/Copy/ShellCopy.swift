import Foundation
import SkillcaskCore
import SkillcaskDomain

/// The words of the window chrome, verbatim from the Main board and the designer's notes: the toolbar, the menu
/// bar, the sidebar sections and the list header. Views never spell these themselves.
public enum ShellCopy {
    // MARK: - Sidebar (Main board)

    public static let personal = "Personal"
    public static let projects = "Projects"
    /// The personal scope's row.
    public static let personalScope = "My Skills"
    /// The sidebar's bottom line and the File menu item; the real shortcut is bound in `SkillcaskCommands`.
    public static let openFolder = EmptyCopy.openFolder
    public static let openFolderShortcutHint = EmptyCopy.openFolderShortcut
    public static let addProject = "Add project"
    public static let scopesLabel = "Scopes"

    /// The name of a scope as the toolbar title and the outcome toast use it.
    public static func name(of scope: Scope) -> String {
        switch scope {
        case .personal: personalScope
        case .project(let url): AppStore.name(of: url)
        }
    }

    // MARK: - Toolbar (designer's note)

    public static let addSkill = EmptyCopy.addSkill
    public static let updateAll = "Update All"
    public static let sync = "Sync"
    public static let check = "Check"
    public static let moreActions = "More actions"
    public static let showActivity = "Show Activity"
    public static let revealManifest = "Reveal skills.toml"
    public static let openInTerminal = "Open in Terminal"
    /// What VoiceOver reads for the Update All badge is `CountBadge`'s; the button's own help text.
    public static let updateAllHelp = "Update every package with a newer version inside its range"

    /// A check for updates is in flight: Update All's help, a skill's header and the Versions callouts. Invented.
    static let checkingForUpdates = "Checking for updates…"

    /// Update All's help per state (`ToolbarRules.UpdateAllState`): what it does, or why it is disabled. The times
    /// are clock times, not "4 min ago": a tooltip is not drawn again as time passes. Invented but
    /// `updateAllHelp`.
    static func updateAllHelp(
        _ state: ToolbarRules.UpdateAllState, token: CLISettingsStore.RefusedToken = .stored,
        timeZone: TimeZone = .current
    ) -> String {
        switch state {
        case .available, .notLoaded: updateAllHelp
        case .notChecked: "Updates not checked yet. Scope › \(checkSkillsForUpdates) looks for newer versions."
        case .busy: "A command is running."
        case .checking: checkingForUpdates
        case .failed(let error): StripCopy.checkFailure(error, hadCheck: false, token: token)
        case .upToDate(let date): "No newer versions\(asOf(date, timeZone: timeZone))."
        case .waiting(let outside, let cooldown, let date):
            "Nothing to update\(asOf(date, timeZone: timeZone)): "
                + [
                    outside == 0
                        ? nil
                        : outside == 1
                            ? "1 package has a newer version outside its range"
                            : "\(outside) packages have newer versions outside their ranges",
                    cooldown == 0
                        ? nil
                        : cooldown == 1
                            ? "1 package has a newer version inside the minimum release age"
                            : "\(cooldown) packages have newer versions inside the minimum release age",
                ]
                .compactMap { $0 }.joined(separator: ", ") + "."
        }
    }

    /// ` as of 30 Oct, 16:23`.
    private static func asOf(_ date: Date, timeZone: TimeZone) -> String {
        " as of \(Formatters.dayMonth(date, timeZone: timeZone)), \(Formatters.time(date, timeZone: timeZone))"
    }

    public static let syncHelp = "Install exactly what skills.lock pins"
    /// Sync's help when a row needs sync: plain `install` resolves skills.toml and rewrites the lock. Invented.
    public static let resolveHelp = "Resolve skills.toml, update skills.lock and install"

    /// Sync's help while it is disabled: why. `isStale`: the last refresh failed and the snapshot is an older one
    /// (`ScopeStore.isSnapshotStale`), so what was read from it is told as past, in the words of
    /// `StripCopy.refreshFailed`. The other reasons do not come from a snapshot. Invented.
    public static func syncHelp(blockedBy block: ToolbarRules.SyncBlock, isStale: Bool) -> String {
        switch block {
        case .notFixable where isStale:
            "Couldn’t refresh: when last read, some skills had a state Sync cannot fix. See the list."
        case .nothingToSync where isStale:
            "Couldn’t refresh: every locked skill matched skills.lock when last read."
        case .noScope: "Nothing to sync: no skills are open."
        case .folderMissing: "Nothing to sync: this project’s folder was not found."
        case .notSetUp: "Nothing to sync: there is no skills.toml here yet."
        case .busy: "A command is running."
        case .notLoaded: "The skills have not been checked yet."
        case .notFixable: "Sync cannot fix the skills reported here: see their state in the list."
        case .nothingToSync: "Nothing to sync: every locked skill matches skills.lock."
        }
    }

    public static let checkHelp = "Run the checks without changing anything"

    // MARK: - List header (Main board)

    /// `Search 14 skills  ⌘F`: the search field's placeholder.
    public static func searchPlaceholder(count: Int) -> String {
        "Search \(count) \(count == 1 ? "skill" : "skills")  ⌘F"
    }

    public static let searchLabel = "Search skills"
    public static let sortBy = "Sort by"

    /// The sort menu's items (S2 note: "Name, State (worst first), Source").
    public static func sortTitle(_ order: SkillcaskDomain.SortOrder) -> String {
        switch order {
        case .name: "Name"
        case .state: "State (worst first)"
        case .source: "Source"
        }
    }

    /// The View menu's sort submenu title.
    public static let sortMenu = "Sort By"
    /// The subtitle of a project row whose folder has no skills.toml yet (Main board).
    public static let notSetUp = Labels.notSetUp
    /// The subtitle of a project row whose folder is not on disk.
    public static let folderMissing = EmptyCopy.folderMissingTitle

    /// What a project row says in its path's place, and to VoiceOver as its value: nothing for a project that is
    /// set up.
    public static func rowState(isSetUp: Bool, isMissing: Bool) -> String? {
        isMissing ? folderMissing : isSetUp ? nil : notSetUp
    }

    public static let setUp = EmptyCopy.setUp
    public static let skillsLabel = "Skills"

    // MARK: - Menu bar (designer's note)

    public static let findProjects = EmptyCopy.findProjects
    public static let openRecent = "Open Recent"
    public static let skillMenu = "Skill"
    public static let update = "Update…"
    public static let remove = DetailCopy.remove
    public static let adopt = DetailCopy.adopt
    public static let revealInFinder = "Reveal in Finder"
    public static let scopeMenu = "Scope"
    /// Scope › Check Skills for Updates runs `outdated`; the app menu's Check for Updates… is the app's own. Invented.
    public static let checkSkillsForUpdates = "Check Skills for Updates"
    public static let repair = "Repair"
    public static let refresh = "Refresh"
    public static let viewMenu = "View"
    public static let activity = "Activity"
    public static let find = "Find"
    public static let help = "Skillcask Help"
    public static let readme = "README"
    public static let removeFromSidebar = EmptyCopy.removeFromSidebar

    // MARK: - Detail placeholders

    /// The body of a tab that is not built yet; never shipped, the three tabs replace it.
    public static func placeholder(_ tab: DetailTab) -> String {
        "\(DetailCopy.tab(tab)) is not built yet."
    }

    // MARK: - Agents

    /// The product names of the CLI's agent presets (D29, `PRESETS` in `src/manifest.rs`); an unknown id or a path
    /// target is shown as the CLI prints it.
    public static func agentName(_ target: String) -> String {
        switch target {
        case "claude": "Claude Code"
        case "cursor": "Cursor"
        case "codex": "Codex"
        case "kiro": "Kiro"
        case "junie": "Junie"
        case "copilot": "Copilot"
        case "gemini": "Gemini CLI"
        case "opencode": "OpenCode"
        case "amp": "Amp"
        case "devin": "Devin"
        case "roo": "Roo Code"
        case "cline": "Cline"
        case "goose": "Goose"
        case "factory": "Factory"
        case "vibe": "Vibe"
        default: target
        }
    }
}
