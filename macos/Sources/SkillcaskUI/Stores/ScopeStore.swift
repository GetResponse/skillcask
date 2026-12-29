import Foundation
import Observation
import SkillcaskCore
import SkillcaskDomain

/// Everything the window knows about one scope: the documents of the last refresh as a
/// `ScopeSnapshot`, the list's filter, query and selection, and the selected row's `SkillDetail`. One store per
/// scope, cached by `AppStore`, never shared, writing only to itself, so no result of one scope can land in another.
///
/// Refresh policy: opening runs the offline trio (`status`, `audit`, `doctor`) in parallel; `outdated` runs only
/// on an explicit `checkUpdates()`. Every write after an `await` is guarded by the generation captured at the
/// start and by `Task.isCancelled`, so a late answer is dropped. Documents are replaced, never nilled
/// first: the previous snapshot stays on screen while `isRefreshing`. Selection is an id re-resolved against the
/// new snapshot; a vanished row deselects and the Overview shows.
@MainActor @Observable public final class ScopeStore {
    /// Reads a skill's SKILL.md off the main actor; injected so previews and tests need no files on disk.
    public typealias TextReader = @Sendable (URL) async throws -> SkillText

    /// A scope re-selected within this interval is not refreshed again.
    public static let freshness: TimeInterval = 60
    /// Live refresh ignores changes delivered this soon after a mutation's refresh ended: that refresh already
    /// read the app's own writes, which FSEvents reports a latency and a debounce later.
    public static let settleWindow: TimeInterval = 2

    public let scope: Scope
    /// The CLI seam this store (and `ActionRunner`, for this scope) talks through.
    public let client: any CLIClient
    /// What the located CLI can do; every `Invocation` of this scope carries it. It grows only by what the binary
    /// itself gave away (`learnForce()`).
    public private(set) var capabilities: Capabilities
    private let textReader: TextReader
    /// Settings read on open (`checkUpdatesOnOpen`); nil in tests that need none.
    private let settings: SettingsStore?
    /// The app's queue, asked before an automatic refresh; nil in tests that need none.
    private let queue: MutationQueue?
    /// Where the reads the user starts are recorded for Activity (S15), set by `AppStore`; nil records nothing.
    /// Recorded: opening the scope (`refreshIfStale` when it reads: "Opened api"), `refresh()` (⌘R, a failed
    /// Overview's Retry: "Refreshed api") and `checkUpdates()` (⌘R, Check Now: "Checked for updates"). Not
    /// recorded, because nobody asked for them: the refresh a finished mutation runs (`refreshAfterMutation`; the
    /// mutation's own row stands for it), live refresh (`refreshAfterChange`, `refreshOnActivate`) and the
    /// `outdated` that Settings "check updates when a project opens" adds to the first open.
    @ObservationIgnored public var recordActivity: ActionRunner.ActivitySink?
    /// Called when the latest refresh ends, however it ended (`isReading` turned false): live refresh runs a
    /// change it held back while this one was in flight.
    @ObservationIgnored public var onRefreshEnded: (@MainActor () -> Void)?
    /// Whoever waits for the refresh in flight to end (`refreshBeforeReplacing()`), resumed with `onRefreshEnded`.
    @ObservationIgnored private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    /// The Activity row the refresh in flight owes (`Read`), nil when it owes none: a read that replaces it
    /// (`refreshBeforeReplacing()`) records the row in its place.
    @ObservationIgnored private var owedRead: Read?
    /// The Repair document the refresh in flight shows when it lands (`refreshAfterMutation(repair:)`): a read
    /// that replaces it hands the document on, or the Repair's result would never be stored.
    @ObservationIgnored private var owedRepair: DoctorDocument?
    /// The `generation` of the last refresh that ended cancelled, having read nothing.
    @ObservationIgnored private var cancelledRefresh = 0
    /// Called when a refresh of a project finds no skills.toml in its folder (the CLI's or `GuardedClient`'s
    /// `skills.toml not found`), so `AppStore` checks the sidebar's set-up state again; nil in tests that need none.
    @ObservationIgnored public var onManifestMissing: (@MainActor () -> Void)?

    /// Why a read runs, which decides its Activity row.
    private enum Read {
        case open
        case refresh
        case checkUpdates
    }

    // MARK: - State

