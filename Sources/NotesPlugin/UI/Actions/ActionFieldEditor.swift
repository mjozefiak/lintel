import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// The fields of a card: one renderer draws every card from its typed fields.
struct ActionFieldsForm: View {
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    /// A field began or stopped holding text that is not its value.
    var reportUnreadable: @MainActor (ActionFieldID, String?) -> Void = { _, _ in }
    @Environment(\.lintelTextSize) private var textSize

    private var item: ActionItem { presentation.item }
    private var context: ActionCardContext { presentation.context }

    /// A card drawn from a tool's schema marks what is required and folds a long form.
    private var isStandardForm: Bool {
        switch item.layout {
        case .native: false
        case .dynamic, .zapierSuggestion: true
        }
    }

    private var blockedField: String? {
        switch item.state {
        case .failed(.unsupportedField(let name)): name
        default: nil
        }
    }

    /// Unsupported fields show only when they are required: the others are listed under the form.
    private var editable: [ActionField] {
        item.fields.filter { field in
            field.type != .unsupported || field.isRequired || blockedField == ActionCardPresentation.label(field)
        }
    }

    /// Past ten fields only what matters shows, until the user asks for the rest.
    private var folds: Bool { isStandardForm && editable.count > 10 }

    private func stays(_ field: ActionField) -> Bool {
        // It has no value, yet it holds the card back: folded away, nothing would say why.
        if context.unreadableFields.contains(field.id) || context.pendingEntries[field.id] != nil { return true }
        if context.addressEntries[field.id] != nil { return true }
        if context.fieldQuestions[field.id] != nil { return true }
        // The answer "No guests" stands in its field with the only way to take it back.
        if presentation.item.hasNoGuestsAnswer, field.id.rawValue == "guests" { return true }
        if field.isRequired || field.type == .unsupported || !field.isEditable { return true }
        if case .toggle(let isOn) = field.value { return isOn }
        return presentation.display(field.value) != nil
    }

    private var shown: [ActionField] {
        folds && !context.showsAllFields ? editable.filter(stays) : editable
    }

    private var skipped: [String] {
        item.fields.filter { $0.type == .unsupported && !$0.isRequired }
            .map(ActionCardPresentation.label)
            .filter { $0 != blockedField }
    }

    private var labelWidth: CGFloat { (isStandardForm ? 128 : 92) * textSize.scale }

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * textSize.scale) {
            let missing = item.fields.filter { context.invalidFields.contains($0.id) }
            if isStandardForm, !missing.isEmpty {
                ActionWarning(
                    ActionStrings.fieldFillIn(missing.map(ActionCardPresentation.label).joined(separator: ", ")))
            }
            ForEach(shown) { field in
                ActionFieldRow(
                    field: field, presentation: presentation, handlers: handlers, labelWidth: labelWidth,
                    marksRequired: isStandardForm, isBlocked: blockedField == ActionCardPresentation.label(field),
                    reportUnreadable: reportUnreadable)
            }
            if folds {
                let hidden = editable.count - shown.count
                if hidden > 0 || context.showsAllFields {
                    Button {
                        handlers.toggleFields()
                    } label: {
                        Label(
                            hidden > 0 ? ActionStrings.fieldShowMore(hidden) : ActionStrings.fieldShowFewer,
                            systemImage: hidden > 0 ? "chevron.down" : "chevron.up")
                    }
                    .buttonStyle(ActionLinkStyle())
                }
            }
            if !skipped.isEmpty {
                let names = skipped.joined(separator: ", ")
                ActionFootnote(
                    symbol: "info.circle",
                    text: skipped.count == 1
                        ? ActionStrings.fieldUnsupportedOne(names)
                        : ActionStrings.fieldUnsupportedMany(count: skipped.count, names: names))
            }
            if isStandardForm, item.fields.contains(where: \.isRequired) {
                Text(ActionStrings.fieldLegend)
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
        }
    }
}

/// The answer that an event has no guests, and the way back from it: the keyboard goes from one to the other.
private enum ActionNoGuestsControl: Hashable {
    case answer, undo
}

/// One field: its name on the left, its editor and the lines under it on the right.
struct ActionFieldRow: View {
    let field: ActionField
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    let labelWidth: CGFloat
    var marksRequired = false
    var isBlocked = false
    var reportUnreadable: @MainActor (ActionFieldID, String?) -> Void = { _, _ in }
    @Environment(\.lintelTextSize) private var textSize
    @FocusState private var noGuestsFocus: ActionNoGuestsControl?
    /// Where the keyboard goes when the click on the other one has put this one on screen.
    @State private var nextNoGuestsFocus: ActionNoGuestsControl?

    private var context: ActionCardContext { presentation.context }
    private var label: String { ActionCardPresentation.label(field) }
    private var isUnreadable: Bool { context.unreadableFields.contains(field.id) }

    /// Why what was typed could not go on the card: in the box that adds, and in the box by a person that is on
    /// screen.
    private var entryProblems: [String] {
        let byPerson = presentation.addressBox(field).flatMap { context.addressProblems[field.id]?[$0] }
        return [byPerson, context.entryProblems[field.id]].compactMap(\.self)
    }

