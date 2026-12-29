import SkillcaskDomain

/// Which controls the detail header shows for one row: the S3 rules of the designer's notes as a pure value.
///
/// "Update to X… only when within ≠ locked, else the text 'Up to date' sits in its place (no button). Remove…
/// always right, destructive style; hidden for dependency and project skills. Adopt… replaces Update for
/// not-managed rows. Package + source pill hidden for project/local skills." (Adopt… only for those with a recorded
/// source, see 1.) Offline, `outdated` has not answered, so the slot reads "Updates unknown" (Detail-States) and the
/// update strip stays hidden.
///
/// Safety rule (Versions-States "Tag moved"): when the version in range comes from a tag that now points at other
/// content (`Update.note`, Q3), Update is never the default: the slot is a plain "Review changes…" and the blue
/// strip is hidden, since the Versions tab explains the move. Update stays reachable from the Review sheet.
///
/// What fixes the skill takes the slot (DESIGN.md, Interaction; no board draws it). The first that applies:
/// 1. A not managed skill with a recorded source offers Adopt…; without one nothing: there is nothing to adopt
///    until the user names a source, so Adopt… stays in the row's ⋯ menu and the Skill menu.
/// 2. A skill `status` calls not installed offers Sync.
/// 3. A newer version inside the range offers Update to X… or Review changes…, as the Main board draws pdf, whose
///    Claude Code link is wrong: the update rules above.
/// 4. A link Repair fixes (`agents`: missing, wrong, or a project skill's broken store link) offers Repair where
///    "Up to date", "Updates unknown" or nothing stood, whatever the state line says (a skill changed on disk
///    with a wrong link gets Repair). A link only the user can free (`blocked`, `store blocked`) or one not
///    checked (`checking…`, `not checked`) offers nothing: Repair would leave it as it is.
/// 5. Else the quiet text of the update rules.
/// Sync and Repair act on the whole scope (`Primary.run`), as in the toolbar; Sync asks first when it would touch
/// more than this skill (`syncQuestion`).
public struct DetailActions: Hashable, Sendable {
    /// What fills the primary slot: a button, or a quiet text where the button would be.
    public enum Primary: Hashable, Sendable {
        case update(to: String)
        /// A plain bordered "Review changes…": an update whose tag moved (never a default Update button).
        case reviewChanges
        case adopt
        /// Sync, for a skill that is not installed: the toolbar's run, for the whole scope.
        case sync
        /// Repair, for a skill with a missing or wrong link: the Scope menu's run, for the whole scope.
        case repair
        case upToDate
        case updatesUnknown

        /// The run of the whole scope a fixing action starts, the one the toolbar and the Scope menu start; nil
        /// for every other slot.
        public var run: ActionRunner.Action? {
            switch self {
            case .sync: .sync
            case .repair: .repair
            case .update, .reviewChanges, .adopt, .upToDate, .updatesUnknown: nil
            }
        }
    }

    public let primary: Primary?
    /// The project skill's note "Edit it in the repository" in the actions' place.
    public let showsEditNote: Bool
    public let showsRemove: Bool
    /// The blue strip under the tabs with "Review changes…".
    public let showsStrip: Bool
    public let showsSourcePill: Bool
    /// The mono path (`.skills/my-notes`, Detail-States) on the third line of a project or local skill, where a
    /// package row shows its package name; the header draws the kind pill ("Project", "Local") beside it, as
    /// Detail-States does (board/note decision, see `DetailHeader.packageLine`).
    public let showsPath: Bool

    public init(
        primary: Primary?, showsEditNote: Bool, showsRemove: Bool, showsStrip: Bool, showsSourcePill: Bool,
        showsPath: Bool
    ) {
        self.primary = primary
        self.showsEditNote = showsEditNote
        self.showsRemove = showsRemove
        self.showsStrip = showsStrip
        self.showsSourcePill = showsSourcePill
        self.showsPath = showsPath
    }

    /// The controls of `entry`; `offline` hides what needs `outdated`.
    ///
    /// - Parameter agents: The row's reach (`ScopeStore.agentReach(for:)`), which names the links to repair; left
    ///   out, no Repair is offered.
    public static func resolve(_ entry: SkillEntry, offline: Bool, agents: AgentReach = .none) -> DetailActions {
        let target = offline ? nil : updateTarget(of: entry)
        let primary: Primary?
        switch entry.kind {
        case .notManaged:
            primary = updateSlot(of: entry, offline: offline)
        case .project, .handWritten, .package, .dependency, .packageOnly:
            let slot = updateSlot(of: entry, offline: offline)
            if entry.state == .notInstalled {
                primary = .sync
            } else if case .update? = slot {
                primary = slot
            } else if case .reviewChanges? = slot {
                primary = slot
            } else {
                primary = repairs(agents) ? .repair : slot
            }
        }
        let showsRemove: Bool
        switch entry.kind {
        case .package, .packageOnly, .notManaged: showsRemove = true
        case .dependency, .project, .handWritten: showsRemove = false
        }
        let showsSourcePill: Bool
        let showsPath: Bool
        switch entry.kind {
        case .project, .handWritten:
            showsSourcePill = false
            showsPath = true
        case .package, .dependency, .packageOnly, .notManaged:
            showsSourcePill = SourceKind.kind(of: entry) != nil
            showsPath = false
        }
        return DetailActions(
            primary: primary, showsEditNote: entry.isProjectSkill, showsRemove: showsRemove,
            showsStrip: target != nil && !isTagMoved(entry), showsSourcePill: showsSourcePill, showsPath: showsPath)
    }

