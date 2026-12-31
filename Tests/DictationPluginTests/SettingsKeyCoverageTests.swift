import Foundation
import Testing

/// Spec `2026-11-04-lintel-main-window`, step 2.4 (risk R-A4): every key of the Dictation plugin's settings type is
/// either used by its settings pane (the token is a setter or control the pane sources must contain) or listed
/// in `exempt` with the reason it has no control. A new key fails `everyKeyIsReachableOrExempt` until it is
/// added to one of the two tables.
@Suite struct SettingsKeyCoverageTests {
    /// Key constant name to a token that must appear in the pane sources.
    static let paneTokens: [String: String] = [
        "speechModel": "setSpeechModelID",
        "speechModelFolder": "setSpeechModelFolder",
        "inputDevice": "setInputDevice",
        "inputDeviceName": "setInputDevice",
        "restoreClipboard": "setRestoresClipboard",
        "countsWords": "setCountsNow",
        "mode": "setMode",
        "cleanupLevel": "setCleanupLevel",
        "llmEndpoint": "setLLMEndpoint",
        "llmModel": "setLLMModel",
        "llmSource": "setLLMSource",
        "builtInLLMModel": "setBuiltInLLMModel",
        "provider": "setProvider",
        "providerModel": "setProvider",
        "historyEnabled": "setHistoryEnabled",
        "historyOffExplained": "setHistoryOffExplained",
        "retentionDays": "setRetentionDays",
        "maximumEntries": "setMaximumEntries",
        "vocabularyEnabled": "setVocabularyEnabled",
    ]

    /// Keys with no pane control, each with the reason.
    static let exempt: [String: String] = [
        "keepWarmMinutes":
            "tuning key set with defaults only; no pane control by design (BACKWARD_COMPATIBILITY section 3)",
        "expiryHold":
            "state of the one-time seven days before a switched-off history first deletes; written by the history, not chosen",
    ]

    /// The pane view and model sources, relative to the repository root.
    static let paneFiles = [
        "Sources/DictationPlugin/DictationSettingsPane.swift",
        "Sources/DictationPlugin/DictationViews.swift",
        "Sources/DictationPlugin/DictationSettingsModel.swift",
        "Sources/DictationPlugin/FormattingSettingsModel.swift",
        "Sources/DictationPlugin/HistorySettingsModel.swift",
        "Sources/DictationPlugin/DictationNumbersRows.swift",
        "Sources/DictationPlugin/Vocabulary/VocabularyPanelModel.swift",
    ]

    /// Step 5.1: the view token of every non-exempt key in the main window's sources, so a key stays
    /// reachable there. The setters above live in the shared models; these are the controls that call them.
    static let windowTokens: [(window: String, files: [String], tokens: [String: String])] = [
        (
            "main window",
            [
                "Sources/DictationPlugin/DictationSettingsPane.swift",
                "Sources/DictationPlugin/TidySourceRows.swift",
                "Sources/DictationPlugin/DictationNumbersRows.swift",
                "Sources/DictationPlugin/Vocabulary/VocabularySection.swift",
                // The speech model's folder is chosen in the Models pane through the usage's `chooseFolder`.
                "Sources/DictationPlugin/DictationPlugin.swift",
            ],
            [
                "speechModel": "model.selectSpeechModel(",
                "speechModelFolder": "chooseFolder: { settings.setSpeechModelFolder($0) }",
                "inputDevice": "$model.inputDevice",
                "inputDeviceName": "$model.inputDevice",
                "restoreClipboard": "$model.restoresClipboard",
                "countsWords": "$model.countsWords",
                "mode": "$formatting.choice",
                "cleanupLevel": "$formatting.choice",
                "llmEndpoint": "formatting.chooseEndpoint(",
                "llmModel": "formatting.chooseModel(",
                "llmSource": "formatting.source = .server",
                "builtInLLMModel": "formatting.chooseBuiltInModel(",
                "provider": "formatting.source = .provider",
                "providerModel": "formatting.chooseProviderModel(",
                "historyEnabled": "$history.isEnabled",
                "historyOffExplained": "history.keepOldEntries()",
                "retentionDays": "$history.retentionDays",
                "maximumEntries": "$history.maximumEntries",
                "vocabularyEnabled": "$model.isEnabled",
            ]
        )
    ]

    private static let root: URL = {
        var url = URL(filePath: #filePath).deletingLastPathComponent()
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appending(path: "Package.swift").path) {
            url = url.deletingLastPathComponent()
        }
        return url
    }()

    private static func read(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    /// The constant names declared inside the key enum of the settings source.
    private static func declaredKeys() throws -> [String] {
        let source = try read("Sources/DictationPlugin/DictationSettings.swift")
        guard let header = source.range(of: "enum Key {") else { return [] }
        let rest = source[header.upperBound...]
        let body = rest[..<(rest.range(of: "\n    }")?.lowerBound ?? rest.endIndex)]
        return body.matches(of: #/static let (\w+) = "/#).map { String($0.1) }
    }

    @Test func everyKeyIsReachableOrExempt() throws {
        let declared = try Self.declaredKeys()
        #expect(!declared.isEmpty, "the key enum was not found in the settings source")
        for key in declared {
            let inPane = Self.paneTokens[key] != nil
            let isExempt = Self.exempt[key] != nil
            #expect(inPane != isExempt, "\(key) must be in exactly one of paneTokens and exempt")
        }
        let known = Set(Self.paneTokens.keys).union(Self.exempt.keys)
        #expect(known == Set(declared), "a table row names a key that no longer exists: \(known.subtracting(declared))")
    }

    @Test func paneSourcesReferenceEveryNonExemptKey() throws {
        let panes = try Self.paneFiles.map { try Self.read($0) }.joined(separator: "\n")
        for (key, token) in Self.paneTokens {
            #expect(panes.contains(token), "\(key): the pane sources do not contain \(token)")
        }
        for (key, reason) in Self.exempt {
            #expect(!reason.isEmpty, "\(key) needs a reason")
        }
    }

    @Test func theWindowReachesEveryNonExemptKey() throws {
        for window in Self.windowTokens {
            #expect(Set(window.tokens.keys) == Set(Self.paneTokens.keys), "\(window.window): the key list differs")
            let source = try window.files.map { try Self.read($0) }.joined(separator: "\n")
            for (key, token) in window.tokens {
                #expect(source.contains(token), "\(key): the \(window.window) sources do not contain \(token)")
            }
        }
    }
}
