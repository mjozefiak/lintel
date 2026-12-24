import Foundation
import LintelKit

/// The colour a state or notice may add to its words and symbol. The words always say it too.
enum ActionTone: Sendable, Equatable {
    case neutral
    case attention
    case error
    case ok
}

struct ActionStatus: Sendable, Equatable {
    var text: String
    var symbol: String
    var tone: ActionTone
}

struct ActionNotice: Sendable, Equatable, Identifiable {
    var id: String
    var symbol: String
    var title: String
    var text: String?
    var tone: ActionTone
}

struct ActionButton: Sendable, Equatable, Identifiable {
    enum ID: Sendable, Equatable, Hashable {
        case approve, openAsDraft, dismiss, tryAgain, openApp, copyText, connect, signIn, openSystemSettings
    }

    var id: ID
    var title: String
    var symbol: String?
    var isPrimary = false
    var isEnabled = true
}

/// What a card says, decided from the action and its context. Pure, so every state is tested without a view.
struct ActionCardPresentation: Sendable {
    let item: ActionItem
    let context: ActionCardContext

    init(_ item: ActionItem, _ context: ActionCardContext) {
        self.item = item
        self.context = context
    }

    // MARK: - Connector

    private var connector: String { item.connectorID.rawValue }
    var isReminders: Bool { connector.hasPrefix("reminders") }
    private var isJira: Bool { connector == "jira" }
    private var isLinear: Bool { connector == "linear" || connector == "mcp.linear" }
    private var isZapier: Bool { connector.hasPrefix("mcp.zapier") }

    var symbol: String {
        switch item.layout {
        case .zapierSuggestion: return "bolt"
        case .dynamic(_, replacesNative: false): return "bolt"
        default: break
        }
        switch item.kind {
        case .mail: return "envelope"
        case .event: return "calendar"
        case .task: return isReminders ? "checklist" : isLinear ? "powerplug" : "ticket"
        case .message: return "bubble.left"
        case .record: return "briefcase"
        default: return "bolt"
        }
    }

    var typeName: String {
        switch item.layout {
        case .zapierSuggestion, .dynamic(_, replacesNative: false): return ActionStrings.typeTool
        default: break
        }
        switch item.kind {
        case .mail: return ActionStrings.typeMail
        case .event: return ActionStrings.typeEvent
        case .task:
            if isReminders { return ActionStrings.typeReminders }
            if isJira { return ActionStrings.typeJira }
            return isLinear ? ActionStrings.typeLinear : ActionStrings.typeTask
        default: return ActionStrings.typeOther
        }
    }

    // MARK: - Fields

    func field(_ id: String) -> ActionField? {
        item.fields.first { $0.id.rawValue == id }
    }

    /// The value as one line of text; `nil` when there is nothing to show.
    func display(_ value: ActionValue) -> String? {
        let format = context.format
        let text: String
        switch value {
        case .text(let value), .longText(let value): text = value
        case .people(let people): text = people.map(\.name).joined(separator: ", ")
        case .date(.day(let year, let month, let day)): text = format.day(year: year, month: month, day: day)
        case .date(.dateTime(let date)): text = "\(format.day(date)), \(format.time(date))"
        case .timeRange(let range):
            text = "\(format.day(range.start)), \(format.time(range.start))–\(format.time(range.end))"
        case .choice(let choice): text = choice.title
        case .choices(let choices): text = choices.map(\.title).joined(separator: ", ")
        case .number(let number): text = format.number(number)
        case .toggle(let isOn): text = isOn ? ActionStrings.fieldOn : ActionStrings.fieldOff
        case .textList(let list): text = list.joined(separator: ", ")
        case .unsupported, .empty: return nil
        }
        return text.isEmpty ? nil : text
    }

    private func display(field id: String) -> String? {
        field(id).flatMap { display($0.value) }
    }

    static func label(_ field: ActionField) -> String {
        switch field.label {
        case .localized(let resource): String(localized: resource)
        case .verbatim(let text): text
        }
    }

    var guestCount: Int {
        guard item.kind == .event, case .people(let people)? = field("guests")?.value else { return 0 }
        return people.count
    }

    // MARK: - Header

