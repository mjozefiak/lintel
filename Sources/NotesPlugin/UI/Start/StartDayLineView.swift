import LintelKit
import LintelUI
import SwiftUI

/// The line of the day (mockup `.axis`): the meetings of today where they stood on the clock, with a mark for now; in
/// a narrow section the same as a list. Titles are drawn through `shown`, so Hide content masks them in the blocks,
/// the tooltips, the "+N" menu and for VoiceOver alike.
struct StartDayLineView: View {
    let items: [StartDayItem]
    let now: Date
    let presentation: NoteRowPresentation
    let isNarrow: Bool
    /// The meeting the column of actions is filtered to.
    var selected: NoteKey?
    let shown: (String) -> String
    let open: (NoteKey) -> Void

    @Environment(\.lintelTextSize) private var textSize
    /// The line's measured width; before the first measure a usual one, so nothing is drawn on top of itself.
    @State private var width: CGFloat = 800

    var body: some View {
        Group {
            if isNarrow { list } else { line }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Today’s meetings", comment: "Start: the meetings recorded today"))
    }

    // MARK: Line

    private var blockHeight: CGFloat { 46 * textSize.scale }
    private var laneGap: CGFloat { 6 }
    private var chipHeight: CGFloat { 22 * textSize.scale }

    private var line: some View {
        let width = max(1, self.width)
        let layout = StartDayLine.make(
            items: items, now: now, calendar: presentation.calendar,
            minimumWidth: Double(96 * textSize.scale / width))
        let top = LintelSpacing.s
        let lanesHeight = CGFloat(layout.lanes) * blockHeight + CGFloat(layout.lanes - 1) * laneGap
        let chips = layout.overflow.isEmpty ? 0 : chipHeight + LintelSpacing.xs
        let axis = top + lanesHeight + chips + LintelSpacing.s
        let height = axis + 22 * textSize.scale
        return ZStack(alignment: .topLeading) {
            LintelDivider()
                .offset(y: axis)
            ForEach(layout.blocks) { block in
                self.block(block.item)
                    .frame(width: max(1, CGFloat(block.width) * width - LintelSpacing.xs), height: blockHeight)
                    .offset(
                        x: CGFloat(block.from) * width, y: top + CGFloat(block.lane) * (blockHeight + laneGap))
            }
            ForEach(layout.overflow) { group in
                more(group)
                    .offset(
                        x: min(CGFloat(group.from) * width, width - 48 * textSize.scale),
                        y: top + lanesHeight + LintelSpacing.xs)
            }
            hourLabels(layout, width: width)
                .offset(y: axis + LintelSpacing.xs)
            if let mark = layout.now {
                RoundedRectangle(cornerRadius: 1)
                    .fill(LintelBrand.accent)
                    .frame(width: 2, height: axis + LintelSpacing.xs)
                    .offset(x: min(CGFloat(mark) * width, width - 2))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            self.width = $0
        }
        .overlay {
            if items.isEmpty {
                // Nothing to see but the axis: VoiceOver still hears that the day is empty.
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(
                        Text("No meetings recorded today.", comment: "Start: nothing was recorded today")
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    /// The hours under the line. Where the labels would touch, every second (or third) one is left out.
    private func hourLabels(_ layout: StartDayLine, width: CGFloat) -> some View {
        let count = max(1, layout.labels.count - 1)
        // "16:00" and "12:00 AM" need different room, so it comes from the longest label (7 pt a character at M).
        let longest = layout.labels.map { label(ofHour: $0).count }.max() ?? 5
        let labelWidth = CGFloat(longest * 7 + 8) * textSize.scale
        // The first and last labels stand against the edges and not on their hour, so a neighbour needs one and a
        // half widths to clear them.
        let step = StartDayLine.labelStep(room: width / CGFloat(count), labelWidth: labelWidth)
        let last = layout.hours.upperBound
        // The last hour is labelled when it falls on the step, so two labels never meet at the right edge.
        let hours = layout.labels.filter { ($0 - layout.hours.lowerBound) % step == 0 }
        return ZStack(alignment: .topLeading) {
            ForEach(hours, id: \.self) { hour in
                let x = CGFloat(layout.position(ofHour: hour)) * width
                let isFirst = hour == layout.hours.lowerBound
                let isLast = hour == last
                Text(verbatim: label(ofHour: hour))
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: labelWidth, alignment: isFirst ? .leading : isLast ? .trailing : .center)
                    .offset(x: isFirst ? 0 : isLast ? x - labelWidth : x - labelWidth / 2)
            }
        }
        .accessibilityHidden(true)
    }

    private func label(ofHour hour: Int) -> String {
        Self.label(ofHour: hour, presentation: presentation)
    }

    /// The name of an hour, not a moment of today: on the day the clocks move forward one hour does not exist, and
    /// would borrow the next one's name. So it is read in a zone without such days.
    static func label(ofHour hour: Int, presentation: NoteRowPresentation) -> String {
        var calendar = presentation.calendar
        calendar.timeZone = .gmt
        let date = Date(timeIntervalSince1970: TimeInterval(hour % 24 * 3_600))
        return NoteRowPresentation(calendar: calendar, locale: presentation.locale).time(date)
    }

    // MARK: Items

    private func spoken(_ item: StartDayItem) -> String {
        let words = "\(shown(item.title)), \(presentation.time(item.start)) – \(presentation.time(item.end))"
        return item.waiting.isEmpty ? words : "\(words), \(count(item))"
    }

    /// "2 actions": how many of the meeting's actions wait.
    private func count(_ item: StartDayItem) -> String {
        String(
            localized: "\(item.waiting.count) actions", locale: presentation.locale,
            comment: "Start: how many actions of a meeting wait, on the line of the day")
    }

    private func isSelected(_ item: StartDayItem) -> Bool {
        selected != nil && item.noteKey == selected
    }

    private func card(_ item: StartDayItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: shown(item.title))
                .font(textSize.lintelFont(.supportingStrong))
                .foregroundStyle(LintelBrand.ink)
                .lineLimit(1)
            // With waiting actions their number stands where the time did (mockup `.ev2.p`).
            Text(verbatim: item.waiting.isEmpty ? presentation.time(item.start) : count(item))
                .font(textSize.lintelFont(item.waiting.isEmpty ? .supporting : .supportingStrong))
                .foregroundStyle(item.waiting.isEmpty ? LintelBrand.secondaryText : LintelBrand.accentText)
                .lineLimit(1)
        }
        .padding(.horizontal, 11 * textSize.scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .clipShape(RoundedRectangle(cornerRadius: LintelRadius.row))
    }

    @ViewBuilder private func block(_ item: StartDayItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: LintelRadius.row)
        switch item.kind {
        case .recorded:
            Button {
                if let key = item.noteKey { open(key) }
            } label: {
                card(item)
                    .background(item.waiting.isEmpty ? LintelBrand.fill : LintelBrand.windowSelectionTint, in: shape)
                    .overlay { if isSelected(item) { shape.strokeBorder(LintelBrand.accent, lineWidth: 1) } }
            }
            .buttonStyle(.plain)
            .help(shown(item.title))
            .accessibilityLabel(Text(verbatim: spoken(item)))
            .accessibilityAddTraits(isSelected(item) ? .isSelected : [])
        case .calendar:
            card(item)
                .overlay { shape.strokeBorder(LintelBrand.secondaryText, style: StrokeStyle(dash: [4, 3])) }
                .accessibilityElement(children: .ignore)  // static: an event is not a button
                .accessibilityLabel(Text(verbatim: spoken(item)))
        }
    }

    /// "+2": the meetings that found no lane, as a menu, so keyboard and VoiceOver reach every one.
    private func more(_ group: StartDayLine.Overflow) -> some View {
        Menu {
            ForEach(group.items) { item in
                Button {
                    if let key = item.noteKey { open(key) }
                } label: {
                    Text(verbatim: "\(presentation.time(item.start))  \(shown(item.title))")
                }
            }
        } label: {
            Text(verbatim: "+\(group.items.count)")
                .font(textSize.lintelFont(.supportingStrong))
                .foregroundStyle(LintelBrand.ink)
                .monospacedDigit()
                .padding(.horizontal, LintelSpacing.s * textSize.scale)
                .frame(height: chipHeight)
                .background(LintelBrand.fill, in: Capsule())
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(
            Text(
                "\(group.items.count) more meetings",
                comment: "Start: the button that lists the meetings the line of the day has no room for"))
    }

    // MARK: List

    /// The start of one row, as wide as the widest of the list's, so the titles stand in one column.
    private func timeColumn(_ item: StartDayItem) -> some View {
        ZStack(alignment: .leading) {
            ForEach(items) { time($0).hidden() }
            time(item)
        }
    }

    private func time(_ item: StartDayItem) -> some View {
        Text(verbatim: presentation.time(item.start))
            .font(textSize.lintelFont(.supporting))
            .foregroundStyle(LintelBrand.secondaryText)
            .monospacedDigit()
            .fixedSize()
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Today’s meetings", comment: "Start: the meetings recorded today")
                .font(textSize.lintelFont(.sectionTitle))
                .foregroundStyle(LintelBrand.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, LintelSpacing.xs * textSize.scale)
            if items.isEmpty {
                Text("No meetings recorded today.", comment: "Start: nothing was recorded today")
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(items) { item in
                LintelDivider()
                Button {
                    if let key = item.noteKey { open(key) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: LintelSpacing.m * textSize.scale) {
                        timeColumn(item)
                        Text(verbatim: shown(item.title))
                            .font(textSize.lintelFont(.bodyMedium))
                            .foregroundStyle(LintelBrand.ink)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if !item.waiting.isEmpty {
                            Text(verbatim: count(item))
                                .font(textSize.lintelFont(.supportingStrong))
                                .foregroundStyle(LintelBrand.accentText)
                                .fixedSize()
                        }
                    }
                    .padding(.vertical, LintelSpacing.s * textSize.scale)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: spoken(item)))
                .accessibilityAddTraits(isSelected(item) ? .isSelected : [])
            }
        }
    }
}
