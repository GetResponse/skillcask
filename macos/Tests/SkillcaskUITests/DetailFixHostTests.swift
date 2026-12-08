import AppKit
import Foundation
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The detail's Sync and Repair as AppKit draws them, pressed in a window on screen: a click starts the run the
/// toolbar and the Scope menu start (`ActionRunner.start`; Sync through `AppStore.sync`, which reads the scope
/// again first), with the same command and the same Activity record; a
/// Sync that would touch more than its skill asks "Sync the whole scope?" and runs only from its yes, and a
/// question left open is never asked again without a click; a run in flight, in any scope, leaves the click
/// without effect; a healthy skill has no such button.
@Suite(.serialized) @MainActor struct DetailFixHostTests {
    let scope = Scope.project(URL(fileURLWithPath: "/tmp/detail-fix"))
    let other = Scope.project(URL(fileURLWithPath: "/tmp/detail-fix-other"))
    let capabilities = Capabilities(version: Capabilities.minimum)
    static let size = NSSize(width: 720, height: 600)
    static let mutations: Set<Invocation.Command> = [
        .install(frozen: false), .install(frozen: true), .doctor(fix: true),
    ]

    /// A scope store over `snapshot` and its own fake CLI, scripted for one Sync and one Repair, and, with
    /// `reading`, for the read of the scope in front of that Sync: `status` answers `reading`, the same scope the
    /// snapshot shows.
    func scripted(
        _ snapshot: ScopeSnapshot, selecting skill: SkillEntry.ID?, reading: String? = nil
    ) async -> (store: ScopeStore, client: FakeCLIClient) {
        let client = FakeCLIClient()
        await client.lines(.install(frozen: false), in: scope, ["installed jira-syntax (netresearch/x 4.3.0)"])
        await client.json(.doctor(fix: true), in: scope, ScopeStoreTests.cleanDoctor)
        if let reading {
            await client.json(.status, in: scope, reading)
            await client.json(.audit, in: scope, ScopeStoreTests.emptyAudit)
            await client.json(.doctor(fix: false), in: scope, DesignFixtures.text("doctor.agents", "json"))
        }
        let store = ScopeStore(scope: scope, client: client, capabilities: capabilities) { _ in SkillText.parse("") }
        store.preload(snapshot: snapshot, selection: skill, detail: SkillDetail(info: nil))
        return (store, client)
    }

    /// The detail of `store`'s selection in a borderless window, on screen without taking focus (an offscreen
    /// window gets no click). The app around it lists the store's scope and holds `store` as its store, as the
    /// window does, so the header's Sync finds it there (`AppStore.sync`). The caller closes the window.
    func host(_ store: ScopeStore, _ runner: ActionRunner) -> (window: NSWindow, view: NSView) {
        _ = NSApplication.shared
        let app = app(around: store)
        let view = NSHostingView(
            rootView: SkillDetailView(store: store).environment(runner).environment(app)
                .frame(width: Self.size.width, height: Self.size.height))
        view.frame = NSRect(origin: .zero, size: Self.size)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        // Closed by the test, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        ActivityDrawerHostTests.settle(window, view)
        return (window, view)
    }

    /// An app that lists `store`'s scope and holds `store` as that scope's store, selected.
    func app(around store: ScopeStore) -> AppStore {
        let settings = SettingsStore(
            defaults: UserDefaults(suiteName: "DetailFixHostTests-\(UUID().uuidString)") ?? .standard)
        settings.remember(project: scope.root)
        let app = AppStore(settings: settings, client: store.client, capabilities: capabilities)
        app.stores[store.scope] = store
        app.selectedScope = store.scope
        return app
    }

    /// The middle of the header button titled `title`, in window coordinates, read back from the pixels. Only the
    /// header's top 120 pt count, so the same word in the Overview's hint is not taken for the button.
    static func button(_ title: String, in view: NSView) -> CGPoint? {
        guard let box = OverviewLayoutCostTests.box(of: title, in: view), box.minY > view.bounds.height - 120 else {
            return nil
        }
        return CGPoint(x: box.midX, y: box.midY)
    }

