import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// What the strip says about a held link and which of its buttons can be pressed (`LinkOffer`, `LinkCopy`).
@Suite @MainActor struct LinkOfferTests {
    typealias Block = ToolbarRules.AddSkillBlock
    static let package = "acme/review-tools"
    static let api = Scope.project(URL(fileURLWithPath: "/tmp/work/api"))

    static func offer(
        _ held: LinkInbox.Held?, _ block: Block? = nil, scope: Scope? = api, isRunning: Bool = false
    ) -> LinkOffer? {
        LinkOffer(held: held, blockedBy: block, scope: scope, isRunning: isRunning)
    }

    static func waiting(_ block: Block?, scope: Scope? = api, isRunning: Bool = false) throws -> LinkOffer {
        try #require(offer(.waiting(package: package), block, scope: scope, isRunning: isRunning))
    }

    @Test func nothingIsDrawnWithoutALink() {
        #expect(Self.offer(nil) == nil && Self.offer(nil, .addSkillOpen) == nil)
    }

    /// A sheet that is about to open by itself is announced on screen, and can be dismissed.
    @Test func aLinkThatOpensByItselfSaysWhatItWaitsFor() throws {
        let held = LinkInbox.Held.opening(package: Self.package, until: .now)
        let starting = try #require(Self.offer(held, .noScope, scope: nil))
        #expect(starting.title == "Link to acme/review-tools" && !starting.canShow && starting.place == .list)
        #expect(starting.text == "Add Skill opens as soon as Skillcask has started.")
        #expect(Self.offer(held, .loading)?.text == "Add Skill opens as soon as Skillcask has read api.")
    }

    /// One strip at a time: the open Add Skill sheet has it, and otherwise the skills list.
    @Test func theStripIsInTheSheetOnlyWhileAddSkillIsOpen() {
        for held in [LinkInbox.Held.waiting(package: Self.package), .invalid] {
            #expect(Self.offer(held)?.place == .list)
            for block in Block.allCases {
                #expect(Self.offer(held, block)?.place == (block == .addSkillOpen ? .sheet : .list), "\(block)")
            }
        }
    }

    /// Whatever covers the strip says itself why the link waits.
    @Test func aSheetOverTheStripHasANote() throws {
        for block in Block.allCases where block != .presenting && block != .onboarding {
            #expect(try Self.waiting(block).note == nil, "\(block)")
        }
        #expect(
            try Self.waiting(.presenting).note
                == "The link to acme/review-tools is waiting. Finish or close this sheet to show its preview.")
        #expect(
            try Self.waiting(.onboarding, scope: nil).note
                == "The link to acme/review-tools is waiting until the command-line tool is ready.")
        #expect(Self.offer(.invalid, .presenting)?.note == nil)
    }

    @Test func aFilePanelIsNamedOnceNothingElseIsInTheWay() throws {
        let held = LinkInbox.Held.waiting(package: Self.package, behindPanel: true)
        let ready = try #require(Self.offer(held))
        #expect(ready.canShow)
        #expect(ready.text == "A file panel was open, so this link had to wait. Show its preview to add it to api.")
        #expect(Self.offer(held, .busy)?.text == LinkCopy.waiting(in: Self.api, blockedBy: .busy))
    }

    @Test func showPreviewIsEnabledOnlyWhenAddSkillCanOpen() throws {
        let ready = try Self.waiting(nil)
        #expect(ready.canShow && ready.package == Self.package)
        #expect(ready.title == "Link to acme/review-tools")
        #expect(ready.text == "Show its preview to add it to api.")
        #expect(ready.spoken == "Link to acme/review-tools. Show its preview to add it to api.")
        for block in Block.allCases where block != .addSkillOpen {
            let blocked = try Self.waiting(block)
            #expect(!blocked.canShow && blocked.title == ready.title && blocked.text != ready.text, "\(block)")
        }
    }

    @Test(arguments: [
        (Block.presenting, "Finish what is open in this window to show its preview."),
        (.onboarding, "You can show the preview when the command-line tool is ready."),
        (.noScope, "Skillcask is still starting."),
        (.folderMissing, "The folder of api was not found. Choose another scope in the sidebar."),
        (.notSetUp, "api isn’t set up yet. Set it up, or choose another scope in the sidebar."),
        (.busy, "A command is still running. You can show the preview when it has finished."),
        (.loading, "Skillcask is still reading api."),
        (.notLoaded, "The skills of api could not be read. Refresh, or choose another scope in the sidebar."),
    ])
    func aBlockedLinkSaysWhy(block: Block, text: String) throws {
        #expect(try Self.waiting(block).text == text)
    }

    @Test func mySkillsAreNamedAsSuch() throws {
        #expect(try Self.waiting(nil, scope: .personal).text == "Show its preview to add it to My Skills.")
        #expect(
            try Self.waiting(.notSetUp, scope: .personal).text
                == "My Skills isn’t set up yet. Set it up, or choose a project in the sidebar.")
        #expect(
            try Self.waiting(.notLoaded, scope: .personal).text
                == "My Skills could not be read. Refresh, or choose a project in the sidebar.")
    }

    @Test func anOpenAddSkillSheetIsAskedNotReplaced() throws {
        let asks = try Self.waiting(.addSkillOpen)
        #expect(asks.canShow && asks.title == "A link asks for acme/review-tools.")
        #expect(asks.text == "Showing it replaces what this sheet shows.")
        #expect(asks.spoken == asks.title + " " + asks.text)
        let adding = try Self.waiting(.addSkillOpen, isRunning: true)
        #expect(!adding.canShow && adding.text == "You can show it when this add has finished.")
    }

    @Test(arguments: [nil, Block.addSkillOpen, .notSetUp])
    func anInvalidLinkCanOnlyBeDismissed(block: Block?) throws {
        let offer = try #require(Self.offer(.invalid, block))
        #expect(offer.package == nil && !offer.canShow)
        #expect(offer.title == "This link isn’t valid.")
        #expect(
            offer.text == "It may be mistyped or made for a newer version of Skillcask. Nothing was opened.")
    }

    @Test func theOfferFollowsTheApp() throws {
        let app = Boot.fixtures().app
        let runner = ActionRunner(queue: MutationQueue())
        #expect(app.linkOffer(runner: runner) == nil)
        let reading = try #require(runner.beginReading(in: Boot.websiteScope))
        app.receive(.package(Self.package), runner: runner)
        #expect(app.linkOffer(runner: runner)?.text == LinkCopy.waiting(in: Boot.apiScope, blockedBy: .busy))
        runner.endReading(reading)
        #expect(app.linkOffer(runner: runner)?.canShow == true)
        app.showLink(runner: runner)
        #expect(app.linkOffer(runner: runner) == nil, "the sheet shows it")
    }

    /// The tool is missing: nothing is starting, and nothing goes on until the user acts.
    @Test func onboardingIsNotCalledStarting() async throws {
        let app = await OnboardingTests.missingApp()
        let runner = ActionRunner(queue: MutationQueue())
        app.receive(.package(Self.package), runner: runner)
        let offer = try #require(app.linkOffer(runner: runner))
        #expect(offer.text == "You can show the preview when the command-line tool is ready.")
        #expect(offer.note != nil && !offer.canShow)
    }
}
