import Foundation
import LintelKit

/// The palette's open state: what was typed and which line is selected.
struct PaletteState: Equatable {
    var query = ""
    /// The index of the highlighted line; -1 highlights none (the line that was highlighted is gone).
    var selection = 0
    /// Every note, read for a palette drawn over another section (Start); `nil` lists what the Notes section lists.
    var everyNote: [NoteRow]?
    /// The change numbers `everyNote` was read under.
    var numbers = ChangeNumbers()
    /// Why `everyNote` may be short of notes, so that "No matches" is not said instead.
    var notice: NotesWorkspaceModel.LateNotice?
}

extension NotesWorkspaceModel {
    // MARK: Hide content (⌘⇧H)

    /// What a masked title shows.
    static let maskedTitle = "••••••"

    func toggleHideContent() {
        hidesContent.toggle()
        // A palette left open would list the titles the user just hid.
        if hidesContent { hidePalette() }
    }

    /// A title as the screen may show it: masked while content is hidden.
    func shown(_ title: String) -> String { hidesContent ? Self.maskedTitle : title }

    // MARK: Inspector width

    /// What the centre column needs next to the explorer and the inspector, in points at Medium; it grows with
    /// the text size, so at the largest size the inspector gives way first.
    static let centreMinimumWidth: CGFloat = NotesPaneLayout.centreMinimumWidth
    static let explorerWidth: CGFloat = 250
    static let inspectorWidth: CGFloat = 300

    /// `explorer` and `inspector` are the widths the user may have dragged the panes to (the defaults otherwise).
    static func inspectorFits(
        sectionWidth: CGFloat, textScale: CGFloat, explorer: CGFloat = explorerWidth,
        inspector: CGFloat = inspectorWidth
    ) -> Bool {
        sectionWidth >= explorer + inspector + centreMinimumWidth * max(textScale, 1)
    }

    /// Called by the section with its width: a narrow section hides the inspector (the bar's button shows it over
    /// the document again) and a wide one brings back what it hid. The full window has no list beside the document.
    func updateInspectorFit(sectionWidth: CGFloat, textScale: CGFloat) {
        self.sectionWidth = sectionWidth
        let fits = Self.inspectorFits(
            sectionWidth: sectionWidth, textScale: textScale, explorer: isFullWindow ? 0 : desiredPaneWidth(.explorer),
            inspector: desiredPaneWidth(.inspector))
        guard fits != inspectorFits else { return }
        inspectorFits = fits
        if !fits, inspectorVisible {
            inspectorVisible = false
            inspectorHiddenForWidth = true
        } else if fits, inspectorHiddenForWidth {
            inspectorVisible = true
            inspectorHiddenForWidth = false
        }
    }

    /// The user shows or hides the inspector by hand: a later resize no longer changes it.
    func setInspectorVisible(_ visible: Bool) {
        inspectorVisible = visible
        inspectorHiddenForWidth = false
    }

    // MARK: Command palette (⌘P)

    /// The commands offered after the notes: the shell's (other plugins' commands, Settings) and Hide/Show content.
    var paletteCommands: [PaletteCommand] {
        var commands = environment.availableCommands().map {
            PaletteCommand(
                title: String(localized: $0.title), detail: $0.shortcut.map(Self.display) ?? "",
                isEnabled: $0.isEnabled(),
                run: $0.run)
        }
        let hideTitle =
            hidesContent
            ? String(localized: "Show content", comment: "Command palette and menu: shows hidden content again")
            : String(localized: "Hide content", comment: "Command palette and menu: blurs the notes for screen sharing")
        commands.append(
            PaletteCommand(
                title: hideTitle, detail: Self.display(Self.hideContentShortcut), isEnabled: true,
                run: { [weak self] in self?.toggleHideContent() }))
        return commands.filter(\.isEnabled)
    }

    /// What the open palette says in place of "No matches" while a source has not answered.
    var paletteNotice: LateNotice? {
        if palette?.everyNote != nil { return palette?.notice }
        // At once, not after the list's half second: "No matches" would be untrue for that long.
        return late.isAwaited ? .reading(searching: isSearching) : lateNotice
    }

