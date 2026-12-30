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

    /// Opens the held link if it only waited for the app's start; `MainWindow` calls it whenever
    /// `addSkillBlock(runner:)` changes.
    func settleLink(runner: ActionRunner) {
        if links.opensNow(blockedBy: addSkillBlock(runner: runner)) {
            openHeldLink(loadsPreview: false, runner: runner)
        }
    }

    /// Show Preview on the waiting link: that press is the click its preview needs.
    func showLink(runner: ActionRunner) {
        openHeldLink(loadsPreview: true, runner: runner)
    }

    /// Opens Add Skill with the held link's package in the field. The link stays held while
    /// `addSkillBlock(runner:)` names a reason.
    private func openHeldLink(loadsPreview: Bool, runner: ActionRunner) {
        guard let package = links.package, addSkillBlock(runner: runner) == nil,
            request(.addSkill(.link(package: package, loadsPreview: loadsPreview)))
        else { return }
        links.take()
    }
}
