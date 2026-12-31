import AppKit
import LintelUI
import SwiftUI

/// What the About window shows, read from the app bundle.
struct AboutInfo: Equatable {
    static let websiteURL = URL(string: "https://lintelapp.com")
    static let sourceURL = URL(string: "https://github.com/mjozefiak/lintel")
    static let noticesResource = "THIRD_PARTY_NOTICES"

    /// `CFBundleShortVersionString` and `CFBundleVersion`; `nil` for an unbundled build (`swift run`).
    let version: String?
    let build: String?
    let copyright: String?
    /// The contents of `THIRD_PARTY_NOTICES.txt`; `nil` when the bundle has no copy (`swift run`).
    let notices: String?

    init(version: String?, build: String?, copyright: String?, notices: String?) {
        self.version = version
        self.build = build
        self.copyright = copyright
        self.notices = notices
    }

    init(bundle: Bundle) {
        let info = bundle.infoDictionary ?? [:]
        let notices = bundle.url(forResource: Self.noticesResource, withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        self.init(
            version: info["CFBundleShortVersionString"] as? String,
            build: info["CFBundleVersion"] as? String,
            copyright: info["NSHumanReadableCopyright"] as? String,
            notices: notices
        )
    }

    var versionText: String {
        guard let version else {
            return String(localized: "Development build", comment: "About window: version of an unbundled build")
        }
        guard let build else {
            return String(localized: "Version \(version)", comment: "About window: version without a build number")
        }
        return String(localized: "Version \(version) (\(build))", comment: "About window: version and build number")
    }
}

/// The About window (menu bar → About Lintel): version, licence, links and the third-party notices that
/// the licences of the bundled libraries require (`Resources/THIRD_PARTY_NOTICES.txt`). Replaces the
/// standard About panel: its Credits area could hold the notices, but this window also gives the links, a
/// labelled, selectable notices view and a layout that tests can check.
final class AboutWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let info: AboutInfo

    /// False in QA mode: the window is ordered front without activating Lintel.
    var activatesApp = true

    init(info: AboutInfo = AboutInfo(bundle: .main)) {
        self.info = info
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let controller = NSHostingController(
                rootView: AboutView(info: info).lintelTextSize(AppTextSize.current()).lintelBrand())
            controller.sizingOptions = [.preferredContentSize]
            let window = ShellWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable]
            window.title = String(localized: "About Lintel", comment: "Menu bar menu item that opens the About window")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        if activatesApp {
            NSApp.activate()
            window?.makeKeyAndOrderFront(nil)
        } else {
            window?.orderFrontRegardless()
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

struct AboutView: View {
    let info: AboutInfo
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.l) {
            HStack(alignment: .center, spacing: LintelSpacing.l) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LintelSpacing.xxs) {
                    Text(verbatim: "Lintel")
                        .font(textSize.lintelFont(.screenTitle))
                        .accessibilityAddTraits(.isHeader)
                    Text(info.versionText)
                        .font(textSize.lintelFont(.supporting))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .textSelection(.enabled)
                    Text(
                        "Search, paste and dictate. By default, all on your Mac.",
                        comment: "About window: one-line description"
                    )
                    .font(textSize.lintelFont(.body))
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: LintelSpacing.l) {
                if let url = AboutInfo.websiteURL {
                    Link(destination: url) {
                        Text("Website", comment: "About window: link to the landing page")
                    }
                }
                if let url = AboutInfo.sourceURL {
                    Link(destination: url) {
                        Text("Source Code", comment: "About window: link to the GitHub repository")
                    }
                }
            }
            .font(textSize.lintelFont(.supportingStrong))
            .foregroundStyle(LintelBrand.accentText)
            VStack(alignment: .leading, spacing: LintelSpacing.s) {
                Text("Third-Party Notices", comment: "About window: section title")
                    .font(textSize.lintelFont(.bodyStrong))
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    Text(verbatim: info.notices ?? AboutView.missingNotices)
                        .font(.system(size: textSize.pointSize(.explanation), design: .monospaced))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(LintelSpacing.m)
                }
                .frame(height: 220)
                .background(LintelBrand.card)
                .clipShape(RoundedRectangle(cornerRadius: LintelRadius.card))
                .overlay {
                    RoundedRectangle(cornerRadius: LintelRadius.card)
                        .strokeBorder(LintelBrand.hairline)
                }
                .accessibilityLabel(Text("Third-Party Notices", comment: "About window: section title"))
            }
            if let copyright = info.copyright {
                Text(verbatim: copyright)
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
        }
        .foregroundStyle(LintelBrand.ink)
        .padding(LintelSpacing.xl)
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
        .background(LintelBrand.windowBackground)
    }

    static var missingNotices: String {
        String(
            localized: "The notices are in THIRD_PARTY_NOTICES.txt in the app bundle and in the source repository.",
            comment: "About window: shown when the notices file is missing from the bundle"
        )
    }
}
