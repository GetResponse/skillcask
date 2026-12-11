/// The skills a command refused to replace because they were edited in place (spec D76, exit 6,
/// `ExitCode.modified`): nothing was written, and the same command with `--force=<skill>,…` goes through.
///
/// The CLI prints no machine-readable form of the list, so this reads its message as `src/commands.rs`
/// (`preflight`, `conflicts`) shapes it, end to end:
///
///     <n> skill(s) modified after skillcask installed them; nothing was changed:
///       <store path>/<skill> (<package> <version>)
///       <store path>/<skill> (no longer in skills.lock)
///
/// `StderrReport` hands the indented lines over as lines of the error. A skill's name is the last component of
/// its path, and only `[a-z0-9-]` (`src/skill.rs` `valid_name`), so no part of a line can be taken for another.
/// Nothing is read unless every line parses and the lines are as many as the message counts: a message worded
/// otherwise is a plain failure, never a shorter list. The words are checked against that source by
/// `ModifiedSkillsTests`, so a change of wording fails a test.
public struct ModifiedSkills: Hashable, Sendable {
    /// One folder of the list.
    public struct Folder: Hashable, Sendable {
        /// The skill's name, which `--force=` takes.
        public let skill: String
        /// The folder as printed: `.agents/skills/pdf`, `~/.agents/skills/pdf` in the personal scope.
        public let path: String
        /// The package whose locked files would replace the folder; nil for a folder that left skills.lock, which
        /// `--force` would delete.
        public let package: String?
        /// That package's locked version.
        public let version: String?

        public init(skill: String, path: String, package: String?, version: String?) {
            self.skill = skill
            self.path = path
            self.package = package
            self.version = version
        }
    }

    /// Every folder the CLI listed, in its order.
    public let folders: [Folder]
    /// The CLI said that it could not read the git history of skills.lock (outside a repository, a shallow or
    /// partial clone): a version the lock pinned before cannot be told from an edit then, so a listed skill may
    /// only be out of date. Read from the line the CLI prints under its hint (`historyNote`).
    public let historyUnread: Bool

    public init(folders: [Folder], historyUnread: Bool = false) {
        self.folders = folders
        self.historyUnread = historyUnread
    }

    /// The start of that line, as `preflight` prints it.
    static let historyNote = "the git history of skills.lock could not be read"

    /// The skills that stopped the command: locked, edited, and replaced when `--force=` names them. Naming all
    /// of them is what lets the command through.
    public var replaced: [String] {
        folders.filter { $0.package != nil }.map(\.skill)
    }

    /// The edited folders that left skills.lock. They did not stop the command and it keeps them, with a warning,
    /// unless `--force=` names them: then it deletes them.
    public var leaving: [String] {
        folders.filter { $0.package == nil }.map(\.skill)
    }

    static let leftTheLock = "no longer in skills.lock"

    /// The list `message` (the CLI's `error:` lines) carries; nil when it is not that refusal, worded as above.
    public init?(message: String) {
        let head = #/(?<count>\d+) skill\(s\) modified after skillcask installed them; nothing was changed:/#
        let line = #/(?<path>(?:[^\s()]+/)?(?<skill>[a-z0-9][a-z0-9-]*)) \((?<what>[^()]+)\)/#
        let lines = message.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first, let counted = first.wholeMatch(of: head), let count = Int(counted.count)
        else { return nil }
        var folders: [Folder] = []
        for text in lines.dropFirst() {
            guard let match = text.wholeMatch(of: line) else { return nil }
            let what = String(match.what)
            var package: String?
            var version: String?
            if what != Self.leftTheLock {
                let words = what.split(separator: " ")
                guard words.count == 2 else { return nil }
                package = String(words[0])
                version = String(words[1])
            }
            folders.append(
                Folder(skill: String(match.skill), path: String(match.path), package: package, version: version))
        }
        guard count > 0, folders.count == count, folders.contains(where: { $0.package != nil }) else { return nil }
        self.init(folders: folders)
    }

    /// The same list, with what the run's stderr says about the history.
    public init?(message: String, stderr: String) {
        guard let read = ModifiedSkills(message: message) else { return nil }
        let unread = stderr.split(whereSeparator: \.isNewline)
            .contains {
                $0.drop(while: \.isWhitespace).hasPrefix(Self.historyNote)
            }
        self.init(folders: read.folders, historyUnread: unread)
    }

    /// The list `error` carries: a CLI failure with exit 6 whose message is that refusal; nil for anything else.
    public init?(_ error: CLIError?) {
        guard case .failed(.modified, let message, _, let stderr, _) = error else { return nil }
        self.init(message: message, stderr: stderr)
    }
}
