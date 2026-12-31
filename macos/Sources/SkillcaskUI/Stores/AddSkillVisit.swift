import Foundation
import Observation
import SkillcaskCore
import SkillcaskDomain

/// One visit to the Add Skill sheet (S8, S11): its search, its run, and what it added. The sheet stays open after
/// an add that exits 0, so several skills can be added without searching again:
///
/// - An add runs through `SheetRun` without a toast. Afterwards the results are as they were, the selection stays
///   on the added row (whose Installed marker follows the scope's refresh), `footer` says what was added, and the
///   close button reads Done.
/// - One add at a time: the next one starts only after the run ended, and never the same `add` again while the
///   selection stays on the added row (`SearchStore.isRepeat`).
/// - A failure stays in the preview pane as before; what was added before it stays counted.
/// - An add names its skills from the preview. Once the scope's refresh after it has landed, a skill the scope
///   does not have is no longer claimed, counted or selected (`settle`).
/// - When the sheet goes away (`cancelOrClose(runner:)`, `disappeared(runner:)`), the one toast shows (the add's
///   own after one add, a summary after several) and the skill list selects the last added skill.
///
/// The sheet draws what this says and calls its actions; it decides nothing itself. One per sheet presentation,
/// held by the sheet as `@State`.
@MainActor @Observable final class AddSkillVisit {
    /// One add that exited 0.
    struct Added: Hashable, Sendable {
        let package: String
        /// The skills as agents see them; empty when the package's preview listed none, or none of them is in the
        /// scope (`addedNothing`).
        var skills: [String]
        /// `Added jira-syntax and jira-communication (4.2.0)`, from the CLI's `added` line.
        var text: String
        /// The run's `ActivityEntry`, for the toast's "Show details".
        let runID: UUID?
        /// A batch result: the skills its package had before the add, which it did not add.
        var before: Set<String> = []
        /// The package's lock name (`PackageSpec.package`), which ties a batch result to the visit's earlier adds of
        /// the same package; empty for a single add.
        var lockName = ""
        /// The batch's words (`Added 3 results`) on every result of a batch, which the footer and VoiceOver say
        /// instead of the last result's; nil for a single add.
        var batchText: String?
        /// The scope's refresh after the add has none of the skills it named, or none at all of its package when it
        /// named none: it counts for nothing.
        var addedNothing = false

        /// Not known until the scope's refresh after the add has landed: it named no skill, and nothing settled it.
        var isUncounted: Bool { skills.isEmpty && !addedNothing }

        /// The skills to emphasize in `text`: none where the text names the package, not its skills, since a skill
        /// named like its repository would be bolded inside the package's name.
        var emphasis: [String] { text == AddSkillCopy.added(package: package) ? [] : skills }
    }

    /// What takes the keyboard: the header's field, or the results list.
    enum Focus: Hashable, Sendable {
        case field
        case results
    }

    /// The footer's leading content.
    enum Footer: Hashable {
        /// Nothing added yet: what Add writes, for the scope.
        case note(String)
        /// The same for a package a link chose, with the scope's name and path: the page said nothing about where
        /// it goes.
        case target(String)
        /// What the last add said, with its skill names as the toast emphasizes them, and from the second add on
        /// the count of skills (`· 3 skills added`), which the footer never truncates.
        case added(text: String, emphasis: [String], count: String?)
    }

    let search: SearchStore
    /// The sheet's mutation: progress in place, Cancel while running (`SheetRun`).
    let run = SheetRun()
    /// The adds of this visit that exited 0, oldest first.
    private(set) var added: [Added] = []
    /// Where the keyboard goes when the run that just ended gives the sheet back: the results list, on the added
    /// row, after an add that exited 0 (Down and Return add the next result); the field after a failure, a cancel,
    /// or an add of a typed source, which has no list. Set when a run starts and when it succeeds; the sheet reads
    /// it once, when the run ends.
    private(set) var focusAfterRun: Focus = .field
    /// What VoiceOver hears when the run that just ended gives the sheet back: `status` after an add that exited
    /// 0, nothing otherwise. Set and read as `focusAfterRun`.
    private(set) var announcementAfterRun: String?
    /// Closes the sheet (`AppStore.dismiss`).
    @ObservationIgnored private let onClose: () -> Void
    @ObservationIgnored private var isClosed = false
    /// This visit's runs, each ending when the scope's refresh after it has landed.
    @ObservationIgnored private var runs: [Task<Void, Never>] = []
    /// The selection an add made after the sheet was gone; that add's task ends with it.
    @ObservationIgnored private var lateSelection: Task<Void, Never>?
    /// Each run that exited 0 until a refresh started after it has landed (`settle`): where in `added` it stands
    /// (several places for a batch), its packages, and the scope's refresh generation when it exited.
    @ObservationIgnored private var unsettled: [UUID: (indices: Range<Int>, packages: [String], after: Int)] = [:]

