import LintelUI
import SwiftUI

/// The windows of an account: the consent, the wait for the browser, a failed sign-in, the list of targets and the
/// question before a disconnect. They draw what they are given and report every button.
struct ConnectedAccountSheet: View {
    let window: ConnectedAccountScreen.Window
    let copy: ConnectedAccountCopy
    var listProblem: String?
    var isBusy = false
    var perform: (ConnectSheetIntent) -> Void = { _ in }

    var body: some View {
        switch window {
        case .consent: consent
        case .waiting: waiting
        case .failed(let problem): failed(problem)
        case .choosing(let targets, let markedID):
            if targets.isEmpty { noTargets } else { choosing(targets, markedID: markedID) }
        case .disconnect: disconnect
        }
    }

    private var tile: ConnectedAppTile.Content { .symbol(copy.symbol) }

    private var consent: some View {
        ConnectSheetFrame(title: copy.connectTitle, tile: tile) {
            ConnectSheetText(text: copy.consentOpening)
            VStack(alignment: .leading, spacing: 6) {
                ConnectSheetText(text: copy.consentLead)
                ForEach(copy.consentUses, id: \.self) { use in
                    ConnectSheetLine(symbol: "checkmark", isSuccess: true, text: use)
                }
            }
            ConnectSheetText(text: copy.consentWider, secondary: true)
        } actions: {
            dismiss(ConnectSheetWords.cancel)
            ConnectedAppsButton(
                title: ConnectedAccountWords.openBrowser, kind: .primary, shortcut: .defaultAction
            ) { perform(.openBrowser) }
        }
    }

    private var waiting: some View {
        ConnectSheetFrame(title: copy.connectTitle, tile: tile) {
            BrowserSignInWait(title: copy.waitingTitle) { perform(.reopenBrowser) }
        } actions: {
            dismiss(ConnectSheetWords.cancel)
        }
    }

    private func failed(_ problem: AccountProblem) -> some View {
        ConnectSheetFrame(title: ConnectedAccountWords.signInFailed, tile: .alert("exclamationmark.triangle")) {
            ConnectSheetText(text: sentence(problem))
        } actions: {
            dismiss(ConnectSheetWords.close)
            ConnectedAppsButton(title: ConnectSheetWords.tryAgain, kind: .primary, shortcut: .defaultAction) {
                perform(.tryAgain)
            }
        }
    }

    private func sentence(_ problem: AccountProblem) -> String {
        switch problem {
        case .offline: ConnectedAccountWords.offline
        case .closedOrTimedOut: ConnectedAccountWords.unfinished
        case .portInUse(let port): ConnectedAccountWords.portInUse(port)
        case .notSaved(let accountMayRemain): ConnectedAccountWords.signInNotSaved(accountMayRemain: accountMayRemain)
        case .refused, .notDisconnected, .other: copy.refused
        }
    }

    private func choosing(_ targets: [AccountTarget], markedID: String?) -> some View {
        ConnectSheetFrame(title: copy.chooseTitle, tile: tile) {
            ConnectSheetText(text: copy.chooseSentence)
            ConnectedTargetList(targets: targets, markedID: markedID) { perform(.markTarget($0)) }
            problemLine
        } actions: {
            dismiss(ConnectedAccountWords.later)
            ConnectedAppsButton(title: ConnectedAccountWords.next, kind: .primary, shortcut: .defaultAction) {
                perform(.chooseTarget)
            }
            .disabled(markedID == nil || isBusy)
        }
    }

    private var noTargets: some View {
        ConnectSheetFrame(title: copy.chooseTitle, tile: tile) {
            ConnectSheetText(text: copy.noTargets)
            problemLine
        } actions: {
            dismiss(ConnectSheetWords.close)
            ConnectedAppsButton(title: ConnectSheetWords.tryAgain, kind: .primary, shortcut: .defaultAction) {
                perform(.tryAgain)
            }
            .disabled(isBusy)
        }
    }

    @ViewBuilder private var problemLine: some View {
        if let listProblem {
            ConnectSheetLine(symbol: "exclamationmark.triangle.fill", text: listProblem)
        }
    }

    /// No shortcut on "Disconnect": a stray Return takes nothing away.
    private var disconnect: some View {
        ConnectSheetFrame(title: String(localized: copy.disconnect.prompt), tile: tile) {
            ConnectSheetText(text: String(localized: copy.disconnect.detail))
        } actions: {
            dismiss(ConnectSheetWords.cancel)
            ConnectedAppsButton(title: String(localized: copy.disconnect.confirmTitle), kind: .primary) {
                perform(.disconnect)
            }
        }
    }

    /// "Cancel", "Later" or "Close": Esc.
    private func dismiss(_ title: String) -> some View {
        ConnectedAppsButton(title: title, kind: .plain, shortcut: .cancelAction) { perform(.cancel) }
    }
}

/// The targets of an account as a list to mark one of; from eight it scrolls.
struct ConnectedTargetList: View {
    static let scrollsFrom = 8

    let targets: [AccountTarget]
    let markedID: String?
    let mark: (String) -> Void

    @Environment(\.lintelTextSize) private var textSize

    private var rowHeight: CGFloat { 34 * textSize.scale }

    var body: some View {
        Group {
            if targets.count < Self.scrollsFrom {
                rows
            } else {
                // Most of the eighth name shows that the list goes on; a row is its height and its divider.
                ScrollView { rows }.frame(height: (rowHeight + 1) * 7.65)
            }
        }
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.row))
        .overlay(RoundedRectangle(cornerRadius: LintelRadius.row).strokeBorder(LintelBrand.hairline))
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(targets) { target in
                if target.id != targets.first?.id { LintelDivider() }
                row(target)
            }
        }
    }

    private func row(_ target: AccountTarget) -> some View {
        let isMarked = target.id == markedID
        return Button {
            mark(target.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isMarked ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isMarked ? LintelBrand.accent : LintelBrand.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: target.title)
                    .fontWeight(isMarked ? .semibold : .regular)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(textSize.lintelFont(.body))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isMarked ? .isSelected : [])
    }
}
