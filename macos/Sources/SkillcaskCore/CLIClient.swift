/// The seam between the app and the CLI. `ProcessRunner` is the only production implementation; tests use a fake
/// that returns scripted results and records invocations.
public protocol CLIClient: Sendable {
    /// Runs to completion. Cancelling the calling task terminates the child and throws `CLIError.cancelled`.
    func run(_ invocation: Invocation) async throws(CLIError) -> RunResult

    /// Like `run`, with every line handed to `onLine` as it arrives, for the live log of a long mutation.
    func run(
        _ invocation: Invocation, onLine: @escaping @Sendable (OutputLine) -> Void
    ) async throws(CLIError) -> RunResult
}

extension CLIClient {
    public func run(_ invocation: Invocation) async throws(CLIError) -> RunResult {
        try await run(invocation) { _ in }
    }

    /// Decoded in one step: the document, or the error the missing document stands for.
    public func document<T: Decodable & Sendable>(
        _ type: T.Type, for invocation: Invocation
    ) async throws(CLIError) -> T {
        try await run(invocation).document(type)
    }

    /// `--version` through the gate: the parsed `Capabilities`, or why the binary cannot be used.
    public func capabilities(via invocation: Invocation) async throws(CLIError) -> Capabilities {
        let result = try await run(invocation)
        let output = result.stdoutText
        guard let version = Version(cliOutput: output) else {
            throw .unreadableVersion(output: output.isEmpty ? result.stderr : output)
        }
        let capabilities = Capabilities(version: version)
        if capabilities.isTooOld {
            throw .tooOld(found: version, needs: Capabilities.minimum)
        }
        return capabilities
    }

    /// Whether the binary has `--force` (spec D76, `Capabilities.Feature.force`): `invocation` is `install --help`,
    /// and the help of a CLI with the flag lists it on a line of its own (`--force[=<SKILL>...]`). Asking is free
    /// of side effects on every CLI: clap prints the help before any code of the command runs. Anything but that
    /// line on exit 0 (a failure, a timeout, another program's output) means no: the app then behaves as with a
    /// CLI from before the guard, asking about the whole scope and sending the plain command.
    public func knowsForce(via invocation: Invocation) async -> Bool {
        guard let result = try? await run(invocation), case .exited(0) = result.status else { return false }
        return Capabilities.helpListsForce(result.stdoutText)
    }
}

extension Capabilities {
    /// `help` (the stdout of `install --help`) has an option line that starts with `--force`.
    public static func helpListsForce(_ help: String) -> Bool {
        help.split(whereSeparator: \.isNewline)
            .contains { line in
                let option = line.drop(while: \.isWhitespace)
                return option.hasPrefix("--force[=") || option.hasPrefix("--force ") || option == "--force"
            }
    }
}
