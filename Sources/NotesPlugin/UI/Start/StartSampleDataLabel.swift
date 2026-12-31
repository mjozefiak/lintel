#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: says that what Start shows is invented. Every sample source of Start shows this one label
/// (`StartHost.showsSampleData`), so a picture of sample data is never taken for someone's own.
struct StartSampleDataLabel: View {
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Text("Sample data", comment: "Start, debug builds only: what the screen shows is invented")
            .font(textSize.lintelFont(.caption))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize()
            .padding(.horizontal, LintelSpacing.s)
            .padding(.vertical, LintelSpacing.xxs)
            .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: LintelRadius.small))
    }
}
#endif
