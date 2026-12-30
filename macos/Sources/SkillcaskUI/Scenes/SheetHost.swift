import SkillcaskCore
import SwiftUI

/// What `MainWindow` shows for `AppStore.presentedSheet`: one destination per `AppStore.Sheet` case, each in its
/// own feature file, over the selected scope's store. `.remove` is never a sheet (it is `RemoveAlert`), nor is
/// `.sync` (the confirmation in front of Sync, `SyncQuestionDialog`). A plain
/// view, so the render tool can draw a sheet as a registry entry at its size (`Size.reviewSheet` …) without a
/// presenting window. Add Skill goes through `AddSkillSheetHost`, which sizes the resizable sheet from the settings
/// and `presenter`, the window presenting it. Every other sheet covers the strip of a link that waits, so it carries
/// that link's note (`waitingLinkNote()`).
struct SheetHost: View {
    let sheet: AppStore.Sheet
    let store: ScopeStore
    var presenter: WindowRef?
    let onClose: () -> Void

    var body: some View {
        switch sheet {
        case .update(let package, let target, let reviewOnly):
            ReviewUpdateSheet(
                target: .package(package, version: target, reviewOnly: reviewOnly), store: store, onClose: onClose
            )
            .waitingLinkNote()
        case .updateAll:
            ReviewUpdateSheet(target: .all, store: store, onClose: onClose)
                .waitingLinkNote()
        case .addSkill(let start):
            AddSkillSheetHost(start: start, store: store, presenter: presenter, onClose: onClose)
        case .adopt(let skills):
            AdoptSheet(skills: skills, store: store, onClose: onClose)
                .waitingLinkNote()
        case .findProjects(let root):
            FindProjectsSheet(root: root, onClose: onClose)
                .waitingLinkNote()
        case .remove, .sync:
            EmptyView()
        }
    }
}
