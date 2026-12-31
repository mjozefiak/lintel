import LintelKit

/// What a press of a sending button does before anything is sent. `ActionsModel.click` follows it and the card tints
/// the button by it, so the two cannot drift apart.
enum ActionPress: Equatable {
    /// Text in a box is on screen and not on the card: the press adds it.
    case addsWaitingText
    /// The card asks something this press does not answer: the card says what.
    case showsQuestion
    case starts

    /// - Parameters:
    ///   - confirms: the button names the one proposal it confirms.
    ///   - answersFile: the press asks for the draft of a card that asks for a file; the user adds it there.
    init(_ item: ActionItem, textWaits: Bool, confirms: Bool, answersFile: Bool) {
        if textWaits {
            self = .addsWaitingText
        } else if item.state == .needsYou, !confirms,
            !(answersFile && item.questions.allSatisfy { $0.kind == .missingFile })
        {
            self = .showsQuestion
        } else {
            self = .starts
        }
    }
}

extension ActionCardPresentation {
    /// The main button that sends, while its press would start nothing: it is drawn tinted. Never disabled: the press
    /// is what shows the question.
    func isTinted(_ button: ActionButton) -> Bool {
        guard button.isPrimary, button.id == .approve || button.id == .openAsDraft else { return false }
        let press = ActionPress(
            item, textWaits: !context.pendingEntries.isEmpty || !context.addressEntries.isEmpty,
            confirms: button.confirms != nil,
            answersFile: button.id == .openAsDraft && item.questions.contains { $0.kind == .missingFile })
        return press != .starts
    }

    /// What a tinted button waits for, in the words the card already shows: VoiceOver says it with the button. Nil
    /// where only typed text waits, which no sentence of the card is about.
    var waitsFor: String? {
        guard item.state == .needsYou else { return nil }
        if let ownerQuestion { return ownerQuestion }
        let asking = item.fields.first {
            context.fieldQuestions[$0.id] != nil || context.invalidFields.contains($0.id)
        }
        if let asking {
            return context.fieldQuestions[asking.id] ?? ActionStrings.fieldFillIn(Self.label(asking))
        }
        let questions = ["which", "withdrawn", "condition", "matters", "file", "model", "check"]
        return notices.first { questions.contains($0.id) }?.title ?? ActionStrings.askedFirst
    }
}