    init(search: SearchStore, onClose: @escaping () -> Void = {}) {
        self.search = search
        self.onClose = onClose
    }

    // MARK: - Derived

    /// Add needs a loaded preview (or a batch, which has none) and a buildable command, nothing running, and not
    /// the add that just succeeded for this selection (`SearchStore.isRepeat`).
    var canAdd: Bool {
        guard !run.isRunning, search.command != nil, !search.isRepeat else { return false }
        if case .loaded = search.preview { return true }
        if !search.batch.isEmpty { return true }
        return false
    }

    /// The skills added in this visit, each counted once however often its package was added; nil while an add
    /// that named no skill is not settled (`settle`), or its refresh failed: no count is stated then.
    var skillCount: Int? {
        guard !added.contains(where: \.isUncounted) else { return nil }
        return Set(added.filter { !$0.addedNothing }.flatMap(\.skills)).count
    }

    /// The count beside the last add's words, from the second add on, while there is something to count.
    private var countNote: String? {
        guard added.count > 1, let skillCount, skillCount > 0 else { return nil }
        return AddSkillCopy.addedSoFar(skillCount)
    }

    /// What the visit added, in one sentence: the footer's accessibility label and VoiceOver's announcement after
    /// an add. Nil before the first one.
    var status: String? {
        guard let last = added.last else { return nil }
        return AddSkillCopy.status(last.batchText ?? last.text, count: countNote)
    }

    var footer: Footer {
        if search.packageToCheck != nil {
            return .target(AddSkillCopy.footerTarget(search.store.scope))
        }
        guard let last = added.last else {
            return .note(search.store.scope.isPersonal ? AddSkillCopy.footerPersonal : AddSkillCopy.footerProject)
        }
        if let batchText = last.batchText {
            return .added(text: batchText, emphasis: [], count: countNote)
        }
        return .added(text: last.text, emphasis: last.emphasis, count: countNote)
    }

    /// The footer's close button: Cancel (it stops a run in flight), Done once something was added.
    var closeTitle: String {
        run.isRunning || added.isEmpty ? SheetCopy.cancel : AddSkillCopy.done
    }

    /// Return adds. Not in a sheet that shows a link's package, where Return does nothing: a web page chose that one,
    /// and a stray Return must not add it (⌘↩ does).
    var isAddDefault: Bool {
        search.linkedPackage == nil
    }

    // MARK: - Actions

    /// Runs the `add` of the current choices through `runner`, without a toast; on exit 0 the sheet stays as it is
    /// and the add is counted. Returns nil when Add is not available (`canAdd`) or the app runs something else;
    /// else the task that ends when the scope's refresh after the run has landed.
    @discardableResult func add(runner: ActionRunner) -> Task<Void, Never>? {
        guard canAdd, let command = search.command else { return nil }
        let items: [(spec: PackageSpec, skills: [String])]
        if search.batch.isEmpty {
            guard let spec = search.selectedSpec else { return nil }
            items = [(spec, addedNames)]
        } else {
            // A batch result's skills are not read before the add: only one that names its skill knows it.
            items = search.batch.compactMap(PackageSpec.parse).map { ($0, $0.skill.map { [$0] } ?? []) }
        }
        let skills = items.flatMap(\.skills)
        let package = items.count == 1 ? items[0].spec.base : AddSkillCopy.resultCount(items.count)
        let choices = search.choices
        let ticket = UUID()
        focusAfterRun = .field
        announcementAfterRun = nil
        let run = run.start(
            command, title: AddSkillCopy.adding(package), failure: AddSkillCopy.couldNotAdd(package),
            outcome: { _ in AddSkillCopy.added(package: package) },
            // A batch prints one `added` line per package: no one version stands for all of them.
            report: { _, transcript in
                items.count == 1
                    ? AddSkillCopy.added(package: package, skills: skills, transcript: transcript)
                    : AddSkillCopy.added(package: package)
            },
            emphasis: skills, announce: false, in: search.store, runner: runner,
            onSuccess: {
                let start = self.added.count
                self.succeeded(choices, items: items, runner: runner)
                self.unsettled[ticket] = (
                    start..<self.added.count, items.map(\.spec.package), self.search.store.generation
                )
            })
        guard let run else { return nil }
        return follow(run)
    }

