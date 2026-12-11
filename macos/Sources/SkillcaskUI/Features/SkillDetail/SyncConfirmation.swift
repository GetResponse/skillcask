import SkillcaskCore
import SkillcaskDomain
import SwiftUI

/// What a run that puts skills back from skills.lock asks before it starts: the detail header's Sync when it would
/// touch more than its own skill, and the Sync of the whole scope, Review Update's Update and the Retry of a failed
/// "Reinstall from lock" when they would replace a skill changed on disk. Plain `install` and `update` both end by re-placing every locked skill whose
/// folder differs from the lock (`src/commands.rs` `materialize`) and keep no copy (Q15).
/// `DetailActions.syncQuestion`, `scopeSync(in:)`, `update(in:)` and `restore(in:)` build it; the words are
/// `DetailCopy`'s, `ReviewUpdateCopy`'s and `SecurityCopy`'s.
public struct SyncQuestion: Hashable, Sendable {
    /// The run that asks, which decides the words.
    public enum Run: Hashable, Sendable {
        /// The detail header's Sync: asked when it touches more than the header's skill.
        case skillSync
        /// The Sync of the whole scope (the toolbar, the Scope menu, the Overview's Health card, the Retry of a
        /// failed Sync): asked when it replaces a skill changed on disk.
        case scopeSync
        /// Review Update's Update, for one package or Update All: asked when it replaces a skill changed on disk.
        case update
        /// The Security tab's "Reinstall from lock" and "Install from lock" (`install --frozen`): always asked,
        /// the tab's own skill first.
        case reinstall
        /// The Retry of a failed "Reinstall from lock", where no skill is "this one": asked when it replaces a
        /// skill changed on disk.
        case restore
        /// Review Update's Update with a CLI that leaves an edited skill of a package it does not update (D76,
        /// `Capabilities.Feature.force`): asked when it replaces an edited skill of a package it does update.
        case updateOwn
        /// Any run the CLI refused over skills edited in place (exit 6, D76): asked after the run, about the
        /// folders the CLI listed, and the yes runs it again.
        case refused
    }

    public let run: Run
    /// Every locked skill the run puts back, the detail's own first for the header's Sync
    /// (`DetailActions.syncRestores`) and the Security tab's restore (`SecurityContent.restores(of:in:)`), else in
    /// list order (`ScopeSnapshot.syncRestores`).
    public let restores: [LockRestore]
    /// The packages that need sync, which Sync resolves before it installs (`DetailActions.syncResolved`); empty
    /// when skills.lock is installed as it is, and for Update, which leaves them to Sync.
    public let resolved: [String]
    /// The name of the scope the run acts on, set only when that is not the scope the window shows (the Retry of
    /// another scope's failed run, `AppStore`): the message then says so first.
    public let scope: String?
    /// For `.refused`: the title of the run the CLI refused ("Syncing with skills.lock…"), which says what the
    /// yes runs again; nil when it is not known, and for every other question.
    public let refusedRun: String?
    /// For `.refused`: the CLI could not read the history of skills.lock (`ModifiedSkills.historyUnread`), so a
    /// listed skill may only be out of date, and the question says so.
    public let mayBeOutOfDate: Bool

    public init(
        run: Run = .skillSync, restores: [LockRestore], resolved: [String], scope: String? = nil,
        refusedRun: String? = nil, mayBeOutOfDate: Bool = false
    ) {
        self.run = run
        self.restores = restores
        self.resolved = resolved
        self.scope = scope
        self.refusedRun = refusedRun
        self.mayBeOutOfDate = mayBeOutOfDate
    }

    /// The same question, saying that it runs in `scope`.
    public func asked(in scope: String) -> SyncQuestion {
        SyncQuestion(
            run: run, restores: restores, resolved: resolved, scope: scope, refusedRun: refusedRun,
            mayBeOutOfDate: mayBeOutOfDate)
    }

    /// The skills the yes lets the run replace: the ones the question lists as changed on disk, and no other. They
    /// go to the CLI as `--force=<skill>,…` (D76), so a skill edited after the question was built is not replaced.
    public var forced: [String] {
        restores.filter { $0.reason == .changed }.map(\.skill)
    }

    /// The run replaces edited files of at least one of `restores`; when every restored skill is only missing, no
    /// edit is lost.
    public static func replacesFiles(_ restores: [LockRestore]) -> Bool {
        restores.contains { $0.reason == .changed }
    }