    var status: ActionStatus {
        switch item.state {
        case .ready:
            if context.accessDenied { return attention(ActionStrings.statusNeedsAccess) }
            if context.missingFile != nil || context.recipientChoice.map({ $0.chosen == nil }) == true {
                return attention(ActionStrings.statusNeedsYou)
            }
            if case .assumed? = context.speakerReview { return attention(ActionStrings.statusNeedsYou) }
            return ActionStatus(text: ActionStrings.statusReady, symbol: "circle", tone: .neutral)
        case .needsYou:
            if context.accessDenied { return attention(ActionStrings.statusNeedsAccess) }
            return attention(ActionStrings.statusNeedsYou)
        case .holding, .running:
            let symbol = if case .holding = item.state { "clock" } else { "arrow.up.circle" }
            return ActionStatus(text: inFlightStatus, symbol: symbol, tone: .neutral)
        case .done:
            return ActionStatus(text: doneStatus, symbol: "checkmark.circle.fill", tone: .ok)
        case .dismissed:
            return ActionStatus(text: ActionStrings.statusDismissed, symbol: "minus.circle", tone: .neutral)
        case .failed(let failure):
            switch failure {
            case .notFound: return error(ActionStrings.statusNotAvailable)
            case .schemaChanged: return error(ActionStrings.statusChanged)
            case .unsupportedField: return attention(ActionStrings.statusCant)
            case .notConnected: return attention(ActionStrings.statusNotConnected)
            case .signInExpired: return attention(ActionStrings.statusSignIn)
            case .unknownOutcome: return error(ActionStrings.statusNotConfirmed)
            default: return error(ActionStrings.statusFailed)
            }
        case .unknownOutcome: return error(ActionStrings.statusNotConfirmed)
        case .notConnected: return attention(ActionStrings.statusNotConnected)
        case .signInExpired: return attention(ActionStrings.statusSignIn)
        }
    }

    private func attention(_ text: String) -> ActionStatus {
        ActionStatus(text: text, symbol: "exclamationmark.circle.fill", tone: .attention)
    }

    private func error(_ text: String) -> ActionStatus {
        ActionStatus(text: text, symbol: "exclamationmark.triangle.fill", tone: .error)
    }

    /// What happens to a card once it is approved.
    private enum InFlight { case send, create, add, run }

    private var inFlight: InFlight {
        if context.automationDestination != nil { return .send }
        switch item.layout {
        case .zapierSuggestion, .dynamic(_, replacesNative: false): return .run
        default: break
        }
        switch item.kind {
        case .mail, .message: return .send
        case .event: return .add
        case .task: return isReminders ? .add : .create
        case .tool: return .run
        default: return .create
        }
    }

    /// The word of a card that is counting down or running, every one of them here. While the countdown runs nothing
    /// has left the Mac, so the card says it is waiting (an assumption the owner has yet to confirm).
    private var inFlightStatus: String {
        let waits = if case .holding = item.state { true } else { false }
        return switch inFlight {
        case .send: waits ? ActionStrings.statusWaitingSend : ActionStrings.statusSending
        case .create: waits ? ActionStrings.statusWaitingCreate : ActionStrings.statusCreating
        case .add: waits ? ActionStrings.statusWaitingAdd : ActionStrings.statusAdding
        case .run: waits ? ActionStrings.statusWaitingRun : ActionStrings.statusRunning
        }
    }

    private var doneStatus: String {
        if context.automationDestination != nil { return ActionStrings.statusSent }
        switch item.layout {
        case .zapierSuggestion, .dynamic(_, replacesNative: false): return ActionStrings.statusDone
        default: break
        }
        switch item.kind {
        case .mail, .message: return ActionStrings.statusSent
        case .event: return ActionStrings.statusAdded
        case .task: return isReminders ? ActionStrings.statusAdded : ActionStrings.statusCreated
        default: return ActionStrings.statusDone
        }
    }