    public private(set) var snapshot: ScopeSnapshot?
    /// Which agents see each row of `snapshot`, built once whenever the snapshot or the `doctor` outcome changes
    /// (`reindexAgents()`), so the list's rows only look it up.
    public private(set) var agentIndex = AgentIndex.empty
    /// `doctor` failed in the last refresh that read `status`: the kept `doctor` document is not trusted for links.
    /// Its own flag, not `partialFailure`, which a refresh that fails entirely clears while the snapshot (and its
    /// older `doctor` answer) stays on screen.
    private var doctorFailed = false
    public private(set) var presentation: Presentation = .loading
    /// The selected row's id (`SkillEntry.ID`); bound to the list's selection.
    public var selection: SkillEntry.ID?
    /// The active filter chip.
    public var filter: Filter = .all
    /// The list's sort menu; the state order is the default (S2 note).
    public var sort: SkillcaskDomain.SortOrder = .state
    /// The search field's text.
    public var query = ""
    /// The offline trio is in flight: the header progress and the list fade.
    public private(set) var isRefreshing = false
    /// `outdated` is in flight: Check Now is disabled, the strip may say so.
    public private(set) var isCheckingUpdates = false
    /// When the last refresh of the trio ended with `status` read; nil before one (an interrupted first load
    /// leaves a status-only snapshot that is not fresh).
    public private(set) var checkedAt: Date?
    /// Why the last refresh failed entirely; the snapshot on screen is an older one. Cleared by one that reads.
    public private(set) var refreshError: CLIError?
    /// Why the last `outdated` failed. Cleared by one that answers.
    public private(set) var checkError: CLIError?
    /// The last `outdated` failed on the network: the list stays offline through local refreshes until the next
    /// check, which succeeds or fails for a reason of its own that the failed-check strip then names.
    private var checkFailedOffline = false
    /// The last refresh read `status` but `audit` or `doctor` failed: the findings or Health on screen are the
    /// previous ones (or missing on a first load), and the Overview header says so. Cleared by a refresh in which
    /// both answered.
    public private(set) var partialFailure: PartialFailure?

    /// Which of `audit` and `doctor` failed in the last refresh, and whether an earlier document stands in.
    public struct PartialFailure: Hashable, Sendable {
        public enum Read: Hashable, Sendable {
            case audit
            case doctor
        }

        /// The failed reads, `audit` first.
        public let failed: [Read]
        /// The failed reads whose earlier document is still shown.
        public let kept: Set<Read>
        /// The first failure, for Details.
        public let error: CLIError

        public init(failed: [Read], kept: Set<Read>, error: CLIError) {
            self.failed = failed
            self.kept = kept
            self.error = error
        }
    }
    public private(set) var detail: SkillDetail?
    public private(set) var isLoadingDetail = false

    /// What a command told about the GitHub token, for Settings › Updates.
    enum TokenAnswer: Hashable {
        /// Who asked. A check that succeeds does not speak for a run: `outdated` reads a Composer registry's metadata
        /// without the GitHub token, which only the download of a package may need.
        enum Source: Hashable {
            /// A check for updates.
            case check
            /// A run that may download packages (`ActionRunner`).
            case run
        }

        /// GitHub answered a check for the repository it had refused to a command of this kind. No run's success says
        /// this: it does not tell whether the run sent the token.
        case accepted(Source)
        /// GitHub answered with 401 or 403; `hint` is the CLI's, which can name where the token came from.
        case failed(SignInFailure, hint: String?, Source)
        /// The scope's documents are gone, and what its commands said with them.
        case forgotten
    }

    /// Called with each `TokenAnswer` (`AppStore`). A check that ended any other way (offline, a timeout, a rate
    /// limit) tells nothing about the token, so what was known of it stays.
    @ObservationIgnored var onTokenAnswer: (@MainActor (TokenAnswer) -> Void)?
    /// Counts token changes (`tokenChanged()`): a command started before one says nothing about the new token.
    @ObservationIgnored private(set) var tokenGeneration = 0
    /// The GitHub repository the last check and the last run that were refused had asked for.
    @ObservationIgnored private var refusedRepositories: [TokenAnswer.Source: String] = [:]

    /// The last refresh started; `landedRefresh` compares to it.
    @ObservationIgnored private(set) var generation = 0
    /// The `generation` of the last refresh whose `status` answered: a snapshot newer than every refresh started
    /// before it.
    @ObservationIgnored private(set) var landedRefresh = 0
    /// The `generation` of the last refresh whose `audit` answered too (`refreshBeforeReplacing()`).
    @ObservationIgnored private var landedAudit = 0
    /// The trio is in flight, quiet or not (`isRefreshing` is only the one the list shows).
    @ObservationIgnored private(set) var isReading = false
    /// How many `refreshAfterMutation` are in flight, and when the last one ended: quiet refreshes wait them out.
    @ObservationIgnored private var mutationRefreshes = 0
    @ObservationIgnored private var mutationRefreshEndedAt: Date?
    /// The clock `freshness` and `settleWindow` are measured on; tests move it forward.
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored private var checkGeneration = 0
    @ObservationIgnored private var detailGeneration = 0
    @ObservationIgnored private var documents = Documents()

