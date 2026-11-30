import SkillcaskDomain
import SwiftUI

/// The confirmation in front of a run that puts skills back from skills.lock: the Security tab's "Reinstall from
/// lock" and "Install from lock", and the detail header's Sync when it would touch more than its own skill. The
/// run is scope-wide, so the question names every skill it restores (`SecurityCopy.restoreMessage`) and is
/// destructive when edited files are replaced (Q15: `install` keeps no copy). `onConfirm` runs only after the yes
/// to a question that was asked (`SecurityContent.ReinstallGate`).
struct RestoreConfirmation: ViewModifier {
    @Binding var gate: SecurityContent.ReinstallGate
    /// Every skill the run restores, the detail's own first.
    let restores: [LockRestore]
    /// One more paragraph under the message: what the run does besides restoring.
    var note: String?
    let onConfirm: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            SecurityCopy.restoreQuestion(restores), isPresented: isPresented, titleVisibility: .visible
        ) {
            Button(SecurityCopy.restoreConfirm(restores), role: Self.replacesFiles(restores) ? .destructive : nil) {
                if gate.confirm() {
                    onConfirm()
                }
            }
            Button(SecurityCopy.cancel, role: .cancel) { gate.cancel() }
        } message: {
            Text(Self.message(restores, note: note))
        }
    }

    /// The restore replaces edited files of at least one skill; when every restored skill is only missing, no edit
    /// is lost.
    nonisolated static func replacesFiles(_ restores: [LockRestore]) -> Bool {
        restores.contains { $0.reason == .changed }
    }

    /// The confirmation's message: the restore's, then `note`.
    nonisolated static func message(_ restores: [LockRestore], note: String?) -> String {
        [SecurityCopy.restoreMessage(restores), note].compactMap { $0 }.joined(separator: "\n\n")
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { gate.isAsking },
            set: { if !$0 { gate.cancel() } })
    }
}