    /// What the detail header's Sync of `entry` asks, nil when it starts at once. `entry` is the row as the read
    /// in front of the run found it, nil when it is gone. While it is still not installed, the header's own
    /// question when Sync touches more than that skill (`DetailActions.syncQuestion`), with every skill changed
    /// on disk named in it; otherwise, and for a row that is installed by now or gone, the whole scope's rule
    /// (`scopeSync(in:)`), so an edit is never replaced unasked.
    public static func skillSync(of entry: SkillEntry?, in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        guard let entry, entry.state == .notInstalled else { return scopeSync(in: snapshot) }
        return DetailActions.syncQuestion(of: entry, in: snapshot) ?? scopeSync(in: snapshot)
    }

    /// What the Sync of the whole scope asks, nil when it starts at once: it asks only when a locked skill is
    /// known to be changed on disk, so a scope without local changes syncs as before. The skills of a package that
    /// needs sync are not known (`status` prints it as one row): such a package alone asks nothing here, and is
    /// named, with its warning, when the question is asked.
    public static func scopeSync(in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        let restores = snapshot?.syncRestores ?? []
        guard replacesFiles(restores) else { return nil }
        return SyncQuestion(run: .scopeSync, restores: restores, resolved: DetailActions.syncResolved(in: snapshot))
    }

    /// What Review Update's Update asks, nil when it starts at once: as `scopeSync(in:)`, it asks only when a
    /// locked skill is known to be changed on disk, in any package of the scope.
    ///
    /// `guarded`: the CLI leaves an edited skill whose package it does not update (D76,
    /// `Capabilities.Feature.force`). The question is then about the edited skills of `packages`, the ones the
    /// run updates, alone; an edit in a dependency the update also moves is asked about when the CLI refuses
    /// (`refused(_:)`).
    public static func update(
        in snapshot: ScopeSnapshot?, of packages: [String] = [], guarded: Bool = false
    ) -> SyncQuestion? {
        let restores = snapshot?.syncRestores ?? []
        guard guarded else {
            guard replacesFiles(restores) else { return nil }
            return SyncQuestion(run: .update, restores: restores, resolved: [])
        }
        let updated = Set(packages)
        let own = Set((snapshot?.entries ?? []).filter { $0.package.map(updated.contains) == true }.map(\.name))
        let edited = restores.filter { $0.reason == .changed && own.contains($0.skill) }
        guard !edited.isEmpty else { return nil }
        return SyncQuestion(run: .updateOwn, restores: edited, resolved: [])
    }

    /// What is asked after the CLI refused a run over `skills` (exit 6): whether to replace the folders that
    /// stopped it (`ModifiedSkills.replaced`) and run again. It lists every skill the new run replaces: first
    /// `confirmed`, the ones the refused run was already told it may replace (the yes to an earlier question
    /// stands), then the ones that stopped it. A folder the CLI lists because it left skills.lock is not named
    /// and not forced, so the run keeps it, as it does without the flag. `title` is the refused run's
    /// ("Syncing with skills.lock…").
    public static func refused(
        _ skills: ModifiedSkills, confirmed: [String] = [], rerunning title: String? = nil
    ) -> SyncQuestion {
        SyncQuestion(
            run: .refused,
            restores: ActionRunner.merged(confirmed, skills.replaced)
                .map { LockRestore(skill: $0, reason: .changed, message: "") },
            resolved: [], refusedRun: title, mayBeOutOfDate: skills.historyUnread)
    }

    /// What the Security tab's "Reinstall from lock" of `entry` asks, nil when it runs at once. `entry` is the row
    /// as the read in front of the run found it, nil when it is gone. While it still has something to restore, the
    /// tab's question, always (also when every skill is only missing), with its own skill first and every other
    /// skill `install --frozen` puts back (`SecurityContent.restores(of:in:)`). A row with nothing left to restore
    /// asks as the Retry does (`restore(in:)`): only when another skill is changed on disk.
    public static func reinstall(of entry: SkillEntry?, in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        let restores = entry.map { SecurityContent.restores(of: $0, in: snapshot) } ?? []
        guard !restores.isEmpty else { return restore(in: snapshot) }
        return SyncQuestion(run: .reinstall, restores: restores, resolved: [])
    }

    /// What the Retry of a failed "Reinstall from lock" asks, nil when it runs at once: `install --frozen` re-places
    /// the same skills as plain `install` (`ScopeSnapshot.syncRestores`: what `audit` names and what `status` alone
    /// does), and it asks only when one of them is changed on disk.
    public static func restore(in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        let restores = snapshot?.syncRestores ?? []
        guard replacesFiles(restores) else { return nil }
        return SyncQuestion(run: .restore, restores: restores, resolved: [])
    }

