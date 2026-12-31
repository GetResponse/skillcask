import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// The Add Skill sheet's source filter: the chips with their per-source counts, the filtered and sorted results, the
/// selection a filter hides, the filter surviving a new query, the header and empty-state copy, and what the sheet
/// draws of them. Client-side only: every test filters one `search --json` document. The scope is the api board's snapshot, whose repositories
/// are packagist and acme (allowed) and github (blocked).
@Suite @MainActor struct AddSkillSourceFilterTests {
    typealias Chip = SearchStore.SourceChip

    let client = FakeCLIClient()
    let scope = Scope.project(URL(fileURLWithPath: "/tmp/add-source-filter-tests"))
    static let searchJira = Invocation.Command.search(query: "jira", skillsSh: nil, remember: false)
    static let searchPdf = Invocation.Command.search(query: "pdf", skillsSh: nil, remember: false)

    /// Every source kind the chips know: packagist, acme (also as `ACME`), skills.sh, a source matching no repository
    /// (`internal`) and a result without `source`.
    static let mixedJSON = """
        {"results":[\
        {"name":"netresearch/agent-jira-skill","description":null,"source":"packagist","installs":4100},\
        {"name":"acme/jira-triage","description":null,"source":"acme","installs":38},\
        {"name":"github:ankit/jira-helper","description":null,"source":"skills.sh","installs":900},\
        {"name":"atlassian/jira-cli-skill","description":null,"source":"packagist","installs":2200},\
        {"name":"acme/jira-board","description":null,"source":"ACME","installs":null},\
        {"name":"team/jira-internal","description":null,"source":"internal","installs":null},\
        {"name":"kolya/jira-to-md","description":null,"installs":610}\
        ],"skills-sh":true}
        """
    /// A later query's answer: packagist and skills.sh only.
    static let pdfJSON = """
        {"results":[\
        {"name":"anthropics/pdf","description":null,"source":"packagist","installs":120},\
        {"name":"github:anthropics/skills/pdf","description":null,"source":"skills.sh","installs":5000}\
        ],"skills-sh":true}
        """
    /// acme's results carry no install count.
    static let uncountedAcmeJSON = """
        {"results":[\
        {"name":"netresearch/agent-jira-skill","description":null,"source":"packagist","installs":4100},\
        {"name":"acme/jira-triage","description":null,"source":"acme","installs":null},\
        {"name":"acme/jira-board","description":null,"source":"acme","installs":null}\
        ],"skills-sh":true}
        """

    /// One Packagist result, with skills.sh on or off in config.toml.
    static func packagistOnlyJSON(skillsSh: Bool) -> String {
        """
        {"results":[{"name":"netresearch/agent-jira-skill","description":null,"source":"packagist",\
        "installs":null}],"skills-sh":\(skillsSh)}
        """
    }

    func search(debounce: Duration = .zero) -> SearchStore {
        let capabilities = Capabilities(version: Capabilities.minimum)
        let store = ScopeStore(scope: scope, client: client, capabilities: capabilities) { _ in SkillText.parse("") }
        store.preload(snapshot: DesignFixtures.api)
        return SearchStore(store: store, debounce: debounce)
    }

    /// A store showing `json` for "jira", with skills.sh as the document says.
    func loaded(_ json: String = Self.mixedJSON, selection: String? = nil) -> SearchStore {
        let search = search()
        let document = DesignFixtures.decode(SearchDocument.self, json: json)
        search.preload(
            query: "jira", results: .loaded(document), skillsSh: document.skillsSh, selection: selection)
        return search
    }