    /// The yes to the question of an add the CLI refused over skills edited in place (`SheetRun.question`, spec
    /// D76): the same add again, told to replace the skills the question listed, and followed as the first run
    /// was. Nil when `question` is not the one last asked.
    @discardableResult func confirmRefused(_ question: SyncQuestion) -> Task<Void, Never>? {
        guard let rerun = run.confirm(question) else { return nil }
        return follow(rerun)
    }

    /// Follows `run` as one of this visit's: settled when its refresh has landed. Returns the task that ends then.
    private func follow(_ run: Task<Void, Never>) -> Task<Void, Never> {
        let settled = Task {
            await run.value
            settle()
        }
        runs.append(settled)
        return Task {
            await settled.value
            await lateSelection?.value
        }
    }

    /// The scope's refresh after an add landed: the add keeps the skills it named that the scope has under its
    /// package. When some are missing (skills.toml renames the skill, so `status` knows another name and the add
    /// changed nothing), its words fall back to the source as it was typed, and with none left it counts for
    /// nothing. An add that named none (a batch result) takes the skills its package has. A batch result keeps
    /// only skills its package did not have before the add, nor got from an earlier add of this visit (the
    /// snapshot it took `before` from may not show that add yet), and with none counts for nothing too. Rows about
    /// the package itself (`.packageOnly`) are no skill. Only a refresh started after the add settles it: one
    /// superseded by another add's refresh, or failed, leaves it waiting for the next one, and the add's words
    /// stand until then.
    func settle() {
        let store = search.store
        guard let entries = store.snapshot?.entries else { return }
        // Oldest first: a batch result reads what the visit's earlier adds of its package settled to.
        let due = unsettled.filter { store.landedRefresh > $0.value.after }
            .sorted {
                $0.value.indices.lowerBound < $1.value.indices.lowerBound
            }
        for (ticket, run) in due {
            unsettled[ticket] = nil
            settle(run.indices, packages: run.packages, from: entries)
        }
    }

    private func settle(_ indices: Range<Int>, packages: [String], from entries: [SkillEntry]) {
        for (index, package) in zip(indices, packages) {
            let skills = Self.skills(of: package, in: entries)
            let present = Set(skills)
            let named = added[index].skills
            var had = added[index].before
            if added[index].batchText != nil {
                for earlier in added[..<index] where earlier.lockName == package && !earlier.addedNothing {
                    had.formUnion(earlier.skills)
                }
            }
            let found = named.isEmpty ? skills : named.filter(present.contains)
            let new = found.filter { !had.contains($0) }
            if !named.isEmpty, new == named { continue }
            added[index].skills = new
            if !named.isEmpty, found != named {
                added[index].text = AddSkillCopy.added(package: added[index].package)
            }
            added[index].addedNothing = new.isEmpty
        }
    }

    /// The skills of `package` (a lock name, lowercased) in `entries`, without its rows about the package itself.
    private static func skills(of package: String, in entries: [SkillEntry]) -> [String] {
        entries.filter { entry in
            if case .packageOnly = entry.kind { return false }
            return entry.package?.lowercased() == package
        }
        .map(\.name)
    }