    private var isInvalid: Bool {
        if isUnreadable || context.invalidFields.contains(field.id) { return true }
        if case .failed(.needsField(let id)) = presentation.item.state {
            return id == field.id && !presentation.needsDefaultCalendar
        }
        return false
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            HStack(spacing: 2) {
                Text(label)
                if marksRequired && field.isRequired {
                    Text(verbatim: "*").accessibilityLabel(Text(verbatim: ActionStrings.fieldRequired))
                }
            }
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: labelWidth, alignment: .leading)
            .padding(.top, 4)
            VStack(alignment: .leading, spacing: 4) {
                editor
                if context.suggestedFields.contains(field.id) {
                    chip(ActionStrings.suggestionChip, "lightbulb")
                }
                // Only where the card's button answers it too: it has to read as not answered before that click.
                if presentation.oneClickField?.id == field.id {
                    chip(ActionStrings.unconfirmedChip, "questionmark.circle")
                }
                if let pick = presentation.pickNeeded(field) {
                    ActionWarning(pick)
                } else if let hint = field.hint {
                    hintText(String(localized: hint))
                }
                ForEach(entryProblems, id: \.self) { problem in
                    ActionWarning(problem)
                        .onAppear { AccessibilityNotification.Announcement(problem).post() }
                }
                if let question = context.fieldQuestions[field.id] {
                    ActionWarning(question)
                    if field.type == .people, let candidates = context.fieldCandidates[field.id] {
                        ActionFieldCandidates(
                            candidates: candidates, suggested: context.suggestedCandidates[field.id] ?? 0,
                            nameVoice: context.namesVoices ? handlers.nameSpeaker : nil
                        ) { handlers.pickCandidate(field.id, $0) }
                    }
                    WrappingRow(spacing: 12, lineSpacing: 6) {
                        if context.confirmableFields.contains(field.id) {
                            Button(
                                ActionStrings.confirm(
                                    field.type, isTimeSuggested: context.suggestedTimeFields.contains(field.id))
                            ) {
                                handlers.confirmField(field.id)
                            }
                        }
                        if context.noDayFields.contains(field.id) {
                            Button(ActionStrings.dayNone) { handlers.edit(field.id, .empty) }
                        }
                        if context.noGuestsFields.contains(field.id) {
                            Button(ActionStrings.guestsNoneAnswer) {
                                nextNoGuestsFocus = .undo
                                handlers.answerNoGuests(true)
                            }
                            .focused($noGuestsFocus, equals: .answer)
                            .onAppear { takeFocus(.answer) }
                        }
                    }
                    .buttonStyle(ActionLinkStyle())
                    // On a line of its own under everybody, with no digit: the digits are people.
                    if context.noPersonFields.contains(field.id) {
                        Button(ActionStrings.personNone) { handlers.edit(field.id, .empty) }
                            .buttonStyle(ActionLinkStyle())
                    }
                }
                if let note = presentation.fieldNote(field) {
                    ActionFootnote(symbol: "info.circle", text: note)
                }
                if isUnreadable {
                    ActionWarning(ActionStrings.fieldNotANumber)
                } else if isInvalid, presentation.pickNeeded(field) == nil {
                    ActionWarning(
                        presentation.item.kind == .mail && field.type == .people
                            ? ActionStrings.fieldNeedTo : ActionStrings.fieldFillIn(label))
                }
                if field.isVendorAI {
                    ActionFootnote(
                        symbol: "exclamationmark.triangle",
                        text: ActionStrings.fieldVendorAI(ActionAppName(name: context.appName).of),
                        tone: .attention)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func takeFocus(_ control: ActionNoGuestsControl) {
        guard nextNoGuestsFocus == control else { return }
        nextNoGuestsFocus = nil
        noGuestsFocus = control
    }

    private func chip(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(textSize.lintelFont(.supportingStrong))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(LintelBrand.fill, in: Capsule())
    }

    /// Set when a click the card could not take puts the cursor here.
    private var focusRequest: Int? {
        context.askedClick.flatMap { $0.field == field.id ? $0.count : nil }
    }

    private func hintText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(textSize.lintelFont(.supporting))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var editor: some View {
        if !field.isEditable {
            fixedValue
        } else {
            switch field.type {
            case .text, .longText, .number:
                ActionTextEditor(
                    field: field, presentation: presentation, handlers: handlers, isInvalid: isInvalid,
                    focusRequest: focusRequest, reportUnreadable: reportUnreadable)
            case .people, .choices, .textList:
                ActionChipsEditor(
                    field: field, presentation: presentation, handlers: handlers, isInvalid: isInvalid,
                    focusRequest: focusRequest, noGuestsFocus: $noGuestsFocus,
                    noGuestsUndone: {
                        nextNoGuestsFocus = .answer
                        handlers.answerNoGuests(false)
                    }, noGuestsShown: { takeFocus(.undo) })
            case .choice:
                ActionChoicePicker(field: field, presentation: presentation, handlers: handlers, isInvalid: isInvalid)
            case .date, .dateTime, .timeRange:
                ActionDateEditor(field: field, presentation: presentation, handlers: handlers, isInvalid: isInvalid)
            case .toggle:
                toggle
            default:
                cantEdit
            }
        }
    }

    private var fixedValue: some View {
        VStack(alignment: .leading, spacing: 2) {
            if presentation.pickNeeded(field) != nil {
                // Nothing is fixed yet; the sentence under it says where to pick.
                Text(verbatim: "—").font(textSize.font(.body))
            } else {
                Label {
                    Text(verbatim: presentation.display(field.value) ?? "—")
                } icon: {
                    Image(systemName: "lock")
                }
                .font(textSize.font(.body))
                .fixedSize(horizontal: false, vertical: true)
                hintText(ActionStrings.fieldFixed)
            }
        }
        .padding(.top, 3)
    }

    private var cantEdit: some View {
        var text = ActionStrings.fieldCantEdit
        if case .unsupported(let reason) = field.value, !reason.isEmpty { text += " (\(reason))" }
        return Label(text, systemImage: "lock")
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isBlocked ? LintelBrand.statusError : .clear, lineWidth: 1.5))
    }

