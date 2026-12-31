import SkillcaskDomain

/// How a link reached the app, for what becomes of it (`LinkInbox`).
struct LinkArrival {
    var at = ContinuousClock.now
    /// A file panel was up, which macOS runs modally: the link must not open a sheet behind it.
    var isBehindPanel = false
}

/// The one link the app holds (`AddLink`), and what is to become of it. Pure: `AppStore+Links` feeds it the links
/// and what keeps Add Skill from opening.
///
/// A link opens the sheet by itself only when nothing but the app's start stood in the way, and only for
/// `openingLimit`. Anything else (a command, a sheet, a panel, a scope that is not set up) leaves it `waiting` for a
/// click, for good: a sheet must not come up by itself minutes after the link was followed.
struct LinkInbox: Hashable {
    enum Held: Hashable {
        /// Opens Add Skill as soon as the app has started and read its scope, if that is before `until`.
        case opening(package: String, until: ContinuousClock.Instant)
        /// Offered to the user, with why it cannot be shown now (`AppStore.addSkillBlock(runner:)`).
        /// `behindPanel` says a file panel kept it from opening, at its arrival or later, which nothing else tells
        /// once the panel is gone.
        case waiting(package: String, behindPanel: Bool = false)
        /// The last link was not one the app reads.
        case invalid

        var package: String? {
            switch self {
            case .opening(let package, _), .waiting(let package, _): package
            case .invalid: nil
            }
        }
    }

    /// How long after its arrival a link may still open the sheet by itself.
    static let openingLimit = Duration.seconds(10)

    /// Nil when no link is held. A newer link replaces an older one, valid or not.
    private(set) var held: Held? {
        didSet {
            // The same link again is judged anew (`receive`), but is no news.
            if held != oldValue, held?.package == nil || held?.package != oldValue?.package {
                isAnnounced = false
            }
        }
    }
    /// The package a link put in the open Add Skill sheet, while it is still what the sheet shows.
    private(set) var shown: String?
    /// VoiceOver heard about the held link (`announceOnce()`).
    private var isAnnounced = false

    /// The package held for the sheet, whether it opens by itself or waits for a click.
    var package: String? { held?.package }

    /// When a link that opens by itself stops doing so; nil when none is held.
    var opensUntil: ContinuousClock.Instant? {
        if case .opening(_, let deadline) = held { deadline } else { nil }
    }

    /// A link arrived. One for the package the sheet shows asks for nothing more; one for the package already held
    /// is judged again (`opensNow`), so it changes nothing while the same thing stands in its way.
    mutating func receive(_ link: AddLink, arrival: LinkArrival = LinkArrival()) {
        switch link {
        case .invalid: held = .invalid
        case .package(shown): held = nil
        case .package(let package) where arrival.isBehindPanel: held = .waiting(package: package, behindPanel: true)
        case .package(let package): held = .opening(package: package, until: arrival.at + Self.openingLimit)
        }
    }

    /// Whether the held link opens Add Skill now, given what keeps the sheet from opening and whether a file panel
    /// is up. One that no longer may open by itself, or would open under the panel, waits for a click from here on.
    mutating func opensNow(
        blockedBy block: ToolbarRules.AddSkillBlock?, isBehindPanel: Bool = false,
        at now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard case .opening(let package, let deadline) = held else { return false }
        let meetsPanel = block == nil && isBehindPanel
        if now >= deadline || block?.isStartingUp == false || meetsPanel {
            held = .waiting(package: package, behindPanel: meetsPanel)
            return false
        }
        return block == nil
    }

    /// Hands the held package to the Add Skill sheet, which shows it from now on; nil when none is held.
    @discardableResult mutating func take() -> String? {
        guard let package else { return nil }
        shown = package
        held = nil
        return package
    }

    /// An Add Skill sheet opened: what it says about a link that is not valid is about one that comes from now on.
    mutating func sheetOpened() {
        if held == .invalid {
            held = nil
        }
    }

    /// The sheet's field names a package a link had put there, also typed again: a link for it asks for nothing more.
    mutating func sheetShows(_ package: String) {
        shown = package
        if self.package == package {
            held = nil
        }
    }

    /// The Add Skill sheet closed, or its field names no link's package.
    mutating func sheetMovedOn() {
        shown = nil
    }

    /// Dismiss: forgets the held link, valid or not.
    mutating func dismiss() {
        held = nil
    }

    /// Whether VoiceOver is still to hear about the held link: true once per link, whichever window asks. One that
    /// opens by itself says so in its sheet, or here once it waits.
    mutating func announceOnce() -> Bool {
        guard held != nil, opensUntil == nil, !isAnnounced else { return false }
        isAnnounced = true
        return true
    }
}
