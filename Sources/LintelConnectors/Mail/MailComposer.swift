import AppKit
import Foundation

/// The user's mail app. Both calls only hand over a draft and send nothing. `true` means handed over to the mail app,
/// not that a draft is open: the sharing service can still fail after that. `false` means nothing was handed over.
@MainActor
public protocol MailComposer: Sendable {
    func open(_ mailto: URL) -> Bool
    func compose(_ message: MailMessage, attachment: URL?) -> Bool
}

/// The default mail app of this Mac. The only file that hands something to another app.
public struct SystemMailComposer: MailComposer {
    public nonisolated init() {}

    public func open(_ mailto: URL) -> Bool {
        guard mailto.scheme == "mailto" else { return false }
        return NSWorkspace.shared.open(mailto)
    }

    /// The sharing service has no place for Cc, so the caller never asks for one here.
    public func compose(_ message: MailMessage, attachment: URL?) -> Bool {
        guard let service = NSSharingService(named: .composeEmail) else { return false }
        service.recipients = message.to
        service.subject = message.subject
        var items: [Any] = []
        if !message.body.isEmpty || attachment == nil { items.append(message.body) }
        if let attachment { items.append(attachment) }
        guard service.canPerform(withItems: items) else { return false }
        service.perform(withItems: items)
        return true
    }
}
