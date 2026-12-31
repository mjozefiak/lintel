import LintelUI
import SwiftUI

/// The dictation numbers at the bottom of Start (mockup `.sea`): the words of this week, then pace and days in a row,
/// beside a bar for each of the last 30 days. Pointing at a bar shows that day in place of the two lines. A day without
/// words is a dot, and the whole wave is one sentence for VoiceOver.
struct StartNumbersView: View {
    let numbers: StartNumbers
    /// One column: the words over the wave.
    let isNarrow: Bool
    /// Less room beside the words than the mockup's widest window has.
    let isCompact: Bool

    @Environment(\.lintelTextSize) private var textSize
    @State private var pointed: Int?

    /// `pointed` is the bar the pointer starts on: only the design gallery and tests give one.
    init(numbers: StartNumbers, isNarrow: Bool, isCompact: Bool, pointed: Int? = nil) {
        self.numbers = numbers
        self.isNarrow = isNarrow
        self.isCompact = isCompact
        _pointed = State(initialValue: pointed)
    }

    private var barWidth: CGFloat { isNarrow || isCompact ? 4 : 6 }
    private static let waveHeight: CGFloat = 72
    private static let tallestBar: CGFloat = 68

    var body: some View {
        let layout =
            isNarrow
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LintelSpacing.s))
            : AnyLayout(HStackLayout(spacing: LintelSpacing.xl))
        layout {
            words
                .frame(width: isNarrow ? nil : (isCompact ? 190 : 230) * textSize.scale, alignment: .leading)
            wave
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var words: some View {
        let day = pointed.flatMap { index in numbers.bars.first { $0.id == index } }
        return VStack(alignment: .leading, spacing: LintelSpacing.xxs) {
            Text(verbatim: day?.words ?? numbers.headline)
                .font(textSize.lintelFont(.sectionTitle))
                .foregroundStyle(LintelBrand.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = day?.date ?? numbers.detail {
                Text(verbatim: detail)
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var wave: some View {
        HStack(spacing: 0) {
            ForEach(numbers.bars) { bar in
                let isLit = bar.id == pointed || bar.id == numbers.bars.count - 1
                // A dot is as tall as it is wide; a day with words is always taller, however few they are.
                let height = bar.share > 0 ? max(barWidth + 4, Self.tallestBar * bar.share) : barWidth
                RoundedRectangle(cornerRadius: barWidth / 2, style: .circular)
                    .fill(LintelBrand.accent)
                    .opacity(isLit ? 1 : 0.42)
                    .frame(width: barWidth, height: height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside {
                            pointed = bar.id
                        } else if pointed == bar.id {
                            pointed = nil
                        }
                    }
            }
        }
        .frame(height: Self.waveHeight)
        .accessibilityElement(children: .ignore)  // static: nothing to press
        .accessibilityLabel(Text(verbatim: numbers.spoken))
        .accessibilityAddTraits(.isImage)
    }
}
