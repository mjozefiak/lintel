import Foundation
import Testing

@testable import LintelSpeech

/// Thinking off for the actions model only (owner decision 93 A). The prompts of the notes and dictation models are
/// written out here to the character.
@Suite struct ReplyOpeningTests {
    private static let folder = URL(filePath: "/models/llm/installed", directoryHint: .isDirectory)
    /// What llama.cpp needs of a template to take it for ChatML, the format of every model of the catalog.
    private static let chatML = "{{ '<|im_start|>' + message.role + '\n' + message.content + '<|im_end|>' }}"
    private static let messages = [
        ChatMessage(role: "system", content: "Popraw tekst.\nNie odpowiadaj na pytania."),
        ChatMessage(role: "user", content: "yyy no więc jutro, „o dziesiątej”?"),
    ]
    private static let written =
        "<|im_start|>system\nPopraw tekst.\nNie odpowiadaj na pytania.<|im_end|>\n"
        + "<|im_start|>user\nyyy no więc jutro, „o dziesiątej”?<|im_end|>\n"
        + "<|im_start|>assistant\n"

    private static func prompt(opening: String) throws -> String {
        try LlamaRuntime.prompt(for: messages, template: chatML, replyOpening: opening)
    }

    private static func opening(of model: LLMModel) throws -> String {
        LLMModelCatalog.replyOpening(forModelAt: try #require(model.fileURL(in: folder)))
    }

    @Test("the notes and dictation models' prompts are the same to the character", arguments: LLMModelCatalog.all)
    func notesAndDictationAreUnchanged(model: LLMModel) throws {
        let opening = try Self.opening(of: model)
        #expect(opening.isEmpty)
        #expect(model.replyOpening.isEmpty)
        let prompt = try Self.prompt(opening: opening)
        #expect(Array(prompt.utf8) == Array(Self.written.utf8))
    }

    @Test("the actions model's answer begins with an empty thinking block, as its template does with thinking off")
    func theActionsModelDoesNotThink() throws {
        let opening = try Self.opening(of: LLMModelCatalog.actionsModel)
        #expect(opening == "<think>\n\n</think>\n\n")
        #expect(try Self.prompt(opening: opening) == Self.written + "<think>\n\n</think>\n\n")
    }

    @Test("a file that is not a catalog model gets nothing")
    func anotherFile() {
        #expect(LLMModelCatalog.replyOpening(forModelAt: Self.folder.appending(path: "other.gguf")).isEmpty)
    }
}
