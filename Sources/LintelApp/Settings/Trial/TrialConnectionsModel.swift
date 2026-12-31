import Foundation
import LintelConnectors
import LintelKit
import Observation

/// One app on the "Trial connections" page, as the view draws it.
struct TrialConnectionRow: Identifiable, Equatable {
    struct Field: Identifiable, Equatable {
        let id: String
        let label: String
        let isSecret: Bool
        /// What is stored, for a field that is not secret. A secret is never read back.
        var value = ""
    }

    struct Target: Identifiable, Equatable {
        let id: String
        let title: String
    }

    let id: ConnectorID
    let name: String
    var fields: [Field]
    var status = ConnectionStatus.notConnected
    /// Empty until the user asks for the list: showing the page asks no app.
    var targets: [Target] = []
    var pickedID: String?
    /// The picked target's name as it was picked, for a row whose list is not read.
    var pickedTitle: String?
    /// False while the app may not reach its server at all (`TrialAdmission`).
    var canConnect = false
    var isBusy = false
    var problem: String?
}

enum TrialConnectionsIntent: Equatable {
    case connect(ConnectorID, fields: [String: String])
    case disconnect(ConnectorID)
    /// Read the list of targets.
    case listTargets(ConnectorID)
    case pick(ConnectorID, target: String?)
}

/// Carries out what the page asks for: stores what was typed in the Keychain, connects, disconnects and keeps the one
/// target Lintel may write to.
@Observable
final class TrialConnectionsModel {
    private(set) var rows: [TrialConnectionRow]

    @ObservationIgnored private let apps: [any TrialConnector]
    @ObservationIgnored private let environment: ConnectorEnvironment
    /// After a connection changed: the hub tells the plugins.
    @ObservationIgnored private let connectionsChanged: () async -> Void
    @ObservationIgnored private var found: [ConnectorID: [TrialTarget]] = [:]

    init(
        apps: [any TrialConnector], environment: ConnectorEnvironment,
        connectionsChanged: @escaping () async -> Void = {}
    ) {
        self.apps = apps
        self.environment = environment
        self.connectionsChanged = connectionsChanged
        rows = apps.map { app in
            let descriptor = type(of: app).descriptor
            return TrialConnectionRow(
                id: descriptor.id, name: String(localized: descriptor.copy.name),
                fields: type(of: app).trialFields.map { field in
                    TrialConnectionRow.Field(
                        id: field.id, label: String(localized: field.label), isSecret: field.isSecret,
                        value: field.isSecret
                            ? "" : environment.trialSettings.field(field.id, for: descriptor.id) ?? "")
                },
                canConnect: environment.network.mayConnect(descriptor.id))
        }
    }

    /// The page appeared. Reads what is stored; no app is asked.
    func load() async {
        for app in apps { await refresh(app, problem: nil) }
    }

    func perform(_ intent: TrialConnectionsIntent) async {
        switch intent {
        case .connect(let id, let fields):
            await run(id) { app throws(ConnectorError) in
                let settings = environment.trialSettings
                // A secret of a Connect that does not work is not kept: there is no button that would remove it.
                let secrets = type(of: app).trialFields.filter(\.isSecret).map(\.id)
                let before = Dictionary(
                    uniqueKeysWithValues: secrets.map { ($0, settings.field($0, for: id)) })
                do throws(ConnectorTokenStoreError) {
                    try settings.save(
                        fields: fields.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }, for: id)
                } catch {
                    throw error.connectorError
                }
                do throws(ConnectorError) {
                    _ = try await app.connect()
                } catch {
                    try? settings.restore(before, for: id)
                    throw error
                }
                found[id] = try await app.trialTargets()
            }
        case .listTargets(let id):
            await run(id) { app throws(ConnectorError) in
                found[id] = try await app.trialTargets()
            }
        case .disconnect(let id):
            await run(id) { app throws(ConnectorError) in
                await app.disconnect()
                found[id] = nil
                let kept = type(of: app).trialFields.filter { !$0.isSecret }.map(\.id)
                do throws(ConnectorTokenStoreError) {
                    try environment.trialSettings.forget(id, keeping: Set(kept))
                } catch {
                    throw error.connectorError
                }
            }
        case .pick(let id, let target):
            let picked = found[id]?.first { $0.id == target }
            await run(id) { _ throws(ConnectorError) in
                do throws(ConnectorTokenStoreError) {
                    try environment.trialSettings.pick(picked?.values ?? [:], title: picked?.title, for: id)
                } catch {
                    throw error.connectorError
                }
            }
        }
    }

    /// One thing at a time per app; its outcome is read back from the app, not assumed.
    private func run(
        _ id: ConnectorID, _ work: (any TrialConnector) async throws(ConnectorError) -> Void
    ) async {
        guard let app = apps.first(where: { type(of: $0).descriptor.id == id }),
            let index = rows.firstIndex(where: { $0.id == id }), !rows[index].isBusy
        else { return }
        rows[index].isBusy = true
        var problem: String?
        do {
            try await work(app)
        } catch {
            problem =
                type(of: app).trialSentence(for: error).map { String(localized: $0) } ?? Self.sentence(for: error)
        }
        await refresh(app, problem: problem)
        rows[index].isBusy = false
        await connectionsChanged()
    }

    private func refresh(_ app: any TrialConnector, problem: String?) async {
        let id = type(of: app).descriptor.id
        let status = await app.status()
        if case .connected = status {} else { found[id] = nil }
        let targets = found[id] ?? []
        let picked = environment.trialSettings.targets(for: id)
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].status = status
        rows[index].targets = targets.map { TrialConnectionRow.Target(id: $0.id, title: $0.title) }
        rows[index].pickedID = picked.isEmpty ? nil : targets.first { $0.values == picked }?.id
        rows[index].pickedTitle = picked.isEmpty ? nil : environment.trialSettings.pickedTitle(for: id)
        rows[index].problem = problem
        for field in rows[index].fields.indices where !rows[index].fields[field].isSecret {
            rows[index].fields[field].value =
                environment.trialSettings.field(rows[index].fields[field].id, for: id) ?? ""
        }
    }

    static func sentence(for error: ConnectorError) -> String {
        switch error {
        case .portInUse(let port):
            String(
                localized: "trial.problem.port",
                defaultValue: "Another program uses port \(String(port)). Close it and try again.",
                comment: "Trial connections: the sign-in cannot start; %@ is a port number")
        case .notConnected, .needsField:
            String(
                localized: "trial.problem.notConnected",
                defaultValue: "Not connected. Check the fields and try again.",
                comment: "Trial connections: connecting did not work")
        case .signInExpired:
            String(
                localized: "trial.problem.expired", defaultValue: "The sign-in expired. Connect again.",
                comment: "Trial connections: the app no longer accepts the sign-in")
        case .offline:
            String(
                localized: "trial.problem.offline", defaultValue: "No internet connection.",
                comment: "Trial connections: the app cannot be reached")
        case .forbidden:
            String(
                localized: "trial.problem.forbidden", defaultValue: "The app refused: a permission is missing.",
                comment: "Trial connections: the app said no")
        case .rateLimited:
            String(
                localized: "trial.problem.rateLimited", defaultValue: "Too many requests. Wait a moment.",
                comment: "Trial connections: the app asks to slow down")
        default:
            String(
                localized: "trial.problem.failed", defaultValue: "That did not work. Try again.",
                comment: "Trial connections: any other failure")
        }
    }
}
