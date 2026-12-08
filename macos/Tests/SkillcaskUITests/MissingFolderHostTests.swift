import AppKit
import Foundation
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The window as AppKit draws it, offscreen, over the fixture boot: what the pure state says must reach the
/// views. Each test reads the drawn words back (`ActivityDrawerHostTests.texts`) and holds the opposite state
/// against them, so a missing word is the state and not a word the reader cannot read.
@Suite(.serialized) @MainActor struct MissingFolderHostTests {
    static let size = CGSize(width: 1280, height: 800)

    /// The words `view` draws in an offscreen window of `size`.
    static func words(_ view: some View, size: CGSize = size) -> [String] {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Closed here, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for _ in 0..<4 {
            ActivityDrawerHostTests.settle(window, host)
        }
        return ActivityDrawerHostTests.texts(in: host)
    }

    static func window(_ stores: Boot.Stores) -> some View {
        MainWindow()
            .skillcaskEnvironment(
                app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client)
    }

    /// "Reveal in Finder": the reader joins its first two words at this size.
    static let reveal = "Reveal"

    static func has(_ words: [String], _ part: String) -> Bool {
        words.contains { $0.localizedCaseInsensitiveContains(part) }
    }

    /// infra-playbooks without skills.toml, and the same row with its folder gone.
    static func infra(missing: Bool) -> Boot.Stores {
        let infra = Boot.infraScope.root
        let stores = Boot.fixtures(
            selecting: Boot.infraScope, selection: nil, folderExists: { !missing || $0 != infra })
        stores.app.preloadSetUp()
        return stores
    }

    /// The detail of a missing folder is the "Folder not found" block: no Set Up block, and no Reveal in Finder
    /// for a folder that is not there.
    @Test(.timeLimit(.minutes(1))) func theWindowDrawsAMissingFolderAsNotFound() {
        let bare = Self.words(Self.window(Self.infra(missing: false)))
        #expect(Self.has(bare, "use Skillcask yet") && Self.has(bare, Self.reveal), "\(bare)")
        #expect(!Self.has(bare, "Folder not found"), "\(bare)")

        let gone = Self.words(Self.window(Self.infra(missing: true)))
        // Drawn three times (row, strip, block); text recognition missed a small one on a CI runner, so the
        // count is not asserted here. `MissingFolderTests` pins the row and the Overview state by value.
        #expect(Self.has(gone, "Folder not found"), "\(gone)")
        #expect(Self.has(gone, "found or opened") && Self.has(gone, "Remove from Sidebar"), "\(gone)")
        #expect(!Self.has(gone, "use Skillcask yet"), "no Set Up block: \(gone)")
        #expect(!Self.has(gone, Self.reveal), "nothing to reveal: \(gone)")
    }

    /// My Skills before its first Set Up: its own block, and no search field or chips over the empty column.
    @Test(.timeLimit(.minutes(1))) func theWindowDrawsNoListControlsOverMySkillsNeverSetUp() {
        func personal(setUp: Bool) -> [String] {
            let stores = Boot.fixtures(selecting: .personal, selection: nil, personalSetUp: setUp)
            stores.settings.recentProjects = []
            return Self.words(Self.window(stores))
        }
        let ready = personal(setUp: true)
        #expect(Self.has(ready, "Needs attention") && Self.has(ready, "Search"), "\(ready)")

        let first = personal(setUp: false)
        #expect(Self.has(first, "set up yet") && Self.has(first, "personal skills"), "\(first)")
        #expect(!Self.has(first, "Needs attention") && !Self.has(first, "Search"), "\(first)")
        #expect(!Self.has(first, "Remove from Sidebar") && !Self.has(first, "use Skillcask yet"), "\(first)")
    }

    /// A Set Up that fails in a project without skills.toml says so in the empty list column, not only in Activity.
    @Test(.timeLimit(.minutes(1))) func aFailedRunShowsItsBannerInTheEmptyListColumn() async throws {
        let stores = Self.infra(missing: false)
        let column = NotSetUpColumn().environment(stores.runner).environment(stores.app)
        let size = CGSize(width: Size.listWidth, height: 300)
        #expect(Self.words(column, size: size).isEmpty)

        let client = FakeCLIClient()
        let scope = Boot.infraScope
        let gone = CLIError.folderMissing(path: scope.root.path, reason: "No such file or directory")
        await client.script(.initialize, in: scope, .error(gone))
        let store = ScopeStore(scope: scope, client: client, capabilities: Capabilities(version: Capabilities.minimum))
        await stores.runner.setUp(in: store)
        #expect(stores.runner.banner != nil)
        let words = Self.words(column, size: size)
        #expect(Self.has(words, "found or opened"), "\(words)")
    }
}
