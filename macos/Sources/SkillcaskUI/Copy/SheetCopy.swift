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
    /// Its first sentence. Invented.
    public static let refusedLead =
        "Nothing was changed: the command-line tool found skills that were edited after they were installed."
    /// Its warning. Invented, after `DetailCopy.syncReplacesNote` (Q15).
    public static let refusedNote =
        "Running again replaces the edited files with the version skills.lock pins. Your changes are not kept; copy "
        + "them first if you need them."
    /// The question's message: why nothing ran, the skills the CLI listed, then the warning. Invented.
    public static func refusedMessage(_ restores: [LockRestore]) -> String {
        let names = [refusedLead] + DetailCopy.restoreLines(restores)
        return [names.joined(separator: "\n"), refusedNote].joined(separator: "\n\n")
    }
    /// The question's confirming button. Invented.
    public static let refusedConfirm = "Replace and Run Again"
    /// The first line of a question asked about another scope than the one the window shows (the Retry of a failed
    /// run whose banner shows in every scope). Invented.
    public static func runsInScope(_ scope: String) -> String {
        "This runs in \(scope), not in the scope shown."
    }
}
