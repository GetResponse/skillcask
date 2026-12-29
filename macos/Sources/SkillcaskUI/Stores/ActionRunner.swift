import Foundation
import Observation
import SkillcaskCore
import SkillcaskDomain

/// Runs the commands that change or check a scope: mutations through `MutationQueue` so one runs at a
/// time per scope, `doctor` without `--fix` directly. While a command runs, `current` carries its live transcript
/// and a cancel; when it ends, an `ActivityEntry` is appended (S15), `outcome` becomes the toast or the failure
/// banner (S11), and the scope's store runs its targeted refresh.
///
/// Wired here: `sync` (`install`), `check` (`doctor`), `repair` (`doctor --fix`), `restoreFromLock`
/// (`install --frozen`). Add, update, remove and adopt run from their sheets through `SheetRun`, which calls
/// `run(_:title:outcome:in:from:)` with `.sheet`: the same bookkeeping applies, but the progress and a failure stay
/// in the sheet (S11) instead of the list header and banner. Add Skill stays open after an add, so its runs set no
/// toast; the sheet leaves one through `announce(_:emphasis:id:)` when it closes (`AddSkillVisit`).
@MainActor @Observable public final class ActionRunner {
    /// Where a run was started, which decides where its progress and failure show (S11): the list header and the
    /// banner for the toolbar, menus and Overview; inside the sheet for a sheet's run.
    public enum Origin: Hashable, Sendable {
        case window
        case sheet
    }

    /// How a run ended, for the one that started it (`SheetRun`).
    public enum RunEnd: Hashable, Sendable {
        case succeeded
        /// The failure as the banner would word it, `Cancelled.` included.
        case failed(UserMessage)
    }

    /// A command in flight: what the list header and the Activity drawer show.
    public struct RunningAction: Identifiable {
        public let id: UUID
        /// "Syncing…", from `ActionCopy`.
        public let title: String
        public let scope: Scope
        /// `skillcask install`, for the Activity drawer.
        public let command: String
        public let startedAt: Date
        /// `.sheet`: the list header leaves the progress to the sheet.
        public let origin: Origin
        public fileprivate(set) var lines: [OutputLine] = []
        /// Lines dropped from the front of `lines` to keep a long run within `ActivityEntry.transcriptLimit`.
        public fileprivate(set) var omittedLines = 0
        /// `ScopeStore.tokenGeneration` when the command started, after the wait for its turn in the queue.
        fileprivate var tokenGeneration = 0
        fileprivate let task: Task<RunEnd, Never>?

        /// Terminates the child (SIGTERM, then SIGKILL after the grace period); the outcome reads `Cancelled.`
        public func cancel() {
            task?.cancel()
        }
    }

    /// What the window shows when a run ends: the toast at the bottom of the list column, or the banner at its top.
    public enum Outcome: Identifiable, Hashable, Sendable {
        case toast(ToastMessage)
        case banner(UserMessage, id: UUID)

        public var id: UUID {
            switch self {
            case .toast(let message): message.id
            case .banner(_, let id): id
            }
        }
    }

    private let queue: MutationQueue

    // MARK: - State

    public private(set) var current: RunningAction?
    /// The read of a scope in front of a run that may replace edited files (`beginReading(in:)`); nil while none
    /// is in flight. It counts as a run in flight (`isRunning`), so nothing else starts and no sheet that would
    /// run something opens during it, but it is no `current`: it has no transcript, no Cancel and no Activity row.
    public private(set) var reading: Reading?

    /// A read in front of a run, and the scope it reads.
    public struct Reading: Hashable, Sendable {
        let id: UUID
        public let scope: Scope
    }
    /// This session's finished runs, newest first, at most `ActivityEntry.limit` (S15). Nothing is written to disk.
    public private(set) var activity: [ActivityEntry] = []
    /// Every run recorded this session, also the ones `activity` no longer keeps (the drawer's header count).
    public private(set) var sessionRunCount = 0
    /// The success toast at the bottom of the list column, bindable for `View.toast`, which clears it after 4 s.
    public var toast: ToastMessage?
    /// The failure banner at the top of the list column, if the last failed run left one.
    public private(set) var banner: UserMessage?
    /// The run `banner` reports, for its Details link.
    public private(set) var bannerID: UUID?
    /// The run whose transcript the Activity drawer should show: set by the toast's "Show details" and the banner's
    /// Details (`showDetails(of:)`). The drawer consumes it (`consumeDetailsRequest()`), which opens Activity there.
    public var detailsRequest: UUID?

    // MARK: - Activity drawer (S15)

    /// Whether the Activity drawer shows under the list. Hidden at launch; ⌥⌘L (View › Activity), the toolbar's ⋯,
    /// Settings › Advanced and the Details of a toast or banner open it, nothing else does. Session only.
    public var isActivityShown = false
    /// The run the drawer scrolls to once it is on screen, set by `consumeDetailsRequest()`; the drawer clears it.
    public private(set) var activityFocus: UUID?
    /// The rows showing their transcript: the ones the user expanded and the one Details asked for.
    public private(set) var expandedActivity: Set<UUID> = []

