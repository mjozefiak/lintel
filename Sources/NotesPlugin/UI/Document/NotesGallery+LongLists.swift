#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the notes of a long meeting by Claude (LIN-124) with 40 next steps and 25 decisions, and the grey
/// number beside the heading of a section with more than ten items. The real section with the note filling the
/// window, over invented text in the language of the process. Nothing opens a store, the Keychain, the network or a
/// file.
@MainActor enum NotesLongListsGallery {
    private enum Look: String, CaseIterable {
        case top
        case tenAndEleven = "ten-and-eleven"
        case decisions
        case nextSteps = "next-steps"
        case hidden
        case editing

        var summary: String {
            switch self {
            case .top:
                "The top of the note of a long meeting."
            case .tenAndEleven:
                "A section with exactly ten items has no number; the next one, with eleven, has 11."
            case .decisions:
                "Scrolled to the decisions: the grey number 25 beside the heading."
            case .nextSteps:
                "Scrolled to the next steps: 40 beside the heading, finished tasks stay in their places."
            case .hidden:
                "Hide content: no number beside a heading (a picture does not draw the blur)."
            case .editing:
                "The same note in the editor: no number."
            }
        }

        /// The heading the note is scrolled to, `nil` for the top.
        func heading(in words: Words) -> String? {
            switch self {
            case .top, .editing: nil
            case .tenAndEleven: words.release
            case .decisions, .hidden: words.decisions
            case .nextSteps: words.nextSteps
            }
        }

        /// Both headings of the tenth and the eleventh item need a taller window.
        var height: CGFloat { self == .tenAndEleven ? 1000 : 620 }
    }

    static var scene: GalleryScene {
        GalleryScene(
            id: "notes.long-lists", title: "Notes → a long meeting: 40 next steps and 25 decisions",
            states: [600, 880].flatMap { (width: Int) in Look.allCases.map { state($0, width: width) } })
    }

    private static func state(_ look: Look, width: Int) -> GalleryState {
        GalleryState(
            id: "\(look.rawValue)-\(width)", summary: "\(look.summary) A section \(width) pt wide.",
            presentation: .window(width: CGFloat(width), height: look.height)
        ) {
            let polish = GalleryRenderer.processLanguage == "pl"
            let model = model(polish: polish)
            if look == .hidden { model.hidesContent = true }
            if look == .editing { model.qaEditor = "on" }
            return AnyView(Host(model: model, heading: look.heading(in: Words(polish: polish))))
        }
    }

    /// The workspace model over the one long note; also for the tests of what leaves the screen.
    static func model(
        polish: Bool, pasteboard: any PasteboardClient = GalleryPasteboard(), saver: (any NoteFileSaving)? = nil
    ) -> NotesWorkspaceModel {
        let source = GalleryLongNoteSource(polish: polish)
        let overlays = NoOverlays()
        var environment = NotesWorkspaceModel.Environment(
            library: .gallery(sources: { [source] }, overlays: overlays, detacher: overlays),
            pasteboard: pasteboard, now: { GalleryLongNoteSource.now })
        environment.canCreateNotes = true
        environment.contentBudget = .seconds(3600)
        if let saver { environment.saver = saver }
        let model = NotesWorkspaceModel(environment: environment)
        model.animationsDisabled = true
        return model
    }

    /// The note's headings in one language.
    struct Words {
        var polish: Bool

        var summary: String { polish ? "Podsumowanie" : "Summary" }
        var pilots: String { polish ? "Co mówią zespoły z pilotażu" : "What the pilot teams said" }
        var release: String { polish ? "Przed wydaniem" : "Before the release" }
        var decisions: String { polish ? "Decyzje" : "Decisions" }
        var nextSteps: String { polish ? "Następne kroki" : "Next steps" }
        var questions: String { polish ? "Otwarte pytania" : "Open questions" }
        var participants: String { polish ? "Uczestnicy" : "Participants" }
    }

    /// The notes as the composer writes them: topics, decisions, next steps as a checklist with the owner and the
    /// date where they were said, open questions. The first topic has exactly ten items, the second eleven.
    nonisolated static func markdown(polish: Bool) -> String {
        let words = Words(polish: polish)
        let text = polish ? Sample.polish : Sample.english
        func bullets(_ items: String) -> String {
            lines(items).map { "- \($0)" }.joined(separator: "\n")
        }
        let tasks = lines(text.tasks).enumerated().map { index, line in
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            var said: [String] = []
            if parts.count > 1, !parts[1].isEmpty { said.append("\(polish ? "osoba" : "owner")\\: \(parts[1])") }
            if parts.count > 2, !parts[2].isEmpty { said.append("\(polish ? "termin" : "due")\\: \(parts[2])") }
            // Every fourth one is done and stays where it is.
            let box = index % 4 == 1 ? "[x]" : "[ ]"
            return "- \(box) \(parts[0])" + (said.isEmpty ? "" : " — " + said.joined(separator: ", "))
        }
        return [
            "### \(words.summary)", text.summary,
            "### \(words.pilots)", bullets(text.pilots),
            "### \(words.release)", bullets(text.release),
            "### \(words.decisions)", bullets(text.decisions),
            "### \(words.nextSteps)", tasks.joined(separator: "\n"),
            "### \(words.questions)", bullets(text.questions),
            "### \(words.participants)", "Ola, Piotr, Kasia, Marek",
        ].joined(separator: "\n\n")
    }

