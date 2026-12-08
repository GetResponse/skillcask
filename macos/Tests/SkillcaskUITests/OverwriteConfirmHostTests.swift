import AppKit
import Foundation
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing
import Vision

@testable import SkillcaskUI

/// The Review Update sheet's Update as AppKit draws it, pressed in a window on screen, over a scope with a skill
/// changed on disk: the click asks "Update and replace edited files?" and runs nothing; Cancel runs nothing; the
/// dialog's own Update runs `update` once. The dialog's buttons are pressed as the user presses them, so the yes is
/// tried in whatever order SwiftUI sets the binding back and runs the action. No time is waited for: the run is
/// met at a gate and its end at the sheet's close.
@Suite(.serialized) @MainActor struct OverwriteConfirmHostTests {
    let client = FakeCLIClient()
    let scope = Scope.project(URL(fileURLWithPath: "/tmp/overwrite-confirm-host"))
    let capabilities = Capabilities(version: Capabilities.minimum)
    /// The footer's height at most (its `padding: 12px 20px` around two lines of text): the Update button is the
    /// only "Update" drawn that low, the title's being at the top.
    static let footerHeight: CGFloat = 56

    /// The middle of the footer button titled `title`, in window coordinates, read back from the pixels.
    static func footerButton(_ title: String, in view: NSView) -> CGPoint? {
        let size = view.bounds.size
        for line in OverviewLayoutCostTests.lines(in: view) {
            guard let range = line.string.range(of: title),
                let box = try? line.boundingBox(for: range)?.boundingBox
            else { continue }
            let midY: CGFloat = (box.minY + box.height / 2) * size.height
            guard midY < footerHeight else { continue }
            let midX: CGFloat = (box.minX + box.width / 2) * size.width
            return CGPoint(x: midX, y: midY)
        }
        return nil
    }

    /// One click on the footer's Update, then a few turns for what it starts.
    static func pressUpdate(in window: NSWindow, _ view: NSView) async throws {
        let point = try #require(footerButton("Update", in: view), "the footer draws no Update button")
        OverviewLayoutCostTests.click(window, at: point)
        await DetailFixHostTests.idle(window, view)
    }

    @Test(.timeLimit(.minutes(1))) func theSheetsUpdateAsksAndRunsOnlyFromTheYes() async throws {
        _ = NSApplication.shared
        let command = Invocation.Command.update(packages: ["anthropics/skills"])
        let held = Gate()
        await client.lines(command, in: scope, ["updated anthropics/skills 1.2.0 -> 1.4.0"], gate: held)
        await client.json(.status, in: scope, ScopeStoreTests.status([("pdf", "1.4.0")]))
        await client.json(.audit, in: scope, ScopeStoreTests.emptyAudit)
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)

        let store = ScopeStore(scope: scope, client: client, capabilities: capabilities) { _ in SkillText.parse("") }
        store.preload(snapshot: DetailFixTests.edited)
        let runner = ActionRunner(queue: MutationQueue())
        let review = ReviewStore(package: "anthropics/skills", store: store)
        review.preload(DesignFixtures.pdfDiff)
        let run = SheetRun()
        let (closes, closed) = AsyncStream<Void>.makeStream()
        let sheet = ReviewUpdateSheet(
            target: .package("anthropics/skills", version: "1.4.0", reviewOnly: false), store: store,
            onClose: { closed.yield() }, review: review, run: run)
        let view = NSHostingView(rootView: sheet.environment(runner))
        view.frame = NSRect(origin: .zero, size: Size.reviewSheet)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        // Closed by the test, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        defer { window.close() }
        ActivityDrawerHostTests.settle(window, view)

        // The click asks, and nothing runs.
        try await Self.pressUpdate(in: window, view)
        let asked = try #require(DetailFixHostTests.confirmation(of: window), "the click opened no confirmation")
        #expect(asked.texts.contains("Update and replace edited files?"), "\(asked.texts)")
        #expect(asked.texts.contains(OverwriteConfirmTests.updateMessage), "\(asked.texts)")
        #expect(Set(asked.buttons.map(\.title)) == ["Update", "Cancel"])
        #expect(asked.buttons.first { $0.title == "Update" }?.hasDestructiveAction == true)
        #expect(await client.commands.isEmpty, "nothing runs before the yes")
        #expect(review.overwriteQuestion != nil && !run.isRunning && runner.activity.isEmpty)

        // Cancel runs nothing.
        try #require(asked.buttons.first { $0.title == "Cancel" }).performClick(nil)
        await DetailFixHostTests.idle(window, view)
        #expect(window.attachedSheet == nil && review.overwriteQuestion == nil)
        #expect(await client.commands.isEmpty)
        #expect(!run.isRunning && runner.activity.isEmpty)

        // Asked again; the dialog's Update runs `update`, once.
        try await Self.pressUpdate(in: window, view)
        let again = try #require(DetailFixHostTests.confirmation(of: window), "the click opened no confirmation")
        try #require(again.buttons.first { $0.title == "Update" }).performClick(nil)
        ActivityDrawerHostTests.settle(window, view)
        await held.arrived()
        #expect(run.isRunning && review.overwriteQuestion == nil)
        await held.open()
        for await _ in closes {
            break
        }
        let commands: [Invocation.Command] = await client.commands
        let updates: [Invocation.Command] = commands.filter { $0 == command }
        #expect(updates.count == 1)
        #expect(runner.activity.count == 1)
    }
}
