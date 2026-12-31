import Foundation
import Observation
import SkillcaskCore
import SkillcaskDomain

/// The Add Skill sheet's state (S8): the field, the debounced `search`, the skills.sh consent,
/// the selected result and its `info` preview, the version rule, the provided skills and the rename, and the `add`
/// command they make. One per sheet presentation; reads the scope's snapshot (what is installed, the policy, the
/// repositories) and runs read-only commands through the scope's client. The mutation itself runs through
/// `SheetRun`, never here.
///
/// - Typing debounces `search --json -- <term>` by `debounce` (300 ms); a newer keystroke cancels the
///   previous task, and a generation guard drops an answer that lands after a newer query started.
/// - A source typed into the field (`PackageSpec`: `vendor/name`, `github:…`, `git:https://…`) skips search and
///   becomes the selection after the same debounce, so its preview comes straight from `info`.
/// - `info --json -- <package>` downloads the dist (about a second): it runs only for the selected result, is
///   cancelled when the selection moves, and is cached for the sheet's lifetime. After an add in this sheet the
///   added package's previews are read again when their rows are next selected (`added(_:)`); the added row
///   keeps its preview while it stays selected.
@MainActor @Observable final class SearchStore {
    /// The results column.
    enum Results: Hashable {
        /// Nothing searched: the field is empty or holds a source.
        case idle
        case searching
        case loaded(SearchDocument)
        case failed(UserMessage)
    }

    /// The preview pane.
    enum Preview: Hashable {
        /// No selection.
        case none
        case loading
        case loaded(InfoDocument)
        case failed(UserMessage)
    }

    /// A skill of the package whose name is already taken in the scope by another package (AddSkill-States "Name
    /// clash"); offered a rename only where the CLI has `add --rename`.
    struct NameClash: Hashable {
        /// The provided skill's name, the key of `--rename`.
        let skill: String
        /// The package that already installs a skill of that name.
        let existingPackage: String
        /// `<vendor>-<skill>`, as the CLI suggests it (`suggest` in `src/commands.rs`).
        let suggestion: String
    }

    /// What the user chose for an `add`: the row, and the rule, skills and name set in its preview. Not the command
    /// built from them, which also reads `info` and the scope's snapshot and so can change under the same choices.
    struct Choices: Hashable {
        let selection: String?
        let batch: [String]
        /// The chosen rule, a branch with its name; nil while the CLI's default stands.
        let rule: VersionRule?
        let excludedSkills: Set<String>
        let renameTo: String
    }

    /// What the batch pane says above the selected results, and whether Add can run.
    enum BatchState: Hashable {
        case ready
        /// The skills.toml entries of `github:` results are being read: Add waits for them.
        case checking
        /// The batch cannot be added together.
        case refused(UserMessage)
    }

    /// A source the results can be narrowed to, and how many of the loaded results it has.
    struct SourceChip: Hashable {
        /// The repository or source name, the value of `sourceFilter`.
        let name: String
        let kind: SourceKind
        let count: Int
    }

    static let defaultDebounce: Duration = .milliseconds(300)

    let store: ScopeStore
    let debounce: Duration

    // MARK: - State

    /// The field. Setting it cancels the pending search or preview and schedules the next one.
    var query: String {
        didSet {
            if query != oldValue, !isPreloading {
                queryChanged()
            }
        }
    }
    /// Every package a link put in this sheet, and whether its preview still waits for a click in the app. Kept for
    /// the sheet's lifetime: a name typed again, also after Show on another link, is still one a web page chose.
    private var linked: [String: Bool] = [:]
    private(set) var results: Results = .idle
    /// What the last `search` said about skills.sh; `.undecided` shows the consent card.
    private(set) var skillsSh: SearchDocument.SkillsSh = .unknown
    /// The consent card was answered in this sheet: it never comes back, whatever a late document says.
    private(set) var consentAnswered = false
    /// The selected result's `name`, or the source typed into the field; the key of `infos`.
    var selection: String? {
        didSet {
            if selection != oldValue, !isPreloading {
                selectionChanged()
            }
        }
    }
    /// Several results selected at once (D72), in the list's order: added together, each with the CLI's defaults.
    /// Empty for none or one, which is `selection`.
    private(set) var batch: [String] = [] {
        didSet {
            if batch != oldValue {
                justAdded = nil
                if !isPreloading {
                    readBatchEntries()
                }
            }
        }
    }
    /// The list's selection: `batch`, or `selection` alone. Several names make a batch only where the CLI takes
    /// several specs; otherwise the newly selected one is kept.
    var selections: Set<String> {
        get { batch.isEmpty ? Set(selection.map { [$0] } ?? []) : Set(batch) }
        set {
            let names = filteredResults.map(\.name).filter(newValue.contains)
            guard names.count > 1, store.capabilities.supports(.addSpecs) else {
                // In list order, so ⇧-click and ⌘A keep the same row on every launch.
                let picked = names.first { !selections.contains($0) } ?? names.first
                batch = []
                selection = picked
                return
            }
            batch = names
            selection = nil
        }
    }
    /// The results' source filter: a chip's `name`, nil for All. A new query keeps it; a filter that hides the
    /// selected result clears the selection.
    var sourceFilter: String? {
        didSet {
            if sourceFilter != oldValue, !isPreloading {
                clearHiddenSelection()
            }
        }
    }
    private(set) var infos: [String: InfoDocument] = [:]
    private(set) var infoErrors: [String: UserMessage] = [:]
    /// The version rule the popover chose; nil leaves the constraint to the CLI (`cliDefaultRule`). A `.branch`
    /// stands for `.branch(branch)`.
    var rule: VersionRule?
    /// The Branch rule's branch name.
    var branch = ""
    /// Provided skills unticked in the preview; only honoured where they can be chosen (`canChooseSkills`).
    var excludedSkills: Set<String> = []
    /// The name typed into the rename field; prefilled with the clash's suggestion.
    var renameTo = ""
    /// What was chosen for the `add` that just exited 0 for the selection (`added(_:)`); nil once the selection
    /// moved.
    private(set) var justAdded: Choices?

    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    @ObservationIgnored private(set) var infoTask: Task<Void, Never>?
    @ObservationIgnored private(set) var batchTask: Task<Void, Never>?
    /// The consent answer's run: never cancelled, so `--remember` reaches config.toml.
    @ObservationIgnored private(set) var consentTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isEnded = false
    @ObservationIgnored private var isPreloading = false