    /// The line under the title in a list of actions.
    var subline: String {
        if context.missingFile != nil { return ActionStrings.fileList }
        if let choice = context.recipientChoice, choice.chosen == nil { return ActionStrings.whichTitle(choice.name) }
        switch item.layout {
        case .zapierSuggestion(let app, _, _): return "Zapier · \(app)"
        case .dynamic(_, replacesNative: false): return context.appName
        default: break
        }
        switch item.kind {
        case .mail:
            let label = field("to").map(Self.label) ?? ""
            return "\(label): \(display(field: "to") ?? "—")"
        case .event:
            var parts: [String] = []
            if case .timeRange(let range)? = field("when")?.value {
                let format = context.format
                parts.append("\(format.day(range.start)), \(format.time(range.start))–\(format.time(range.end))")
            }
            if guestCount > 0 { parts.append(ActionStrings.rowGuests(guestCount)) }
            return parts.joined(separator: " · ")
        case .task:
            var parts = [context.appName]
            if isJira {
                let project = display(field: "project")?.components(separatedBy: " · ").first
                parts += [project, display(field: "assignee")].compactMap { $0 }
            } else if isReminders {
                parts += [display(field: "list"), display(field: "due")].compactMap { $0 }
            } else {
                parts += [display(field: "team")].compactMap { $0 }
            }
            return parts.joined(separator: " · ")
        default:
            return context.appName
        }
    }

    /// "Email, Email Ingrid a recap, ready": one row of the list for VoiceOver.
    var accessibilityRow: String {
        let edited = item.isEdited ? ", \(ActionStrings.edited)" : ""
        return "\(typeName), \(item.title), \(status.text)\(edited)"
    }

    // MARK: - Evidence

    /// "You:", "Ingrid Halvorsen:" or "You or Marek Lis:"; `nil` for a card the user made.
    var evidenceLabel: String? {
        guard let speaker = item.speaker else { return nil }
        switch speaker.role {
        case .`self`: return ActionStrings.evidenceYou
        case .other: return ActionStrings.evidenceSaid(speaker.name)
        case .unsure:
            if let chosen = speaker.candidates.first(where: { $0.id == speaker.chosenCandidateID }) {
                return chosen.isSelf ? ActionStrings.evidenceYou : ActionStrings.evidenceSaid(chosen.name)
            }
            let others = speaker.candidates.filter { !$0.isSelf }
            if speaker.candidates.contains(where: \.isSelf), let other = others.first {
                return ActionStrings.evidenceYouOr(other.name)
            }
            guard others.count > 1 else { return ActionStrings.evidenceSaid(speaker.name) }
            return ActionStrings.evidenceEitherOr(first: others[0].name, second: others[1].name)
        }
    }

    /// "Lintel isn't sure who said this" with its answers; `nil` once answered or for a speaker Lintel knows.
    var ownerQuestion: String? {
        // An assumed speaker has its own box, which asks in another way.
        guard context.speakerReview == nil, let speaker = item.speaker, speaker.role == .unsure,
            item.state != .dismissed
        else { return nil }
        let others = speaker.candidates.filter { !$0.isSelf }
        if speaker.candidates.contains(where: \.isSelf), let other = others.first {
            return ActionStrings.unsureTextYou(other.name)
        }
        guard others.count > 1 else { return nil }
        return ActionStrings.unsureText(first: others[0].name, second: others[1].name)
    }

    // MARK: - Notices

    /// What the card says above its form.
    var notices: [ActionNotice] {
        var notices: [ActionNotice] = []
        if let choice = context.recipientChoice, choice.chosen == nil {
            notices.append(
                ActionNotice(
                    id: "which", symbol: "person.2", title: ActionStrings.whichTitle(choice.name),
                    text: ActionStrings.whichText(choice.name), tone: .attention))
        }
        if let file = context.missingFile {
            notices.append(
                ActionNotice(
                    id: "file", symbol: "paperclip", title: ActionStrings.fileTitle(file), text: ActionStrings.fileText,
                    tone: .attention))
        }
        if case .dynamic(_, replacesNative: true) = item.layout {
            notices.append(
                ActionNotice(
                    id: "schema", symbol: "info.circle", title: ActionStrings.schemaTitle(context.appName),
                    text: ActionStrings.schemaText, tone: .neutral))
        }
        if case .zapierSuggestion(let app, let action, notYetEnabled: true) = item.layout {
            notices.append(
                ActionNotice(
                    id: "enable", symbol: "info.circle", title: ActionStrings.zapierNotOnTitle,
                    text: ActionStrings.zapierNotOnText(action: action, app: app), tone: .neutral))
        }
        if item.kind == .mail, let speaker = item.speaker, speaker.role == .other {
            notices.append(
                ActionNotice(
                    id: "guard", symbol: "shield", title: ActionStrings.guardTitle(speaker.name),
                    text: ActionStrings.guardText, tone: .attention))
        }
        if let state = stateNotice { notices.append(state) }
        return notices
    }