    /// How the header button titled `title` is drawn: the mean sRGB components (0...1) of its title's box grown by
    /// 4 pt, so both the title and the fill around it count.
    static func look(of title: String, in view: NSView) -> [CGFloat]? {
        guard let box = OverviewLayoutCostTests.box(of: title, in: view),
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let area = box.insetBy(dx: -4, dy: -4)
        var sum: [CGFloat] = [0, 0, 0]
        var count: CGFloat = 0
        for x in stride(from: Int(area.minX * scale), to: Int(area.maxX * scale), by: 1) {
            for y in stride(from: Int(area.minY * scale), to: Int(area.maxY * scale), by: 1) {
                // The bitmap counts rows from the top, the box from the bottom.
                guard let color = bitmap.colorAt(x: x, y: bitmap.pixelsHigh - 1 - y)?.usingColorSpace(.sRGB) else {
                    continue
                }
                sum[0] += color.redComponent
                sum[1] += color.greenComponent
                sum[2] += color.blueComponent
                count += 1
            }
        }
        return count > 0 ? sum.map { $0 / count } : nil
    }

    /// One click on the header button titled `title`, then a few turns for what it starts.
    static func press(_ title: String, in window: NSWindow, _ view: NSView) throws {
        let point = try #require(button(title, in: view), "the header draws no \(title) button")
        OverviewLayoutCostTests.click(window, at: point)
        ActivityDrawerHostTests.settle(window, view)
    }