    private var toggle: some View {
        var isOn = false
        if case .toggle(let value) = field.value { isOn = value }
        return HStack(spacing: 8) {
            Toggle(label, isOn: Binding(get: { isOn }, set: { handlers.edit(field.id, .toggle($0)) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(LintelBrand.accent)
            Text(isOn ? ActionStrings.fieldOn : ActionStrings.fieldOff)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.secondaryText)
        }
        .frame(minHeight: 24)
    }
}

/// Everybody a card offers for a field: whom it suggests first, two of them as equals, then "Someone else:". The digits
/// that pick run through both.
private struct ActionFieldCandidates: View {
    let candidates: [ActionSpeaker.Candidate]
    let suggested: Int
    var nameVoice: ((String) -> Void)?
    var pick: (ActionSpeaker.Candidate) -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        let first = Array(candidates.prefix(suggested))
        let others = Array(candidates.dropFirst(first.count))
        if first.count == 2 {
            // Side by side and equally wide, or one under the other where that does not fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { equals(first) }
                VStack(spacing: 8) { equals(first) }
            }
        } else if !first.isEmpty {
            ActionCandidateButtons(candidates: first, nameVoice: nameVoice, pick: pick)
        }
        if !first.isEmpty, !others.isEmpty {
            Text(ActionStrings.ownerSomeoneElse)
                .font(textSize.lintelFont(.supporting))
                .foregroundStyle(LintelBrand.secondaryText)
        }
        if !others.isEmpty {
            ActionCandidateButtons(candidates: others, start: first.count, pick: pick)
        }
    }

    private func equals(_ people: [ActionSpeaker.Candidate]) -> some View {
        ForEach(Array(people.enumerated()), id: \.element.id) { index, candidate in
            ActionCandidateButton(candidate: candidate, place: index, isWide: true, pick: pick)
        }
    }
}

/// People a card offers for a field, each with the digit that picks it from the keyboard.
private struct ActionCandidateButtons: View {
    let candidates: [ActionSpeaker.Candidate]
    var start = 0
    var nameVoice: ((String) -> Void)?
    var pick: (ActionSpeaker.Candidate) -> Void

    var body: some View {
        WrappingRow(spacing: 8, lineSpacing: 8) {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                ActionCandidateButton(candidate: candidate, place: start + index, nameVoice: nameVoice, pick: pick)
            }
        }
    }
}

private struct ActionCandidateButton: View {
    let candidate: ActionSpeaker.Candidate
    let place: Int
    var isWide = false
    var nameVoice: ((String) -> Void)?
    var pick: (ActionSpeaker.Candidate) -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        let unnamed = nameVoice == nil ? nil : candidate.unnamedVoice
        let name =
            unnamed.map(ActionStrings.ownerWhoIsThis)
            ?? (candidate.isSelf ? ActionStrings.unsureYou : candidate.name)
        Button {
            if unnamed != nil { nameVoice?(candidate.id) } else { pick(candidate) }
        } label: {
            HStack(spacing: 5) {
                // No digit: it puts a person into the field, and this button does not.
                if place < 9, unnamed == nil {
                    Text(verbatim: "\(place + 1)")
                        .font(textSize.lintelFont(.supporting))
                        .foregroundStyle(LintelBrand.secondaryText)
                }
                Text(verbatim: name)
            }
            .frame(maxWidth: isWide ? .infinity : nil, minHeight: 18 * textSize.scale)
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .accessibilityLabel(Text(verbatim: name))
    }
}

/// The frame of a text editor: the fill, a hairline, and a red line around an invalid value.
struct ActionBox: ViewModifier {
    var isInvalid: Bool
    /// `nil` for content that is never lower: a frame with a minimum alone takes a smaller height it is offered,
    /// down to that minimum, and content that is taller sticks out of it.
    var minHeight: CGFloat? = 24

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: minHeight)
            .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        isInvalid ? LintelBrand.statusError : LintelBrand.hairline,
                        lineWidth: isInvalid ? 1.5 : 1))
    }
}

/// A text, a long text or a number. What is typed is kept here and handed over as it changes; a number is
/// rewritten in the card's format only once the typing is over.
private struct ActionTextEditor: View {
    let field: ActionField
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    var isInvalid: Bool
    var focusRequest: Int?
    var reportUnreadable: @MainActor (ActionFieldID, String?) -> Void
    @State private var draft: String
    @State private var isEditing = false
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.noteHolder) private var noteHolder

    init(
        field: ActionField, presentation: ActionCardPresentation, handlers: ActionCardHandlers, isInvalid: Bool,
        focusRequest: Int?, reportUnreadable: @escaping @MainActor (ActionFieldID, String?) -> Void
    ) {
        self.focusRequest = focusRequest
        self.field = field
        self.presentation = presentation
        self.handlers = handlers
        self.isInvalid = isInvalid
        self.reportUnreadable = reportUnreadable
        _draft = State(
            initialValue: presentation.context.typedText[field.id] ?? presentation.display(field.value) ?? "")
    }

    private var isUnreadable: Bool { presentation.context.unreadableFields.contains(field.id) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            ActionTextView(
                text: draft, font: textSize.nsFont(.body), isSingleLine: field.type != .longText,
                minimumLines: field.type == .longText ? 2 : 1, label: ActionCardPresentation.label(field),
                typed: typed, editingChanged: editingChanged, focusRequest: focusRequest
            )
            .overlay(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(verbatim: ActionCardPresentation.label(field))
                        .font(textSize.font(.body))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .modifier(ActionBox(isInvalid: isInvalid))
            .frame(maxWidth: field.type == .number ? 140 * textSize.scale : .infinity)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let limit = field.constraints.maxLength {
                Text(verbatim: "\(draft.count)/\(limit)")
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(
                        draft.count > limit ? LintelBrand.statusError : LintelBrand.secondaryText)
            }
            if field.type == .number, let minimum = field.constraints.minimum,
                let maximum = field.constraints.maximum
            {
                let format = presentation.context.format
                Text(verbatim: "\(format.number(minimum)) – \(format.number(maximum))")
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // With the cursor in it the note is not taken down, as under an open editor.
        .holdsNote(noteHolder, while: isEditing)
        .onChange(of: field.value) { _, value in
            // Never under the user's hands, and unreadable text stays to be corrected (its value is empty).
            guard !isEditing, !(isUnreadable && value == .empty) else { return }
            draft = presentation.display(value) ?? ""
            reportUnreadable(field.id, nil)
        }
    }

    private func typed(_ text: String) {
        draft = text
        switch field.type {
        case .number:
            let input = ActionNumberInput(text, locale: presentation.context.format.locale)
            reportUnreadable(field.id, input == .unreadable ? text : nil)
            handlers.edit(field.id, input.value)
        case .longText:
            handlers.edit(field.id, text.isEmpty ? .empty : .longText(text))
        default:
            handlers.edit(field.id, text.isEmpty ? .empty : .text(text))
        }
    }

    private func editingChanged(_ editing: Bool) {
        isEditing = editing
        let format = presentation.context.format
        if !editing, field.type == .number,
            case .number(let number) = ActionNumberInput(draft, locale: format.locale)
        {
            draft = format.number(number)
        }
    }
}

/// The box around one chip of a list; dashed round somebody whose address is missing.
private struct ActionChipLook: ViewModifier {
    var isBare = false

    func body(content: Content) -> some View {
        content
            .padding(.leading, 8)
            .padding(.vertical, 1)
            .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        isBare ? LintelBrand.statusAttention : LintelBrand.hairline,
                        style: StrokeStyle(lineWidth: 1, dash: isBare ? [3, 2] : [])))
    }
}

