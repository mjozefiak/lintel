/* Lintel actions prototype, iteration 6, LOCAL VARIANT (not in the PR): the recommendation of L0 for "Needs you" and for the file promise. nv=2.
   (a) two possible people: nothing is chosen, two buttons with name and address, the choice closes the question; (b) Send and Open as Draft stay off until the
   reason has an answer; (c) "Everything is right" only where there is something to confirm (an unsure speaker), and it is saved for good.
   The file promise: "Needs you" with the reason "Add a file" in the list; Open as Draft is ON (it is what settles it); no "I added the file" button.
   PROPOSAL for the owner. Loaded after v6-files.js. Everything is fictional. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic, tr = LA.tr;
  const v2 = () => S.nv === '2';
  const NY = ['n1', 'n2', 'n3'], FP = ['f1', 'f2', 'f3'];
  const PEOPLE = [['Sigrid Dahl', 'sigrid.dahl@fjord.example'], ['Sigrid Moen', 'sigrid.moen@fjord.example']];
  const DAYS = { today: ['Today · Fri 18 Dec', 'Dziś · pt. 18 gru', 'Fri 18 Dec', 'pt. 18 gru'], mon: ['Monday · Mon 21 Dec', 'Poniedziałek · pon. 21 gru', 'Mon 21 Dec', 'pon. 21 gru'] };
  LA.param('pick', ['', '1', '2'], '');
  LA.param('day', ['', 'today', 'mon', 'none'], '');
  const onNy = () => S.item === 'ny' && v2();
  const onFp = () => S.item === 'fp' && v2();
  const isEn = () => tr('en', 'pl') === 'en';
  const picked = () => (S.pick ? PEOPLE[+S.pick - 1] : null);
  const dayLabel = () => (S.day && S.day !== 'none' ? DAYS[S.day][isEn() ? 2 : 3] : '');
  const answered = (id) => (id === 'n1' ? !!S.pick : id === 'n2' ? String(S.conf || '').split(',').includes('n2') : id === 'n3' ? !!S.day : false);

  const prevApply = LA.hooks.applyState;
  LA.hooks.applyState = () => {
    if (prevApply) prevApply();
    if (onNy()) {
      if (S.pick) { S.edits.n1 = Object.assign(S.edits.n1 || {}, { to: [picked()], toTyped: true }); }
      else if (S.edits.n1) { delete S.edits.n1.to; delete S.edits.n1.toTyped; }
      if (S.day) S.edits.n3 = Object.assign(S.edits.n3 || {}, { due: dayLabel() });
      for (const id of NY) S.st[id] = answered(id) ? 'ready' : 'need';
      if (!LA.qs.get('sel')) S.open = 'n1';
    }
    if (onFp()) for (const id of FP) if (!['dismissed', 'done'].includes(S.st[id])) S.st[id] = 'need';
  };
  // the card names in nv=2: the first has no recipient until one is chosen
  const prevBlocked = LA.hooks.blocked;
  LA.hooks.blocked = (id, a) => (onNy() && NY.includes(id) && !answered(id)) || (prevBlocked ? prevBlocked(id, a) : false);

  LA.act.npick = (arg) => { const [id, v] = arg.split('|'); if (id === 'n1') S.pick = v; if (id === 'n3') S.day = v; LA.syncURL(); LA.render(); };
  LA.act.nsave = () => { S.conf = 'n2'; LA.syncURL(); LA.render(); };

  const quiet = (txt) => `<div class="okline v6conf">${ic('check')}${esc(txt)}</div>`;
  const prevNotices = LA.hooks.preNotices;
  LA.hooks.preNotices = (c, id, a) => {
    const h = prevNotices ? prevNotices(c, id, a) : '';
    if (!onNy() || !NY.includes(id) || ['dismissed', 'done'].includes(S.st[id])) return h;
    const tag = `<span class="prop">${tr('Proposal', 'Propozycja')}</span>`;
    if (id === 'n1') {
      if (S.pick) return h + quiet(tr(`You chose ${picked()[0]} · ${picked()[1]}.`, `Wybrano: ${picked()[0]} · ${picked()[1]}.`));
      const b = (i) => `<button class="btn lg choice" data-v5="npick:n1|${i + 1}"><b>${esc(PEOPLE[i][0])}</b> <span>${esc(PEOPLE[i][1])}</span></button>`;
      return h + `<div class="guard why" role="group" aria-label="${tr('Which Sigrid?', 'Którą Sigrid?')}">${ic('q')}<div style="flex:1"><b>${tr('Which Sigrid?', 'Którą Sigrid masz na myśli?')}</b>${tr('The invite has two guests called Sigrid. Choose one. Send and Open as Draft stay off until you do.', 'W zaproszeniu są dwie osoby o imieniu Sigrid. Wybierz jedną. Wyślij i Otwórz jako szkic są wyłączone, dopóki nie wybierzesz.')}
        <div class="choices">${b(0)}${b(1)}</div></div>${tag}</div>`;
    }
    if (id === 'n2') {
      if (answered('n2')) return h + quiet(tr('Confirmed and saved. Lintel keeps this answer.', 'Potwierdzone i zapisane. Lintel zachowuje tę odpowiedź.'));
      return h + `<div class="guard why" role="status">${ic('q')}<div style="flex:1"><b>${tr('Lintel couldn’t tell who said this', 'Lintel nie wie, kto to powiedział')}</b>${tr('Two people shared one microphone, so it isn’t clear who promised it. Lintel assumed you.', 'Dwie osoby mówiły do jednego mikrofonu, więc nie wiadomo, kto to obiecał. Lintel przyjął, że Ty.')}
        <div class="used">${tr('Lintel used: Anna Nowak (you) as the assignee', 'Lintel użył: Anna Nowak (Ty) jako osoby wykonującej')}</div>
        <div class="hint">${tr('Confirm it, or change the assignee below. You can approve after that.', 'Potwierdź to albo zmień osobę poniżej. Potem możesz zatwierdzić.')}</div></div>${tag}</div>`;
    }
    if (S.day) return h + quiet(S.day === 'none' ? tr('No due day. The reminder is added without one.', 'Bez terminu. Przypomnienie zostanie dodane bez dnia.') : tr(`Due: ${dayLabel()}.`, `Termin: ${dayLabel()}.`));
    const d = (k) => `<button class="btn lg choice" data-v5="npick:n3|${k}">${esc(DAYS[k][isEn() ? 0 : 1])}</button>`;
    return h + `<div class="guard why" role="group" aria-label="${tr('Nobody said when', 'Nikt nie powiedział kiedy')}">${ic('q')}<div style="flex:1"><b>${tr('Nobody said when', 'Nikt nie powiedział, kiedy')}</b>${tr('Choose a day, or add the reminder without one. Add to Reminders stays off until you do.', 'Wybierz dzień albo dodaj przypomnienie bez dnia. Dodaj do Przypomnień jest wyłączone, dopóki nie wybierzesz.')}
      <div class="choices">${d('today')}${d('mon')}<button class="btn lg choice" data-v5="npick:n3|none">${tr('No day', 'Bez dnia')}</button></div></div>${tag}</div>`;
  };

  // "Everything is right" only on the unsure speaker
  const prevHook = LA.hooks.webhookBtn;
  LA.hooks.webhookBtn = (c, id, a) => {
    const h = prevHook ? prevHook(c, id, a) : '';
    if (!onNy() || id !== 'n2' || answered('n2') || S.st[id] === 'dismissed') return h;
    return `<button class="btn lg" data-v5="nsave">${ic('check')}${tr('Everything is right', 'Wszystko się zgadza')}</button>${h}`;
  };
  document.addEventListener('input', (e) => { // changing the assignee is an answer too
    const el = e.target, id = el.dataset && el.dataset.edit;
    if (onNy() && id === 'n2' && !answered('n2') && el.dataset.key !== 'desc') { S.conf = 'n2'; LA.syncURL(); LA.render(); }
  });

  // the list row: the reason under "Needs you"
  const prevStatus = LA.hooks.statusOverride;
  LA.hooks.statusOverride = (c, id, a, s) => {
    if (s === 'need' && onNy() && NY.includes(id)) return `<span class="stt need why2"><span>${c.a.st.need}</span><small>${{ n1: tr('Which Sigrid?', 'Która Sigrid?'), n2: tr('Who said it?', 'Kto to powiedział?'), n3: tr('No day said', 'Brak dnia') }[id]}</small></span>`;
    if (s === 'need' && onFp() && FP.includes(id)) return `<span class="stt need why2"><span>${c.a.st.need}</span><small>${tr('Add a file', 'Dodaj plik')}</small></span>`;
    return prevStatus ? prevStatus(c, id, a, s) : '';
  };

  // Send and Open as Draft are both off until the question has an answer (only on the "Needs you" cards that ask one)
  const wrap = (fn) => (...args) => {
    const html = fn(...args);
    if (!onNy()) return html;
    return html.replace(/<div class="cacts">([\s\S]*?)<\/div>/, (whole, inner) => {
      const m = inner.match(/data-act="approve" data-id="(n\d)"/);
      if (!m || answered(m[1])) return whole;
      return whole.replace(/<button class="btn lg">(?=(?:(?!<\/button>)[\s\S])*?(?:Open as Draft|Otwórz jako szkic))/, '<button class="btn lg" disabled aria-disabled="true">');
    });
  };
  ['note', 'inbox'].forEach((k) => { LA.screens[k] = wrap(LA.screens[k]); });
})();
