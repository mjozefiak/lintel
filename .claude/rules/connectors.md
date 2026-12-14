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

`LintelConnectors` (spec `2026-12-09-post-meeting-actions`, "Connector model", step 2.3) holds the apps a post-meeting action goes to. No network yet. Nothing in the UI calls it yet (step 2.4). In-tree, not a protected contract.

## The hub

`LintelApp` uses it behind the contract's port `ActionConnectors`: `ConnectorHub` (`Sources/LintelApp/Connectors/`) finds the connector of a draft, and no plugin sees a connector. The hub refuses a draft whose kind and native target differ, and `changes()` also yields for a change made outside Lintel: `AppCoordinator` has the hub read every status again on each app activation (`ConnectorHub.refreshConnections`).

## The apps

An app is one type conforming to `Connector` (with a `ConnectorDescriptor`) and one line in `ConnectorRegistry.all`. Today:

- `MailDraftConnector` (a draft in the user's mail app: a `mailto:` link up to 2000 characters, else the sharing service; an event goes as an email with an `.ics` file from `IcsBuilder`, always through the sharing service; a To, Cc or guest address that is not exactly one address refuses the draft with `needsField`; `InvitationFolder` deletes the file after an hour, at once when the mail app refuses, and after a quit at the next launch, in a QA run too; it removes only the `invite.ics` it wrote and the emptied folder, and the launch cleanup takes only the `invite.ics` in a folder named as it names one, an uppercase UUID that is no link, and leaves whatever else is there).
- `CalendarOnThisMacConnector` (EventKit; approves that overlap share one question, and it never asks in a build without `NSCalendarsWriteOnlyAccessUsageDescription`).

Both reach the system through the ports of `ConnectorEnvironment`; QA runs use `QAConnectorHub` (the same connectors over fakes).

## Tests

`LintelConnectorsTests/SourceScanTests` keeps the imports, the dependents, the one file that opens a mail app, the one file that uses EventKit and the closed log codes.