/// People, several choices or a list of words, as chips with a way to add one.
private struct ActionChipsEditor: View {
    let field: ActionField
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    var isInvalid: Bool
    var focusRequest: Int?
    /// The answer "No guests" as it stands in the field: its button that takes it back.
    var noGuestsFocus: FocusState<ActionNoGuestsControl?>.Binding
    var noGuestsUndone: () -> Void
    var noGuestsShown: () -> Void
    @State private var draft: String
    @FocusState private var isAdding: Bool
    /// The person whose box is to take the cursor: one clicked, or the next one after Return.
    @State private var focusSlot: ActionPersonSlot?
    /// Return saved the last missing address: the box that adds takes the cursor once the person's box is gone.
    @State private var thenAdds = false
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.noteHolder) private var noteHolder

    init(
        field: ActionField, presentation: ActionCardPresentation, handlers: ActionCardHandlers, isInvalid: Bool,
        focusRequest: Int?, noGuestsFocus: FocusState<ActionNoGuestsControl?>.Binding,
        noGuestsUndone: @escaping () -> Void, noGuestsShown: @escaping () -> Void
    ) {
        self.noGuestsFocus = noGuestsFocus
        self.noGuestsUndone = noGuestsUndone
        self.noGuestsShown = noGuestsShown
        self.field = field
        self.presentation = presentation
        self.handlers = handlers
        self.isInvalid = isInvalid
        self.focusRequest = focusRequest
        // A card closed with a text in the box shows it again.
        _draft = State(initialValue: presentation.context.pendingEntries[field.id] ?? "")
    }

    private struct Chip: Identifiable {
        var id: Int
        var title: String
        var detail: String?
        var person: ActionPerson?
        /// No address yet, on a list whose people have a box for it.
        var isBare = false
    }

    private var takesAddresses: Bool { presentation.takesAddresses(field) }
    /// Whose address the box among the chips takes.
    private var box: ActionPersonSlot? { presentation.addressBox(field) }

    private var chips: [Chip] {
        switch field.value {
        case .people(let people):
            people.enumerated().map {
                let address = $0.element.address.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
                // An event's guest with no name is their address, else said to be unnamed: never an empty chip
                // (LIN-57).
                let title =
                    presentation.item.kind == .event
                    ? ActionGuests.name($0.element) ?? ActionStrings.guestsUnnamed(1) : $0.element.name
                return Chip(
                    id: $0.offset, title: title, detail: address, person: $0.element,
                    isBare: takesAddresses && address == nil)
            }
        case .choices(let choices):
            choices.enumerated().map { Chip(id: $0.offset, title: $0.element.title) }
        case .textList(let list):
            list.enumerated().map { Chip(id: $0.offset, title: $0.element) }
        default:
            []
        }
    }

    private var placeholder: String {
        if field.type == .people {
            switch presentation.item.kind {
            case .event: return ActionStrings.fieldAddGuest
            case .mail: return ActionStrings.fieldAddRecipient
            case .task where field.id.rawValue == "assignee" && presentation.display(field.value) == nil:
                // Once nothing asks who, the ticket goes with nobody on it and the field says so.
                let isAsked = presentation.context.fieldQuestions[field.id] != nil
                return isAsked ? ActionStrings.fieldAdd : ActionStrings.fieldUnassigned
            default: return ActionStrings.fieldAdd
            }
        }
        return ActionStrings.fieldAdd
    }

    /// The card asks for an address this list lacks: a click it cannot take puts the cursor in the person's box.
    private var asksAddress: Bool {
        box != nil
            && presentation.item.questions.contains { $0.kind == .missingAddress && $0.field == field.id }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            WrappingRow(spacing: 6, lineSpacing: 6) {
                ForEach(pieces) { piece in
                    if let chip = piece.chip {
                        chipContent(chip)
                            .modifier(ActionChipLook(isBare: chip.isBare))
                    } else if let slot = box {
                        // Never on a line of others without its person.
                        addressBox(slot).layoutValue(key: WrappingRow.KeptWithPrevious.self, value: true)
                    }
                }
                if presentation.item.hasNoGuestsAnswer, field.id.rawValue == "guests" {
                    noGuestsChip.modifier(ActionChipLook())
                }
                add
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // As tall as its chips, whatever height the column offers.
            .modifier(ActionBox(isInvalid: isInvalid, minHeight: nil))
            if let limit = field.constraints.maxItems {
                Text(verbatim: ActionStrings.fieldUpTo(limit))
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
        }
        .background(ActionFieldHistory(owner: .init(value: field.value, box: box)))
    }

    /// The chips with the box after its person. The box is one view wherever it stands, so the cursor moves with it.
    private struct Piece: Identifiable {
        var id: Int
        var chip: Chip?
    }

    private var pieces: [Piece] {
        var pieces = chips.map { Piece(id: $0.id, chip: $0) }
        if let slot = box { pieces.insert(Piece(id: -1, chip: nil), at: min(slot.index + 1, pieces.count)) }
        return pieces
    }

    private func addressBox(_ slot: ActionPersonSlot) -> some View {
        ActionAddressBox(
            field: field.id, slot: slot, held: presentation.context.addressEntries[field.id]?[slot],
            handlers: handlers, wantsFocus: focusSlot == slot, focusRequest: asksAddress ? focusRequest : nil,
            tookFocus: { focusSlot = nil }, goesOn: { goOn(from: slot) }, typed: { focusSlot = nil }
        )
    }

    /// Return saved an address: the cursor goes on to the box by the next person without one, and with nobody left to
    /// the box that adds, so it stays in the field.
    private func goOn(from slot: ActionPersonSlot) {
        guard case .people(let people) = field.value else { return }
        let bare = people.indices.filter { $0 != slot.index && !ActionCardPresentation.hasAddress(people[$0]) }
        guard let next = bare.first(where: { $0 > slot.index }) ?? bare.first else {
            // Not yet: the box by the person is still on screen and takes the cursor with it as it goes.
            thenAdds = true
            return
        }
        focusSlot = ActionPersonSlot(index: next, person: people[next])
    }

    private func aim(_ chip: Chip) {
        guard let person = chip.person else { return }
        let slot = ActionPersonSlot(index: chip.id, person: person)
        focusSlot = slot
        handlers.aimEntry(field.id, slot)
    }

    /// A click on somebody's name or address takes the box to them.
    @ViewBuilder private func aiming(_ chip: Chip, _ content: some View) -> some View {
        if takesAddresses {
            Button {
                aim(chip)
            } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(verbatim: ActionStrings.fieldAddressFor(chip.title)))
        } else {
            content
        }
    }

    /// The address stands beside the button that removes the chip. Where a part of it does not fit there, the
    /// button goes up to the first line and the address under it has the whole chip.
    @ViewBuilder private func chipContent(_ chip: Chip) -> some View {
        // While an address is being corrected it stands in the box, not in the chip as well.
        if let address = chip.detail, box?.index != chip.id || chip.title == address {
            // A typed address is the name of its chip too: it is shown once.
            let named = chip.title != address
            ViewThatFits(in: .horizontal) {
                beside(chip) { addressLine(chip, address, .whole, named: named) }
                beside(chip) { addressLine(chip, address, .broken, named: named) }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        if named {
                            name(chip.title)
                        } else {
                            addressLine(chip, address, .local, named: named)
                        }
                        removeButton(chip)
                    }
                    addressLine(chip, address, named ? .fitting : .domain, named: named)
                        .padding(.trailing, 8)
                }
            }
        } else {
            HStack(spacing: 5) {
                if chip.isBare {
                    aiming(chip, name(chip.title).frame(minHeight: 24))
                } else {
                    name(chip.title)
                }
                removeButton(chip)
            }
        }
    }

    /// One form of a chip's address; on a list with boxes a click on it opens it to be corrected.
    private func addressLine(
        _ chip: Chip, _ address: String, _ form: ActionAddressText.Form, named: Bool
    ) -> some View {
        aiming(chip, line(of: ActionAddressText(address: address, form: form), named: named))
            // The second part of an address cut in two is read with the first.
            .accessibilityHidden(form == .domain)
    }

    private func beside(_ chip: Chip, @ViewBuilder address: () -> some View) -> some View {
        HStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 0) {
                if chip.title != chip.detail { name(chip.title) }
                address()
            }
            removeButton(chip)
        }
    }

    /// Shaped like a guest and written lighter, so it does not read as somebody's name.
    private var noGuestsChip: some View {
        HStack(spacing: 5) {
            Text(verbatim: ActionStrings.noGuests).font(textSize.font(.callout))
            Button {
                noGuestsUndone()
            } label: {
                removeMark
            }
            .buttonStyle(.plain)
            .foregroundStyle(LintelBrand.secondaryText)
            .focused(noGuestsFocus, equals: .undo)
            .accessibilityLabel(Text(verbatim: ActionStrings.guestsNoneUndo))
        }
        .onAppear { noGuestsShown() }
    }

    private var removeMark: some View {
        Image(systemName: "xmark")
            .font(textSize.font(.caption2, weight: .semibold))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
    }

    private func name(_ text: String) -> some View {
        Text(verbatim: text).font(textSize.font(.callout, weight: .medium))
    }

    /// Quiet under a name; as loud as a name where it stands for one.
    private func line(of address: ActionAddressText, named: Bool) -> some View {
        address
            .font(named ? textSize.lintelFont(.supporting) : textSize.font(.callout, weight: .medium))
            .foregroundStyle(named ? LintelBrand.secondaryText : LintelBrand.ink)
    }

    private func removeButton(_ chip: Chip) -> some View {
        Button {
            remove(at: chip.id)
        } label: {
            removeMark
        }
        .buttonStyle(.plain)
        .foregroundStyle(LintelBrand.secondaryText)
        .accessibilityLabel(Text(verbatim: ActionStrings.fieldRemove(chip.title)))
    }

    @ViewBuilder private var add: some View {
        if field.type == .choices {
            Menu {
                ForEach(presentation.context.choices[field.id] ?? []) { choice in
                    Button(choice.title) { append(choice) }
                }
            } label: {
                Label(placeholder, systemImage: "plus")
                    .font(textSize.font(.callout))
                    .frame(minHeight: 24)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(Text(verbatim: addLabel))
        } else {
            LintelLineField(placeholder, text: $draft)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(textSize.font(.callout))
                .frame(width: 150 * textSize.scale)
                // Empty it is one line: SwiftUI now and then measures such a field two or three lines tall, and the box
                // around it jumped with it. Typed text may wrap.
                .frame(minHeight: 24, maxHeight: draft.isEmpty ? 24 : nil)
                .focused($isAdding)
                .onSubmit { handlers.addEntry(field.id) }
                .holdsNote(noteHolder, while: !draft.isEmpty)
                .onChange(of: draft) { _, text in handlers.typeEntry(field.id, text) }
                .onChange(of: isAdding) { _, isAdding in if !isAdding { handlers.addEntry(field.id) } }
                // Added: the box is empty again.
                .onChange(of: presentation.context.pendingEntries[field.id]) { _, pending in
                    if pending == nil { draft = "" }
                }
                .onChange(of: asksAddress ? nil : focusRequest, initial: true) {
                    if focusRequest != nil, !asksAddress { isAdding = true }
                }
                .onChange(of: box) {
                    guard thenAdds, box == nil else { return }
                    thenAdds = false
                    DispatchQueue.main.async { isAdding = true }
                }
                .accessibilityLabel(Text(verbatim: addLabel))
        }
    }

    /// "Add" alone does not say to which field.
    private var addLabel: String {
        ActionStrings.a11yAddTo(placeholder: placeholder, field: ActionCardPresentation.label(field))
    }

    private func append(_ choice: ActionChoice) {
        if case .choices(let choices) = field.value {
            if !choices.contains(choice) { handlers.edit(field.id, .choices(choices + [choice])) }
        } else {
            handlers.edit(field.id, .choices([choice]))
        }
    }

    private func remove(at index: Int) {
        switch field.value {
        case .people:
            handlers.removePerson(field.id, index)
        case .choices(var choices):
            choices.remove(at: index)
            handlers.edit(field.id, .choices(choices))
        case .textList(var list):
            list.remove(at: index)
            handlers.edit(field.id, .textList(list))
        default:
            break
        }
    }
}

