import Foundation
import SkillcaskCore

/// The dashed block of a scope that has nothing to show yet, as data: what it says and which buttons it offers.
/// Pure, so the tests pin that every button does something for the scope it is drawn for.
struct SetUpBlock: Hashable {
    enum Action: Hashable {
        /// `init` in the scope.
        case setUp
        /// The open panel, as File › Open Folder…: the way to a project that was moved.
        case openFolder
        /// Projects only: My Skills is always in the sidebar.
        case removeFromSidebar
    }

    /// The SF Symbol over the title.
    let icon: String
    let title: String
    let body: String
    let actions: [Action]

    /// Overview-States "Folder without skills.toml" for a project; for My Skills its own words, naming the file
    /// `init -g` writes (`manifest`, with the home directory as `~`), and Set Up alone.
    static func notSetUp(_ scope: Scope, manifest: String) -> SetUpBlock {
        if scope.isPersonal {
            return SetUpBlock(
                icon: "person.crop.circle", title: EmptyCopy.personalNotSetUpTitle,
                body: EmptyCopy.personalNotSetUpBody(manifest: manifest),
                actions: [.setUp])
        }
        // The agents Set Up would link are not known before `init` runs, so the body names none.
        return SetUpBlock(
            icon: "folder.badge.questionmark", title: EmptyCopy.notSetUpTitle, body: EmptyCopy.notSetUpBody(agents: []),
            actions: [.setUp, .removeFromSidebar])
    }

    /// A project whose folder cannot be found: `init` has nowhere to write, so no Set Up. The app has no way to
    /// move a project, so the way on is to open the folder where it is now, or to drop the row.
    static func folderMissing(path: String) -> SetUpBlock {
        SetUpBlock(
            icon: "folder.badge.questionmark", title: EmptyCopy.folderMissingTitle,
            body: EmptyCopy.folderMissingBody(path: path),
            actions: [.openFolder, .removeFromSidebar])
    }
}
