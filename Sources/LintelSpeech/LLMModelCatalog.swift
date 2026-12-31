import Foundation

/// A formatting model the user can download in Settings (ADR 0005). A GGUF file is a one-file `ModelPackage`,
/// so `ModelManager` downloads, verifies, resumes and deletes it exactly like a speech model.
public struct LLMModel: Hashable, Sendable, Identifiable {
    public let package: ModelPackage
    /// Memory the loaded model takes, measured with llama.cpp on an M4 Max (ADR 0005), for the Settings hint.
    public let residentBytes: Int
    /// The least installed memory the model is offered on.
    public let minimumMemoryBytes: Int
    /// Text every answer of the model begins with, put at the end of the prompt. llama.cpp's
    /// `llama_chat_apply_template` knows only the common chat formats and none of a template's switches, so what the
    /// model's own template writes for a switch is written here. Empty for a model that needs nothing.
    public let replyOpening: String

    public init(package: ModelPackage, residentBytes: Int, minimumMemoryBytes: Int, replyOpening: String = "") {
        self.package = package
        self.residentBytes = residentBytes
        self.minimumMemoryBytes = minimumMemoryBytes
        self.replyOpening = replyOpening
    }

    public var id: String { package.id }

    /// The GGUF file inside the installed folder.
    public func fileURL(in folder: URL) -> URL? {
        guard let entry = package.files.first else { return nil }
        return folder.appending(path: package.relativePath(of: entry.file, in: entry.source))
    }
}

/// The formatting models Lintel can download. Compiled in: only these files, from these revisions, with these
/// hashes, are ever fetched (an arbitrary GGUF is parsed in the Lintel process, so v1 offers none).
public enum LLMModelCatalog {
    private static let gibibyte = 1 << 30

    /// Qwen3-4B-Instruct-2507, Q4_K_M: the default, fast and small.
    public static let qwen3Small = LLMModel(
        package: ModelPackage(
            id: "llm-qwen3-4b-instruct-2507-q4km",
            title: "Qwen3 4B Instruct 2507",
            license: "Apache-2.0",
            attribution: "Qwen3-4B-Instruct-2507 by Alibaba Cloud (Qwen), GGUF quantization by Unsloth. Apache 2.0.",
            sources: [
                ModelSource(
                    repository: "unsloth/Qwen3-4B-Instruct-2507-GGUF",
                    revision: "a06e946bb6b655725eafa393f4a9745d460374c9",
                    into: "",
                    files: [
                        ModelFile(
                            path: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf", size: 2_497_281_120,
                            sha256: "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597")
                    ])
            ]),
        residentBytes: 3_274_784_768,
        minimumMemoryBytes: 8 * gibibyte)

    /// Qwen3-30B-A3B-Instruct-2507, Q4_K_M: the best quality measured, for Macs with plenty of memory.
    public static let qwen3Large = LLMModel(
        package: ModelPackage(
            id: "llm-qwen3-30b-a3b-instruct-2507-q4km",
            title: "Qwen3 30B-A3B Instruct 2507",
            license: "Apache-2.0",
            attribution:
                "Qwen3-30B-A3B-Instruct-2507 by Alibaba Cloud (Qwen), GGUF quantization by Unsloth. Apache 2.0.",
            sources: [
                ModelSource(
                    repository: "unsloth/Qwen3-30B-A3B-Instruct-2507-GGUF",
                    revision: "eea7b2be5805a5f151f8847ede8e5f9a9284bf77",
                    into: "",
                    files: [
                        ModelFile(
                            path: "Qwen3-30B-A3B-Instruct-2507-Q4_K_M.gguf", size: 18_556_686_752,
                            sha256: "6c997b8af17debdfb01d890214400ccbab00db6acc0ba8da5de1cc906c4774d0")
                    ])
            ]),
        residentBytes: 18_893_225_984,
        minimumMemoryBytes: 32 * gibibyte)

    /// Qwen3.6-35B-A3B, UD-Q4_K_M: the actions model (owner decision 2026-12-15; spec
    /// `2026-12-09-post-meeting-actions`, step 0.2). Downloaded on request only, like every model here; a Mac
    /// below the 48 GB memory floor is too weak for it (D8). Measured peak memory at 32k context: 23.4 GB.
    /// It is not in `all`: it was measured for actions only, so notes and dictation never offer it or pick it.
    public static let actionsModel = LLMModel(
        package: ModelPackage(
            id: "llm-qwen3.6-35b-a3b-ud-q4km",
            title: "Qwen3.6 35B A3B",
            license: "Apache-2.0",
            attribution: "Qwen3.6-35B-A3B by Alibaba Cloud (Qwen), GGUF quantization by Unsloth. Apache 2.0.",
            sources: [
                ModelSource(
                    repository: "unsloth/Qwen3.6-35B-A3B-GGUF",
                    revision: "a483e9e6cbd595906af30beda3187c2663a1118c",
                    into: "",
                    files: [
                        ModelFile(
                            path: "Qwen3.6-35B-A3B-UD-Q4_K_M.gguf", size: 22_134_528_992,
                            sha256: "ac0e2c1189e055faa36eff361580e79c5bd6f8e76bffb4ce547f167d53e31a61")
                    ])
            ]),
        residentBytes: 23_400_000_000,
        minimumMemoryBytes: 48 * gibibyte,
        // Thinking off. The model's own chat template (`tokenizer.chat_template` of this file) writes exactly this
        // after the assistant turn's header when `enable_thinking` is false, and `<think>\n` otherwise; a model left
        // to think spends the whole answer limit on it and returns no actions.
        replyOpening: "<think>\n\n</think>\n\n")

    /// The models for notes and dictation, in the order they are offered. The actions model is not one of them.
    public static let all: [LLMModel] = [qwen3Small, qwen3Large]

    public static let defaultModel = qwen3Small

    public static func model(id: String) -> LLMModel? {
        all.first { $0.id == id }
    }

    /// `replyOpening` of the catalog model whose GGUF file this is, by the file's name; empty for any other file. It
    /// belongs to the model, so `LlamaRuntime` reads it from the file it loads and no caller can leave it out.
    public static func replyOpening(forModelAt url: URL) -> String {
        (all + [actionsModel]).first { $0.package.files.first?.file.path == url.lastPathComponent }?.replyOpening ?? ""
    }

    /// The models offered on a Mac with this much memory, smallest first.
    public static func available(physicalMemory: UInt64) -> [LLMModel] {
        all.filter { physicalMemory >= UInt64($0.minimumMemoryBytes) }
    }
}