    /// The last run that ended in a failure banner, so Retry can run it again (never automatically).
    private struct FailedRun {
        let command: Invocation.Command
        let title: String
        let failure: String?
        /// The toast text, from the scope name and the transcript (`run`'s `report`, else its `outcome`).
        let report: @Sendable (String, [OutputLine]) -> String
        /// Whether the first run toasted; Retry ends the same way.
        let announce: Bool
        /// The toast's semibold parts.
        let emphasis: [String]
        /// The toast's tone, from the transcript (`run`'s `tone`).
        let tone: Tone?
        weak var store: ScopeStore?
        /// The edited skills the run was told it may replace (`--force=`), which a Retry is told again.
        var force: [String] = []
        /// Set when the run ended in an integrity failure: `retry()` refuses it.
        var isIntegrity = false
        /// Set when the CLI refused the run over skills edited in place (exit 6, D76): the list it printed, and
        /// the failure as a banner would word it. No banner is shown for it; see `refusedRun`.
        var refusal: (skills: ModifiedSkills, message: UserMessage, id: UUID, asked: Bool)?
    }

    @ObservationIgnored private var failedRun: FailedRun?

    public init(queue: MutationQueue) {
        self.queue = queue
    }

    /// The toast or banner of the last finished run (Running board: one toast at a time, one banner at a time).
    /// A toast replaces the banner, except an integrity banner, which stays until dismissed and can show beside the
    /// toast (Running board "Integrity failure (exit 4) and a success toast"); a banner replaces both. Reading it
    /// gives the toast when both show. Setting nil clears both.
    public var outcome: Outcome? {
        get {
            if let toast { return .toast(toast) }
            if let banner, let bannerID { return .banner(banner, id: bannerID) }
            return nil
        }
        set {
            switch newValue {
            case .toast(let message):
                toast = message
                if banner?.isIntegrity != true {
                    banner = nil
                    bannerID = nil
                }
            case .banner(let message, let id):
                banner = message
                bannerID = id
                toast = nil
            case nil:
                toast = nil
                banner = nil
                bannerID = nil
            }
        }
    }

    /// Asks the Activity drawer for run `id` (the toast's "Show details", the banner's Details).
    public func showDetails(of id: UUID) {
        detailsRequest = id
    }

    /// Opens Activity for the pending `detailsRequest` and clears it: a run of `activity` is expanded and becomes
    /// the scroll target; an id that names no run (a batch's summary toast) opens the drawer without scrolling.
    public func consumeDetailsRequest() {
        guard let id = detailsRequest else { return }
        detailsRequest = nil
        isActivityShown = true
        guard activity.contains(where: { $0.id == id }) else {
            activityFocus = nil
            return
        }
        expandedActivity.insert(id)
        activityFocus = id
    }

    /// The drawer scrolled to `activityFocus`.
    public func clearActivityFocus() {
        activityFocus = nil
    }

    /// ⌥⌘L, View › Activity, the toolbar's Show Activity, the drawer's close button.
    public func toggleActivity() {
        isActivityShown.toggle()
    }

    /// Expands or collapses the transcript of run `id`.
    public func toggleExpanded(_ id: UUID) {
        if expandedActivity.contains(id) {
            expandedActivity.remove(id)
        } else {
            expandedActivity.insert(id)
        }
    }

    /// Dismisses the banner; an integrity failure stays until this is called (Running board).
    public func dismissBanner() {
        banner = nil
        bannerID = nil
    }

    /// Re-runs the last action that failed (same command, title and outcome, in the same scope) and clears its
    /// banner. Only the user's Retry calls it: nothing is retried automatically, and the banner offers Retry for
    /// network failures alone (`FailureBanner.showsRetry`). An integrity failure is never re-run, even if
    /// something calls this anyway: the failed run stays recorded but marked, and the call returns nil. It also
    /// returns nil when nothing has failed since the last success, when the scope's store is gone, or while another
    /// run is in flight; otherwise it returns the new run's task.
    ///
    /// `force` names the edited skills the new run may replace (`--force=`): what a question listed just before
    /// (`AppStore.retry(runner:)`, `retryReplacing(_:)`). Without one it is nothing, also when the failed run was
    /// given names: that yes is as old as the failed run, and a skill edited since would be replaced unasked. The
    /// CLI then refuses the new run over whatever is still edited, and that refusal is asked about
    /// (`refusedRun`).
    @discardableResult public func retry(force: [String] = []) -> Task<Void, Never>? {
        // A refused run is run again only by the yes to its question (`retryReplacing(_:)`, which answers it first).
        guard let failedRun, !failedRun.isIntegrity, failedRun.refusal == nil, let store = failedRun.store, !isRunning
        else { return nil }
        // The failed run's own banner goes with its toast. An integrity banner is another run's here (this one is
        // not an integrity failure) and stays until dismissed: a refused run leaves it up beside its question.
        toast = nil
        if banner?.isIntegrity != true {
            dismissBanner()
        }
        return Task {
            await run(
                failedRun.command, title: failedRun.title, failure: failedRun.failure, outcome: { _ in "" },
                report: failedRun.report, emphasis: failedRun.emphasis, tone: failedRun.tone, in: store,
                announce: failedRun.announce, force: force)
        }
    }

