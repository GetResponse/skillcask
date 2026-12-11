import Foundation
import SkillcaskDomain

/// The words every sheet shares (ReviewUpdate, AddSkill, Adopt-States boards): the footer's Cancel. A sheet's own
/// words live in its feature's copy file (`ReviewUpdateCopy`, `AddSkillCopy`, `AdoptCopy`, `RemoveCopy`).
public enum SheetCopy {
    /// The footer's cancel button: stops the run while one is in flight, else closes the sheet.
    public static let cancel = "Cancel"
    /// Why a sheet's command did not start: the app runs one command at a time (no board source).
    public static let anotherRunInFlight = "Another command is still running. Try again when it has finished."
    /// Why a Sync, an Update or a Retry did not start: the app reads the scope again before a run that may replace
    /// edited files, and that read failed, so it cannot tell whether a skill was edited (Q15). Invented.
    public static let localChangesNotChecked =
        "The skills could not be checked for local changes, so nothing was run. Try again."
    /// The toast when the banner's Retry was confirmed but the failed run it was asked about is no longer the last
    /// failure (another run ended meanwhile). Invented.
    public static let retryNoLongerApplies = "Nothing was run: the failed run was replaced by a newer one."
    /// The toast when a question could not be asked because another sheet came up while the scope was read (the
    /// onboarding or the app-update sheet). Invented.
    public static let couldNotAsk = "Nothing was run: another sheet is open. Close it and try again."
    /// The title of the question asked after the command-line tool refused a run over skills edited in place (exit
    /// 6, spec D76): an edit made after the app last read the scope, or a run nothing asked about. Invented.
    public static let refusedQuestion = "Replace edited files and run again?"
    /// Its first sentence, naming the run that stopped by its title without the ellipsis: `Syncing with skills.lock
    /// stopped before it changed anything: …`; `Nothing was changed: …` when the run is not known. Invented.
    public static func refusedLead(rerunning title: String?) -> String {
        let found = "the command-line tool found skills that were edited after they were installed."
        let run = (title ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "…. "))
        return run.isEmpty ? "Nothing was changed: \(found)" : "\(run) stopped before it changed anything: \(found)"
    }
    /// Its warning. Invented, after `DetailCopy.syncReplacesNote` (Q15).
    public static let refusedNote =
        "Running it again replaces the edited files with the version skills.lock pins. Your changes are not kept; "
        + "copy them first if you need them."
    /// Added when the CLI could not read the history of skills.lock (`ModifiedSkills.historyUnread`): it then
    /// lists a skill that is only an older version too. Invented.
    public static let refusedMayBeOutOfDate =
        "The git history of skills.lock could not be read, so a skill listed here may only be an older version "
        + "that was never edited."
    /// The question's message: which run stopped and why, the skills the new run replaces, the doubt about them
    /// when there is one, then the warning. Invented.
    public static func refusedMessage(
        _ restores: [LockRestore], rerunning title: String? = nil, mayBeOutOfDate: Bool = false
    ) -> String {
        let names = [refusedLead(rerunning: title)] + DetailCopy.restoreLines(restores)
        let parts = [names.joined(separator: "\n")] + (mayBeOutOfDate ? [refusedMayBeOutOfDate] : []) + [refusedNote]
        return parts.joined(separator: "\n\n")
    }
    /// The action of an Adopt All row the CLI refused over edited skills: the batch asks nothing, so adopting the
    /// row again fails the same way; adopted on its own (the row's own sheet), it gets the question. Invented.
    public static let refusedBatchAction =
        "Adopt this skill on its own: the app then asks before it replaces the edited files."
    /// The question's confirming button. Invented.
    public static let refusedConfirm = "Replace and Run Again"
    /// The first line of a question asked about another scope than the one the window shows (the Retry of a failed
    /// run whose banner shows in every scope). Invented.
    public static func runsInScope(_ scope: String) -> String {
        "This runs in \(scope), not in the scope shown."
    }
}