    var paletteItems: [PaletteItem] {
        guard let palette else { return [] }
        let notes = (palette.everyNote ?? rows).map { row in
            (
                id: row.id,
                candidate: PaletteCandidate(
                    title: title(of: row), detail: presentation.paletteDetail(row.summary, now: environment.now()))
            )
        }
        let commands = paletteCommands.map { PaletteCandidate(title: $0.title, detail: $0.detail) }
        return CommandPaletteEntries.build(notes: notes, commands: commands, query: palette.query)
    }

    func showPalette() {
        // The palette lists titles; while content is hidden there is nothing to go to by name.
        guard !hidesContent else { return }
        palette = PaletteState()
    }

    func hidePalette() {
        paletteRequest += 1
        isReadingPalette = false
        palette = nil
    }

    /// Go to Note over another section: every note, whatever collection and search the Notes section was left with,
    /// and without touching either. It opens on the first page and takes the older ones as they arrive. Choosing one
    /// goes there by its route, so a row a route cannot name is not offered (`StartContent.opensByRoute`).
    func toggleAllNotesPalette() async {
        // ⌘P again closes, also while the first page is still being read.
        if palette != nil || isReadingPalette {
            hidePalette()
            return
        }
        guard !hidesContent else { return }
        paletteRequest += 1
        isReadingPalette = true
        await readEveryNote(paletteRequest)
    }

    /// Something changed under Go to Note drawn over another section: it reads again where it stands, so a deleted
    /// note leaves it as it leaves the Notes list.
    func readPaletteAgain() {
        guard palette?.everyNote != nil else { return }
        paletteRequest += 1
        let request = paletteRequest
        Task { await readEveryNote(request) }
    }

    /// Opens Go to Note over every note, or reads the open one anew; a later request, or closing it, ends this one.
    private func readEveryNote(_ request: Int) async {
        let numbers = environment.changeNumbers()
        var listing = await environment.library.list(
            matching: nil, after: nil, limit: environment.pageSize, collection: .all, numbers: numbers)
        guard request == paletteRequest, !hidesContent else { return }
        var found = listing.rows.filter(StartContent.opensByRoute)
        var known = Set(found.map(\.id))
        var silent = Self.silent(in: listing)
        if isReadingPalette {
            isReadingPalette = false
            palette = PaletteState(everyNote: found, numbers: numbers)
            // What changed while the first page was read had no palette to tell.
            if environment.changeNumbers() != numbers { return await readEveryNote(request) }
        } else {
            guard palette?.everyNote != nil else { return }
            showEveryNote(found, of: listing, silent: silent, readUnder: numbers)
        }
        // A source that was late is still being read, and its notes have no next page yet: the palette follows the
        // library until every source has said what it has, as the list does.
        if !listing.pending.isEmpty {
            palette?.notice = .reading(searching: true)
            repeat {
                await environment.library.nextUpdate(after: listing.version)
                guard request == paletteRequest, palette != nil else { return }
                listing = await environment.library.list(
                    matching: nil, after: nil, limit: environment.pageSize, collection: .all, numbers: numbers,
                    keeping: true, waits: false)
                guard request == paletteRequest, palette != nil else { return }
                found = listing.rows.filter(StartContent.opensByRoute)
                silent = Self.silent(in: listing)
                showEveryNote(found, of: listing, silent: silent, readUnder: numbers)
            } while !listing.pending.isEmpty
            known = Set(found.map(\.id))
            // The answers kept while waiting are not a later opening's.
            await environment.library.forgetAnswers(of: ListRequest(query: nil, size: max(1, environment.pageSize)))
            guard request == paletteRequest, palette != nil else { return }
        }
        // Nothing on screen waits for a later page, so a source gets more than the budget.
        let patience = LateSources.limits[1]
        var startedOver = false
        palette?.notice = listing.unavailable.isEmpty ? nil : .missing
        while let cursor = listing.next {
            listing = await SourceFanOut.$patience.withValue(patience) {
                await environment.library.list(
                    matching: nil, after: cursor, limit: environment.pageSize, collection: .all)
            }
            // Closed, chosen from or opened anew meanwhile.
            guard request == paletteRequest, palette != nil else { return }
            if listing.restarted {
                found = []
                known = []
                silent = []
                startedOver = true
            }
            silent.formUnion(Self.silent(in: listing))
            // A source may give a row again on a later page.
            found += listing.rows.filter { StartContent.opensByRoute($0) && known.insert($0.id).inserted }
            // A listing that started over is shown once it has caught up, so the list never shrinks under the
            // selection.
            if startedOver, listing.next != nil, found.count < palette?.everyNote?.count ?? 0 { continue }
            showEveryNote(found, of: listing, silent: silent, readUnder: numbers)
        }
    }

