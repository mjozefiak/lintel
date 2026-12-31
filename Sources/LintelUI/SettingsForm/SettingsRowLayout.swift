import SwiftUI

/// The layout of one settings row: the label on the left, its controls on the right. The controls stay beside the
/// label while they fit in one line and leave the label at least `SettingsLayout.rowLabelMinimumWidth` (times the text
/// scale). Otherwise they stand under the label, on its leading edge, in one line, and in as many lines as they need
/// when one is too narrow, so a button's text never breaks (spec `2026-12-23-settings-welcome`, "The container").
///
/// A control is as wide as it says, with two exceptions. A field marked `settingsField()` narrows beside its label
/// before it goes under it. A control that would take any width but asks for less than
/// `SettingsLayout.growingControlMinimumWidth` (a progress bar, a slider) gets that much.
///
/// The label is the subview marked with `settingsRowLabel()`; every other subview is a control. A row of buttons
/// without a label has no marked subview, and an empty label counts as none. Heights and insets of a row come from
/// `LintelFormStyle`, not from here.
public struct SettingsRowLayout: Layout {
    /// Where the controls stand.
    public enum Arrangement: Equatable, Sendable {
        /// In one line beside the label.
        case beside
        /// In one line under the label.
        case under
        /// In several lines under the label.
        case wrapped
    }

    private let labelMinimum: CGFloat
    private let hugs: Bool

    public init(textSize: TextSize) {
        self.init(textSize: textSize, hugs: false)
    }

    /// - Parameter hugs: a row inside another row takes no more than its own one-line width.
    init(textSize: TextSize, hugs: Bool) {
        labelMinimum = (SettingsLayout.rowLabelMinimumWidth * textSize.scale).rounded()
        self.hugs = hugs
    }

    /// The arrangement for a row of `width`, from the least one-line width of each control.
    static func arrangement(
        width: CGFloat, controlWidths: [CGFloat], hasLabel: Bool, labelMinimum: CGFloat
    ) -> Arrangement {
        guard !controlWidths.isEmpty else { return .beside }
        let line = lineWidth(controlWidths)
        let beside = hasLabel ? width - SettingsLayout.rowLabelGap - line >= labelMinimum : line <= width
        if beside { return .beside }
        return line <= width ? .under : .wrapped
    }

    private static func lineWidth(_ widths: [CGFloat]) -> CGFloat {
        widths.reduce(0, +) + SettingsLayout.rowControlGap * CGFloat(max(widths.count - 1, 0))
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        plan(width: proposal.width, subviews: subviews).size
    }

