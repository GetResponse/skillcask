import AppKit
import SkillcaskCore
import SkillcaskUpdates
import Testing

@testable import SkillcaskUI

/// The toolbar's Sync as SwiftUI builds it in a real window: the button is disabled when it has nothing to do and
/// carries `.help`'s text in both states. The text is read from the button's accessibility help, which macOS 26 and 27
/// both fill: `NSToolbarItem.toolTip` has it on 27 and is nil on 26, for an enabled button too. Whether the tooltip is
/// drawn on hover is not tested here.
@Suite(.serialized) @MainActor struct ToolbarHostTests {
    /// The window toolbar's items, those inside a group included: SwiftUI may bridge a `ToolbarItemGroup` either way.
    static func items(of window: NSWindow) -> [NSToolbarItem] {
        (window.toolbar?.items ?? []).flatMap { [$0] + (($0 as? NSToolbarItemGroup)?.subitems ?? []) }
    }

    /// The accessibility element of the button in `item`.
    static func button(in item: NSToolbarItem) throws -> NSObject {
        let view = try #require(item.view, "the item has no view")
        return try #require(
            NarrowDetailLayoutTests.accessibilityPaths(under: view).compactMap(\.last)
                .first { element in
                    let role = NarrowDetailLayoutTests.accessibilityAnswer("accessibilityRole", of: element) as? String
                    return role == NSAccessibility.Role.button.rawValue
                }, "the item draws no button")
    }

    /// Whether `button` is enabled, as VoiceOver hears it. `NSToolbarItem.isEnabled` stays true for a disabled
    /// SwiftUI button.
    static func isEnabled(_ button: NSObject) throws -> Bool {
        try #require(button.responds(to: NSSelectorFromString("isAccessibilityEnabled")))
        return try #require(button.value(forKey: "accessibilityEnabled") as? Bool)
    }

    @Test(
        .timeLimit(.minutes(1)),
        arguments: [
            (Boot.apiScope, ShellCopy.syncHelp, true),
            (Boot.websiteScope, ShellCopy.syncHelp(blockedBy: .nothingToSync, isStale: false), false),
        ])
    func syncSaysItsTooltipEnabledOrNot(scope: Scope, tooltip: String, isEnabled: Bool) throws {
        _ = NSApplication.shared
        // SwiftUI builds no accessibility tree without it; put back afterwards (as in `NarrowDetailLayoutTests`).
        let enhanced = "AXEnhancedUserInterface"
        let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        let before =
            NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() as? NSNumber
        NSApp.perform(setter, with: NSNumber(value: true), with: enhanced)
        defer { NSApp.perform(setter, with: before ?? NSNumber(value: false), with: enhanced) }
        let stores = Boot.fixtures(selecting: scope, selection: nil)
        let updates = SidebarCardLayoutTests.updates(UpdateState(consent: .declined))
        try SidebarCardLayoutTests.withMainWindow(updates: updates, stores: stores) { window in
            let sync = try #require(
                Self.items(of: window).first { $0.label == ShellCopy.sync }, "no Sync in the window's toolbar")
            let button = try Self.button(in: sync)
            #expect(NarrowDetailLayoutTests.accessibilityAnswer("accessibilityHelp", of: button) as? String == tooltip)
            #expect(try Self.isEnabled(button) == isEnabled)
        }
    }
}