    private static func silent(in listing: NoteListing) -> Set<PluginID> {
        Set(listing.unavailable.filter { $0.reason == .timedOut }.map(\.pluginID))
    }

    /// What has been read, and of what is on screen the notes this read has not reached: those of a source that does
    /// not answer, or further down than the pages read so far, unless their source changed since.
    private func showEveryNote(
        _ found: [NoteRow], of listing: NoteListing, silent: Set<PluginID>, readUnder numbers: ChangeNumbers
    ) {
        let before = palette?.numbers ?? numbers
        let ids = Set(found.map(\.id))
        let kept = (palette?.everyNote ?? []).filter { row in
            let source = row.id.key.pluginID
            return !ids.contains(row.id) && (listing.next != nil || silent.contains(source))
                && before.of(source) == numbers.of(source)
        }
        var rows = found + kept
        if !kept.isEmpty { rows.sort { NoteSortPosition($0).isBefore(NoteSortPosition($1)) } }
        showInPalette(rows)
        palette?.numbers = numbers
    }

    /// Puts a longer (or re-read) list under the open palette. The highlight stays on its line, so Return runs what
    /// is highlighted; a line that is gone leaves none, never another one.
    private func showInPalette(_ notes: [NoteRow]) {
        let before = paletteItems
        palette?.everyNote = notes
        guard let selection = palette?.selection, before.indices.contains(selection) else { return }
        let selected = before[selection]
        // Read first: writing through `palette?` holds it while the right side is evaluated.
        let index = paletteItems.firstIndex { $0.isSameLine(as: selected) } ?? -1
        palette?.selection = index
    }

    func togglePalette() {
        if palette == nil { showPalette() } else { hidePalette() }
    }

    func setPaletteQuery(_ query: String) {
        guard var state = palette else { return }
        state.query = query
        state.selection = 0
        palette = state
    }

    func movePaletteSelection(by delta: Int) {
        guard var state = palette else { return }
        let count = paletteItems.count
        guard count > 0 else { return }
        // With no line highlighted, up starts at the last one and down at the first.
        let from = state.selection < 0 && delta < 0 ? 0 : state.selection
        state.selection = (from + delta + count) % count
        palette = state
    }

    /// Runs the selected line (or `item`): opens the note, or runs the command. The palette closes first.
    func runPalette(_ item: PaletteItem? = nil) {
        guard let state = palette else { return }
        let items = paletteItems
        guard let chosen = item ?? (items.indices.contains(state.selection) ? items[state.selection] : nil) else {
            return
        }
        let commands = paletteCommands
        hidePalette()
        switch chosen.target {
        case .note(let id):
            open(id)
            onPaletteNote?(id)
        case .command(let index): if commands.indices.contains(index) { commands[index].run() }
        }
    }

    static let hideContentShortcut = KeyShortcut(key: "h", modifiers: [.command, .shift])
    static let paletteShortcut = KeyShortcut(key: "p", modifiers: [.command])

    /// "⌘⇧H" as the prototype and the hint strip write it: control, option, command, shift, then the key.
    static func display(_ shortcut: KeyShortcut) -> String {
        var text = ""
        if shortcut.modifiers.contains(.control) { text += "⌃" }
        if shortcut.modifiers.contains(.option) { text += "⌥" }
        if shortcut.modifiers.contains(.command) { text += "⌘" }
        if shortcut.modifiers.contains(.shift) { text += "⇧" }
        switch shortcut.key {
        case " ": return text + String(localized: "Space", comment: "Name of the space bar in a shortcut")
        case "\r": return text + "↩"
        default: return text + shortcut.key.uppercased()
        }
    }
}

/// A command as the palette runs it.
struct PaletteCommand {
    var title: String
    var detail: String
    var isEnabled: Bool
    var run: @MainActor () -> Void
}
