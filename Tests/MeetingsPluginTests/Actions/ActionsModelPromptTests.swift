import Foundation
import Testing

@testable import LintelSpeech
@testable import MeetingsPlugin

/// The actions request as llama.cpp writes it for the actions model, with no model: the fixture is the
/// `tokenizer.chat_template` of the catalog's file (`unsloth/Qwen3.6-35B-A3B-GGUF`, revision `a483e9e6`). Its license
/// (Apache 2.0), author and changes are in the `.LICENSE` file beside it.
@Suite struct ActionsModelPromptTests {
    /// Four lines of that template (Copyright 2026 Alibaba Cloud, Apache 2.0, changed by Unsloth): what it writes after
    /// the assistant's header.
    private static let thinkingSwitch = """
        {%- if enable_thinking is defined and enable_thinking is false %}
                {{- '<think>\\n\\n</think>\\n\\n' }}
            {%- else %}
                {{- '<think>\\n' }}
        """

    private static func template() throws -> String {
        let folder = try #require(Bundle.module.url(forResource: "Fixtures/actions", withExtension: nil))
        return try String(
            contentsOf: folder.appending(path: "qwen3.6-35b-a3b-chat-template.jinja"), encoding: .utf8)
    }

    @Test("the model's own template writes this block when thinking is off")
    func theTemplateSaysSo() throws {
        // The first quoted text of the lines is what the branch with thinking off writes.
        let written = try #require(Self.thinkingSwitch.split(separator: "'").dropFirst().first)
        #expect(written.replacingOccurrences(of: "\\n", with: "\n") == LLMModelCatalog.actionsModel.replyOpening)
        #expect(LLMModelCatalog.actionsModel.replyOpening == "<think>\n\n</think>\n\n")
    }

    @Test("llama.cpp writes the template as ChatML without thinking, and the block follows the assistant's header")
    func theRenderedPrompt() throws {
        let template = try Self.template()
        // The lines quoted above are the template's own.
        #expect(template.contains(Self.thinkingSwitch))
        let messages = ActionsPrompt.messages(ActionsFixtures.meeting())
        let prompt = try LlamaRuntime.prompt(
            for: messages, template: template, replyOpening: LLMModelCatalog.actionsModel.replyOpening)
        let chat = messages.map { "<|im_start|>\($0.role)\n\($0.content)<|im_end|>\n" }.joined()
        #expect(prompt == chat + "<|im_start|>assistant\n<think>\n\n</think>\n\n")
    }
}