    // MARK: - A run refused over edited skills (D76)

    /// Counts the window runs the CLI refused over edited skills. Observed, unlike `refusedRun`: the window asks
    /// about a refused run whoever started it (`SyncQuestionHost`).
    public private(set) var refusalCount = 0

    /// The window's last run when the CLI refused it over skills edited in place (exit 6): its scope's store and
    /// the list the CLI printed. Such a run leaves no banner: `AppStore.askRefused(runner:)` asks whether to
    /// replace them, and the yes runs it again (`retryReplacing(_:)`). Nil for any other end, while a run is in
    /// flight and once the store is gone.
    public var refusedRun: RefusedRun? {
        guard let failedRun, let refusal = failedRun.refusal, let store = failedRun.store, current == nil
        else { return nil }
        return RefusedRun(
            store: store, skills: refusal.skills, force: failedRun.force, title: failedRun.title,
            asked: refusal.asked)
    }

    /// The question about `refusedRun` is up (`AppStore.askRefused(runner:)`): it is asked once. When its dialog
    /// goes without a button's action (a dismissal from code), the refusal stays as it is: asked, so never asked
    /// again; no banner and no Retry (`retry(force:)`, `failedSync`, `failedRestore`); answered only by the yes
    /// of that very question; and gone when the next window run starts. No timing decides any of it.
    public func markRefusalAsked() {
        failedRun?.refusal?.asked = true
    }

    /// The question about `refusedRun` left the screen: a toast says that the run changed nothing and why, with
    /// Details on its Activity row, so a dialog that went without a button's action does not end the run without
    /// a word. The refusal stays inert as above. A button's action that comes after takes the toast down again:
    /// the yes when its run starts (`retry(force:)`), the no in `dropRefusal()`. Nothing when no asked refusal
    /// waits, which is the case once a button has answered.
    public func sayRefusalUnanswered() {
        guard let refusal = failedRun?.refusal, refusal.asked, current == nil else { return }
        toast = ToastMessage(id: refusal.id, text: refusal.message.reason ?? refusal.message.title, tone: .warning)
    }

    /// A window run the CLI refused over skills edited in place.
    public struct RefusedRun {
        public let store: ScopeStore
        /// The list the CLI printed.
        public let skills: ModifiedSkills
        /// The edited skills the refused run was already told it may replace.
        public let force: [String]
        /// The run's title ("Syncing with skills.lock…"), which says what runs again.
        public let title: String
        /// Its question was put up already (`markRefusalAsked()`).
        public let asked: Bool

        /// Every skill the run replaces when it is run again after a yes: the ones it was told before, then the
        /// ones that stopped it. The question lists exactly these (`SyncQuestion.refused`).
        public var replaces: [String] {
            ActionRunner.merged(force, skills.replaced)
        }
    }

    /// The yes to the question about `refusedRun`: the same command again, told that it may replace `skills`
    /// (`RefusedRun.replaces`, as the question listed them). The refusal is answered from here on, before the new
    /// run's task starts: nothing can ask about it again. Nil when no refused run waits or another run is in
    /// flight.
    @discardableResult public func retryReplacing(_ skills: [String]) -> Task<Void, Never>? {
        guard let failedRun, failedRun.refusal != nil, !isRunning else { return nil }
        self.failedRun?.refusal = nil
        return retry(force: Self.merged(failedRun.force, skills))
    }

    /// `force` as a run of `store`'s scope sends it: nothing to a CLI without `--force`, which replaces edited
    /// skills unasked. The one place that decides, for the window's runs and the sheets' alike.
    static func sent(_ force: [String], in store: ScopeStore) -> [String] {
        store.capabilities.supports(.force) ? force : []
    }

    /// Sync or "Reinstall from lock": the runs after which "then Sync" names what the user just ran.
    nonisolated static func isInstall(_ command: Invocation.Command) -> Bool {
        if case .install = command { true } else { false }
    }

    /// `names` after `force`, each name once, in order.
    nonisolated static func merged(_ force: [String], _ names: [String]) -> [String] {
        var seen: Set<String> = []
        return (force + names).filter { seen.insert($0).inserted }
    }

    /// The no to that question: the refused run is forgotten, and nothing is reported as a failure.
    public func dropRefusal() {
        if let refusal = failedRun?.refusal {
            if toast?.id == refusal.id {
                toast = nil
            }
            failedRun = nil
        }
    }

    /// The question could not be asked (another sheet is up, the scope left the sidebar): the refusal becomes the
    /// failure banner it would otherwise have been, so the run does not end without a word.
    public func reportRefusal() {
        guard let refusal = failedRun?.refusal else { return }
        failedRun?.refusal = nil
        outcome = .banner(refusal.message, id: refusal.id)
    }