    /// The connection, sign-in, access or failure sentence of the card's state.
    private var stateNotice: ActionNotice? {
        if context.accessDenied {
            return ActionNotice(
                id: "access", symbol: "lock", title: ActionStrings.remindersDeniedTitle,
                text: ActionStrings.remindersDeniedText, tone: .attention)
        }
        switch item.state {
        case .notConnected: return notConnectedNotice
        case .signInExpired: return signInNotice
        case .unknownOutcome: return failureNotice(.unknownOutcome)
        case .failed(let failure): return failureNotice(failure)
        default: return nil
        }
    }

    private var notConnectedNotice: ActionNotice {
        ActionNotice(
            id: "notConnected", symbol: "powerplug", title: ActionStrings.errorNotConnected(context.appName),
            text: item.kind == .task ? ActionStrings.errorConnectToCreate : ActionStrings.errorConnectToSend,
            tone: .attention)
    }

    private var signInNotice: ActionNotice {
        ActionNotice(
            id: "signIn", symbol: "lock",
            title: ActionStrings.errorExpired(ActionAppName(name: context.account?.appName ?? context.appName).of),
            text: ActionStrings.errorSignInText, tone: .attention)
    }

    private func failureNotice(_ failure: ActionFailure) -> ActionNotice {
        let app = context.appName
        let named = ActionAppName(name: app)
        func failed(_ title: String, _ text: String) -> ActionNotice {
            ActionNotice(
                id: "failure", symbol: "exclamationmark.triangle.fill", title: ActionStrings.errorPrefix(title),
                text: text, tone: .error)
        }
        switch failure {
        case .offline:
            return failed(
                ActionStrings.errorOffline,
                item.kind == .mail ? ActionStrings.errorOfflineMail : ActionStrings.errorOfflineOther)
        case .notConnected: return notConnectedNotice
        case .signInExpired: return signInNotice
        case .forbidden:
            return failed(ActionStrings.errorForbidden(app), ActionStrings.errorForbiddenText(named.within))
        case .notFound:
            if item.kind == .tool {
                return failed(ActionStrings.errorToolGone(app), ActionStrings.errorToolGoneText(named.within))
            }
            return failed(ActionStrings.errorNotFound(app), ActionStrings.errorNotFoundText)
        case .rateLimited: return failed(ActionStrings.errorBusy(app), ActionStrings.errorBusyText)
        case .timeout: return failed(ActionStrings.errorTimeout(app), ActionStrings.errorTimeoutText)
        case .needsField(let id):
            let name = item.fields.first { $0.id == id }.map(Self.label) ?? id.rawValue
            return failed(
                ActionStrings.errorNeedsField(app: app, field: name.lowercased(with: context.format.locale)),
                ActionStrings.errorPickBelow)
        case .rejected: return failed(ActionStrings.errorRejected(app), ActionStrings.errorRejectedText)
        case .serverError: return failed(ActionStrings.errorServer(app), ActionStrings.errorServerText)
        case .schemaChanged:
            return failed(named.schemaChangedTitle, ActionStrings.errorSchemaChangedText)
        case .unsupportedField(let name):
            return ActionNotice(
                id: "failure", symbol: "lock", title: ActionStrings.errorUnsupportedTitle,
                text: ActionStrings.errorUnsupportedText(app: app, field: name, appAgain: named.within),
                tone: .attention)
        case .unknownOutcome:
            return ActionNotice(
                id: "failure", symbol: "exclamationmark.triangle.fill",
                title: ActionStrings.errorUnconfirmed(named.object), text: nil, tone: .error)
        case .unsupported:
            return failed(ActionStrings.errorCantDo(app), ActionStrings.errorCantDoText(named.within))
        }
    }

    // MARK: - Buttons