/// Ends the Undo history of a list's boxes when its people change or the box goes to another person. One field editor
/// serves those boxes one after another, and Undo would write into the next one what was typed for the last.
private struct ActionFieldHistory: NSViewRepresentable {
    struct Owner: Equatable {
        var value: ActionValue
        var box: ActionPersonSlot?
    }

    let owner: Owner

    final class Coordinator {
        var owner: Owner

        init(_ owner: Owner) {
            self.owner = owner
        }
    }

    /// As large as the list's field, and never in the way of a click.
    private final class Place: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner) }

    func makeNSView(context: Context) -> NSView { Place() }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.owner != owner else { return }
        context.coordinator.owner = owner
        // At once, and nothing is recorded until a turn later: the box gets its new text after this update, and that
        // would be one more step to undo, there for a Command-Z that comes before the turn is over.
        let history = Self.history(of: view)
        history?.removeAllActions()
        history?.disableUndoRegistration()
        // This records again.
        DispatchQueue.main.async { history?.removeAllActions() }
    }

    /// The history of the field editor while it serves a field of this list.
    private static func history(of view: NSView) -> UndoManager? {
        guard let editor = actionFieldEditor(within: view) else { return nil }
        // The editor of hidden content is held with its Undo off (`ActionsTabKeys`) and names no manager then, but the
        // history is still there and would outlive the people it was typed for: the Undo is on for the asking.
        let allowed = editor.allowsUndo
        editor.allowsUndo = true
        defer { editor.allowsUndo = allowed }
        return editor.undoManager
    }
}

