import SkillcaskDomain

/// The titles of the filter chips above the list, from the Components board ("Filter chips and
/// buttons"; its "Not managed" reads "Untracked"). Views never spell these; `FilterChipBar` reads them here.
public enum FilterCopy {
    /// The chip title of a filter.
    public static func title(_ filter: Filter) -> String {
        switch filter {
        case .all: "All"
        case .needsAttention: "Needs attention"
        case .updates: "Updates"
        case .notManaged: Labels.untracked
        case .projectSkills: "Project skills"
        }
    }
}