    /// Waits, at most about 10 s, for `runner` to have recorded `count` runs and to be idle.
    static func finished(_ count: Int, _ runner: ActionRunner) async -> Bool {
        for _ in 0..<400 where runner.activity.count < count || runner.isRunning {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return runner.activity.count >= count && !runner.isRunning
    }

    /// A few turns of the run loop and the main actor: time for a run that must not start to start.
    static func idle(_ window: NSWindow, _ view: NSView) async {
        for _ in 0..<5 {
            ActivityDrawerHostTests.settle(window, view)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The texts and the buttons of the confirmation attached to `window`, nil when none is.
    static func confirmation(of window: NSWindow) -> (texts: [String], buttons: [NSButton])? {
        guard let sheet = window.attachedSheet, let root = sheet.contentView else { return nil }
        var texts: [String] = []
        var buttons: [NSButton] = []
        func walk(_ view: NSView) {
            if let button = view as? NSButton {
                buttons.append(button)
            } else if let field = view as? NSTextField {
                texts.append(field.stringValue)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return (texts, buttons)
    }

    /// What a run leaves that the user and the CLI see: its Activity record, without its id and times.
    struct Record: Equatable {
        let title: String
        let headline: String
        let command: String
        let isMutation: Bool
        let transcript: [OutputLine]
        let scope: Scope

        init(_ entry: ActionRunner.ActivityEntry) {
            title = entry.title
            headline = entry.headline
            command = entry.command
            isMutation = entry.isMutation
            transcript = entry.transcript
            scope = entry.scope
        }
    }

    /// What `action` leaves when the runner starts it for the whole scope (`runner.start(action, in: store)`): the
    /// run the Scope menu's Repair starts, and the one the toolbar's Sync ends in once nothing is left to ask
    /// (`AppStore.sync`, `OverwriteConfirmTests`).
    func toolbarRun(_ action: ActionRunner.Action, _ snapshot: ScopeSnapshot) async throws -> Record {
        let (store, client) = await scripted(snapshot, selecting: nil)
        let runner = ActionRunner(queue: MutationQueue())
        runner.start(action, in: store)
        #expect(await Self.finished(1, runner))
        #expect(await client.commands.filter(Self.mutations.contains).count == 1)
        return Record(try #require(runner.activity.first))
    }

    // MARK: - A click runs

    @Test(
        .timeLimit(.minutes(1)),
        arguments: [
            ("jira-syntax", "Sync", ActionRunner.Action.sync, Invocation.Command.install(frozen: false)),
            ("review-notes", "Repair", .repair, .doctor(fix: true)),
            ("notes", "Repair", .repair, .doctor(fix: true)),
        ])
    func aClickStartsTheToolbarsRun(
        skill: String, title: String, action: ActionRunner.Action, command: Invocation.Command
    ) async throws {
        let toolbar = try await toolbarRun(action, DetailFixTests.alone)
        let alone = DetailFixTests.statusJSON("status.agents", without: ["acme/gone"])
        let (store, client) = await scripted(DetailFixTests.alone, selecting: skill, reading: alone)
        let runner = ActionRunner(queue: MutationQueue())
        let (window, view) = host(store, runner)
        defer { window.close() }
        try Self.press(title, in: window, view)
        #expect(window.attachedSheet == nil, "nothing else is touched, so nothing is asked")
        #expect(await Self.finished(1, runner), "the click started no run")
        let entry = try #require(runner.activity.first)
        #expect(Record(entry) == toolbar)
        #expect(await client.commands.filter(Self.mutations.contains) == [command])
        #expect(runner.activity.count == 1)
    }

    // MARK: - A click asks

    /// The header of `skill` in `snapshot` with its Sync pressed. The default is the agents fixture, which holds a
    /// package row that is not in skills.toml, so Sync would rewrite the lock.
    func asked(
        _ snapshot: ScopeSnapshot = DesignFixtures.agents, _ skill: String = "jira-syntax", reading: String? = nil
    ) async throws -> (NSWindow, NSView, ActionRunner, FakeCLIClient) {
        let (store, client) = await scripted(snapshot, selecting: skill, reading: reading)
        let runner = ActionRunner(queue: MutationQueue())
        let (window, view) = host(store, runner)
        try Self.press("Sync", in: window, view)
        await Self.idle(window, view)
        return (window, view, runner, client)
    }

    /// The question as the window shows it, in each case: Sync's own title and button, the skills it restores and
    /// the packages that need sync by name, and the pinned version promised only while the lock is not rewritten.
    /// Sync is the sheet's destructive button when edits can be lost: a restored skill changed on disk, or a
    /// package that needs sync.
    @Test(.timeLimit(.minutes(1)), arguments: ["restore only", "edits replaced", "re-resolve only", "both"])
    func theQuestionSaysWhatSyncTouches(_ name: String) async throws {
        let cases = [
            "restore only": (DesignFixtures.api, "sql-review", DetailFixTests.restoreOnlyMessage, false),
            "edits replaced": (DetailFixTests.edited, "sql-review", DetailFixTests.editedMessage, true),
            "re-resolve only": (DesignFixtures.agents, "jira-syntax", DetailFixTests.resolveOnlyMessage, true),
            "both": (DetailFixTests.both, "sql-review", DetailFixTests.bothMessage, true),
        ]
        let (snapshot, skill, message, destructive) = try #require(cases[name])
        let (window, _, runner, client) = try await asked(snapshot, skill)
        defer { window.close() }
        let confirmation = try #require(Self.confirmation(of: window), "the click opened no confirmation")
        #expect(confirmation.texts.contains("Sync the whole scope?"), "\(confirmation.texts)")
        #expect(confirmation.texts.contains(message), "\(confirmation.texts)")
        #expect(Set(confirmation.buttons.map(\.title)) == ["Sync", "Cancel"])
        let sync = try #require(confirmation.buttons.first { $0.title == "Sync" })
        #expect(sync.hasDestructiveAction == destructive, "Sync's role in the sheet")
        #expect(confirmation.buttons.first { $0.title == "Cancel" }?.hasDestructiveAction == false)
        #expect(!confirmation.texts.contains { $0.contains("from the lock?") || $0.contains("Installs the version") })
        #expect(await client.commands.filter(Self.mutations.contains).isEmpty, "nothing runs before the yes")
        #expect(runner.activity.isEmpty && !runner.isRunning)
    }

    /// A question left open when its button goes (a refresh shows the skill installed) or stops asking (nothing
    /// else is left to touch) is dropped: the Sync that comes back asks only after a click, and nothing ran.
    @Test(.timeLimit(.minutes(1)), arguments: ["the button goes", "the button stops asking"])
    func aQuestionLeftOpenIsNotAskedAgainWithoutAClick(_ name: String) async throws {
        let between = name == "the button goes" ? DetailFixTests.installed : DetailFixTests.alone
        let (store, client) = await scripted(DesignFixtures.agents, selecting: "jira-syntax")
        let runner = ActionRunner(queue: MutationQueue())
        let (window, view) = host(store, runner)
        defer { window.close() }
        let app = app(around: store)
        func question() throws -> SyncQuestion? {
            let entry = try #require(store.selectedEntry)
            let header = SkillDetailView.header(
                for: entry, store: store, runner: runner, tab: .constant(.overview), app: app
            ) { _ in }
            return header.fix?.question
        }
        try Self.press("Sync", in: window, view)
        await Self.idle(window, view)
        #expect(Self.confirmation(of: window) != nil, "the click opened no confirmation")

        store.preload(snapshot: between, selection: "jira-syntax", detail: SkillDetail(info: nil))
        await Self.idle(window, view)
        #expect(try question() == nil, "this refresh leaves nothing to ask")
        #expect(window.attachedSheet == nil, "the question outlived its button")

        store.preload(snapshot: DesignFixtures.agents, selection: "jira-syntax", detail: SkillDetail(info: nil))
        await Self.idle(window, view)
        #expect(try question() != nil, "Sync is back and would ask")
        #expect(window.attachedSheet == nil, "the question came back without a click")
        #expect(await client.commands.filter(Self.mutations.contains).isEmpty)
        #expect(runner.activity.isEmpty && !runner.isRunning)

        // A click still asks.
        try Self.press("Sync", in: window, view)
        await Self.idle(window, view)
        #expect(Self.confirmation(of: window) != nil, "the click opened no confirmation")
        #expect(await client.commands.filter(Self.mutations.contains).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func syncAsksBeforeItTouchesMoreThanItsSkill() async throws {
        let toolbar = try await toolbarRun(.sync, DesignFixtures.agents)
        // The yes reads the scope again: it finds what the question showed, so nothing more is asked.
        let (window, view, runner, client) = try await asked(reading: DetailFixTests.statusJSON("status.agents"))
        defer { window.close() }
        let confirmation = try #require(Self.confirmation(of: window), "the click opened no confirmation")
        #expect(await client.commands.filter(Self.mutations.contains).isEmpty, "nothing runs before the yes")
        #expect(runner.activity.isEmpty && !runner.isRunning)
        #expect(confirmation.texts.contains("Sync the whole scope?"), "\(confirmation.texts)")
        #expect(confirmation.texts.contains(DetailFixTests.resolveOnlyMessage), "\(confirmation.texts)")
        #expect(Set(confirmation.buttons.map(\.title)) == ["Sync", "Cancel"])

        try #require(confirmation.buttons.first { $0.title == "Sync" }).performClick(nil)
        ActivityDrawerHostTests.settle(window, view)
        #expect(await Self.finished(1, runner), "the yes started no run")
        let entry = try #require(runner.activity.first)
        #expect(Record(entry) == toolbar)
        #expect(await client.commands.filter(Self.mutations.contains) == [.install(frozen: false)])
    }

    @Test(.timeLimit(.minutes(1))) func cancellingTheQuestionRunsNothing() async throws {
        let (window, view, runner, client) = try await asked()
        defer { window.close() }
        let confirmation = try #require(Self.confirmation(of: window), "the click opened no confirmation")
        try #require(confirmation.buttons.first { $0.title == "Cancel" }).performClick(nil)
        await Self.idle(window, view)
        #expect(window.attachedSheet == nil)
        #expect(await client.commands.filter(Self.mutations.contains).isEmpty)
        #expect(runner.activity.isEmpty && !runner.isRunning)
    }

    // MARK: - A click does nothing

    /// One run at a time in the whole app: a run in another scope disables the button here too.
    @Test(.timeLimit(.minutes(1)), arguments: ["jira-syntax", "notes"])
    func aRunInAnyScopeDisablesTheButton(skill: String) async throws {
        let (store, client) = await scripted(DetailFixTests.alone, selecting: skill)
        let runner = ActionRunner(queue: MutationQueue())
        runner.preloadRunning(title: ActionCopy.checking, in: other)
        let entry = try #require(store.selectedEntry)
        let header = SkillDetailView.header(
            for: entry, store: store, runner: runner, tab: .constant(.overview), app: app(around: store)
        ) { _ in }
        let fix = try #require(header.fix)
        #expect(!fix.isEnabled)

        let (window, view) = host(store, runner)
        defer { window.close() }
        // The runner would refuse the run anyway, so the button is also looked at: drawn dimmed, not as the idle one.
        let (idleWindow, idleView) = host(store, ActionRunner(queue: MutationQueue()))
        defer { idleWindow.close() }
        let dimmed = try #require(Self.look(of: fix.title, in: view))
        let idle = try #require(Self.look(of: fix.title, in: idleView))
        let distance = zip(dimmed, idle).map { abs($0 - $1) }.max() ?? 0
        #expect(distance > 0.05, "the button of a busy app is drawn as the idle one: \(dimmed) vs \(idle)")

        try Self.press(fix.title, in: window, view)
        await Self.idle(window, view)
        #expect(window.attachedSheet == nil)
        #expect(await client.commands.filter(Self.mutations.contains).isEmpty)
        #expect(runner.activity.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aHealthySkillHasNoFixButton() async {
        let (store, _) = await scripted(DesignFixtures.agents, selecting: "handy-notes")
        let (window, view) = host(store, ActionRunner(queue: MutationQueue()))
        defer { window.close() }
        #expect(Self.button("Sync", in: view) == nil)
        #expect(Self.button("Repair", in: view) == nil)
    }

    // MARK: - What the header hands the button

    /// The help (a tooltip, which these tests do not read back from the window) and the question, as the header
    /// built by `SkillDetailView` holds them.
    @Test func theHeaderSaysItsScope() async throws {
        let runner = ActionRunner(queue: MutationQueue())
        func fix(_ snapshot: ScopeSnapshot, _ skill: String) async throws -> DetailHeader.Fix {
            let (store, _) = await scripted(snapshot, selecting: skill)
            let entry = try #require(store.selectedEntry)
            let header = SkillDetailView.header(
                for: entry, store: store, runner: runner, tab: .constant(.overview), app: app(around: store)
            ) { _ in }
            return try #require(header.fix)
        }
        let alone = try await fix(DetailFixTests.alone, "jira-syntax")
        #expect(alone.isEnabled && alone.question == nil)
        #expect(alone.help == DetailCopy.fixHelp(.sync, resolves: false))

        let resolving = try await fix(DesignFixtures.agents, "jira-syntax")
        #expect(resolving.question?.restores.map(\.skill) == ["jira-syntax"])
        #expect(resolving.question?.resolved == ["acme/gone"])
        #expect(resolving.help == DetailCopy.fixHelp(.sync, resolves: true))

        let api = try await fix(DesignFixtures.api, "sql-review")
        #expect(api.question?.restores.map(\.skill) == ["sql-review", "jira-syntax"] && api.question?.resolved == [])

        let repair = try await fix(DesignFixtures.agents, "notes")
        #expect(repair.title == "Repair" && repair.question == nil)
        #expect(repair.help == DetailCopy.fixHelp(.repair, resolves: true))
    }
}
