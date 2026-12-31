import SkillcaskCore

/// The words about a link that asks for a package (`AddLink`): the strip of a link that waits (`LinkOffer`), and the
/// Add Skill sheet opened from one. All invented: no board draws links. A package name is shown only after it passed
/// the parser's grammar; nothing of an invalid link is ever repeated.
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

    // MARK: - The strip

    static let showPreview = "Show Preview"
    static let show = "Show"
    static let dismiss = OutcomeCopy.dismiss

    /// `Link to acme/review-tools`: the title over the skills list.
    static func waitingTitle(_ package: String) -> String {
        "Link to \(package)"
    }

    /// While the link opens by itself: what it waits for, the start or the read of `scope`.
    static func opening(in scope: Scope?) -> String {
        "Add Skill opens as soon as Skillcask has \(scope.map { "read \(ShellCopy.name(of: $0))" } ?? "started")."
    }

    /// What Show Preview does in `scope`, or why it cannot be pressed now. `scope` is nil only while the app starts,
    /// for the reasons that name none.
    static func waiting(in scope: Scope?, blockedBy block: ToolbarRules.AddSkillBlock?) -> String {
        let scope = scope ?? .personal
        let name = ShellCopy.name(of: scope)
        let elsewhere = scope.isPersonal ? "choose a project in the sidebar" : "choose another scope in the sidebar"
        return switch block {
        case nil: "Show its preview to add it to \(name)."
        case .addSkillOpen, .presenting: "Finish what is open in this window to show its preview."
        case .onboarding: "You can show the preview when the command-line tool is ready."
        case .noScope: "Skillcask is still starting."
        case .folderMissing: "The folder of \(name) was not found. Choose another scope in the sidebar."
        case .notSetUp: "\(name) isn’t set up yet. Set it up, or \(elsewhere)."
        case .busy: "A command is still running. You can show the preview when it has finished."
        case .loading: "Skillcask is still reading \(name)."
        case .notLoaded:
            "\(scope.isPersonal ? name : "The skills of \(name)") could not be read. Refresh, or \(elsewhere)."
        }
    }

    /// Before what Show Preview does, for a link that came, or would have opened, while a file panel was up.
    static let behindPanel = "A file panel was open, so this link had to wait."

    /// At the top of a sheet that covers the strip: why the link waits. Nil when no such sheet is up.
    static func note(_ package: String, blockedBy block: ToolbarRules.AddSkillBlock?) -> String? {
        switch block {
        case .presenting: "The link to \(package) is waiting. Finish or close this sheet to show its preview."
        case .onboarding: "The link to \(package) is waiting until the command-line tool is ready."
        case nil, .addSkillOpen, .noScope, .folderMissing, .notSetUp, .busy, .loading, .notLoaded: nil
        }
    }

    /// `A link asks for acme/review-tools.`: the lead inside an open Add Skill sheet.
    static func asksTitle(_ package: String) -> String {
        "A link asks for \(package)."
    }

    static let asks = "Showing it replaces what this sheet shows."
    static let asksWhileAdding = "You can show it when this add has finished."

    static let invalidTitle = "This link isn’t valid."
    static let invalid = "It may be mistyped or made for a newer version of Skillcask. Nothing was opened."

    // MARK: - Menu bar

    static let menuShow = "Show Link Preview"
    static let menuDismiss = "Dismiss Link"
}