    @ObservationIgnored private var hasBegun = false
    /// Selections whose cached `info` predates their add in this sheet.
    @ObservationIgnored private var staleInfos: Set<String> = []
    /// Selections whose `info` was asked for the package's skills.toml entry (`entryTarget(for:)`), so its `source`
    /// is the entry's.
    private var entryInfos: Set<String> = []
    /// Packages (lock names) an `add` of a `github:` spec exited 0 for in this sheet: GitHub entries since.
    private var addedFromGitHub: Set<String> {
        Set(addedKinds.filter { $0.value == .github }.keys)
    }
    /// The kind of source each package (lock name) was last added from in this sheet: its entry is that kind's.
    private var addedKinds: [String: PackageSpec.Kind] = [:]
    /// The custom repository each package was last added from in this sheet; none for Packagist and VCS sources.
    private var addedRepositories: [String: String] = [:]
    /// The source `info` names for the skills.toml entry of a batch's `github:` result (`entryTarget(for:)`), by
    /// package. A failed read leaves none, and the next batch or snapshot reads it again.
    private var entrySources: [String: String] = [:]
    /// The entries `readBatchEntries` still has to read, in batch order; the one in flight is `entryInFlight`.
    private var entryQueue: [String] = []
    @ObservationIgnored private var entryInFlight: String?
    /// The entries whose last read failed, with the failure; an entry not read yet is not one of them.
    private var entryFailures: [String: CLIError] = [:]
    /// The skills.toml entries as the last snapshot showed them (`manifestKey`): `entrySources` holds for them.
    @ObservationIgnored private var manifestKey: Set<String>
    /// Bumped whenever `manifestKey` changes: a read that started before answers for an entry no longer there.
    @ObservationIgnored private var manifestGeneration = 0

    /// A store for `scope`'s sheet, with the field pre-filled (`AppStore.Sheet.addSkill`). Runs nothing until
    /// `begin()`: a view's `init` may build it more than once.
    init(
        store: ScopeStore, start: AppStore.AddSkillStart = .query(nil),
        debounce: Duration = SearchStore.defaultDebounce
    ) {
        self.store = store
        self.debounce = debounce
        self.query = start.text ?? ""
        self.manifestKey = Self.manifestKey(store.snapshot)
        if case .link(let package, let loadsPreview) = start {
            linked[package] = !loadsPreview
        }
    }

    /// The same for a sheet opened from the app with `query` in the field.
    convenience init(store: ScopeStore, query: String?, debounce: Duration = SearchStore.defaultDebounce) {
        self.init(store: store, start: .query(query), debounce: debounce)
    }

    /// The sheet appeared: a pre-filled field is searched (or previewed) at once, without the debounce, unless its
    /// preview waits for a click (`awaitsPreview`). Runs once.
    func begin() {
        guard !hasBegun else { return }
        hasBegun = true
        if !query.isEmpty {
            schedule(after: .zero)
        }
    }

    /// Load Preview on a link's package, the click its `info` waited for.
    func loadPreview() {
        guard canLoadPreview, let package = linkedPackage else { return }
        linked[package] = false
        schedule(after: .zero)
    }

    /// Show on a link that arrived while the sheet was open: its package replaces what the field held, and that
    /// click loads the preview, again when it had failed.
    func show(linkedPackage package: String) {
        linked[package] = false
        query = package
        if selection == package, infoErrors[package] != nil {
            retryPreview()
        } else {
            schedule(after: .zero)
        }
    }

    // MARK: - Derived

    /// The field read as a source; nil for a search term.
    var source: PackageSpec? {
        PackageSpec.parse(query)
    }

    /// The package in the field, when a link put it in this sheet: with any constraint, one being typed included
    /// (`vendor/name@`, which is no source yet). Another package, a search term or a `github:` source is the user's.
    var linkedPackage: String? {
        let named = query.prefix { $0 != "@" }.trimmingCharacters(in: .whitespacesAndNewlines)
        return linked[named] == nil ? nil : named
    }

    /// The field names a link's package and nothing ran for it yet: `loadPreview()`, a click in the app, starts it.
    var awaitsPreview: Bool {
        linkedPackage.flatMap { linked[$0] } ?? false
    }

    /// Whether `loadPreview()` has something to look up, for its button and for Show Link Preview: not while a
    /// constraint is half typed (`vendor/name@`).
    var canLoadPreview: Bool {
        awaitsPreview && source != nil
    }

    /// The link's package while the user is still to check that it is the one they want: until it was added.
    var packageToCheck: String? {
        justAdded == nil ? linkedPackage : nil
    }

