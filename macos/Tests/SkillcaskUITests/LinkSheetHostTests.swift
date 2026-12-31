import AppKit
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The Add Skill sheet of a link in an offscreen window, with real key events: the system draws a button whose
/// key is Return as the default one, whatever its modifiers, so what Return does is pinned on the drawn sheet.
@Suite(.serialized) @MainActor struct LinkSheetHostTests {
    static let package = "acme/review-tools"
    static let info = #"{"package":"acme/review-tools","version":"1.2.0","skills":[{"name":"review-pr"}]}"#
    static let second = "acme/pdf-tools"
    let client = FakeCLIClient()
    let runner = ActionRunner(queue: MutationQueue())
    let scope = Scope.project(URL(fileURLWithPath: "/tmp/link-sheet-tests"))

    static let link = AppStore.AddSkillStart.link(package: package, loadsPreview: false)

    func search(_ start: AppStore.AddSkillStart) async -> SearchStore {
        await client.json(.info(.package(Self.package)), in: scope, Self.info)
        let store = ScopeStore(
            scope: scope, client: client, capabilities: Capabilities(version: Capabilities.minimum)
        ) { _ in SkillText.parse("") }
        store.preload(snapshot: DesignFixtures.api)
        return SearchStore(store: store, start: start, debounce: .zero)
    }

    /// The sheet in a window; `app` holds the links that arrive meanwhile.
    func window(_ search: SearchStore, app: AppStore? = nil) -> NSWindow {
        _ = NSApplication.shared
        let sheet = AddSkillSheet(search: search).environment(runner).environment(app)
        let host = NSHostingView(rootView: sheet)
        host.frame = NSRect(origin: .zero, size: Size.addSkillSheet)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Closed by the test, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        settle(window)
        return window
    }

    func settle(_ window: NSWindow) {
        for _ in 0..<4 {
            if let host = window.contentView {
                ActivityDrawerHostTests.settle(window, host)
            }
        }
    }

