import Foundation
import Testing

@testable import LintelProviders

@Suite struct DescriptorTests {
    let descriptor = ProviderDescriptor.claudeCode

    @Test func goldenArgv() throws {
        let argv = try descriptor.arguments(model: "sonnet", systemPrompt: "Static prompt.")
        #expect(
            argv == [
                "-p", "--model", "sonnet", "--output-format", "json", "--tools", "", "--no-session-persistence",
                "--disable-slash-commands", "--strict-mcp-config", "--setting-sources", "", "--safe-mode",
                "--system-prompt", "Static prompt.",
            ])
        #expect(descriptor.isolationProblems(arguments: argv).isEmpty)
    }

    @Test func productArgvHasNoUserDataOrPath() throws {
        let argv = try descriptor.arguments(model: "haiku", systemPrompt: "")
        #expect(!argv.contains("--system-prompt"))
        #expect(!argv.joined(separator: " ").contains("/"))
    }

    @Test func theShippedDescriptorIsVerified() {
        // The last commit of PR 215 turns sending on; the owner's qa-approved is the consent for it.
        #expect(ProviderDescriptor.claudeCode.isolationVerified)
    }

    @Test(arguments: [
        "a b", "x;rm", "$(id)", "--tools", "", "sonnet\n", "mo\"del", "über", "-x", String(repeating: "a", count: 65),
    ])
    func modelIDsWithMetacharactersAreRejected(model: String) {
        #expect(!ProviderDescriptor.isValidModelID(model))
        #expect(throws: ProviderError.invalidModel) { try descriptor.arguments(model: model, systemPrompt: "") }
    }

    @Test(arguments: ["sonnet", "haiku", "claude-sonnet-5-5", "claude-opus-5-5[1m]", "m.1_x"])
    func ordinaryModelIDsPass(model: String) {
        #expect(ProviderDescriptor.isValidModelID(model))
    }

    @Test(arguments: [
        "--setting-sources", "--strict-mcp-config", "--no-session-persistence", "--tools", "--disable-slash-commands",
        "--safe-mode",
    ])
    func removingAnyRequirementNamesIt(flag: String) throws {
        var argv = try descriptor.arguments(model: "sonnet", systemPrompt: "")
        let index = try #require(argv.firstIndex(of: flag))
        let takesValue = flag == "--setting-sources" || flag == "--tools"
        argv.removeSubrange(index...(takesValue ? index + 1 : index))
        #expect(descriptor.isolationProblems(arguments: argv) == ["missing:\(flag)"])
    }

    @Test(arguments: ["user", "project", "local", "user,project"])
    func nonEmptySettingSourcesIsAProblem(value: String) throws {
        var argv = try descriptor.arguments(model: "sonnet", systemPrompt: "")
        argv[argv.firstIndex(of: "--setting-sources")! + 1] = value
        #expect(descriptor.isolationProblems(arguments: argv) == ["value:--setting-sources"])
        #expect(
            descriptor.isolationProblems(arguments: argv + ["--setting-sources=\(value)"]) == [
                "value:--setting-sources"
            ])
    }

    @Test func nonEmptyToolsIsAProblem() throws {
        var argv = try descriptor.arguments(model: "sonnet", systemPrompt: "")
        argv[argv.firstIndex(of: "--tools")! + 1] = "Bash"
        #expect(descriptor.isolationProblems(arguments: argv) == ["value:--tools"])
    }

    @Test(arguments: [
        "--settings", "--mcp-config", "--plugin-dir", "--plugin-url", "--add-dir", "--agents", "--continue",
        "--resume", "-c", "-r", "--append-system-prompt", "--dangerously-skip-permissions",
    ])
    func everyForbiddenFlagIsFound(flag: String) throws {
        let argv = try descriptor.arguments(model: "sonnet", systemPrompt: "")
        #expect(descriptor.isolationProblems(arguments: argv + [flag]) == ["forbidden:\(flag)"])
        #expect(descriptor.isolationProblems(arguments: argv + ["\(flag)=x"]) == ["forbidden:\(flag)"])
    }

    @Test(arguments: ["--settings", "-c", "--dangerously-skip-permissions", "-"])
    func aPromptThatLooksLikeAFlagIsRefused(prompt: String) {
        #expect(throws: ProviderError.invalidRequest) {
            try descriptor.arguments(model: "sonnet", systemPrompt: prompt)
        }
    }

    @Test func aFlagNameInsideThePromptIsJustText() throws {
        let argv = try descriptor.arguments(model: "sonnet", systemPrompt: "Never use --settings.")
        #expect(descriptor.isolationProblems(arguments: argv).isEmpty)
    }

    @Test func aTooLongOrNulPromptIsRefused() {
        #expect(throws: ProviderError.invalidRequest) {
            try descriptor.arguments(model: "sonnet", systemPrompt: String(repeating: "a", count: 20_000))
        }
        #expect(throws: ProviderError.invalidRequest) {
            try descriptor.arguments(model: "sonnet", systemPrompt: "a\0b")
        }
    }

    // MARK: output

    @Test func parsesASuccess() {
        let json = #"{"type":"result","is_error":false,"result":"Hello."}"#
        #expect(descriptor.parseOutput(Data(json.utf8)) == .answer("Hello."))
    }

    @Test func parsesTheEventArrayForm() {
        let json = #"[{"type":"system"},{"type":"result","is_error":false,"result":"Hi."}]"#
        #expect(descriptor.parseOutput(Data(json.utf8)) == .answer("Hi."))
    }

    @Test func anEmptyResultOrNonJSONIsAFailure() {
        #expect(descriptor.parseOutput(Data(#"{"is_error":false,"result":""}"#.utf8)) == .failure(.other))
        #expect(descriptor.parseOutput(Data("not json".utf8)) == .failure(.other))
        #expect(descriptor.parseOutput(Data()) == .failure(.other))
    }

    @Test func aCutAnswerIsTruncatedWhateverTheSubtype() {
        let json =
            #"{"subtype":"success","is_error":true,"result":"API Error: Claude's response exceeded the 32000 output token maximum."}"#
        #expect(descriptor.parseOutput(Data(json.utf8)) == .truncated)
    }

    @Test func isErrorIsAFailureWhateverTheText() {
        let json = #"{"is_error":true,"result":"All fine, really."}"#
        #expect(descriptor.parseOutput(Data(json.utf8)) == .failure(.other))
    }

    @Test(arguments: [
        (#"{"is_error":true,"result":"Not logged in - Please run /login"}"#, "", ProviderFailure.notSignedIn),
        (#"{"is_error":true,"result":"Claude usage limit reached"}"#, "", .rateLimited),
        (#"{"is_error":true,"result":"fetch failed ENOTFOUND"}"#, "", .network),
        (#"{"is_error":true,"result":"There was an issue with the selected model"}"#, "", .other),
        ("", "error: unknown option '--zzz'", .incompatibleVersion),
        ("", "error: unknown option '--safe-mode'", .incompatibleVersion),
        ("", "", .other),
    ])
    func classifiesStdoutAndStderr(stdout: String, stderr: String, expected: ProviderFailure) {
        #expect(descriptor.classify(stdout: Data(stdout.utf8), stderr: Data(stderr.utf8), exitCode: 1) == expected)
    }

    /// The texts of Claude Code's error reference, each as the `result` of a failed run.
    @Test(arguments: [
        ("You've hit your session limit · resets 3:45pm", ProviderFailure.rateLimited),
        ("You’ve hit your session limit · resets 3:45pm", .rateLimited),
        ("You've hit your weekly limit · resets Mon 12:00am", .rateLimited),
        ("You’ve hit your Opus limit · resets 3:45pm", .rateLimited),
        ("You've hit your Sonnet limit", .rateLimited),
        ("Claude usage limit reached", .rateLimited),
        ("API Error: 429 rate_limit_error", .rateLimited),
        ("You've hit your monthly spend limit · raise it at https://claude.ai/settings/usage", .spendLimited),
        ("You’ve hit your monthly spend limit", .spendLimited),
        ("You've hit your individual spend limit · ask your admin for a higher limit", .spendLimited),
        ("You've hit your individual usage limit · ask your admin for a higher limit", .spendLimited),
        ("You've hit your org's monthly spend limit", .spendLimited),
        ("You’ve hit your org’s monthly spend limit", .spendLimited),
        ("You've hit your team's shared budget · ask your admin to raise it", .spendLimited),
        (
            "Claude Opus is not available with the Claude Pro plan. If you have updated your subscription plan "
                + "recently, run /logout and /login for the plan to take effect.", .modelNotAvailable
        ),
        (
            "There's an issue with the selected model (claude-opus-5). It may not exist or you may not have access to "
                + "it. Run /model to pick a different model.", .modelNotAvailable
        ),
        ("There’s an issue with the selected model (opus). It may not exist.", .modelNotAvailable),
        ("This model is not available on your plan", .modelNotAvailable),
        ("Not logged in · Please run /login", .notSignedIn),
        ("Login expired · Please run /login", .notSignedIn),
        ("OAuth token revoked · Please run /login", .notSignedIn),
        ("API Error: 401 Invalid authentication credentials", .notSignedIn),
        // A busy server: no screen may say that the user's limit is reached.
        ("API Error: Repeated 529 Overloaded errors. The API is at capacity — this is usually temporary.", .other),
        ("API Error: 529 {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\"}}", .other),
        ("API Error: Server is temporarily limiting requests (not your usage limit)", .other),
        ("API Error: Request rejected (429) · this may be a temporary capacity issue", .other),
        ("Opus is experiencing high load, please use /model to switch to Sonnet", .other),
        ("fetch failed ENOTFOUND", .network),
        ("All fine, really.", .other),
    ])
    func classifiesTheTextsOfClaudeCode(text: String, expected: ProviderFailure) throws {
        let json = try JSONSerialization.data(withJSONObject: ["is_error": true, "result": text])
        #expect(descriptor.classify(stdout: json, stderr: Data(), exitCode: 1) == expected)
        #expect(descriptor.parseOutput(json) == .failure(expected))
        #expect(descriptor.classify(stdout: Data(), stderr: Data(text.utf8), exitCode: 1) == expected)
    }

    // MARK: version and status

    @Test func parsesVersions() {
        #expect(ProviderVersion(parsing: "2.1.328 (Claude Code)")?.parts == [2, 1, 328])
        #expect(ProviderVersion(parsing: "no version here") == nil)
        #expect(ProviderVersion([2, 1, 5]) < ProviderVersion([2, 1, 328]))
        #expect(ProviderVersion([2, 2]) > ProviderVersion([2, 1, 999]))
    }

    @Test func statusFollowsVersionAndLogin() {
        let loggedIn = Data(#"{"loggedIn":true,"email":"nobody@example.invalid"}"#.utf8)
        let out = Data(#"{"loggedIn":false}"#.utf8)
        #expect(descriptor.status(versionOutput: Data("2.1.328 (Claude Code)".utf8), authOutput: loggedIn) == .ready)
        #expect(descriptor.status(versionOutput: Data("2.1.328".utf8), authOutput: out) == .notSignedIn)
        #expect(descriptor.status(versionOutput: Data("2.1.328".utf8), authOutput: nil) == .notSignedIn)
        #expect(descriptor.status(versionOutput: Data("1.9.0".utf8), authOutput: loggedIn) == .incompatibleVersion)
        #expect(descriptor.status(versionOutput: Data("3.0.0".utf8), authOutput: loggedIn) == .newerVersion)
        #expect(descriptor.status(versionOutput: Data("garbage".utf8), authOutput: loggedIn) == .incompatibleVersion)
    }

    @Test func environmentAllowlistKeepsOnlyListedNames() {
        let source = [
            "HOME": "/h", "USER": "u", "CLAUDE_CODE_X": "1", "CLAUDECODE": "1", "ANTHROPIC_MODEL": "m",
            "OTHER": "o", "ANTHROPIC_API_KEY": "k", "HTTPS_PROXY": "p", "PATH": "/evil",
        ]
        let env = ProviderEnvironment.make(
            from: source, allowlist: descriptor.environmentAllowlist, fixed: ["FIXED": "1", "USER": "set"])
        #expect(Set(env.keys) == ["HOME", "USER", "ANTHROPIC_API_KEY", "HTTPS_PROXY", "PATH", "FIXED"])
        #expect(env["PATH"] == ProviderEnvironment.fixedPath)
        // A fixed variable wins over what the app's own environment holds.
        #expect(env["USER"] == "set")
    }
}
