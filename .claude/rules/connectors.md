---
paths:
  - "Sources/LintelConnectors/**"
  - "Tests/LintelConnectorsTests/**"
  - "Sources/LintelApp/Connectors/**"
  - "Sources/LintelApp/QA/QAConnectorHub.swift"
  - "Tests/LintelAppTests/ConnectorHubTests.swift"
  - "Resources/Info.plist"
  - "Resources/Lintel.entitlements"
  - "Resources/Lintel-adhoc.entitlements"
---

# Connected apps (`LintelConnectors`)

Read first: `Sources/LintelConnectors/`, `Sources/LintelApp/Connectors/`, `.ai/specs/2026-12-09-post-meeting-actions.md` ("Connector model").

## Scope

`LintelConnectors` (spec `2026-12-09-post-meeting-actions`, "Connector model", step 2.3) holds the apps a post-meeting action goes to. The transport and the sign-in are there (step 3.1), but no app uses a network yet. Nothing in the UI calls it yet (step 2.4; `MeetingActionSource` does since LIN-59, behind the release gate). In-tree, not a protected contract.

## The hub

`LintelApp` uses it behind the contract's port `ActionConnectors`: `ConnectorHub` (`Sources/LintelApp/Connectors/`) finds the connector of a draft, and no plugin sees a connector. The hub refuses a draft whose kind and native target differ, and `changes()` also yields for a change made outside Lintel: `AppCoordinator` has the hub read every status again on each app activation (`ConnectorHub.refreshConnections`).

How long an approval waits is `ConnectorDescriptor.hold` and nothing else. An app that cannot invite guests sets `draftsInvitation`: after an event with guests is added, the hub opens the invitation as an email draft, and a draft that does not open leaves the event `done` (a retry would add it twice) with `ActionReceipt.invitationMissing`. Such a connector checks the guests' addresses before it adds anything. After a `signInExpired` or `notConnected` failure `Connector.status()` answers so until the user has signed in again, because a card shows the stored failure only until it says `connected`. `Connector.revert(remoteID:kind:)` removes what an action created; its default is `unsupported`, only an app that can remove overrides it (Apple Reminders, LIN-67), and `calendar.mac` cannot (write-only access reads and deletes nothing, Apple TN3153; never call a reading EventKit API).

## The apps

An app is one type conforming to `Connector` (with a `ConnectorDescriptor`) and one line in `ConnectorRegistry.all`. Today:

- `MailDraftConnector` (a draft in the user's mail app: a `mailto:` link up to 2000 characters, else the sharing service; an event goes as an email with an `.ics` file from `IcsBuilder`, always through the sharing service; a To, Cc or guest address that is not exactly one address refuses the draft with `needsField`; `InvitationFolder` deletes the file after an hour, at once when the mail app refuses, and after a quit at the next launch, in a QA run too; it removes only the `invite.ics` it wrote and the emptied folder, and the launch cleanup takes only the `invite.ics` in a folder named as it names one, an uppercase UUID that is no link, and leaves whatever else is there).
- `CalendarOnThisMacConnector` (EventKit; approves that overlap share one question, and it never asks in a build without `NSCalendarsWriteOnlyAccessUsageDescription`).

Both reach the system through the ports of `ConnectorEnvironment`; QA runs use `QAConnectorHub` (the same connectors over fakes).

## Network and sign-in (step 3.1)

- `HTTPSConnectorTransport` (`ConnectorTransport.swift`, the only file with a `URLSession`) sends only over `https` to a host that is exactly in the connector's `HostAllowlist`, and checks that before `HTTPSession` sees the request. A request with a `Host` header of its own, with a method or a header name that is not an HTTP token, or with a control character in a header value is refused. `URLComponents` gives `nil` for a user name, password or port it cannot read, so the check asks whether one is there. A 3xx is `rejected`, never followed; a 401 that asks for a password ends the call with that answer (the system's default handling sends the request again, a write too); 2 MB out, 1 MB in, 15 s for the whole call unless the request says otherwise. A `.write` that may have been sent and got no usable answer is `unknownOutcome`, never `timeout` or `offline`. That includes every started `.write` that the time limit or a cancellation ended: the system can still finish connecting and send it. Otherwise only an attempt in the system's metrics proves that nothing was sent. `offline` is only a known missing connection; a server that is reached but not trusted (certificate, TLS) or not understood, and an unknown reason, is `serverError`. A call that has expired or was cancelled never starts.
- `OAuthPKCEClient` (the only file that opens a browser page) signs in with PKCE S256. `state` and the issuer (`iss`) are checked before anything else in the answer; a profile with an empty `issuer`, or with `requiresIssuer` and none, is refused before the browser opens. A cancelled sign-in is always `notConnected`. The browser opens next to the wait, so the five minutes and a cancellation end a sign-in whose browser never opens; nothing opens and no code is traded after a cancellation. A client secret is an optional input from outside, never in the repository.
- `LoopbackRedirectListener` listens on `127.0.0.1` and `::1` on one port of the system, takes the first `GET /callback` whose `Host` is its own address, and closes. Its page is the same whatever came.
- The redirect addresses for the website's client metadata document and what is known about Google's client secret: `docs/connector-sign-in.md`. A test keeps the addresses equal to the code; once the website has them, they change only together with it.
- A type that holds a token, a code or a card's content conforms to `Redacted`, so printing it shows only its name.

