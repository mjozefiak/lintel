/* Lintel actions prototype, iteration 6: the toolbar (title, "jump to a state"), the caption under each screen, focus for the macOS question and Esc for sheets.
   Not part of the design. Loaded last. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, tr = LA.tr;
  LA.param('cap', ['1', '0'], '1');

  // ---------- captions: what the state shows and what is only a proposal ----------
  const P = () => `<span class="prop">${tr('Proposal', 'Propozycja')}</span>`;
  function caption() {
    const q = LA.qs;
    if (S.screen === 'note' && S.item === 'ny' && S.nv === '2') {
      const Q = () => `<span class="prop q">${tr('Open question', 'Otwarte pytanie')}</span>`;
      const note = {
        n1: tr('Two possible people: nothing is chosen. Choosing one closes the question; Send and Open as Draft stay off until then. There is no “Everything is right” here, because there is nothing to confirm.', 'Dwie możliwe osoby: nic nie jest wybrane. Wybór zamyka pytanie; Wyślij i Otwórz jako szkic są wyłączone do tego czasu. Nie ma tu „Wszystko się zgadza”, bo nie ma czego potwierdzać.'),
        n2: tr('An unsure speaker: this is the one card with something to confirm. “Everything is right” is saved for good; approve stays off until then.', 'Niepewny mówca: to jedyna karta, w której jest co potwierdzić. „Wszystko się zgadza” zapisuje się na stałe; zatwierdzenie jest wyłączone do tego czasu.'),
        n3: tr('A detail nobody said: choose a day, or add the reminder without one. Add to Reminders stays off until then.', 'Szczegół, którego nikt nie powiedział: wybierz dzień albo dodaj przypomnienie bez dnia. Dodaj do Przypomnień jest wyłączone do tego czasu.'),
        none: tr('Three cards wait for you, each with its reason in the row. This is the variant L0 recommends.', 'Trzy karty czekają na Ciebie, każda z powodem w wierszu. To wariant rekomendowany przez L0.')
      }[S.open] || '';
      const qs = {
        n1: tr('After you choose, the card says “Edited”. Is that right for a choice, or should it say nothing?', 'Po wyborze karta pokazuje „Zmieniono”. Czy to dobre przy wyborze, czy ma nic nie pokazywać?'),
        n2: tr('Changing the assignee instead of confirming also counts as an answer (here: yes).', 'Zmiana osoby zamiast potwierdzenia też jest odpowiedzią (tu: tak).'),
        n3: tr('Is “No day” a button here, or should a card with no day simply be added without one?', 'Czy „Bez dnia” ma być przyciskiem, czy karta bez dnia ma po prostu dodawać się bez dnia?'),
        none: tr('Is “Needs you” with the reason in the row enough, or should the list say how many are left?', 'Czy „Czeka na Ciebie” z powodem w wierszu wystarcza, czy lista ma podawać, ile zostało?')
      }[S.open] || '';
      return `${P()}${note}<br>${Q()}${qs}`;
    }
    if (S.screen === 'note' && S.item === 'fp' && S.nv === '2') {
      const note = {
        f1: tr('The promise needs a file: “Needs you” with the reason “Add a file”. Open as Draft is on, because it settles the matter. There is no “I added the file” button: Lintel cannot check it.', 'Obietnica wymaga pliku: „Czeka na Ciebie” z powodem „Dodaj plik”. Otwórz jako szkic jest aktywne, bo to ono załatwia sprawę. Nie ma przycisku „Dodałem plik”: Lintel nie może tego sprawdzić.'),
        f2: tr('No file name from the model: the reason is just “Add a file”.', 'Model nie podał nazwy pliku: powód to samo „Dodaj plik”.'),
        f3: tr('The mail text itself says “attached”: the second safeguard, same status.', 'Treść maila sama mówi o załączniku: drugie zabezpieczenie, ten sam status.'),
        f4: tr('Slack is Stage 2, so this state is left as in the pull request.', 'Slack jest w etapie 2, więc ten stan zostaje jak w pull requeście.'),
        none: tr('In the list, the cards say “Needs you” and the reason “Add a file”, so it shows without opening a card.', 'Na liście karty mają „Czeka na Ciebie” i powód „Dodaj plik”, więc widać to bez otwierania karty.')
      }[S.open] || '';
      return `${P()}${note}`;
    }
    if (S.screen === 'note' && S.item === 'fp') {
      const Q = () => `<span class="prop q">${tr('Open question', 'Otwarte pytanie')}</span>`;
      const note = {
        f1: tr('The promise needs a file, but the mail text says nothing about one. The model gives the file name; the note shows it.', 'Obietnica wymaga pliku, ale treść maila o nim milczy. Nazwę pliku podaje model; uwaga ją pokazuje.'),
        f2: tr('The model gave no file name, so the note only says “Add a file”.', 'Model nie podał nazwy pliku, więc uwaga mówi tylko „Dodaj plik”.'),
        f3: tr('Second safeguard: the mail text itself says a file is attached. Change the sentence and the note changes with it.', 'Drugie zabezpieczenie: treść maila sama mówi o załączniku. Zmień zdanie, a uwaga się zmieni.'),
        f4: tr('A message with no draft (Slack): the same note, and Copy Text instead of Send in Slack.', 'Wiadomość bez szkicu (Slack): ta sama uwaga i Kopiuj tekst zamiast Wyślij na Slacku.'),
        none: tr('Four cards whose promise needs a file; open one to see its note.', 'Cztery karty, których obietnica wymaga pliku; otwórz kartę, żeby zobaczyć uwagę.')
      }[S.open] || '';
      return `${P()}${note}<br>${Q()}${tr('After you add the file by hand, should Lintel know (for example an “I added it” button)? Here nothing changes. Is the card Ready, as here, or Needs you while the file is missing?', 'Czy po ręcznym dodaniu pliku Lintel ma o tym wiedzieć (np. przycisk „Dodałem plik”)? Tu nic się nie zmienia. Czy karta ma być gotowa, jak tu, czy „Czeka na Ciebie”, dopóki brak pliku?')}`;
    }
    if (S.screen === 'note' && S.item === 'ny') {
      const Q = () => `<span class="prop q">${tr('Open question', 'Otwarte pytanie')}</span>`;
      const conf = String(S.conf || '').split(',').includes(S.open);
      if (S.open === 'none') {
        return `${P()}${tr('Three cards wait for you; each row says why under “Needs you”.', 'Trzy karty czekają na Ciebie; każdy wiersz mówi dlaczego pod „Czeka na Ciebie”.')} ${S.conf ? tr('The confirmed one is Ready.', 'Potwierdzona jest gotowa.') : ''}<br>${Q()}${tr('Is the confirmation saved, so a card read again stays Ready? (So far: a saved card stays Needs you when it is read; a change you make may make it Ready.)', 'Czy potwierdzenie jest zapisywane, tak że karta wczytana ponownie zostaje gotowa? (Dotąd: zapisana karta zostaje „Czeka na Ciebie” przy odczycie; zmiana wprowadzona przez Ciebie może ją uczynić gotową.)')}`;
      }
      if (conf) {
        return `${P()}${tr('After “Everything is right” the card is Ready. Nothing was edited, so there is no “Edited” mark.', 'Po „Wszystko się zgadza” karta jest gotowa. Nic nie edytowano, więc nie ma znacznika „Zmieniono”.')}<br>${Q()}${tr('Is the confirmation saved? What should “Edited” show after a confirmation with no edit (here: nothing)?', 'Czy potwierdzenie jest zapisywane? Co ma pokazywać „Zmieniono” po potwierdzeniu bez edycji (tu: nic)?')}`;
      }
      const why = { n1: tr('Is it right to pre-pick one of two people? (An address comes only from a unique match with the invite.)', 'Czy można z góry wybrać jedną z dwóch osób? (Adres bierzemy tylko z jednoznacznego dopasowania do zaproszenia.)'),
        n2: tr('The spec asks “Who will do it?” when the speaker is unsure; here Lintel assumes you and you confirm. Which one?', 'Spec każe pytać „Kto to zrobi?”, gdy mówca jest niepewny; tu Lintel przyjmuje, że Ty, a Ty potwierdzasz. Które?'),
        n3: tr('Is “nobody said it” the right reading of the third reason? Confirming adds the reminder with no due day.', 'Czy „nikt tego nie powiedział” to właściwe rozumienie trzeciego powodu? Potwierdzenie doda przypomnienie bez terminu.') };
      return `${P()}${tr('A card that waits for you says why in plain words, shows what Lintel used, and can be confirmed without editing.', 'Karta, która czeka na Ciebie, prostymi słowami mówi dlaczego, pokazuje, czego użył Lintel, i można ją potwierdzić bez edycji.')}<br>${Q()}${why[S.open] || ''} ${tr('May Send stay on before you confirm (here: yes)?', 'Czy Wyślij ma być aktywne przed potwierdzeniem (tu: tak)?')}`;
    }
    if (S.screen === 'note' && S.item === 'rem') {
      if (S.dlg === '1') return tr('Apple Reminders · the question macOS asks after the first click. Only its second paragraph is Lintel’s text (proposal).', 'Przypomnienia Apple · pytanie macOS po pierwszym kliknięciu. Tylko jego drugi akapit to tekst Lintela (propozycja).');
      if (S.code.r1 === 'remDenied') return tr('Apple Reminders · access refused. The task stays on the card; asking again would do nothing, so the button opens System Settings.', 'Przypomnienia Apple · odmowa dostępu. Zadanie zostaje na karcie; ponowne pytanie niczego by nie zmieniło, więc przycisk otwiera Ustawienia systemowe.');
      if (S.state === 'done') return tr('Apple Reminders · added. Created at once; Undo for 6 seconds removes exactly that reminder (assumption: no hold, like an event without guests).', 'Przypomnienia Apple · dodane. Tworzone od razu; Cofnij przez 6 sekund usuwa dokładnie to przypomnienie (założenie: bez wstrzymania, jak wydarzenie bez gości).');
      if (S.open === 'r2') return tr('Apple Reminders · needs you. Assumption: an unclear day is not guessed and blocks the button.', 'Przypomnienia Apple · czeka na Ciebie. Założenie: niejasnego dnia nie zgadujemy, a przycisk jest zablokowany.');
      return tr('Apple Reminders · ready. The line under the form says when macOS asks for access.', 'Przypomnienia Apple · gotowe. Wiersz pod formularzem mówi, kiedy macOS zapyta o dostęp.');
    }
    if (S.screen === 'note' && S.trunc !== 'off') return `${P()}${tr('“Some tasks may be missing” (EN text is a proposal; the Polish text is the owner’s). Alternative EN: “Lintel may have missed some tasks”. What happens after a failed second search is also open.', '„Może brakować części zadań” (polski tekst to decyzja właściciela; angielski to propozycja, alternatywa: „Lintel may have missed some tasks”). Co dalej po nieudanym drugim szukaniu, też jest do decyzji.')}`;
    if (S.screen === 'note' && S.h30 === 'on' && S.open === 'a2') return `${P()}${tr('Nobody said how long, so the event is 30 minutes and marked “Lintel’s suggestion” (the 30 minutes is decided; the mark and its wording are not).', 'Nikt nie powiedział, jak długo, więc wydarzenie trwa 30 minut i ma oznaczenie „Podpowiedź Lintela” (30 minut jest zdecydowane; oznaczenie i jego tekst nie).')}`;
    if (S.screen === 'apps') return tr('Connected apps, Stage 1: a Reminders row; no Zapier suggestions row and no Jira Data Center.', 'Połączone aplikacje, Etap 1: wiersz Przypomnień; bez wiersza propozycji Zapiera i bez Jira Data Center.');
    if (S.screen === 'ai') {
      if (S.sh === 'claudekey') return `${P()}${tr('Wording of the key sheet and its short list of errors (ADR 0011, 2026-12-18, leaves wording to this mock-up).', 'Teksty arkusza klucza i krótka lista błędów (ADR 0011 z 2026-12-18 zostawia teksty tej makiecie).')}`;
      if (S.sh === 'server') return `${P()}${tr('The host is named before anything is sent. Whether typing another host later asks anything is open (ADR 0011, “Not decided here”); here it asks nothing.', 'Host jest nazwany, zanim cokolwiek zostanie wysłane. Czy zmiana hosta pyta o cokolwiek, jest otwarte (ADR 0011, „Not decided here”); tu nie pyta.')}`;
      return `${P()}${tr('Where these choices live (Settings → AI assistant) is not decided. Ollama and LM Studio state texts use each app’s own behaviour.', 'Gdzie te wybory mieszkają (Ustawienia → Asystent AI), nie jest rozstrzygnięte. Teksty stanów Ollamy i LM Studio opierają się na zachowaniu każdej z aplikacji.')}`;
    }
    return '';
  }
  for (const k of ['note', 'inbox', 'apps', 'settings', 'ai']) {
    const f = LA.screens[k];
    LA.screens[k] = (c) => { const h = f(c).replace(/\b1 guests\b/g, '1 guest').replace(/\b1 gości\b/g, '1 gość'), // the iteration-5 core writes "1 guests" / "1 gości" in the card line
       cp = S.cap === '1' ? caption() : ''; return cp ? `<div class="vstack">${h}<div class="v6cap">${cp}</div></div>` : h; };
  }

  // ---------- toolbar ----------
  LA.barRows.unshift((c, seg) => {
    const L = (en, pl) => `<label>${tr(en, pl)}</label>`;
    const opts = window.LA6STATES.map((s) => `<option value="${s.id}">${esc(tr(s.en, s.pl))}</option>`).join('');
    return `${L('Iteration 6', 'Iteracja 6')}${seg('screen', [['ai', tr('AI assistant', 'Asystent AI')]])}${L('Jump to a state', 'Przejdź do stanu')}<select data-v6jump aria-label="${tr('Jump to a state', 'Przejdź do stanu')}"><option value="">–</option>${opts}</select>${seg('cap', [['1', tr('Captions', 'Podpisy')], ['0', tr('No captions', 'Bez podpisów')]])}`;
  });
  document.addEventListener('change', (e) => {
    const el = e.target;
    if (!el.dataset || el.dataset.v6jump === undefined || !el.value) return;
    const st = window.LA6STATES.find((x) => x.id === el.value);
    if (st) location.search = `${st.q}&theme=${S.theme}&lang=${S.lang}${S.ts !== 'm' ? '&ts=' + S.ts : ''}`;
  });

  // ---------- title, focus, Esc ----------
  const root = document.getElementById('app');
  const fix = () => {
    const b = document.querySelector('#sk-bar > b');
    if (b && b.textContent.indexOf('iteration 5') >= 0) b.textContent = b.textContent.replace('iteration 5', 'iteration 6');
    document.querySelectorAll('.win').forEach((w) => { // while a sheet or the macOS question is open, the window behind it is not reachable by Tab
      const sc = w.querySelector(':scope > .scrim');
      [...w.children].forEach((ch) => { if (ch === sc || ch.classList.contains('toast')) return; if (sc) ch.setAttribute('inert', ''); else ch.removeAttribute('inert'); });
    });
    const sheetFirst = document.querySelector('.scrim .sheet input:not([disabled])');
    const af = document.querySelector('[data-af]') || sheetFirst;
    if (af && (!document.activeElement || document.activeElement === document.body)) af.focus();
  };
  new MutationObserver(fix).observe(root, { childList: true });
  fix();
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && S.sh) { LA.act.sclose(); } });
})();
