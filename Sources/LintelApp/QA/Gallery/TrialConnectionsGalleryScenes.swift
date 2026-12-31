#if DEBUG
import LintelConnectors
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scenes of Settings → Trial connections. Every state draws the REAL `TrialConnectionsPane`
/// over made-up rows; nothing is connected, no browser opens, no Keychain or network is touched.
@MainActor enum TrialConnectionsGallery {
    static let sceneID = "settings.trial-connections"

    private static let window = GalleryPresentation.window(width: SettingsLayout.mainColumnWidth)

    static func row(
        _ status: ConnectionStatus, canConnect: Bool = true, problem: String? = nil, pickedID: String? = nil,
        isListed: Bool = true
    ) -> TrialConnectionRow {
        var row = TrialConnectionRow(
            id: ConnectorID(rawValue: "linear"), name: "Linear",
            fields: [.init(id: "clientID", label: "Client ID", isSecret: false, value: "0123456789abcdef")])
        row.status = status
        row.canConnect = canConnect
        row.problem = problem
        if case .connected = status, isListed {
            row.targets = [.init(id: "1", title: "Lintel trial (LIN)"), .init(id: "2", title: "Design (DES)")]
            row.pickedID = pickedID
        }
        if case .connected = status, !isListed { row.pickedTitle = "Lintel trial (LIN)" }
        return row
    }

    private static var connected: ConnectionStatus {
        .connected(
            ActionAccount(
                id: "anna", connectorID: ConnectorID(rawValue: "linear"), appName: "Linear",
                address: "anna@brightline.example · brightline"))
    }

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Settings → Trial connections",
            states: [
                state("off", "Before the go-ahead: Connect is off.", row(.notConnected, canConnect: false)),
                state("connected", "Connected, the one team picked.", row(connected, pickedID: "1")),
                state("nothing-picked", "Connected, no team picked yet.", row(connected)),
                state("not-listed", "Connected, the list not read yet.", row(connected, isListed: false)),
                state(
                    "port-taken", "The sign-in port is taken by another program.",
                    row(.notConnected, problem: TrialConnectionsModel.sentence(for: .portInUse(47_821)))),
            ])
    }

    private static func state(_ id: String, _ summary: String, _ row: TrialConnectionRow) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: window) {
            AnyView(TrialConnectionsPane(rows: [row]).settingsColumn())
        }
    }
}
#endif
