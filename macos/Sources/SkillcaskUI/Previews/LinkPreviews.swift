import SkillcaskCore
import SkillcaskDomain
import SwiftUI

extension PreviewRegistry {
    /// Links that ask for a package (no board). The Add Skill sheet opened from one: `sheet-waiting` before Load
    /// Preview, `sheet-preview` after it, `sheet-asked` with a second link, `sheet-invalid` with one that is not
    /// valid, `sheet-long` with a name that wraps. The strip over the skills list at its narrowest (300 pt):
    /// `list-ready`, `list-opening`, `list-busy`, `list-invalid`, `list-long`; `not-set-up` is the window beside the
    /// Set Up block. `note` is Review Update with a link that waits for it to close.
    static let links: [Entry] = [
        sheet("sheet-waiting"),
        sheet("sheet-preview", info: LinkSamples.info),
        sheet("sheet-asked", info: LinkSamples.info, second: .package(LinkSamples.second)),
        sheet("sheet-invalid", second: .invalid),
        sheet("sheet-long", package: LinkSamples.long, second: .package(LinkSamples.long + "-2")),
        list("list-ready", .package(LinkSamples.package)),
        list("list-opening", .package(LinkSamples.package), isStarting: true),
        list("list-busy", .package(LinkSamples.package), isRunning: true),
        list("list-invalid", .invalid),
        list("list-long", .package(LinkSamples.long)),
        Entry(id: "links", state: "not-set-up", size: CGSize(width: 1280, height: 800)) {
            AnyView(LinkWindowSample(link: .package(LinkSamples.package), scope: Boot.infraScope))
        },
        Entry(id: "links", state: "note", size: CGSize(width: Size.reviewSheet.width, height: 760)) {
            AnyView(LinkNoteSample(link: .package(LinkSamples.package)))
        },
    ]

    private static func sheet(
        _ state: String, package: String = LinkSamples.package, info: InfoDocument? = nil, second: AddLink? = nil
    ) -> Entry {
        Entry(id: "links", state: state, size: Size.addSkillSheet) {
            AnyView(LinkSheetSample(package: package, info: info, second: second))
        }
    }

    private static func list(
        _ state: String, _ link: AddLink, isRunning: Bool = false, isStarting: Bool = false
    ) -> Entry {
        Entry(id: "links", state: state, size: CGSize(width: Size.listMinWidth, height: 480)) {
            AnyView(LinkListSample(link: link, isRunning: isRunning, isStarting: isStarting))
        }
    }
}

private enum LinkSamples {
    static let package = "acme/review-tools"
    static let second = "acme/pdf-tools"
    static let long =
        "acme-platform-engineering/review-tools-for-pull-requests-and-release-notes-in-large-repositories"
    static let info = DesignFixtures.decode(
        InfoDocument.self,
        json: """
            {"package": "acme/review-tools", "source": "composer", "version": "1.2.0", "locked": false,
             "description": "Review checklists for agents.", "license": ["MIT"], "versions": ["1.2.0"],
             "skills": [{"name": "review-pr", "description": "Reviews a pull request."},
                        {"name": "review-docs", "description": "Reviews documentation."}]}
            """)
}

/// The sheet of a link over the api scope, optionally with its preview loaded and a second link waiting.
private struct LinkSheetSample: View {
    @State private var stores: Boot.Stores
    @State private var search: SearchStore

    @MainActor init(package: String, info: InfoDocument?, second: AddLink?) {
        let stores = Boot.fixtures()
        stores.app.receive(.package(package), runner: stores.runner)
        if let second {
            stores.app.receive(second, runner: stores.runner)
        }
        let store =
            stores.app.store(for: Boot.apiScope)
            ?? ScopeStore(
                scope: Boot.apiScope, client: stores.client,
                capabilities: Capabilities(version: Capabilities.minimum), textReader: Boot.fixtureText)
        let search = SearchStore(store: store, start: .link(package: package, loadsPreview: info != nil))
        if let info {
            search.preload(query: package, selection: package, info: info)
        }
        _stores = State(initialValue: stores)
        _search = State(initialValue: search)
    }

    var body: some View {
        AddSkillSheet(search: search)
            .environment(stores.app)
            .environment(stores.runner)
    }
}

/// The strip over the api scope's list, as `MainWindow` places it.
private struct LinkListSample: View {
    @State private var stores: Boot.Stores

    @MainActor init(link: AddLink, isRunning: Bool, isStarting: Bool) {
        let stores = Boot.fixtures(selection: nil)
        if isStarting {
            stores.app.links.receive(link)
        } else {
            stores.app.isAppUpdatePresenting = true
            stores.app.receive(link, runner: stores.runner)
            stores.app.isAppUpdatePresenting = false
        }
        if isRunning {
            stores.runner.preloadRunning(title: ActionCopy.syncing, in: Boot.apiScope)
        }
        _stores = State(initialValue: stores)
    }

    var body: some View {
        ListColumn()
            .skillcaskEnvironment(
                app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client)
    }
}

/// The window of `scope` with a link waiting.
private struct LinkWindowSample: View {
    @State private var stores: Boot.Stores

    @MainActor init(link: AddLink, scope: Scope) {
        let stores = Boot.fixtures(selecting: scope, selection: nil)
        stores.app.preloadSetUp()
        stores.app.receive(link, runner: stores.runner)
        _stores = State(initialValue: stores)
    }

    var body: some View {
        MainWindow()
            .skillcaskEnvironment(
                app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client)
    }
}

/// Review Update over the api scope, as `SheetHost` presents it, with a link that arrived meanwhile.
private struct LinkNoteSample: View {
    @State private var stores: Boot.Stores

    @MainActor init(link: AddLink) {
        let stores = Boot.fixtures(sheet: .updateAll)
        stores.app.receive(link, runner: stores.runner)
        _stores = State(initialValue: stores)
    }

    var body: some View {
        if let sheet = stores.app.presentedSheet?.sheet, let store = stores.app.selectedStore {
            SheetHost(sheet: sheet, store: store, onClose: {})
                .skillcaskEnvironment(
                    app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client)
        }
    }
}
