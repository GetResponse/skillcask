import SkillcaskCore

/// What the app says about the link it holds (`LinkInbox.Held`), where, and whether its package can be shown now.
/// Pure: `AppStore.linkOffer(runner:)` feeds it the app's state; the skills list and the Add Skill sheet each draw
/// the strip (`LinkStrip`) that is theirs, and what covers the list draws `note` (`WaitingLinkNote`).
struct LinkOffer: Hashable {
    /// Whose strip it is.
    enum Place: Hashable {
        /// Over the skills list.
        case list
        /// In the open Add Skill sheet.
        case sheet
    }

    let place: Place
    /// The package to show; nil for an invalid link, which can only be dismissed.
    let package: String?
    let title: String
    let text: String
    /// Show Preview (Show in the sheet) can be pressed.
    let canShow: Bool
    /// Why the link waits, for the sheet that covers the list and its strip; nil when none does.
    let note: String?

    /// Nil when no link is held.
    /// - Parameters:
    ///   - block: What keeps Add Skill from opening.
    ///   - scope: The selected scope, which the package would be added to; nil before one is selected.
    ///   - isRunning: A command is in flight; in the open sheet it is the sheet's own add.
    init?(held: LinkInbox.Held?, blockedBy block: ToolbarRules.AddSkillBlock?, scope: Scope?, isRunning: Bool) {
        place = block == .addSkillOpen ? .sheet : .list
        switch held {
        case nil:
            return nil
        case .invalid:
            package = nil
            title = LinkCopy.invalidTitle
            text = LinkCopy.invalid
            canShow = false
            note = nil
        case .opening(let package, _):
            self.package = package
            title = LinkCopy.waitingTitle(package)
            text = LinkCopy.opening(in: scope)
            canShow = false
            note = nil
        case .waiting(let package, _) where block == .addSkillOpen:
            self.package = package
            title = LinkCopy.asksTitle(package)
            text = isRunning ? LinkCopy.asksWhileAdding : LinkCopy.asks
            canShow = !isRunning
            note = nil
        case .waiting(let package, let behindPanel):
            self.package = package
            title = LinkCopy.waitingTitle(package)
            let reason = LinkCopy.waiting(in: scope, blockedBy: block)
            text = behindPanel && block == nil ? "\(LinkCopy.behindPanel) \(reason)" : reason
            canShow = block == nil
            note = LinkCopy.note(package, blockedBy: block)
        }
    }

    /// Title and text as one announcement.
    var spoken: String {
        title + (title.hasSuffix(".") ? " " : ". ") + text
    }
}
