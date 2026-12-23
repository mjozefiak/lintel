import Foundation
import Testing

/// The design gallery's golden PNGs are Git LFS objects (spec `2026-11-23-swiftui-design-gallery` Q5, owner decision
/// 2026-11-27). The two workflows that compare or record them must materialise the pictures, and their checkout must
/// not download them itself: `lfs: true` would transfer about 31 MiB on every run, and the account has 10 GiB of Git LFS
/// bandwidth a month. This suite reads the workflow files, like `CIWorkflowTests` and `ReleaseWorkflowTests`.
@Suite struct GalleryLFSWorkflowTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let workflows = ["ci.yml", "gallery-goldens.yml"]

    private func read(_ workflow: String) throws -> String {
        try String(contentsOf: Self.root.appending(path: ".github/workflows/\(workflow)"), encoding: .utf8)
    }

    /// The steps of each job of a workflow: every `  name:` line under `jobs:` starts a job, every `      - ` line a
    /// step (the files keep steps at six spaces of indent).
    private func jobs(_ workflow: String) throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        var current: String?
        let block = try #require(try read(workflow).components(separatedBy: "\njobs:\n").last)
        for line in block.components(separatedBy: "\n") {
            if let match = line.firstMatch(of: /^  ([a-z][a-z0-9_-]*):\s*$/) {
                current = String(match.1)
                result[current!] = []
            } else if let current {
                if line.hasPrefix("      - ") {
                    result[current, default: []].append(line)
                } else if result[current]?.isEmpty == false, line.hasPrefix("        ") || line.isEmpty {
                    result[current]![result[current]!.count - 1] += "\n" + line
                }
            }
        }
        return result
    }

    /// The jobs that check out the pictures: every job with the step that fetches them.
    private func fetchingJobs(_ workflow: String) throws -> [String: [String]] {
        try jobs(workflow).filter { job in
            job.value.contains { $0.hasPrefix("      - name: Fetch the golden images (Git LFS)\n") }
        }
    }

    private func step(_ steps: [String], named name: String, _ label: String) throws -> String {
        try #require(steps.first { $0.hasPrefix("      - name: \(name)\n") }, "\(label) has no step named \(name)")
    }

    /// The position of a step in its job, for the order of the LFS steps.
    private func index(of name: String, in steps: [String], _ label: String) throws -> Int {
        try #require(
            steps.firstIndex { $0.hasPrefix("      - name: \(name)\n") }, "\(label) has no step named \(name)")
    }

    /// The file without its comments: the comments say why `lfs: true` is not used, and only the settings count.
    private func settings(_ workflow: String) throws -> String {
        try read(workflow).components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .joined(separator: "\n")
    }

    private static let key = "lfs-${{ runner.os }}-${{ steps.lfs.outputs.key }}"

    @Test("both workflows fetch the pictures through one cache keyed by the objects the commit needs")
    func bothWorkflowsUseTheLFSCache() throws {
        // Only the job that compares pictures downloads them: the tests read their names, sizes and stored pointers,
        // so the other jobs cost no Git LFS bandwidth.
        #expect(Set(try fetchingJobs("ci.yml").keys) == ["gallery"])
        #expect(try settings("ci.yml").components(separatedBy: "git lfs pull").count == 2)
        #expect(Set(try fetchingJobs("gallery-goldens.yml").keys) == ["record"])
        for workflow in Self.workflows {
            let text = try settings(workflow)
            #expect(!text.contains("lfs: true"), "\(workflow): the checkout downloads every golden on every run")
            var savingJobs = 0
            for (job, steps) in try fetchingJobs(workflow) {
                let label = "\(workflow), job \(job)"
                let key = try step(steps, named: "Golden images (Git LFS) key", label)
                #expect(
                    key.contains("git lfs ls-files -l | cut -d' ' -f1 | sort | shasum -a 256"), "\(label): the key step"
                )
                let restore = try step(steps, named: "Restore the golden images (Git LFS)", label)
                #expect(restore.contains("id: lfs-cache"), "\(label): the restore step's id")
                #expect(restore.contains("uses: actions/cache/restore@"), "\(label): the restore")
                #expect(restore.contains("path: .git/lfs/objects"), "\(label): the cache path")
                #expect(restore.contains("key: \(Self.key)"), "\(label): the cache key")
                let fetch = try step(steps, named: "Fetch the golden images (Git LFS)", label)
                #expect(fetch.contains("        run: git lfs pull\n"), "\(label): the fetch")
                var names = [
                    "Golden images (Git LFS) key", "Restore the golden images (Git LFS)",
                    "Fetch the golden images (Git LFS)",
                ]
                if steps.contains(where: { $0.hasPrefix("      - name: Save the golden images (Git LFS)\n") }) {
                    savingJobs += 1
                    let save = try step(steps, named: "Save the golden images (Git LFS)", label)
                    #expect(save.contains("uses: actions/cache/save@"), "\(label): the save")
                    #expect(
                        save.contains("if: steps.lfs-cache.outputs.cache-hit != 'true'"), "\(label): the save condition"
                    )
                    #expect(save.contains("key: \(Self.key)"), "\(label): the save key")
                    // The save has to hold the objects `git lfs pull` just downloaded, so it comes after it.
                    names.append("Save the golden images (Git LFS)")
                }
                let order = try names.map { try index(of: $0, in: steps, label) }
                #expect(order == order.sorted(), "\(label): the LFS steps are out of order")
            }
            // One save: a second job of the same run would ask for the same key.
            #expect(savingJobs == 1, "\(workflow): the save")
        }
    }
}
