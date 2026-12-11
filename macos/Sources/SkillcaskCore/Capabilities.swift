/// What the located CLI can do, derived from its version. Everything the app needs beyond `minimum` is a
/// `Feature` it checks before use, so one app binary works with every supported CLI release.
public struct Capabilities: Hashable, Sendable {
    /// Additions to the CLI that the app uses when present and works around when absent.
    public enum Feature: String, CaseIterable, Hashable, Sendable {
        /// Planned: `audit --json` also lists not-managed skills with `kind: "not managed"`. At 0.9.4 `audit`
        /// builds its rows from the lock, the hand-written and the project skills only, so a not-managed skill
        /// has no findings and no reach until this ships.
        case auditNotManaged
        /// `add --rename old=new`.
        case addRename
        /// `add` takes several specs and writes them together (D72): the chosen skills of a GitHub repository go as
        /// one `github:owner/repo/skill` spec each.
        case addSpecs
        /// `self-check --json` (D51). Gated, not just tried: 0.9.0–0.10.1 take an unknown command for a plugin and
        /// run `skillcask-<name>` from `PATH` (`src/main.rs` `plugin`), so asking them would start whatever
        /// `skillcask-self-check` lies there. `SelfCheckGate` also lets the bundled CLI through.
        case selfCheck
        /// `--force=<skill>,…` on `install`, `update`, `add` and `remove` (D76): the CLI refuses to replace a skill
        /// edited in place (exit 6, `ExitCode.modified`) unless the flag names it. An older CLI replaces such a
        /// skill unasked and takes the flag for an error, so it is never sent there (`Invocation.force`). No
        /// version turns it on (`shipped`): the binary is asked (`CLIClient.knowsForce(via:)`, once when it is
        /// located), since a build between two releases reports the version of the release before it.
        case force
    }

    /// The oldest CLI the app drives: 0.9.4 has every `--json` document the app reads (D32, D40–D42), `status
    /// --json` keeps `package` a bare name with the requirers in `via`, and `config` reads and writes settings
    /// (D48).
    public static let minimum = Version(0, 9, 4)

    /// The release that shipped each feature beyond `minimum`. A feature that is only planned has no entry, so it
    /// stays off. A pre-release of that version sorts before it (SemVer) and so has the feature off too: an `rc`
    /// may have been cut before the feature landed.
    static let shipped: [Feature: Version] = [.selfCheck: Version(0, 10, 2), .addSpecs: Version(0, 15, 0)]

    public let version: Version
    public let features: Set<Feature>

    /// The features a CLI of `version` is known to have.
    public init(version: Version) {
        self.init(
            version: version, features: Set(Feature.allCases.filter { Self.shipped[$0].map { version >= $0 } ?? false })
        )
    }

    /// An explicit feature set, for tests and for fixtures of a release that does not exist yet.
    public init(version: Version, features: Set<Feature>) {
        self.version = version
        self.features = features
    }

    public func supports(_ feature: Feature) -> Bool {
        features.contains(feature)
    }

    /// The same CLI, known to have `feature` as well: for a feature the binary itself answered for (its help lists
    /// `--force`, or it exited 6), whatever its version says.
    public func adding(_ feature: Feature) -> Capabilities {
        Capabilities(version: version, features: features.union([feature]))
    }

    public var isTooOld: Bool {
        version < Self.minimum
    }
}