    /// The scope store of the failed run when `retry()` would run Sync (plain `install`) again; nil for any other
    /// failed run and when `retry()` would refuse. `AppStore.retry(runner:)` asks before such a Retry replaces a
    /// skill changed on disk, as it does before a new Sync.
    public var failedSync: ScopeStore? {
        failedInstall(frozen: false)
    }

    /// The same for a failed "Reinstall from lock" (`install --frozen`).
    public var failedRestore: ScopeStore? {
        failedInstall(frozen: true)
    }

    private func failedInstall(frozen: Bool) -> ScopeStore? {
        // Not a refused run: its question is its only way on (`refusedRun`).
        guard let failedRun, !failedRun.isIntegrity, failedRun.refusal == nil,
            failedRun.command == .install(frozen: frozen), current == nil
        else { return nil }
        return failedRun.store
    }

    /// Previews: shows `title` as a run in flight in `scope`, with no child process behind it.
    func preloadRunning(
        title: String, in scope: Scope, from origin: Origin = .window, startedAt: Date = Date(),
        lines: [OutputLine] = [], command: String = ""
    ) {
        current = RunningAction(
            id: UUID(), title: title, scope: scope, command: command, startedAt: startedAt, origin: origin,
            lines: lines, task: nil)
    }

    /// Previews: this session's finished runs, newest first, with `expanded` showing their transcripts.
    func preloadActivity(_ entries: [ActivityEntry], expanded: Set<UUID> = [], shown: Bool = true) {
        activity = Array(entries.prefix(ActivityEntry.limit))
        sessionRunCount = entries.count
        expandedActivity = expanded
        isActivityShown = shown
    }

    // MARK: - Derived

    /// Whether any run is in flight, or the read in front of one (`reading`). One run at a time in the whole app
    /// (`run` refuses a second while this is true), so every scope's toolbar, menu and Overview actions that start
    /// a run or open a mutating sheet (Add Skill… included, through `ToolbarRules.canAddSkill`) are disabled while
    /// it is true.
    public var isRunning: Bool {
        current != nil || reading != nil
    }

    /// Marks the read of `scope` in front of a run as in flight, so that nothing else starts until
    /// `endReading(_:)`; nil, and nothing changes, while a run or another read is in flight. Whoever begins it
    /// ends it before it starts the run the read was for.
    func beginReading(in scope: Scope) -> Reading? {
        guard !isRunning else { return nil }
        let reading = Reading(id: UUID(), scope: scope)
        self.reading = reading
        return reading
    }

    /// Ends `reading` if it is still the one in flight.
    func endReading(_ reading: Reading) {
        if self.reading == reading {
            self.reading = nil
        }
    }

    // MARK: - Actions

    /// The three runs the toolbar, the Overview and the Scope menu start.
    public enum Action: Hashable, Sendable {
        case sync
        case check
        case repair
        /// Set Up = `init`: creates skills.toml and links the agents found (Overview-States "Folder without
        /// skills.toml").
        case setUp
        /// Reinstall from lock = `install --frozen` (Security tab): re-places every locked skill whose folder does
        /// not match skills.lock and never rewrites the lock (`src/commands.rs` `install`, `materialize`).
        case restoreFromLock
    }

    /// Starts `action` from a button: the runner owns the task, the view calls one line. The task ends with the run
    /// and its refresh; only a caller that waits for it (a test) keeps it.
    /// `force` names the edited skills a Sync or a "Reinstall from lock" may replace (`--force=`), the ones the
    /// question in front of it listed; the other actions replace nothing.
    @discardableResult public func start(
        _ action: Action, in store: ScopeStore, force: [String] = []
    ) -> Task<Void, Never> {
        Task {
            switch action {
            case .sync: await sync(in: store, force: force)
            case .check: await check(in: store)
            case .repair: await repair(in: store)
            case .setUp: await setUp(in: store)
            case .restoreFromLock: await restoreFromLock(in: store, force: force)
            }
        }
    }

    /// Sync = plain `install`. Where skills.toml and skills.lock agree it installs what the lock pins
    /// (at most `fill_new_keys` adds keys an old lock lacks, never another version): "Syncing with skills.lock…",
    /// and the toast counts the CLI's `installed <skill> (<package> <version>)` lines (`src/commands.rs`
    /// `materialize`): "Synced api · 1 skill installed" (Flow-F5). Where a row needs sync (skills.toml and the lock
    /// disagree, `syncResolves`), the same `install` resolves skills.toml and rewrites the lock first
    /// (`src/commands.rs` `install`: `settle_deps`, `settle_and_save`), so the title and toast say that instead.
    /// Not `install --frozen` for the agreeing case: on a snapshot older than a skills.toml edit it would fail
    /// where Sync used to work.
    public func sync(in store: ScopeStore, force: [String] = []) async {
        let resolves = Self.syncResolves(store.snapshot)
        await run(
            .install(frozen: false), title: resolves ? ActionCopy.resolving : ActionCopy.syncing,
            failure: ActionCopy.couldNotSync, outcome: ActionCopy.synced,
            report: { scope, transcript in
                let installed = MutationReport(verbLines: Self.stdout(of: transcript)).installed.count
                return resolves
                    ? ActionCopy.resolved(scope, installed: installed) : ActionCopy.synced(scope, installed: installed)
            },
            in: store, force: force)
    }