    /// The field as a search term; nil when it is empty or a source.
    var term: String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || source != nil ? nil : trimmed
    }

    /// The results, most installs first (results without a count keep the CLI's order, after the counted ones).
    var sortedResults: [SearchDocument.Result] {
        guard case .loaded(let document) = results else { return [] }
        return document.results.enumerated()
            .sorted { lhs, rhs in
                switch (lhs.element.installs, rhs.element.installs) {
                case (let left?, let right?) where left != right: left > right
                case (.some, nil): true
                case (nil, .some): false
                default: lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }

    /// The sorted results of `sourceFilter`'s source; every result for All. A blocked repository's results show only
    /// in All.
    var filteredResults: [SearchDocument.Result] {
        guard let sourceFilter else { return sortedResults }
        return sortedResults.filter { isInChip($0, named: sourceFilter) }
    }

    /// Every loaded result, whatever the filter.
    var totalResultCount: Int {
        guard case .loaded(let document) = results else { return 0 }
        return document.results.count
    }

    /// A filter whose source has none of the loaded results: the empty state that offers Show All.
    var isFilterEmpty: Bool {
        guard case .loaded = results else { return false }
        return sourceFilter != nil && filteredResults.isEmpty
    }

    /// The header's filter chips: the allowed repositories in their order, skills.sh when it is searched, the other
    /// sources the results name (first seen first), then the active filter when nothing else matches it, so its
    /// chip stays. A blocked repository's results, and results without a source, count only in All.
    var sourceChips: [SourceChip] {
        guard case .loaded(let document) = results else { return [] }
        var chips: [(name: String, kind: SourceKind)] = repositories.filter(\.allowed).map { ($0.name, $0.kind) }
        func isChip(_ source: String) -> Bool {
            chips.contains { Self.source(source, matches: $0.name) }
        }
        if skillsSh == .enabled, !isChip("skills.sh") {
            chips.append(("skills.sh", .skillsSh))
        }
        for source in document.results.compactMap(\.source) where !isChip(source) && !isBlocked(source) {
            chips.append((source, SourceKind(parsing: source)))
        }
        if let sourceFilter, !isChip(sourceFilter) {
            chips.append((sourceFilter, SourceKind(parsing: sourceFilter)))
        }
        return chips.map { chip in
            SourceChip(
                name: chip.name, kind: chip.kind, count: document.results.count { isInChip($0, named: chip.name) })
        }
    }

    /// Whether any shown result carries an install count, so the header can say what it is sorted by.
    var isSortedByInstalls: Bool {
        filteredResults.contains { $0.installs != nil }
    }

    /// The consent card: the CLI has no `[search] skills-sh` yet and the card was not answered here.
    var showsConsent: Bool {
        guard case .loaded = results else { return false }
        return skillsSh == .undecided && !consentAnswered
    }

    /// Packages in the scope's lock (`status` entries), by lock name, lowercased.
    var installedPackages: Set<String> {
        Set(store.snapshot?.entries.compactMap { $0.package?.lowercased() } ?? [])
    }

    /// The Installed marker: the result's package is already in this scope's lock. A result that names one skill
    /// of a package (`github:owner/repo/skill`, as skills.sh lists them) is installed only when that skill is:
    /// `add` of such a spec installs that skill alone (`src/commands.rs` `add_vcs`).
    func isInstalled(_ result: SearchDocument.Result) -> Bool {
        !installedSkills(of: result).isEmpty
    }

    /// The skills the result already installs in this scope (`Already in this project as jira-cli.`): its
    /// package's, or the one skill it names. `status` prints a skill under the name it is installed as, so a skill
    /// renamed in skills.toml is not recognized as the one a result names.
    func installedSkills(of result: SearchDocument.Result) -> [String] {
        let spec = PackageSpec.parse(result.name)
        let package = spec?.package ?? result.name.lowercased()
        guard let skill = spec?.skill else {
            return store.snapshot?.entries.filter { $0.package?.lowercased() == package }.map(\.name) ?? []
        }
        return installedSkills(ofPackage: package).filter { $0 == skill }
    }

    /// The other skills of its package in this scope, for a result that names one skill which is not there itself
    /// (`This project already has pdf from anthropics/skills.`), whatever source they came from: `status` does not
    /// print one. Empty for a result that names a whole package.
    func otherInstalledSkills(of result: SearchDocument.Result) -> [String] {
        guard let spec = PackageSpec.parse(result.name), let skill = spec.skill else { return [] }
        let installed = installedSkills(ofPackage: spec.package)
        return installed.contains(skill) ? [] : installed
    }

    /// The skills of `package` (a lock name, lowercased) in this scope, without its rows about the package itself.
    private func installedSkills(ofPackage package: String) -> [String] {
        store.snapshot?.entries
            .filter { entry in
                if case .packageOnly = entry.kind { return false }
                return entry.package?.lowercased() == package
            }
            .map(\.name) ?? []
    }

    /// A result from a repository this scope's policy does not allow (`status.repositories[].allowed`).
    func isBlocked(_ result: SearchDocument.Result) -> Bool {
        result.source.map(isBlocked) ?? false
    }

    private func isBlocked(_ source: String) -> Bool {
        blockedRepositories.contains { Self.source(source, matches: $0) }
    }

    /// The result counts in the chip `name`: its source matches and is not blocked. A result without a source
    /// belongs to no chip.
    private func isInChip(_ result: SearchDocument.Result, named name: String) -> Bool {
        guard let source = result.source else { return false }
        return Self.source(source, matches: name) && !isBlocked(source)
    }

    /// A source belongs to the repository or chip of the same name ignoring case, and to nothing else: the CLI
    /// stamps each result's `source` with the repository's `name` or `skills.sh`, so there are no aliases to
    /// resolve, and a repository named `composer` stays apart from `packagist`.
    private static func source(_ source: String, matches name: String) -> Bool {
        name.caseInsensitiveCompare(source) == .orderedSame
    }

    /// The scope's repositories as the header's pills: allowed first in the CLI's order, then the blocked ones.
    var repositories: [(name: String, kind: SourceKind, allowed: Bool)] {
        let all = store.snapshot?.repositories ?? []
        return (all.filter(\.allowed) + all.filter { !$0.allowed })
            .map { ($0.name, SourceKind(parsing: $0.name), $0.allowed) }
    }

    private var blockedRepositories: [String] {
        repositories.filter { !$0.allowed }.map(\.name)
    }

    /// The selected search result among the shown ones; nil for a typed source.
    var selectedResult: SearchDocument.Result? {
        guard let selection else { return nil }
        return filteredResults.first { $0.name == selection }
    }

    /// The selection as a spec `add` takes; nil when nothing is selected or the name has no spec shape.
    var selectedSpec: PackageSpec? {
        selection.flatMap(PackageSpec.parse)
    }

    var preview: Preview {
        guard let selection else { return .none }
        if let info = infos[selection] {
            return .loaded(info)
        }
        if let error = infoErrors[selection] {
            return .failed(error)
        }
        return .loading
    }

    /// The selection's `info`, once loaded.
    var info: InfoDocument? {
        selection.flatMap { infos[$0] }
    }

    // MARK: - Version rule

    /// `policy.allow-ranges` of the scope; true unless the policy says `false`.
    var allowsRanges: Bool {
        Self.allowsRanges(store.snapshot)
    }

    /// `policy.allow-ranges` of `snapshot`; true unless the policy says `false`.
    static func allowsRanges(_ snapshot: ScopeSnapshot?) -> Bool {
        snapshot?.policy.first { $0.key == "allow-ranges" }?.value != "false"
    }

    /// The version `info` says `add` would install, when it is a number the rule can be built from. Nil hides the
    /// rule: no info yet, a git ref, a constraint typed into the field, or the version of another source's entry
    /// (`replacedSource`).
    var ruleBase: VersionRule.Base? {
        guard selectedSpec?.pinned == nil, replacedSource == nil, let version = info?.version else { return nil }
        return VersionRule.Base(version)
    }

    var cliDefaultRule: VersionRule {
        VersionRule.cliDefault(allowRanges: allowsRanges)
    }

    /// The rule the button shows: the chosen one, else what the CLI writes by default.
    var effectiveRule: VersionRule {
        if case .branch = rule {
            return .branch(branch)
        }
        return rule ?? cliDefaultRule
    }

    /// Flow-F2's rules for the selection: the version rules, Latest, and Branch for a GitHub or git source.
    var ruleOptions: [VersionRule] {
        guard let ruleBase else { return [] }
        return VersionRule.options(
            for: ruleBase, allowRanges: allowsRanges, source: selectedSpec?.kind, branch: branch)
    }

    /// The constraint appended to the spec: only for a rule the user chose; without one the CLI picks its default.
    var constraint: String? {
        guard rule != nil, let ruleBase else { return nil }
        return effectiveRule.constraint(for: ruleBase)
    }

    /// The Branch rule is chosen with a name the CLI would refuse or read as a version: Add stays disabled.
    var hasBranchProblem: Bool {
        guard ruleBase != nil, case .branch(let name) = effectiveRule else { return false }
        return !VersionRule.isValidBranch(name)
    }

    // MARK: - Provided skills and rename

    /// The provided skills can be chosen: a GitHub repository with a CLI that takes several specs (D72), one per
    /// chosen skill, not yet locked. A locked package's `info` lists the lock's skills only, so its boxes could
    /// neither show the repository's other skills nor remove one: `skillsNote` says the entry's skills are kept.
    var canChooseSkills: Bool {
        store.capabilities.supports(.addSpecs) && selectedSpec?.kind == .github && info?.locked != true
    }

    /// `add --rename`: a clashing skill can be installed under another name. Without it (0.9.4) the clash is the
    /// CLI's error and hint after Add.
    var canRename: Bool {
        store.capabilities.supports(.addRename)
    }

    /// The skills the preview lists: the package's, or only the one a `github:owner/repo/skill` spec selects
    /// (skills.sh results have that shape; `info` reads the whole repository). Once the package is locked, `info`
    /// lists the lock's skills only (`src/commands.rs` `info`), so another skill of a package that is partly in
    /// the scope is missing from it: the spec's skill is then listed by its name alone. The CLI stays the judge of
    /// whether the repository has it. While the entry is another source's (`replacedSource`), the lock's skills
    /// are that source's, not the repository's: only the spec's own skill is listed.
    var providedSkills: [InfoDocument.Skill] {
        let all = replacedSource == nil ? info?.skills ?? [] : []
        guard let skill = selectedSpec?.skill else { return all }
        let named = all.filter { $0.name == skill }
        if named.isEmpty, info?.locked == true {
            return [InfoDocument.Skill(name: skill)]
        }
        return named
    }

    /// The source of the whole repository of a `github:owner/repo/skill` selection, typed into the field to list
    /// and add its other skills (D72); nil for any other selection, and once the package is locked, when `info`
    /// would list only the skills already installed.
    var wholeRepository: String? {
        guard let spec = selectedSpec, spec.kind == .github, spec.skill != nil, info?.locked != true else {
            return nil
        }
        return spec.infoTarget
    }

    /// The line under the provided skills, which says what Add does where they cannot be chosen.
    /// - A `github:…/skill` spec adds its one skill. Next to the package's skills already in the scope only where
    ///   `add` merges it into their entry (`joinsEntry`); when the skill is there itself, nothing is added and the
    ///   entry is resolved again.
    /// - Where skills cannot be chosen a package is added whole; once it has an entry, `add` keeps that entry's skills
    ///   (`src/commands.rs` `add`, `add_vcs`), which are the ones a locked package's `info` lists.
    /// - An entry `add` replaces (`replacedSource`) keeps nothing: `entryWarning` says so.
    var skillsNote: String? {
        if let spec = selectedSpec, let skill = spec.skill {
            let installed = installedSkills(ofPackage: spec.package)
            guard joinsEntry else { return AddSkillCopy.oneSkillAdded(alongside: []) }
            return installed.contains(skill)
                ? AddSkillCopy.selectionKept : AddSkillCopy.oneSkillAdded(alongside: installed)
        }
        if canChooseSkills || replacedSource != nil {
            return nil
        }
        if existingConstraint != nil {
            return AddSkillCopy.selectionKept
        }
        return store.capabilities.supports(.addSpecs) ? AddSkillCopy.everySkillAdded : AddSkillCopy.allSkillsAdded
    }

    // MARK: - The package's entry

    /// What `info` is asked about a `github:` spec whose package this scope's skills.toml already names: the
    /// package itself, nil otherwise. `info github:owner/repo` reports `github` whatever the entry is, and
    /// `add github:…` merges only into a GitHub entry: one from a registry is replaced (`src/commands.rs` `info`,
    /// `add_vcs`). Asked by its name, `info` answers from the entry and says its source; for a GitHub entry the
    /// document is the same. A typed `@` pin is left to the repository's `info`, which a registry would refuse.
    private func entryTarget(for spec: PackageSpec, named: Set<String>) -> String? {
        guard spec.kind == .github, spec.pinned == nil else { return nil }
        return named.contains(spec.package) ? spec.package : nil
    }

    /// The source (`composer`, `git`) of the skills.toml entry that `add` of the selected `github:` spec replaces
    /// with the GitHub repository; nil when there is no such entry, it is a GitHub one, or it is not known.
    var replacedSource: String? {
        guard let selection, let spec = selectedSpec, spec.kind == .github, entryInfos.contains(selection),
            !addedFromGitHub.contains(spec.package), let source = info?.source, source != "github"
        else { return nil }
        return source
    }

    /// The warning over the preview while Add replaces the package's entry. A registry entry loses its skills to
    /// the one skill the spec names (observed: `removed alpha`); what a whole repository or a git entry keeps is
    /// not known here, so no skill is named for them.
    var entryWarning: UserMessage? {
        guard let source = replacedSource, let spec = selectedSpec else { return nil }
        let removed =
            spec.skill != nil && source != "git"
            ? installedSkills(ofPackage: spec.package).filter { $0 != spec.skill } : []
        return ErrorCopy.entryReplaced(
            package: spec.package, source: source, removed: removed, personal: store.scope.isPersonal)
    }

    /// `add` merges the selected `github:…/skill` spec into the package's entry: the entry is known to be a
    /// GitHub one, from an add in this sheet, or from its own `info` naming it in skills.toml (`why`). A package
    /// that is only a dependency has no entry to merge into.
    private var joinsEntry: Bool {
        guard let selection, let spec = selectedSpec, spec.kind == .github else { return false }
        return addedFromGitHub.contains(spec.package)
            || (entryConstraint != nil && entryInfos.contains(selection) && info?.source == "github")
    }

    /// The provided skills that will be added: every one, unless the CLI can choose and some were unticked. A
    /// `github:…/skill` spec adds its one skill.
    var chosenSkills: [String] {
        if let skill = selectedSpec?.skill {
            return [skill]
        }
        let all = providedSkills.map(\.name)
        return canChooseSkills ? all.filter { !excludedSkills.contains($0) } : all
    }

    /// The constraint of the package's existing skills.toml entry that `add` keeps when no constraint is given
    /// (`src/commands.rs` `add`); nil for an entry `add` replaces (`replacedSource`).
    var existingConstraint: String? {
        replacedSource == nil ? entryConstraint : nil
    }

    /// The constraint of the package's skills.toml entry, from `info`'s `why`
    /// (`vendor/name: in skills.toml as "^4.2"`).
    private var entryConstraint: String? {
        guard let info, let package = info.package ?? selectedSpec?.package else { return nil }
        let prefix = "\(package): in skills.toml as \""
        guard let line = info.why.first(where: { $0.hasPrefix(prefix) && $0.hasSuffix("\"") }) else { return nil }
        return String(line.dropFirst(prefix.count).dropLast())
    }

    /// The minimum release age `info` applied to the selection, when it can be known: the CLI takes a repository's
    /// own `min-release-age` before the policy's (`Manifest::min_release_age`, `src/manifest.rs`), and no `--json`
    /// document prints a repository's override, so only GitHub and git sources (resolved with the policy's age,
    /// `github::resolve`) have a known age. Registry packages, and a zero or absent policy age, give nil: the
    /// preview then says only which version will be installed.
    var knownMinimumAge: String? {
        guard let kind = selectedSpec?.kind, kind != .registry,
            let value = store.snapshot?.policy.first(where: { $0.key == "min-release-age" })?.value,
            !ScopeSnapshot.PolicyRow.isZeroAge(value)
        else { return nil }
        return value
    }

    /// The package already has a skills.toml entry or lock entry in this scope.
    var hasEntry: Bool {
        existingConstraint != nil || selectedSpec.map { installedPackages.contains($0.package) } == true
    }

    /// The entry's constraint the rule button shows while no rule was chosen; nil otherwise.
    var keptConstraint: String? {
        rule == nil ? existingConstraint : nil
    }

    /// The first chosen skill whose name another package already installs in this scope; only computed where the
    /// CLI can rename.
    var clash: NameClash? {
        guard canRename, let spec = selectedSpec, let entries = store.snapshot?.entries else { return nil }
        for skill in chosenSkills {
            if let entry = entries.first(where: { $0.name == skill }), let package = entry.package,
                package.lowercased() != spec.package
            {
                return NameClash(
                    skill: skill, existingPackage: package, suggestion: Self.suggestion(for: spec.package, skill: skill)
                )
            }
        }
        return nil
    }

    /// `<vendor>-<skill>`, every character of the vendor that is not a letter or digit turned into `-`.
    static func suggestion(for package: String, skill: String) -> String {
        let vendor = package.split(separator: "/").first.map(String.init) ?? ""
        let safe = String(vendor.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return "\(safe)-\(skill)"
    }

    // MARK: - Add

    /// The `add` command of the current choices; nil while nothing addable is selected (no spec, every provided
    /// skill unticked, an empty rename).
    var command: Invocation.Command? {
        if !batch.isEmpty {
            return batchCommand
        }
        guard let spec = selectedSpec, !hasBranchProblem else { return nil }
        let all = providedSkills.map(\.name)
        let chosen = chosenSkills
        if canChooseSkills, spec.skill == nil, !all.isEmpty, chosen.isEmpty {
            return nil
        }
        // Every skill ticked is the bare `github:owner/repo` only while the package has no entry: for a bare spec
        // `add` keeps the entry's own selection (`add_vcs`), so a skill ticked after a partial add would be dropped.
        let narrows = chosen.count < all.count || hasEntry || addedFromGitHub.contains(spec.package)
        let skills = canChooseSkills && spec.skill == nil && narrows ? chosen : []
        var rename: [String: String] = [:]
        if let clash {
            let name = renameTo.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            rename[clash.skill] = name
        }
        return .add(
            spec: spec.text(constraint: constraint), repository: repository(for: spec), adopt: false, rename: rename,
            skills: skills)
    }

    /// `add` of every result in `batch`, nil while one is not shown (a reload would lose its `--repository`), has
    /// no spec shape, or `batchState` is not `.ready`.
    private var batchCommand: Invocation.Command? {
        let sources = batchSources
        let specs = batch.compactMap(PackageSpec.parse)
        guard specs.count == batch.count, batch.allSatisfy({ sources[$0] != nil }), batchState == .ready
        else { return nil }
        return .addMany(
            specs: specs.map { $0.text(constraint: nil) },
            repository: repository(for: specs[0], source: sources[batch[0]] ?? nil))
    }

    /// The batch's state: a refusal that needs no read stands at once, before and instead of any read; then the
    /// reads of skills.toml entries; then an entry whose read failed. An entry not read yet (the results are
    /// reloading, so no read was started) keeps Add waiting as a read does.
    var batchState: BatchState {
        let named = namedPackages
        if let refusal = batchRefusal(named: named) {
            return .refused(refusal)
        }
        let unread = unreadEntries(named: named)
        if unread.contains(where: entryQueue.contains) {
            return .checking
        }
        let failed = unread.filter { entryFailures[$0] != nil }
        if let first = failed.first, let cause = entryFailures[first] {
            return .refused(AddSkillCopy.batchEntryUnread(failed, cause: ErrorCopy.message(for: cause)))
        }
        return unread.isEmpty ? .ready : .checking
    }

    /// The batch's state can change while the selection stays: a `github:` result's skills.toml entry is read,
    /// or may be read again when skills.toml changes. Only then does the pane hold room for what may come.
    var batchReadsEntries: Bool {
        !entryTargets(named: namedPackages).isEmpty
    }

    /// The batch's packages skills.toml names, the scope has, or this sheet added, in batch order: every package a
    /// refusal or the updates line may come to name.
    var batchKnownPackages: [String] {
        let named = namedPackages
        let installed = installedPackages
        var packages: [String] = []
        for spec in batch.compactMap(PackageSpec.parse)
        where named.contains(spec.package) || installed.contains(spec.package) || addedKinds[spec.package] != nil {
            if !packages.contains(spec.package) {
                packages.append(spec.package)
            }
        }
        return packages
    }

    /// What the single preview warns about is refused, without reading anything:
    /// - a custom repository's results with results of another source: `--repository` applies to every spec (D72);
    /// - two results of one package, other than different skills of one GitHub repository (which `add` merges
    ///   into one entry): `add` would keep one of them, and counts would claim two;
    /// - results whose skills.toml entry `add` may replace (`replacesEntry`), each one known named; a `github:` one
    ///   is known once its entry was read, and no read starts after one refused the batch.
    private func batchRefusal(named: Set<String>) -> UserMessage? {
        let sources = batchSources
        let specs = batch.compactMap { name in
            PackageSpec.parse(name)
                .map {
                    (name: name, spec: $0, repository: repository(for: $0, source: sources[name] ?? nil))
                }
        }
        if Set(specs.map(\.repository)).count > 1 {
            return AddSkillCopy.batchMixesRepositories
        }
        let groups = Dictionary(grouping: specs.map(\.spec), by: \.package)
        var twice: [String] = []
        for (_, spec, _) in specs where !Self.merges(groups[spec.package] ?? []) && !twice.contains(spec.package) {
            twice.append(spec.package)
        }
        if !twice.isEmpty {
            return AddSkillCopy.batchSamePackage(twice)
        }
        var replaced: [String] = []
        var results: [String] = []
        for (name, spec, repository) in specs
        where replacesEntry(spec, repository: repository, named: named) {
            results.append(name)
            if !replaced.contains(spec.package) {
                replaced.append(spec.package)
            }
        }
        return replaced.isEmpty
            ? nil : AddSkillCopy.batchHasEntry(replaced, results: results, all: results.count == batch.count)
    }

    /// The packages of the batch the scope already has (skills.toml names none it lacks), in batch order, while
    /// the batch can be added: `add` resolves their entries again, also when a result joins another skill to one
    /// (`add_vcs`), which may move their locks to a newer version. Empty under a refusal, which may name the same
    /// package, and during a check, after which one may come.
    var batchUpdates: [String] {
        guard batchState == .ready else { return [] }
        let known = installedPackages
        var packages: [String] = []
        for name in batch {
            let package = PackageSpec.packageName(of: name)
            if known.contains(package), !packages.contains(package) {
                packages.append(package)
            }
        }
        return packages
    }

    /// The shown source of each batch result, by name: nil for a result without one, no key for one not shown.
    /// Read once per batch computation rather than per row: `filteredResults` sorts every time it is read.
    var batchSources: [String: String?] {
        let wanted = Set(batch)
        var sources: [String: String?] = [:]
        for result in filteredResults where wanted.contains(result.name) {
            sources[result.name] = result.source
        }
        return sources
    }

    /// The entries of the batch's `github:` results that `readBatchEntries` reads, in batch order: what this sheet
    /// added is known without them.
    private func entryTargets(named: Set<String>) -> [String] {
        var targets: [String] = []
        for spec in batch.compactMap(PackageSpec.parse) where addedKinds[spec.package] == nil {
            if let target = entryTarget(for: spec, named: named), !targets.contains(target) {
                targets.append(target)
            }
        }
        return targets
    }

    /// The `entryTargets` whose source is not known yet.
    private func unreadEntries(named: Set<String>) -> [String] {
        entryTargets(named: named).filter { entrySources[$0] == nil }
    }

    /// One result of a package, or different skills of one GitHub repository.
    private static func merges(_ specs: [PackageSpec]) -> Bool {
        let skills = specs.compactMap { $0.kind == .github ? $0.skill : nil }
        return specs.count == 1 || (skills.count == specs.count && Set(skills).count == skills.count)
    }

    /// `add` of `spec` may replace the package's skills.toml entry (`src/commands.rs` `plan_add`, `add_vcs`,
    /// `add_git`); this sheet's own adds count as entries before the refresh shows them.
    /// - A registry name keeps any entry, unless `--repository` moves it to another repository: only a re-add from
    ///   the repository this sheet added it from is known not to.
    /// - `github:` merges only into a GitHub entry; its kind is read by `readBatchEntries` (one not read yet is
    ///   `unreadEntries`), and a pinned spec, whose entry is not asked, counts as replaced.
    /// - `git:` fails on an entry of another source.
    /// `named` is `namedPackages`, built once per pass.
    private func replacesEntry(_ spec: PackageSpec, repository: String?, named: Set<String>) -> Bool {
        let added = addedKinds[spec.package]
        guard added != nil || named.contains(spec.package) else { return false }
        switch spec.kind {
        case .registry:
            return repository != nil && (added != .registry || addedRepositories[spec.package] != repository)
        case .github:
            if let added { return added != .github }
            guard let target = entryTarget(for: spec, named: named) else { return true }
            return entrySources[target].map { $0 != "github" } ?? false
        case .git: return added != .git
        }
    }

    /// The packages this scope's skills.toml names: also an entry `status` shows as a package row only, drifted
    /// or not in the lock yet (`RemovePlan.manifestPackage`).
    private var namedPackages: Set<String> {
        Set(store.snapshot?.entries.compactMap { RemovePlan.manifestPackage(of: $0)?.lowercased() } ?? [])
    }

    /// The skills.toml entries of `snapshot`, with the state of those `status` shows drifted: a source changed
    /// outside the sheet changes it.
    private static func manifestKey(_ snapshot: ScopeSnapshot?) -> Set<String> {
        Set(
            snapshot?.entries
                .compactMap { entry in
                    guard let package = RemovePlan.manifestPackage(of: entry) else { return nil }
                    if case .packageOnly = entry.kind { return "\(package.lowercased()) \(entry.state)" }
                    return package.lowercased()
                } ?? [])
    }

    /// The choices as they stand.
    var choices: Choices {
        Choices(
            selection: selection, batch: batch, rule: rule == nil ? nil : effectiveRule, excludedSkills: excludedSkills,
            renameTo: renameTo.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The choices are those of the `add` that just succeeded: the sheet stays open on the added row, where Return
    /// would run it a second time (the CLI resolves the package again, rewrites its entry and prints `added` once
    /// more, `src/commands.rs` `add`). Another skill, rule or name is a different `add`, and so is the same one
    /// after the selection moved: then it is the re-add every installed package allows.
    var isRepeat: Bool {
        justAdded == choices
    }

    /// An `add` with `choices` exited 0 for the selection: it is not offered again while the selection stays, and
    /// every cached preview of its package (the selection, and other rows of the same repository such as
    /// `github:owner/repo/other-skill`), which says what `add` would do to a package not yet in the lock, is read
    /// again when its row is next selected.
    func added(_ choices: Choices) {
        justAdded = choices
        for name in choices.batch + (choices.selection.map { [$0] } ?? []) {
            let package = PackageSpec.packageName(of: name)
            let spec = PackageSpec.parse(name)
            let repository = spec.flatMap { self.repository(for: $0, from: name) }
            // A registry name without `--repository` keeps any entry: a GitHub one stays GitHub, and one only
            // skills.toml knows stays unknown here.
            let keepsEntry =
                spec?.kind == .registry && repository == nil
                && (addedKinds[package] != nil || namedPackages.contains(package))
            if !keepsEntry {
                addedKinds[package] = spec?.kind
                addedRepositories[package] = repository
            }
            staleInfos.formUnion(infos.keys.filter { PackageSpec.packageName(of: $0) == package })
        }
    }

    /// `--repository <name>` when the result came from a custom repository of the scope: what the user picked,
    /// not whichever repository the CLI tries first. Packagist, GitHub and git sources take no flag.
    private func repository(for spec: PackageSpec, from name: String? = nil) -> String? {
        let result = name.map { name in filteredResults.first { $0.name == name } } ?? selectedResult
        return repository(for: spec, source: result?.source)
    }

    private func repository(for spec: PackageSpec, source: String?) -> String? {
        guard spec.kind == .registry, let source, case .custom = SourceKind(parsing: source)
        else { return nil }
        return source
    }

    // MARK: - Actions

    /// Answers the consent card: runs the search again with `--skills-sh` or `--no-skills-sh` and `--remember`,
    /// which writes `[search] skills-sh` to config.toml (the Settings switch reads the same key).
    ///
    /// The answer runs in a task of its own that neither a keystroke nor closing the sheet cancels, so it always
    /// reaches config.toml; its results replace the list only while the query is still the one it answered.
    func answerConsent(include: Bool) {
        consentAnswered = true
        guard let term else { return }
        searchTask?.cancel()
        generation += 1
        let generation = generation
        results = .searching
        let command = Invocation.Command.search(query: term, skillsSh: include ? .include : .exclude, remember: true)
        consentTask = Task { [weak self] in
            guard let outcome = await self?.read(SearchDocument.self, command), let self else { return }
            if case .success(let document) = outcome {
                skillsSh = document.skillsSh
            }
            guard generation == self.generation, !isEnded else { return }
            apply(outcome)
        }
    }

    /// The sheet closed: cancels the pending search and preview; nothing new starts. The consent answer, once
    /// sent, still finishes.
    func end() {
        isEnded = true
        generation += 1
        searchTask?.cancel()
        infoTask?.cancel()
        batchTask?.cancel()
        entryQueue = []
    }

    /// Runs the current search again now (Retry after a network failure).
    func retry() {
        schedule(after: .zero)
    }

    /// Loads the selection's preview again after a failure.
    func retryPreview() {
        selectionChanged()
    }

    private func queryChanged() {
        batch = []
        selection = nil
        rule = nil
        excludedSkills = []
        schedule(after: debounce)
    }

    private func schedule(after delay: Duration) {
        guard !isEnded else { return }
        if awaitsPreview || (linkedPackage != nil && source == nil) {
            // A link's package runs nothing before its click, and its constraint nothing while it is being typed.
            searchTask?.cancel()
            generation += 1
            results = .idle
        } else if let source {
            searchTask?.cancel()
            generation += 1
            let generation = generation
            results = .idle
            searchTask = Task { [weak self] in
                guard (try? await Task.sleep(for: delay)) != nil, let self, generation == self.generation else {
                    return
                }
                selection = source.text
            }
        } else if let term {
            start(term: term, choice: nil, remember: false, after: delay)
        } else {
            searchTask?.cancel()
            generation += 1
            results = .idle
        }
    }

    private func start(term: String, choice: Invocation.SkillsShChoice?, remember: Bool, after delay: Duration) {
        searchTask?.cancel()
        generation += 1
        let generation = generation
        searchTask = Task { [weak self] in
            if delay > .zero {
                guard (try? await Task.sleep(for: delay)) != nil else { return }
            }
            guard let self, generation == self.generation, !Task.isCancelled else { return }
            results = .searching
            let outcome = await read(SearchDocument.self, .search(query: term, skillsSh: choice, remember: remember))
            guard generation == self.generation, !Task.isCancelled else { return }
            apply(outcome)
        }
    }

    private func apply(_ outcome: Result<SearchDocument, CLIError>) {
        switch outcome {
        case .success(let document):
            results = .loaded(document)
            skillsSh = document.skillsSh
            clearHiddenSelection()
            // A batch the reload kept as it was is judged again: while the list was empty no refusal that needs
            // the results' sources could stand, and no read started.
            if !batch.isEmpty {
                readBatchEntries()
            }
        case .failure(.cancelled):
            break
        case .failure(let error):
            results = .failed(ErrorCopy.message(for: error))
        }
    }

    private func selectionChanged() {
        infoTask?.cancel()
        rule = nil
        excludedSkills = []
        renameTo = ""
        justAdded = nil
        if let selection, staleInfos.remove(selection) != nil {
            infos[selection] = nil
            entryInfos.remove(selection)
        }
        guard !isEnded, let selection, infos[selection] == nil else {
            prefillRename()
            return
        }
        // A result that failed before is read again: its old error would stand beside (or over) the new answer.
        infoErrors[selection] = nil
        let named = namedPackages
        let entryTarget = selectedSpec.flatMap { self.entryTarget(for: $0, named: named) }
        let target = entryTarget ?? selectedSpec?.infoTarget ?? selection
        infoTask = Task { [weak self] in
            guard let outcome = await self?.read(InfoDocument.self, .info(.package(target))), let self,
                self.selection == selection, !Task.isCancelled, !isEnded
            else { return }
            switch outcome {
            case .success(let document):
                if entryTarget != nil {
                    entryInfos.insert(selection)
                }
                infos[selection] = document
                prefillRename()
            case .failure(.cancelled):
                break
            case .failure(let error):
                infoErrors[selection] = AddSkillCopy.previewFailure(
                    error, spec: selectedSpec, source: selectedResult?.source.map(SourceKind.init(parsing:)),
                    personal: store.scope.isPersonal)
            }
        }
    }

    /// Reads, one at a time, the `unreadEntries` for their source (`replacesEntry`). A read answers for its
    /// package in later batches too; a failed one is read again on the next call. No read starts for a batch
    /// refused anyway, nor after an answer refused it. The read in flight is never restarted: `info` downloads
    /// the dist, and a new batch, a refresh, or a refusal that lifts again, which still want the same entry, wait
    /// for it; one no longer wanted is cancelled, so the next starts now.
    private func readBatchEntries() {
        let named = namedPackages
        let unread = isEnded ? [] : unreadEntries(named: named)
        entryQueue = batchRefusal(named: named) == nil ? unread : unread.filter { $0 == entryInFlight }
        for target in entryQueue {
            entryFailures[target] = nil
        }
        if let entryInFlight, !entryQueue.contains(entryInFlight) {
            batchTask?.cancel()
            batchTask = nil
            self.entryInFlight = nil
        }
        guard batchTask == nil, !entryQueue.isEmpty else { return }
        batchTask = Task { [weak self] in
            while let target = self?.entryQueue.first, let generation = self?.manifestGeneration {
                self?.entryInFlight = target
                guard let outcome = await self?.read(InfoDocument.self, .info(.package(target))), let self,
                    !Task.isCancelled
                else { return }
                entryInFlight = nil
                // skills.toml changed while `info` ran: the answer may be the old entry's, and `snapshotChanged`
                // queued the entry again.
                guard generation == manifestGeneration else { continue }
                switch outcome {
                case .success(let document): entrySources[target] = document.source ?? ""
                case .failure(let error): entryFailures[target] = error
                }
                entryQueue.removeAll { $0 == target }
                if batchRefusal(named: namedPackages) != nil {
                    entryQueue = []
                }
            }
            self?.batchTask = nil
        }
    }

    /// Retry on the refusal of an entry that could not be read.
    func retryBatchEntries() {
        readBatchEntries()
    }

    /// The scope's snapshot changed under the open sheet: skills.toml may name a batch result's package now, and
    /// an entry read before may have another source.
    func snapshotChanged() {
        let key = Self.manifestKey(store.snapshot)
        if key != manifestKey {
            manifestKey = key
            manifestGeneration += 1
            entrySources = [:]
            entryFailures = [:]
        }
        if !batch.isEmpty {
            readBatchEntries()
        }
    }

    /// Drops a selected result the filter or a new document no longer shows; never selects one. A typed source
    /// (`results == .idle`) is left alone.
    private func clearHiddenSelection() {
        guard case .loaded = results else { return }
        let shown = Set(filteredResults.map(\.name))
        if !batch.isEmpty {
            // Also after a reload that kept every row: the batch follows the list's new order.
            selections = Set(batch).intersection(shown)
        } else if let selection, !shown.contains(selection) {
            self.selection = nil
        }
    }

    private func prefillRename() {
        renameTo = clash?.suggestion ?? ""
    }

    private func read<T: Decodable & Sendable>(
        _ type: T.Type, _ command: Invocation.Command
    ) async -> Result<T, CLIError> {
        let client = store.client
        do {
            let invocation = try Invocation(command, in: store.scope, capabilities: store.capabilities)
            return .success(try await client.document(type, for: invocation))
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Previews

    /// Previews and the render tool: a state without running anything.
    func preload(
        query: String, results: Results = .idle, skillsSh: SearchDocument.SkillsSh = .unknown,
        consentAnswered: Bool = false, selection: String? = nil, batch: [String] = [], info: InfoDocument? = nil,
        infoError: UserMessage? = nil, entrySources: [String: String] = [:], checkingEntries: Bool = false,
        failedEntries: CLIError? = nil
    ) {
        isPreloading = true
        hasBegun = true
        defer { isPreloading = false }
        searchTask?.cancel()
        infoTask?.cancel()
        self.query = query
        self.results = results
        self.skillsSh = skillsSh
        self.consentAnswered = consentAnswered
        self.selection = selection
        self.batch = batch
        self.entrySources.merge(entrySources) { $1 }
        entryQueue = checkingEntries ? unreadEntries(named: namedPackages) : []
        if let failedEntries {
            for target in unreadEntries(named: namedPackages) {
                entryFailures[target] = failedEntries
            }
        }
        if let selection {
            infos[selection] = info
            infoErrors[selection] = infoError
        }
        prefillRename()
    }
}
