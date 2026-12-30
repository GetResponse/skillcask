/// The words about a link that asks for a package (`AddLink`), in the Add Skill sheet opened from one. All invented:
/// no board draws links. A package name is shown only after it passed the parser's grammar; nothing of an invalid link
/// is ever repeated.
enum LinkCopy {
    // MARK: - The Add Skill sheet

    /// The bold lead of the notice in the results column.
    static let noticeTitle = "Opened from a link."

    /// `Any web page can offer one. Check that acme/review-tools is the package you want.`; the name in mono.
    static func notice(_ package: String) -> String {
        "Any web page can offer one. Check that \(package) is the package you want."
    }

    /// What VoiceOver hears when the sheet shows a link's package.
    static func opened(_ package: String) -> String {
        "\(noticeTitle) Check that \(package) is the package you want."
    }

    /// Over the package's name in the preview pane, until its preview is asked for.
    static let notLoaded = "Nothing has been looked up yet. The preview shows what this package adds."
    static let loadPreview = "Load Preview"
    /// Load Preview's help, which VoiceOver reads as its hint.
    static let loadPreviewHelp = "Press ⇧⌘N to load the preview. Return does nothing for a package opened from a link."
    /// Add's help while Return does not add.
    static let addHelp = "Press ⌘↩ to add. Return does nothing for a package opened from a link."

    /// What VoiceOver hears when the preview of a link's package has loaded: `Preview of acme/review-tools loaded. 2
    /// skills.`
    static func previewLoaded(_ package: String, skills: Int) -> String {
        let loaded = "Preview of \(package) loaded."
        return switch skills {
        case 0: loaded
        case 1: loaded + " 1 skill."
        default: loaded + " \(skills) skills."
        }
    }
}
