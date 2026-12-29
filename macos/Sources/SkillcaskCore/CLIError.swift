import Foundation

/// Everything that can go wrong between the app and the `skillcask` binary. The UI maps each case to copy; nothing
/// here is user-facing text.
public enum CLIError: Error, Hashable, Sendable {
    /// No executable `skillcask` at the configured path or on the search path.
    case binaryMissing(searched: [String])
    /// The configured path is the running Skillcask app itself (`Locator.isSelf`), never probed: running it would
    /// start another app.
    case binaryIsApp(path: String)
    /// The binary answered `--version` with something that is not a skillcask version line.
    case unreadableVersion(output: String)
    case tooOld(found: Version, needs: Version)
    /// The request needs a `Capabilities.Feature` this CLI does not have.
    case unsupported(feature: String)
    /// The command could not be built: an empty package list, a search to remember without a choice, …
    case invalidInvocation(String)
    /// `Process.run()` threw for another reason than a missing working directory: the file is not executable, …
    case launchFailed(String)
    /// `Process.run()` threw and the scope's folder, the child's working directory, cannot be found (deleted,
    /// moved, its volume not mounted, or not reachable for this user). `reason` is what the system said, which
    /// tells a folder that is not there from one this user may not open.
    case folderMissing(path: String, reason: String)
    /// The CLI exited non-zero without printing a document; `message` and `hint` come from stderr. `receivedAt` is
    /// when the run ended (`RunResult.receivedAt`), which turns a wait the CLI names (`retry in 2 min`) into a time
    /// that does not go stale on screen.
    case failed(code: ExitCode, message: String, hint: String?, stderr: String, receivedAt: ReceivedAt = .unknown)
    /// The task was cancelled and the child terminated on our request.
    case cancelled
    /// The child died from a signal we did not send.
    case killed(signal: Int32)
    /// Exit 0 but nothing on stdout where a `--json` document was expected.
    case noDocument
    /// stdout was not the expected document; `raw` is kept for the Details disclosure, never parsed again.
    case decode(String, raw: Data)
    case outputTooLarge(limit: Int)
    /// A read-only command did not answer within `after` (`GuardedClient.readTimeout`); the app stopped it.
    case timedOut(after: Duration)
}

extension CLIError {
    /// What the CLI said to do; nil when it gave no hint, or never ran.
    public var hint: String? {
        if case .failed(_, _, let text, _, _) = self { text } else { nil }
    }

    /// When a failed run ended. It travels with the failure but is not part of what the failure says: two failures
    /// with the same words compare equal (and hash alike) whenever they happened.
    public struct ReceivedAt: Hashable, Sendable {
        /// Nil where no run produced the error (a fake client, a preview).
        public let date: Date?

        public static let unknown = ReceivedAt(nil)

        public init(_ date: Date?) {
            self.date = date
        }

        public static func == (_: ReceivedAt, _: ReceivedAt) -> Bool { true }

        public func hash(into _: inout Hasher) {}
    }
}
