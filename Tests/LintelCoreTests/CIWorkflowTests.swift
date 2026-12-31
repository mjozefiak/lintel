import Foundation
import Testing

/// What must hold in `.github/workflows/ci.yml`, checked on the text of the file like `ReleaseWorkflowTests`: the
/// ruleset of `main` requires one job by name, that job passes only when every other job did (its script runs here),
/// every suite that has to pass under the Thread Sanitizer is in its one run, and only a docs-only pull request may
/// skip that run.
@Suite struct CIWorkflowTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The suites that run under `--sanitize=thread` (once seven steps, now one filter). Removing a name here is a
    /// decision to stop checking that code for data races, not a cleanup.
    static let sanitizedSuites: Set<String> = [
        "PluginHostTests", "RecoveryOrderingTests", "PluginServicesTests",
        "NotesPluginTests",
        "VoiceNotesPluginTests",
        "FilesPluginTests",
        "SpeechEngineLeaseTests", "LLMLeaseTests", "LLMShutDownTests", "ModelManagerRegistryTests",
        "ModelManagerQueueTests", "DictationSessionLeaseTests", "RecordingClaimTests",
        "WindowEngineTests", "WindowEngineConcurrencyTests", "EventFlowTests", "EngineStopTests", "StopBudgetTests",
        "EchoAndJournalOrderTests", "RecoveryTests", "StartStopRaceTests", "WaiterLeakTests", "LayoutStrategyTests",
        "ToyStrategyTests", "TilingEngineTests", "ZoneEngineTests", "ZoneDragControllerTests", "ZoneDragSignalTests",
        "LintelProvidersTests", "ProviderNotesMatrixTests", "ProviderNotesGeneratorTests",
        "ConnectorTransportTests", "LoopbackRedirectListenerTests", "OAuthPKCEClientTests", "OAuthPKCEReachTests",
        "ConnectorTokenSessionTests", "ConnectorTokenSessionGapTests", "ConnectorTokenSessionRaceTests",
        "ConnectorTokenSessionSpentTests",
        "OAuthTokenRefresherTests",
        "ActionsServiceTests", "ActionsJobTests", "ActionsAuthorizationTests", "ActionsTriggerTests",
        "ActionsQueueTests", "ActionsRandomEventsTests", "MeetingActionSourceTests", "ActionRunTests",
        "LintelTestSupportTests",
    ]

    private func workflow() throws -> String {
        try String(contentsOf: Self.root.appending(path: ".github/workflows/ci.yml"), encoding: .utf8)
    }

    /// The text of each job under `jobs:`, keyed by job id (a line `  name:` at two spaces of indent).
    private func jobs() throws -> [String: String] {
        var result: [String: [String]] = [:]
        var current: String?
        let block = try #require(try workflow().components(separatedBy: "\njobs:\n").last)
        for line in block.components(separatedBy: "\n") {
            if let match = line.firstMatch(of: /^  ([a-z][a-z0-9_-]*):\s*$/) {
                current = String(match.1)
                result[current!] = []
            } else if let current, !line.hasPrefix("  #") {
                result[current, default: []].append(line)
            }
        }
        return result.mapValues { $0.joined(separator: "\n") }
    }

    private func job(_ id: String) throws -> String {
        try #require(try jobs()[id], "no job \(id)")
    }

    /// The steps of a job: every `      - ` line starts one (the file keeps steps at six spaces of indent).
    private func steps(_ id: String) throws -> [String] {
        var result: [String] = []
        for line in try job(id).components(separatedBy: "\n") {
            if line.hasPrefix("      - ") {
                result.append(line)
            } else if !result.isEmpty, line.hasPrefix("        ") || line.isEmpty {
                result[result.count - 1] += "\n" + line
            }
        }
        return result.map { $0.trimmingCharacters(in: .newlines) }
    }

    private func stepNames(_ id: String) throws -> [String] {
        try steps(id).map { $0.components(separatedBy: "\n")[0].replacing("      - ", with: "") }
    }

    private func step(_ id: String, named name: String) throws -> String {
        try #require(
            try steps(id).first { $0 == "      - name: \(name)" || $0.hasPrefix("      - name: \(name)\n") },
            "no step named \(name) in \(id)")
    }

    private static let jobIDs: Set<String> = ["changes", "test", "gallery", "tsan", "gate"]
    private static let macJobs = ["test", "gallery", "tsan"]

    @Test func theRequiredCheckIsTheJobThatWaitsForEveryOtherJob() throws {
        let text = try workflow()
        #expect(Set(try jobs().keys) == Self.jobIDs)
        // One job of that name: a second one could carry the same check name and turn it green without the tests.
        #expect(text.components(separatedBy: "name: Build, test and lint\n").count == 2)
        let gate = try job("gate")
        #expect(gate.contains("    name: Build, test and lint\n"))
        // `always()`: a skipped required check counts as a success, so this job must never be skipped.
        #expect(gate.contains("\n    if: ${{ always() }}\n"))
        let needs = try #require(gate.firstMatch(of: /\n    needs: \[([a-z, ]+)\]\n/)).1
        #expect(
            Set(needs.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                == Self.jobIDs.subtracting(["gate"]))
        #expect(!text.contains("paths-ignore"))
        #expect(!text.contains("\n    paths:"))
        // No job can turn its own failure into a success (the gallery step alone does, and reports it later).
        #expect(!text.contains("\n    continue-on-error"))
    }

    /// Runs the script of the gate job as the runner does (`bash -e`), with the results of the other jobs.
    private func gatePasses(
        changes: String = "success", docsOnly: String = "false", test: String = "success",
        gallery: String = "success", tsan: String = "success"
    ) throws -> Bool {
        let block = try #require(try job("gate").components(separatedBy: "        run: |\n").last)
        let script = block.components(separatedBy: "\n").map { String($0.dropFirst(10)) }.joined(separator: "\n")
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = ["--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script]
        process.environment = [
            "CHANGES": changes, "DOCS_ONLY": docsOnly, "TEST": test, "GALLERY": gallery, "TSAN": tsan,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    @Test func theRequiredCheckPassesOnlyWhenEveryPartSucceeded() throws {
        #expect(try gatePasses())
        #expect(try gatePasses(docsOnly: "true"))
        // Every other result of every part fails it, an empty one (a job that does not exist) too.
        for result in ["failure", "cancelled", "skipped", ""] {
            #expect(try !gatePasses(changes: result), "changes: \(result)")
            #expect(try !gatePasses(test: result), "test: \(result)")
            #expect(try !gatePasses(gallery: result), "gallery: \(result)")
            #expect(try !gatePasses(tsan: result), "tsan: \(result)")
            #expect(try !gatePasses(docsOnly: "true", test: result), "docs-only, test: \(result)")
            #expect(try !gatePasses(docsOnly: "true", gallery: result), "docs-only, gallery: \(result)")
        }
        // The one accepted skip: the sanitizer of a docs-only pull request.
        #expect(try gatePasses(docsOnly: "true", tsan: "skipped"))
        #expect(try !gatePasses(docsOnly: "", tsan: "skipped"))
        #expect(try !gatePasses(docsOnly: "true", tsan: "failure"))
        #expect(try !gatePasses(docsOnly: "true", tsan: "cancelled"))
        #expect(try !gatePasses(changes: "failure", docsOnly: "true", tsan: "skipped"))
    }

    @Test func theRequiredCheckReadsTheResultOfEachJob() throws {
        let gate = try job("gate")
        for line in [
            "CHANGES: ${{ needs.changes.result }}", "DOCS_ONLY: ${{ needs.changes.outputs.docs_only }}",
            "TEST: ${{ needs.test.result }}", "GALLERY: ${{ needs.gallery.result }}",
            "TSAN: ${{ needs.tsan.result }}",
        ] {
            #expect(gate.contains("          \(line)\n"), "\(line)")
        }
    }

    @Test func everySanitizedSuiteRunsInTheOneSanitizerRun() throws {
        let text = try workflow()
        #expect(text.components(separatedBy: "--sanitize=thread").count == 2, "exactly one sanitizer run")
        let tsan = try step("tsan", named: "Test under Thread Sanitizer")
        let filter = try #require(tsan.firstMatch(of: /--filter "([^"]+)"/)).1
        let names = filter.split(separator: "|").map(String.init)
        #expect(Set(names) == Self.sanitizedSuites)
        #expect(names.count == Set(names).count, "no suite is named twice")
        #expect(names.allSatisfy { $0.firstMatch(of: /^[A-Za-z]+$/) != nil }, "plain names, no regex operators")
    }

    /// The watchdog's limit and the step's: the step leaves the watchdog time to sample the hung processes and kill
    /// them (about 1 min).
    private func expectRoomForTheWatchdog(_ step: String) throws {
        let limit = try #require(step.firstMatch(of: /--limit (\d+) --name/)).1
        let minutes = try #require(step.firstMatch(of: /timeout-minutes: (\d+)/)).1
        let seconds = try #require(Int(limit))
        let stepSeconds = try #require(Int(minutes)) * 60
        #expect(stepSeconds >= seconds + 120)
    }

    @Test func theSanitizerRunIsWatchedAndBuildsInItsOwnFolder() throws {
        let tsan = try step("tsan", named: "Test under Thread Sanitizer")
        #expect(tsan.contains("        run: scripts/test-with-watchdog.sh --limit "), "under the watchdog")
        #expect(tsan.contains(" --name tsan -- swift test --sanitize=thread --scratch-path .build-tsan --filter "))
        // The filter is the end of the command: nothing may follow it (`|| true`, a second filter).
        #expect(tsan.firstMatch(of: /--filter "[^"]+"$/) != nil)
        try expectRoomForTheWatchdog(tsan)
        let cache = try step("tsan", named: "Restore the Thread Sanitizer build cache")
        #expect(cache.contains("path: .build-tsan\n"))
    }

    @Test func onlyADocsOnlyPullRequestSkipsTheSanitizerRun() throws {
        let tsan = try job("tsan")
        #expect(tsan.contains("\n    needs: changes\n"))
        #expect(tsan.contains("\n    if: needs.changes.outputs.docs_only != 'true'\n"))
        // Every other part runs for every change: the tests read the docs.
        for id in ["changes", "test", "gallery"] {
            #expect(!(try job(id)).contains("\n    if:"), "\(id)")
            #expect(!(try job(id)).contains("\n    needs:"), "\(id)")
        }
        // The steps that do not run every time.
        var conditional: [String] = []
        for id in ["changes", "test", "gallery", "tsan", "gate"] {
            conditional += try steps(id).filter { $0.contains("\n        if: ") }.map {
                "\(id): " + $0.components(separatedBy: "\n")[0].replacing("      - name: ", with: "")
            }
        }
        #expect(
            conditional == [
                "test: Save the build cache", "test: Upload watchdog diagnostics",
                // The LFS cache is saved only when the exact key was not restored (the pictures changed).
                "gallery: Save the golden images (Git LFS)",
                // The design gallery: its step does not fail the job itself (so it never hides the steps after it);
                // these two report a difference at the end.
                "gallery: Upload gallery diffs", "gallery: Fail on gallery differences",
                "tsan: Save the Thread Sanitizer build cache", "tsan: Upload watchdog diagnostics",
            ])
        #expect(try job("changes").contains("      docs_only: ${{ steps.changes.outputs.docs_only }}\n"))
        let classify = try step("changes", named: "Classify changes")
        #expect(classify.contains("[ \"$GITHUB_EVENT_NAME\" = pull_request ]"))
        #expect(classify.contains("git diff --name-only --no-renames HEAD^1 HEAD"))
        #expect(classify.contains("scripts/ci-docs-only.sh"))
        #expect(try job("changes").contains("          fetch-depth: 2\n"))
    }

    /// swift-testing starts every test at once unless this variable says how many, and a test's time limit runs
    /// while it waits for the main thread. It sets how many run at a time, never which ones.
    @Test func theTestRunsStartOnlyAFewTestsAtATime() throws {
        let width = "        env:\n          SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH: 8\n"
        #expect(try step("test", named: "Test").contains(width))
        #expect(try step("tsan", named: "Test under Thread Sanitizer").contains(width))
        // Set for these two steps only and never a second time, where it could override the value.
        let set = try workflow().components(separatedBy: "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH")
        #expect(set.count == 3)
    }

    /// Every command is checked to its end: `--filter`, `|| true` or anything else after it would turn the step into
    /// less than it says.
    @Test func thePlainTestsStillRunEverything() throws {
        let test = try step("test", named: "Test")
        #expect(
            test.hasSuffix(
                "        run: scripts/test-with-watchdog.sh --limit 1100 --name test -- swift test --skip-build"))
        try expectRoomForTheWatchdog(test)
        // The test targets are compiled in their own step before the watchdog (the pattern of release.yml, issue
        // #263), so the limit above covers only running the tests and a slow compile fails with its own name.
        let buildTests = try step("test", named: "Build tests")
        #expect(buildTests.hasSuffix("        run: swift build --build-tests"))
        #expect(buildTests.firstMatch(of: /timeout-minutes: \d+/) != nil, "its own step timeout")
        let names = try stepNames("test")
        let build = try #require(names.firstIndex(of: "name: Build"))
        let buildTestsIndex = try #require(names.firstIndex(of: "name: Build tests"))
        let testIndex = try #require(names.firstIndex(of: "name: Test"))
        #expect(build < buildTestsIndex && buildTestsIndex < testIndex)
        #expect(try step("test", named: "Build").hasSuffix("        run: swift build"))
        #expect(try step("gallery", named: "Script tests").hasSuffix("        run: zsh scripts/tests/run.zsh"))
        #expect(
            try step("gallery", named: "Format lint").hasSuffix(
                "        run: swift format lint --strict -r Sources Tests"))
        // The signing tests among the script tests need what the app build of the gallery step resolves.
        let gallery = try stepNames("gallery")
        #expect(
            try #require(gallery.firstIndex(of: "name: Gallery snapshots"))
                < (try #require(gallery.firstIndex(of: "name: Script tests"))))
    }

    /// The gallery step alone may fail without failing its job; its result is turned into the job's at the end.
    @Test func theGalleryComparesBothLanguagesAndItsFailureFailsTheJob() throws {
        let gallery = try step("gallery", named: "Gallery snapshots")
        #expect(gallery.contains("\n          for language in en pl; do\n"))
        // Side by side; each pass is waited for by its own number, so neither can fail unseen.
        #expect(gallery.contains("-AppleLocale \"$language\" &\n            passes+=(\"$!\")\n          done\n"))
        #expect(
            gallery.contains(
                "\n          for pass in \"${passes[@]}\"; do\n"
                    + "            wait \"$pass\" || status=1\n          done\n"))
        #expect(gallery.hasSuffix("\n          exit \"$status\""))
        let report = try step("gallery", named: "Fail on gallery differences")
        #expect(
            report.contains(
                "\n        if: ${{ !cancelled() && steps.gallery.outcome != 'success' "
                    + "&& steps.gallery.outcome != 'skipped' }}\n"))
        #expect(report.hasSuffix("\n          exit 1"))
        // Any spelling of it, an expression too.
        let softened = try workflow().components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("#") && $0.contains("continue-on-error") }
        #expect(softened == ["continue-on-error: true"])
        #expect(gallery.contains("\n        continue-on-error: true\n"))
    }

    /// The gallery step holds the app build and both language passes (about 10 minutes). Without a cache the build
    /// alone may take as long as "Build" is allowed to.
    @Test func theGalleryLimitsHoldAColdBuild() throws {
        func minutes(_ text: String) throws -> Int {
            let digits = try #require(text.firstMatch(of: /timeout-minutes: (\d+)/)).1
            return try #require(Int(digits))
        }
        let gallery = try minutes(try step("gallery", named: "Gallery snapshots"))
        #expect(gallery >= (try minutes(try step("test", named: "Build"))) + 15)
        let others =
            try minutes(try step("gallery", named: "Script tests"))
            + (try minutes(try step("gallery", named: "Format lint")))
        #expect(try minutes(try job("gallery")) >= gallery + others + 10)
    }

    @Test func theMacJobsShareOneSetup() throws {
        let shared = ["Toolchain"]
        /// A step without its comments (they are written once, in one of the jobs that have the step).
        func code(_ step: String) -> String {
            step.components(separatedBy: "\n")
                .filter { !$0.isEmpty && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
                .joined(separator: "\n")
        }
        func setup(_ id: String) throws -> [String] {
            let uses = try steps(id).filter {
                $0.hasPrefix("      - uses: actions/checkout@")
                    || $0.hasPrefix("      - uses: maxim-lobanov/setup-xcode@")
            }
            #expect(uses.count == 2, "\(id): checkout and Xcode")
            return try (uses + shared.map { try step(id, named: $0) }).map(code)
        }
        let first = try setup("test")
        for id in Self.macJobs {
            #expect(try job(id).contains("\n    runs-on: xcode-27\n"), "\(id)")
            #expect(try setup(id) == first, "\(id): the setup differs")
        }
    }

    /// What a restored build may take as unchanged is decided by one script (tested by
    /// `scripts/tests/test_ci_build_state.zsh`), which reuses our own targets only on a pull request.
    @Test func everyMacJobPreparesTheRestoredBuild() throws {
        for (id, restore, scratch) in [
            ("test", "Restore the build cache", ".build"), ("gallery", "Restore the build cache", ".build"),
            ("tsan", "Restore the Thread Sanitizer build cache", ".build-tsan"),
        ] {
            let names = try stepNames(id)
            let restored = try #require(names.firstIndex(of: "name: \(restore)"))
            // Right after the restore, so nothing is built from the checkout's own times.
            #expect(names[restored + 1] == "name: Prepare the restored build", "\(id)")
            let prepare = try step(id, named: "Prepare the restored build")
            #expect(
                prepare.hasSuffix(
                    "        run: /usr/bin/python3 -I -B scripts/ci-build-state.py \(scratch) \"$GITHUB_EVENT_NAME\""),
                "\(id)")
        }
        let script = try String(contentsOf: Self.root.appending(path: "scripts/ci-build-state.py"), encoding: .utf8)
        #expect(script.components(separatedBy: "if event == \"pull_request\":").count == 2)
    }

    /// A push to main compiles our own code from nothing: the script names every package of the repository.
    @Test func theCleanBuildOfMainCoversEveryPackageOfTheRepository() throws {
        let manifest = try String(contentsOf: Self.root.appending(path: "Package.swift"), encoding: .utf8)
        let script = try String(contentsOf: Self.root.appending(path: "scripts/ci-build-state.py"), encoding: .utf8)
        let root = try #require(manifest.firstMatch(of: /let package = Package\(\s*name: "([^"]+)"/)).1
        let local = manifest.matches(of: /\.package\((?:name: "[^"]+", )?path: "Packages\/([^"]+)"/).map {
            String($0.1)
        }
        #expect(!local.isEmpty)
        let own = try #require(script.firstMatch(of: /\nOWN = \[([^\]]+)\]/)).1
        for name in [String(root)] + local {
            #expect(own.contains("\"Intermediates.noindex/\(name).build\""), "\(name)")
        }
        #expect(own.contains("\"Products\""))
    }

    /// The state a cache is saved with says when its build ended; without it a pull request reuses nothing.
    @Test func theJobsThatSaveACacheRecordTheBuildFirst() throws {
        for (id, build, record, save, scratch) in [
            ("test", "Build tests", "Record the build in the cache", "Save the build cache", ".build"),
            (
                "tsan", "Test under Thread Sanitizer", "Record the build in the Thread Sanitizer cache",
                "Save the Thread Sanitizer build cache", ".build-tsan"
            ),
        ] {
            let names = try stepNames(id)
            let recorded = try #require(names.firstIndex(of: "name: \(record)"))
            #expect(names[recorded - 1] == "name: \(build)", "\(id)")
            #expect(names[recorded + 1] == "name: \(save)", "\(id)")
            let step = try step(id, named: record)
            #expect(!step.contains("\n        if:"), "\(id)")
            let command = "        run: /usr/bin/python3 -I -B scripts/ci-build-state.py \(scratch) built"
            #expect(step.split(separator: "\n").contains(Substring(command)), "\(id)")
        }
    }

    @Test func onlyAPushToMainSavesABuildCache() throws {
        let text = try workflow()
        // The combined action saves at the end of every run, a pull request's too.
        #expect(!text.contains("uses: actions/cache@"))
        for (id, restore, save, restoreID, path, prefix) in [
            ("test", "Restore the build cache", "Save the build cache", "build-cache", ".build", "build"),
            (
                "tsan", "Restore the Thread Sanitizer build cache", "Save the Thread Sanitizer build cache",
                "tsan-cache", ".build-tsan", "build-tsan"
            ),
        ] {
            let restored = try step(id, named: restore)
            #expect(restored.contains("uses: actions/cache/restore@"))
            #expect(restored.contains("id: \(restoreID)\n"))
            #expect(restored.contains("path: \(path)\n"))
            // One cache per commit of main; a restore takes the newest one of the same toolchain and pins first. The
            // block ends there: no key of another toolchain may follow.
            let base = "\(prefix)-${{ runner.os }}-${{ runner.arch }}-${{ steps.toolchain.outputs.id }}-"
            let pins = base + "${{ hashFiles('Package.resolved') }}"
            #expect(restored.contains("          key: \(pins)-${{ github.sha }}\n"))
            #expect(restored.hasSuffix("          restore-keys: |\n            \(pins)-\n            \(base)"))
            let saved = try step(id, named: save)
            #expect(saved.contains("uses: actions/cache/save@"))
            #expect(
                saved.contains(
                    "if: github.event_name == 'push' && github.ref == 'refs/heads/main' "
                        + "&& steps.\(restoreID).outputs.cache-hit != 'true'\n"))
            #expect(saved.contains("path: \(path)\n"))
            #expect(saved.contains("key: ${{ steps.\(restoreID).outputs.cache-primary-key }}"))
        }
        // The gallery job reads the build cache that "Build and test" saves, and saves none.
        let read = try step("gallery", named: "Restore the build cache")
        #expect(read.contains("uses: actions/cache/restore@"))
        let written = try step("test", named: "Restore the build cache")
        #expect(read.contains(try #require(written.components(separatedBy: "        with:\n").last)))
        #expect(
            text.components(separatedBy: "uses: actions/cache/save@").count == 4,
            "the two build caches and the golden images")
    }
}
