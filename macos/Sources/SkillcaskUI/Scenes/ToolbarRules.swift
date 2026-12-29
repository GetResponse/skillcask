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
