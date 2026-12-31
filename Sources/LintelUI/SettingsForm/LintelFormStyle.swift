import SwiftUI

/// Lintel's own settings container (spec `2026-12-23-settings-welcome`, "The container"): for every section its header,
/// one card with its rows and hairlines between them, and its footer. A section without rows is its header only. The
/// panes keep their `Section { }` code. It does not scroll: the host scrolls.
///
/// The form sets `SettingsLabeledContentStyle` and `SettingsToggleStyle` for its rows. It sets no font of its own: the
/// row styles give theirs to the labels. Neither reaches a sheet or a popover opened from a row
/// (`SettingsSheetStyleTests`).
public struct LintelFormStyle: FormStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        LintelForm(content: configuration.content)
    }
}

/// The body of `LintelFormStyle`.
struct LintelForm<Content: View>: View {
    let content: Content

    var body: some View {
        Group(sections: content) { sections in
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections) { section in
                    LintelFormSection(section: section)
                        .padding(.top, gap(above: section, first: sections.first?.id))
                }
            }
        }
        // The form is as tall as its rows, whatever height it is offered. A stack shares an offered height out between
        // its sections, and a row with a minimum height would then be lower than what it holds.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, LintelSpacing.l)
        .labeledContentStyle(SettingsLabeledContentStyle())
        .toggleStyle(SettingsToggleStyle())
        .environment(\.lintelSettingsNestedRow, false)
        #if DEBUG
        .coordinateSpace(.named(SettingsFormReport.space))
        #endif
    }

    private func gap(above section: SectionConfiguration, first: SectionConfiguration.ID?) -> CGFloat {
        if section.id == first { return 0 }
        return section.containerValues.lintelSettingsNearPrevious
            ? SettingsLayout.disclosureSpacing : SettingsLayout.sectionSpacing
    }
}

private struct LintelFormSection: View {
    let section: SectionConfiguration

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionTitleGap) {
            if !section.header.isEmpty {
                VStack(alignment: .leading, spacing: LintelSpacing.xs) {
                    // SwiftUI makes every view of a header a heading, also a search field or a button. Only the title,
                    // which says so itself (`settingsSectionHeader()`), stays one. A trait taken off here cannot be
                    // added back inside the view.
                    ForEach(section.header) { header in
                        header.accessibilityRemoveTraits(
                            header.containerValues.lintelSettingsSectionTitle ? [] : .isHeader)
                    }
                }
                .font(textSize.lintelFont(.bodyStrong))
                .foregroundStyle(LintelBrand.ink)
            }
            if !section.content.isEmpty { card }
            if !section.footer.isEmpty {
                VStack(alignment: .leading, spacing: LintelSpacing.xs) {
                    ForEach(section.footer) { $0 }
                }
                .font(textSize.lintelFont(.explanation))
                .foregroundStyle(LintelBrand.secondaryText)
            }
        }
        #if DEBUG
        .preference(key: SettingsFormReport.SectionsKey.self, value: [report])
        #endif
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: LintelRadius.card)
        return VStack(spacing: 0) {
            ForEach(Array(section.content.enumerated()), id: \.element.id) { index, subview in
                LintelFormRow(subview: subview, isFirst: index == 0, isLast: index == section.content.count - 1)
            }
        }
        .background(LintelBrand.card, in: shape)
        .overlay(shape.strokeBorder(LintelBrand.hairline, lineWidth: 1))
        #if DEBUG
        .settingsFormFrame(.card)
        #endif
        .accessibilityElement(children: .contain)
    }

    #if DEBUG
    private var report: SettingsFormReport.Section {
        SettingsFormReport.Section(
            headers: section.header.count, footers: section.footer.count,
            rows: section.content.map {
                SettingsFormReport.Row(
                    isNote: $0.containerValues.lintelSettingsNote,
                    isToEdges: $0.containerValues.lintelSettingsRowToEdges)
            })
    }
    #endif
}

/// One row: the inset, the height and the hairline above it. They are here and not in the row styles.
private struct LintelFormRow: View {
    let subview: Subview
    let isFirst: Bool
    let isLast: Bool

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        let values = subview.containerValues
        let toEdges = values.lintelSettingsRowToEdges
        // A note with no row above it is an ordinary row.
        let isNote = values.lintelSettingsNote && !isFirst
        let padding = SettingsLayout.rowVerticalPadding
        subview
            .padding(.horizontal, toEdges ? 0 : SettingsLayout.rowInset)
            .padding(.top, toEdges || isNote ? 0 : padding)
            .padding(.bottom, toEdges ? 0 : padding)
            .frame(
                maxWidth: .infinity,
                minHeight: toEdges || isNote ? nil : (SettingsLayout.rowMinimumHeight * textSize.scale).rounded(),
                alignment: .leading
            )
            .clipShape(clip(toEdges: toEdges))
            .overlay(alignment: .top) {
                if !isFirst && !isNote {
                    LintelDivider().padding(.horizontal, SettingsLayout.rowInset)
                }
            }
            #if DEBUG
        .settingsFormFrame(.row)
            #endif
    }

    /// A row to the edges keeps the card's corners. Every other row is not clipped: its shape reaches past it, so a
    /// focus ring is not cut.
    private func clip(toEdges: Bool) -> AnyShape {
        guard toEdges else { return AnyShape(Rectangle().inset(by: -LintelRadius.card)) }
        let radius = LintelRadius.card
        return AnyShape(
            UnevenRoundedRectangle(
                topLeadingRadius: isFirst ? radius : 0, bottomLeadingRadius: isLast ? radius : 0,
                bottomTrailingRadius: isLast ? radius : 0, topTrailingRadius: isFirst ? radius : 0))
    }
}

#if DEBUG
/// What the form drew, for its tests: the sections in order and the frames of the cards and rows in the form's own
/// coordinates.
enum SettingsFormReport {
    static let space = "lintel.settings.form"

    struct Row: Equatable {
        var isNote: Bool
        var isToEdges: Bool
    }

    struct Section: Equatable {
        var headers: Int
        var footers: Int
        var rows: [Row]
    }

    struct Frame: Equatable {
        enum Kind: Equatable {
            case card
            case row
        }

        var kind: Kind
        var rect: CGRect
    }

    struct SectionsKey: PreferenceKey {
        static var defaultValue: [Section] { [] }
        static func reduce(value: inout [Section], nextValue: () -> [Section]) {
            value += nextValue()
        }
    }

    struct FramesKey: PreferenceKey {
        static var defaultValue: [Frame] { [] }
        static func reduce(value: inout [Frame], nextValue: () -> [Frame]) {
            value += nextValue()
        }
    }
}

extension View {
    fileprivate func settingsFormFrame(_ kind: SettingsFormReport.Frame.Kind) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: SettingsFormReport.FramesKey.self,
                    value: [
                        SettingsFormReport.Frame(kind: kind, rect: proxy.frame(in: .named(SettingsFormReport.space)))
                    ])
            }
        }
    }
}
#endif
