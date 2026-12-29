import SkillcaskDomain
import SwiftUI

/// The unified toolbar (Main board, designer's note): Add Skill… primary, Update All with its count badge, Sync,
/// Check, and the ⋯ menu with Show Activity, Reveal skills.toml and Open in Terminal. Enablement is
/// `ToolbarRules`, and for the last two `AppStore.hasFolder`; every action also lives in the menu bar
/// (`SkillcaskCommands`), which carries the shortcuts. Add Skill… and Update All set `AppStore.sheet`, which
/// `MainWindow` presents through `SheetHost`. Sync goes through `AppStore.sync(_:runner:)`, which asks first when
/// it would replace a skill changed on disk.
struct ScopeToolbar: ToolbarContent {
    let app: AppStore
    let runner: ActionRunner
    let store: ScopeStore?

    private var snapshot: ScopeSnapshot? { store?.snapshot }

    /// The scope has a skills.toml: a folder without one acts on nothing (its commands would reach a parent
    /// project), so every action but the ⋯ menu waits for Set Up.
    private var isSetUp: Bool {
        store.map { app.isSetUp($0.scope) } ?? false
    }

    /// The scope's folder is on disk (`AppStore.hasFolder`): Reveal skills.toml and Open in Terminal have nowhere
    /// to go for a project that reads "Folder not found".
    private var hasFolder: Bool {
        store.map { app.hasFolder($0.scope) } ?? false
    }

    /// Add Skill…: `ToolbarRules.canAddSkill`, the rule ⌘N and the empty list share.
    private var canAddSkill: Bool {
        isSetUp && ToolbarRules.canAddSkill(snapshot, isBusy: runner.isRunning)
    }

    /// The scope is set up, has data and no run is in flight.
    private var isIdle: Bool {
        isSetUp && ToolbarRules.isLoaded(snapshot) && !runner.isRunning
    }

    /// Update All's tooltip: what it does, or why there is nothing to do.
    var updateAllHelp: String {
        ShellCopy.updateAllHelp(
            ToolbarRules.updateAllState(
                isSetUp ? snapshot : nil, isBusy: runner.isRunning, isChecking: store?.isCheckingUpdates == true,
                checkError: store?.checkError),
            token: store.map { app.cliSettings.refusedToken(in: $0.scope) } ?? .stored)
    }

    /// The Sync button's action: `AppStore.sync(_:runner:)`, which asks first when it would replace a skill
    /// changed on disk. A function of the toolbar's values, so a test presses it without a window toolbar.
    /// Returns what `AppStore.sync` does, for that test.
    @discardableResult func sync() -> Task<Void, Never>? {
        store.flatMap { app.sync($0, runner: runner) }
    }

    /// Why Sync is disabled; nil enables it. A scope whose first read found no skills.toml counts as not set up:
    /// My Skills before its first Set Up, which the manifest check behind `isSetUp` does not cover.
    var syncBlock: ToolbarRules.SyncBlock? {
        guard let store else { return .noScope }
        let foundNoManifest = store.snapshot == nil && store.presentation == .noManifest
        return ToolbarRules.syncBlock(
            store.snapshot, isSetUp: isSetUp && !foundNoManifest, hasFolder: hasFolder, isBusy: runner.isRunning)
    }

    /// The Sync button's tooltip: why it is disabled, else what it does.
    var syncHelp: String {
        if let syncBlock {
            return ShellCopy.syncHelp(blockedBy: syncBlock, isStale: store?.isSnapshotStale ?? false)
        }
        return ActionRunner.syncResolves(snapshot) ? ShellCopy.resolveHelp : ShellCopy.syncHelp
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                app.request(.addSkill(query: nil))
            } label: {
                Label(ShellCopy.addSkill, systemImage: "plus")
                    .fontWeight(.semibold)
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.accent)
            .disabled(!app.isReady || !canAddSkill || app.isPresenting)
            Button {
                app.request(.updateAll)
            } label: {
                HStack(spacing: Spacing.xs) {
                    Label(ShellCopy.updateAll, systemImage: "arrow.down.circle").labelStyle(.titleOnly)
                    CountBadge(ToolbarRules.updateAllCount(snapshot), severity: .update)
                }
            }
            .help(updateAllHelp)
            .disabled(!isIdle || !ToolbarRules.canUpdateAll(snapshot) || app.isPresenting)
            Button {
                sync()
            } label: {
                Label(ShellCopy.sync, systemImage: "arrow.triangle.2.circlepath").labelStyle(.titleOnly)
            }
            .help(syncHelp)
            .disabled(syncBlock != nil)
            Button {
                if let store {
                    runner.start(.check, in: store)
                }
            } label: {
                Label(ShellCopy.check, systemImage: "stethoscope").labelStyle(.titleOnly)
            }
            .help(ShellCopy.checkHelp)
            .disabled(!isIdle)
            Menu {
                // ⌥⌘L lives on View › Activity (the menu bar carries the shortcuts): registering it here as well
                // would fire both and toggle the drawer twice.
                Button(runner.isActivityShown ? ActivityCopy.hideActivity : ActivityCopy.showActivity) {
                    runner.toggleActivity()
                }
                Divider()
                Button(ShellCopy.revealManifest) {
                    if let store {
                        Workspace.revealManifest(app.manifest(of: store.scope), root: store.scope.root)
                    }
                }
                .disabled(!hasFolder)
                Button(ShellCopy.openInTerminal) {
                    if let store {
                        Workspace.openInTerminal(store.scope)
                    }
                }
                .disabled(!hasFolder)
            } label: {
                Label(ShellCopy.moreActions, systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .help(ShellCopy.moreActions)
            .disabled(store == nil)
        }
    }
}