    var approveTitle: String {
        switch item.layout {
        case .zapierSuggestion(_, _, let notYetEnabled):
            return notYetEnabled
                ? ActionStrings.buttonEnableAndRun
                : ActionStrings.buttonRunIn(ActionAppName(name: "Zapier").within)
        case .dynamic(_, replacesNative: false):
            return ActionStrings.buttonRunIn(ActionAppName(name: isZapier ? "Zapier" : context.appName).within)
        default: break
        }
        switch item.kind {
        case .mail, .message: return ActionStrings.buttonSend
        case .event:
            guard guestCount > 0 else { return ActionStrings.buttonAddToCalendar }
            return context.hasCalendarAccount
                ? ActionStrings.buttonAddAndInvite(guestCount) : ActionStrings.buttonAddAndDraft
        case .task:
            if isJira { return ActionStrings.buttonCreateInJira }
            if isLinear { return ActionStrings.buttonCreateInLinear }
            if isReminders { return ActionStrings.buttonAddToReminders }
            return ActionStrings.buttonCreateIn(context.appName)
        case .record: return ActionStrings.buttonCreateIn(context.appName)
        default: return ActionStrings.buttonRunIn(ActionAppName(name: context.appName).within)
        }
    }

    /// No mail account: the email can only be opened as a draft.
    var isDraftOnly: Bool { item.kind == .mail && context.account == nil }

    var offersGoogle: Bool { isDraftOnly && context.missingFile == nil && context.canConnectGoogle }

    /// A field shows text that is not its value: no button may send the card.
    var blocksSending: Bool { !context.unreadableFields.isEmpty }

    var buttons: [ActionButton] {
        guard blocksSending else { return offeredButtons }
        return offeredButtons.map { button in
            var button = button
            if [.approve, .openAsDraft, .tryAgain].contains(button.id) { button.isEnabled = false }
            return button
        }
    }

    private var offeredButtons: [ActionButton] {
        let dismiss = ActionButton(id: .dismiss, title: ActionStrings.buttonDismiss)
        let draft = ActionButton(
            id: .openAsDraft, title: ActionStrings.buttonOpenAsDraft, symbol: "arrow.up.right.square")
        let copy = ActionButton(id: .copyText, title: ActionStrings.buttonCopyText, symbol: "doc.on.doc")
        let retry = ActionButton(id: .tryAgain, title: ActionStrings.buttonTryAgain)
        let open = ActionButton(
            id: .openApp, title: ActionStrings.buttonOpenApp(ActionAppName(name: context.appName).object),
            symbol: "arrow.up.right.square")
        func primary(_ button: ActionButton) -> ActionButton {
            var button = button
            button.isPrimary = true
            return button
        }
        if context.accessDenied {
            let settings = ActionButton(id: .openSystemSettings, title: ActionStrings.buttonOpenSystemSettings)
            return [primary(settings), copy, retry, dismiss]
        }
        switch item.state {
        case .ready, .needsYou:
            if isDraftOnly || context.missingFile != nil { return [primary(draft), dismiss] }
            let blocked = context.recipientChoice.map { $0.chosen == nil } ?? false
            var approve = ActionButton(id: .approve, title: approveTitle, isPrimary: true)
            if case .assumed? = context.speakerReview { approve.isEnabled = false }
            if blocked { approve.isEnabled = false }
            var other = draft
            other.isEnabled = !blocked
            return item.kind == .mail ? [approve, other, dismiss] : [approve, dismiss]
        case .failed(let failure):
            switch failure {
            case .unsupportedField, .notFound, .schemaChanged: return [primary(copy), open, dismiss]
            case .forbidden: return [primary(open), copy, dismiss]
            case .rejected: return [primary(retry), copy, dismiss]
            case .unsupported: return [primary(copy), dismiss]
            case .unknownOutcome: return [primary(open), retry, dismiss]
            case .notConnected: return [primary(connectButton), copy, dismiss]
            case .signInExpired: return [primary(signInButton), dismiss]
            case .offline, .rateLimited, .timeout, .needsField, .serverError: return [primary(retry), dismiss]
            }
        case .unknownOutcome: return [primary(open), retry, dismiss]
        case .notConnected: return [primary(connectButton), copy, dismiss]
        case .signInExpired: return [primary(signInButton), dismiss]
        case .holding, .running, .done, .dismissed: return []
        }
    }

