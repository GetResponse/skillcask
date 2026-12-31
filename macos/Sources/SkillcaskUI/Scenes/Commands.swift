import SkillcaskDomain
import SwiftUI

/// The menu bar (designer's note): File, Skill, Scope, View and Help, with the shortcuts, reaching the focused
/// window's stores through `FocusedValues`. View is SwiftUI's own menu with the filters, the sort order
/// and Activity inserted after its sidebar items. Add Skill…, Update…, Update All, Remove… and Adopt… set
/// `AppStore.sheet`, which `MainWindow` presents (Remove as an alert); View › Activity (⌥⌘L) shows or hides the
/// Activity drawer (S15), ticked while it shows. Scope › Sync asks as the toolbar's does
/// (`AppStore.sync(_:runner:)`).
public struct SkillcaskCommands: Commands {
    /// Remove…: ⌘⌫ (Remove board, "⌘⌫ from the list"); a plain ⌫ would fire while typing in a field.
    static let removeShortcut = KeyboardShortcut(.delete, modifiers: .command)
    /// Show Link Preview, and Load Preview or Show in an open Add Skill sheet: with macOS's Keyboard navigation off,
    /// Tab does not reach a link's buttons.
    static let linkShortcut = KeyboardShortcut("n", modifiers: [.command, .shift])

    @FocusedValue(\.appStore) private var app
    @FocusedValue(\.scopeStore) private var store
    @FocusedValue(\.actionRunner) private var runner
    @FocusedValue(\.focusSearch) private var focusSearch
    @Environment(\.openWindow) private var openWindow
    /// The app-update check (D51): app-wide, not per window, so the app menu item works from any window.
    private let updates: AppUpdateStore?
    /// Gets this menu bar's way to open a main window, which works while none is open.
    private let links: LinkReceiver?

    /// - Parameters:
    ///   - updates: The app's update store; nil or a disabled one hides Check for Updates….
    ///   - links: The app's link receiver, which opens a main window for a link when there is none.
    public init(updates: AppUpdateStore? = nil, links: LinkReceiver? = nil) {
        self.updates = updates
        self.links = links
    }

    /// The selected row, only in a set-up scope: a folder without skills.toml offers no skill action.
    private var selected: SkillEntry? { isSetUp ? store?.selectedEntry : nil }
    /// A sheet or the Remove alert is up: the items that would present another are disabled.
    private var isPresenting: Bool { app?.isPresenting == true }
    /// The focused scope has a skills.toml; the Skill and Scope menus act on nothing else.
    private var isSetUp: Bool {
        guard let app, let store else { return false }
        return app.isSetUp(store.scope)
    }
    /// The snapshot the Skill and Scope menus act on: none for a folder without skills.toml.
    private var snapshot: ScopeSnapshot? { isSetUp ? store?.snapshot : nil }

    /// Check for Updates… / Update to X…: the answer shows on a main window, so the key one stays, another comes
    /// forward, or one opens when every main window is closed (the app keeps running without one); then the check
    /// runs.
    private func checkForUpdates(_ updates: AppUpdateStore) {
        if !Workspace.bringMainWindowForward() {
            openWindow(id: MainWindow.sceneID)
        }
        Task { await updates.checkForUpdates() }
    }