    /// The raw documents behind `snapshot`, kept so a check can add `outdated` without re-reading the trio.
    private struct Documents {
        var status: StatusDocument?
        var audit: AuditDocument?
        var doctor: DoctorDocument?
        var outdated: OutdatedDocument?
        /// When `outdated` answered; a local refresh never moves it, a failed check neither.
        var outdatedAt: Date?
        /// When `status` answered: the snapshot's read time, which a check for updates does not move.
        var readAt: Date?
        /// The last Repair's `doctor --fix --json`: what it fixed and what it left. Only the refresh the Repair
        /// itself starts (`refreshAfterMutation(repair:)`) sets it, when that refresh lands; any other refresh that
        /// lands, and that one failing, clears it. So the Health popover says what was repaired (S12 "After
        /// Repair") until the next Check, ⌘R or re-open, and a ⌘R racing the Repair's refresh wins. The one
        /// exception is the read in front of a Sync or an Update (`refreshBeforeReplacing()`), which nobody asked
        /// for as a refresh: it hands the document on, so a Sync that is cancelled at its question leaves the
        /// popover as it was (that read failing clears it like any other).
        var repair: DoctorDocument?
    }

    public init(
        scope: Scope, client: any CLIClient, capabilities: Capabilities, settings: SettingsStore? = nil,
        queue: MutationQueue? = nil, textReader: @escaping TextReader = ScopeStore.readText
    ) {
        self.scope = scope
        self.client = client
        self.capabilities = capabilities
        self.settings = settings
        self.queue = queue
        self.textReader = textReader
    }

    // MARK: - Derived

    /// The rows the list shows: the chip's filter, the search field's query, the sort menu's order.
    public var visibleEntries: [SkillEntry] {
        filter.apply(snapshot?.entries ?? [], query: query, sort: sort)
    }

    /// The entry of `selection` in the current snapshot; nil when nothing is selected or the row vanished.
    public var selectedEntry: SkillEntry? {
        snapshot?.entry(id: selection)
    }

    /// The last refresh failed and the snapshot on screen is an older one, so what it says may no longer hold.
    public var isSnapshotStale: Bool {
        snapshot != nil && refreshError != nil
    }

    /// The last network command failed: what only `outdated` knows is hidden.
    public var isOffline: Bool {
        presentation == .offline
    }

    /// A check for updates may start: the scope has data and no refresh or check is in flight. Check Now and
    /// Scope › Check Skills for Updates share it; a run does not hold it, since reads run beside one.
    public var canCheckUpdates: Bool {
        snapshot != nil && !isRefreshing && !isCheckingUpdates
    }

    /// The skills that require a dependency row (`ScopeSnapshot.requirerSkills(of:)`).
    public func requirerSkills(for entry: SkillEntry) -> [String] {
        snapshot?.requirerSkills(of: entry) ?? []
    }

    /// Which agents see `entry` (`agentIndex`); no claim before the first snapshot.
    public func agentReach(for entry: SkillEntry) -> AgentReach {
        agentIndex.reach(of: entry)
    }

    /// How far `doctor` can be trusted for the snapshot: failed in the last refresh (an older document kept for
    /// Health is not trusted for links), not answered yet, or current.
    var linkCheck: AgentIndex.LinkCheck {
        if doctorFailed {
            return .failed
        }
        return snapshot?.doctor == nil ? .pending : .current
    }

    private func reindexAgents() {
        agentIndex = snapshot.map { AgentIndex(snapshot: $0, isGlobal: scope.isPersonal, check: linkCheck) } ?? .empty
    }

    // MARK: - Refresh

    /// The offline trio unless the snapshot is younger than `freshness`: what a scope re-selection runs. Deferred
    /// while a mutation of this scope runs or waits (the runner refreshes when it finishes). With
    /// Settings "check updates when a project opens", the first open also runs `outdated` in the background.
    public func refreshIfStale() async {
        await refreshIfStale(recording: .open)
    }

    /// `refreshIfStale()` when the app becomes active, quiet (`refreshAfterChange`'s guards, no fade, no Activity
    /// row): live refresh's net for changes no event reported. A scope not loaded yet is left to the list's open.
    public func refreshOnActivate() async {
        guard snapshot != nil, isStale, await queueIsIdle(), isStale, mayRefreshQuietly else { return }
        await refresh(keeping: nil, recording: nil, quiet: true)
    }

    /// The snapshot is older than `freshness` (or missing).
    private var isStale: Bool {
        guard let checkedAt, snapshot != nil else { return true }
        return now().timeIntervalSince(checkedAt) >= Self.freshness
    }