    private var connectButton: ActionButton {
        ActionButton(
            id: .connect,
            title: ActionStrings.buttonConnect(ActionAppName(name: context.appName).object))
    }

    private var signInButton: ActionButton {
        ActionButton(id: .signIn, title: ActionStrings.buttonSignIn)
    }

    /// The webhooks the card can go to instead of its app; empty when it cannot be sent at all.
    var webhooks: [ActionAutomation] {
        switch item.state {
        case .ready, .needsYou: return isDraftOnly || context.accessDenied ? [] : context.automations
        case .failed(.unsupportedField), .failed(.notFound), .failed(.schemaChanged): return []
        case .failed: return context.automations
        default: return []
        }
    }

    // MARK: - How it is sent

    /// "Sends from …", or how the app gets it.
    var viaText: String {
        if context.missingFile != nil { return ActionStrings.fileVia }
        if isDraftOnly { return ActionStrings.viaDraftOnly }
        if item.kind == .mail, let account = context.account {
            return ActionStrings.viaSendsFrom(address: account.address, app: account.appName)
        }
        if guestCount > 0 && !context.hasCalendarAccount { return ActionStrings.viaIcsNoAccount }
        return String(localized: item.viaLine)
    }

    // MARK: - Hold

    var secondsLeft: Int {
        guard case .holding(let until) = item.state else { return 0 }
        return max(0, Int(until.timeIntervalSince(context.now).rounded(.up)))
    }

    var holdText: String {
        let seconds = secondsLeft
        if let destination = context.automationDestination {
            return ActionStrings.holdWebhook(name: destination, seconds: seconds)
        }
        switch item.layout {
        case .zapierSuggestion(_, _, notYetEnabled: true): return ActionStrings.holdEnabling(seconds)
        case .zapierSuggestion:
            return ActionStrings.holdRunning(app: ActionAppName(name: "Zapier").within, seconds: seconds)
        case .dynamic(_, replacesNative: false):
            return ActionStrings.holdRunning(app: ActionAppName(name: context.appName).within, seconds: seconds)
        default: break
        }
        switch item.kind {
        case .mail, .message: return ActionStrings.holdSending(seconds)
        case .event:
            guard guestCount > 0, context.hasCalendarAccount else { return ActionStrings.holdCalendar(seconds) }
            return guestCount == 1
                ? ActionStrings.holdInviteOne(seconds) : ActionStrings.holdInvite(count: guestCount, seconds: seconds)
        case .task:
            if isJira { return ActionStrings.holdJira(seconds) }
            if isLinear { return ActionStrings.holdLinear(seconds) }
            return ActionStrings.holdCreating(app: context.appName, seconds: seconds)
        default: return ActionStrings.holdRunning(app: ActionAppName(name: context.appName).within, seconds: seconds)
        }
    }

    // MARK: - Hover card

    /// The few lines of a card under a task of the notes.
    var keyLines: (lines: [(label: String, value: String)], preview: String?) {
        let ids: [String]
        let previewID: String?
        switch item.kind {
        case .mail: (ids, previewID) = (["to", "subject"], "body")
        case .event: (ids, previewID) = (["when", "guests"], nil)
        case .task:
            if isJira {
                (ids, previewID) = (["project", "assignee", "due"], "summary")
            } else if isReminders {
                (ids, previewID) = (["list", "due"], "title")
            } else {
                (ids, previewID) = (["team", "priority"], "summary")
            }
        default: (ids, previewID) = ([], nil)
        }
        var fields = ids.compactMap(field)
        if fields.isEmpty {
            fields = Array(item.fields.filter { $0.type != .longText && display($0.value) != nil }.prefix(2))
        }
        let lines = fields.map { (label: Self.label($0), value: display($0.value) ?? "—") }
        var preview = previewID.flatMap(display(field:))
        // A mail's greeting says nothing: the line after it does.
        if item.kind == .mail, let body = preview {
            let lines = body.split(separator: "\n").map(String.init)
            preview = lines.count > 1 ? lines[1] : lines.first
        }
        return (lines, preview)
    }
}