/// The window's field editor while it serves a field within the frame of `view`. The window's fields share one editor,
/// so the field it serves says whose it is: in the same scroll view and within that frame.
@MainActor private func actionFieldEditor(within view: NSView) -> NSTextView? {
    guard let editor = view.window?.firstResponder as? NSTextView, let field = editor.delegate as? NSView,
        field.enclosingScrollView === view.enclosingScrollView
    else { return nil }
    let middle = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: view)
    return view.bounds.contains(middle) ? editor : nil
}

/// Lies behind the box by a person. The editor of hidden content is only read (`ActionsTabKeys`), and SwiftUI puts no
/// new text into such an editor: what was typed for one person would stay in the box by the next, and their first
/// letter would save it. So the box's text is put there from here.
private struct ActionHeldText: NSViewRepresentable {
    let text: String

    private final class Place: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView { Place() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let editor = actionFieldEditor(within: view), !editor.isEditable, editor.string != text else { return }
        editor.string = text
    }
}

/// The box by one person of a list: it takes their address, and nobody else's. Return or leaving it saves what is
/// typed; Escape puts back what stood there.
private struct ActionAddressBox: View {
    let field: ActionFieldID
    let slot: ActionPersonSlot
    /// What was typed for this person and is not their address yet.
    let held: String?
    var handlers: ActionCardHandlers
    var wantsFocus: Bool
    var focusRequest: Int?
    var tookFocus: () -> Void
    var goesOn: () -> Void
    var typed: () -> Void
    @State private var draft: String
    @FocusState private var isTyping: Bool
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.noteHolder) private var noteHolder

    init(
        field: ActionFieldID, slot: ActionPersonSlot, held: String?, handlers: ActionCardHandlers, wantsFocus: Bool,
        focusRequest: Int?, tookFocus: @escaping () -> Void, goesOn: @escaping () -> Void,
        typed: @escaping () -> Void
    ) {
        self.field = field
        self.slot = slot
        self.held = held
        self.handlers = handlers
        self.wantsFocus = wantsFocus
        self.focusRequest = focusRequest
        self.tookFocus = tookFocus
        self.goesOn = goesOn
        self.typed = typed
        _draft = State(initialValue: held ?? slot.person.address ?? "")
    }

    var body: some View {
        LintelLineField(ActionStrings.fieldEnterAddress, text: $draft)
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(textSize.font(.callout))
            .frame(minHeight: 24, maxHeight: draft.isEmpty ? 24 : nil)
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .frame(minWidth: 0, idealWidth: 190 * textSize.scale, maxWidth: 190 * textSize.scale)
            .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 6))
            .background(ActionHeldText(text: draft))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isTyping ? LintelBrand.accent : LintelBrand.hairline, lineWidth: isTyping ? 2 : 1)
            )
            .focused($isTyping)
            .holdsNote(noteHolder, while: draft != (slot.person.address ?? ""))
            .onSubmit {
                let address = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                if address != (slot.person.address ?? ""), address.isEmpty || ActionsModel.isOneAddress(address) {
                    goesOn()
                }
                handlers.addAddress(field, slot)
            }
            .onExitCommand {
                draft = slot.person.address ?? ""
                handlers.cancelAddress(field, slot)
            }
            .onChange(of: draft) { _, text in
                handlers.typeAddress(field, slot, text)
                if text != (held ?? slot.person.address ?? "") { typed() }
            }
            .onChange(of: isTyping) { _, isTyping in if !isTyping { handlers.addAddress(field, slot) } }
            // Moved to another person: nothing typed for one is shown by the next.
            .onChange(of: slot) { _, slot in draft = held ?? slot.person.address ?? "" }
            // Saved or given up elsewhere: the box shows what the card holds.
            .onChange(of: held) { _, held in if held == nil { draft = slot.person.address ?? "" } }
            // A box that a click has just opened takes no cursor until it is in the window: asked one turn later.
            .onChange(of: wantsFocus, initial: true) {
                guard wantsFocus else { return }
                DispatchQueue.main.async {
                    isTyping = true
                    tookFocus()
                }
            }
            .onChange(of: focusRequest, initial: true) { if focusRequest != nil { isTyping = true } }
            .accessibilityLabel(
                Text(
                    verbatim: ActionStrings.fieldAddressFor(
                        ActionGuests.name(slot.person) ?? ActionStrings.guestsUnnamed(1))))
    }
}