    private func refreshIfStale(recording read: Read?) async {
        guard isStale, await queueIsIdle() else { return }
        let firstOpen = checkedAt == nil
        await refresh(keeping: nil, recording: read)
        if firstOpen, checkedAt != nil, settings?.checkUpdatesOnOpen == true {
            await checkUpdates(recording: nil)
        }
    }

    /// `status`, `audit` and `doctor` in parallel, then one snapshot (on the first load a status-only snapshot
    /// first, as soon as `status` answers). `outdated` is kept from the last check.
    /// `isRefreshing` ends with this refresh however it returns (cancelled included), unless a newer one started.
    public func refresh() async {
        await refresh(keeping: nil, recording: .refresh)
    }

    /// The CLI refused a run of this scope over skills edited in place (exit 6, D76), which only a CLI with
    /// `--force` does: the fallback for a probe of the binary that did not answer (`AppStore.probe`). The app
    /// is told (`onLearnedForce`) and hands it to every scope's store, since it is true of the binary.
    func learnForce() {
        guard !capabilities.supports(.force) else { return }
        capabilities = capabilities.adding(.force)
        onLearnedForce?()
    }

    /// Set by `AppStore`: `learnForce()` learned something.
    @ObservationIgnored var onLearnedForce: (@MainActor () -> Void)?

    /// The read a run that may replace edited files waits for before it decides whether to ask (Q15): the offline
    /// trio, now, whatever the snapshot's age. `freshness` only says when the snapshot was read, not that nothing
    /// was edited since, and live refresh follows the selected scope alone, a debounce and a `status` behind; so no
    /// snapshot is fresh enough to skip this read. Shown like a refresh the user started (the list fades and says
    /// "Checking…"), but nobody asked for it, so Activity gets no row of its own, and it leaves the last Repair's
    /// document in place. A refresh the user started that is still in flight is replaced by this one, which then
    /// records that refresh's Activity row in its place.
    ///
    /// True when the snapshot is now one whose `status` and `audit` were both read after this call began (`audit`
    /// alone names some edits). A refresh already in flight when this is called does not count (it may have read
    /// the files before the edit) and is replaced. A later refresh that replaces this one (⌘R, a mutation's) does
    /// count: it started after the call, so this waits for the latest refresh to end and judges that one. When
    /// that one ended cancelled (the list's task of a scope the user selected and left again), nothing failed and
    /// nothing was read: the read is started again, at most `Self.rereads` times. False only when the refresh
    /// that ended last did not read `status` and `audit`: the caller then knows nothing about edits made since
    /// the last snapshot and must not run.
    ///
    /// The Repair document kept is the one on screen, or, when a Repair's own refresh is still in flight and is
    /// replaced here, the one that refresh was about to show.
    public func refreshBeforeReplacing() async -> Bool {
        let asked = generation + 1
        for _ in 0...Self.rereads {
            await refresh(
                keeping: isReading ? owedRepair : documents.repair, recording: isReading ? owedRead : nil)
            while isReading {
                await withCheckedContinuation { refreshWaiters.append($0) }
            }
            if landedRefresh >= asked, landedAudit >= asked {
                return true
            }
            // Our own task cancelled is not a replaced read: there is nobody left to read for.
            guard cancelledRefresh == generation, !Task.isCancelled else { return false }
        }
        return false
    }

    /// How often `refreshBeforeReplacing()` reads again after a refresh that replaced its read was cancelled.
    static let rereads = 2