    /// A row's skills.toml entry and skills.lock disagree (`Health.needsSync`: drift, not in the lock, not in the
    /// manifest), so `install` resolves and writes the lock before it installs.
    public nonisolated static func syncResolves(_ snapshot: ScopeSnapshot?) -> Bool {
        (snapshot?.entries ?? []).contains { if case .needsSync = $0.health { true } else { false } }
    }

    /// A finished run's stdout as lines, uncapped: from the result's bytes, else (a client that only streamed) the
    /// streamed stdout lines.
    nonisolated static func stdoutLines(of run: RunResult, streamed: [OutputLine]) -> [OutputLine] {
        guard !run.stdout.isEmpty else {
            return streamed.filter { if case .stdout = $0 { true } else { false } }
        }
        return run.stdoutText.split(separator: "\n", omittingEmptySubsequences: false).map { .stdout(String($0)) }
    }

    /// A finished run's whole output for its toast: stdout as `stdoutLines(of:streamed:)`, then stderr from the
    /// result (else the streamed stderr lines). Uncapped, unlike the live transcript, so a long run's toast still
    /// counts every line; the order between the two streams is not kept (the reports read one kind each).
    nonisolated static func outputLines(of run: RunResult, streamed: [OutputLine]) -> [OutputLine] {
        let stderr: [OutputLine] =
            run.stderr.isEmpty
            ? streamed.filter { if case .stderr = $0 { true } else { false } }
            : run.stderr.split(separator: "\n").map { .stderr(String($0)) }
        return stdoutLines(of: run, streamed: streamed) + stderr
    }

    /// The stdout lines of a transcript, joined, for `MutationReport(verbLines:)`.
    nonisolated static func stdout(of transcript: [OutputLine]) -> String {
        transcript.compactMap { line -> String? in
            if case .stdout(let text) = line { text } else { nil }
        }
        .joined(separator: "\n")
    }

    /// Check = `doctor` without `--fix`: reports, changes nothing.
    public func check(in store: ScopeStore) async {
        await run(
            .doctor(fix: false), title: ActionCopy.checking, failure: ActionCopy.couldNotCheck,
            outcome: ActionCopy.checked,
            in: store)
    }

    /// Repair = `doctor --fix --json`: links, the git index and the gitignore block; downloads nothing. With
    /// problems left the CLI prints `ok: false` and exits 1 (`src/commands.rs` `doctor`): the toast says how many
    /// it fixed and how many are left, in the warning tone.
    public func repair(in store: ScopeStore) async {
        await run(
            .doctor(fix: true), title: ActionCopy.repairing, failure: ActionCopy.couldNotRepair,
            outcome: ActionCopy.repaired,
            report: { scope, transcript in
                guard let document = Self.doctorDocument(in: transcript), !document.ok else {
                    return ActionCopy.repaired(scope)
                }
                return ActionCopy.repaired(scope, fixed: document.fixed.count, left: document.problems.count)
            },
            tone: { transcript in Self.doctorDocument(in: transcript)?.ok == false ? .warning : .success },
            in: store)
    }

    /// The `doctor --json` document on a transcript's stdout (one line, `print_json`).
    nonisolated static func doctorDocument(in transcript: [OutputLine]) -> DoctorDocument? {
        try? JSONDecoder().decode(DoctorDocument.self, from: Data(stdout(of: transcript).utf8))
    }

    /// Set Up = `init`: writes skills.toml in the scope's folder; downloads nothing.
    public func setUp(in store: ScopeStore) async {
        await run(
            .initialize, title: ActionCopy.settingUp, failure: ActionCopy.couldNotSetUp, outcome: ActionCopy.setUp,
            in: store)
    }

    /// Reinstall from lock = `install --frozen`: puts back the locked files of every skill whose folder differs
    /// from skills.lock or is missing; fails, changing nothing, when the lock is out of date with skills.toml.
    public func restoreFromLock(in store: ScopeStore, force: [String] = []) async {
        await run(
            .install(frozen: true), title: ActionCopy.restoring, failure: ActionCopy.couldNotRestore,
            outcome: ActionCopy.restored,
            in: store, force: force)
    }

