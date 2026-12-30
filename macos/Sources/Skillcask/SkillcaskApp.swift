import AppKit
import SkillcaskCore
import SkillcaskUI
import SwiftUI

/// The entry point: refuses a CLI-style start (`LaunchArguments`), e.g. a `skillcask --version` probe that resolved
/// to this binary, before any SwiftUI or store code runs; otherwise repairs the saved column layout
/// (`SplitViewFrames`) and starts `SkillcaskApp`.
@main
enum Entry {
    static func main() {
        if LaunchArguments.isCLIInvocation(CommandLine.arguments.dropFirst()) {
            FileHandle.standardError.write(Data("Skillcask is the macOS app, not the skillcask CLI.\n".utf8))
            exit(LaunchArguments.refusalStatus)
        }
        if !SplitViewFrames.repair(.standard).isEmpty {
            SplitViewFrames.discardSavedState()
        }
        let repairOnClose = SplitViewFrames.RepairOnClose()
        withExtendedLifetime(repairOnClose) { SkillcaskApp.main() }
    }
}

/// Hands the URLs macOS opens the app with to `LinkReceiver`.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let links = LinkReceiver()

    func application(_ application: NSApplication, open urls: [URL]) {
        links.receive(urls)
    }
}

/// Builds the stores once (`Boot.current()`: the live binary, or the design fixtures when
/// `SKILLCASK_UI_FIXTURES=1`), injects them, and declares the window, the Settings window and the menu bar.
/// Every scene refuses external events: SwiftUI opens a window for each URL a scene may take (`LinkReceiver`).
struct SkillcaskApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var stores = Boot.current()

    var body: some Scene {
        WindowGroup(id: MainWindow.sceneID) {
            MainWindow(links: delegate.links)
                .skillcaskEnvironment(
                    app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client,
                    updates: stores.updates)
        }
        .defaultSize(MainWindow.defaultSize)
        .commands { SkillcaskCommands(updates: stores.updates, links: delegate.links) }
        .handlesExternalEvents(matching: [])
        // S14: the system Settings window, ⌘, from the app menu.
        Settings {
            SettingsView()
                .skillcaskEnvironment(
                    app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client,
                    updates: stores.updates)
        }
        .handlesExternalEvents(matching: [])
    }
}
