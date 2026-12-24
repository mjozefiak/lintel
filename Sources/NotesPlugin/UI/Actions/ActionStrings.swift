import Foundation

/// The words of the post-meeting actions screens (keys `actions.` of the String Catalog). Titles, quotes, field
/// labels, via lines and receipts come from the action's source, not from here.
enum ActionStrings {
    static var tabTitle: String {
        String(
            localized: "actions.tab.title",
            defaultValue: "Actions",
            comment: "Actions: the tab, the sidebar row and the inbox title")
    }
    static func headerCount(_ count: Int) -> String {
        String(
            localized: "actions.header.count",
            defaultValue: "\(count) actions",
            comment: "Post-meeting actions")
    }
    static func headerNeedsYou(_ count: Int) -> String {
        String(
            localized: "actions.header.needsYou",
            defaultValue: "\(count) need you",
            comment: "Post-meeting actions")
    }
    static var headerSub: String {
        String(
            localized: "actions.header.sub",
            defaultValue: "Check each one, then approve it.",
            comment: "Post-meeting actions")
    }
    static var allDoneTitle: String {
        String(
            localized: "actions.allDone.title",
            defaultValue: "All done",
            comment: "Post-meeting actions")
    }
    static func allDoneSub(done: Int, dismissed: Int) -> String {
        String(
            localized: "actions.allDone.sub",
            defaultValue: "\(done) done, \(dismissed) dismissed. Changes in Lintel don’t change what was sent.",
            comment: "Post-meeting actions")
    }
    static var trust: String {
        String(
            localized: "actions.trust",
            defaultValue: "Nothing is sent, booked or created until you click.",
            comment: "Post-meeting actions")
    }
    static var missingTitle: String {
        String(
            localized: "actions.missing.title",
            defaultValue: "Some tasks may be missing",
            comment: "Post-meeting actions")
    }
    static var missingIdle: String {
        String(
            localized: "actions.missing.idle",
            defaultValue: "The answer was cut off, so Lintel may have missed tasks. The tasks below are complete.",
            comment: "Post-meeting actions")
    }
    static var missingSearching: String {
        String(
            localized: "actions.missing.searching",
            defaultValue: "Searching again…",
            comment: "Post-meeting actions")
    }
    static var missingFailed: String {
        String(
            localized: "actions.missing.failed",
            defaultValue:
                "Searching again found nothing more. The answer was cut off again. Check Notes for tasks Lintel didn’t turn into actions.",
            comment: "Post-meeting actions")
    }
    static var missingKeep: String {
        String(
            localized: "actions.missing.keep",
            defaultValue: "Cards you edited or approved stay as they are.",
            comment: "Post-meeting actions")
    }
    static var missingSearchAgain: String {
        String(
            localized: "actions.missing.searchAgain",
            defaultValue: "Search Again",
            comment: "Post-meeting actions")
    }
    static var statusReady: String {
        String(
            localized: "actions.status.ready",
            defaultValue: "Ready",
            comment: "Actions: the state of one card")
    }
    static var statusNeedsYou: String {
        String(
            localized: "actions.status.needsYou",
            defaultValue: "Needs you",
            comment: "Actions: the state of one card")
    }
    static var statusSending: String {
        String(
            localized: "actions.status.sending",
            defaultValue: "Sending…",
            comment: "Actions: the state of one card")
    }
    static var statusCreating: String {
        String(
            localized: "actions.status.creating",
            defaultValue: "Creating…",
            comment: "Actions: the state of one card")
    }
    static var statusDismissed: String {
        String(
            localized: "actions.status.dismissed",
            defaultValue: "Dismissed",
            comment: "Actions: the state of one card")
    }
    static var statusFailed: String {
        String(
            localized: "actions.status.failed",
            defaultValue: "Didn’t go through",
            comment: "Actions: the state of one card")
    }
    static var statusNotConnected: String {
        String(
            localized: "actions.status.notConnected",
            defaultValue: "Not connected",
            comment: "Actions: the state of one card")
    }
    static var statusSignIn: String {
        String(
            localized: "actions.status.signIn",
            defaultValue: "Sign in again",
            comment: "Actions: the state of one card")
    }
    static var statusNotConfirmed: String {
        String(
            localized: "actions.status.notConfirmed",
            defaultValue: "Not confirmed",
            comment: "Actions: the state of one card")
    }
    static var statusChanged: String {
        String(
            localized: "actions.status.changed",
            defaultValue: "Changed",
            comment: "Actions: the state of one card")
    }
    static var statusCant: String {
        String(
            localized: "actions.status.cant",
            defaultValue: "Can’t be approved",
            comment: "Actions: the state of one card")
    }
    static var statusNotAvailable: String {
        String(
            localized: "actions.status.notAvailable",
            defaultValue: "Not available",
            comment: "Actions: the state of one card")
    }
    static var statusNeedsAccess: String {
        String(
            localized: "actions.status.needsAccess",
            defaultValue: "Needs access",
            comment: "Actions: the state of one card")
    }
    static var statusSent: String {
        String(
            localized: "actions.status.sent",
            defaultValue: "Sent",
            comment: "Actions: the state of one card")
    }
    static var statusAdded: String {
        String(
            localized: "actions.status.added",
            defaultValue: "Added",
            comment: "Actions: the state of one card")
    }
    static var statusCreated: String {
        String(
            localized: "actions.status.created",
            defaultValue: "Created",
            comment: "Actions: the state of one card")
    }
    static var statusDone: String {
        String(
            localized: "actions.status.done",
            defaultValue: "Done",
            comment: "Actions: the state of one card")
    }
    static var statusAdding: String {
        String(
            localized: "actions.status.adding",
            defaultValue: "Adding…",
            comment: "Actions: the state of one card")
    }
    static var statusRunning: String {
        String(
            localized: "actions.status.running",
            defaultValue: "Running…",
            comment: "Actions: the state of one card")
    }
    static var statusWaitingSend: String {
        String(
            localized: "actions.status.waitingSend",
            defaultValue: "Waiting to send",
            comment: "Actions: the state of one card while the countdown runs; nothing has left the Mac yet")
    }
    static var statusWaitingCreate: String {
        String(
            localized: "actions.status.waitingCreate",
            defaultValue: "Waiting to create",
            comment: "Actions: the state of one card while the countdown runs; nothing has left the Mac yet")
    }
    static var statusWaitingAdd: String {
        String(
            localized: "actions.status.waitingAdd",
            defaultValue: "Waiting to add",
            comment: "Actions: the state of one card while the countdown runs; nothing has left the Mac yet")
    }
    static var statusWaitingRun: String {
        String(
            localized: "actions.status.waitingRun",
            defaultValue: "Waiting to run",
            comment: "Actions: the state of one card while the countdown runs; nothing has left the Mac yet")
    }
    static var appJiraObject: String {
        String(
            localized: "actions.app.jira.object",
            defaultValue: "Jira",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static var appJiraOf: String {
        String(
            localized: "actions.app.jira.of",
            defaultValue: "Jira",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static var appJiraWithin: String {
        String(
            localized: "actions.app.jira.within",
            defaultValue: "in Jira",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static var appZapierObject: String {
        String(
            localized: "actions.app.zapier.object",
            defaultValue: "Zapier",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static var appZapierOf: String {
        String(
            localized: "actions.app.zapier.of",
            defaultValue: "Zapier",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static var appZapierWithin: String {
        String(
            localized: "actions.app.zapier.within",
            defaultValue: "in Zapier",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static var appGoogleWithin: String {
        String(
            localized: "actions.app.google.within",
            defaultValue: "in Google",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static func appOtherObject(_ app: String) -> String {
        String(
            localized: "actions.app.other.object",
            defaultValue: "\(app)",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static func appOtherOf(_ app: String) -> String {
        String(
            localized: "actions.app.other.of",
            defaultValue: "\(app)",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static func appOtherWithin(_ app: String) -> String {
        String(
            localized: "actions.app.other.within",
            defaultValue: "in \(app)",
            comment: "Actions: an app name in the form a sentence needs")
    }
    static var errorSchemaChangedJira: String {
        String(
            localized: "actions.error.schemaChangedJira",
            defaultValue: "This Jira action changed",
            comment: "Post-meeting actions")
    }
    static var errorSchemaChangedZapier: String {
        String(
            localized: "actions.error.schemaChangedZapier",
            defaultValue: "This Zapier action changed",
            comment: "Post-meeting actions")
    }
    static var edited: String {
        String(
            localized: "actions.edited",
            defaultValue: "Edited",
            comment: "Actions: the user changed the card")
    }
    static var typeMail: String {
        String(
            localized: "actions.type.mail",
            defaultValue: "Email",
            comment: "Actions: the kind of one card")
    }
    static var typeEvent: String {
        String(
            localized: "actions.type.event",
            defaultValue: "Calendar",
            comment: "Actions: the kind of one card")
    }
    static var typeJira: String {
        String(
            localized: "actions.type.jira",
            defaultValue: "Jira ticket",
            comment: "Actions: the kind of one card")
    }
    static var typeLinear: String {
        String(
            localized: "actions.type.linear",
            defaultValue: "Linear issue",
            comment: "Actions: the kind of one card")
    }
    static var typeReminders: String {
        String(
            localized: "actions.type.reminders",
            defaultValue: "Apple Reminders",
            comment: "Actions: the kind of one card")
    }
    static var typeTool: String {
        String(
            localized: "actions.type.tool",
            defaultValue: "Zapier or Make action",
            comment: "Actions: the kind of one card")
    }
    static var typeTask: String {
        String(
            localized: "actions.type.task",
            defaultValue: "Task",
            comment: "Actions: the kind of one card")
    }
    static var typeOther: String {
        String(
            localized: "actions.type.other",
            defaultValue: "Action",
            comment: "Actions: the kind of one card")
    }
    static var evidenceYou: String {
        String(
            localized: "actions.evidence.you",
            defaultValue: "You:",
            comment: "Actions: who said the quote")
    }
    static func evidenceSaid(_ name: String) -> String {
        String(
            localized: "actions.evidence.said",
            defaultValue: "\(name):",
            comment: "Actions: who said the quote")
    }
    static func evidenceYouOr(_ name: String) -> String {
        String(
            localized: "actions.evidence.youOr",
            defaultValue: "You or \(name):",
            comment: "Post-meeting actions")
    }
    static func evidenceEitherOr(first: String, second: String) -> String {
        String(
            localized: "actions.evidence.eitherOr",
            defaultValue: "\(first) or \(second):",
            comment: "Post-meeting actions")
    }
    static func evidenceQuote(_ text: String) -> String {
        String(
            localized: "actions.evidence.quote",
            defaultValue: "“\(text)”",
            comment: "Actions: the quoted sentence")
    }
    static var evidenceShowInTranscript: String {
        String(
            localized: "actions.evidence.showInTranscript",
            defaultValue: "Show in Transcript",
            comment: "Post-meeting actions")
    }
    static func guardTitle(_ name: String) -> String {
        String(
            localized: "actions.guard.title",
            defaultValue: "\(name) asked for this",
            comment: "Post-meeting actions")
    }
    static var guardText: String {
        String(
            localized: "actions.guard.text",
            defaultValue:
                "Lintel doesn’t copy addresses or links from other people’s words. Check who should get this email.",
            comment: "Post-meeting actions")
    }
    static var unsureTitle: String {
        String(
            localized: "actions.unsure.title",
            defaultValue: "Lintel isn’t sure who said this",
            comment: "Post-meeting actions")
    }
    static func unsureTextYou(_ name: String) -> String {
        String(
            localized: "actions.unsure.textYou",
            defaultValue: "You and \(name) were on the same microphone. Who will do it?",
            comment: "Post-meeting actions")
    }
    static func unsureText(first: String, second: String) -> String {
        String(
            localized: "actions.unsure.text",
            defaultValue: "\(first) and \(second) were on the same microphone. Who will do it?",
            comment: "Post-meeting actions")
    }
    static var unsureYou: String {
        String(
            localized: "actions.unsure.you",
            defaultValue: "You",
            comment: "Actions: the answer 'I will do it'")
    }
    static var unsureNotTask: String {
        String(
            localized: "actions.unsure.notTask",
            defaultValue: "No one, dismiss",
            comment: "Post-meeting actions")
    }
    static var unsureNeedWho: String {
        String(
            localized: "actions.unsure.needWho",
            defaultValue: "Choose who will do it.",
            comment: "Post-meeting actions")
    }
    static var ownerAssumedTitle: String {
        String(
            localized: "actions.owner.assumedTitle",
            defaultValue: "Lintel couldn’t tell who said this",
            comment: "Post-meeting actions")
    }
    static var ownerAssumedText: String {
        String(
            localized: "actions.owner.assumedText",
            defaultValue: "Two people shared one microphone, so it isn’t clear who promised it. Lintel assumed you.",
            comment: "Post-meeting actions")
    }
    static func ownerUsed(_ name: String) -> String {
        String(
            localized: "actions.owner.used",
            defaultValue: "Lintel used: \(name) (you) as the assignee",
            comment: "Post-meeting actions")
    }
    static var ownerConfirm: String {
        String(
            localized: "actions.owner.confirm",
            defaultValue: "Confirm it, or change the assignee below. You can approve after that.",
            comment: "Post-meeting actions")
    }
    static var ownerAllRight: String {
        String(
            localized: "actions.owner.allRight",
            defaultValue: "Everything is right",
            comment: "Post-meeting actions")
    }
    static var ownerConfirmed: String {
        String(
            localized: "actions.owner.confirmed",
            defaultValue: "Confirmed and saved. Lintel keeps this answer.",
            comment: "Post-meeting actions")
    }
    static func whichTitle(_ name: String) -> String {
        String(
            localized: "actions.which.title",
            defaultValue: "Which \(name)?",
            comment: "Post-meeting actions")
    }
    static func whichText(_ name: String) -> String {
        String(
            localized: "actions.which.text",
            defaultValue:
                "The invite has two guests called \(name). Choose one. Send and Open as Draft stay off until you do.",
            comment: "Post-meeting actions")
    }
    static func whichChosen(name: String, address: String) -> String {
        String(
            localized: "actions.which.chosen",
            defaultValue: "You chose \(name) · \(address).",
            comment: "Post-meeting actions")
    }
    static var fileList: String {
        String(
            localized: "actions.file.list",
            defaultValue: "Add a file",
            comment: "Post-meeting actions")
    }
    static func fileTitle(_ name: String) -> String {
        String(
            localized: "actions.file.title",
            defaultValue: "Add a file: \(name)",
            comment: "Post-meeting actions")
    }
    static var fileText: String {
        String(
            localized: "actions.file.text",
            defaultValue: "Lintel doesn’t add attachments. Open the draft and add the file yourself.",
            comment: "Post-meeting actions")
    }
    static var fileVia: String {
        String(
            localized: "actions.file.via",
            defaultValue: "Opens as a draft in your mail app. Nothing is sent.",
            comment: "Post-meeting actions")
    }
    static var remindersDeniedTitle: String {
        String(
            localized: "actions.reminders.deniedTitle",
            defaultValue: "Reminders access is off",
            comment: "Post-meeting actions")
    }
    static var remindersDeniedText: String {
        String(
            localized: "actions.reminders.deniedText",
            defaultValue:
                "Lintel can’t add to Reminders until you allow it in System Settings → Privacy & Security → Reminders. Your task stays here.",
            comment: "Post-meeting actions")
    }
    static var suggestionChip: String {
        String(
            localized: "actions.suggestion.chip",
            defaultValue: "Lintel’s suggestion",
            comment: "Actions: a value Lintel proposed")
    }
    static var fieldAddRecipient: String {
        String(
            localized: "actions.field.addRecipient",
            defaultValue: "Add a recipient",
            comment: "Post-meeting actions")
    }
    static var fieldAddGuest: String {
        String(
            localized: "actions.field.addGuest",
            defaultValue: "Add a guest",
            comment: "Post-meeting actions")
    }
    static var fieldAdd: String {
        String(
            localized: "actions.field.add",
            defaultValue: "Add",
            comment: "Post-meeting actions")
    }
    static var fieldChoose: String {
        String(
            localized: "actions.field.choose",
            defaultValue: "Choose…",
            comment: "Post-meeting actions")
    }
    static var fieldChooseDate: String {
        String(
            localized: "actions.field.chooseDate",
            defaultValue: "Choose a date",
            comment: "Post-meeting actions")
    }
    static var fieldUnassigned: String {
        String(
            localized: "actions.field.unassigned",
            defaultValue: "Unassigned",
            comment: "Post-meeting actions")
    }
    static func fieldRemove(_ name: String) -> String {
        String(
            localized: "actions.field.remove",
            defaultValue: "Remove \(name)",
            comment: "Post-meeting actions")
    }
    static var fieldRequired: String {
        String(
            localized: "actions.field.required",
            defaultValue: "Required",
            comment: "Post-meeting actions")
    }
    static var fieldLegend: String {
        String(
            localized: "actions.field.legend",
            defaultValue: "* Required",
            comment: "Post-meeting actions")
    }
    static var fieldNeedTo: String {
        String(
            localized: "actions.field.needTo",
            defaultValue: "Add who gets this email.",
            comment: "Post-meeting actions")
    }
    static func fieldUpTo(_ count: Int) -> String {
        String(
            localized: "actions.field.upTo",
            defaultValue: "Up to \(count)",
            comment: "Post-meeting actions")
    }
    static var fieldOn: String {
        String(
            localized: "actions.field.on",
            defaultValue: "On",
            comment: "Post-meeting actions")
    }
    static var fieldOff: String {
        String(
            localized: "actions.field.off",
            defaultValue: "Off",
            comment: "Post-meeting actions")
    }
    static var fieldFixed: String {
        String(
            localized: "actions.field.fixed",
            defaultValue: "Fixed by the action. Sent as it is.",
            comment: "Post-meeting actions")
    }
    static var fieldCantEdit: String {
        String(
            localized: "actions.field.cantEdit",
            defaultValue: "Lintel can’t edit this field",
            comment: "Post-meeting actions")
    }
    static func fieldVendorAI(_ app: String) -> String {
        String(
            localized: "actions.field.vendorAI",
            defaultValue:
                "\(app)’s AI reads this and decides what happens. Lintel can’t show the result before it runs.",
            comment: "Post-meeting actions")
    }
    static func fieldFillIn(_ fields: String) -> String {
        String(
            localized: "actions.field.fillIn",
            defaultValue: "Fill in: \(fields).",
            comment: "Post-meeting actions")
    }
    static var fieldNotANumber: String {
        String(
            localized: "actions.field.notANumber",
            defaultValue: "This isn’t a number.",
            comment: "Post-meeting actions")
    }
    static func a11yAddTo(placeholder: String, field: String) -> String {
        String(
            localized: "actions.a11y.addTo",
            defaultValue: "\(placeholder), \(field)",
            comment: "Actions: VoiceOver, what one control of a field is")
    }
    static func a11yDate(_ field: String) -> String {
        String(
            localized: "actions.a11y.date",
            defaultValue: "\(field), date",
            comment: "Actions: VoiceOver, what one control of a field is")
    }
    static func a11yTime(_ field: String) -> String {
        String(
            localized: "actions.a11y.time",
            defaultValue: "\(field), time",
            comment: "Actions: VoiceOver, what one control of a field is")
    }
    static func a11yStartTime(_ field: String) -> String {
        String(
            localized: "actions.a11y.startTime",
            defaultValue: "\(field), start time",
            comment: "Actions: VoiceOver, what one control of a field is")
    }
    static func a11yEndTime(_ field: String) -> String {
        String(
            localized: "actions.a11y.endTime",
            defaultValue: "\(field), end time",
            comment: "Actions: VoiceOver, what one control of a field is")
    }
    static func fieldShowMore(_ count: Int) -> String {
        String(
            localized: "actions.field.showMore",
            defaultValue: "Show \(count) more fields",
            comment: "Post-meeting actions")
    }
    static var fieldShowFewer: String {
        String(
            localized: "actions.field.showFewer",
            defaultValue: "Show fewer fields",
            comment: "Post-meeting actions")
    }
    static func fieldUnsupportedOne(_ names: String) -> String {
        String(
            localized: "actions.field.unsupportedOne",
            defaultValue: "1 field can’t be edited here and won’t be sent: \(names).",
            comment: "Post-meeting actions")
    }
    static func fieldUnsupportedMany(count: Int, names: String) -> String {
        String(
            localized: "actions.field.unsupportedMany",
            defaultValue: "\(count) fields can’t be edited here and won’t be sent: \(names).",
            comment: "Post-meeting actions")
    }
    static var buttonSend: String {
        String(
            localized: "actions.button.send",
            defaultValue: "Send",
            comment: "Post-meeting actions")
    }
    static var buttonOpenAsDraft: String {
        String(
            localized: "actions.button.openAsDraft",
            defaultValue: "Open as Draft",
            comment: "Post-meeting actions")
    }
    static var buttonAddToCalendar: String {
        String(
            localized: "actions.button.addToCalendar",
            defaultValue: "Add to Calendar",
            comment: "Post-meeting actions")
    }
    static func buttonAddAndInvite(_ count: Int) -> String {
        String(
            localized: "actions.button.addAndInvite",
            defaultValue: "Add and Invite \(count) People",
            comment: "Post-meeting actions")
    }
    static var buttonAddAndDraft: String {
        String(
            localized: "actions.button.addAndDraft",
            defaultValue: "Add and Draft Invitation",
            comment: "Post-meeting actions")
    }
    static var buttonCreateInJira: String {
        String(
            localized: "actions.button.createInJira",
            defaultValue: "Create in Jira",
            comment: "Post-meeting actions")
    }
    static var buttonCreateInLinear: String {
        String(
            localized: "actions.button.createInLinear",
            defaultValue: "Create in Linear",
            comment: "Post-meeting actions")
    }
    static func buttonCreateIn(_ app: String) -> String {
        String(
            localized: "actions.button.createIn",
            defaultValue: "Create in \(app)",
            comment: "Post-meeting actions")
    }
    static var buttonAddToReminders: String {
        String(
            localized: "actions.button.addToReminders",
            defaultValue: "Add to Reminders",
            comment: "Post-meeting actions")
    }
    static func buttonRunIn(_ app: String) -> String {
        String(
            localized: "actions.button.runIn",
            defaultValue: "Run \(app)",
            comment: "Post-meeting actions")
    }
    static var buttonEnableAndRun: String {
        String(
            localized: "actions.button.enableAndRun",
            defaultValue: "Enable and Run in Zapier",
            comment: "Post-meeting actions")
    }
    static var buttonDismiss: String {
        String(
            localized: "actions.button.dismiss",
            defaultValue: "Dismiss",
            comment: "Post-meeting actions")
    }
    static var buttonRestore: String {
        String(
            localized: "actions.button.restore",
            defaultValue: "Restore",
            comment: "Post-meeting actions")
    }
    static var buttonTryAgain: String {
        String(
            localized: "actions.button.tryAgain",
            defaultValue: "Try Again",
            comment: "Post-meeting actions")
    }
    static var buttonUndo: String {
        String(
            localized: "actions.button.undo",
            defaultValue: "Undo",
            comment: "Post-meeting actions")
    }
    static var buttonCopyText: String {
        String(
            localized: "actions.button.copyText",
            defaultValue: "Copy Text",
            comment: "Post-meeting actions")
    }
    static func buttonOpenApp(_ app: String) -> String {
        String(
            localized: "actions.button.openApp",
            defaultValue: "Open \(app)",
            comment: "Post-meeting actions")
    }
    static func buttonConnect(_ app: String) -> String {
        String(
            localized: "actions.button.connect",
            defaultValue: "Connect \(app)…",
            comment: "Post-meeting actions")
    }
    static var buttonSignIn: String {
        String(
            localized: "actions.button.signIn",
            defaultValue: "Sign In Again",
            comment: "Post-meeting actions")
    }
    static func buttonSendTo(_ name: String) -> String {
        String(
            localized: "actions.button.sendTo",
            defaultValue: "Send to \(name)…",
            comment: "Post-meeting actions")
    }
    static var buttonSendToMenu: String {
        String(
            localized: "actions.button.sendToMenu",
            defaultValue: "Send to…",
            comment: "Post-meeting actions")
    }
    static var buttonShowInActions: String {
        String(
            localized: "actions.button.showInActions",
            defaultValue: "Show in Actions",
            comment: "Post-meeting actions")
    }
    static var buttonShowNotes: String {
        String(
            localized: "actions.button.showNotes",
            defaultValue: "Show Notes",
            comment: "Post-meeting actions")
    }
    static var buttonOpenSettings: String {
        String(
            localized: "actions.button.openSettings",
            defaultValue: "Open Settings",
            comment: "Post-meeting actions")
    }
    static var buttonOpenSystemSettings: String {
        String(
            localized: "actions.button.openSystemSettings",
            defaultValue: "Open System Settings",
            comment: "Post-meeting actions")
    }
    static var keysApprove: String {
        String(
            localized: "actions.keys.approve",
            defaultValue: "approve",
            comment: "Actions: after the key hint ⌘↩")
    }
    static var keysDismiss: String {
        String(
            localized: "actions.keys.dismiss",
            defaultValue: "dismiss",
            comment: "Actions: after the key hint ⌘⌫")
    }
    static var webhookNote: String {
        String(
            localized: "actions.webhook.note",
            defaultValue:
                "Sends the fields above, the meeting’s title and date, and the quote and speaker. Not the transcript, not the notes.",
            comment: "Post-meeting actions")
    }
    static var viaDraftOnly: String {
        String(
            localized: "actions.via.draftOnly",
            defaultValue: "No mail account is connected, so this opens as a draft in your mail app.",
            comment: "Post-meeting actions")
    }
    static var viaConnectGoogle: String {
        String(
            localized: "actions.via.connectGoogle",
            defaultValue: "Connect Google",
            comment: "Post-meeting actions")
    }
    static func viaSendsFrom(address: String, app: String) -> String {
        String(
            localized: "actions.via.sendsFrom",
            defaultValue: "Sends from \(address) (\(app)).",
            comment: "Post-meeting actions")
    }
    static var viaSendsFromLabel: String {
        String(
            localized: "actions.via.sendsFromLabel",
            defaultValue: "Sends from",
            comment: "Post-meeting actions")
    }
    static var viaIcsNoAccount: String {
        String(
            localized: "actions.via.icsNoAccount",
            defaultValue:
                "No Google account: the event goes to Calendar on this Mac and the invitation opens as an email draft with an .ics file. Replies won’t update the event.",
            comment: "Post-meeting actions")
    }
    static func errorPrefix(_ reason: String) -> String {
        String(
            localized: "actions.error.prefix",
            defaultValue: "Didn’t go through · \(reason)",
            comment: "Post-meeting actions")
    }
    static var errorOffline: String {
        String(
            localized: "actions.error.offline",
            defaultValue: "No internet connection",
            comment: "Post-meeting actions")
    }
    static var errorOfflineMail: String {
        String(
            localized: "actions.error.offlineMail",
            defaultValue: "The email is kept here. Send it when you’re back online.",
            comment: "Post-meeting actions")
    }
    static var errorOfflineOther: String {
        String(
            localized: "actions.error.offlineOther",
            defaultValue: "The draft is kept here. Try again when you’re back online.",
            comment: "Post-meeting actions")
    }
    static func errorNeedsField(app: String, field: String) -> String {
        String(
            localized: "actions.error.needsField",
            defaultValue: "\(app) needs a \(field) for this project",
            comment: "Post-meeting actions")
    }
    static var errorPickBelow: String {
        String(
            localized: "actions.error.pickBelow",
            defaultValue: "Pick one below and try again.",
            comment: "Post-meeting actions")
    }
    static func errorNotConnected(_ app: String) -> String {
        String(
            localized: "actions.error.notConnected",
            defaultValue: "\(app) isn’t connected",
            comment: "Post-meeting actions")
    }
    static var errorConnectToCreate: String {
        String(
            localized: "actions.error.connectToCreate",
            defaultValue: "Connect it to create this ticket. The draft stays here.",
            comment: "Post-meeting actions")
    }
    static var errorConnectToSend: String {
        String(
            localized: "actions.error.connectToSend",
            defaultValue: "Connect it to send this. The draft stays here.",
            comment: "Post-meeting actions")
    }
    static func errorExpired(_ app: String) -> String {
        String(
            localized: "actions.error.expired",
            defaultValue: "Your \(app) sign-in expired",
            comment: "Post-meeting actions")
    }
    static var errorSignInText: String {
        String(
            localized: "actions.error.signInText",
            defaultValue: "Sign in again to send this. Nothing was sent.",
            comment: "Post-meeting actions")
    }
    static func errorTimeout(_ app: String) -> String {
        String(
            localized: "actions.error.timeout",
            defaultValue: "\(app) didn’t answer in time",
            comment: "Post-meeting actions")
    }
    static var errorTimeoutText: String {
        String(
            localized: "actions.error.timeoutText",
            defaultValue: "The draft is kept here. Try again in a moment.",
            comment: "Post-meeting actions")
    }
    static func errorServer(_ app: String) -> String {
        String(
            localized: "actions.error.server",
            defaultValue: "\(app) had a problem",
            comment: "Post-meeting actions")
    }
    static var errorServerText: String {
        String(
            localized: "actions.error.serverText",
            defaultValue: "It’s on their side. The draft is kept here. Try again later.",
            comment: "Post-meeting actions")
    }
    static func errorForbidden(_ app: String) -> String {
        String(
            localized: "actions.error.forbidden",
            defaultValue: "\(app) says you don’t have permission",
            comment: "Post-meeting actions")
    }
    static func errorForbiddenText(_ app: String) -> String {
        String(
            localized: "actions.error.forbiddenText",
            defaultValue: "Check your access \(app), or copy the text and do it there.",
            comment: "Post-meeting actions")
    }
    static func errorRejected(_ app: String) -> String {
        String(
            localized: "actions.error.rejected",
            defaultValue: "\(app) didn’t accept this",
            comment: "Post-meeting actions")
    }
    static var errorRejectedText: String {
        String(
            localized: "actions.error.rejectedText",
            defaultValue: "Check the fields below and try again.",
            comment: "Post-meeting actions")
    }
    static func errorToolGone(_ app: String) -> String {
        String(
            localized: "actions.error.toolGone",
            defaultValue: "\(app) no longer has this action",
            comment: "Post-meeting actions")
    }
    static func errorToolGoneText(_ app: String) -> String {
        String(
            localized: "actions.error.toolGoneText",
            defaultValue: "It may have been renamed or turned off \(app). Nothing was sent.",
            comment: "Post-meeting actions")
    }
    static func errorNotFound(_ app: String) -> String {
        String(
            localized: "actions.error.notFound",
            defaultValue: "\(app) can’t find this",
            comment: "Post-meeting actions")
    }
    static var errorNotFoundText: String {
        String(
            localized: "actions.error.notFoundText",
            defaultValue: "The project, channel or person may have been deleted or renamed. Nothing was sent.",
            comment: "Post-meeting actions")
    }
    static func errorBusy(_ app: String) -> String {
        String(
            localized: "actions.error.busy",
            defaultValue: "\(app) is busy",
            comment: "Post-meeting actions")
    }
    static var errorBusyText: String {
        String(
            localized: "actions.error.busyText",
            defaultValue: "Too many requests right now. Try again in a minute.",
            comment: "Post-meeting actions")
    }
    static func errorSchemaChanged(_ app: String) -> String {
        String(
            localized: "actions.error.schemaChanged",
            defaultValue: "This \(app) action changed",
            comment: "Post-meeting actions")
    }
    static var errorSchemaChangedText: String {
        String(
            localized: "actions.error.schemaChangedText",
            defaultValue: "Its fields are different from when Lintel prepared this. Nothing was sent.",
            comment: "Post-meeting actions")
    }
    static var errorUnsupportedTitle: String {
        String(
            localized: "actions.error.unsupportedTitle",
            defaultValue: "This action needs a field Lintel can’t fill in",
            comment: "Post-meeting actions")
    }
    static func errorUnsupportedText(app: String, field: String, appAgain: String) -> String {
        String(
            localized: "actions.error.unsupportedText",
            defaultValue: "\(app) requires “\(field)”. Copy the text and do it \(appAgain).",
            comment: "Post-meeting actions")
    }
    static func errorUnconfirmed(_ app: String) -> String {
        String(
            localized: "actions.error.unconfirmed",
            defaultValue: "Lintel couldn’t confirm it went through. Check \(app) before trying again.",
            comment: "Post-meeting actions")
    }
    static func errorCantDo(_ app: String) -> String {
        String(
            localized: "actions.error.cantDo",
            defaultValue: "\(app) can’t do this",
            comment: "Post-meeting actions")
    }
    static func errorCantDoText(_ app: String) -> String {
        String(
            localized: "actions.error.cantDoText",
            defaultValue: "Copy the text and do it \(app).",
            comment: "Post-meeting actions")
    }
    static func schemaTitle(_ app: String) -> String {
        String(
            localized: "actions.schema.title",
            defaultValue: "\(app) changed its form",
            comment: "Post-meeting actions")
    }
    static var schemaText: String {
        String(
            localized: "actions.schema.text",
            defaultValue: "Lintel shows a standard form instead of its own layout. Check each field.",
            comment: "Post-meeting actions")
    }
    static var zapierHead: String {
        String(
            localized: "actions.zapier.head",
            defaultValue: "Zapier’s suggestions · fields checked in Zapier just now",
            comment: "Post-meeting actions")
    }
    static var zapierNotOnTitle: String {
        String(
            localized: "actions.zapier.notOnTitle",
            defaultValue: "Not turned on in Zapier yet",
            comment: "Post-meeting actions")
    }
    static func zapierNotOnText(action: String, app: String) -> String {
        String(
            localized: "actions.zapier.notOnText",
            defaultValue:
                "Lintel suggested this because of what was said. You haven’t turned “\(action)” in \(app) on in Zapier. Approving turns it on and runs it. Nothing happens until you click.",
            comment: "Post-meeting actions")
    }
    static func holdSending(_ seconds: Int) -> String {
        String(
            localized: "actions.hold.sending",
            defaultValue: "Sending in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdInviteOne(_ seconds: Int) -> String {
        String(
            localized: "actions.hold.inviteOne",
            defaultValue: "Adding and inviting 1 person in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdInvite(count: Int, seconds: Int) -> String {
        String(
            localized: "actions.hold.invite",
            defaultValue: "Adding and inviting \(count) people in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdCalendar(_ seconds: Int) -> String {
        String(
            localized: "actions.hold.calendar",
            defaultValue: "Adding to Calendar in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdJira(_ seconds: Int) -> String {
        String(
            localized: "actions.hold.jira",
            defaultValue: "Creating in Jira in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdLinear(_ seconds: Int) -> String {
        String(
            localized: "actions.hold.linear",
            defaultValue: "Creating in Linear in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdCreating(app: String, seconds: Int) -> String {
        String(
            localized: "actions.hold.creating",
            defaultValue: "Creating in \(app) in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdRunning(app: String, seconds: Int) -> String {
        String(
            localized: "actions.hold.running",
            defaultValue: "Running \(app) in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdEnabling(_ seconds: Int) -> String {
        String(
            localized: "actions.hold.enabling",
            defaultValue: "Enabling and running in Zapier in \(seconds) s. Undo turns nothing on.",
            comment: "Post-meeting actions")
    }
    static func holdWebhook(name: String, seconds: Int) -> String {
        String(
            localized: "actions.hold.webhook",
            defaultValue: "Sending to \(name) in \(seconds) s",
            comment: "Post-meeting actions")
    }
    static func holdAnnounce(_ text: String) -> String {
        String(
            localized: "actions.hold.announce",
            defaultValue: "\(text), Undo available",
            comment: "Actions: VoiceOver, once per countdown")
    }
    static var toastAddedToCalendar: String {
        String(
            localized: "actions.toast.addedToCalendar",
            defaultValue: "Added to Calendar",
            comment: "Post-meeting actions")
    }
    static var toastCreatedJira: String {
        String(
            localized: "actions.toast.createdJira",
            defaultValue: "Created in Jira",
            comment: "Post-meeting actions")
    }
    static var toastAddedReminders: String {
        String(
            localized: "actions.toast.addedReminders",
            defaultValue: "Added to Reminders",
            comment: "Post-meeting actions")
    }
    static var toastDismissed: String {
        String(
            localized: "actions.toast.dismissed",
            defaultValue: "Action dismissed",
            comment: "Post-meeting actions")
    }
    static var findingTitle: String {
        String(
            localized: "actions.finding.title",
            defaultValue: "Finding actions in this meeting…",
            comment: "Post-meeting actions")
    }
    static var findingText: String {
        String(
            localized: "actions.finding.text",
            defaultValue: "You can keep working. Lintel lets you know when they’re ready.",
            comment: "Post-meeting actions")
    }
    static var noneTitle: String {
        String(
            localized: "actions.none.title",
            defaultValue: "No actions in this meeting",
            comment: "Post-meeting actions")
    }
    static var noneText: String {
        String(
            localized: "actions.none.text",
            defaultValue:
                "Lintel didn’t hear an email to send, a meeting to set up or a ticket to create. Your tasks are in Notes.",
            comment: "Post-meeting actions")
    }
    static var detectFailedTitle: String {
        String(
            localized: "actions.detect.failedTitle",
            defaultValue: "Lintel couldn’t find actions",
            comment: "Post-meeting actions")
    }
    static var detectFailedText: String {
        String(
            localized: "actions.detect.failedText",
            defaultValue: "Something went wrong while it read this meeting. Your notes are fine.",
            comment: "Post-meeting actions")
    }
    static var detectNotYetTitle: String {
        String(
            localized: "actions.detect.notYetTitle",
            defaultValue: "Lintel hasn’t looked for actions yet",
            comment: "Post-meeting actions")
    }
    static var detectNotNowText: String {
        String(
            localized: "actions.detect.notNowText",
            defaultValue: "Choose how it finds them in Settings → Meetings.",
            comment: "Post-meeting actions")
    }
    static var writerDownloadTitle: String {
        String(
            localized: "actions.writer.downloadTitle",
            defaultValue: "Download the actions model?",
            comment: "Post-meeting actions")
    }
    static var writerWeakTitle: String {
        String(
            localized: "actions.writer.weakTitle",
            defaultValue: "This Mac can’t run the actions model",
            comment: "Post-meeting actions")
    }
    static func writerDownloadText(_ size: String) -> String {
        String(
            localized: "actions.writer.downloadText",
            defaultValue:
                "Lintel finds actions with a larger model that runs on this Mac and works without internet. It needs \(size). Or choose another way.",
            comment: "Post-meeting actions")
    }
    static var writerWeakText: String {
        String(
            localized: "actions.writer.weakText",
            defaultValue: "Choose how Lintel finds actions. Your notes stay on this Mac either way.",
            comment: "Post-meeting actions")
    }
    static func writerDownload(_ size: String) -> String {
        String(
            localized: "actions.writer.download",
            defaultValue: "Download (\(size))",
            comment: "Post-meeting actions")
    }
    static var writerUseClaude: String {
        String(
            localized: "actions.writer.useClaude",
            defaultValue: "Use Claude…",
            comment: "Post-meeting actions")
    }
    static var writerUseServer: String {
        String(
            localized: "actions.writer.useServer",
            defaultValue: "Use My Server…",
            comment: "Post-meeting actions")
    }
    static var writerNotNow: String {
        String(
            localized: "actions.writer.notNow",
            defaultValue: "Not now",
            comment: "Post-meeting actions")
    }
    static var writerConsentTitle: String {
        String(
            localized: "actions.writer.consentTitle",
            defaultValue: "Your meeting’s transcript goes to Anthropic",
            comment: "Post-meeting actions")
    }
    static var writerConsentText: String {
        String(
            localized: "actions.writer.consentText",
            defaultValue:
                "Meeting transcripts and speaker names leave this Mac and go to Anthropic to find actions. Your notes stay on this Mac. Choosing this is your consent.",
            comment: "Post-meeting actions")
    }
    static var writerBack: String {
        String(
            localized: "actions.writer.back",
            defaultValue: "Back",
            comment: "Post-meeting actions")
    }
    static var writerConfirmClaude: String {
        String(
            localized: "actions.writer.confirmClaude",
            defaultValue: "Use Claude",
            comment: "Post-meeting actions")
    }
    static var writerAddress: String {
        String(
            localized: "actions.writer.address",
            defaultValue: "Address",
            comment: "Post-meeting actions")
    }
    static func writerServerFound(_ count: Int) -> String {
        String(
            localized: "actions.writer.serverFound",
            defaultValue: "Found a server on this Mac · models: \(count)",
            comment: "Post-meeting actions")
    }
    static var writerServerHelp: String {
        String(
            localized: "actions.writer.serverHelp",
            defaultValue:
                "Works only with a server on this Mac. The quality of the actions depends on the model you run, and Lintel can’t check it.",
            comment: "Post-meeting actions")
    }
    static var writerUseThisServer: String {
        String(
            localized: "actions.writer.useThisServer",
            defaultValue: "Use This Server",
            comment: "Post-meeting actions")
    }
    static func writerDownloading(_ percent: Int) -> String {
        String(
            localized: "actions.writer.downloading",
            defaultValue: "Downloading the actions model… \(percent)%",
            comment: "Post-meeting actions")
    }
    static func writerDownloaded(done: String, total: String) -> String {
        String(
            localized: "actions.writer.downloaded",
            defaultValue: "\(done) of \(total). You can keep working.",
            comment: "Post-meeting actions")
    }
    static var writerCancel: String {
        String(
            localized: "actions.writer.cancel",
            defaultValue: "Cancel",
            comment: "Post-meeting actions")
    }
    static var inboxSub: String {
        String(
            localized: "actions.inbox.sub",
            defaultValue: "Everything Lintel prepared after your meetings, in one place.",
            comment: "Post-meeting actions")
    }
    static var inboxEmpty: String {
        String(
            localized: "actions.inbox.empty",
            defaultValue: "Nothing to review",
            comment: "Post-meeting actions")
    }
    static var inboxKeptForever: String {
        String(
            localized: "actions.inbox.keptForever",
            defaultValue: "Done and dismissed actions stay here. Change it in Settings → Meetings.",
            comment: "Post-meeting actions")
    }
    static var inboxKeptOneDay: String {
        String(
            localized: "actions.inbox.keptOneDay",
            defaultValue: "Done and dismissed actions stay here for 1 day. Change it in Settings → Meetings.",
            comment: "Post-meeting actions")
    }
    static func inboxKeptDays(_ count: Int) -> String {
        String(
            localized: "actions.inbox.keptDays",
            defaultValue: "Done and dismissed actions stay here for \(count) days. Change it in Settings → Meetings.",
            comment: "Post-meeting actions")
    }
    static var hoverHint: String {
        String(
            localized: "actions.hover.hint",
            defaultValue: "Point at a task to see the action Lintel prepared.",
            comment: "Post-meeting actions")
    }
    static func markLabel(title: String, status: String) -> String {
        String(
            localized: "actions.mark.label",
            defaultValue: "Action prepared: \(title), \(status)",
            comment: "Actions: VoiceOver of the icon next to a task")
    }
    static func rowGuests(_ count: Int) -> String {
        String(
            localized: "actions.row.guests",
            defaultValue: "\(count) guests",
            comment: "Post-meeting actions")
    }
}
