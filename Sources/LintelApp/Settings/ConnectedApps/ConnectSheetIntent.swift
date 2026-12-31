/// What a connect sheet asks for; the shell carries it out. Some cases hold a token or a webhook address, so
/// printing, interpolating or dumping a value gives only the type.
enum ConnectSheetIntent: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case cancel
    case openBrowser
    case reopenBrowser
    case tryAgain
    case createToken
    case connectJira(site: String, email: String, token: String)
    case connectZapier(token: String)
    case testWebhook(name: String, address: String, secret: String)
    case addWebhook(name: String, address: String, secret: String)
    case removeWebhook
    case done
    case openReport
    /// The list of targets of an account: mark one, store the marked one.
    case markTarget(String)
    case chooseTarget
    case disconnect

    var description: String { "ConnectSheetIntent(redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
