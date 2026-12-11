import Foundation
import Testing

@testable import SkillcaskCore

/// Exit 6 (spec D76) lists the edited skills in the CLI's message alone, so the messages here are the CLI's own
/// (`tests/modified.rs`), and the contract test reads the source that prints them: a change of wording there fails
/// here. `--force=` is built from these names, so a message that is not read whole is not read at all.
@Suite struct ModifiedSkillsTests {
    static let head = "skill(s) modified after skillcask installed them; nothing was changed:"

    @Test(.timeLimit(.minutes(1))) func readsTheFoldersTheCLIListed() throws {
        let skills = try #require(
            ModifiedSkills(
                message: "2 \(Self.head)\n.agents/skills/one (acme/one 1.0.0)\n"
                    + ".agents/skills/two (no longer in skills.lock)"))
        #expect(
            skills.folders == [
                .init(skill: "one", path: ".agents/skills/one", package: "acme/one", version: "1.0.0"),
                .init(skill: "two", path: ".agents/skills/two", package: nil, version: nil),
            ])
        #expect(skills.replaced == ["one"], "only a locked skill is replaced, and stops the command")
        #expect(skills.leaving == ["two"], "a folder that left the lock is kept unless it is named")
    }

    /// The personal scope prints its paths from the home folder.
    @Test(.timeLimit(.minutes(1))) func readsThePersonalScopesPaths() throws {
        let skills = try #require(ModifiedSkills(message: "1 \(Self.head)\n~/.agents/skills/a-b2 (acme/one 1.0.0)"))
        #expect(skills.replaced == ["a-b2"] && skills.folders.first?.path == "~/.agents/skills/a-b2")
    }

    /// What the CLI writes to stderr, through `StderrReport` and `RunResult.failure()`: the indented lines stay
    /// lines of the error, the hint and the note under it do not join them.
    @Test(.timeLimit(.minutes(1))) func readsARunsStderr() throws {
        let stderr = """
            warning: --force=nope: no installed skill has that name
            error: 2 \(Self.head)
              .agents/skills/one (acme/one 1.1.0)
              .agents/skills/review-pr (acme/review 2.0.0-rc.1)
              hint: copy what you want to keep, then run again with --force (--force=<skill>,… for some) to replace them with what skills.lock pins
              the git history of skills.lock could not be read, so a version it pinned before cannot be told from an edit

            """
        let invocation = try Invocation(.install(frozen: false), in: .personal, capabilities: Fixture.capabilities)
        let result = RunResult(invocation: invocation, status: .exited(6), stdout: Data(), stderr: stderr)
        let failure = try #require(result.failure())
        guard case .failed(let code, _, let hint, _, _) = failure else {
            Issue.record("not a failure: \(failure)")
            return
        }
        #expect(code == .modified && hint?.hasPrefix("copy what you want to keep") == true)
        let skills = try #require(ModifiedSkills(failure))
        #expect(skills.replaced == ["one", "review-pr"] && skills.leaving.isEmpty)
        #expect(skills.folders.map(\.version) == ["1.1.0", "2.0.0-rc.1"])
    }

    /// Anything not worded as the refusal reads as no list: the failure is then shown as one, never as a shorter
    /// question.
    @Test(.timeLimit(.minutes(1))) func aMessageWordedOtherwiseIsNotRead() {
        for message in [
            "",
            "1 \(Self.head)",
            "2 \(Self.head)\n.agents/skills/one (acme/one 1.0.0)",
            "1 \(Self.head)\n.agents/skills/one (acme/one 1.0.0)\n.agents/skills/two (acme/two 1.0.0)",
            "1 \(Self.head)\n.agents/skills/one",
            "1 \(Self.head)\n.agents/skills/one (acme/one)",
            "1 \(Self.head)\n.agents/skills/One (acme/one 1.0.0)",
            "1 \(Self.head)\n.agents/skills/one,two (acme/one 1.0.0)",
            "1 \(Self.head)\n.agents/skills/one two (acme/one 1.0.0)",
            "1 \(Self.head)\n.agents/skills/one (acme/one 1.0.0) and more",
            "1 \(Self.head)\n.agents/skills/two (no longer in skills.lock)",
            "0 \(Self.head)",
            "1 skill(s) were modified:\n.agents/skills/one (acme/one 1.0.0)",
            ".agents/skills/one exists and was not installed by skillcask on this machine; move it away",
        ] {
            #expect(ModifiedSkills(message: message) == nil, "\(message)")
        }
    }

    /// Outside a repository the CLI adds, under its hint, that it could not read the lock's history: a listed skill
    /// may then only be out of date, which the question says (`SyncQuestion.mayBeOutOfDate`).
    @Test(.timeLimit(.minutes(1))) func theUnreadHistoryIsCarried() throws {
        let refusal = """
            error: 1 \(Self.head)
              .agents/skills/one (acme/one 1.0.0)
              hint: copy what you want to keep, then run again with --force (--force=<skill>,… for some) to replace them with what skills.lock pins

            """
        let note =
            "  the git history of skills.lock could not be read, so a version it pinned before cannot be told from an edit\n"
        let invocation = try Invocation(.install(frozen: false), in: .personal, capabilities: Fixture.capabilities)
        let unread = RunResult(invocation: invocation, status: .exited(6), stdout: Data(), stderr: refusal + note)
        let skills = try #require(ModifiedSkills(unread.failure()))
        #expect(skills.historyUnread && skills.replaced == ["one"])
        let read = RunResult(invocation: invocation, status: .exited(6), stdout: Data(), stderr: refusal)
        #expect(try #require(ModifiedSkills(read.failure())).historyUnread == false)
    }

    /// Only exit 6 carries the list: the same words under another code are not a refusal `--force` answers.
    @Test(.timeLimit(.minutes(1))) func onlyExitSixIsRead() {
        let message = "1 \(Self.head)\n.agents/skills/one (acme/one 1.0.0)"
        #expect(ModifiedSkills(.failed(code: .modified, message: message, hint: nil, stderr: "")) != nil)
        #expect(ModifiedSkills(.failed(code: .problem, message: message, hint: nil, stderr: "")) == nil)
        #expect(ModifiedSkills(.cancelled) == nil && ModifiedSkills(nil) == nil)
    }

    /// The contract: the CLI's source still prints the words this reads (`preflight` and `conflicts` in
    /// `src/commands.rs`, the exit code in `src/error.rs`, the flag in `src/main.rs`, the name rule in
    /// `src/skill.rs`), and the lines of `doctor`, `audit` and `remove` the app reads by their start. Read from the
    /// repository this package lives in.
    @Test(.timeLimit(.minutes(1))) func theCLIStillPrintsTheWordsThisReads() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let commands = try String(contentsOf: root.appending(path: "src/commands.rs"), encoding: .utf8)
        for phrase in [
            "\"{} skill(s) modified after skillcask installed them; nothing was changed:\\n  {}\"",
            "modified.join(\"\\n  \")",
            "format!(\"{} ({} {})\", s.show(&format!(\"{STORE}/{}\", sk.name)), p.name, p.version)",
            "format!(\"{} (no longer in skills.lock)\", s.show(&format!(\"{STORE}/{n}\")))",
            // `DoctorItem`, `LockRestore` and `RemoveAlert.keptCopies` read these by their start.
            "\"{}: modified ({}); {}\"",
            "\"{}: not installed ({}); run `skillcask install`\"",
            "message: \"not installed\".into()",
            "\"kept {shown}: modified or not installed by skillcask\\n  skillcask no longer manages it{force}\"",
            // `ModifiedSkills.historyUnread` reads this line by its start.
            "\"\\n  the git history of skills.lock could not be read, {why}\"",
            "\"\\n  the git history of skills.lock could not be read in full (a partial clone?), {why}\"",
            "\"\\n  the git history of skills.lock could not be read in full (a shallow clone), {why}; `git fetch --unshallow` \\",
            "let why = \"so a version it pinned before cannot be told from an edit\";",
        ] {
            #expect(commands.contains(phrase), "src/commands.rs no longer prints \(phrase)")
        }
        let error = try String(contentsOf: root.appending(path: "src/error.rs"), encoding: .utf8)
        #expect(error.contains("pub const MODIFIED: u8 = 6;"), "src/error.rs: the refusal is no longer exit 6")
        let main = try String(contentsOf: root.appending(path: "src/main.rs"), encoding: .utf8)
        let flag = "#[arg(long, value_name = \"SKILL\", num_args = 0.., value_delimiter = ',', require_equals = true)]"
        let flags: Int = main.components(separatedBy: flag).count - 1
        #expect(flags == 4, "src/main.rs: --force=<skill>,… is no longer on install, update, add and remove")
        let skill = try String(contentsOf: root.appending(path: "src/skill.rs"), encoding: .utf8)
        #expect(
            skill.contains("n.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')"),
            "src/skill.rs: a skill's name may hold more than [a-z0-9-]")
    }
}
