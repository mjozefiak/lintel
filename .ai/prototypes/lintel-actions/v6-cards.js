/* Lintel actions prototype, iteration 6 (LIN-49 / #425): the Apple Reminders card and its permission flow, the "Some tasks may be missing" warning,
   the 30-minute suggestion on the event card, and the Reminders row in Connected apps. Loaded after the iteration-5 files; it only adds to
   their hooks (each single-slot hook is wrapped, the old function is called first). Everything is fictional. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic, tr = LA.tr;

  LA.param('rperm', ['before', 'allowed', 'denied'], 'before'); // macOS access to Reminders: not asked yet, allowed, refused
  LA.param('dlg', ['', '1'], '');                                // the macOS question is open
  LA.param('rtoast', ['', '1'], '');                             // the “Added to Reminders” toast is showing
  LA.param('trunc', ['off', 'idle', 'searching', 'failed'], 'off'); // “Some tasks may be missing”
  LA.param('h30', ['on', 'off'], 'on');                          // PROPOSAL: the 30-minute suggestion on the event card
  S.dlgId = 'r1'; S.rfixed = false;
  if (!LA.qs.get('hooks')) S.hooks = 'none'; // iteration 6 is not about webhooks: no “Send to…” button unless ?hooks= asks for it
  if (LA.qs.get('item') === 'rem') S.item = 'rem';               // the core's item list is fixed; the new meeting is set here

  Object.assign(LA.P, {
    reminder: '<circle cx="4.2" cy="4.8" r="1.4"/><path d="M7.5 4.8h6"/><circle cx="4.2" cy="11.2" r="1.4"/><path d="M7.5 11.2h6"/>',
    gear2: '<circle cx="8" cy="8" r="2"/><path d="M8 1.8v1.7M8 12.5v1.7M1.8 8h1.7M12.5 8h1.7"/>'
  });
  LA.TYPE_IC.reminder = 'reminder';

  // ---------- the meeting "Hiring check-in" ----------
  LA.itemIds.rem = ['r1', 'r2'];
  Object.assign(LA.initSt, { r1: 'ready', r2: 'need' });
  const prevApply = LA.hooks.applyState;
  LA.hooks.applyState = () => {
    if (prevApply) prevApply();
    if (S.item === 'rem' && !LA.qs.get('sel')) S.open = 'r1';
    if (S.state === 'done') { S.st.r1 = 'done'; S.st.r2 = 'done'; }
    if (S.state === 'done' && S.rtoast === '1') S.toast = { kind: 'reminder', id: 'r1' };
    if (S.rperm === 'denied' && S.state !== 'done') { S.st.r1 = 'failed'; S.code.r1 = 'remDenied'; }
    if (S.dlg === '1') S.dlgId = LA.qs.get('sel') && LA.qs.get('sel') !== 'none' ? LA.qs.get('sel') : 'r1';
  };
  const prevSrc = LA.hooks.noteSrc;
  LA.hooks.noteSrc = (c, item) => (item === 'rem' ? c.rem : prevSrc(c, item));
  const prevCount = LA.hooks.sidebarCount;
  LA.hooks.sidebarCount = (waiting) => prevCount(waiting) + waiting('rem');
  const prevRow = LA.hooks.rowMeta;
  LA.hooks.rowMeta = (c, x, waiting) => {
    if (x.id === 'rem') { const w = waiting('rem'); return `<span class="m">${x.m} · ${w ? c.waiting(w) : c.acts(2)}</span>`; }
    return prevRow(c, x, waiting);
  };

  // ---------- the Apple Reminders card ----------
  const lists = () => [tr('Work', 'Praca'), tr('Personal', 'Osobiste'), tr('Home', 'Dom')];
  const dueOf = (a) => a.due || tr('No day yet', 'Brak dnia');
  LA.kinds.reminder = {
    ic: 'reminder', hold: () => 0, // like an event without guests: created at once, Undo removes exactly that reminder (assumption, spec "Execution, hold and undo")
    sub: (c, id, a) => `${tr('Reminders', 'Przypomnienia')} · ${a.list} · ${dueOf(a)}`,
    label: () => tr('Add to Reminders', 'Dodaj do Przypomnień'),
    form: (c, id, a) => {
      const key = 'rl:' + id;
      const items = lists().map((l) => ({ label: l, on: l === a.list, act: `rlist:${id}|${l}` }));
      return `<div class="fg"><span class="k">${tr('Title', 'Tytuł')}</span>${LA.field(id, 'rtitle', a.rtitle)}
        <span class="k">${tr('Due', 'Termin')}</span><div class="two"><button class="pop ${a.due || !a.needsDay ? '' : 'bad'}" aria-label="${tr('Due', 'Termin')}">${esc(dueOf(a))}${ic('chevd')}</button><span class="hint">${tr('The day only. No alarm time.', 'Sam dzień. Bez godziny alarmu.')}</span></div>
        <span class="k">${tr('List', 'Lista')}</span><div class="two"><span class="mwrap"><button class="pop" data-v5="menu:${key}" aria-haspopup="menu">${esc(a.list)}${ic('chevd')}</button>${LA.menu(key, items)}</span></div></div>`;
    },
    via: (c, id, a) => {
      const perm = S.rperm === 'before' ? tr('macOS asks for access when you click Add to Reminders.', 'macOS zapyta o dostęp po kliknięciu „Dodaj do Przypomnień”.') : S.rperm === 'denied' ? '' : tr('If the list is in iCloud, macOS syncs it.', 'Jeśli lista jest w iCloud, macOS ją zsynchronizuje.');
      return `${tr('Lintel adds a reminder to Reminders only when you approve it.', 'Lintel dodaje przypomnienie do Przypomnień dopiero wtedy, gdy je zatwierdzisz.')} ${tr(`Goes to your list “${a.list}” on this Mac.`, `Trafia do Twojej listy „${a.list}” na tym Macu.`)} <span class="hint">${perm}</span>`;
    },
    holdText: () => '', doneToast: () => tr('Added to Reminders', 'Dodano do Przypomnień'),
    res: () => tr('Added to Reminders · Open in Reminders', 'Dodano do Przypomnień · Otwórz w Przypomnieniach'),
    pop: (c, id, a) => `<div><span class="pk">${tr('List', 'Lista')}</span> ${esc(a.list)}</div><div><span class="pk">${tr('Due', 'Termin')}</span> ${esc(dueOf(a))}</div>`
  };
  LA.act.rlist = (arg) => { const [id, l] = arg.split('|'); S.edits[id] = Object.assign(S.edits[id] || {}, { list: l }); S.menu = ''; LA.render(); };
  LA.act.rday = (arg) => { const [id, d] = arg.split('|'); S.edits[id] = Object.assign(S.edits[id] || {}, { due: d }); S.st[id] = 'ready'; LA.render(); };
  LA.act.rsettings = () => { S.rfixed = true; S.rsetOpen = true; LA.render(); };
  LA.act.rdlg = (v) => {
    const id = S.dlgId || 'r1';
    S.dlg = '';
    if (v === 'allow') { S.rperm = 'allowed'; LA.syncURL(); LA.approve(id); return; }
    S.rperm = 'denied'; S.st[id] = 'failed'; S.code[id] = 'remDenied'; LA.syncURL(); LA.render();
  };

  const prevBlocked = LA.hooks.blocked;
  LA.hooks.blocked = (id, a) => (a && a.type === 'reminder' && a.needsDay && !a.due) || prevBlocked(id, a);
  const prevPre = LA.hooks.preApprove;
  LA.hooks.preApprove = (id, a) => {
    const r = prevPre ? prevPre(id, a) : false;
    if (!a || a.type !== 'reminder') return r;
    if (S.rperm === 'before') { S.dlg = '1'; S.dlgId = id; LA.syncURL(); return true; }          // macOS asks only after the click
    if (S.rperm === 'denied' && !S.rfixed) { S.st[id] = 'failed'; S.code[id] = 'remDenied'; return true; } // asking again does nothing: the user must turn it on in System Settings
    if (S.rperm === 'denied') { S.rperm = 'allowed'; S.rsetOpen = false; LA.syncURL(); }
    return false;
  };
  const prevNotices = LA.hooks.preNotices;
  LA.hooks.preNotices = (c, id, a) => {
    let h = prevNotices ? prevNotices(c, id, a) : '';
    if (a.type === 'reminder' && a.needsDay && !a.due && S.st[id] !== 'dismissed') {
      h += `<div class="guard">${ic('q')}<div style="flex:1"><b>${tr('Lintel isn’t sure which Friday', 'Lintel nie wie, o który piątek chodzi')}</b>${tr('“Next Friday” can mean tomorrow or the Friday after. Choose the day.', '„W przyszły piątek” może oznaczać jutro albo piątek później. Wybierz dzień.')}<div class="whos">${a.days.map((d) => `<button class="pop" data-v5="rday:${id}|${esc(d)}">${esc(d)}</button>`).join('')}<button class="pop" data-v5="rday:${id}|${esc(tr('No day', 'Bez dnia'))}">${tr('No day, add it anyway', 'Bez dnia, dodaj mimo to')}</button></div></div></div>`;
    }
    return h;
  };
  const prevErr = LA.hooks.errNotice;
  LA.hooks.errNotice = (c, id, a) => {
    if (S.code[id] !== 'remDenied') return prevErr(c, id, a);
    const body = S.rsetOpen
      ? tr('Turn on Lintel under Reminders in System Settings, then come back and try again.', 'Włącz Lintela w Przypomnieniach w Ustawieniach systemowych, potem wróć i spróbuj ponownie.')
      : tr('Lintel can’t add to Reminders until you allow it in System Settings → Privacy & Security → Reminders. Your task stays here.', 'Lintel nie doda do Przypomnień, dopóki nie zezwolisz w Ustawieniach systemowych → Prywatność i ochrona → Przypomnienia. Zadanie zostaje tutaj.');
    return `<div class="cerr" role="alert">${ic('lock')}<div><b>${tr('Reminders access is off', 'Dostęp do Przypomnień jest wyłączony')}</b>${body}</div></div>`;
  };
  const prevFail = LA.hooks.failActions;
  LA.hooks.failActions = (c, id, a) => {
    if (S.code[id] !== 'remDenied') return prevFail(c, id, a);
    return {
      pri: S.rsetOpen ? `<button class="btn pri lg" data-act="approve" data-id="${id}">${c.a.retry}</button>` : `<button class="btn pri lg" data-v5="rsettings">${ic('out')}${tr('Open System Settings', 'Otwórz Ustawienia systemowe')}</button>`,
      extra: `<button class="btn lg" data-act="copytext" data-id="${id}">${ic('copy')}${S.copied === id ? tr('Copied', 'Skopiowano') : c.a.copyTxt}</button>${S.rsetOpen ? '' : `<button class="btn lg" data-act="approve" data-id="${id}">${c.a.retry}</button>`}`
    };
  };
  const prevStatus = LA.hooks.statusOverride;
  LA.hooks.statusOverride = (c, id, a, s) => (S.code[id] === 'remDenied' && s === 'failed' ? `<span class="stt need">${tr('Needs access', 'Wymaga dostępu')}</span>` : prevStatus(c, id, a, s));

  // the macOS question (an approximation: macOS draws the real one)
  LA.hooks.overlay = () => {
    if (S.dlg !== '1') return '';
    return `<div class="scrim sys" data-v5="stop"><div class="sysdlg" role="alertdialog" aria-labelledby="sd-t" aria-describedby="sd-b"><div class="sd-ic">${LA.ring('mark', 44)}</div>
      <div class="sd-t" id="sd-t">${tr('“Lintel” would like to have full access to your reminders.', '„Lintel” prosi o pełny dostęp do Twoich przypomnień.')}</div>
      <div class="sd-b" id="sd-b">${tr('Lintel adds a reminder to your list only when you approve it. macOS offers Reminders only as full access; Lintel does not read your other reminders.', 'Lintel dodaje przypomnienie do Twojej listy dopiero wtedy, gdy je zatwierdzisz. macOS udostępnia Przypomnienia tylko jako pełny dostęp; Lintel nie czyta Twoich pozostałych przypomnień.')}</div>
      <div class="sd-a"><button class="btn" data-v5="rdlg:deny">${tr('Don’t Allow', 'Nie zezwalaj')}</button><button class="btn pri" data-v5="rdlg:allow" data-af="1">${tr('Allow Full Access', 'Zezwól na pełny dostęp')}</button></div></div>
      <div class="sd-note">${tr('Drawn roughly. macOS shows the real question; only the second paragraph is Lintel’s text.', 'Narysowane z grubsza. Prawdziwe pytanie pokazuje macOS; tylko drugi akapit to tekst Lintela.')}</div></div>`;
  };

  // ---------- “Some tasks may be missing” (the answer was cut off) ----------
  LA.act.tsearch = () => {
    S.trunc = 'searching'; LA.syncURL(); LA.render();
    setTimeout(() => { if (S.trunc === 'searching') { S.trunc = 'failed'; LA.syncURL(); LA.render(); } }, 2200); // the prototype always ends with “didn't help”: the case where more tasks are found is the same list with one more card
  };
  function truncStrip(c) {
    if (S.trunc === 'off') return '';
    const t1 = tr('Some tasks may be missing', 'Może brakować części zadań');
    const busy = S.trunc === 'searching';
    const body = busy ? tr('Searching again…', 'Szukam ponownie…')
      : S.trunc === 'failed' ? tr('Searching again found nothing more. The answer was cut off again. Check Notes for tasks Lintel didn’t turn into actions.', 'Ponowne szukanie nic nie dodało. Odpowiedź znów została ucięta. Zajrzyj do Notatek: są tam zadania, których Lintel nie zamienił w akcje.')
        : tr('The answer was cut off, so Lintel may have missed tasks. The tasks below are complete.', 'Odpowiedź została ucięta, więc Lintel mógł pominąć zadania. Pokazane zadania są kompletne.');
    const keep = tr('Cards you edited or approved stay as they are.', 'Karty, które zmieniono lub zatwierdzono, zostają bez zmian.');
    return `<div class="status warnst trunc" role="status">${busy ? LA.sheet.spin().replace('width="40" height="40"', 'width="20" height="20"') : ic('warn')}<div style="flex:1"><div class="t">${t1}</div><div>${body}</div>${busy ? '' : `<div class="hint">${keep}</div>`}</div>
      <div class="tacts">${S.trunc === 'failed' ? `<button class="btn" data-tab="notes">${c.a.showNotes}</button>` : ''}<button class="btn ${S.trunc === 'idle' ? 'pri' : ''}" data-v5="tsearch" ${busy ? 'disabled aria-disabled="true"' : ''}>${ic('refresh')}${tr('Search Again', 'Szukaj ponownie')}</button></div></div>`;
  }
  const prevAB = LA.hooks.actionsBlock;
  LA.hooks.actionsBlock = (c, item) => {
    const r = prevAB(c, item);
    if (r || S.trunc === 'off') return r;
    if (item === 'nordlys' && ['finding', 'none'].includes(S.state)) return null;
    const list = LA.ids(item), w = LA.waiting(item);
    const n = list.filter((id) => ['need', 'failed', 'expired', 'disconnected'].includes(S.st[id])).length;
    const d = list.filter((id) => S.st[id] === 'done').length, x = list.filter((id) => S.st[id] === 'dismissed').length;
    const head = w ? `<div class="ahead"><span class="t">${c.a.hdr(list.length, n)}</span><span class="s">${c.a.hdrSub}</span></div>` : `<div class="ahead"><span class="t">${ic('check')} ${c.a.allDone}</span><span class="s">${c.a.allDoneSub(d, x)}</span></div>`;
    return `${head}${truncStrip(c)}<div class="alist" style="margin-top:10px">${list.map((id) => LA.actionCard(c, id)).join('')}</div><div class="trust">${ic('lock')}${c.a.trust}</div>`;
  };

  // ---------- PROPOSAL: the event card shows a 30-minute length as Lintel's suggestion when nobody said how long ----------
  const prevDK = LA.hooks.dataKey;
  LA.hooks.dataKey = (id) => (id === 'a2' && S.h30 === 'off' ? 'a2full' : prevDK(id));
  const DUR = [['10:00 – 10:15', '15'], ['10:00 – 10:30', '30'], ['10:00 – 10:45', '45'], ['10:00 – 11:00', '60'], ['10:00 – 11:30', '90']];
  LA.act.dur = (arg) => { const [id, v] = arg.split('|'); S.edits[id] = Object.assign(S.edits[id] || {}, { time: v, suggested: false }); S.menu = ''; LA.render(); };
  const prevNF = LA.hooks.nativeForm;
  LA.hooks.nativeForm = (c, id, a) => {
    if (!(a.type === 'event' && a.suggested !== undefined)) return prevNF(c, id, a);
    const k = c.a.k, key = 'dur:' + id;
    const items = DUR.map(([v, m]) => ({ label: tr(`${m} minutes`, `${m} minut`), sub: v, on: v === a.time, act: `dur:${id}|${v}` }));
    const time = `<span class="mwrap"><button class="pop" data-v5="menu:${key}" aria-haspopup="menu">${esc(a.time)}${ic('chevd')}</button>${LA.menu(key, items)}</span>`;
    const tag = a.suggested ? `<span class="sugg">${tr('Lintel’s suggestion', 'Podpowiedź Lintela')}</span>` : '';
    const hint = a.suggested ? `<span class="k"></span><div class="hint">${tr('Nobody said how long. Lintel suggests 30 minutes. Change it if you like.', 'Nikt nie powiedział, jak długo. Lintel podpowiada 30 minut. Zmień, jeśli trzeba.')}</div>` : '';
    return `<div class="fg"><span class="k">${k.title}</span>${LA.field(id, 'title', a.title)}
      <span class="k">${k.when}</span><div class="two">${LA.pop(a.when)}${time}${tag}</div>${hint}
      <span class="k">${k.guests}</span><div>${LA.people(a.guests, c.a.addGuest)}${!a.guests.length && S.cal === 'off' ? `<div class="hint" style="margin-top:4px">${c.v5.emptyGuests}</div>` : ''}</div>${S.mail === 'nomail' ? '' : `<span class="k">${k.where}</span><div class="two">${LA.pop(a.where)}</div>`}
      ${a.desc ? `<span class="k top">${k.desc}</span>${LA.area(id, 'desc', a.desc, 3)}` : ''}
      <span class="k">${k.cal}</span><div class="two">${LA.pop(S.mail === 'nomail' ? LA.t().set.macCal[0] : a.cal)}</div></div>`;
  };
  LA.onSet.h30 = (v) => { S.h30 = v; delete S.edits.a2; };

  // ---------- Connected apps: a Reminders row; Stage 1 shows no Zapier suggestions row and no Jira Data Center switch ----------
  const prevApps = LA.screens.apps;
  LA.screens.apps = (c) => {
    let h = prevApps(c);
    const label = c.set.macCal[0], at = h.indexOf(`>${label}<div class="help">`);
    if (at > 0) {
      const end = h.indexOf('</span></div>', at) + '</span></div>'.length;
      const help = S.rperm === 'before' ? tr('Not asked yet. macOS asks when you approve your first reminder.', 'Jeszcze nie pytano. macOS zapyta przy zatwierdzeniu pierwszego przypomnienia.') : S.rperm === 'denied' ? tr('Access is off. Lintel can’t add reminders until you allow it.', 'Dostęp jest wyłączony. Lintel nie doda przypomnień, dopóki nie zezwolisz.') : tr('Lintel adds a reminder only when you approve it.', 'Lintel dodaje przypomnienie dopiero wtedy, gdy je zatwierdzisz.');
      const right = S.rperm === 'before' ? `<span class="okdot off">${tr('Not asked yet', 'Nie pytano')}</span>` : S.rperm === 'denied' ? `<span class="okdot warn">${tr('Off', 'Wyłączone')}</span><button class="btn" data-v5="rsettings">${ic('out')}${tr('Open System Settings', 'Otwórz Ustawienia systemowe')}</button>` : `<span class="okdot">${c.set.allowed}</span>`;
      const row = `<div class="row"><span class="appi c">${ic('reminder')}</span><div class="lbl">${tr('Reminders on this Mac', 'Przypomnienia na tym Macu')}<div class="help">${help}</div></div>${right}</div>`;
      h = h.slice(0, end) + row + h.slice(end);
    }
    const z = h.indexOf('data-v5="svc:zapierAgent"');
    if (z > 0 && !S.svc) { const s0 = h.lastIndexOf('<div class="row">', z), e0 = h.indexOf('</button></div>', z) + '</button></div>'.length; h = h.slice(0, s0) + h.slice(e0); }
    return h.replace(/<div class="seg" role="group" style="margin-bottom:10px">.*?<\/div>/s, '');
  };
  S.ed = 'cloud';
  LA.barRows = LA.barRows.map((f) => (c, seg) => f(c, seg).replace(/<button[^>]*data-val="zapierAgent"[^>]*>[^<]*<\/button>/g, '').replace(/<span class="sk-seg" role="group" aria-label="ed">.*?<\/span>/gs, ''));
})();
