import SkillcaskDomain
import SwiftUI

/// What the detail header's Sync asks before it starts, when it would touch more than its own skill: plain
/// `install` for the whole scope. `DetailActions.syncQuestion` builds it; the words are `DetailCopy`'s.
public struct SyncQuestion: Hashable, Sendable {
    /// Every locked skill the run puts back, the detail's own first (`DetailActions.syncRestores`).
    public let restores: [LockRestore]
    /// The packages that need sync, which the run resolves before it installs (`DetailActions.syncResolved`);
    /// empty when skills.lock is installed as it is.
    public let resolved: [String]

    public init(restores: [LockRestore], resolved: [String]) {
        self.restores = restores
        self.resolved = resolved
    }

    public var title: String { DetailCopy.syncQuestion }
    public var message: String { DetailCopy.syncMessage(restores: restores, resolved: resolved) }
    public var confirm: String { DetailCopy.syncConfirm }
    /// The confirming button is destructive (Q15): edited files of a restored skill are replaced, or a package
    /// needs sync, whose skills `status` does not list, so an edit inside one cannot be ruled out.
    public var isDestructive: Bool { RestoreConfirmation.replacesFiles(restores) || !resolved.isEmpty }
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
        content.confirmationDialog(question?.title ?? "", isPresented: isPresented, titleVisibility: .visible) {
            Button(
                question?.confirm ?? DetailCopy.syncConfirm, role: question?.isDestructive == true ? .destructive : nil
            ) {
                if gate.confirm() {
                    onConfirm()
                }
            }
            Button(SecurityCopy.cancel, role: .cancel) { gate.cancel() }
        } message: {
            Text(question?.message ?? "")
        }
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