    public var title: String {
        switch run {
        case .skillSync: DetailCopy.syncQuestion
        case .scopeSync: DetailCopy.scopeSyncQuestion
        case .update, .updateOwn: ReviewUpdateCopy.overwriteQuestion
        case .reinstall, .restore: SecurityCopy.restoreQuestion(restores)
        case .refused: SheetCopy.refusedQuestion
        }
    }

    public var message: String {
        scope.map { SheetCopy.runsInScope($0) + "\n\n" + runMessage } ?? runMessage
    }

    /// What the run does and to which skills, without the scope.
    private var runMessage: String {
        switch run {
        case .skillSync: DetailCopy.syncMessage(restores: restores, resolved: resolved)
        case .scopeSync: DetailCopy.syncMessage(restores: restores, resolved: resolved, wholeScope: true)
        case .update: ReviewUpdateCopy.overwriteMessage(restores)
        case .reinstall: SecurityCopy.restoreMessage(restores)
        case .restore: SecurityCopy.retryRestoreMessage(restores)
        case .updateOwn: ReviewUpdateCopy.overwriteOwnMessage(restores)
        case .refused:
            SheetCopy.refusedMessage(restores, rerunning: refusedRun, mayBeOutOfDate: mayBeOutOfDate)
        }
    }

    public var confirm: String {
        switch run {
        case .skillSync, .scopeSync: DetailCopy.syncConfirm
        case .update, .updateOwn: ReviewUpdateCopy.overwriteConfirm
        case .reinstall, .restore: SecurityCopy.restoreConfirm(restores)
        case .refused: SheetCopy.refusedConfirm
        }
    }

    /// The confirming button is destructive (Q15): edited files of a restored skill are replaced, or a package
    /// needs sync, whose skills `status` does not list, so an edit inside one cannot be ruled out.
    public var isDestructive: Bool { Self.replacesFiles(restores) || !resolved.isEmpty }
}

/// The dialog of a `SyncQuestion`, wherever it is asked: its title, its message, its confirming button
/// (destructive when edits are replaced) and Cancel. Each place that asks owns what "asked" means and hands it in
/// as `isPresented`: the window's presentation (`SyncQuestionHost`) and the Review Update sheet's store. Both hold
/// the question from the moment it is asked until it is answered, so the dialog cannot show another list than the
/// one its yes is checked against; the dialog also keeps the question it opened with and hands it to `onConfirm`,
/// so the yes names what was asked even when `isPresented` was set back, and `question` cleared, before the
/// button's action ran.
struct SyncQuestionDialog: ViewModifier {
    /// Nil while nothing is asked.
    let question: SyncQuestion?
    let isPresented: Binding<Bool>
    /// The yes, with the question the dialog showed.
    let onConfirm: (SyncQuestion) -> Void
    let onCancel: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            question?.title ?? "", isPresented: isPresented, titleVisibility: .visible, presenting: question
        ) { asked in
            Button(asked.confirm, role: asked.isDestructive ? .destructive : nil) { onConfirm(asked) }
            Button(SecurityCopy.cancel, role: .cancel) { onCancel() }
        } message: { asked in
            Text(asked.message)
        }
    }
}

/// The question of a sheet's run that the CLI refused over skills edited in place (`SheetRun.question`, spec D76):
/// the yes runs the command again in the sheet, Cancel leaves the sheet as it was. On a background view, so it
/// shares no presenter with a dialog the sheet has itself (Review Update's question in front of Update).
struct RefusedRunQuestion: ViewModifier {
    let run: SheetRun
    /// The yes, for a sheet that follows its runs itself (`AddSkillVisit.confirmRefused`); nil runs
    /// `SheetRun.confirm(_:)`.
    var onConfirm: ((SyncQuestion) -> Void)?

    func body(content: Content) -> some View {
        content.background {
            Color.clear
                .modifier(
                    SyncQuestionDialog(
                        question: run.question,
                        isPresented: Binding(get: { run.question != nil }, set: { if !$0 { _ = run.closeQuestion() } }),
                        onConfirm: { question in
                            if let onConfirm {
                                onConfirm(question)
                            } else {
                                run.confirm(question)
                            }
                        }, onCancel: { run.cancelQuestion() }))
        }
    }
}