    /// `refresh()`, with the Repair document `repair` shown in place of `doctor` when this refresh lands, and the
    /// Activity row of `read` (none for a mutation's refresh).
    /// `quiet` (live refresh) leaves `isRefreshing` alone, so the list neither fades nor says "Checking…".
    private func refresh(keeping repair: DoctorDocument?, recording read: Read?, quiet: Bool = false) async {
        let startedAt = Date()
        generation += 1
        let mine = generation
        isReading = true
        isRefreshing = !quiet
        owedRead = read
        owedRepair = repair
        defer {
            if mine == generation {
                isReading = false
                isRefreshing = false
                owedRead = nil
                owedRepair = nil
                let waiters = refreshWaiters
                refreshWaiters = []
                for waiter in waiters {
                    waiter.resume()
                }
                onRefreshEnded?()
            }
        }
        async let status = traced(StatusDocument.self, .status)
        async let audit = traced(AuditDocument.self, .audit)
        async let doctor = traced(DoctorDocument.self, .doctor(fix: false))
        let (statusResult, statusTrace) = await status
        // Flow-F1 "Rows fill in as each answers": on the first load the rows show from `status` alone while
        // `audit` and `doctor` still run; they merge below. A later refresh keeps the previous snapshot instead, so
        // findings and Health never blink out (and a Repair's document keeps its lifetime).
        if snapshot == nil, mine == generation, !Task.isCancelled, case .success(let document) = statusResult {
            documents.status = document
            documents.readAt = now()
            // These rows are new: the failure of an earlier first load is not about them.
            refreshError = nil
            rebuild()
        }
        let ((auditResult, auditTrace), (doctorResult, doctorTrace)) = await (audit, doctor)
        // A read superseded or cancelled (switching scopes cancels the list's `.task(id:)`) is not the user's
        // outcome: only a read that ended is recorded, with the first failure among the three.
        guard mine == generation, !Task.isCancelled else {
            if mine == generation {
                cancelledRefresh = mine
            }
            return
        }
        if let read {
            let failures = [
                (Self.failure(of: statusResult), statusTrace), (Self.failure(of: auditResult), auditTrace),
                (Self.failure(of: doctorResult), doctorTrace),
            ]
            let failed = failures.first { $0.0 != nil }
            record(
                read, startedAt: startedAt, traces: [statusTrace, auditTrace, doctorTrace], error: failed?.0,
                status: failed?.1.status)
        }
        switch statusResult {
        case .success(let document):
            documents.status = document
            documents.readAt = now()
            // A failed `audit` or `doctor` keeps the document of the last refresh in which it answered, so findings,
            // Health and the SKILL.md paths do not vanish behind a passing failure; `partialFailure` says so.
            var failed: [PartialFailure.Read] = []
            var kept: Set<PartialFailure.Read> = []
            var firstError: CLIError?
            switch auditResult {
            case .success(let audit):
                documents.audit = audit
                landedAudit = mine
            case .failure(let error):
                if error != .cancelled {
                    failed.append(.audit)
                    firstError = firstError ?? error
                    if documents.audit != nil { kept.insert(.audit) }
                }
            }
            switch doctorResult {
            case .success(let doctor):
                documents.doctor = doctor
                doctorFailed = false
            case .failure(let error):
                if error != .cancelled {
                    doctorFailed = true
                    failed.append(.doctor)
                    firstError = firstError ?? error
                    if documents.doctor != nil || repair != nil { kept.insert(.doctor) }
                }
            }
            documents.repair = repair
            refreshError = nil
            landedRefresh = mine
            partialFailure = firstError.map { PartialFailure(failed: failed, kept: kept, error: $0) }
            rebuild()
            checkedAt = snapshot?.checkedAt
        case .failure(.cancelled):
            documents.repair = nil
            cancelledRefresh = mine
        case .failure(let error):
            documents.repair = nil
            refreshError = error
            // The whole refresh failed: `refreshError` says why, and no strip about `audit` or `doctor` from an older
            // refresh stays beside it. The snapshot stays, and so does its link check (`doctorFailed`).
            partialFailure = nil
            reindexAgents()
            if !scope.isPersonal, Presentation.forFailedLoad(error) == .noManifest {
                // The folder has no skills.toml (any more): nothing read before stays on screen, and the sidebar's
                // set-up state is checked again, so the window shows Set Up instead of a stale or parent project.
                forgetDocuments()
                presentation = .noManifest
                onManifestMissing?()
            } else if snapshot == nil {
                presentation = Presentation.forFailedLoad(error)
            }
        }
    }

    /// Drops every document, the snapshot, the selection and the last check's failure: the scope has no project to
    /// show. A check in flight asked about the project that is gone, so its answer is dropped too.
    private func forgetDocuments() {
        checkGeneration += 1
        isCheckingUpdates = false
        checkError = nil
        checkFailedOffline = false
        refusedRepositories = [:]
        onTokenAnswer?(.forgotten)
        documents = Documents()
        snapshot = nil
        agentIndex = .empty
        doctorFailed = false
        partialFailure = nil
        selection = nil
        detail = nil
    }

    /// `outdated --json`: the one network read, never implicit (Check Now, ⌘R, the Updates card, or Settings
    /// "check on open"). Its own generation, so a check never drops an in-flight trio and a newer check drops an
    /// older one; the new document joins whatever trio documents are current when it lands.
    public func checkUpdates() async {
        await checkUpdates(recording: .checkUpdates)
    }