    static func key(
        _ key: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false, in window: NSWindow
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: isRepeat, keyCode: code))
    }

    func pressReturn(
        _ modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false, in window: NSWindow
    ) async throws {
        try await press("\r", code: 36, modifiers, isRepeat: isRepeat, in: window)
    }

    /// Load Preview's key, and that of Show for a second link.
    func pressShow(in window: NSWindow) async throws {
        try await press("n", code: 45, [.command, .shift], in: window)
    }

    /// A key as the keyboard sends it: a key equivalent first, then a key press to the field.
    func press(
        _ key: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false, in window: NSWindow
    ) async throws {
        let event = try Self.key(key, code: code, modifiers, isRepeat: isRepeat, in: window)
        if !window.performKeyEquivalent(with: event) {
            window.sendEvent(event)
        }
        settle(window)
        for _ in 0..<50 { await Task.yield() }
    }

    /// Clicks into the field, at its end, and types `text`.
    func type(_ text: String, in window: NSWindow) async throws {
        let field = try #require(Self.field(in: window.contentView))
        window.makeFirstResponder(field)
        field.currentEditor()?.moveToEndOfDocument(nil)
        for character in text {
            try await press(String(character), code: 0, [], in: window)
        }
    }

    static func field(in view: NSView?) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view?.subviews.lazy.compactMap(field(in:)).first
    }

    static func rests(in view: NSView?) -> [KeyboardRest.RestView] {
        guard let view else { return [] }
        return (view as? KeyboardRest.RestView).map { [$0] } ?? view.subviews.flatMap(rests(in:))
    }

    /// Waits for the run of an Add that was pressed: it passes the queue and the client off the main actor.
    func untilAdded(in window: NSWindow) async {
        while await adds() == 0, !Task.isCancelled {
            settle(window)
            await Task.yield()
        }
    }

    func adds() async -> Int {
        await client.commands.count { if case .add = $0 { true } else { false } }
    }

    func loaded(_ search: SearchStore) async {
        await search.searchTask?.value
        await search.infoTask?.value
    }

    /// The Return that answered the browser's question may still be down when the sheet opens.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func returnDoesNothingInALinkedSheet(isInField: Bool) async throws {
        let search = await search(Self.link)
        let window = window(search)
        defer { window.close() }
        window.orderFrontRegardless()
        settle(window)
        #expect(window.firstResponder is KeyboardRest.RestView, "keys meant for another app would edit the name")
        if isInField {
            window.makeFirstResponder(Self.field(in: window.contentView))
        }
        for isRepeat in [false, true, true, true, false] {
            try await pressReturn(isRepeat: isRepeat, in: window)
        }
        await loaded(search)
        settle(window)
        #expect(await client.commands.isEmpty && search.awaitsPreview)

        try await pressShow(in: window)
        try await pressShow(in: window)
        await loaded(search)
        settle(window)
        #expect(await client.commands == [.info(.package(Self.package))])
        for isRepeat in [false, true, true] {
            try await pressReturn(isRepeat: isRepeat, in: window)
        }
        #expect(await client.commands.count == 1, "Return added a package a web page chose")
        try await pressReturn(.command, in: window)
        await untilAdded(in: window)
        #expect(await adds() == 1, "Command-Return adds")
    }

    /// Pinning a version, or a stray space, leaves the package the one a web page chose.
    @Test(.timeLimit(.minutes(1)), arguments: [" ", "@1.2.0"])
    func typingAfterTheNameKeepsReturnFromAdding(text: String) async throws {
        let spec = Self.package + text.trimmingCharacters(in: .whitespaces)
        await client.json(.info(.package(spec)), in: scope, Self.info)
        let search = await search(Self.link)
        let window = window(search)
        defer { window.close() }
        try await type(text, in: window)
        await loaded(search)
        #expect(search.query == Self.package + text)
        #expect(await client.commands.isEmpty, "nothing runs before the click")
        try await pressReturn(in: window)
        await loaded(search)
        #expect(await client.commands.isEmpty, "nor on Return")
        try await pressShow(in: window)
        await loaded(search)
        settle(window)
        #expect(await client.commands == [.info(.package(spec))])
        try await pressReturn(in: window)
        #expect(await adds() == 0)
        try await pressReturn(.command, in: window)
        await untilAdded(in: window)
        #expect(await adds() == 1)
    }

    /// A space before the constraint is no source, and no search term either.
    @Test(.timeLimit(.minutes(1))) func aSpaceBeforeTheConstraintRunsNothing() async throws {
        let search = await search(Self.link)
        let window = window(search)
        defer { window.close() }
        try await type(" @1.2.0", in: window)
        try await pressReturn(in: window)
        try await pressReturn(.command, in: window)
        try await pressShow(in: window)
        await loaded(search)
        #expect(search.query == Self.package + " @1.2.0" && search.linkedPackage == Self.package)
        #expect(await client.commands.isEmpty)
    }

    /// The first link's name typed after Show on a second one is still a name a web page chose.
    @Test(.timeLimit(.minutes(1))) func theFirstLinksNameTypedAfterTheSecondNeverAddsByReturn() async throws {
        await client.json(.info(.package(Self.second)), in: scope, #"{"package":"acme/pdf-tools","skills":[]}"#)
        let search = await search(Self.link)
        let window = window(search)
        defer { window.close() }
        search.show(linkedPackage: Self.second)
        await loaded(search)
        settle(window)
        search.query = "acme"
        settle(window)
        await loaded(search)
        try await type("/review-tools", in: window)
        await loaded(search)
        let info = Invocation.Command.info(.package(Self.package))
        #expect(search.query == Self.package && search.awaitsPreview)
        #expect(await !client.commands.contains(info), "nothing looked it up before the click")
        try await pressReturn(in: window)
        await loaded(search)
        #expect(await !client.commands.contains(info), "nor on Return")
        try await pressShow(in: window)
        await loaded(search)
        settle(window)
        #expect(await client.commands.contains(info))
        try await pressReturn(in: window)
        #expect(await adds() == 0, "Return added a package a web page chose")
    }

    /// The keyboard rests outside the field, and Tab, Shift-Tab and a click leave with the Tab order a typed sheet has.
    @Test(.timeLimit(.minutes(1)), arguments: [Leaving.tab, .backTab, .click])
    func theKeyboardGetsFromItsRestIntoTheField(leaving: Leaving) async throws {
        let search = await search(Self.link)
        let window = window(search)
        defer { window.close() }
        // On screen: AppKit decides who gets the keyboard, and builds the Tab order, when a window is first shown.
        window.orderFrontRegardless()
        settle(window)
        #expect(window.firstResponder is KeyboardRest.RestView)
        try await press("x", code: 7, [], in: window)
        #expect(search.query == Self.package, "a stray key edits nothing")
        switch leaving {
        case .tab: try await press("\t", code: 48, [], in: window)
        case .backTab: try await press("\u{19}", code: 48, .shift, in: window)
        case .click: window.makeFirstResponder(Self.field(in: window.contentView))
        }
        // With macOS's Keyboard navigation off the field is the only stop, so both directions end there.
        if leaving != .backTab || !NSApp.isFullKeyboardAccessEnabled {
            #expect(window.firstResponder is NSTextView)
        }
        #expect(window.contentView?.nextValidKeyView === Self.field(in: window.contentView))
    }

    enum Leaving { case tab, backTab, click }

    @Test(.timeLimit(.minutes(1))) func returnAddsInATypedSheet() async throws {
        let search = await search(.query(Self.package))
        search.begin()
        await loaded(search)
        let window = window(search)
        defer { window.close() }
        #expect(window.firstResponder is NSTextView, "the field has the keyboard")
        #expect(Self.rests(in: window.contentView).map(\.acceptsFirstResponder) == [false])
        try await pressReturn(in: window)
        await untilAdded(in: window)
        #expect(await adds() == 1)
    }

    /// Once the package was added the notice no longer asks to check it.
    @Test(.timeLimit(.minutes(1))) func theDrawnNoticeIsShorterAfterTheAdd() async {
        func words(added: Bool) async -> [String] {
            let search = await search(Self.link)
            search.preload(query: Self.package, selection: Self.package)
            let text = AddSkillVisit.Added(package: Self.package, skills: [], text: "Added review-pr", runID: nil)
            let sheet = AddSkillSheet(search: search, previewState: added ? .added([text]) : nil).environment(runner)
            return MissingFolderHostTests.words(sheet, size: Size.addSkillSheet)
        }
        let before = await words(added: false)
        let after = await words(added: true)
        #expect(MissingFolderHostTests.has(before, "Opened from a link"), "\(before)")
        #expect(MissingFolderHostTests.has(before, "Any web page"), "\(before)")
        #expect(MissingFolderHostTests.has(after, "Opened from a link"), "\(after)")
        #expect(!MissingFolderHostTests.has(after, "Any web page"), "\(after)")
    }

    // MARK: - With the app

    /// The app after a link opened its sheet over the api scope.
    func openedApp() -> AppStore {
        let app = Boot.fixtures().app
        app.receive(.package(Self.package), runner: runner)
        #expect(app.links.shown == Self.package)
        return app
    }

    /// The second link never replaces the sheet by itself; Show does, and that click loads its preview.
    @Test(.timeLimit(.minutes(1))) func aSecondLinkWaitsInTheSheetForShow() async throws {
        await client.json(.info(.package(Self.second)), in: scope, #"{"package":"acme/pdf-tools","skills":[]}"#)
        let app = openedApp()
        let search = await search(Self.link)
        let window = window(search, app: app)
        defer { window.close() }
        app.receive(.package(Self.second), runner: runner)
        settle(window)
        #expect(search.query == Self.package && search.linkedPackage == Self.package)
        #expect(await client.commands.isEmpty)

        try await pressShow(in: window)
        await loaded(search)
        settle(window)
        #expect(search.query == Self.second && search.linkedPackage == Self.second)
        #expect(await client.commands == [.info(.package(Self.second))])
        #expect(app.links.held == nil && app.links.shown == Self.second, "the sheet did not move on from it")
    }

    /// Show Link Preview in the menu is for the open sheet's package, until its preview was asked for.
    @Test(.timeLimit(.minutes(1))) func theMenuLoadsThePreviewOfTheOpenSheet() async throws {
        let app = openedApp()
        #expect(!app.canShowLink(runner: runner), "no sheet is drawn yet")
        let search = await search(Self.link)
        let window = window(search, app: app)
        defer { window.close() }
        #expect(app.canShowLink(runner: runner))
        app.receive(.package("acme/pdf-tools"), runner: runner)
        #expect(!app.canShowLink(runner: runner), "the strip in the sheet has Show for that one")
        app.links.dismiss()
        app.showLink(runner: runner)
        await loaded(search)
        settle(window)
        #expect(await client.commands == [.info(.package(Self.package))])
        #expect(!app.canShowLink(runner: runner), "nothing is left to ask for")

        search.query = ""
        app.searchAwaitingPreview = search
        app.dismiss(try #require(app.presentation))
        #expect(app.searchAwaitingPreview == nil && !app.canShowLink(runner: runner), "the sheet closed")
    }

    /// Show Link Preview and Load Preview are enabled together: not while the field holds no source to look up.
    @Test(.timeLimit(.minutes(1))) func theMenuIsDisabledWhileThereIsNothingToLookUp() async {
        let app = openedApp()
        let search = await search(Self.link)
        let window = window(search, app: app)
        defer { window.close() }
        for (text, isEnabled) in [("", true), ("@", false), (" @1.2.0", false), ("@1.2.0", true)] {
            search.query = Self.package + text
            settle(window)
            #expect(app.searchAwaitingPreview === search, "\(text)")
            #expect(app.canShowLink(runner: runner) == isEnabled, "\(text)")
            #expect(search.canLoadPreview == isEnabled, "\(text)")
        }
        #expect(await client.commands.isEmpty)
    }

    /// Load Preview's own state, seen by its key: a disabled button leaves the key alone.
    @Test(.timeLimit(.minutes(1))) func loadPreviewIsDisabledWhileThereIsNothingToLookUp() async throws {
        let search = await search(Self.link)
        let window = window(search)
        defer { window.close() }
        // The enabled button comes last: its key loads the preview.
        for (text, isEnabled) in [("@", false), (" @1.2.0", false), ("", true)] {
            search.query = Self.package + text
            settle(window)
            let event = try Self.key("n", code: 45, [.command, .shift], in: window)
            #expect(window.performKeyEquivalent(with: event) == isEnabled, "\(text)")
            await loaded(search)
            #expect(await client.commands.isEmpty != isEnabled, "\(text)")
        }
        #expect(await client.commands == [.info(.package(Self.package))])
    }

    /// The click is still to be made after one that had nothing to look up, and is made once.
    @Test(.timeLimit(.minutes(1)), arguments: ["@", " @1.2.0"])
    func aPressWithNothingToLookUpKeepsThePreviewWaiting(text: String) async {
        let search = await search(Self.link)
        search.query = Self.package + text
        search.loadPreview()
        await loaded(search)
        #expect(search.awaitsPreview && !search.canLoadPreview)
        search.query = Self.package
        await loaded(search)
        #expect(search.canLoadPreview)
        #expect(await client.commands.isEmpty)
        search.loadPreview()
        await loaded(search)
        #expect(!search.canLoadPreview, "nothing is left to ask for")
        #expect(await client.commands == [.info(.package(Self.package))])
    }

    /// Typing over the package ends the link: the sheet is a typed one, and the same link asks again.
    @Test(.timeLimit(.minutes(1))) func typingOverThePackageLetsTheSameLinkAskAgain() async {
        let app = openedApp()
        let search = await search(Self.link)
        let window = window(search, app: app)
        defer { window.close() }
        app.receive(.package(Self.package), runner: runner)
        #expect(app.links.held == nil, "the sheet shows it")
        search.query = ""
        settle(window)
        #expect(app.links.shown == nil)
        app.receive(.package(Self.package), runner: runner)
        #expect(app.links.held == .waiting(package: Self.package))
        search.query = Self.package
        settle(window)
        #expect(app.links.held == nil && app.links.shown == Self.package, "typed again, it asks for nothing more")
    }

    /// The sheet is closing, still on screen: Show leaves the link for the strip over the list.
    @Test(.timeLimit(.minutes(1))) func showInAClosingSheetKeepsTheLink() async throws {
        let app = openedApp()
        let search = await search(Self.link)
        let window = window(search, app: app)
        defer { window.close() }
        app.receive(.package(Self.second), runner: runner)
        settle(window)
        // No turn of the run loop between the two: the strip is still the one drawn.
        app.dismiss(try #require(app.presentation))
        let event = try Self.key("n", code: 45, [.command, .shift], in: window)
        _ = window.performKeyEquivalent(with: event)
        settle(window)
        #expect(app.links.held == .waiting(package: Self.second) && search.query == Self.package)
    }

    // MARK: - The list column

    /// The strip is over the list and over the empty column of a project without skills.toml, and pushes no column
    /// out of the smallest window (DESIGN.md, Layout).
    @Test(.timeLimit(.minutes(1)), arguments: [Boot.apiScope, Boot.infraScope])
    func theStripIsInTheListColumnOfEveryScope(scope: Scope) throws {
        let stores = Boot.fixtures(selecting: scope, selection: nil)
        stores.app.preloadSetUp()
        let bare = MissingFolderHostTests.words(MissingFolderHostTests.window(stores))
        #expect(!MissingFolderHostTests.has(bare, "Show Preview"), "\(bare)")
        stores.app.links.receive(.package(Self.package))
        _ = stores.app.links.opensNow(blockedBy: .busy)
        let words = MissingFolderHostTests.words(MissingFolderHostTests.window(stores))
        #expect(MissingFolderHostTests.has(words, "Link to acme"), "\(words)")
        #expect(
            MissingFolderHostTests.has(words, "Show Preview") && MissingFolderHostTests.has(words, "Dismiss"),
            "\(words)")
        try SidebarCardLayoutTests.withMainWindow(
            updates: SidebarCardLayoutTests.updates(.init(consent: .declined)), stores: stores,
            size: SidebarCardLayoutTests.minimumSize
        ) { window in
            try SidebarCardLayoutTests.expectColumnsFill(window)
        }
    }
}
