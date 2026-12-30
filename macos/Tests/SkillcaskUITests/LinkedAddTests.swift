import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// What a link changes in the Add Skill sheet: its footer, its default button (`AddSkillVisit`) and its words.
@Suite @MainActor struct LinkedAddTests {
    static let package = "acme/review-tools"
    static let api = Scope.project(URL(fileURLWithPath: "/tmp/work/api"))

    static func link(loadsPreview: Bool) -> AppStore.AddSkillStart {
        .link(package: package, loadsPreview: loadsPreview)
    }

    func visit(_ start: AppStore.AddSkillStart, scope: Scope = api) -> AddSkillVisit {
        let store = ScopeStore(
            scope: scope, client: FakeCLIClient(), capabilities: Capabilities(version: Capabilities.minimum)
        ) { _ in SkillText.parse("") }
        return AddSkillVisit(search: SearchStore(store: store, start: start))
    }

    @Test func addIsTheDefaultButtonOnlyInATypedSheet() {
        #expect(visit(.query(Self.package)).isAddDefault)
        for loadsPreview in [false, true] {
            let linked = visit(Self.link(loadsPreview: loadsPreview))
            #expect(!linked.isAddDefault)
            linked.search.query = "review"
            #expect(linked.isAddDefault, "the field is the user's again")
            linked.search.query = "github:" + Self.package
            #expect(linked.isAddDefault, "another source is not the link's")
            linked.search.query = Self.package
            #expect(!linked.isAddDefault, "still the name a web page chose")
            linked.search.end()
        }
    }

    @Test func theFooterNamesTheTargetOfALinkedPackage() {
        let linked = visit(Self.link(loadsPreview: false))
        #expect(
            linked.footer
                == .target(
                    "Adding writes skills.toml and skills.lock and downloads the package into api (/tmp/work/api)."))
        linked.search.query = ""
        #expect(linked.footer == .note(AddSkillCopy.footerProject))
        #expect(
            visit(Self.link(loadsPreview: false), scope: .personal).footer
                == .target(
                    "Adding writes skills.toml and skills.lock and downloads the package into My Skills, your personal skills."
                ))
    }

    /// After an add the footer says what was added; the next link's package names its target again.
    @Test func whatWasAddedGivesWayToTheNextLinksTarget() {
        let visit = visit(Self.link(loadsPreview: true))
        visit.search.preload(query: Self.package, selection: Self.package)
        let added = AddSkillVisit.Added(package: Self.package, skills: [], text: "Added acme/review-tools", runID: nil)
        visit.preload(added: [added])
        #expect(visit.footer == .added(text: added.text, emphasis: [], count: nil))
        visit.search.show(linkedPackage: "acme/pdf-tools")
        #expect(visit.footer == .target(AddSkillCopy.footerTarget(Self.api)))
        #expect(visit.closeTitle == AddSkillCopy.done)
        visit.search.end()
    }

    /// Nothing is left to check once the package was added, though Return stays off for it.
    @Test func theNoticeAsksToCheckOnlyUntilTheAdd() {
        let visit = visit(Self.link(loadsPreview: true))
        visit.search.preload(query: Self.package, selection: Self.package)
        #expect(visit.search.packageToCheck == Self.package)
        visit.search.added(visit.search.choices)
        #expect(visit.search.packageToCheck == nil && visit.search.linkedPackage == Self.package)
        #expect(!visit.isAddDefault)
        visit.search.end()
    }

    @Test func theSheetsWords() {
        #expect(
            LinkCopy.noticeTitle + " " + LinkCopy.notice(Self.package)
                == "Opened from a link. Any web page can offer one. Check that acme/review-tools is the package you want."
        )
        #expect(
            LinkCopy.opened(Self.package)
                == "Opened from a link. Check that acme/review-tools is the package you want.")
        #expect(LinkCopy.previewLoaded(Self.package, skills: 0) == "Preview of acme/review-tools loaded.")
        #expect(LinkCopy.previewLoaded(Self.package, skills: 1) == "Preview of acme/review-tools loaded. 1 skill.")
        #expect(LinkCopy.previewLoaded(Self.package, skills: 2) == "Preview of acme/review-tools loaded. 2 skills.")
    }
}