    /// A scope whose only repositories are `repositories`, in that order: Composer repositories, except those `types`
    /// names another type for.
    static func snapshot(
        _ repositories: [(name: String, allowed: Bool)], types: [String: String] = [:]
    ) -> ScopeSnapshot {
        let rows = repositories.map {
            let type = types[$0.name] ?? "composer"
            return #"{"name":"\#($0.name)","type":"\#(type)","url":"https://example.com/","allowed":\#($0.allowed)}"#
        }
        let status = DesignFixtures.decode(
            StatusDocument.self,
            json: #"{"ok":true,"entries":[],"repositories":[\#(rows.joined(separator: ","))]}"#)
        return ScopeSnapshot(status: status, audit: nil, doctor: nil, outdated: nil)
    }

    /// A store on a scope with `repositories`, showing `json` for "jira".
    func loaded(
        _ json: String, repositories: [(name: String, allowed: Bool)], types: [String: String] = [:]
    ) -> SearchStore {
        let search = loaded(json)
        search.store.preload(snapshot: Self.snapshot(repositories, types: types))
        return search
    }

    /// The body of the empty state for what `search` holds.
    static func emptyBody(_ search: SearchStore) -> String {
        AddSkillCopy.noResultsBody(searched: search.searchedSources.map(\.name), skillsSh: search.skillsShNote)
    }

    /// The words the whole sheet draws for `search`, read back from its pixels.
    static func drawn(_ search: SearchStore) -> String {
        MissingFolderHostTests.words(
            AddSkillSheet(search: search).environment(ActionRunner(queue: MutationQueue())), size: Size.addSkillSheet
        )
        .joined(separator: " ")
    }

    // MARK: - Chips

    @Test func chipsAreTheAllowedRepositoriesThenSkillsShThenUnmatchedSourcesWithTheirCounts() {
        let json = """
            {"results":[\
            {"name":"team/jira-internal","description":null,"source":"internal","installs":null},\
            {"name":"github:ankit/jira-helper","description":null,"source":"skills.sh","installs":900},\
            {"name":"acme/jira-triage","description":null,"source":"acme","installs":38},\
            {"name":"acme/jira-board","description":null,"source":"ACME","installs":null},\
            {"name":"netresearch/agent-jira-skill","description":null,"source":"packagist","installs":4100}\
            ],"skills-sh":true}
            """
        let search = loaded(
            json, repositories: [("packagist", true), ("acme", true), ("github", true)],
            types: ["github": "github"])
        #expect(
            search.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 1),
                Chip(name: "acme", kind: .custom("acme"), count: 2),
                Chip(name: "skills.sh", kind: .skillsSh, count: 1),
                Chip(name: "internal", kind: .custom("internal"), count: 1),
            ], "whatever the order of the results")
    }

    @Test func aRepositorySearchNeverAsksIsNotAChip() {
        let search = loaded(
            Self.pdfJSON,
            repositories: [("packagist", true), ("acme", true), ("github", true), ("team/tools", true)],
            types: ["github": "github", "team/tools": "git"])
        #expect(
            search.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 1),
                Chip(name: "acme", kind: .custom("acme"), count: 0),
                Chip(name: "skills.sh", kind: .skillsSh, count: 1),
            ], "acme is searched and found nothing; github and the git skill are never searched")
    }

    @Test func aComposerRepositoryNamedGithubIsAChip() {
        let search = loaded(
            Self.packagistOnlyJSON(skillsSh: false), repositories: [("packagist", true), ("github", true)])
        #expect(
            search.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 1),
                Chip(name: "github", kind: .github, count: 0),
            ], "the type decides, not the name")
    }

    @Test func skillsShIsNoChipWhileGitHubIsBlockedWhosePillSaysWhy() {
        let search = loaded(
            Self.packagistOnlyJSON(skillsSh: true), repositories: [("packagist", true), ("github", false)],
            types: ["github": "github"])
        #expect(search.sourceChips == [Chip(name: "packagist", kind: .packagist, count: 1)])
        #expect(search.repositories.filter { !$0.allowed }.map(\.name) == ["github"], "the pill")
    }

    @Test func skillsShIsNoChipInAScopeWithoutGitHub() {
        let search = loaded(Self.packagistOnlyJSON(skillsSh: true), repositories: [("packagist", true)])
        #expect(search.sourceChips == [Chip(name: "packagist", kind: .packagist, count: 1)], "github = false")
    }

    @Test func aBlockedRepositoryIsNotAChip() {
        let search = loaded()
        #expect(search.repositories.contains { $0.name == "github" && !$0.allowed }, "api's policy blocks github")
        #expect(!search.sourceChips.contains { $0.name == "github" || $0.kind == .github })
    }

    @Test func aBlockedComposerRepositoryIsNeitherAChipNorNamedInTheEmptyState() {
        let search = loaded(
            Self.packagistOnlyJSON(skillsSh: false), repositories: [("packagist", true), ("acme", false)])
        #expect(search.sourceChips == [Chip(name: "packagist", kind: .packagist, count: 1)], "acme gets a pill")
        #expect(Self.emptyBody(search) == "in packagist.")
    }

    @Test func aComposerRepositoryNamedGithubDoesNotMakeSkillsShAsked() {
        let search = loaded(
            Self.packagistOnlyJSON(skillsSh: true), repositories: [("packagist", true), ("github", true)])
        #expect(search.sourceChips.map(\.name) == ["packagist", "github"], "the type decides, not the name")
        #expect(Self.emptyBody(search).hasPrefix("in packagist and github. skills.sh was not searched"))
    }

    @Test func aResultFromTheBlockedRepositoryIsNoChipAndCountsOnlyInTheTotal() {
        let json = """
            {"results":[\
            {"name":"netresearch/agent-jira-skill","description":null,"source":"packagist","installs":4100},\
            {"name":"github:ankit/jira-helper","description":null,"source":"github","installs":900}\
            ],"skills-sh":false}
            """
        let search = loaded(json)
        #expect(search.isBlocked(search.sortedResults[1]), "github is blocked")
        #expect(
            search.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 1),
                Chip(name: "acme", kind: .custom("acme"), count: 0),
            ])
        #expect(search.totalResultCount == 2)
    }

    @Test func skillsShIsAChipOnlyWhenEnabled() {
        let packagist = Chip(name: "packagist", kind: .packagist, count: 1)
        func chips(skillsSh: Bool) -> [Chip] {
            loaded(
                Self.packagistOnlyJSON(skillsSh: skillsSh), repositories: [("packagist", true), ("github", true)],
                types: ["github": "github"]
            )
            .sourceChips
        }
        #expect(chips(skillsSh: false) == [packagist])
        #expect(
            chips(skillsSh: true) == [packagist, Chip(name: "skills.sh", kind: .skillsSh, count: 0)],
            "asked, and found nothing")
    }

    @Test func aResultWithoutASourceCountsOnlyInTheTotal() {
        let search = loaded()
        #expect(search.totalResultCount == 7)
        #expect(search.sourceChips.map(\.count).reduce(0, +) == 6, "kolya/jira-to-md has no source")
    }

    @Test func aSourceMatchesItsChipByNameIgnoringCaseOnly() {
        let search = loaded()
        search.sourceFilter = "acme"
        #expect(search.filteredResults.map(\.name) == ["acme/jira-triage", "acme/jira-board"], "ACME is acme")
        let json = """
            {"results":[\
            {"name":"netresearch/agent-jira-skill","description":null,"source":"packagist","installs":null},\
            {"name":"atlassian/jira-cli-skill","description":null,"source":"composer","installs":null}\
            ],"skills-sh":false}
            """
        let aliased = loaded(json)
        #expect(
            aliased.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 1),
                Chip(name: "acme", kind: .custom("acme"), count: 0),
                Chip(name: "composer", kind: .packagist, count: 1),
            ], "composer is no alias of packagist")
        aliased.sourceFilter = "packagist"
        #expect(aliased.filteredResults.map(\.name) == ["netresearch/agent-jira-skill"])
    }

    @Test func unmatchedSourcesOfOneKindAreChipsOfTheirOwn() {
        let json = """
            {"results":[\
            {"name":"team/a","description":null,"source":"foo.git","installs":null},\
            {"name":"team/b","description":null,"source":"bar.git","installs":null},\
            {"name":"team/c","description":null,"source":"foo.git","installs":null},\
            {"name":"atlassian/jira-cli-skill","description":null,"source":"composer","installs":null}\
            ],"skills-sh":false}
            """
        let search = loaded(json)
        #expect(
            search.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 0),
                Chip(name: "acme", kind: .custom("acme"), count: 0),
                Chip(name: "foo.git", kind: .git, count: 2),
                Chip(name: "bar.git", kind: .git, count: 1),
                Chip(name: "composer", kind: .packagist, count: 1),
            ])
        search.sourceFilter = "bar.git"
        #expect(search.filteredResults.map(\.name) == ["team/b"])
    }

    @Test func aRepositoryNamedComposerCountsOnlyItsOwnResults() {
        let json = """
            {"results":[\
            {"name":"netresearch/agent-jira-skill","description":null,"source":"packagist","installs":null},\
            {"name":"atlassian/jira-cli-skill","description":null,"source":"composer","installs":null}\
            ],"skills-sh":false}
            """
        let search = loaded(json, repositories: [("packagist", true), ("composer", true)])
        #expect(
            search.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 1),
                Chip(name: "composer", kind: .packagist, count: 1),
            ])
    }

    @Test func aRepositoryNamedSkillsShIsTheOneSkillsShChip() {
        let json = """
            {"results":[{"name":"github:ankit/jira-helper","description":null,"source":"skills.sh",\
            "installs":null}],"skills-sh":true}
            """
        let search = loaded(
            json, repositories: [("packagist", true), ("skills.sh", true), ("github", true)],
            types: ["github": "github"])
        #expect(
            search.sourceChips == [
                Chip(name: "packagist", kind: .packagist, count: 0),
                Chip(name: "skills.sh", kind: .skillsSh, count: 1),
            ])
    }

    @Test func aFilteredRepositoryThatBecomesBlockedShowsAndCountsNothing() {
        let json = """
            {"results":[\
            {"name":"netresearch/agent-jira-skill","description":null,"source":"packagist","installs":4100},\
            {"name":"github:ankit/jira-helper","description":null,"source":"github","installs":900}\
            ],"skills-sh":false}
            """
        let search = loaded(json, repositories: [("packagist", true), ("github", true)])
        search.sourceFilter = "github"
        #expect(search.filteredResults.map(\.name) == ["github:ankit/jira-helper"], "github is allowed")
        search.store.preload(snapshot: DesignFixtures.api)
        #expect(search.filteredResults.isEmpty, "api blocks github")
        #expect(search.sourceChips.last == Chip(name: "github", kind: .github, count: 0), "the active chip stays")
        #expect(search.totalResultCount == 2)
        #expect(search.isFilterEmpty)
    }

    // MARK: - Filtered results

    @Test func noFilterShowsEveryResultSortedByInstalls() {
        let search = loaded()
        #expect(search.sourceFilter == nil)
        #expect(search.filteredResults == search.sortedResults)
        #expect(search.filteredResults.count == search.totalResultCount)
    }

    @Test func aFilterKeepsOnlyItsSourceStillSortedByInstalls() {
        let search = loaded()
        search.sourceFilter = "packagist"
        #expect(search.filteredResults.map(\.installs) == [4100, 2200])
        #expect(search.totalResultCount == 7, "the total ignores the filter")
        #expect(search.isSortedByInstalls)
    }

    @Test func sortedByInstallsIsFalseWhenTheFilterLeavesOnlyUncountedResults() {
        let search = loaded(Self.uncountedAcmeJSON)
        #expect(search.isSortedByInstalls)
        search.sourceFilter = "acme"
        #expect(search.filteredResults.count == 2)
        #expect(!search.isSortedByInstalls)
    }

    // MARK: - Selection

    @Test func aFilterThatHidesTheSelectionClearsIt() {
        let search = loaded(selection: "acme/jira-triage")
        search.sourceFilter = "packagist"
        #expect(search.selection == nil)
        #expect(search.selectedResult == nil)
    }

    @Test func aFilterThatShowsTheSelectionKeepsIt() {
        let search = loaded(selection: "acme/jira-triage")
        search.sourceFilter = "acme"
        #expect(search.selection == "acme/jira-triage")
        #expect(search.selectedResult?.name == "acme/jira-triage")
    }

    @Test func aFilterNeverSelectsAResult() {
        let search = loaded()
        search.sourceFilter = "skills.sh"
        #expect(search.filteredResults.count == 1)
        #expect(search.selection == nil && search.selectedResult == nil)
    }

    @Test func theSelectedResultIsLookedUpInTheFilteredResults() {
        let search = loaded(selection: "acme/jira-triage")
        #expect(search.selectedResult?.name == "acme/jira-triage")
        search.sourceFilter = "skills.sh"
        #expect(search.selectedResult == nil)
    }

    @Test func aFilterKeepsATypedSourceSelection() {
        let search = search()
        search.preload(query: "acme/jira-triage", results: .idle, selection: "acme/jira-triage")
        search.sourceFilter = "packagist"
        #expect(search.selection == "acme/jira-triage")
    }

    @Test(.timeLimit(.minutes(1))) func aNewDocumentThatHidesTheSelectionClearsIt() async {
        await client.json(Self.searchJira, in: scope, Self.mixedJSON)
        await client.json(Self.searchJira, in: scope, Self.pdfJSON)
        let search = search()
        search.query = "jira"
        await search.searchTask?.value
        search.selection = "acme/jira-triage"
        search.retry()
        await search.searchTask?.value
        #expect(search.sortedResults.count == 2, "the second document landed")
        #expect(search.selection == nil)
        #expect(search.selectedResult == nil)
    }

    // MARK: - Across queries

    @Test(.timeLimit(.minutes(1))) func theFilterSurvivesANewQuery() async {
        await client.json(Self.searchJira, in: scope, Self.mixedJSON)
        await client.json(Self.searchPdf, in: scope, Self.pdfJSON)
        let search = search(debounce: .milliseconds(50))
        search.query = "jira"
        await search.searchTask?.value
        search.sourceFilter = "skills.sh"
        search.query = "p"
        search.query = "pdf"
        await search.searchTask?.value
        #expect(search.sourceFilter == "skills.sh")
        #expect(search.filteredResults.map(\.name) == ["github:anthropics/skills/pdf"])
        #expect(!search.isFilterEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aNewQueryWithoutResultsForTheFilterIsAnEmptyFilterThatKeepsItsChip() async {
        await client.json(Self.searchJira, in: scope, Self.mixedJSON)
        await client.json(Self.searchPdf, in: scope, Self.pdfJSON)
        let search = search()
        search.query = "jira"
        await search.searchTask?.value
        search.sourceFilter = "internal"
        search.query = "pdf"
        await search.searchTask?.value
        #expect(search.sourceFilter == "internal")
        #expect(search.filteredResults.isEmpty && search.totalResultCount == 2)
        #expect(search.isFilterEmpty)
        #expect(search.sourceChips.last == Chip(name: "internal", kind: .custom("internal"), count: 0))
        search.sourceFilter = nil
        #expect(!search.sourceChips.contains { $0.name == "internal" }, "once cleared, its chip goes")
    }

    @Test func anEmptyFilterNeedsALoadedDocumentAndAFilter() {
        let search = loaded()
        #expect(!search.isFilterEmpty, "no filter")
        search.sourceFilter = "skills.sh"
        #expect(!search.isFilterEmpty, "skills.sh has a result")
        let idle = self.search()
        idle.sourceFilter = "skills.sh"
        #expect(!idle.isFilterEmpty, "nothing loaded")
    }

    @Test func aNewSheetStartsWithoutAFilter() {
        #expect(search().sourceFilter == nil)
    }

    // MARK: - Copy

    @Test func resultCountReadsShownOfTotalOnlyWhenFiltered() {
        #expect(AddSkillCopy.results(shown: 20, total: 20) == "20 results")
        #expect(AddSkillCopy.results(shown: 1, total: 1) == "1 result")
        #expect(AddSkillCopy.results(shown: 3, total: 20) == "3 of 20 results")
    }

    @Test func emptyFilterCopyNamesTheSourceAndTheResultsElsewhere() {
        #expect(AddSkillCopy.noResultsFrom("Packagist") == "No results from Packagist")
        #expect(AddSkillCopy.resultsElsewhere(20) == "20 results from other sources.")
        #expect(AddSkillCopy.resultsElsewhere(1) == "1 result from another source.")
        #expect(AddSkillCopy.resultsElsewhere(0) == "Nothing matched in any source.")
        #expect(EmptyCopy.showAll == "Show All")
    }

    @Test func theEmptyStateNamesTheSourcesSearchAskedAndWhySkillsShWasNot() {
        let off = " skills.sh is off; turn it on in Settings › Search to include it."
        let notSearched =
            " skills.sh was not searched: its skills are on GitHub, which is not an allowed source here."
        /// The body for a scope with `names` allowed beside a git skill, and GitHub allowed, blocked or absent (nil).
        func body(_ names: [String], skillsSh: Bool?, github: Bool? = true) -> String {
            let search = loaded(
                #"{"results":[],"skills-sh":\#(skillsSh.map(String.init) ?? "null")}"#,
                repositories: names.map { ($0, true) } + [("team/tools", true)]
                    + (github.map { [("github", $0)] } ?? []),
                types: ["github": "github", "team/tools": "git"])
            return Self.emptyBody(search)
        }
        for (names, list) in [(["packagist"], "in packagist"), (["acme", "packagist"], "in acme and packagist")] {
            #expect(body(names, skillsSh: false) == "\(list).\(off)")
            #expect(body(names, skillsSh: nil) == "\(list).")
            for github in [false, nil] {
                #expect(body(names, skillsSh: true, github: github) == "\(list).\(notSearched)")
                #expect(body(names, skillsSh: false, github: github) == "\(list).", "turning it on changes nothing")
                #expect(body(names, skillsSh: nil, github: github) == "\(list).")
            }
        }
        #expect(body(["packagist"], skillsSh: true) == "in packagist and skills.sh.")
        #expect(body(["acme", "packagist"], skillsSh: true) == "in acme, packagist and skills.sh.")
        #expect(body([], skillsSh: true) == "in skills.sh.")
        #expect(body([], skillsSh: false) == "No source was searched.\(off)")
        #expect(body([], skillsSh: nil) == "No source was searched.")
        for github in [false, nil] {
            #expect(body([], skillsSh: true, github: github) == "No source was searched.\(notSearched)")
            #expect(body([], skillsSh: false, github: github) == "No source was searched.")
            #expect(body([], skillsSh: nil, github: github) == "No source was searched.")
        }
    }

    /// The consent card's answer always finishes; when it lands under a newer query's results, those were searched
    /// without skills.sh.
    @Test func skillsShIsNoSourceOfResultsSearchedBeforeItWasTurnedOn() {
        let search = search()
        search.store.preload(
            snapshot: Self.snapshot([("packagist", true), ("github", true)], types: ["github": "github"]))
        let undecided = DesignFixtures.decode(SearchDocument.self, json: #"{"results":[],"skills-sh":null}"#)
        search.preload(query: "jira", results: .loaded(undecided), skillsSh: .enabled)
        #expect(search.sourceChips == [Chip(name: "packagist", kind: .packagist, count: 0)])
        #expect(Self.emptyBody(search) == "in packagist.")
    }

    // MARK: - Drawn

    /// The opposite state is held against it, so a missing pill is the state and not words the reader cannot read.
    @Test(.timeLimit(.minutes(1))) func theSheetDrawsThePillOfABlockedGitHub() {
        func text(gitHubAllowed: Bool) -> String {
            Self.drawn(
                loaded(
                    Self.packagistOnlyJSON(skillsSh: true),
                    repositories: [("packagist", true), ("github", gitHubAllowed)], types: ["github": "github"]))
        }
        let blocked = text(gitHubAllowed: false)
        #expect(blocked.contains("blocked by policy"), "\(blocked)")
        let allowed = text(gitHubAllowed: true)
        #expect(!allowed.contains("blocked by policy"), "\(allowed)")
    }

    @Test(.timeLimit(.minutes(1))) func theSheetsEmptyStateNamesOnlyAskedSourcesAndSaysWhySkillsShWasNot() {
        let text = Self.drawn(
            loaded(
                #"{"results":[],"skills-sh":true}"#,
                repositories: [("packagist", true), ("github", false), ("team/tools", true)],
                types: ["github": "github", "team/tools": "git"]))
        #expect(text.contains("in packagist"), "\(text)")
        #expect(!text.contains("packagist and"), "the git skill was not asked: \(text)")
        #expect(text.contains("was not searched"), "\(text)")
    }

    // MARK: - Chip bar

    @Test func aChipIsActiveForItsFilterIgnoringCaseAndATapOnTheActiveChipClearsIt() {
        let acme = Chip(name: "acme", kind: .custom("acme"), count: 2)
        #expect(SourceFilterBar.isActive(acme, filter: "ACME") && !SourceFilterBar.isActive(acme, filter: nil))
        #expect(SourceFilterBar.filter(afterTapping: acme, current: nil) == "acme")
        #expect(SourceFilterBar.filter(afterTapping: acme, current: "packagist") == "acme")
        #expect(SourceFilterBar.filter(afterTapping: acme, current: "acme") == nil)
    }

    @Test func aChipWithoutResultsIsDisabledUnlessActive() {
        let github = Chip(name: "github", kind: .github, count: 0)
        #expect(!SourceFilterBar.isEnabled(github, isActive: false))
        #expect(SourceFilterBar.isEnabled(github, isActive: true))
        #expect(SourceFilterBar.isEnabled(Chip(name: "packagist", kind: .packagist, count: 1), isActive: false))
    }

    @Test func chipAccessibilityReadsTheCountAndTheSource() {
        #expect(SourceFilterBar.accessibilityValue(20) == "20 results")
        #expect(SourceFilterBar.accessibilityValue(1) == "1 result")
        #expect(AddSkillCopy.filterHint("skills.sh") == "Shows only results from skills.sh")
        #expect(AddSkillCopy.filterLabel == "Filter by source")
    }

    @Test func theEmptyFilterNamesItsChipsSourceLabel() {
        let search = loaded()
        search.sourceFilter = "Packagist"
        #expect(SourceFilterBar.label(of: "Packagist", in: search.sourceChips) == "Packagist")
        #expect(SourceFilterBar.label(of: "acme", in: search.sourceChips) == "acme")
        #expect(SourceFilterBar.label(of: "skills.sh", in: []) == "skills.sh")
    }

    @Test func theSummaryShowsForResultsOrAnActiveFilter() {
        let empty = DesignFixtures.decode(SearchDocument.self, json: #"{"results":[],"skills-sh":true}"#)
        let some = DesignFixtures.decode(SearchDocument.self, json: Self.pdfJSON)
        #expect(AddSkillSheet.showsSummary(results: .loaded(some), filter: nil))
        #expect(!AddSkillSheet.showsSummary(results: .loaded(empty), filter: nil))
        #expect(AddSkillSheet.showsSummary(results: .loaded(empty), filter: "packagist"))
        #expect(!AddSkillSheet.showsSummary(results: .searching, filter: "packagist"))
        #expect(!AddSkillSheet.showsSummary(results: .idle, filter: nil))
    }
}