    /// Runs `command` in `store`'s scope with a live transcript, records it, shows its outcome and asks the store
    /// for its targeted refresh. One run at a time in the whole app: a second call while `current` is set does
    /// nothing and returns nil, because the toolbar is disabled meanwhile. Success is a toast unless `announce` is
    /// false (a batch item: the batch shows one summary through `announce(_:)`; an add of the Add Skill sheet: the
    /// sheet stays open and toasts when it closes); a failure is the banner for
    /// `.window` and only the returned `.failed` for `.sheet`, which shows it in place. A sheet's run never touches
    /// the window's banner or its Retry. Cancelling the calling task cancels the run. `failure` is the failure's
    /// title as Copy words it ("Couldn’t sync."); nil falls back to `OutcomeCopy.couldNot(title)` (that reads
    /// "Couldn’t Syncing…." for a progressive title, so every caller should pass one).
    ///
    /// The returned value arrives after the scope's refresh. `onEnd` gets the same end, and the run's id (its
    /// `ActivityEntry`), as soon as the run is recorded and its toast set, before that refresh: a sheet that closes
    /// on success closes there, so the toast shows while the list header carries the refresh (S11). Not called for a
    /// refused run.
    /// `emphasis` are the toast's semibold parts (the skill names). `onStdout` gets the stdout of a run that
    /// exited 0, whole, from the run's result (the live transcript keeps only its last
    /// `ActivityEntry.transcriptLimit` lines), just before `onEnd`.
    ///
    /// `force` names the skills edited in place that the command may replace (`--force=<skill>,…`, D76): the ones
    /// a question listed and the user said yes to, never all. It is sent only to a CLI known to have the flag
    /// (`Capabilities.Feature.force`); an older one replaces edited skills unasked, as the question said. When
    /// the CLI refuses a run over edited skills all the same (exit 6: an edit after the question's read, or a
    /// run nothing asked about), a `.window` run leaves no banner but `refusedRun`, and a `.sheet` run its
    /// `.failed` as ever, which `SheetRun` turns into its question.
    @discardableResult public func run(
        _ command: Invocation.Command, title: String, failure: String? = nil,
        outcome outcomeText: @escaping @Sendable (String) -> String,
        report: (@Sendable (_ scope: String, _ transcript: [OutputLine]) -> String)? = nil, emphasis: [String] = [],
        tone: Tone? = nil,
        in store: ScopeStore,
        from origin: Origin = .window,
        announce: Bool = true, force: [String] = [],
        onEnd: (@MainActor @Sendable (RunEnd, UUID) -> Void)? = nil,
        onStdout: (@MainActor @Sendable (_ stdout: [OutputLine]) -> Void)? = nil
    ) async -> RunEnd? {
        guard !isRunning else { return nil }
        let failureTitle = failure ?? OutcomeCopy.couldNot(title)
        let report: @Sendable (String, [OutputLine]) -> String = report ?? { scope, _ in outcomeText(scope) }
        let force = Self.sent(force, in: store)
        if origin == .window {
            failedRun = FailedRun(
                command: command, title: title, failure: failure, report: report, announce: announce,
                emphasis: emphasis, tone: tone, store: store, force: force)
        }
        let invocation: Invocation
        do {
            invocation = try Invocation(command, in: store.scope, capabilities: store.capabilities, force: force)
        } catch {
            let id = UUID()
            let end = finish(
                id: id, title: title, failure: failureTitle, command: ActionCopy.unbuilt, startedAt: Date(),
                duration: .zero, status: nil, error: error, transcript: [], outcomeText: report, origin: origin,
                announce: announce, store: store,
                record: .init(
                    isMutation: false, expectsDocument: false, tokenGeneration: store.tokenGeneration,
                    emphasis: emphasis, tone: tone),
                isInstall: Self.isInstall(command))
            onEnd?(end, id)
            return end
        }
        let id = UUID()
        let startedAt = Date()
        let client = store.client
        let queue = queue
        // The lines reach the transcript in the order the client delivered them, through one stream drained by one
        // loop on the main actor; the run completes only after the loop has appended the last one.
        let (lineStream, lineSink) = AsyncStream<OutputLine>.makeStream()
        let delivery = Task { [weak self] in
            for await line in lineStream {
                self?.append(line, to: id)
            }
        }
        let task = Task { [weak self] () -> RunEnd in
            let onLine: @Sendable (OutputLine) -> Void = { line in lineSink.yield(line) }
            let result: Result<RunResult, CLIError>
            do {
                if invocation.isMutation {
                    result = .success(
                        try await queue.enqueue(in: invocation.scope) { [weak self] in
                            await self?.noteStart(of: id, in: store)
                            return try await client.run(invocation, onLine: onLine)
                        })
                } else {
                    self?.noteStart(of: id, in: store)
                    result = .success(try await client.run(invocation, onLine: onLine))
                }
            } catch let error as CLIError {
                result = .failure(error)
            } catch is CancellationError {
                result = .failure(.cancelled)
            } catch {
                result = .failure(.launchFailed(String(describing: error)))
            }
            lineSink.finish()
            await delivery.value
            guard let self else {
                return .failed(ErrorCopy.message(for: .cancelled, title: failureTitle))
            }
            return await complete(
                id: id, title: title, failure: failureTitle, invocation: invocation, result: result,
                outcomeText: report, emphasis: emphasis, tone: tone, origin: origin,
                announce: announce, store: store, onEnd: onEnd, onStdout: onStdout)
        }
        current = RunningAction(
            id: id, title: title, scope: store.scope, command: invocation.displayCommand, startedAt: startedAt,
            origin: origin, task: task)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The one toast of runs that ended with `announce: false`: a batch (Adopt All: "Adopted 9 skills"), or the adds
    /// of an Add Skill sheet once it closes. `id` names the run "Show details" opens (the one add of a sheet); a
    /// summary names none.
    public func announce(_ text: String, emphasis: [String] = [], id: UUID = UUID()) {
        outcome = .toast(ToastMessage(id: id, text: text, emphasizing: emphasis))
    }

    /// Cancels the running command, if any.
    public func cancel() {
        current?.cancel()
    }

    // MARK: - Bookkeeping

    /// The command of run `id` is about to start: it is sent the token stored now.
    private func noteStart(of id: UUID, in store: ScopeStore) {
        guard current?.id == id else { return }
        current?.tokenGeneration = store.tokenGeneration
    }

    private func append(_ line: OutputLine, to id: UUID) {
        guard current?.id == id else { return }
        current?.lines.append(line)
        // Drop in chunks, so a chatty run does not shift the whole array on every line past the limit.
        let excess = (current?.lines.count ?? 0) - ActivityEntry.transcriptLimit
        if excess >= Self.trimChunk {
            current?.lines.removeFirst(excess)
            current?.omittedLines += excess
        }
    }

    /// How far past `ActivityEntry.transcriptLimit` a live transcript grows before its oldest lines are dropped.
    private static let trimChunk = 256

    /// What `finish` records besides the run's outcome.
    private struct Record {
        let isMutation: Bool
        let expectsDocument: Bool
        /// `RunningAction.tokenGeneration`.
        let tokenGeneration: Int
        var environmentOverrides: [String] = []
        var omittedLines = 0
        /// The toast's semibold parts.
        var emphasis: [String] = []
        /// The toast's tone from the transcript; nil is `.success`.
        var tone: Tone?
        /// What the toast and its tone read, when it differs from the recorded transcript: the run's whole output
        /// (`outputLines(of:streamed:)`); nil reads the transcript.
        var output: [OutputLine]?
    }

    /// The tone of a run's toast, read from its transcript.
    public typealias Tone = @Sendable (_ transcript: [OutputLine]) -> ToastMessage.Tone

    private func complete(
        id: UUID, title: String, failure: String, invocation: Invocation, result: Result<RunResult, CLIError>,
        outcomeText: @escaping @Sendable (String, [OutputLine]) -> String, emphasis: [String], tone: Tone?,
        origin: Origin, announce: Bool, store: ScopeStore,
        onEnd: (@MainActor @Sendable (RunEnd, UUID) -> Void)?,
        onStdout: (@MainActor @Sendable ([OutputLine]) -> Void)? = nil
    ) async -> RunEnd {
        guard let running = current, running.id == id else {
            return .failed(ErrorCopy.message(for: .cancelled, title: failure))
        }
        let duration = Duration.seconds(Date().timeIntervalSince(running.startedAt))
        let verdict: CLIError?
        let status: ExitStatus?
        var repair: DoctorDocument?
        var record = Record(
            isMutation: invocation.isMutation, expectsDocument: invocation.expectsDocument,
            tokenGeneration: running.tokenGeneration, omittedLines: running.omittedLines, emphasis: emphasis, tone: tone
        )
        switch result {
        case .success(let run):
            status = run.status
            record.environmentOverrides = run.environmentOverrides
            record.output = Self.outputLines(of: run, streamed: running.lines)
            verdict = Self.verdict(of: run)
            // Repair's document is the only record of what it fixed: the follow-up refresh shows it (S12).
            if verdict == nil, run.invocation.command == .doctor(fix: true) {
                repair = try? run.document(DoctorDocument.self)
            }
        case .failure(let error):
            status = nil
            verdict = error
        }
        let end = finish(
            id: id, title: title, failure: failure, command: running.command, startedAt: running.startedAt,
            duration: duration,
            status: status, error: verdict, transcript: running.lines, outcomeText: outcomeText, origin: origin,
            announce: announce, store: store, record: record, isInstall: Self.isInstall(invocation.command))
        if case .succeeded = end, invocation.isMutation, invocation.needsNetwork {
            store.noteTokenSuccess(of: .run, sentAt: running.tokenGeneration)
        }
        if case .succeeded = end, case .success(let run) = result, let onStdout {
            onStdout(Self.stdoutLines(of: run, streamed: running.lines))
        }
        onEnd?(end, id)
        // Always refresh afterwards: a cancelled or failed run may have changed files. In a task of its
        // own, which does not inherit this one's cancellation: after Cancel the reads must still run.
        let kept = repair
        await Task { await store.refreshAfterMutation(repair: kept) }.value
        return end
    }

    private func finish(
        id: UUID, title: String, failure: String, command: String, startedAt: Date, duration: Duration,
        status: ExitStatus?,
        error: CLIError?, transcript: [OutputLine], outcomeText: (String, [OutputLine]) -> String, origin: Origin,
        announce: Bool,
        store: ScopeStore, record: Record, isInstall: Bool
    ) -> RunEnd {
        current = nil
        let transcript = Self.transcript(transcript, of: error)
        let output = record.output ?? transcript
        let said = error == nil ? outcomeText(ShellCopy.name(of: store.scope), output) : failure
        insert(
            ActivityEntry(
                id: id, title: title, headline: said, command: command, scope: store.scope, startedAt: startedAt,
                duration: duration, status: status, error: error, transcript: transcript,
                omittedLines: record.omittedLines, isMutation: record.isMutation,
                expectsDocument: record.expectsDocument, environmentOverrides: record.environmentOverrides))
        if let error {
            var message = ErrorCopy.message(for: error, title: failure)
            if !isInstall, message.action == ErrorCopy.modifiedUnreadAction {
                message.action = ErrorCopy.modifiedUnreadOtherAction
            }
            // The banner opens Settings › Updates, which then says what GitHub answered.
            store.noteTokenFailure(error, of: .run, sentAt: record.tokenGeneration)
            let refused = ModifiedSkills(error)
            if case .failed(code: .modified, _, _, _, _) = error {
                // Only a CLI with the guard exits 6, whatever its version says: from here on it is sent `--force=`.
                // On the code alone, also when the list does not read: the banner then says that Sync asks, and
                // the yes to Sync has to reach the CLI as `--force=`, or it is refused again.
                store.learnForce()
            }
            switch origin {
            case .window:
                failedRun?.isIntegrity = message.isIntegrity
                if let refused {
                    // No banner: the question about these skills is the run's outcome (`refusedRun`). A banner left
                    // by an earlier failure goes too: its Retry would run this run, not the one it reports. An
                    // integrity banner stays until dismissed, as ever.
                    if banner?.isIntegrity != true {
                        dismissBanner()
                    }
                    failedRun?.refusal = (refused, message, id, false)
                    refusalCount += 1
                } else {
                    outcome = .banner(message, id: id)
                }
            case .sheet:
                // The sheet shows the message and offers its own retry; the window's banner and Retry stay as they were.
                break
            }
            return .failed(message)
        }
        if origin == .window {
            failedRun = nil
        }
        if announce {
            outcome = .toast(
                ToastMessage(
                    id: id, text: said, emphasizing: record.emphasis, tone: record.tone?(output) ?? .success))
        }
        return .succeeded
    }

    /// The transcript a run is recorded with. A run that never started (`CLIError.folderMissing`, `.launchFailed`)
    /// printed nothing: the system's error stands in, so the Activity row's Details and Copy say why and not
    /// "No output.".
    nonisolated static func transcript(_ lines: [OutputLine], of error: CLIError?) -> [OutputLine] {
        guard lines.isEmpty else { return lines }
        switch error {
        case .folderMissing(_, let reason), .launchFailed(let reason):
            return reason.split(whereSeparator: \.isNewline).map { .stderr(String($0)) }
        default:
            return lines
        }
    }

    /// Records a read the user started (`ScopeStore`, `ReviewStore` through their `ActivitySink`).
    public func record(_ entry: ActivityEntry) {
        insert(entry)
    }

    /// Adds `entry` as the newest run, dropping the oldest past `ActivityEntry.limit` (and their expansion).
    private func insert(_ entry: ActivityEntry) {
        sessionRunCount += 1
        activity.insert(entry, at: 0)
        guard activity.count > ActivityEntry.limit else { return }
        let dropped = activity[ActivityEntry.limit...].map(\.id)
        activity.removeLast(activity.count - ActivityEntry.limit)
        expandedActivity.subtract(dropped)
    }

    /// The one decoding rule: a command that prints a document succeeded when it exited 0 or 1 (D32:
    /// `doctor` exits 1 with problems) and stdout is a JSON document; a signal, any other exit, or stdout that
    /// is not JSON is a failure. A command without `--json` is judged by its exit.
    static func verdict(of run: RunResult) -> CLIError? {
        guard run.invocation.expectsDocument else { return run.failure() }
        switch run.status {
        case .exited(0), .exited(1):
            if run.stdout.isEmpty {
                return run.failure() ?? .noDocument
            }
            // Repair's document is its only record of what it fixed: one that does not decode is no success.
            if run.invocation.command == .doctor(fix: true),
                (try? JSONDecoder().decode(DoctorDocument.self, from: run.stdout)) == nil
            {
                return .decode("stdout is not a doctor document", raw: run.stdout)
            }
            if (try? JSONDecoder().decode(JSONValue.self, from: run.stdout)) != nil {
                return nil
            }
            return .decode("stdout is not a JSON document", raw: run.stdout)
        default:
            return run.failure()
        }
    }
}
