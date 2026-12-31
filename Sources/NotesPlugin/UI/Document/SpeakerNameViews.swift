import AppKit
import LintelKit
import LintelUI
import SwiftUI

/// Opens the menu of a speaker's name; a test takes its place, since a menu on screen blocks until it is closed.
struct SpeakerMenuPresenter {
    /// `closed` is called once the menu is gone, after the chosen item ran.
    var present: @MainActor (_ menu: NSMenu, _ anchor: NSView?, _ closed: @escaping @MainActor () -> Void) -> Void

    static var popUp: SpeakerMenuPresenter {
        SpeakerMenuPresenter { menu, anchor, closed in
            // After this turn: `popUp` runs its own event loop until the menu closes.
            Task { @MainActor in
                if let anchor, anchor.window != nil {
                    // The anchor is not flipped: under its bottom edge.
                    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
                }
                closed()
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var speakerMenuPresenter = SpeakerMenuPresenter.popUp
}

/// The menu of a speaker's name: "Rename…", and "This is me" when the note's owner offers it.
@MainActor enum SpeakerMenu {
    static func make(rename: @escaping @MainActor () -> Void, markSelf: (@MainActor () -> Void)?) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(
            SpeakerMenuItem(
                title: String(localized: "Rename…", comment: "Layouts window: changes the name of the selected layout"),
                symbol: "pencil", run: rename))
        if let markSelf {
            menu.addItem(
                SpeakerMenuItem(
                    title: String(
                        localized: "This is me", comment: "Meeting window button: mark this speaker as the user"),
                    symbol: "person.crop.circle.badge.checkmark", run: markSelf))
        }
        return menu
    }
}

final class SpeakerMenuItem: NSMenuItem {
    private var run: @MainActor () -> Void = {}

    init(title: String, symbol: String, run: @escaping @MainActor () -> Void) {
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        self.run = run
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
    }

    @MainActor @objc func choose() { run() }
}

/// The AppKit view behind a name, for the menu to hang from.
private final class SpeakerMenuAnchor {
    weak var view: NSView?
}

private struct SpeakerMenuAnchorView: NSViewRepresentable {
    let anchor: SpeakerMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

/// A speaker's name in the transcript that opens its menu: with a click, with Return, Space or ↓ on the focused
/// name, and with VoiceOver, which also gets the two choices as actions. The name is drawn verbatim.
struct SpeakerNameButton: View {
    let document: NoteDocumentModel
    let speaker: NoteSpeaker
    let name: String
    let place: SpeakerPlace
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.speakerMenuPresenter) private var presenter
    @State private var isHovered = false
    @State private var anchor = SpeakerMenuAnchor()
    @FocusState private var isFocused: Bool

    private var isActive: Bool { isHovered || isFocused || document.speakerNaming.menu == place }

    var body: some View {
        // The tint and the chevron reach outside the name's own room, so no line moves when they appear.
        let leading = 6 * textSize.scale
        let trailing = 16 * textSize.scale
        Text(verbatim: name)
            .font(textSize.lintelFont(.bodyStrong))
            .foregroundStyle(LintelBrand.ink)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .padding(.vertical, 2)
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.down")
                    .font(textSize.font(.caption2, weight: .semibold))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .padding(.trailing, 4 * textSize.scale)
                    .opacity(isActive ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .background(
                isActive ? LintelBrand.windowSelectionTint : Color.clear,
                in: RoundedRectangle(cornerRadius: LintelRadius.field)
            )
            .background(SpeakerMenuAnchorView(anchor: anchor))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture(perform: openMenu)
            .focusable()
            .focused($isFocused)
            .onKeyPress(keys: [.return, .space, .downArrow]) { _ in
                openMenu()
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityAddTraits(.isButton)
            // The whole name of one cut after two lines. Before the hint: the other way round it takes its place.
            .help(Text(verbatim: name))
            .accessibilityHint(Text("Rename this speaker", comment: "Meeting window: hint of a speaker's name"))
            .accessibilityAction(.default, openMenu)
            .accessibilityActions {
                Button {
                    document.beginRenaming(place)
                } label: {
                    Text("Rename…", comment: "Layouts window: changes the name of the selected layout")
                }
                if speaker.canMarkSelf {
                    Button {
                        document.markAsSelf(speaker.id)
                    } label: {
                        Text("This is me", comment: "Meeting window button: mark this speaker as the user")
                    }
                }
            }
            .padding(.leading, -leading)
            .padding(.trailing, -trailing)
            .padding(.vertical, -2)
    }

    private func openMenu() {
        let document = document
        let place = place
        var markSelf: (@MainActor () -> Void)?
        if speaker.canMarkSelf { markSelf = { document.markAsSelf(place.speakerID) } }
        document.speakerNaming.menu = place
        presenter.present(
            SpeakerMenu.make(rename: { document.beginRenaming(place) }, markSelf: markSelf), anchor.view
        ) {
            if document.speakerNaming.menu == place { document.speakerNaming.menu = nil }
        }
    }
}

/// The field a speaker's name turns into. An `NSTextField`, as in the meeting window (`MeetingsPlugin`, which Notes
/// never imports): SwiftUI's `TextField` focused from `onAppear` did not take the keyboard there. It takes it once
/// it is in a window; Return saves, Escape cancels, losing the keyboard saves like Return.
struct NoteSpeakerNameField: NSViewRepresentable {
    let text: String
    let font: NSFont
    var onChange: (String) -> Void = { _ in }
    var onReturn: () -> Void = {}
    var onEscape: () -> Void = {}
    var onFocusLost: () -> Void = {}

    func makeNSView(context: Context) -> NoteSpeakerTextField {
        let field = NoteSpeakerTextField()
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.usesSingleLineMode = true
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel(
            String(localized: "Speaker name", comment: "Meeting window: label of a speaker name field"))
        field.setAccessibilityHelp(
            String(
                localized: "Type the name, then press Return. Escape cancels.",
                comment: "Meeting window: hint of the speaker name field"))
        field.onFocusLost = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocusLost() }
        return field
    }

    func updateNSView(_ field: NoteSpeakerTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.font = font
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NoteSpeakerTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 160, height: nsView.intrinsicContentSize.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NoteSpeakerNameField

        init(_ parent: NoteSpeakerNameField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.onChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onReturn()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }
    }
}

/// Takes the keyboard once it is in a window, and says when it loses it.
final class NoteSpeakerTextField: NSTextField {
    var onFocusLost: () -> Void = {}
    private var tookFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !tookFocus else { return }
        tookFocus = true
        // The next turn of the run loop: SwiftUI is still placing the view in this one.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusLost()
    }
}

/// The meeting window's question under the line where a name another speaker has was given: Merge, Keep Separate or
/// Cancel. Nothing is merged without a click; Escape is Cancel (`NotesWorkspaceModel.handleEscape`).
struct SpeakerMergeLine: View {
    let document: NoteDocumentModel
    let offer: SpeakerMergeOffer
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.notesCompact) private var compact
    @Environment(\.transcriptStacked) private var isStacked

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                question
                buttons
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                question
                WrappingRow(spacing: 8, lineSpacing: 6) { buttons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Under the words, like the name suggestion's line.
        .padding(
            .leading,
            compact || isStacked ? 0 : document.speakerColumnWidth(textSize: textSize) + 12 * textSize.scale
        )
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var question: some View {
        Text(
            "\(offer.name) is already in this meeting. Merge?",
            comment: "Meeting window: a typed name belongs to another speaker; the name"
        )
        .font(textSize.font(.callout))
        .foregroundStyle(LintelBrand.ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var buttons: some View {
        Button {
            document.acceptMerge()
        } label: {
            Text(
                LocalizedStringResource(
                    "Merge (speakers)", defaultValue: "Merge", comment: "Meeting window: merges two speakers into one"))
        }
        .buttonStyle(LintelPrimaryButtonStyle())
        .accessibilityHint(Text("Both speakers become one person", comment: "Meeting window: hint of Merge"))
        Button {
            document.keepSpeakersSeparate()
        } label: {
            Text("Keep Separate", comment: "Meeting window: keeps two speakers with the same name")
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .accessibilityHint(Text("Two people with the same name", comment: "Meeting window: hint of Keep Separate"))
        Button {
            document.cancelMerge()
        } label: {
            Text("Cancel", comment: "Meeting window: cancels renaming a speaker")
        }
        .buttonStyle(LintelSecondaryButtonStyle())
    }
}

/// Under the transcript once a speaker was changed: the written notes still have the old names.
struct SpeakerNotesNotice: View {
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Text(
            "Renaming a speaker changes the name in the transcript at once. Notes already written change after you regenerate them.",
            comment: "Meeting window: hint under the speaker list"
        )
        .font(textSize.font(.callout))
        .foregroundStyle(LintelBrand.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 10 * textSize.scale)
    }
}
