import SwiftUI

/// The measurements of the welcome screen's single column (spec `2026-12-23-settings-welcome`, "Welcome"): a 600 pt
/// window as high as its content, at least 420 pt, content inset 40 pt on the sides.
public nonisolated enum WelcomeLayout {
    public static let width: CGFloat = 600
    /// A 420 pt window less the title bar, which SwiftUI keeps as the top safe area.
    public static let minHeight: CGFloat = 388
    public static let contentInset: CGFloat = 40
    /// Hum on the first page and the last one.
    public static let humSize: CGFloat = 112
    /// The gap between the line under the heading and the step's controls.
    public static let controlsSpacing: CGFloat = LintelSpacing.l
    /// The gap between a step's card and a note beside it.
    public static let itemSpacing: CGFloat = LintelSpacing.m
}

/// One page of the welcome screen, shared by the shell's pages and every plugin's onboarding step: the heading, one
/// explanatory line in `secondaryText`, the step's controls, and below a hairline the footer. A page with `hum` (the
/// first and the last) is centred and has Hum over its heading. A plugin step supplies only its controls
/// (`OnboardingStep.makeView`) and its line (`OnboardingStep.text`).
///
/// The page is as high as its content. Above `maxHeight` (the visible height of the screen) the content scrolls and
/// the footer stays.
public struct WelcomeStepLayout<Content: View, Footer: View>: View {
    private let heading: String
    private let text: String?
    private let accessibilityLabel: String
    private let hum: HumPose?
    private let maxHeight: CGFloat
    private let content: Content
    private let footer: Footer
    @Environment(\.lintelTextSize) private var textSize

    public init(
        heading: String,
        text: String?,
        accessibilityLabel: String,
        hum: HumPose? = nil,
        maxHeight: CGFloat = .infinity,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.heading = heading
        self.text = text
        self.accessibilityLabel = accessibilityLabel
        self.hum = hum
        self.maxHeight = maxHeight
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        WelcomePageLayout(maxHeight: maxHeight, isCentred: hum != nil) {
            ScrollView {
                page
            }
            // A new page starts at its top, wherever the one before was scrolled to.
            .id(heading)
            .scrollBounceBehavior(.basedOnSize)
            // Scrolled text never shows under the window's buttons.
            .clipped()
            VStack(spacing: 0) {
                LintelDivider()
                footer
            }
        }
        // Text without its own font (the page's line) is the body size at the text size.
        .font(textSize.font(.body))
    }

