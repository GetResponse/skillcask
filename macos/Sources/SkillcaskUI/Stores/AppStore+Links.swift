import SkillcaskCore
import SkillcaskDomain

/// Links that ask for a package (`AddLink`): when one opens Add Skill, and when it waits for a click (`LinkInbox`).
extension AppStore {
    /// Why Add Skill… cannot open now; nil when it can. The one check behind the toolbar's button, ⌘N and a link,
    /// which is stricter than `request(_:)`: that one knows no running command, no missing skills.toml and no scope
    /// still being read.
    func addSkillBlock(runner: ActionRunner) -> ToolbarRules.AddSkillBlock? {
        if case .addSkill = presentation?.sheet { return .addSkillOpen }
        if isOnboarding { return .onboarding }
        // The read in front of a Sync also counts as presenting, but it is a command to the user.
        if isPresenting { return isDeciding ? .busy : .presenting }
        guard let store = selectedStore else { return .noScope }
        return ToolbarRules.addSkillBlock(
            store.snapshot, presentation: store.presentation, isSetUp: isSetUp(store.scope),
            hasFolder: hasFolder(store.scope), isBusy: runner.isRunning)
    }

    /// A link arrived: opens Add Skill for it when the app is idle, holds it otherwise (`links`).
    func receive(_ link: AddLink, runner: ActionRunner, arrival: LinkArrival = LinkArrival()) {
        links.receive(link, arrival: arrival)
        settleLink(runner: runner)
        linkDeadline?.cancel()
        linkDeadline = links.opensUntil.map { deadline in
            Task { [weak self] in
                guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
                self?.settleLink(runner: runner)
            }
        }
    }

    /// Opens the held link if it only waited for the app's start and no file panel is up (`isBehindPanel`);
    /// `MainWindow` calls it whenever `addSkillBlock(runner:)` changes.
    func settleLink(runner: ActionRunner) {
        if links.opensNow(blockedBy: addSkillBlock(runner: runner), isBehindPanel: isBehindPanel()) {
            openHeldLink(loadsPreview: false, runner: runner)
        }
    }

    /// Whether `showLink(runner:)` has something to show: the waiting link once Add Skill can open, else the one in the
    /// open sheet while its Load Preview can be pressed. A link that waits in that sheet has the strip's Show. A file
    /// panel is left out on purpose: nothing observable tells when it closes, so a menu item disabled for it could
    /// stay dimmed. `openHeldLink` asks for the panel at the press instead.
    func canShowLink(runner: ActionRunner) -> Bool {
        links.package == nil ? searchAwaitingPreview?.canLoadPreview == true : addSkillBlock(runner: runner) == nil
    }

    /// Show Preview on the waiting link, or Show Link Preview for the open sheet's: that press is the click the
    /// preview needs.
    func showLink(runner: ActionRunner) {
        if links.package == nil {
            searchAwaitingPreview?.loadPreview()
        } else {
            openHeldLink(loadsPreview: true, runner: runner)
        }
    }

    /// Opens Add Skill with the held link's package in the field. The link stays held while
    /// `addSkillBlock(runner:)` names a reason or a file panel is up (`isBehindPanel`): a key or a menu item that
    /// reaches here under the panel opens no sheet behind it either.
    private func openHeldLink(loadsPreview: Bool, runner: ActionRunner) {
        guard let package = links.package, addSkillBlock(runner: runner) == nil, !isBehindPanel(),
            request(.addSkill(.link(package: package, loadsPreview: loadsPreview)))
        else { return }
        links.take()
    }

    // MARK: - What the user is told

    /// What there is to say about the held link, and where (`LinkOffer.place`).
    func linkOffer(runner: ActionRunner) -> LinkOffer? {
        LinkOffer(
            held: links.held, blockedBy: addSkillBlock(runner: runner), scope: selectedScope,
            isRunning: runner.isRunning)
    }

    /// What VoiceOver is to hear about the held link now; nil when it heard it, from this window or another.
    func linkAnnouncement(runner: ActionRunner) -> String? {
        guard let offer = linkOffer(runner: runner), links.announceOnce() else { return nil }
        return offer.spoken
    }
}
