import Foundation
import SkillcaskCore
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

    /// Why the toolbar's Add Skill…, ⌘N and a link cannot open the sheet now (`AppStore.addSkillBlock(runner:)`).
    enum AddSkillBlock: Hashable, CaseIterable {
        /// The Add Skill sheet is open.
        case addSkillOpen
        /// The onboarding sheet is up: the CLI is missing or too old.
        case onboarding
        /// Another sheet, an alert or the app-update sheet is up.
        case presenting
        /// No scope is shown: the CLI is being located, or none is selected yet.
        case noScope
        /// The project's folder is not on disk.
        case folderMissing
        /// The scope has no skills.toml yet.
        case notSetUp
        /// A command, or the read in front of one, is in flight in any scope.
        case busy
        /// The scope's first read is in flight.
        case loading
        /// The scope's first read failed.
        case notLoaded

        /// The app is only starting up or reading the scope: it ends by itself, within moments.
        var isStartingUp: Bool {
            switch self {
            case .noScope, .loading: true
            case .addSkillOpen, .onboarding, .presenting, .folderMissing, .notSetUp, .busy, .notLoaded: false
            }
        }
    }

    /// The scope part of `AppStore.addSkillBlock(runner:)`: the first thing about the selected scope, or a run in
    /// flight, that keeps Add Skill… from opening.
    static func addSkillBlock(
        _ snapshot: ScopeSnapshot?, presentation: Presentation, isSetUp: Bool, hasFolder: Bool, isBusy: Bool
    ) -> AddSkillBlock? {
        guard Self.isSetUp(isSetUp, snapshot: snapshot, presentation: presentation) else {
            return hasFolder ? .notSetUp : .folderMissing
        }
        if isBusy { return .busy }
        if isLoaded(snapshot) { return nil }
        return presentation == .loading ? .loading : .notLoaded
    }

    /// Whether a scope counts as set up: the manifest check behind `AppStore.isSetUp(_:)` says so (`isListed`), and
    /// the scope's first read did not find skills.toml missing, which that check does not cover for My Skills.
    static func isSetUp(_ isListed: Bool, snapshot: ScopeSnapshot?, presentation: Presentation) -> Bool {
        isListed && (isLoaded(snapshot) || presentation != .noManifest)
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

    /// Update All (toolbar, Skill menu) is enabled when at least one package has such a version and no run is in
    /// flight.
    public static func canUpdateAll(_ snapshot: ScopeSnapshot?, isBusy: Bool = false) -> Bool {
        updateAllCount(snapshot) > 0 && !isBusy
    }

    /// Skill › Update…: the selected row has an update to review and no run is in flight.
    static func canUpdate(_ selected: SkillEntry?, isBusy: Bool) -> Bool {
        !isBusy && selected.flatMap { DetailActions.updateTarget(of: $0) } != nil
    }

    /// Why Update All is enabled or not, for its tooltip (`ShellCopy.updateAllHelp(_:)`).
    enum UpdateAllState: Hashable {
        /// No data of the scope yet: the tooltip says what the button does.
        case notLoaded
        case available
        /// A run is in flight.
        case busy
        case checking
        /// The last check failed and no update is known.
        case failed(CLIError)
        /// No check ran (D53: never by itself).
        case notChecked
        case upToDate(asOf: Date)
        /// Packages whose only newer versions lie outside their range, or wait for the minimum release age.
        case waiting(outside: Int, cooldown: Int, asOf: Date)
    }

    /// A run in flight comes first, since it disables the button; then known updates, which enable it whatever the
    /// check in flight or the last one says.
    static func updateAllState(
        _ snapshot: ScopeSnapshot?, isBusy: Bool, isChecking: Bool, checkError: CLIError?
    ) -> UpdateAllState {
        guard let snapshot else { return .notLoaded }
        if isBusy {
            return .busy
        }
        if canUpdateAll(snapshot) {
            return .available
        }
        if isChecking {
            return .checking
        }
        if let checkError {
            return .failed(checkError)
        }
        guard let checkedAt = snapshot.updatesCheckedAt else { return .notChecked }
        let outside = UpdatesCard.outside(snapshot).count
        let cooldown = UpdatesCard.cooldowns(snapshot).count
        return outside + cooldown == 0
            ? .upToDate(asOf: checkedAt) : .waiting(outside: outside, cooldown: cooldown, asOf: checkedAt)
    }
}
