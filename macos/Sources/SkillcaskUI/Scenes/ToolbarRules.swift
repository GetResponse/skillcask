import SkillcaskDomain

/// When the toolbar's actions are enabled (designer's note): "Update All … disabled when outdated is empty; Sync
/// enabled only when status says the lock and files disagree". Pure, so the tests pin it over the fixtures.
public enum ToolbarRules {
    /// Overview-States Loading: "Toolbar actions are disabled until the first status result arrives."
    public static func isLoaded(_ snapshot: ScopeSnapshot?) -> Bool {
        snapshot != nil
    }

    /// Add Skill… (toolbar, ⌘N, the empty list's button): the scope has data and no run is in flight (Flow-F2
    /// "Disabled while another command runs in this scope"; one run at a time in the whole app, `ActionRunner.isBusy`).
    public static func canAddSkill(_ snapshot: ScopeSnapshot?, isBusy: Bool) -> Bool {
        isLoaded(snapshot) && !isBusy
    }

    /// The lock and the files disagree: a row is not installed, changed on disk or needs sync.
    public static func canSync(_ snapshot: ScopeSnapshot?) -> Bool {
        (snapshot?.entries ?? [])
            .contains { entry in
                switch entry.health {
                case .notInstalled, .changedOnDisk, .needsSync: true
                default: false
                }
            }
    }

    /// Why the toolbar's Sync is disabled; its tooltip says it (`ShellCopy.syncHelp(blockedBy:isStale:)`).
    public enum SyncBlock: Hashable, Sendable, CaseIterable {
        /// No scope is shown: the CLI is not located (yet), or nothing is selected.
        case noScope
        /// The project's folder is not on disk.
        case folderMissing
        /// The scope has no skills.toml yet.
        case notSetUp
        /// A command, or the read in front of one, is in flight in any scope.
        case busy
        /// No `status` answer yet: still loading, or the first read failed.
        case notLoaded
        /// A row Sync does not act on is not known to match the lock: two packages provide the skill, or the CLI
        /// printed a state this app does not know.
        case notFixable
        /// Every locked skill is on disk as skills.lock has it.
        case nothingToSync
    }

    /// The first thing that keeps the toolbar's Sync disabled; nil enables it. The button's `disabled` and its
    /// tooltip both read this, so they cannot disagree.
    public static func syncBlock(
        _ snapshot: ScopeSnapshot?, isSetUp: Bool, hasFolder: Bool, isBusy: Bool
    ) -> SyncBlock? {
        guard isSetUp else { return hasFolder ? .notSetUp : .folderMissing }
        if isBusy { return .busy }
        guard let snapshot else { return .notLoaded }
        if canSync(snapshot) { return nil }
        let isUnclear = snapshot.entries.contains { entry in
            switch entry.health {
            case .duplicate, .unknown: true
            default: false
            }
        }
        return isUnclear ? .notFixable : .nothingToSync
    }

    /// The count on the Update All badge: packages with a newer version inside their range.
    public static func updateAllCount(_ snapshot: ScopeSnapshot?) -> Int {
        snapshot?.availableUpdates.count ?? 0
    }

    /// Update All is enabled when at least one package has such a version.
    public static func canUpdateAll(_ snapshot: ScopeSnapshot?) -> Bool {
        updateAllCount(snapshot) > 0
    }
}
