/* Lintel actions prototype, iteration 6: PROPOSAL "the promise needs a file, the text says nothing". Lintel adds no attachments, so a card whose
   promise needs a file says so: "Add a file: <name>", "Open as Draft" instead of "Send", and "Lintel doesn't add attachments. Open the draft and add the
   file yourself." A second safeguard covers a mail whose own text says "attached"; a message with no draft (Slack) gets the note and "Copy Text".
   Loaded after v6-needs.js. Only adds to the hooks. Everything is fictional. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic, tr = LA.tr;
  const IDS = ['f1', 'f2', 'f3', 'f4'];
  if (LA.qs.get('item') === 'fp') S.item = 'fp';
  const on = () => S.item === 'fp';
  const mine = (id) => on() && IDS.includes(id);
  const bodyOf = (id, a) => (S.edits[id] && S.edits[id].body !== undefined ? S.edits[id].body : a.body) || '';
  // the text itself talks about a file: "attached", "w załączniku", "w załączeniu" (a dołączy/dołącz is not one)
  const says = (t) => /\battach|\benclos|załącz/i.test(t);
  const mentions = (id, a) => a.type === 'mail' && says(bodyOf(id, a));
  const fileName = (a) => (a.file || '').trim();

  LA.itemIds.fp = IDS;
  Object.assign(LA.initSt, { f1: 'ready', f2: 'ready', f3: 'ready', f4: 'ready' });
  const prevSrc = LA.hooks.noteSrc;
  LA.hooks.noteSrc = (c, item) => (item === 'fp' ? c.fp : prevSrc(c, item));
  const prevApply = LA.hooks.applyState;
  LA.hooks.applyState = () => { if (prevApply) prevApply(); if (on() && !LA.qs.get('sel')) S.open = 'f1'; };
  const prevCount = LA.hooks.sidebarCount;
  LA.hooks.sidebarCount = (waiting) => prevCount(waiting) + (on() ? waiting('fp') : 0);
  const prevRow = LA.hooks.rowMeta;
  LA.hooks.rowMeta = (c, x, waiting) => (x.id === 'fp' ? `<span class="m">${x.m} · ${c.acts(4)}</span>` : prevRow(c, x, waiting));
  const prevBlocked = LA.hooks.blocked;
  LA.hooks.blocked = (id, a) => (mine(id) ? true : prevBlocked ? prevBlocked(id, a) : false); // ⌘↵ must not "send" a card that has no Send

  const prevNotices = LA.hooks.preNotices;
  LA.hooks.preNotices = (c, id, a) => {
    const h = prevNotices ? prevNotices(c, id, a) : '';
    if (!mine(id) || ['dismissed', 'done'].includes(S.st[id])) return h;
    // variant v2 is approved by the owner (2026-12-19); the Slack card stays a proposal (Stage 2, left as in the pull request)
    const tag = S.nv === '2' && a.type !== 'slack' ? '' : `<span class="prop">${tr('Proposal', 'Propozycja')}</span>`;
    if (mentions(id, a)) {
      return h + `<div class="guard why file" role="status">${ic('plus')}<div style="flex:1"><b>${tr('Lintel doesn’t add attachments', 'Lintel nie dodaje załączników')}</b>${tr('This email says a file is attached. Open the draft and add the file yourself, or change the text.', 'Ten mail mówi, że plik jest w załączniku. Otwórz szkic i dodaj plik ręcznie albo zmień tekst.')}</div>${tag}</div>`;
    }
    const n = fileName(a);
    const head = n ? tr(`Add a file: ${n}`, `Dodaj plik: ${n}`) : tr('Add a file', 'Dodaj plik');
    const txt = a.type === 'slack'
      ? tr('Lintel doesn’t add attachments. Slack has no draft here, so copy the text and add the file in Slack yourself.', 'Lintel nie dodaje załączników. Tu nie ma szkicu na Slacku, więc skopiuj tekst i dodaj plik w Slacku ręcznie.')
      : tr('Lintel doesn’t add attachments. Open the draft and add the file yourself.', 'Lintel nie dodaje załączników. Otwórz szkic i dodaj plik ręcznie.');
    return h + `<div class="guard why file" role="status">${ic('plus')}<div style="flex:1"><b>${esc(head)}</b>${txt}</div>${tag}</div>`;
  };

  // Send is replaced (no "Send", no "Send in Slack"): the draft is the main button, or "Copy Text" for a message with no draft
  const wrap = (fn) => (...args) => {
    let html = fn(...args);
    if (!on()) return html;
    return html.replace(/Sends from [^<]*?\(Google\)\./, (s) => (/anna\./.test(s) ? tr('Opens as a draft in your mail app. Nothing is sent.', 'Otwiera się jako szkic w Twojej aplikacji pocztowej. Nic nie jest wysyłane.') : s)).replace(/Wysyłka z [^<]*?\(Google\)\./, tr('Opens as a draft in your mail app. Nothing is sent.', 'Otwiera się jako szkic w Twojej aplikacji pocztowej. Nic nie jest wysyłane.')).replace(/<div class="cacts">([\s\S]*?)<\/div>/, (whole, inner) => {
      const m = inner.match(/data-act="approve" data-id="(f\d)"/);
      if (!m || !IDS.includes(m[1])) return whole;
      const id = m[1];
      const isSlack = /Send in Slack|Wyślij na Slacku/.test(inner);
      const main = isSlack ? `<button class="btn pri lg" data-v5="noop">${ic('copy')}${tr('Copy Text', 'Kopiuj tekst')}</button>`
        : `<button class="btn pri lg" data-v5="noop">${ic('out')}${tr('Open as Draft', 'Otwórz jako szkic')}</button>`;
      const dismiss = `<button class="btn lg" data-act="dismiss" data-id="${id}">${tr('Dismiss', 'Odrzuć')}</button>`;
      return `<div class="cacts">${main}${dismiss}</div>`;
    });
  };
  ['note', 'inbox'].forEach((k) => { LA.screens[k] = wrap(LA.screens[k]); });

  // a mail whose text stops mentioning a file loses the second note (the note follows the text)
  document.addEventListener('input', (e) => {
    const el = e.target, id = el.dataset && el.dataset.edit;
    if (!id || !on() || !IDS.includes(id) || el.dataset.key !== 'body') return;
    const head = document.querySelector('.guard.file b'), was = !!head && /attachments|załączników/.test(head.textContent);
    if (was !== says(el.value)) LA.render();
  });
})();