    public func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let plan = plan(width: bounds.width, subviews: subviews)
        for (index, frame) in plan.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                proposal: ProposedViewSize(frame.size))
        }
    }

    private struct Plan {
        var size: CGSize
        /// One frame per subview, from the row's top leading corner.
        var frames: [CGRect]
    }

    /// One control: how wide it wants to be, and how narrow it may be beside the label.
    private struct Control {
        var index: Int
        var least: CGFloat
        var ideal: CGSize
    }

    private static func control(_ index: Int, _ subview: LayoutSubview) -> Control {
        let ideal = subview.sizeThatFits(.unspecified)
        if subview[SettingsShrinkableKey.self] {
            let least = subview.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
            return Control(index: index, least: min(least, ideal.width), ideal: ideal)
        }
        let floor = SettingsLayout.growingControlMinimumWidth
        if ideal.width < floor {
            // It takes the width it is offered: offered nothing, it would collapse.
            let offered = subview.sizeThatFits(ProposedViewSize(width: floor, height: nil))
            if offered.width >= floor { return Control(index: index, least: floor, ideal: offered) }
        }
        return Control(index: index, least: ideal.width, ideal: ideal)
    }

    private func plan(width proposed: CGFloat?, subviews: Subviews) -> Plan {
        var label: Int?
        var labelWidth: CGFloat = 0
        var controls: [Control] = []
        for index in subviews.indices {
            if subviews[index][SettingsRowLabelKey.self] {
                let width = subviews[index].sizeThatFits(.unspecified).width
                if width > 0 {
                    label = index
                    labelWidth = width
                }
            } else {
                controls.append(Self.control(index, subviews[index]))
            }
        }
        var frames = [CGRect](repeating: .zero, count: subviews.count)
        let idealLine = Self.lineWidth(controls.map(\.ideal.width))
        let natural =
            label == nil
            ? idealLine : labelWidth + (controls.isEmpty ? 0 : SettingsLayout.rowLabelGap + idealLine)
        var width = proposed.flatMap { $0.isFinite ? $0 : nil } ?? natural
        if hugs { width = min(width, natural) }
        // Given exactly the width it asked for, a row keeps one line: its label needs no more than it has.
        let minimum = abs(width - natural) < 0.5 ? min(labelMinimum, labelWidth) : labelMinimum
        let arrangement = Self.arrangement(
            width: width, controlWidths: controls.map(\.least), hasLabel: label != nil, labelMinimum: minimum)

        // Beside the label or in a line, a control that may be narrower than it wants takes what is left.
        let room =
            arrangement == .beside && label != nil ? width - SettingsLayout.rowLabelGap - minimum : width
        var spare = max(room - Self.lineWidth(controls.map(\.least)), 0)
        let sizes: [CGSize] = controls.map { control in
            let given: CGFloat
            if arrangement == .wrapped {
                given = min(control.ideal.width, width)
            } else {
                let more = min(control.ideal.width - control.least, spare)
                spare -= more
                given = control.least + more
            }
            guard given < control.ideal.width else { return control.ideal }
            return subviews[control.index].sizeThatFits(ProposedViewSize(width: given, height: nil))
        }
        let line = Self.lineWidth(sizes.map(\.width))
        let labelRoom =
            arrangement == .beside && !controls.isEmpty ? max(width - SettingsLayout.rowLabelGap - line, 0) : width
        let labelSize =
            label.map { subviews[$0].sizeThatFits(ProposedViewSize(width: labelRoom, height: nil)) } ?? .zero

        let height: CGFloat
        switch arrangement {
        case .beside:
            let lineHeight = sizes.map(\.height).max() ?? 0
            height = max(labelSize.height, lineHeight)
            if let label {
                frames[label] = CGRect(
                    origin: CGPoint(x: 0, y: (height - labelSize.height) / 2),
                    size: CGSize(width: labelRoom, height: labelSize.height))
            }
            var x = label == nil ? 0 : width - line
            for (control, size) in zip(controls, sizes) {
                frames[control.index] = CGRect(origin: CGPoint(x: x, y: (height - size.height) / 2), size: size)
                x += size.width + SettingsLayout.rowControlGap
            }
        case .under, .wrapped:
            if let label {
                frames[label] = CGRect(origin: .zero, size: CGSize(width: width, height: labelSize.height))
            }
            var y = label == nil ? 0 : labelSize.height + SettingsLayout.rowControlGap
            for positions in Self.lines(sizes.map(\.width), width: width) {
                let lineHeight = positions.map { sizes[$0].height }.max() ?? 0
                var x: CGFloat = 0
                for position in positions {
                    let size = sizes[position]
                    frames[controls[position].index] = CGRect(
                        origin: CGPoint(x: x, y: y + (lineHeight - size.height) / 2), size: size)
                    x += size.width + SettingsLayout.rowControlGap
                }
                y += lineHeight + SettingsLayout.rowControlGap
            }
            height = max(y - SettingsLayout.rowControlGap, 0)
        }
        return Plan(size: CGSize(width: width, height: height), frames: frames)
    }

    /// The positions of the controls line by line: each line takes as many as fit in `width`, and at least one.
    private static func lines(_ widths: [CGFloat], width: CGFloat) -> [[Int]] {
        var lines: [[Int]] = []
        var used: CGFloat = 0
        for (position, control) in widths.enumerated() {
            let added = used + SettingsLayout.rowControlGap + control
            if lines.isEmpty || added > width {
                lines.append([position])
                used = control
            } else {
                lines[lines.count - 1].append(position)
                used = added
            }
        }
        return lines
    }
}

private struct SettingsRowLabelKey: LayoutValueKey {
    static let defaultValue = false
}

/// A control that may be narrower than it wants to be, down to what it answers when offered nothing
/// (`settingsField()`).
struct SettingsShrinkableKey: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    /// Marks the label of a `SettingsRowLayout` row. Give it one view (a `VStack` for a title and its explanation).
    public func settingsRowLabel() -> some View { layoutValue(key: SettingsRowLabelKey.self, value: true) }
}
