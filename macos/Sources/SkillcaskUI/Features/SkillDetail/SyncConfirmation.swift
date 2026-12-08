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
        /// The Retry of a failed "Reinstall from lock" (`install --frozen`), whose first click the Security tab
        /// asked about (`RestoreConfirmation`): asked again when it replaces a skill changed on disk.
        case restore
    }

    public let run: Run
    /// Every locked skill the run puts back, the detail's own first for the header's Sync
    /// (`DetailActions.syncRestores`), else in list order (`ScopeSnapshot.syncRestores`).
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

    /// Whether a yes to this question is also a yes to `other`: every skill `other` names as changed on disk and
    /// every package it names as needing sync is named here too. `AppStore.sync(_:runner:confirmed:)` asks again
    /// only when the scope, read after the yes, holds an edit this question did not show.
    public func covers(_ other: SyncQuestion) -> Bool {
        let edited = Set(restores.filter { $0.reason == .changed }.map(\.skill))
        let named = other.restores.allSatisfy { $0.reason != .changed || edited.contains($0.skill) }
        return named && Set(other.resolved).isSubset(of: resolved)
    }

    /// What the Sync of the whole scope asks, nil when it starts at once: it asks only when a locked skill is
    /// known to be changed on disk, so a scope without local changes syncs as before. The skills of a package that
    /// needs sync are not known (`status` prints it as one row): such a package alone asks nothing here, and is
    /// named, with its warning, when the question is asked.
    public static func scopeSync(in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        let restores = snapshot?.syncRestores ?? []
        guard RestoreConfirmation.replacesFiles(restores) else { return nil }
        return SyncQuestion(run: .scopeSync, restores: restores, resolved: DetailActions.syncResolved(in: snapshot))
    }

    /// What Review Update's Update asks, nil when it starts at once: as `scopeSync(in:)`, it asks only when a
    /// locked skill is known to be changed on disk, in any package of the scope.
    public static func update(in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        let restores = snapshot?.syncRestores ?? []
        guard RestoreConfirmation.replacesFiles(restores) else { return nil }
        return SyncQuestion(run: .update, restores: restores, resolved: [])
    }

    /// What the Retry of a failed "Reinstall from lock" asks, nil when it runs at once: `install --frozen` re-places
    /// the same skills as plain `install` (`ScopeSnapshot.syncRestores`: what `audit` names and what `status` alone
    /// does), and it asks only when one of them is changed on disk.
    public static func restore(in snapshot: ScopeSnapshot?) -> SyncQuestion? {
        let restores = snapshot?.syncRestores ?? []
        guard RestoreConfirmation.replacesFiles(restores) else { return nil }
        return SyncQuestion(run: .restore, restores: restores, resolved: [])
    }

    public var title: String {
        switch run {
        case .skillSync: DetailCopy.syncQuestion
        case .scopeSync: DetailCopy.scopeSyncQuestion
        case .update: ReviewUpdateCopy.overwriteQuestion
        case .restore: SecurityCopy.restoreQuestion(restores)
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
        case .restore: SecurityCopy.retryRestoreMessage(restores)
        }
    }

    public var confirm: String {
        switch run {
        case .skillSync, .scopeSync: DetailCopy.syncConfirm
        case .update: ReviewUpdateCopy.overwriteConfirm
        case .restore: SecurityCopy.restoreConfirm(restores)
        }
    }

    /// The confirming button is destructive (Q15): edited files of a restored skill are replaced, or a package
    /// needs sync, whose skills `status` does not list, so an edit inside one cannot be ruled out.
    public var isDestructive: Bool { RestoreConfirmation.replacesFiles(restores) || !resolved.isEmpty }
}

/// The dialog of a `SyncQuestion`, wherever it is asked: its title, its message, its confirming button
/// (destructive when edits are replaced) and Cancel. Each place that asks owns what "asked" means and hands it in
/// as `isPresented`: the header's gate (`SyncConfirmation`), the window's presentation (`MainWindow`), the Review
/// Update sheet's store. The dialog keeps the question it opened with and hands it to `onConfirm`, so the yes
/// names what was asked even when `isPresented` was set back, and `question` cleared, before the button's action
/// ran.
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

/// The confirmation in front of the detail header's Sync: it names the skills the run restores and the packages
/// that need sync, and claims the pinned version only when the lock is not rewritten. `onConfirm` runs only after
/// the yes to a question that was asked (`SecurityContent.ReinstallGate`). The question is dropped, not kept for
/// the next button, when its button leaves the header (a refresh shows the skill installed) or stops asking.
struct SyncConfirmation: ViewModifier {
    @Binding var gate: SecurityContent.ReinstallGate
    /// Nil while Sync would start at once: nothing is asked.
    let question: SyncQuestion?
    /// The yes, with the question that was shown.
    let onConfirm: (SyncQuestion) -> Void

    func body(content: Content) -> some View {
        content
            .modifier(
                SyncQuestionDialog(
                    question: question, isPresented: isPresented,
                    onConfirm: { asked in
                        if gate.confirm() {
                            onConfirm(asked)
                        }
                    }, onCancel: { gate.cancel() })
            )
            .onChange(of: question == nil) {
                if question == nil {
                    gate.cancel()
                }
            }
            .onDisappear { gate.cancel() }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { gate.isAsking && question != nil },
            set: { if !$0 { gate.cancel() } })
    }
}
