import SkillcaskDomain
import SwiftUI

/// What a run that puts skills back from skills.lock asks before it starts: the detail header's Sync when it would
/// touch more than its own skill, and the Sync of the whole scope and Review Update's Update when they would
/// replace a skill changed on disk. Plain `install` and `update` both end by re-placing every locked skill whose
/// folder differs from the lock (`src/commands.rs` `materialize`) and keep no copy (Q15).
/// `DetailActions.syncQuestion`, `scopeSync(in:)` and `update(in:)` build it; the words are `DetailCopy`'s and
/// `ReviewUpdateCopy`'s.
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
    }

    public let run: Run
    /// Every locked skill the run puts back, the detail's own first for the header's Sync
    /// (`DetailActions.syncRestores`), else in list order (`ScopeSnapshot.syncRestores`).
    public let restores: [LockRestore]
    /// The packages that need sync, which Sync resolves before it installs (`DetailActions.syncResolved`); empty
    /// when skills.lock is installed as it is, and for Update, which leaves them to Sync.
    public let resolved: [String]

    public init(run: Run = .skillSync, restores: [LockRestore], resolved: [String]) {
        self.run = run
        self.restores = restores
        self.resolved = resolved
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

    public var title: String {
        switch run {
        case .skillSync: DetailCopy.syncQuestion
        case .scopeSync: DetailCopy.scopeSyncQuestion
        case .update: ReviewUpdateCopy.overwriteQuestion
        }
    }

    public var message: String {
        switch run {
        case .skillSync: DetailCopy.syncMessage(restores: restores, resolved: resolved)
        case .scopeSync: DetailCopy.syncMessage(restores: restores, resolved: resolved, wholeScope: true)
        case .update: ReviewUpdateCopy.overwriteMessage(restores)
        }
    }

    public var confirm: String {
        switch run {
        case .skillSync, .scopeSync: DetailCopy.syncConfirm
        case .update: ReviewUpdateCopy.overwriteConfirm
        }
    }

    /// The confirming button is destructive (Q15): edited files of a restored skill are replaced, or a package
    /// needs sync, whose skills `status` does not list, so an edit inside one cannot be ruled out.
    public var isDestructive: Bool { RestoreConfirmation.replacesFiles(restores) || !resolved.isEmpty }
}

/// The dialog of a `SyncQuestion`, wherever it is asked: its title, its message, its confirming button
/// (destructive when edits are replaced) and Cancel. Each place that asks owns what "asked" means and hands it in
/// as `isPresented`: the header's gate (`SyncConfirmation`), the window's presentation (`MainWindow`), the Review
/// Update sheet's store.
struct SyncQuestionDialog: ViewModifier {
    /// Nil while nothing is asked.
    let question: SyncQuestion?
    let isPresented: Binding<Bool>
    let onConfirm: () -> Void
    let onCancel: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(question?.title ?? "", isPresented: isPresented, titleVisibility: .visible) {
            Button(
                question?.confirm ?? DetailCopy.syncConfirm, role: question?.isDestructive == true ? .destructive : nil
            ) {
                onConfirm()
            }
            Button(SecurityCopy.cancel, role: .cancel) { onCancel() }
        } message: {
            Text(question?.message ?? "")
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
    let onConfirm: () -> Void

    func body(content: Content) -> some View {
        content
            .modifier(
                SyncQuestionDialog(
                    question: question, isPresented: isPresented,
                    onConfirm: {
                        if gate.confirm() {
                            onConfirm()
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
