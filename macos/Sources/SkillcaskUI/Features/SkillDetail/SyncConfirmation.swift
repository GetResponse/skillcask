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

    public init(run: Run = .skillSync, restores: [LockRestore], resolved: [String], scope: String? = nil) {
        self.run = run
        self.restores = restores
        self.resolved = resolved
        self.scope = scope
    }

    /// The same question, saying that it runs in `scope`.
    public func asked(in scope: String) -> SyncQuestion {
        SyncQuestion(run: run, restores: restores, resolved: resolved, scope: scope)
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
    public static func update(in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        let restores = snapshot?.syncRestores ?? []
        guard replacesFiles(restores) else { return nil }
        return SyncQuestion(run: .update, restores: restores, resolved: [])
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
        case .update: ReviewUpdateCopy.overwriteQuestion
        case .reinstall, .restore: SecurityCopy.restoreQuestion(restores)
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
        }
    }

    public var confirm: String {
        switch run {
        case .skillSync, .scopeSync: DetailCopy.syncConfirm
        case .update: ReviewUpdateCopy.overwriteConfirm
        case .reinstall, .restore: SecurityCopy.restoreConfirm(restores)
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
