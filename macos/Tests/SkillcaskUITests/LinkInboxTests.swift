import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// What becomes of a link, by `LinkInbox` alone. `AppStoreLinksTests` feeds it the app's real state.
@Suite struct LinkInboxTests {
    typealias Block = ToolbarRules.AddSkillBlock
    static let review = "acme/review-tools"
    static let pdf = "acme/pdf-tools"
    static let arrived = ContinuousClock.now

    static func inbox(holding link: AddLink, blockedBy block: Block, isBehindPanel: Bool = false) -> LinkInbox {
        var inbox = LinkInbox()
        inbox.receive(link, arrival: LinkArrival(at: arrived, isBehindPanel: isBehindPanel))
        let opens = inbox.opensNow(blockedBy: block, at: arrived)
        #expect(!opens)
        return inbox
    }

    @Test func aLinkOpensAtOnceWhenNothingBlocksIt() {
        var inbox = LinkInbox()
        inbox.receive(.package(Self.review))
        #expect(inbox.opensNow(blockedBy: nil) == true)
        #expect(inbox.take() == Self.review)
        #expect(inbox.held == nil && inbox.shown == Self.review)
        #expect(inbox.opensNow(blockedBy: nil) == false, "a link opens once")
    }

    @Test(arguments: [Block.noScope, .loading])
    func aLinkOpensByItselfOnceTheAppHasStarted(block: Block) {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: block)
        #expect(inbox.opensUntil == Self.arrived + LinkInbox.openingLimit)
        #expect(inbox.opensNow(blockedBy: nil, at: Self.arrived + .seconds(9)) == true)
    }

    /// No sheet comes up minutes later: at the limit the link waits, whether the app is ready by then or not.
    @Test(arguments: [nil, Block.noScope, .loading])
    func aStartThatTakesTooLongLeavesTheLinkWaiting(block: Block?) {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: .noScope)
        #expect(inbox.opensNow(blockedBy: block, at: Self.arrived + LinkInbox.openingLimit) == false)
        #expect(inbox.held == .waiting(package: Self.review))
        #expect(inbox.opensNow(blockedBy: nil, at: Self.arrived) == false, "only a click opens it from here on")
    }

    @Test(arguments: Block.allCases.filter { !$0.isStartingUp })
    func aLinkThatMetAnythingElseWaitsForAClick(block: Block) {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: block)
        #expect(inbox.held == .waiting(package: Self.review))
        #expect(inbox.opensNow(blockedBy: nil) == false, "no sheet comes up by itself later")
        #expect(inbox.package == Self.review)
        // The same when it met it only after the app had started.
        var starting = Self.inbox(holding: .package(Self.review), blockedBy: .noScope)
        #expect(starting.opensNow(blockedBy: block, at: Self.arrived) == false)
        #expect(starting.held == .waiting(package: Self.review))
    }

    @Test func aLinkBehindAFilePanelWaitsAlsoInAnIdleApp() {
        var inbox = LinkInbox()
        inbox.receive(.package(Self.review), arrival: LinkArrival(isBehindPanel: true))
        #expect(inbox.opensNow(blockedBy: nil) == false)
        #expect(inbox.held == .waiting(package: Self.review, behindPanel: true))
    }

    /// The panel was opened while the app was starting: the link waits once it would open, for good.
    @Test func aFilePanelOpenedDuringTheStartKeepsTheLinkWaiting() {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: .loading)
        #expect(inbox.opensNow(blockedBy: .loading, isBehindPanel: true, at: Self.arrived) == false)
        #expect(inbox.opensUntil != nil, "a panel closed before the scope is read was in nobody's way")
        #expect(inbox.opensNow(blockedBy: nil, isBehindPanel: true, at: Self.arrived) == false)
        #expect(inbox.held == .waiting(package: Self.review, behindPanel: true))
        #expect(inbox.opensNow(blockedBy: nil, at: Self.arrived) == false, "only a click opens it from here on")
    }

    /// Out of time under a panel: the link waits, and names the panel only when nothing else was in the way.
    @Test(arguments: [(nil, true), (.noScope, false), (.loading, false)] as [(Block?, Bool)])
    func theLimitUnderAFilePanelLeavesTheLinkWaiting(block: Block?, namesPanel: Bool) {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: .noScope)
        let limit = Self.arrived + LinkInbox.openingLimit
        #expect(inbox.opensNow(blockedBy: block, isBehindPanel: true, at: limit) == false)
        #expect(inbox.held == .waiting(package: Self.review, behindPanel: namesPanel))
    }

    @Test func theNewestLinkReplacesTheOneHeld() {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: .busy)
        inbox.receive(.package(Self.pdf))
        #expect(inbox.package == Self.pdf)
        inbox.receive(.invalid)
        #expect(inbox.held == .invalid && inbox.package == nil)
        inbox.receive(.package(Self.review))
        #expect(inbox.package == Self.review)
    }

    @Test func theSameLinkAgainChangesNothing() {
        let before = Self.inbox(holding: .package(Self.review), blockedBy: .busy)
        var inbox = before
        inbox.receive(.package(Self.review))
        #expect(inbox.opensNow(blockedBy: .busy) == false)
        #expect(inbox.held == before.held)
    }

    @Test func aLinkForThePackageTheSheetShowsAsksForNothing() {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: .busy)
        inbox.take()
        inbox.receive(.package(Self.review))
        #expect(inbox.held == nil && inbox.shown == Self.review)
        inbox.receive(.package(Self.pdf))
        inbox.receive(.package(Self.review))
        #expect(inbox.held == nil, "the newest link is the one already shown")
        inbox.sheetMovedOn()
        inbox.receive(.package(Self.review))
        #expect(inbox.package == Self.review, "the sheet shows something else by now")
    }

    /// The user typed the link's name again after another: it is what the sheet shows, so nothing asks for it.
    @Test func thePackageTypedAgainIsTheOneShown() {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: .addSkillOpen)
        inbox.sheetShows(Self.pdf)
        #expect(inbox.package == Self.review && inbox.shown == Self.pdf)
        inbox.sheetShows(Self.review)
        #expect(inbox.held == nil && inbox.shown == Self.review)
    }

    @Test func dismissForgetsTheLink() {
        var inbox = Self.inbox(holding: .package(Self.review), blockedBy: .notSetUp)
        inbox.dismiss()
        #expect(inbox == LinkInbox())
        inbox.receive(.invalid)
        inbox.dismiss()
        #expect(inbox == LinkInbox())
        #expect(inbox.take() == nil && inbox.shown == nil)
    }

    /// The message is about a link that just came; one from before the sheet says nothing in it.
    @Test func anOldInvalidLinkIsForgottenWhenAddSkillOpens() {
        var inbox = LinkInbox()
        inbox.receive(.invalid)
        inbox.sheetOpened()
        #expect(inbox.held == nil)
        inbox.receive(.invalid)
        #expect(inbox.held == .invalid, "it came while the sheet is open")
        inbox.receive(.package(Self.review), arrival: LinkArrival(isBehindPanel: true))
        inbox.sheetOpened()
        #expect(inbox.package == Self.review, "a valid one is offered in the sheet")
    }

    @Test func aLinkIsAnnouncedOnceAndNotWhileItOpensByItself() {
        var inbox = LinkInbox()
        #expect(inbox.announceOnce() == false)
        inbox.receive(.package(Self.review), arrival: LinkArrival(at: Self.arrived))
        #expect(inbox.announceOnce() == false, "its sheet says it")
        #expect(inbox.opensNow(blockedBy: .busy, at: Self.arrived) == false)
        #expect(inbox.announceOnce() == true)
        #expect(inbox.announceOnce() == false, "a second window says nothing")
        inbox.receive(.package(Self.review), arrival: LinkArrival(at: Self.arrived))
        #expect(inbox.opensNow(blockedBy: .busy, at: Self.arrived) == false)
        #expect(inbox.announceOnce() == false, "the same link again is no news")
        inbox.dismiss()
        inbox.receive(.package(Self.review), arrival: LinkArrival(isBehindPanel: true))
        #expect(inbox.announceOnce() == true)
        inbox.receive(.invalid)
        #expect(inbox.announceOnce() == true)
    }
}