    public var body: some Commands {
        let _ = links?.openWindows { openWindow(id: MainWindow.sceneID) }
        // U4: under About Skillcask. `Update to X…` opens the sheet on a known update and checks again meanwhile.
        CommandGroup(after: .appInfo) {
            if let updates, updates.isEnabled {
                Button(updates.menuTitle) { checkForUpdates(updates) }
                    .disabled(updates.isChecking || !updates.isReady || isPresenting)
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(ShellCopy.openFolder) {
                if let folder = Workspace.chooseFolder(prompt: EmptyCopy.openFolder) {
                    app?.open(folder: folder)
                }
            }
            .keyboardShortcut("o")
            .disabled(app?.isReady != true)
            Button(ShellCopy.findProjects) {
                if let app, let folder = Workspace.chooseFolder(prompt: ShellCopy.findProjects) {
                    app.request(.findProjects(root: folder))
                }
            }
            .disabled(app?.isReady != true || isPresenting)
            Menu(ShellCopy.openRecent) {
                ForEach(app?.projects ?? []) { item in
                    Button(item.name) { app?.selectedScope = item.scope }
                }
            }
            .disabled(app?.isReady != true)
        }
        CommandGroup(after: .textEditing) {
            Button(ShellCopy.find) { focusSearch?.perform() }
                .keyboardShortcut("f")
                .disabled(focusSearch == nil)
        }
        CommandMenu(ShellCopy.skillMenu) {
            Button(ShellCopy.addSkill) { app?.request(.addSkill(query: nil)) }
                .keyboardShortcut("n")
                .disabled(!canAddSkill)
            Button(LinkCopy.menuShow) {
                if let app, let runner {
                    app.showLink(runner: runner)
                }
            }
            .keyboardShortcut(Self.linkShortcut)
            .disabled(!canShowLink)
            Button(LinkCopy.menuDismiss) { app?.links.dismiss() }
                .disabled(app?.links.held == nil)
            Button(ShellCopy.update) {
                if let selected, selected.package != nil {
                    app?.request(.update(for: selected))
                }
            }
            .disabled(isPresenting || !ToolbarRules.canUpdate(selected, isBusy: isBusy))
            Button(ShellCopy.updateAll) { app?.request(.updateAll) }
                .disabled(isPresenting || !ToolbarRules.canUpdateAll(snapshot, isBusy: isBusy))
            Divider()
            Button(ShellCopy.remove) {
                if let selected {
                    app?.request(.remove(skills: [selected.id]))
                }
            }
            .keyboardShortcut(Self.removeShortcut)
            .disabled(isPresenting || selected.map { !DetailActions.resolve($0, offline: false).showsRemove } ?? true)
            Button(ShellCopy.adopt) {
                if let selected {
                    app?.request(.adopt(skills: [selected.id]))
                }
            }
            .disabled(isPresenting || selected?.isNotManaged != true)
            Button(AdoptCopy.adoptAllMenu) {
                if let skills = AdoptPlan.batchSkills(snapshot?.entries ?? []) {
                    app?.request(.adopt(skills: skills))
                }
            }
            .disabled(isPresenting || AdoptPlan.batchSkills(snapshot?.entries ?? []) == nil)
            Divider()
            Button(ShellCopy.revealInFinder) {
                if let url = revealURL {
                    Workspace.reveal(url)
                }
            }
            .disabled(revealURL == nil)
        }
        CommandMenu(ShellCopy.scopeMenu) {
            Button(ShellCopy.sync) {
                if let app, let store, let runner {
                    app.sync(store, runner: runner)
                }
            }
            .disabled(!ToolbarRules.canSync(snapshot) || isBusy || isPresenting)
            Button(ShellCopy.check) { start(.check) }
                .disabled(snapshot == nil || isBusy || isPresenting)
            // `outdated` for the scope, with any skill or tab selected; the app's own update is Check for Updates….
            Button(ShellCopy.checkSkillsForUpdates) {
                if let store {
                    Task { await store.checkUpdates() }
                }
            }
            .disabled(!isSetUp || store?.canCheckUpdates != true)
            Button(ShellCopy.repair) { start(.repair) }
                .disabled(snapshot == nil || isBusy || isPresenting)
            Divider()
            // ⌘R also looks for a skills.toml again: a folder set up in Terminal shows its project after it.
            Button(ShellCopy.refresh) {
                if let store, let app {
                    Task {
                        await app.refreshSetUp()
                        guard app.isSetUp(store.scope) else { return }
                        await store.refresh()
                        await store.checkUpdates()
                    }
                }
            }
            .keyboardShortcut("r")
            .disabled(store == nil)
        }
        // SwiftUI's own View menu (Show/Hide Sidebar, Enter Full Screen) gains the filters, the sort and Activity.
        CommandGroup(after: .sidebar) {
            Divider()
            if let store {
                @Bindable var store = store
                Picker(ShellCopy.viewMenu, selection: $store.filter) {
                    ForEach(Filter.allCases, id: \.self) { filter in
                        Text(FilterCopy.title(filter)).tag(filter)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                Picker(ShellCopy.sortMenu, selection: $store.sort) {
                    ForEach(SkillcaskDomain.SortOrder.allCases, id: \.self) { order in
                        Text(ShellCopy.sortTitle(order)).tag(order)
                    }
                }
            }
            Divider()
            Toggle(
                ShellCopy.activity,
                isOn: Binding(get: { runner?.isActivityShown == true }, set: { runner?.isActivityShown = $0 })
            )
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(runner == nil)
        }
        CommandGroup(replacing: .help) {
            Link(ShellCopy.help, destination: Self.readme)
            Link(ShellCopy.readme, destination: Self.readme)
        }
    }

    /// The project README, where Skillcask Help and README both go until the app has help of its own.
    static let readme = URL(string: "https://github.com/GetResponse/skillcask#readme") ?? URL(fileURLWithPath: "/")

    /// Add Skill…, as the toolbar's (`AppStore.addSkillBlock(runner:)`); disabled without a focused window.
    private var canAddSkill: Bool {
        guard let app, let runner else { return false }
        return app.addSkillBlock(runner: runner) == nil
    }

    /// Show Link Preview (`AppStore.canShowLink(runner:)`); disabled without a focused window.
    private var canShowLink: Bool {
        guard let app, let runner else { return false }
        return app.canShowLink(runner: runner)
    }

    private var isBusy: Bool {
        guard store != nil, let runner else { return true }
        return runner.isRunning
    }

    /// Skill › Reveal in Finder: the selected row's folder, only when its path is a plain relative path that stays
    /// inside the scope root once links are resolved (`RemoveAlert.isSafe`, `staysInside`), as the Remove alert's
    /// Reveal is checked.
    private var revealURL: URL? {
        guard let store, let path = selected?.path else { return nil }
        return Self.revealURL(path: path, root: store.scope.root)
    }

    /// `root/path` when `path` is safe and the folder stays inside `root`; nil otherwise.
    nonisolated static func revealURL(path: String, root: URL) -> URL? {
        guard RemoveAlert.isSafe(path) else { return nil }
        let base = root.standardizedFileURL
        let url = base.appending(path: path).standardizedFileURL
        guard url.path.hasPrefix(base.path.hasSuffix("/") ? base.path : base.path + "/"),
            RemoveAlert.staysInside(url, root: base)
        else { return nil }
        return url
    }

    private func start(_ action: ActionRunner.Action) {
        if let store, let runner {
            runner.start(action, in: store)
        }
    }
}
