/// A link that asks the app to show a package: `skillcask://add?package=<vendor>/<name>`.
///
/// Any web page can offer one, so only this one shape is read and everything else is `invalid`, with no detail and
/// nothing of the link kept: a message about it can never show what the page wrote. The text is read by hand:
/// `URLComponents` corrects and normalizes what it is given, differently from one macOS to the next. In the app it is
/// `URL.absoluteString`, the link as macOS hands it over, which may already spell the scheme and `add` otherwise than
/// the page did; whatever else was written there is escaped, and so refused.
public enum AddLink: Hashable, Sendable {
    /// A registry package's name (`PackageSpec.isPackageName`), never a source or a constraint.
    case package(String)
    case invalid

    /// The scheme the released app registers.
    public static let defaultScheme = "skillcask"
    /// The longest link read, in bytes; `isPackageName` has no limit of its own.
    public static let maximumLength = 512

    /// Reads `text`, whose scheme must be `scheme`. The scheme and `add` may be in any case and the name's `/`
    /// written `%2F`; nothing else may be escaped, added, repeated or left out.
    public init(_ text: String, scheme: String = AddLink.defaultScheme) {
        self = Self.packageName(in: text, scheme: scheme).map(Self.package) ?? .invalid
    }

    private static func packageName(in text: String, scheme: String) -> String? {
        // ASCII first: past it, characters that only look alike can compare equal (the Kelvin sign and `K`).
        guard text.utf8.count <= maximumLength, text.utf8.allSatisfy(Unicode.ASCII.isASCII) else { return nil }
        let action = "\(scheme)://add"
        let parameter = "?package="
        let rest = text.dropFirst(action.count)
        guard text.prefix(action.count).lowercased() == action.lowercased(), rest.hasPrefix(parameter) else {
            return nil
        }
        // Decoded once: the `%` of any other escape, a doubly encoded slash included, stays and is refused.
        let name = rest.dropFirst(parameter.count).replacing("%2F", with: "/").replacing("%2f", with: "/")
        return PackageSpec.isPackageName(String(name)) ? String(name) : nil
    }
}