    private var page: some View {
        VStack(alignment: hum == nil ? .leading : .center, spacing: 0) {
            if let hum {
                HumView(hum, size: WelcomeLayout.humSize)
                    .padding(.bottom, LintelSpacing.l)
            }
            Text(heading)
                .font(textSize.lintelFont(.screenTitle))
                .foregroundStyle(LintelBrand.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, LintelSpacing.s)
            if let text {
                Text(text)
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(hum == nil ? .leading : .center)
        .padding(.horizontal, WelcomeLayout.contentInset)
        .padding(.top, LintelSpacing.s)
        .padding(.bottom, LintelSpacing.xl)
        .frame(maxWidth: .infinity, alignment: hum == nil ? .leading : .center)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// The height of a welcome page: its content and footer, at least `WelcomeLayout.minHeight`, at most `maxHeight`.
/// The footer stands at the bottom. A centred page stands in the middle of the room above it.
private struct WelcomePageLayout: Layout {
    let maxHeight: CGFloat
    let isCentred: Bool

    private static func height(of subview: LayoutSubview) -> CGFloat {
        subview.sizeThatFits(ProposedViewSize(width: WelcomeLayout.width, height: nil)).height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = subviews.reduce(CGFloat(0)) { $0 + Self.height(of: $1) }
        return CGSize(width: WelcomeLayout.width, height: min(max(natural, WelcomeLayout.minHeight), maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let footer = Self.height(of: subviews[1])
        let room = max(bounds.height - footer, 0)
        let content = isCentred ? min(Self.height(of: subviews[0]), room) : room
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + (room - content) / 2),
            proposal: ProposedViewSize(width: bounds.width, height: content))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.maxY - footer),
            proposal: ProposedViewSize(width: bounds.width, height: footer))
    }
}

/// The footer of a welcome page: Skip and Back as quiet buttons on the left, the one filled button on the right.
/// Return is the filled button, Escape is Skip.
public struct WelcomeFooterBar: View {
    private let skip: (() -> Void)?
    private let back: (() -> Void)?
    private let isBackEnabled: Bool
    private let primaryTitle: String
    private let primary: () -> Void

    public init(
        skip: (() -> Void)?, back: (() -> Void)?, isBackEnabled: Bool = true, primaryTitle: String,
        primary: @escaping () -> Void
    ) {
        self.skip = skip
        self.back = back
        self.isBackEnabled = isBackEnabled
        self.primaryTitle = primaryTitle
        self.primary = primary
    }

    public var body: some View {
        HStack(spacing: LintelSpacing.xs) {
            if let skip {
                Button(action: skip) {
                    Text("Skip", comment: "Welcome screen button that skips a step")
                }
                .buttonStyle(LintelPlainButtonStyle())
                .keyboardShortcut(.cancelAction)
                .help(
                    Text(
                        "Skip this step. You can change it later in Settings.",
                        comment: "Welcome screen: help of the Skip button"))
            }
            if let back {
                Button(action: back) {
                    Text("Back", comment: "Welcome screen button that shows the previous step")
                }
                .buttonStyle(LintelPlainButtonStyle())
                .disabled(!isBackEnabled)
            }
            Spacer()
            Button(action: primary) {
                Text(primaryTitle)
            }
            .buttonStyle(LintelPrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, LintelSpacing.xl)
        .padding(.vertical, LintelSpacing.m)
    }
}

/// The controls of an onboarding step: one card with a row per `WelcomeStepItem`, hairlines between the rows. A
/// `WelcomeStepNote` stands outside the card, where it is written. Buttons are secondary unless they set their own.
public struct WelcomeStepColumn<Content: View>: View {
    private let content: Content
    @Environment(\.lintelTextSize) private var textSize

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// A card with its rows, or one note.
    private struct Block: Identifiable {
        let id: Subview.ID
        let isNote: Bool
        var parts: [Subview]
    }

    private static func blocks(_ parts: SubviewsCollection) -> [Block] {
        var blocks: [Block] = []
        for part in parts {
            let isNote = part.containerValues.lintelWelcomeStepNote
            if !isNote, let last = blocks.last, !last.isNote {
                blocks[blocks.count - 1].parts.append(part)
            } else {
                blocks.append(Block(id: part.id, isNote: isNote, parts: [part]))
            }
        }
        return blocks
    }

    public var body: some View {
        Group(subviews: content) { parts in
            VStack(alignment: .leading, spacing: WelcomeLayout.itemSpacing) {
                ForEach(Self.blocks(parts)) { block in
                    if block.isNote {
                        ForEach(block.parts) { $0 }
                    } else {
                        card(block.parts)
                    }
                }
            }
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, WelcomeLayout.controlsSpacing)
    }

    private func card(_ parts: [Subview]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(parts) { part in
                if part.id != parts.first?.id {
                    LintelDivider()
                        .padding(.horizontal, SettingsLayout.rowInset)
                }
                part
                    .padding(.vertical, SettingsLayout.rowVerticalPadding)
                    .frame(
                        maxWidth: .infinity, minHeight: SettingsLayout.rowMinimumHeight * textSize.scale,
                        alignment: .leading
                    )
                    .padding(.horizontal, SettingsLayout.rowInset)
            }
        }
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.card))
        .overlay {
            RoundedRectangle(cornerRadius: LintelRadius.card)
                .strokeBorder(LintelBrand.hairline, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

extension ContainerValues {
    /// A `WelcomeStepNote`: it stands outside the step's card.
    @Entry var lintelWelcomeStepNote: Bool = false
}

/// One row of an onboarding step: what it is for, then its control, or once it is done a checkmark in `status.ok`
/// with "Done" (or the part's own `doneText`). The control stands beside the words while there is room
/// (`SettingsRowLayout`).
public struct WelcomeStepItem<Control: View>: View {
    private let text: Text
    private let isDone: Bool
    private let doneText: Text?
    private let control: Control
    @Environment(\.lintelTextSize) private var textSize

    public init(_ text: Text, isDone: Bool = false, doneText: Text? = nil, @ViewBuilder control: () -> Control) {
        self.text = text
        self.isDone = isDone
        self.doneText = doneText
        self.control = control()
    }

    public var body: some View {
        SettingsRowLayout(textSize: textSize) {
            text
                .foregroundStyle(LintelBrand.ink)
                .fixedSize(horizontal: false, vertical: true)
                .settingsRowLabel()
            if isDone {
                WelcomeStepDone(doneText)
            } else {
                control
            }
        }
        .accessibilityElement(children: .contain)
    }
}

extension WelcomeStepItem where Control == EmptyView {
    /// A part with nothing to do, only text (for example what is never recorded).
    public init(_ text: Text) {
        self.init(text) { EmptyView() }
    }
}

/// The finished state of a `WelcomeStepItem`.
public struct WelcomeStepDone: View {
    private let text: Text?

    public init(_ text: Text? = nil) {
        self.text = text
    }

    public var body: some View {
        Label {
            (text ?? Text("Done", comment: "Onboarding status of a finished step"))
                .foregroundStyle(LintelBrand.secondaryText)
        } icon: {
            Image(systemName: "checkmark")
                .foregroundStyle(LintelBrand.statusOk)
                .accessibilityHidden(true)
        }
    }
}

/// A side note beside a step's card: callout size in `secondaryText`.
public struct WelcomeStepNote: View {
    private let text: Text
    @Environment(\.lintelTextSize) private var textSize

    public init(_ text: Text) {
        self.text = text
    }

    public var body: some View {
        text
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .containerValue(\.lintelWelcomeStepNote, true)
    }
}
