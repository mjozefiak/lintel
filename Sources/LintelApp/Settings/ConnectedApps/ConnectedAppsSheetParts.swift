import LintelUI
import SwiftUI

/// The frame of every connect sheet (prototype `.sheet`): the title, the content and the buttons on the right.
struct ConnectSheetFrame<Content: View, Actions: View>: View {
    let title: String
    var width: CGFloat = ConnectSheetLayout.width
    /// The actions place their own `Spacer` (a button on the left, as "Remove…").
    var spreadsActions = false
    /// The app's tile before the title.
    var tile: ConnectedAppTile.Content?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10 * textSize.scale) {
                if let tile { ConnectedAppTile(content: tile) }
                Text(verbatim: title)
                    .font(textSize.lintelFont(.columnTitle))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            content
            HStack(spacing: 8) {
                if !spreadsActions { Spacer(minLength: 0) }
                actions
            }
            // A button that is off while a check runs keeps words that can be read.
            .lintelReadableDisabledButtons()
        }
        .foregroundStyle(LintelBrand.ink)
        .padding(20)
        .frame(width: width)
        .presentationBackground(LintelBrand.windowBackground)
        .background(LintelBrand.windowBackground)
    }
}

enum ConnectSheetLayout {
    static let width: CGFloat = 420
    static let wideWidth: CGFloat = 480
}

/// A sentence or two of the sheet.
struct ConnectSheetText: View {
    let text: String
    var secondary = false

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Text(verbatim: text)
            .font(textSize.font(secondary ? .callout : .body))
            .foregroundStyle(secondary ? LintelBrand.secondaryText : LintelBrand.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One labelled field. The border turns attention when the value was refused; the reason is always also in words.
struct ConnectSheetField: View {
    let label: String
    let placeholder: String
    var isSecure = false
    var isRefused = false
    /// A sentence under the field, for what does not fit inside it.
    var hint: String?
    @Binding var text: String

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.xs) {
            Text(verbatim: label)
                .font(textSize.lintelFont(.bodyMedium))
                .foregroundStyle(LintelBrand.secondaryText)
                .accessibilityHidden(true)
            field
                .textFieldStyle(.plain)
                .font(textSize.font(.body))
                .padding(.horizontal, 8)
                .frame(minHeight: LintelButtonMetrics.height(textSize))
                .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.field))
                .overlay {
                    RoundedRectangle(cornerRadius: LintelRadius.field)
                        .strokeBorder(
                            isRefused ? LintelBrand.statusError : LintelBrand.hairline, lineWidth: isRefused ? 1.5 : 1)
                }
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityHint(Text(verbatim: hint ?? ""))
            if let hint {
                ConnectSheetText(text: hint, secondary: true)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var field: some View {
        let prompt = Text(verbatim: placeholder).foregroundStyle(LintelBrand.secondaryText)
        if isSecure {
            SecureField("", text: $text, prompt: prompt)
        } else {
            LintelLineField("", text: $text, prompt: prompt)
        }
    }
}

/// A framed note or error: a symbol, a title in words and one explanation.
struct ConnectSheetNotice: View {
    enum Kind {
        case error, limit
    }

    let kind: Kind
    let title: String
    let detail: String

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: kind == .error ? "exclamationmark.triangle.fill" : "lock.fill")
                .foregroundStyle(kind == .error ? LintelBrand.statusError : LintelBrand.statusAttention)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).fontWeight(.semibold)
                Text(verbatim: detail).foregroundStyle(LintelBrand.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(textSize.font(.callout))
        .padding(10)
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LintelBrand.hairline))
        .accessibilityElement(children: .combine)
    }
}

/// A short line with a symbol: a success, or what the key is used for.
struct ConnectSheetLine: View {
    let symbol: String
    var isSuccess = false
    let text: String

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(isSuccess ? LintelBrand.statusOk : LintelBrand.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .foregroundStyle(isSuccess ? LintelBrand.ink : LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(textSize.font(.callout))
    }
}

/// A wait with a spinner: the browser sign-in or a check in progress.
struct ConnectSheetWait<Below: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var below: Below

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            LintelRing(.processing(progress: nil), baseSize: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(textSize.font(.body, weight: .semibold))
                if let detail {
                    Text(verbatim: detail)
                        .font(textSize.font(.callout))
                        .foregroundStyle(LintelBrand.secondaryText)
                }
                below
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

extension ConnectSheetWait where Below == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}