## Tokens (step 3.2)

- `ConnectorTokenStore` (`Tokens/`) keeps one Keychain item per connector (service `com.lintelapp.connectors`, account = connector id) through the `KeychainClient` port; the value is JSON with `"v":1` (`expiresAt` in Unix seconds). **Only `delete` removes an item** (Disconnect, and the one try of the session for a spent refresh token, below): a Keychain that is locked, refuses or fails, a version this build does not know (`unsupportedVersion`) and a damaged value (`unreadable`) leave it as it is, and the caller gets a typed error, never `nil`. The Keychain's reason is kept apart: `unavailable` (locked), `denied` (the user's refusal), `failed` (any other status); the session's table of cases is in the spec ("Tokens"): a locked Keychain keeps the tokens held and refreshes nothing, every other failure drops them, and a call without tokens held is `notConnected`. A refresh token the server rotated but the Keychain would not take (refusal or unknown status), or one the server refused, is **never sent again**: the session marks the connection as needing a new sign-in (`needsSignIn`), tries once to delete the spent item (only after a failed write: a refusal by the server deletes nothing), and every call ends without asking the server until `connect` or `disconnect`. `save` replaces in place (`updateGenericPassword`) and adds only when there is no item. A write drops the fields it does not know: **a new field needs `v:2`**.
- `replace(_:expecting:with:)` writes over the item a refresh started from and over nothing else (`changed` when it is another one, `notFound` when it is gone): a refresh never overwrites a newer connection.
- `ConnectorTokenSession` (an actor) holds the access token in memory and refreshes it when it is expired or a call gets a 401: **one refresh and one retry per call**, a second 401 is `signInExpired` (no third try, the item stays). Calls that fail with the same token share one refresh. **One session per connector**: the compare and the write of `replace` are two Keychain calls, so a second session (or a raw `save`) could be written over. **A new sign-in goes through `connect`, Disconnect through `disconnect`**: both replace what is held, and the answer of a refresh in progress is dropped when it comes (it is not cancelled). A call belongs to the connection it started on: when that was replaced meanwhile, it ends `notConnected` unless the account is known and the same. A rotated refresh token is written before it is used; when the Keychain is locked, it is used from memory and written at a later call (a refusal or an unknown status gives up, below). A refresh that cannot reach the server (`offline`, `timeout`, `serverError`) is never `signInExpired`. A refresh token the server refuses gives `signInExpired` + `needsSignIn` (one request, then none); a spent one that could not be written gives `notConnected` + `needsSignIn`; a lost answer costs one attempt per call of the user, none in the background.
- `OAuthTokenRefresher` is the `refresh_token` grant at the profile's token endpoint, with the profile's `tokenParameters` (400 and 401 are `signInExpired`, except `invalid_client`, which is `rejected`: the app's own registration is wrong). Revoking at the provider is not part of Disconnect here.
- A type that holds a token (`StoredTokens`, the stored value, a refresh in progress) is `Redacted`. Tests use `FakeKeychain` (`ConnectorTokenStoreTests.swift`), never the real Keychain.

## Tests

No test calls a real service: the server and the browser are the test's own, on `127.0.0.1` and `::1` (`LoopbackServer`, `LoopbackClient`).

`LintelConnectorsTests/SourceScanTests` keeps the imports, the dependents, the one file with a `URLSession`, the one that listens, the one that opens a browser, the one file that opens a mail app, the one file that uses EventKit and the closed log codes.