    /// The update rules alone, as if nothing were there to fix: what the list row's hover Update… follows. Nil for
    /// a project or local skill, which has no versions, and for a not managed one without a recorded source.
    public static func updateSlot(of entry: SkillEntry, offline: Bool) -> Primary? {
        let target = offline ? nil : updateTarget(of: entry)
        switch entry.kind {
        case .project, .handWritten:
            return nil
        case .notManaged:
            return entry.isAdoptable ? .adopt : nil
        case .package, .dependency, .packageOnly:
            if target != nil, isTagMoved(entry) {
                return .reviewChanges
            } else if let target {
                return .update(to: target)
            } else if offline || entry.update.map(\.isUnchecked) ?? true {
                return .updatesUnknown
            } else {
                return .upToDate
            }
        }
    }

    /// Check Now beside "Updates unknown" and in the Versions tab: a check may tell. Not for a dependency once one
    /// succeeded: `outdated` lists only what skills.toml names, so another check would leave it unknown.
    static func offersCheck(_ entry: SkillEntry, snapshot: ScopeSnapshot?) -> Bool {
        if case .dependency = entry.kind, snapshot?.updatesChecked == true, entry.update == nil {
            return false
        }
        return true
    }

    /// Whether "Available to" names a link `doctor --fix` puts right: missing, wrong, or a project skill's broken
    /// store link.
    public static func repairs(_ agents: AgentReach) -> Bool {
        !Set(agents.links.map(\.state)).isDisjoint(with: [.missing, .wrong, .storeLinkBroken])
    }

    /// Every skill the header's Sync of `entry` puts back from skills.lock, `entry` first when it is a locked
    /// skill: `install` is scope-wide, so it also restores every other locked skill that is changed on disk or not
    /// installed (`ScopeSnapshot.syncRestores`). The others are the Security tab's (`ScopeSnapshot.lockRestores`,
    /// from `audit`), and those `status` alone names when `audit` did not list them. A row `install` does not take
    /// from the lock (a package row without a skill, a project or a hand-written skill) is never named, `entry`
    /// included.
    public static func syncRestores(of entry: SkillEntry, in snapshot: ScopeSnapshot?) -> [LockRestore] {
        // The header offers Sync only for a skill `status` calls not installed (`resolve`), so a locked one is
        // restored whatever its health says; any other kind is not `install`'s to take from the lock.
        let fallback =
            entry.isLocked
            ? LockRestore(skill: entry.name, reason: .notInstalled, message: LockRestore.notInstalledMessage) : nil
        let own = [entry.syncRestore ?? fallback].compactMap { $0 }
        var seen = Set(own.map(\.skill))
        let others = (snapshot?.syncRestores ?? []).filter { seen.insert($0.skill).inserted }
        return own + others
    }

    /// The rows whose skills.toml entry and skills.lock disagree (`Health.needsSync`), by name in the snapshot's
    /// order: `status` prints each as one package row without its skills (`src/commands.rs` status). `install`
    /// resolves them and rewrites the lock before it installs, so their skills can change version, come or go.
    /// Empty exactly when `ActionRunner.syncResolves` is false.
    public static func syncResolved(in snapshot: ScopeSnapshot?) -> [String] {
        (snapshot?.entries ?? []).filter { if case .needsSync = $0.health { true } else { false } }.map(\.name)
    }

    /// Whether the header's Sync asks first (`SyncQuestion.skillSync`): it would restore another skill, or resolve
    /// skills.toml and rewrite skills.lock (`syncResolved`). A Sync that touches this skill alone runs at once. The
    /// toolbar's Sync has a rule of its own (`SyncQuestion.scopeSync`).
    public static func syncAsks(of entry: SkillEntry, in snapshot: ScopeSnapshot?) -> Bool {
        syncRestores(of: entry, in: snapshot).contains { $0.skill != entry.name } || !syncResolved(in: snapshot).isEmpty
    }

    /// What the header's Sync of `entry` asks before it starts, nil when it starts at once (`syncAsks`).
    public static func syncQuestion(of entry: SkillEntry, in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        guard syncAsks(of: entry, in: snapshot) else { return nil }
        return SyncQuestion(restores: syncRestores(of: entry, in: snapshot), resolved: syncResolved(in: snapshot))
    }

    /// Whether the button of a fixing action is enabled: the toolbar's rule for Sync (the scope has data, no run
    /// is in flight, and `status` names something to sync) and the Scope menu's for Repair (the first two).
    public static func canRun(_ action: ActionRunner.Action, snapshot: ScopeSnapshot?, isBusy: Bool) -> Bool {
        guard ToolbarRules.isLoaded(snapshot), !isBusy else { return false }
        return action == .sync ? ToolbarRules.canSync(snapshot) : true
    }

    /// The row's update comes from a moved tag (`tag v4.1.0 moved from … to …`).
    public static func isTagMoved(_ entry: SkillEntry) -> Bool {
        entry.update?.note.flatMap(VersionsModel.TagMove.init(note:)) != nil
    }

    /// The version an update would lock: from the row's `Health` when it carries one, else from `outdated`.
    public static func updateTarget(of entry: SkillEntry) -> String? {
        if case .updateAvailable(_, let to) = entry.health {
            return to
        }
        return entry.update?.available?.to
    }

    /// The mono text of the header's third line: the package name, or the adopt spec of a not managed row
    /// without its `github:` / `git:` prefix (`juliusbrussee/caveman` on Detail-States); nil when there is
    /// nothing to show.
    public static func packageText(of entry: SkillEntry) -> String? {
        if let package = entry.package {
            return package
        }
        guard case .notManaged(let adopt?) = entry.kind else { return nil }
        guard let colon = adopt.firstIndex(of: ":") else { return adopt }
        let spec = adopt[adopt.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return spec.isEmpty ? adopt : spec
    }
}