    /// `checkUpdates()`, recorded in Activity only when `read` says so.
    private func checkUpdates(recording read: Read?) async {
        let startedAt = Date()
        checkGeneration += 1
        let mine = checkGeneration
        let token = tokenGeneration
        isCheckingUpdates = true
        defer {
            if mine == checkGeneration {
                isCheckingUpdates = false
            }
        }
        let (outcome, trace) = await traced(OutdatedDocument.self, .outdated)
        guard mine == checkGeneration, !Task.isCancelled else { return }
        if let read {
            record(read, startedAt: startedAt, traces: [trace], error: Self.failure(of: outcome))
        }
        switch outcome {
        case .success(let document):
            documents.outdated = document
            documents.outdatedAt = now()
            checkError = nil
            checkFailedOffline = false
            rebuild()
            if token == tokenGeneration {
                for (source, repository) in refusedRepositories where document.gitHubAnswered(for: repository) {
                    onTokenAnswer?(.accepted(source))
                }
            }
        case .failure(.cancelled):
            break
        case .failure(let error):
            // The refused token was replaced or removed while the check ran: its answer is about the old one.
            if SignInFailure(error)?.isGitHub == true, token != tokenGeneration { break }
            checkError = error
            // Only the network exit is offline. Any other failure is named by the strip, which offline hides.
            checkFailedOffline = CheckFailure(error) == .offline
            noteTokenFailure(error, of: .check, sentAt: token)
            if snapshot != nil, checkFailedOffline {
                presentation = .offline
            } else if snapshot != nil, presentation == .offline {
                presentation = .ready
            } else if snapshot == nil {
                presentation = Presentation.forFailedLoad(error)
            }
        }
    }

    /// The stored GitHub token was replaced or removed (Settings › Updates): a refusal of the old one no longer
    /// holds, so the strip goes. Nothing is checked again (D53); an earlier check's updates and time stay.
    func tokenChanged() {
        tokenGeneration += 1
        if SignInFailure(checkError)?.isGitHub == true {
            checkError = nil
        }
    }

    /// Tells Settings when `error`, of a check or of a run, is GitHub's refusal of the token or a
    /// denied access. `generation` is `tokenGeneration` when the command started: an answer about a token replaced
    /// or removed since is dropped.
    func noteTokenFailure(_ error: CLIError, of source: TokenAnswer.Source, sentAt generation: Int) {
        guard let failure = SignInFailure(error), failure.isGitHub, generation == tokenGeneration else { return }
        refusedRepositories[source] = SignInFailure.gitHubRepository(of: error)
        onTokenAnswer?(.failed(failure, hint: error.hint, source))
    }

    /// The refresh a finished mutation asks for: the offline trio, and `outdated` again only when it had
    /// been checked before, so "last checked" stays truthful.
    /// The selected row's detail is read again after the trio, so its info and Contents show what the mutation
    /// installed (an update's new version) instead of what was there before.
    /// - Parameter repair: The finished Repair's `doctor --fix --json`, shown until the next refresh lands.
    public func refreshAfterMutation(repair: DoctorDocument? = nil) async {
        mutationRefreshes += 1
        defer {
            mutationRefreshes -= 1
            mutationRefreshEndedAt = now()
        }
        await refresh(keeping: repair, recording: nil)
        if selectedEntry != nil {
            await loadDetail()
        }
        if documents.outdated != nil {
            await checkUpdates(recording: nil)
        }
    }

    /// The refresh live refresh runs when something outside the app changed the scope's files (a terminal, an
    /// agent): the offline trio, quiet (no fade, no "Checking…", no Activity row), and the selected row's detail;
    /// never `outdated` (the network is never implicit). Runs only when `mayRefreshQuietly` holds after the queue
    /// was asked, checked again with no suspension before the refresh starts.
    ///
    /// Known limit: a change skipped for a mutation is dropped, not deferred. Those are the app's own writes, which
    /// the runner's refresh reads; refreshing again after every mutation would fade the list twice, at the cost of
    /// missing a foreign change that lands in the same seconds until the next event or activation.
    public func refreshAfterChange() async {
        guard mayRefreshQuietly, await queueIsIdle(), mayRefreshQuietly else { return }
        await refresh(keeping: nil, recording: nil, quiet: true)
        if selectedEntry != nil {
            await loadDetail(showingProgress: false)
        }
    }

    /// A mutation's refresh is running: changes seen now are its own writes.
    var isRefreshingAfterMutation: Bool {
        mutationRefreshes > 0
    }

    /// Whether a refresh nobody asked for may start: no trio is in flight (it would supersede one the user started,
    /// or a Repair's, and drop its Activity row or document) and no mutation's refresh runs or ended within
    /// `settleWindow` (it read those writes). The queue is asked apart (`queueIsIdle`), since that suspends.
    var mayRefreshQuietly: Bool {
        if isReading || mutationRefreshes > 0 {
            return false
        }
        if let ended = mutationRefreshEndedAt, now().timeIntervalSince(ended) < Self.settleWindow {
            return false
        }
        return true
    }

    /// No mutation of this scope runs or waits.
    private func queueIsIdle() async -> Bool {
        guard let queue else { return true }
        return await !queue.isBusy(scope)
    }

