import LintelConnectors
import LintelKit
import LintelUI
import SwiftUI

/// Settings → Trial connections, in a trial build only: for each app on trial what it takes to connect, and the one
/// target Lintel may write to. Plain controls; the finished look is the Connected apps page.
struct TrialConnectionsPane: View {
    let rows: [TrialConnectionRow]
    var perform: (TrialConnectionsIntent) -> Void = { _ in }
    /// What is in the fields and not sent yet, by app and field.
    @State private var typed: [String: String] = [:]

    @Environment(\.lintelTextSize) private var textSize

    static let paneID = "trialConnections"

    static var title: String {
        String(localized: "trial.title", defaultValue: "Trial connections", comment: "Settings pane title")
    }

    var body: some View {
        SettingsPane {
            ForEach(rows) { row in
                Section {
                    content(row)
                } header: {
                    Text(verbatim: row.name).settingsSectionHeader()
                }
            }
            Section {
            } footer: {
                SettingsFooter(
                    LocalizedStringResource(
                        "trial.footer",
                        defaultValue: "Test version only. Lintel writes only to the target picked for each app.",
                        comment: "Trial connections: under the list of apps"))
            }
        }
    }

    @ViewBuilder private func content(_ row: TrialConnectionRow) -> some View {
        LabeledContent {
            buttons(row)
        } label: {
            Text(verbatim: status(row.status)).font(textSize.font(.body))
        }
        if !row.canConnect {
            note(
                String(
                    localized: "trial.off", defaultValue: "Connecting is off in this version.",
                    comment: "Trial connections: the app may not be reached yet"))
        }
        if let problem = row.problem {
            Text(verbatim: problem)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.statusError)
                .fixedSize(horizontal: false, vertical: true)
                .settingsNote()
        }
        if !isConnected(row.status) {
            ForEach(row.fields) { field in
                input(field, of: row)
            }
            if row.fields.contains(where: \.isSecret) {
                note(
                    String(
                        localized: "trial.secret", defaultValue: "Kept only in the Keychain of this Mac.",
                        comment: "Trial connections: under covered fields"))
            }
        } else if row.targets.isEmpty {
            listButton(row)
        } else {
            picker(row)
        }
    }

    /// Before the list is read: the picked target, or "Choose…", and a press asks the app.
    private func listButton(_ row: TrialConnectionRow) -> some View {
        LabeledContent {
            Button {
                perform(.listTargets(row.id))
            } label: {
                Text(verbatim: row.pickedTitle ?? ConnectedAccountWords.choose)
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            .disabled(row.isBusy)
        } label: {
            Text("trial.target", comment: "Trial connections: the picker of the only target Lintel writes to")
                .font(textSize.font(.body))
        }
    }

    @ViewBuilder private func buttons(_ row: TrialConnectionRow) -> some View {
        if row.status == .notConnected || row.status == .expired {
            Button {
                let fields = Dictionary(
                    uniqueKeysWithValues: row.fields.map { ($0.id, typed[key(row, $0)] ?? $0.value) })
                for field in row.fields where field.isSecret { typed[key(row, field)] = nil }
                perform(.connect(row.id, fields: fields))
            } label: {
                Text("trial.connect", comment: "Trial connections: button")
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            .disabled(!row.canConnect || row.isBusy)
        }
        if row.status != .notConnected {
            Button {
                perform(.disconnect(row.id))
            } label: {
                Text("trial.disconnect", comment: "Trial connections: button")
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            .disabled(row.isBusy)
        }
    }

    @ViewBuilder private func input(_ field: TrialConnectionRow.Field, of row: TrialConnectionRow) -> some View {
        let text = Binding(
            get: { typed[key(row, field)] ?? field.value }, set: { typed[key(row, field)] = $0 })
        LabeledContent {
            Group {
                if field.isSecret {
                    SecureField(text: text) { Text(verbatim: field.label) }
                } else {
                    TextField(text: text) { Text(verbatim: field.label) }
                        .autocorrectionDisabled()
                }
            }
            .labelsHidden()
            .font(textSize.font(.body))
            .settingsField()
        } label: {
            Text(verbatim: field.label).font(textSize.font(.body))
        }
        .disabled(row.isBusy)
    }

    private func picker(_ row: TrialConnectionRow) -> some View {
        MenuPicker(
            selection: Binding(
                get: { row.pickedID ?? "" },
                set: { perform(.pick(row.id, target: $0.isEmpty ? nil : $0)) })
        ) {
            Text("trial.target.none", comment: "Trial connections: no target picked yet")
                .font(textSize.font(.body)).tag("")
            ForEach(row.targets) { target in
                Text(verbatim: target.title).font(textSize.font(.body)).tag(target.id)
            }
        } label: {
            Text("trial.target", comment: "Trial connections: the picker of the only target Lintel writes to")
                .font(textSize.font(.body))
        }
        .disabled(row.isBusy)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .settingsExplanation()
            .settingsNote()
    }

    private func key(_ row: TrialConnectionRow, _ field: TrialConnectionRow.Field) -> String {
        "\(row.id.rawValue)/\(field.id)"
    }

    private func isConnected(_ status: ConnectionStatus) -> Bool {
        if case .connected = status { return true }
        return false
    }

    private func status(_ status: ConnectionStatus) -> String {
        switch status {
        case .notConnected:
            String(
                localized: "trial.status.notConnected", defaultValue: "Not connected",
                comment: "Trial connections: state of an app")
        case .connected(let account):
            if let address = account?.address {
                String(
                    localized: "trial.status.connectedAs", defaultValue: "Connected as \(address)",
                    comment: "Trial connections: state of an app; %@ is the account")
            } else {
                String(
                    localized: "trial.status.connected", defaultValue: "Connected",
                    comment: "Trial connections: state of an app")
            }
        case .expired:
            String(
                localized: "trial.status.expired", defaultValue: "The sign-in expired",
                comment: "Trial connections: state of an app")
        case .needsUpdate:
            String(
                localized: "trial.status.needsUpdate", defaultValue: "Lintel needs an update",
                comment: "Trial connections: state of an app")
        }
    }
}

/// The page over its model.
struct TrialConnectionsHost: View {
    let model: TrialConnectionsModel

    var body: some View {
        TrialConnectionsPane(rows: model.rows) { intent in
            Task { await model.perform(intent) }
        }
        .task { await model.load() }
    }
}