/// An address in a chip, whole on one line or on two broken before "@", so a wrong recipient shows. The domain is
/// never cut: where it is longer than the line it breaks before a dot. Only the part before "@" may be cut with an
/// ellipsis, and then the tooltip says the whole. VoiceOver always reads the whole.
struct ActionAddressText: View {
    enum Form {
        /// One line, as wide as the address.
        case whole
        /// The two parts, as wide as the longer one.
        case broken
        /// Whatever of the two fits the width, or the two parts cut to it.
        case fitting
        /// One part alone, where the chip sets them apart; the first speaks for both.
        case local, domain
    }

    let address: String
    var form = Form.fitting

    /// The domain from its "@", cut before each dot: the only places where it breaks.
    static func pieces(of domain: some StringProtocol) -> [String] {
        domain.split(separator: ".", omittingEmptySubsequences: false).enumerated()
            .map { $0.offset == 0 ? String($0.element) : ".\($0.element)" }
    }

    private var at: String.Index { address.lastIndex(of: "@") ?? address.endIndex }

    var body: some View {
        switch form {
        case .whole:
            spoken(line(address))
        case .broken:
            spoken(broken)
        case .fitting:
            spoken(
                ViewThatFits(in: .horizontal) {
                    line(address)
                    broken
                    broken.help(address)
                })
        case .local:
            spoken(line(String(address[..<at])).help(address))
        case .domain:
            domain.help(address).accessibilityHidden(true)
        }
    }

    private func spoken(_ view: some View) -> some View {
        view.accessibilityRepresentation { Text(verbatim: address) }
    }

    private var broken: some View {
        VStack(alignment: .leading, spacing: 0) {
            line(String(address[..<at]))
            domain
        }
    }

    /// A single label longer than the line wraps inside itself: every character of a domain stays on screen.
    private var domain: some View {
        WrappingRow(spacing: 0, lineSpacing: 0) {
            ForEach(Array(Self.pieces(of: address[at...]).enumerated()), id: \.offset) { _, piece in
                Text(verbatim: piece)
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text).lineLimit(1).truncationMode(.middle)
    }
}

/// A value shown as a pop-up button.
struct ActionPopLabel: View {
    let text: String
    var isInvalid = false
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: text).font(textSize.font(.body)).foregroundStyle(LintelBrand.ink)
            Image(systemName: "chevron.up.chevron.down")
                .font(textSize.font(.caption2))
                .foregroundStyle(LintelBrand.secondaryText)
                .accessibilityHidden(true)
        }
        .modifier(ActionBox(isInvalid: isInvalid))
        .contentShape(Rectangle())
    }
}

private struct ActionChoicePicker: View {
    let field: ActionField
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    var isInvalid: Bool