    /// Previews and tests: the documents and selection of a scope without running anything. The snapshot is
    /// rebuilt from `documents` by every later refresh, so a seeded `ScopeSnapshot` is shown as given.
    /// `presentation` and `isRefreshing` let a preview show the list offline or stale while refreshing.
    public func preload(
        snapshot: ScopeSnapshot, selection: SkillEntry.ID? = nil, detail: SkillDetail? = nil,
        presentation: Presentation = .ready, isRefreshing: Bool = false
    ) {
        self.snapshot = snapshot
        reindexAgents()
        self.selection = selection
        self.detail = detail
        // Counted from now, not from the snapshot's own date: a seeded scope is fresh, so opening it does not start
        // a refresh that would fade the list (the strip still shows the snapshot's "Checked 4 min ago").
        checkedAt = Date()
        self.presentation = presentation
        self.isRefreshing = isRefreshing
    }

    /// Previews and tests: a scope whose first `status` found no skills.toml (My Skills before its first Set Up).
    func preloadNoManifest() {
        snapshot = nil
        presentation = .noManifest
    }

    /// Previews: the last check for updates failed.
    func preload(checkError: CLIError) {
        self.checkError = checkError
    }

    /// Previews: the warning of a refresh that read `status` but not `audit` or `doctor`.
    func preload(partialFailure: PartialFailure) {
        self.partialFailure = partialFailure
        doctorFailed = partialFailure.failed.contains(.doctor)
        reindexAgents()
    }

    private func rebuild() {
        guard let status = documents.status, let readAt = documents.readAt else { return }
        let built = ScopeSnapshot(
            status: status, audit: documents.audit, doctor: documents.repair ?? documents.doctor,
            outdated: documents.outdated, checkedAt: readAt, updatesCheckedAt: documents.outdatedAt)
        snapshot = built
        reindexAgents()
        presentation = checkFailedOffline ? .offline : .ready
        if selection != nil, built.entry(id: selection) == nil {
            selection = nil
            detail = nil
        }
    }

    private func result<T: Decodable & Sendable>(
        _ type: T.Type, _ command: Invocation.Command
    ) async -> Result<T, CLIError> {
        await traced(type, command).0
    }

    /// `result`, with what the read left for its Activity row (`CLIClient.document` is `run` then `document`).
    private func traced<T: Decodable & Sendable>(
        _ type: T.Type, _ command: Invocation.Command
    ) async -> (Result<T, CLIError>, ActionRunner.ReadTrace) {
        var trace = ActionRunner.ReadTrace(command: ActionCopy.unbuilt)
        do {
            let invocation = try Invocation(command, in: scope, capabilities: capabilities)
            trace.command = invocation.displayCommand
            let run = try await client.run(invocation)
            trace.status = run.status
            trace.stderr = run.stderr
            trace.environmentOverrides = run.environmentOverrides
            return (.success(try run.document(type)), trace)
        } catch {
            return (.failure(error), trace)
        }
    }

    private static func failure<T>(of result: Result<T, CLIError>) -> CLIError? {
        if case .failure(let error) = result { error } else { nil }
    }

    /// Hands the row of `read` to `recordActivity`.
    /// A read that ended in `.cancelled` was stopped by the app (the scope changed), not by the user: no row.
    /// `status` is the failing command's exit, the first trace's otherwise.
    private func record(
        _ read: Read, startedAt: Date, traces: [ActionRunner.ReadTrace], error: CLIError?,
        status: ExitStatus? = nil
    ) {
        guard let recordActivity, error != .cancelled else { return }
        let name = ShellCopy.name(of: scope)
        let (headline, failure): (String, String) =
            switch read {
            case .open: (ActivityCopy.opened(name), ActivityCopy.couldNotOpen(name))
            case .refresh: (ActivityCopy.refreshed(name), ActivityCopy.couldNotRefresh(name))
            case .checkUpdates: (ActivityCopy.checkedForUpdates, ActivityCopy.couldNotCheckForUpdates)
            }
        recordActivity(
            .read(
                headline: headline, failure: failure, scope: scope, startedAt: startedAt, traces: traces, error: error,
                status: status))
    }

    // MARK: - Selection

    /// Selects `id` and loads its detail; `nil` shows the Overview.
    public func select(_ id: SkillEntry.ID?) async {
        selection = id
        await loadDetail()
    }

    /// Esc or a click on empty detail space (S3): no row is selected, the detail drops, the Scope Overview shows.
    public func clearSelection() {
        selection = nil
        detail = nil
    }