    nonisolated private static func lines(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init)
    }

    private struct Host: View {
        let model: NotesWorkspaceModel
        let heading: String?
        @State private var isDone = false

        var body: some View {
            NotesSectionView(model: model)
                .background(LintelBrand.windowBackground)
                .galleryWaits(for: model, done: isDone)
                .task {
                    defer { isDone = true }
                    await model.galleryList()
                    let id = NoteItemID.live(GalleryLongNoteSource.key)
                    model.select(row: id)
                    await model.galleryPreview(id)
                    model.open(id)
                    await model.galleryContent(id)
                    guard let heading, let document = model.currentDocument,
                        let block = document.blocks.first(where: { $0.kind == .heading(level: 3, text: heading) })
                    else { return }
                    document.qaScroll(toBlock: block.index)
                    // The row has to be laid out before the list goes to it.
                    try? await Task.sleep(for: .milliseconds(100))
                }
        }
    }

    /// Invented text of a product team's long meeting. A task is `text|owner|due`.
    private struct Sample {
        var summary: String
        var pilots: String
        var release: String
        var decisions: String
        var tasks: String
        var questions: String

        static let english = Sample(
            summary: """
                The team went through the pilot feedback and agreed to release Harbor on 18 November. The invoice \
                export moves to the next release, and every open item has a person to follow it up.
                """,
            pilots: """
                Setting up the first workspace takes too long without a sample project.
                The weekly digest is read, the daily one is mostly ignored.
                Two teams asked for a way to hide finished items from the board.
                Search finds titles well and misses words inside attachments.
                The mobile view is used for reading, hardly ever for writing.
                Roles are clear to admins and confusing to everyone invited later.
                Exports to spreadsheets are used every Friday before the status meeting.
                The dark theme was mentioned by name in three of the calls.
                Nobody found the keyboard shortcuts without being told about them.
                One team stopped using comments because notifications arrived twice.
                """,
            release: """
                The two crash reports from the beta are fixed and need one more day of testing.
                The upgrade from the last version keeps all boards and their history.
                The help pages still show the old navigation.
                The price page is ready in English and waits for the Polish review.
                Support needs a short list of known problems before the announcement.
                The status page has to name the export as not included.
                The rollback plan was tried once on the staging server.
                Translations of the new dialogs are about half done.
                The announcement mail goes to pilot teams one day earlier.
                Nobody is on call for the weekend after the release yet.
                The analytics for the new onboarding are not switched on.
                """,
            decisions: """
                Release Harbor on 18 November.
                Freeze the code on Friday at noon.
                Move the invoice export to the next release.
                Keep the daily digest, but turn it off for new accounts.
                Add a sample project to the first workspace.
                Hide finished items behind one switch on the board.
                Do not index attachments before the next release.
                The mobile view stays read-first.
                Rename "Viewer" to "Can read".
                Publish the price page together with the release.
                Pilot teams keep their current price for a year.
                Fix the double notifications before anything new in comments.
                Show the keyboard shortcuts in the help menu.
                The dark theme ships as it is.
                One person owns the release checklist: Kasia.
                Support gets the known problems two days ahead.
                The announcement is one mail, not a series.
                No new settings in this release.
                Write the upgrade note in both languages.
                Turn the analytics on only for the new onboarding.
                Keep the old navigation in the help pages until the screenshots are redone.
                Marek decides about hotfixes during the first weekend.
                The next planning is on 25 November.
                Customer interviews continue every other week.
                The export gets its own design review.
                """,
            tasks: """
                Test the two crash fixes on a clean Mac|Ola|Thursday
                Send the freeze notice to support|Kasia|today
                Book the design review for the invoice export|Piotr|
                Prepare the sample project for new workspaces|Ola|Friday
                Redo the screenshots of the help pages|Marek|
                Review the Polish price page|Kasia|Wednesday
                Write the list of known problems|Piotr|16 November
                Add the export to the status page as not included|Marek|
                Try the rollback plan once more|Marek|Monday
                Finish the translations of the new dialogs|Kasia|Friday
                Draft the announcement mail|Ola|
                Pick who is on call for the weekend|Marek|Thursday
                Switch on the analytics of the onboarding|Piotr|
                Reproduce the double notifications|Ola|
                Rename the role in the invite dialog|Piotr|
                Add the shortcuts to the help menu|Piotr|Tuesday
                Tell pilot teams about their price|Kasia|
                Write the upgrade note|Kasia|17 November
                Turn the daily digest off for new accounts|Marek|
                Add the switch that hides finished items|Ola|
                Measure how long the first setup takes now|Piotr|
                Plan the next round of customer interviews|Kasia|
                Collect the questions asked in the pilot calls|Ola|
                Check the upgrade on the largest pilot board|Marek|Friday
                Update the release checklist|Kasia|Thursday
                Prepare the demo for the sales call|Ola|
                Close the old beta invitations|Marek|
                Ask legal about the wording on the price page|Kasia|
                Back up the staging server before the freeze|Marek|Friday
                Write down the hotfix rules for the weekend|Marek|
                Send the announcement to pilot teams|Ola|17 November
                Publish the price page|Piotr|18 November
                Watch the error reports on release day|Ola|18 November
                Answer the pilot teams about attachments in search||
                Invite two more teams to the interviews||
                Note the export as the first item of the next planning|Piotr|
                Archive the old navigation screenshots||
                Thank the pilot teams|Kasia|
                Collect the numbers of the first week|Piotr|25 November
                Run the retrospective of the release|Kasia|25 November
                """,
            questions: """
                Who signs off the release notes?
                Do we tell free accounts about the price before or after the release?
                """)

        static let polish = Sample(
            summary: """
                Zespół przeszedł przez uwagi z pilotażu i ustalił wydanie Harbor na 18 listopada. Eksport faktur \
                przechodzi do następnego wydania, a każda otwarta sprawa ma osobę, która ją poprowadzi.
                """,
            pilots: """
                Założenie pierwszej przestrzeni trwa za długo bez przykładowego projektu.
                Tygodniowe zestawienie jest czytane, codzienne przeważnie pomijane.
                Dwa zespoły prosiły o ukrywanie zrobionych pozycji na tablicy.
                Wyszukiwanie dobrze znajduje tytuły, a pomija słowa w załącznikach.
                Widok na telefonie służy do czytania, prawie nigdy do pisania.
                Role są jasne dla administratorów i mylące dla zaproszonych później.
                Eksport do arkusza jest używany w każdy piątek przed statusem.
                Ciemny motyw padł z nazwy w trzech rozmowach.
                Nikt nie znalazł skrótów klawiszowych bez podpowiedzi.
                Jeden zespół przestał komentować, bo powiadomienia przychodziły podwójnie.
                """,
            release: """
                Dwa błędy z wersji testowej są naprawione i wymagają jeszcze dnia testów.
                Aktualizacja z poprzedniej wersji zachowuje tablice i ich historię.
                Strony pomocy pokazują jeszcze starą nawigację.
                Cennik po angielsku jest gotowy, polski czeka na przegląd.
                Wsparcie potrzebuje krótkiej listy znanych problemów przed ogłoszeniem.
                Strona statusu musi mówić, że eksportu w tym wydaniu nie ma.
                Plan wycofania sprawdzono raz na serwerze testowym.
                Tłumaczenia nowych okien są zrobione mniej więcej w połowie.
                Mail z ogłoszeniem trafia do zespołów z pilotażu dzień wcześniej.
                Na weekend po wydaniu nikt jeszcze nie ma dyżuru.
                Statystyki nowego wprowadzenia nie są włączone.
                """,
            decisions: """
                Wydajemy Harbor 18 listopada.
                Zamrożenie kodu w piątek w południe.
                Eksport faktur przechodzi do następnego wydania.
                Codzienne zestawienie zostaje, ale dla nowych kont jest wyłączone.
                Do pierwszej przestrzeni dodajemy przykładowy projekt.
                Zrobione pozycje ukrywa jeden przełącznik na tablicy.
                Załączników nie indeksujemy przed następnym wydaniem.
                Widok na telefonie zostaje przede wszystkim do czytania.
                Rola „Obserwator” zmienia nazwę na „Może czytać”.
                Cennik publikujemy razem z wydaniem.
                Zespoły z pilotażu przez rok płacą tyle co dziś.
                Najpierw podwójne powiadomienia, potem nowości w komentarzach.
                Skróty klawiszowe pokazujemy w menu pomocy.
                Ciemny motyw wychodzi taki, jaki jest.
                Listę wydania prowadzi jedna osoba: Kasia.
                Wsparcie dostaje znane problemy dwa dni wcześniej.
                Ogłoszenie to jeden mail, nie seria.
                W tym wydaniu nie dodajemy nowych ustawień.
                Opis aktualizacji piszemy w obu językach.
                Statystyki włączamy tylko dla nowego wprowadzenia.
                Stara nawigacja zostaje w pomocy, aż będą nowe zrzuty ekranu.
                O poprawkach w pierwszy weekend decyduje Marek.
                Następne planowanie 25 listopada.
                Rozmowy z klientami dalej co dwa tygodnie.
                Eksport dostaje osobny przegląd projektu.
                """,
            tasks: """
                Sprawdzić obie poprawki na czystym Macu|Ola|czwartek
                Wysłać wsparciu informację o zamrożeniu|Kasia|dzisiaj
                Umówić przegląd projektu eksportu faktur|Piotr|
                Przygotować przykładowy projekt dla nowych przestrzeni|Ola|piątek
                Zrobić nowe zrzuty ekranu do pomocy|Marek|
                Przejrzeć polski cennik|Kasia|środa
                Spisać listę znanych problemów|Piotr|16 listopada
                Dopisać na stronie statusu, że eksportu nie ma|Marek|
                Jeszcze raz przećwiczyć plan wycofania|Marek|poniedziałek
                Dokończyć tłumaczenia nowych okien|Kasia|piątek
                Napisać szkic maila z ogłoszeniem|Ola|
                Wybrać dyżur na weekend|Marek|czwartek
                Włączyć statystyki wprowadzenia|Piotr|
                Odtworzyć podwójne powiadomienia|Ola|
                Zmienić nazwę roli w oknie zaproszenia|Piotr|
                Dodać skróty do menu pomocy|Piotr|wtorek
                Powiedzieć zespołom z pilotażu o ich cenie|Kasia|
                Napisać opis aktualizacji|Kasia|17 listopada
                Wyłączyć codzienne zestawienie dla nowych kont|Marek|
                Dodać przełącznik ukrywający zrobione pozycje|Ola|
                Zmierzyć, ile dziś trwa pierwsza konfiguracja|Piotr|
                Zaplanować kolejną turę rozmów z klientami|Kasia|
                Zebrać pytania z rozmów pilotażowych|Ola|
                Sprawdzić aktualizację na największej tablicy z pilotażu|Marek|piątek
                Uzupełnić listę wydania|Kasia|czwartek
                Przygotować pokaz na rozmowę sprzedażową|Ola|
                Zamknąć stare zaproszenia do wersji testowej|Marek|
                Zapytać prawnika o sformułowania w cenniku|Kasia|
                Zrobić kopię serwera testowego przed zamrożeniem|Marek|piątek
                Spisać zasady poprawek na weekend|Marek|
                Wysłać ogłoszenie zespołom z pilotażu|Ola|17 listopada
                Opublikować cennik|Piotr|18 listopada
                Śledzić zgłoszenia błędów w dniu wydania|Ola|18 listopada
                Odpisać zespołom w sprawie wyszukiwania w załącznikach||
                Zaprosić na rozmowy jeszcze dwa zespoły||
                Wpisać eksport jako pierwszy punkt następnego planowania|Piotr|
                Odłożyć do archiwum zrzuty starej nawigacji||
                Podziękować zespołom z pilotażu|Kasia|
                Zebrać liczby z pierwszego tygodnia|Piotr|25 listopada
                Poprowadzić podsumowanie wydania|Kasia|25 listopada
                """,
            questions: """
                Kto zatwierdza opis wydania?
                Czy darmowe konta dowiadują się o cenie przed wydaniem, czy po nim?
                """)
    }
}

/// The one finished meeting of the scene.
struct GalleryLongNoteSource: NoteSource {
    static let key = NoteKey(pluginID: "meetings", id: "gallery-long-lists")
    /// 3 Nov 2024, noon UTC, so no picture carries the date of the day it was made.
    static let now = Date(timeIntervalSince1970: 1_730_635_200)

    var polish: Bool
    var pluginID: PluginID { "meetings" }

    private var summary: NoteSummary {
        NoteSummary(
            id: Self.key, kind: .meeting, title: polish ? "Planowanie wydania Harbor" : "Harbor release planning",
            startedAt: Self.now.addingTimeInterval(-3600), durationMs: 3_300_000, sourceApp: "Zoom", state: .ready)
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        NotePage(items: [summary], total: 1)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { Set(keys).intersection([Self.key]) }
    func content(for key: NoteKey) async throws -> NoteContent? {
        guard key == Self.key else { return nil }
        return NoteContent(
            summary: summary,
            layers: [
                NoteLayer(
                    id: "notes", author: .agent, markdown: NotesLongListsGallery.markdown(polish: polish),
                    version: "1")
            ])
    }
    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}
#endif