    /// One `Added` per spec: a batch's are worded by their package, the CLI's line naming only one of them.
    private func succeeded(
        _ choices: SearchStore.Choices, items: [(spec: PackageSpec, skills: [String])], runner: ActionRunner
    ) {
        let entries = search.store.snapshot?.entries ?? []
        let isBatch = items.count > 1
        let batchText = isBatch ? AddSkillCopy.added(package: AddSkillCopy.resultCount(items.count)) : nil
        for item in items {
            let package = item.spec.base
            let text = isBatch ? nil : run.headline
            let before = isBatch ? Set(Self.skills(of: item.spec.package, in: entries)) : []
            added.append(
                Added(
                    package: package, skills: item.skills, text: text ?? AddSkillCopy.added(package: package),
                    runID: run.runID, before: before, lockName: isBatch ? item.spec.package : "",
                    batchText: batchText))
        }
        search.added(choices)
        focusAfterRun = search.selectedResult == nil && search.batch.isEmpty ? .field : .results
        announcementAfterRun = status
        // The sheet went away under the run (its scope left the sidebar): nothing will close it again, so the
        // visit's toast and selection are done over, with this add in them.
        if isClosed {
            lateSelection = conclude(runner: runner)
        }
    }

    /// The footer's Cancel or Done, and Esc: stops the run while one is in flight, else closes the sheet, once,
    /// with what the visit added (`close(runner:)`, whose task it returns).
    @discardableResult func cancelOrClose(runner: ActionRunner) -> Task<Void, Never>? {
        guard !isClosed else { return nil }
        if run.canCancel {
            run.cancel()
            return nil
        }
        let selection = close(runner: runner)
        onClose()
        return selection
    }

    /// The sheet left the screen, however it was dismissed: stops the pending search and the preview's download
    /// (the consent answer still lands), and shows what the visit added if no button did (`close(runner:)`).
    @discardableResult func disappeared(runner: ActionRunner) -> Task<Void, Never>? {
        search.end()
        return close(runner: runner)
    }

    /// The sheet closes: after one add, that add's toast; after several, one summary; and the skill list selects
    /// the first skill of the last add that added one (the list is single-selection, `ScopeStore.selection` is one id). Once per
    /// visit; returns the selection's task, nil when nothing was added or the last add's skills are not known.
    @discardableResult func close(runner: ActionRunner) -> Task<Void, Never>? {
        guard !isClosed else { return nil }
        isClosed = true
        return conclude(runner: runner)
    }

    /// The visit's one toast and its selection, from everything added so far. The skill is selected at once, and
    /// again when the refreshes after this visit's runs have landed if none is selected then: a refresh that read
    /// the scope before the last add drops a selection it does not know (`ScopeStore.rebuild`).
    private func conclude(runner: ActionRunner) -> Task<Void, Never>? {
        guard let last = added.last else { return nil }
        if added.count == 1 || skillCount == 0 {
            runner.announce(
                last.batchText ?? last.text, emphasis: last.batchText == nil ? last.emphasis : [],
                id: last.runID ?? UUID())
        } else {
            runner.announce(AddSkillCopy.summary(done: skillCount, scope: ShellCopy.name(of: search.store.scope)))
        }
        guard let skill = lastSkill else { return nil }
        let store = search.store
        let runs = runs
        return Task {
            await store.select(skill)
            for run in runs {
                await run.value
            }
            // The last add may have settled meanwhile: only a skill it still names is selected.
            if store.selection == nil, let skill = self.lastSkill {
                await store.select(skill)
            }
        }
    }

    /// The first skill of the last add that has one: a batch's last result may have added none (a re-add).
    private var lastSkill: String? {
        added.last { !$0.skills.isEmpty }?.skills.first
    }

    /// The skills as agents will see them: the chosen ones, the clashing one under its new name.
    private var addedNames: [String] {
        let rename = search.clash.map { ($0.skill, search.renameTo.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return search.chosenSkills.map { name in
            if let rename, rename.0 == name, !rename.1.isEmpty { rename.1 } else { name }
        }
    }

    // MARK: - Previews

    /// Previews: the sheet after `added`, the last of them for the selection, with no command behind them.
    func preload(added: [Added]) {
        self.added = added
        if !added.isEmpty {
            search.added(search.choices)
        }
    }
}