    /// `info --json -- <skill>` (offline, milliseconds) and the SKILL.md, in parallel, under the detail generation:
    /// what `.task(id: store.selection)` runs. A not managed row has no info document; a row without a path has
    /// no file.
    /// - Parameter showingProgress: false for live refresh: the shown detail stays put, with no spinner, until the
    ///   new one lands (a spinner already on from another load is still turned off).
    public func loadDetail(showingProgress: Bool = true) async {
        detailGeneration += 1
        let mine = detailGeneration
        guard let entry = selectedEntry else {
            detail = nil
            isLoadingDetail = false
            return
        }
        if detail != nil, loadedDetailID != entry.id {
            detail = nil
        }
        if showingProgress {
            isLoadingDetail = true
        }
        async let info = infoResult(for: entry)
        async let text = textResult(for: entry)
        let (infoResult, textResult) = await (info, text)
        guard mine == detailGeneration, !Task.isCancelled else {
            // Cancelled with no newer load to own the spinner: it must not stay on.
            if mine == detailGeneration {
                isLoadingDetail = false
            }
            return
        }
        isLoadingDetail = false
        loadedDetailID = entry.id
        var infoError: CLIError?
        if case .failure(let error) = infoResult {
            infoError = error
        }
        detail = SkillDetail(
            info: try? infoResult.get(), text: textResult.text, infoError: infoError, textError: textResult.error)
    }

    @ObservationIgnored private var loadedDetailID: SkillEntry.ID?

    private func infoResult(for entry: SkillEntry) async -> Result<InfoDocument?, CLIError> {
        guard !entry.isNotManaged else { return .success(nil) }
        return await result(InfoDocument.self, .info(.skill(entry.id))).map { Optional($0) }
    }

    private func textResult(for entry: SkillEntry) async -> (text: SkillText?, error: String?) {
        guard let path = entry.path else { return (nil, nil) }
        let url = scope.root.appending(path: path).appending(path: "SKILL.md")
        do {
            return (try await textReader(url), nil)
        } catch {
            return (nil, ContentsCopy.readError(error))
        }
    }

    // MARK: - Package versions

    /// `info --json -- <package>` per package, kept for the session: the Versions tab's full list.
    public private(set) var packageInfo: [String: InfoDocument] = [:]
    /// Packages whose `info` is in flight.
    public private(set) var loadingPackageInfo: Set<String> = []
    /// Why the last `info <package>` failed; cleared when it is asked again.
    public private(set) var packageInfoErrors: [String: CLIError] = [:]

    /// The network `info --json -- <package>` behind the Versions tab's "All known versions": run only when the
    /// list is expanded, never on selection; answered from the session cache when it was loaded before.
    /// Cancelling the calling task (collapsing the list, leaving the row) cancels the command; a cancelled load
    /// records no error, so expanding again retries.
    ///
    /// A call while one is in flight runs nothing of its own: it waits for that run and, when the run leaves
    /// neither a document nor an error (it was cancelled: the list collapsed and opened again before the command
    /// returned), asks itself, so a re-expanded list never stays on a spinner nobody drives.
    public func loadPackageInfo(_ package: String) async {
        while packageInfo[package] == nil, !Task.isCancelled {
            guard loadingPackageInfo.contains(package) else {
                await runPackageInfo(package)
                return
            }
            await waitForPackageInfo(package)
            if packageInfoErrors[package] != nil {
                return
            }
        }
    }

    @ObservationIgnored private var packageInfoWaiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]

    private func runPackageInfo(_ package: String) async {
        loadingPackageInfo.insert(package)
        packageInfoErrors[package] = nil
        let outcome = await result(InfoDocument.self, .info(.package(package)))
        loadingPackageInfo.remove(package)
        switch outcome {
        case .success(let document):
            packageInfo[package] = document
        case .failure(.cancelled):
            break
        case .failure(let error):
            if !Task.isCancelled {
                packageInfoErrors[package] = error
            }
        }
        let waiters = packageInfoWaiters.removeValue(forKey: package) ?? [:]
        for waiter in waiters.values {
            waiter.resume()
        }
    }

    /// Suspends until the in-flight run for `package` ends, or the caller is cancelled.
    private func waitForPackageInfo(_ package: String) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, loadingPackageInfo.contains(package) else {
                    continuation.resume()
                    return
                }
                packageInfoWaiters[package, default: [:]][id] = continuation
            }
        } onCancel: {
            Task { @MainActor in self.resumeWaiter(id, of: package) }
        }
    }

    private func resumeWaiter(_ id: UUID, of package: String) {
        packageInfoWaiters[package]?.removeValue(forKey: id)?.resume()
    }

    /// The default reader: a nonisolated async function runs off the caller's actor (tools 6.0), so the file read
    /// never blocks the main actor.
    public nonisolated static func readText(at url: URL) async throws -> SkillText {
        try SkillText.read(contentsOf: url)
    }
}
