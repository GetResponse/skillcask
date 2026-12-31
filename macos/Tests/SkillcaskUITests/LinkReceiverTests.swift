import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// The way of a URL from the application delegate to the stores, over a fake main window. What macOS and SwiftUI do
/// with a URL can only be seen in a built app.
@Suite @MainActor struct LinkReceiverTests {
    /// A main window that comes forward once it is there.
    @MainActor final class FakeWindow {
        var exists = false
        var opened = 0
        /// It appears by itself after this many looks in vain; nil when it never does.
        var appearsAfter: Int?
        var isHidden = false
        var isModal = false
        var raised = 0

        func bringForward() -> Bool {
            if let left = appearsAfter {
                appearsAfter = left - 1
                exists = exists || left == 0
            }
            guard exists, !isHidden else { return false }
            raised += 1
            return true
        }
    }

    let window = FakeWindow()

    func receiver() -> LinkReceiver {
        let system = LinkReceiver.System(
            bringForward: window.bringForward, isHidden: { [window] in window.isHidden },
            unhide: { [window] in window.isHidden = false }, isModal: { [window] in window.isModal })
        let receiver = LinkReceiver(scheme: "skillcask", interval: .zero, system: system)
        receiver.openWindows { [window] in
            window.opened += 1
            window.exists = true
        }
        return receiver
    }

    static func url(_ package: String) throws -> URL {
        try #require(URL(string: "skillcask://add?package=\(package)"))
    }

    @Test func aLinkBeforeTheWindowIsHeldAndOnlyTheNewestIsDelivered() async throws {
        let receiver = receiver()
        var delivered: [AddLink] = []
        receiver.receive([try Self.url("acme/pdf-tools")])
        receiver.receive([try Self.url("vendor/name"), try Self.url("acme/review-tools")])
        await receiver.showing?.value
        receiver.attach { link, _ in delivered.append(link) }
        #expect(delivered == [.package("acme/review-tools")])
        receiver.attach { link, _ in delivered.append(link) }
        #expect(delivered.count == 1, "a second window gets no link twice")
        receiver.receive([try Self.url("acme%2Fpdf-tools")])
        #expect(delivered.last == .package("acme/pdf-tools"), "an attached app gets a link at once")
        #expect(window.opened == 1)
    }

    @Test func aURLThatIsNoAddLinkIsDeliveredAsInvalid() throws {
        let receiver = receiver()
        var delivered: [AddLink] = []
        receiver.attach { link, _ in delivered.append(link) }
        receiver.receive([try #require(URL(string: "skillcask://remove?package=acme/review-tools"))])
        receiver.receive([])
        #expect(delivered == [.invalid])
    }

    @Test func anOpenWindowComesForwardAndNoneIsOpened() async throws {
        window.exists = true
        let receiver = receiver()
        receiver.attach { _, _ in }
        receiver.receive([try Self.url("acme/review-tools")])
        await receiver.showing?.value
        #expect(window.opened == 0 && receiver.showing == nil)
    }

    @Test func aWindowIsOpenedWhenEveryOneIsClosed() async throws {
        let receiver = receiver()
        receiver.attach { _, _ in }
        receiver.receive([try Self.url("acme/review-tools")])
        receiver.receive([try Self.url("acme/pdf-tools")])
        await receiver.showing?.value
        #expect(window.opened == 1, "two links in a row share the window")
    }

    /// At launch macOS may still restore the window: opening one would make two.
    @Test func aWindowAboutToAppearIsWaitedFor() async throws {
        window.appearsAfter = LinkReceiver.attempts - 1
        let receiver = receiver()
        receiver.receive([try Self.url("acme/review-tools")])
        await receiver.showing?.value
        #expect(window.exists && window.opened == 0)
    }

    /// A hidden app gets its own window back, which may take a moment, rather than a second one.
    @Test func aHiddenAppIsShownAgain() async throws {
        window.isHidden = true
        window.appearsAfter = LinkReceiver.attempts - 1
        let receiver = receiver()
        receiver.attach { _, _ in }
        receiver.receive([try Self.url("acme/review-tools")])
        await receiver.showing?.value
        #expect(!window.isHidden && window.raised == 1 && window.opened == 0)
    }

    /// `open -a Skillcask <folder>` comes the same way, and is no link that is not valid.
    @Test func filesAndForeignURLsAreIgnored() async throws {
        window.exists = true
        let receiver = receiver()
        var delivered: [AddLink] = []
        receiver.attach { link, _ in delivered.append(link) }
        let folder = URL(fileURLWithPath: "/tmp/work/api")
        receiver.receive([folder])
        receiver.receive([try #require(URL(string: "https://add?package=acme/review-tools"))])
        #expect(delivered.isEmpty && receiver.showing == nil && window.raised == 0)
        receiver.receive([try #require(URL(string: "SKILLCASK://add?package=acme/review-tools")), folder])
        #expect(delivered == [.package("acme/review-tools")])
    }

    /// The window is not raised over a file panel but once it closed, opened if need be; the link says it met one.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aFilePanelStaysInFrontUntilItCloses(hasWindow: Bool) async throws {
        window.exists = hasWindow
        window.isModal = true
        let receiver = receiver()
        var behindPanel: [Bool] = []
        receiver.attach { behindPanel.append($1.isBehindPanel) }
        receiver.receive([try Self.url("acme/review-tools")])
        for _ in 0..<50 { await Task.yield() }
        #expect(window.raised == 0 && window.opened == 0)
        window.isModal = false
        await receiver.showing?.value
        #expect(window.raised == 1 && window.opened == (hasWindow ? 0 : 1))
        receiver.receive([try Self.url("acme/review-tools")])
        #expect(behindPanel == [true, false])
        await receiver.showing?.value
    }

    @Test func theSchemeIsTheOneTheBundleRegisters() {
        let info: [String: Any] = [
            "CFBundleURLTypes": [
                ["CFBundleURLName": "com.example.add", "CFBundleURLSchemes": ["skillcask-poc"]] as [String: Any]
            ]
        ]
        #expect(LinkReceiver.scheme(in: info) == "skillcask-poc")
        #expect(LinkReceiver.scheme(in: [:]) == "skillcask" && LinkReceiver.scheme(in: nil) == "skillcask")
    }
}
