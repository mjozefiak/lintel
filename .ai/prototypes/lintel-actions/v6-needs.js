/* Lintel actions prototype, iteration 6: PROPOSAL "Needs you with a reason". A card that waits for you says why in plain words, shows what Lintel used,
   and can be confirmed without editing ("Everything is right"). Three reasons: a person Lintel is not sure about, a speaker Lintel could not tell,
   and a detail nobody said. Loaded after v6-cards.js. Only adds to the hooks. Everything is fictional. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic, tr = LA.tr;
  const IDS = ['n1', 'n2', 'n3'];
  const COMBOS = ['', 'n1', 'n2', 'n3', 'n1,n2', 'n1,n3', 'n2,n3', 'n1,n2,n3'];
  LA.param('nv', ['1', '2'], '1'); // 2 = the variant L0 recommends (v6-needs2.js): ask, then enable; confirm only where there is something to confirm
  LA.param('conf', COMBOS, ''); // which of the three cards you already confirmed (no edit)
  if (LA.qs.get('item') === 'ny') S.item = 'ny'; // the core's item list is fixed; the new meeting is set here
  const on = () => S.item === 'ny';
  const isConf = (id) => String(S.conf || '').split(',').includes(id);
  const mine = (id, a) => on() && a && a.why && IDS.includes(id);

  LA.itemIds.ny = IDS;
  Object.assign(LA.initSt, { n1: 'need', n2: 'need', n3: 'need' });
  const prevApply = LA.hooks.applyState;
  LA.hooks.applyState = () => {
    if (prevApply) prevApply();
    if (on() && !LA.qs.get('sel')) S.open = 'n1';
    if (on() && S.nv !== '2') for (const id of IDS) if (isConf(id) && S.st[id] === 'need') S.st[id] = 'ready';
  };
  const prevSrc = LA.hooks.noteSrc;
  LA.hooks.noteSrc = (c, item) => (item === 'ny' ? c.ny : prevSrc(c, item));
  const prevCount = LA.hooks.sidebarCount;
  LA.hooks.sidebarCount = (waiting) => prevCount(waiting) + (on() ? waiting('ny') : 0);
  const prevRow = LA.hooks.rowMeta;
  LA.hooks.rowMeta = (c, x, waiting) => (x.id === 'ny' ? `<span class="m">${x.m} · ${waiting('ny') ? c.waiting(waiting('ny')) : c.acts(3)}</span>` : prevRow(c, x, waiting));

  // ---------- the three reasons, in plain words ----------
  const R = {
    person: {
      title: tr('Lintel isn’t sure who Sigrid is', 'Lintel nie wie, o którą Sigrid chodzi'),
      text: tr('The invite has two guests called Sigrid. Lintel chose the one who spoke in this meeting.', 'W zaproszeniu są dwie osoby o imieniu Sigrid. Lintel wybrał tę, która odezwała się na spotkaniu.'),
      used: tr('Lintel used: Sigrid Dahl · sigrid.dahl@fjord.example (from the invite)', 'Lintel użył: Sigrid Dahl · sigrid.dahl@fjord.example (z zaproszenia)'),
      short: tr('Who is Sigrid?', 'Która Sigrid?')
    },
    speaker: {
      title: tr('Lintel couldn’t tell who said this', 'Lintel nie wie, kto to powiedział'),
      text: tr('Two people shared one microphone, so it isn’t clear who promised it. Lintel assumed you.', 'Dwie osoby mówiły do jednego mikrofonu, więc nie wiadomo, kto to obiecał. Lintel przyjął, że Ty.'),
      used: tr('Lintel used: Anna Nowak (you) as the assignee', 'Lintel użył: Anna Nowak (Ty) jako osoby wykonującej'),
      short: tr('Who said it?', 'Kto to powiedział?')
    },
    words: {
      title: tr('Nobody said when', 'Nikt nie powiedział, kiedy'),
      text: tr('The sentence has no day or time, so Lintel left the day empty. The reminder is added without a due day.', 'W zdaniu nie ma dnia ani godziny, więc Lintel zostawił dzień pusty. Przypomnienie zostanie dodane bez terminu.'),
      used: tr('Lintel used: no due day', 'Lintel użył: bez terminu'),
      short: tr('No day said', 'Brak dnia')
    }
  };
  const ok = () => tr('Everything is right', 'Wszystko się zgadza');

  const prevNotices = LA.hooks.preNotices;
  LA.hooks.preNotices = (c, id, a) => {
    let h = prevNotices ? prevNotices(c, id, a) : '';
    if (S.nv === '2') return h;
    if (!mine(id, a) || ['dismissed', 'done'].includes(S.st[id])) return h;
    if (isConf(id)) {
      return h + `<div class="okline v6conf">${ic('check')}${tr('You confirmed what Lintel used. Nothing was changed.', 'Potwierdzone: to, czego użył Lintel. Nic nie zostało zmienione.')}</div>`;
    }
    if (S.st[id] !== 'need') return h; // an edited card is ready; the reason is gone with it
    const r = R[a.why];
    return h + `<div class="guard why" role="status">${ic('q')}<div style="flex:1"><b>${r.title}</b>${r.text}<div class="used">${esc(r.used)}</div>
      <div class="hint">${tr('If something is wrong, change it below. Confirming changes nothing.', 'Jeśli coś się nie zgadza, popraw to poniżej. Potwierdzenie niczego nie zmienia.')}</div></div><span class="prop">${tr('Proposal', 'Propozycja')}</span></div>`;
  };

  // the confirmation sits next to the approve button
  const prevHook = LA.hooks.webhookBtn;
  LA.hooks.webhookBtn = (c, id, a) => {
    const h = prevHook ? prevHook(c, id, a) : '';
    if (S.nv === '2') return h;
    if (!mine(id, a) || S.st[id] !== 'need') return h;
    return `<button class="btn lg" data-v5="nconfirm:${id}">${ic('check')}${ok()}</button>${h}`;
  };
  LA.act.nconfirm = (id) => {
    const set = new Set(String(S.conf || '').split(',').filter(Boolean)); set.add(id);
    S.conf = IDS.filter((x) => set.has(x)).join(',');
    S.st[id] = 'ready';
    LA.syncURL(); LA.render();
  };
  // changing a field yourself also makes the card ready (what L0 described for #419); the core already shows "Edited"
  document.addEventListener('input', (e) => {
    const el = e.target, id = el.dataset && el.dataset.edit;
    if (!id || !on() || !IDS.includes(id) || S.st[id] !== 'need' || S.nv === '2') return;
    S.st[id] = 'ready'; LA.render();
  });

  // the reason also shows in the list row, on the right, under "Needs you"
  const prevStatus = LA.hooks.statusOverride;
  LA.hooks.statusOverride = (c, id, a, s) => {
    if (S.nv !== '2' && mine(id, a) && s === 'need') return `<span class="stt need why2"><span>${c.a.st.need}</span><small>${R[a.why].short}</small></span>`;
    return prevStatus ? prevStatus(c, id, a, s) : '';
  };
})();
