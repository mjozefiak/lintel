import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// The fields of a card: one renderer draws every card from its typed fields.
struct ActionFieldsForm: View {
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    /// A field began or stopped holding text that is not its value.
    var reportUnreadable: @MainActor (ActionFieldID, Bool) -> Void = { _, _ in }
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
        if context.unreadableFields.contains(field.id) { return true }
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
                    .font(textSize.font(.caption1))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
        }
    }
}

/// One field: its name on the left, its editor and the lines under it on the right.
struct ActionFieldRow: View {
    let field: ActionField
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    let labelWidth: CGFloat
    var marksRequired = false
    var isBlocked = false
    var reportUnreadable: @MainActor (ActionFieldID, Bool) -> Void = { _, _ in }
    @Environment(\.lintelTextSize) private var textSize

    private var context: ActionCardContext { presentation.context }
    private var label: String { ActionCardPresentation.label(field) }
    private var isUnreadable: Bool { context.unreadableFields.contains(field.id) }

    private var isInvalid: Bool {
        if isUnreadable || context.invalidFields.contains(field.id) { return true }
        if case .failed(.needsField(let id)) = presentation.item.state { return id == field.id }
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
                    Label(ActionStrings.suggestionChip, systemImage: "lightbulb")
                        .font(textSize.font(.caption1, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(LintelBrand.fill, in: Capsule())
                }
                if let hint = field.hint {
                    hintText(String(localized: hint))
                }
                if isUnreadable {
                    ActionWarning(ActionStrings.fieldNotANumber)
                } else if isInvalid {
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

    private func hintText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(textSize.font(.caption1))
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
                    reportUnreadable: reportUnreadable)
            case .people, .choices, .textList:
                ActionChipsEditor(field: field, presentation: presentation, handlers: handlers, isInvalid: isInvalid)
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
            Label {
                Text(verbatim: presentation.display(field.value) ?? "—")
            } icon: {
                Image(systemName: "lock")
            }
            .font(textSize.font(.body))
            .fixedSize(horizontal: false, vertical: true)
            hintText(ActionStrings.fieldFixed)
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

/// The frame of a text editor: the fill, a hairline, and a red line around an invalid value.
struct ActionBox: ViewModifier {
    var isInvalid: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: 24)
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
    var reportUnreadable: @MainActor (ActionFieldID, Bool) -> Void
    @State private var draft: String
    @State private var isEditing = false
    @Environment(\.lintelTextSize) private var textSize

    init(
        field: ActionField, presentation: ActionCardPresentation, handlers: ActionCardHandlers, isInvalid: Bool,
        reportUnreadable: @escaping @MainActor (ActionFieldID, Bool) -> Void
    ) {
        self.field = field
        self.presentation = presentation
        self.handlers = handlers
        self.isInvalid = isInvalid
        self.reportUnreadable = reportUnreadable
        _draft = State(initialValue: presentation.display(field.value) ?? "")
    }

    private var isUnreadable: Bool { presentation.context.unreadableFields.contains(field.id) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            ActionTextView(
                text: draft, font: textSize.nsFont(.body), isSingleLine: field.type != .longText,
                minimumLines: field.type == .longText ? 2 : 1, label: ActionCardPresentation.label(field),
                typed: typed, editingChanged: editingChanged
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
                    .font(textSize.font(.caption1))
                    .foregroundStyle(
                        draft.count > limit ? LintelBrand.statusError : LintelBrand.secondaryText)
            }
            if field.type == .number, let minimum = field.constraints.minimum,
                let maximum = field.constraints.maximum
            {
                let format = presentation.context.format
                Text(verbatim: "\(format.number(minimum)) – \(format.number(maximum))")
                    .font(textSize.font(.caption1))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: field.value) { _, value in
            // Never under the user's hands, and unreadable text stays to be corrected (its value is empty).
            guard !isEditing, !(isUnreadable && value == .empty) else { return }
            draft = presentation.display(value) ?? ""
            reportUnreadable(field.id, false)
        }
    }

    private func typed(_ text: String) {
        draft = text
        switch field.type {
        case .number:
            let input = ActionNumberInput(text, locale: presentation.context.format.locale)
            reportUnreadable(field.id, input == .unreadable)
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

/// People, several choices or a list of words, as chips with a way to add one.
private struct ActionChipsEditor: View {
    let field: ActionField
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    var isInvalid: Bool
    @State private var draft = ""
    @Environment(\.lintelTextSize) private var textSize

    private struct Chip: Identifiable {
        var id: Int
        var title: String
        var detail: String?
    }

    private var chips: [Chip] {
        switch field.value {
        case .people(let people):
            people.enumerated().map { Chip(id: $0.offset, title: $0.element.name, detail: $0.element.address) }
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
            default: return ActionStrings.fieldAdd
            }
        }
        return ActionStrings.fieldAdd
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            WrappingRow(spacing: 6, lineSpacing: 6) {
                ForEach(chips) { chip in
                    HStack(spacing: 5) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: chip.title).font(textSize.font(.callout, weight: .medium))
                            if let detail = chip.detail {
                                Text(verbatim: detail)
                                    .font(textSize.font(.caption1))
                                    .foregroundStyle(LintelBrand.secondaryText)
                            }
                        }
                        Button {
                            remove(at: chip.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(textSize.font(.caption2, weight: .semibold))
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(LintelBrand.secondaryText)
                        .accessibilityLabel(Text(verbatim: ActionStrings.fieldRemove(chip.title)))
                    }
                    .padding(.leading, 8)
                    .padding(.vertical, 1)
                    .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(LintelBrand.hairline, lineWidth: 1))
                }
                add
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ActionBox(isInvalid: isInvalid))
            if let limit = field.constraints.maxItems {
                Text(verbatim: ActionStrings.fieldUpTo(limit))
                    .font(textSize.font(.caption1))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
        }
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
            TextField(placeholder, text: $draft)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(textSize.font(.callout))
                .frame(width: 150 * textSize.scale)
                .frame(minHeight: 24)
                .onSubmit(submit)
                .accessibilityLabel(Text(verbatim: addLabel))
        }
    }

    /// "Add" alone does not say to which field.
    private var addLabel: String {
        ActionStrings.a11yAddTo(placeholder: placeholder, field: ActionCardPresentation.label(field))
    }

    private func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        switch field.value {
        case .people(let people):
            handlers.edit(field.id, .people(people + [ActionPerson(name: text, address: text)]))
        case .textList(let list):
            handlers.edit(field.id, .textList(list + [text]))
        case .empty:
            handlers.edit(
                field.id,
                field.type == .people ? .people([ActionPerson(name: text, address: text)]) : .textList([text]))
        default:
            break
        }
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
        case .people(var people):
            people.remove(at: index)
            handlers.edit(field.id, .people(people))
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
        .fixedSize()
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

    private var format: ActionFormatting { presentation.context.format }

    var body: some View {
        switch field.value {
        case .timeRange(let range):
            WrappingRow(spacing: 6, lineSpacing: 6) {
                button(
                    format.day(range.start), part: ActionStrings.a11yDate, date: range.start, components: .date
                ) { day in
                    handlers.edit(field.id, .timeRange(moved(range, to: day)))
                }
                button(
                    format.time(range.start), part: ActionStrings.a11yStartTime, date: range.start,
                    components: .hourAndMinute
                ) { start in
                    let length = range.end.timeIntervalSince(range.start)
                    handlers.edit(
                        field.id,
                        .timeRange(ActionTimeRange(start: start, end: start.addingTimeInterval(length))))
                }
                Text(verbatim: "–").frame(minHeight: 24)
                button(
                    format.time(range.end), part: ActionStrings.a11yEndTime, date: range.end,
                    components: .hourAndMinute
                ) { end in
                    handlers.edit(field.id, .timeRange(ActionTimeRange(start: range.start, end: end)))
                }
            }
        case .date(.dateTime(let date)):
            WrappingRow(spacing: 6, lineSpacing: 6) {
                button(format.day(date), part: ActionStrings.a11yDate, date: date, components: .date) {
                    handlers.edit(field.id, .date(.dateTime($0)))
                }
                button(format.time(date), part: ActionStrings.a11yTime, date: date, components: .hourAndMinute) {
                    handlers.edit(field.id, .date(.dateTime($0)))
                }
            }
        default:
            button(presentation.display(field.value) ?? ActionStrings.fieldChooseDate, date: chosenDay) { date in
                let day = format.calendar.dateComponents([.year, .month, .day], from: date)
                guard let year = day.year, let month = day.month, let day = day.day else { return }
                handlers.edit(field.id, .date(.day(year: year, month: month, day: day)))
            }
        }
    }

    private var chosenDay: Date {
        guard case .date(.day(let year, let month, let day)) = field.value else { return presentation.context.now }
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        return format.calendar.date(from: components) ?? presentation.context.now
    }

    /// The range on another day, at the same times.
    private func moved(_ range: ActionTimeRange, to day: Date) -> ActionTimeRange {
        let calendar = format.calendar
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: range.start), to: calendar.startOfDay(for: day)
        ).day
        guard let days, let start = calendar.date(byAdding: .day, value: days, to: range.start) else { return range }
        return ActionTimeRange(start: start, end: start.addingTimeInterval(range.end.timeIntervalSince(range.start)))
    }

    /// `part` names one of several buttons of a field for VoiceOver ("When, end time").
    private func button(
        _ text: String, part: ((String) -> String)? = nil, date: Date, components: DatePicker.Components = .date,
        set: @escaping @MainActor (Date) -> Void
    ) -> some View {
        let label = ActionCardPresentation.label(field)
        return ActionDateButton(
            text: text, label: part?(label) ?? label, date: date, components: components,
            format: format, isInvalid: isInvalid, set: set)
    }
}

private struct ActionDateButton: View {
    let text: String
    let label: String
    let date: Date
    let components: DatePicker.Components
    let format: ActionFormatting
    var isInvalid: Bool
    let set: @MainActor (Date) -> Void
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            ActionPopLabel(text: text, isInvalid: isInvalid)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: text))
        .popover(isPresented: $isOpen) {
            DatePicker(label, selection: Binding(get: { date }, set: { set($0) }), displayedComponents: components)
                .labelsHidden()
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
        .font(textSize.font(.caption1, weight: .medium))
    }
}

/// A quiet line with a symbol.
struct ActionFootnote: View {
    let symbol: String
    let text: String
    var tone: ActionTone = .neutral
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol)
                .foregroundStyle(tone == .attention ? LintelBrand.statusAttention : LintelBrand.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .foregroundStyle(LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(textSize.font(.caption1))
    }
}

/// A quiet button that reads as a link: underlined words with a target of 24 pt.
struct ActionLinkStyle: ButtonStyle {
    @Environment(\.lintelTextSize) private var textSize

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(textSize.font(.callout, weight: .medium))
            .underline()
            .foregroundStyle(LintelBrand.ink)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
    }
}