    private var title: String {
        if let value = presentation.display(field.value) { return value }
        return field.id.rawValue == "assignee" ? ActionStrings.fieldUnassigned : ActionStrings.fieldChoose
    }

    var body: some View {
        Menu {
            ForEach(presentation.context.choices[field.id] ?? []) { choice in
                Button(choice.title) { handlers.edit(field.id, .choice(choice)) }
            }
        } label: {
            ActionPopLabel(text: title, isInvalid: isInvalid)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // Not horizontally: a long value would make the card wider than its window.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(Text(verbatim: ActionCardPresentation.label(field)))
        .accessibilityValue(Text(verbatim: title))
    }
}

/// A day, a day and a time, or a start and an end, each a button that opens the system date picker.
private struct ActionDateEditor: View {
    let field: ActionField
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    var isInvalid: Bool
    /// The value the end picker opened with. Every step of one pick counts from it: a typed hour arrives before its
    /// minutes, and on the way it must not move the start.
    @State private var endOpened: ActionDateEdit?

    private var format: ActionFormatting { presentation.context.format }

    private var edit: ActionDateEdit {
        ActionDateEdit(type: field.type, value: field.value, calendar: format.calendar, now: presentation.context.now)
    }

    var body: some View {
        let edit = edit
        let dayText = edit.day.map { format.day($0) } ?? ActionStrings.fieldChooseDate
        WrappingRow(spacing: 6, lineSpacing: 6) {
            if field.type == .date {
                button(presentation.display(field.value) ?? ActionStrings.fieldChooseDate, date: edit.start) {
                    handlers.edit(field.id, edit.picking(day: $0))
                }
            } else {
                button(dayText, part: ActionStrings.a11yDate, date: edit.start) {
                    handlers.edit(field.id, edit.picking(day: $0))
                }
                button(
                    edit.hasTime ? format.time(edit.start) : ActionStrings.fieldChooseTime,
                    part: field.type == .timeRange ? ActionStrings.a11yStartTime : ActionStrings.a11yTime,
                    date: edit.start, components: .hourAndMinute
                ) {
                    handlers.edit(field.id, edit.picking(start: $0))
                }
                if field.type == .timeRange, case .timeRange(let range) = field.value {
                    Text(verbatim: "–").frame(minHeight: 24)
                    button(
                        presentation.endText(of: range), part: ActionStrings.a11yEndTime, date: range.end,
                        components: .hourAndMinute, opened: { endOpened = edit }
                    ) {
                        handlers.edit(field.id, (endOpened ?? edit).picking(end: $0))
                    }
                }
            }
        }
    }

    /// `part` names one of several buttons of a field for VoiceOver ("When, end time").
    private func button(
        _ text: String, part: ((String) -> String)? = nil, date: Date, components: DatePicker.Components = .date,
        opened: @escaping @MainActor () -> Void = {}, set: @escaping @MainActor (Date) -> Void
    ) -> some View {
        let label = ActionCardPresentation.label(field)
        return ActionDateButton(
            text: text, label: part?(label) ?? label, date: date, components: components,
            format: format, isInvalid: isInvalid, offersDay: components == .date && edit.day == nil,
            opened: opened, set: set)
    }
}

private struct ActionDateButton: View {
    let text: String
    let label: String
    let date: Date
    let components: DatePicker.Components
    let format: ActionFormatting
    var isInvalid: Bool
    /// The field has no day: the picker starts on today and reports no pick of it, so a button takes that one.
    var offersDay = false
    var opened: @MainActor () -> Void = {}
    let set: @MainActor (Date) -> Void
    @State private var isOpen = false
    @Environment(\.notesContentHidden) private var isHidden

    var body: some View {
        Button {
            opened()
            // The popover is a window of its own, which the blur does not cover.
            isOpen = !isHidden
        } label: {
            ActionPopLabel(text: text, isInvalid: isInvalid)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: text))
        .tellsActionsTab(popoverIsOpen: isOpen)
        .onChange(of: isHidden) { if isHidden { isOpen = false } }
        .popover(isPresented: $isOpen) {
            VStack(alignment: .leading, spacing: 6) {
                DatePicker(label, selection: Binding(get: { date }, set: { set($0) }), displayedComponents: components)
                    .labelsHidden()
                if offersDay {
                    Button(ActionStrings.daySet) {
                        set(date)
                        isOpen = false
                    }
                    .buttonStyle(ActionLinkStyle())
                }
            }
            .environment(\.locale, format.locale)
            .environment(\.timeZone, format.timeZone)
            .padding(10)
        }
    }
}

/// An error under a field or above a form: the symbol and the words, never the colour alone.
struct ActionWarning: View {
    let text: String
    @Environment(\.lintelTextSize) private var textSize

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(LintelBrand.statusError)
                .accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .font(textSize.lintelFont(.supportingStrong))
    }
}

/// A quiet line with a symbol.
struct ActionFootnote: View {
    let symbol: String
    let text: String
    var tone: ActionTone = .neutral
    /// Keeps the symbol's place and draws nothing there.
    var hidesSymbol = false
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LintelSpacing.s * textSize.scale) {
            Image(systemName: symbol)
                .foregroundStyle(tone == .attention ? LintelBrand.statusAttention : LintelBrand.secondaryText)
                .opacity(hidesSymbol ? 0 : 1)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .foregroundStyle(LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(textSize.lintelFont(.supporting))
    }
}

/// A quiet button that reads as a link: words in the accent's text colour, underlined under the pointer, with a
/// target of 24 pt.
struct ActionLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionLink(configuration: configuration)
    }
}

private struct ActionLink: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.lintelTextSize) private var textSize
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(textSize.lintelFont(.supportingStrong))
            .underline(isHovered)
            .foregroundStyle(LintelBrand.accentText)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}
