/* Lintel actions prototype, iteration 5: the new card kinds, the field renderer, errors, detection states, webhooks on cards,
   two mail accounts. Every choice here is an owner decision of 2026-12-10 (README, “Decisions of iteration 5”). Loaded after actions-v5.js. Everything is fictional. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic;
  const tr = (en, pl) => (S.lang === 'pl' ? pl : en);
  LA.tr = tr;
  Object.assign(LA.P, {
    hash: '<path d="M6.5 2.5 5.5 13.5M10.5 2.5 9.5 13.5M3 6h10.5M2.5 10h10.5"/>',
    brief: '<rect x="2.5" y="5" width="11" height="8" rx="1.5"/><path d="M6 5V3.8a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1V5M2.5 8.5h11"/>',
    bolt: '<path d="M9 2 4 9h3.5L7 14l5-7H8.5Z"/>',
    send: '<path d="M2.5 8 13.5 2.5 11 13.5 8 9.5ZM8 9.5l5.5-7"/>',
    dots: '<circle cx="3.5" cy="8" r="1"/><circle cx="8" cy="8" r="1"/><circle cx="12.5" cy="8" r="1"/>',
    circlecheck: '<circle cx="8" cy="8" r="5.8"/><path d="m5.5 8.2 1.8 1.8 3.2-3.6"/>',
    link: '<path d="M6.5 9.5 9.5 6.5M7 4.5l.8-.8a2.5 2.5 0 0 1 3.5 3.5l-.8.8M9 11.5l-.8.8a2.5 2.5 0 0 1-3.5-3.5l.8-.8"/>',
    refresh: '<path d="M13 8a5 5 0 1 1-1.5-3.5M13 2.5v3h-3"/>',
    download: '<path d="M8 2.5v8M4.5 7.5 8 11l3.5-3.5M3 13.5h10"/>',
    server: '<rect x="2.5" y="3" width="11" height="4" rx="1"/><rect x="2.5" y="9" width="11" height="4" rx="1"/><path d="M5 5h.01M5 11h.01"/>',
    trash: '<path d="M3 4.5h10M6.5 4.5V3h3v1.5M4.5 4.5l.6 8.5h5.8l.6-8.5"/>'
  });
  Object.assign(LA.TYPE_IC, { tool: 'bolt', crmtask: 'brief', slack: 'hash', asana: 'circlecheck', crmrec: 'brief', zapagent: 'bolt' });

  LA.param('errSel', ['none', 'timeout', 'serverError', 'forbidden', 'rejected', 'notFound', 'rateLimited', 'schemaChanged', 'schemaNative', 'unsupportedField', 'unknownOutcome'], 'none');
  LA.param('crm', ['hubspot', 'salesforce', 'both', 'none'], 'hubspot');
  LA.param('hooks', ['none', 'one', 'several'], 'one');
  LA.param('sum', ['yes', 'no'], 'yes');
  LA.param('det', ['none', 'failed', 'needsWriter'], 'none');
  LA.param('mac', ['strong', 'strongdl', 'weak'], 'strongdl');
  LA.param('zag', ['on', 'off'], 'on');
  LA.param('sendFrom', ['last', 'google', 'microsoft'], 'last');
  LA.param('manual', ['', 'm1', 'm2'], '');
  S.lastAcct = 'microsoft';

  const CARD_FOR = { timeout: 'a1', serverError: 'a3', forbidden: 'p3', rejected: 'p5', notFound: 'p1', rateLimited: 'p4', schemaChanged: 'p1', schemaNative: 's1', unsupportedField: 'p2', unknownOutcome: 'a1' };
  const clearCodes = () => { for (const id of Object.keys(S.code)) { delete S.code[id]; if (S.st[id] === 'failed') S.st[id] = 'ready'; } };
  LA.onSet.errSel = (v) => {
    clearCodes();
    if (v === 'none') return;
    const id = CARD_FOR[v];
    S.screen = 'note'; S.item = LA.itemOf(id); S.tab = 'actions'; S.open = id; S.code[id] = v;
    S.st[id] = v === 'unsupportedField' || v === 'schemaNative' ? 'ready' : 'failed';
  };

  LA.onSet.det = (v) => { S.det = v; S.item = 'old'; S.tab = v === 'none' ? 'notes' : 'actions'; };
  LA.onSet.manual = (v) => { S.manual = v; };
  LA.onSet.crm = (v) => { S.crm = v; if (S.manual && v !== 'both' && (v === 'none' || (v === 'hubspot') !== (S.manual === 'm1'))) S.manual = ''; };

  // ---------- bar rows ----------

  LA.barRows.push((c, seg) => {
    const L = (en, pl) => `<label>${tr(en, pl)}</label>`;
    const codes = ['none', 'timeout', 'serverError', 'forbidden', 'rejected', 'notFound', 'rateLimited', 'schemaChanged', 'schemaNative', 'unsupportedField', 'unknownOutcome'];
    return `${L('Error on the open card', 'Błąd na otwartej karcie')}${seg('errSel', codes.map((k) => [k, k === 'none' ? '–' : k]))}
      ${L('CRM', 'CRM')}${seg('crm', [['hubspot', 'HubSpot'], ['salesforce', 'Salesforce'], ['both', tr('Both', 'Oba')], ['none', tr('None', 'Brak')]])}
      ${L('Zapier suggestions (Z1)', 'Propozycje Zapiera (Z1)')}${seg('zag', [['on', tr('On', 'Wł.')], ['off', tr('Off', 'Wył.')]])}
      ${L('Webhooks', 'Webhooki')}${seg('hooks', [['none', '0'], ['one', '1'], ['several', '3']])}
      ${L('Notes have a summary', 'Notatki mają podsumowanie')}${seg('sum', [['yes', tr('Yes', 'Tak')], ['no', tr('No', 'Nie')]])}
      ${L('Quarterly check-in (D15)', 'Kwartalne podsumowanie (D15)')}${seg('det', [['none', tr('No detection ran', 'Wykrywanie nie ruszyło')], ['failed', tr('Failed', 'Nieudane')], ['needsWriter', tr('Needs a writer', 'Brak asystenta')]])}`;
  });

  // ---------- items, notes, tabs ----------
  Object.defineProperty(LA.itemIds, 'pipe', { enumerable: true, get: () => ['p1', 'p2', 'p3', 'p4', 'p5', 'p6'].concat(S.zag === 'off' ? [] : ['p7']) });
  LA.itemIds.old = [];
  Object.assign(LA.initSt, { p1: 'ready', p2: 'ready', p3: 'ready', p4: 'ready', p5: 'ready', p6: 'ready', p7: 'ready', m1: 'ready', m2: 'ready' });
  let started = false;
  LA.hooks.applyState = () => {
    if (started) return; started = true;
    // a link with ?errSel=timeout or ?det=failed opens the screen where that state shows
    if (S.item !== 'nordlys' && !new URLSearchParams(location.search).get('sel')) S.open = LA.firstId(S.item) || S.open;
    const e0 = S.errSel, d0 = S.det;
    if (e0 && e0 !== 'none') LA.onSet.errSel(e0);
    if (d0 && d0 !== 'none') LA.onSet.det(d0);
  };
  LA.hooks.dataKey = (id) => (id === 'p3' && S.crm === 'salesforce' ? 'p3s' : id);
  LA.hooks.noteSrc = (c, item) => {
    if (item === 'sync') return c.sync;
    if (item === 'pipe') { const p = Object.assign({}, c.pipe); p.tasks = p.tasks.map((t) => (t[3] === 'p7' && S.zag === 'off' ? t.slice(0, 3) : t)); return p; }
    if (item === 'old') return c.old;
    return c.note;
  };
  LA.hooks.tabsFor = (item) => {
    const all = ['notes', 'actions', 'mine', 'transcript'];
    return item === 'old' && S.det === 'none' ? all.filter((k) => k !== 'actions') : all; // D15: no Actions tab without detection
  };
  LA.hooks.noActions = (item) => item === 'old';
  LA.hooks.sidebarCount = (waiting) => waiting('nordlys') + waiting('sync') + waiting('pipe');

  LA.hooks.rowMeta = (c, x, waiting) => {
    if (x.id === 'pipe') { const w = waiting('pipe'); return `<span class="m">${x.m} · ${w ? c.waiting(w) : c.acts(LA.ids('pipe').length)}</span>`; }
    if (x.id === 'old') return `<span class="m">${x.m}${S.det === 'failed' ? ` · <span class="failt">${tr('Actions not found', 'Nie znaleziono akcji')}</span>` : S.det === 'needsWriter' ? ` · ${tr('Actions need a choice', 'Akcje wymagają wyboru')}` : ''}</span>`;
    return null;
  };

  // ---------- helpers ----------
  const menu = (key, items) => (S.menu === key ? `<div class="menu" role="menu">${items.map((i) => `<button role="menuitem" class="mi2 ${i.on ? 'on' : ''}" ${i.dis ? 'disabled' : ''} data-v5="${i.act}">${i.on ? ic('check') : '<span class="ck"></span>'}<span>${esc(i.label)}${i.sub ? `<span class="help">${esc(i.sub)}</span>` : ''}</span></button>`).join('')}</div>` : '');
  LA.menu = menu;
  LA.act.menu = (k) => { S.menu = S.menu === k ? '' : k; LA.render(); };
  const val = (id, f) => { const e = S.edits[id]; return e && Object.prototype.hasOwnProperty.call(e, 'f.' + f.id) ? e['f.' + f.id] : f.v; };
  const empty = (v) => v === '' || v === undefined || v === null || (Array.isArray(v) && !v.length);
  const appName = (a) => (a.type === 'tool' || a.type === 'zapagent' ? a.server : a.type === 'slack' ? 'Slack' : a.type === 'asana' ? 'Asana' : a.type === 'crmtask' || a.type === 'crmrec' ? a.crm : a.type === 'jira' ? 'Jira' : a.type === 'linear' ? 'Linear' : a.type === 'mail' ? 'Gmail' : 'Calendar');
  LA.appName = appName;
  const fieldOk = (id, a, f) => f.type === 'unsup' || f.type === 'fixed' || f.type === 'switch' || !empty(val(id, f));
  const missingOf = (id, a) => (a.fields || []).filter((f) => f.req && f.type !== 'unsup' && !fieldOk(id, a, f) && !(f.type === 'people' && f.fromInvite && S.cal === 'off' && false));
  LA.hooks.missing = (id, a) => (a.fields ? missingOf(id, a).length > 0 : false);

  // ---------- the one field renderer (spec: "one card renderer draws every card from its typed fields") ----------
  function fieldControl(c, id, a, f) {
    const v = val(id, f), bad = S.err[id] === 'req' && f.req && empty(v) && f.type !== 'switch' && f.type !== 'fixed';
    const key = 'f.' + f.id;
    switch (f.type) {
      case 'text': return `${LA.field(id, key, v, f.ph || '', bad)}${f.max ? `<div class="hint right">${String(v).length}/${f.max}</div>` : ''}`;
      case 'long': return LA.area(id, key, v, f.summary ? 5 : 3);
      case 'choice': {
        const mk = `ch:${id}|${f.id}`;
        return `<div class="mwrap"><button class="pop ${bad ? 'bad' : ''}" data-v5="menu:${mk}" aria-haspopup="menu">${esc(v || tr('Choose…', 'Wybierz…'))}${ic('chevd')}</button>${menu(mk, (f.opts || []).map((o, i) => ({ label: o, on: o === v, act: `pick:${id}|${f.id}|${i}` })))}</div>`;
      }
      case 'date': return `<div class="two">${LA.pop(v || tr('Choose a date', 'Wybierz datę'))}</div>`;
      case 'datetime': { const [d, tm] = String(v).split(', '); return `<div class="two">${LA.pop(d)}${LA.pop(tm || '9:00')}</div>`; }
      case 'people': {
        const list = f.fromInvite && S.cal === 'off' && !(S.edits[id] && S.edits[id].toTyped) ? [] : v;
        return `${LA.people(list, f.ph || tr('Add an address', 'Dodaj adres'), bad)}${!list.length && f.fromInvite && S.cal === 'off' ? `<div class="hint" style="margin-top:4px">${c.v5.emptyGuests}</div>` : ''}${f.fromInvite && list.length ? `<div class="hint" style="margin-top:4px">${tr('From the meeting’s calendar invite.', 'Z zaproszenia do tego spotkania w kalendarzu.')}</div>` : ''}`;
      }
      case 'number': return `<div class="two"><input class="in2 num ${bad ? 'req' : ''}" inputmode="numeric" data-edit="${id}" data-key="${key}" value="${esc(v)}" placeholder="${esc(f.ph || '')}" aria-label="${esc(f.k)}">${f.unit ? `<span class="hint">${f.unit}</span>` : ''}<span class="hint">${f.min !== undefined ? `${f.min} – ${Number(f.max).toLocaleString('en')}` : ''}</span></div>${f.miss && empty(v) ? `<div class="hint ${bad ? 'warn' : ''}" style="margin-top:4px">${tr('A number has to be said in the meeting. Lintel left this empty.', 'Liczba musi paść na spotkaniu. Lintel zostawił to pole puste.')}</div>` : ''}`;
      case 'switch': return `<div class="two"><button class="sw" role="switch" aria-checked="${!!v}" aria-label="${esc(f.k)}" data-v5="sw:${id}|${f.id}"></button><span class="hint">${v ? tr('On', 'Włączone') : tr('Off', 'Wyłączone')}</span></div>`;
      case 'list': return `<div class="chips">${v.map((x) => `<span class="pchip">${esc(x)}<button class="iconbtn" style="width:18px;height:18px" aria-label="${tr('Remove', 'Usuń')} ${esc(x)}">${ic('x')}</button></span>`).join('')}<input placeholder="${tr('Add', 'Dodaj')}" aria-label="${esc(f.k)}"></div>${f.maxItems ? `<div class="hint right">${tr('Up to', 'Do')} ${f.maxItems}</div>` : ''}`;
      case 'fixed': return `<div class="fixed">${ic('lock')}<span>${esc(v)}</span><span class="hint">${tr('Fixed by the action. Sent as it is.', 'Stałe w tej akcji. Wysyłane bez zmian.')}</span></div>`;
      case 'unsup': return `<div class="unsup ${S.code[id] === 'unsupportedField' && f.reqOnErr ? 'bad' : ''}">${ic('lock')}<span>${tr('Lintel can’t edit this field', 'Lintel nie edytuje tego pola')} <span class="hint">(${esc(f.kind)})</span></span></div>`;
      default: return '';
    }
  }
  function fieldsForm(c, id, a) {
    const fs = a.fields.filter((f) => f.type !== 'unsup' || (f.reqOnErr && S.code[id] === 'unsupportedField'));
    const long = fs.length > 10;
    const keep = (f) => f.req || f.type === 'unsup' || f.type === 'fixed' || (f.type === 'switch' ? f.v === true : !empty(val(id, f)));
    const shown = long && !S.fold[id] ? fs.filter(keep) : fs;
    const hidden = fs.length - shown.length;
    const unsupOpt = a.fields.filter((f) => f.type === 'unsup' && !f.reqOnErr);
    const rows = shown.map((f) => `<span class="k ${['long', 'list', 'people'].includes(f.type) ? 'top' : ''}">${esc(f.k)}${f.req ? '<span class="rq" title="' + tr('Required', 'Wymagane') + '"> *</span>' : ''}</span><div>${fieldControl(c, id, a, f)}${f.ai ? `<div class="hint warn" style="margin-top:4px">${ic('warn')} ${tr(`${a.server}’s AI reads this and decides what happens. Lintel can’t show the result before it runs.`, `AI ${a.server} czyta to i decyduje, co się stanie. Lintel nie pokaże wyniku przed uruchomieniem.`)}</div>` : ''}</div>`).join('');
    const miss = S.err[id] === 'req' ? missingOf(id, a) : [];
    return `${miss.length ? `<div class="hint warn" role="alert" style="margin:0 0 8px">${tr('Fill in', 'Uzupełnij')}: ${miss.map((f) => esc(f.k)).join(', ')}.</div>` : ''}<div class="fg">${rows}</div>
      ${hidden > 0 ? `<button class="link morefields" data-v5="fold:${id}">${tr(`Show ${hidden} more fields`, `Pokaż jeszcze pola: ${hidden}`)}${ic('chevd')}</button>` : long && S.fold[id] ? `<button class="link morefields" data-v5="fold:${id}">${tr('Show fewer fields', 'Pokaż mniej pól')}${ic('chev')}</button>` : ''}
      ${unsupOpt.length ? `<div class="hint" style="margin-top:8px">${ic('info')} ${tr(`${unsupOpt.length} field${unsupOpt.length > 1 ? 's' : ''} can’t be edited here and won’t be sent: ${unsupOpt.map((f) => f.k).join(', ')}.`, `Pól, których tu nie da się edytować i które nie zostaną wysłane: ${unsupOpt.length} (${unsupOpt.map((f) => f.k).join(', ')}).`)}</div>` : ''}
      <div class="hint legend">${tr('* Required', '* Wymagane')}</div>`;
  }
  // I2: a native card whose schema changed becomes the standard form (the same renderer as every dynamic card), with a notice above it
  LA.hooks.nativeForm = (c, id, a) => {
    if (a.type !== 'linear' || S.code[id] !== 'schemaNative') return null;
    const Fd = (fid, k, type, v, o) => Object.assign({ id: fid, k, type, v }, o || {});
    const fields = [
      Fd('team', tr('Team', 'Zespół'), 'choice', a.team, { req: true, opts: [a.team, 'Platform', 'Growth'] }),
      Fd('priority', tr('Priority', 'Priorytet'), 'choice', a.priority, { opts: ['Urgent', 'High', 'Medium', 'Low'] }),
      Fd('title', tr('Title', 'Tytuł'), 'text', a.summary, { req: true }),
      Fd('desc', tr('Description', 'Opis'), 'long', a.desc),
      Fd('cycle', tr('Cycle', 'Cykl'), 'choice', '', { opts: [tr('Current cycle', 'Bieżący cykl'), tr('Next cycle', 'Następny cykl')] })
    ];
    return fieldsForm(c, id, Object.assign({}, a, { fields }));
  };
  LA.act.pick = (arg) => { const [id, fid, i] = arg.split('|'); const a = LA.A(id), f = a.fields.find((x) => x.id === fid); S.edits[id] = Object.assign(S.edits[id] || {}, { ['f.' + fid]: f.opts[+i] }); S.menu = ''; LA.render(); };
  LA.act.sw = (arg) => { const [id, fid] = arg.split('|'); const a = LA.A(id), f = a.fields.find((x) => x.id === fid); S.edits[id] = Object.assign(S.edits[id] || {}, { ['f.' + fid]: !val(id, f) }); LA.render(); };
  LA.act.fold = (id) => { S.fold[id] = !S.fold[id]; LA.render(); };

  // ---------- kinds ----------
  const cost = (n, en, pl) => tr(en, pl);
  LA.kinds.tool = {
    ic: 'bolt', hold: () => 10,
    sub: (c, id, a) => a.server,
    label: (c, id, a) => tr(`Run in ${a.server}`, `Uruchom w ${a.server}`),
    form: (c, id, a) => fieldsForm(c, id, a),
    via: (c, id, a) => `${tr(`Through ${a.server}’s connector.`, `Przez łącznik ${a.server}.`)} ${tr(`It runs “${a.toolTitle}” with exactly these fields.`, `Uruchamia „${a.toolTitle}” dokładnie z tymi polami.`)}`,
    holdText: (c, id, a, s) => tr(`Running in ${a.server} in ${s} s`, `Uruchamianie w ${a.server} za ${s} s`),
    doneToast: (c, a) => tr(`Done in ${a.server}`, `Zrobione w ${a.server}`),
    res: (c, id, a) => tr(`Done in ${a.server} · Open in ${a.server}`, `Zrobione w ${a.server} · Otwórz w ${a.server}`),
    pop: (c, id, a) => `<div><span class="pk">${a.server}</span> ${esc(a.fields[0].k)}: ${esc(val(id, a.fields[0]))}</div>`
  };
  LA.kinds.zapagent = {
    ic: 'bolt', hold: () => 10,
    sub: (c, id, a) => `Zapier · ${a.app} · ${a.action}`,
    label: (c, id, a) => (a.fresh ? tr('Enable and Run in Zapier', 'Włącz i uruchom w Zapierze') : tr('Run in Zapier', 'Uruchom w Zapierze')),
    form: (c, id, a) => `<div class="zhead"><span class="appi z">Z</span><span class="arrow">→</span><span class="appi n">N</span><div><b>${tr(`${a.action} in ${a.app}`, `${a.action} w ${a.app}`)}</b><div class="hint">${tr('Zapier’s suggestions · fields checked in Zapier just now', 'Propozycje Zapiera · pola sprawdzone w Zapierze przed chwilą')}</div></div></div>${fieldsForm(c, id, a)}`,
    via: (c, id, a) => tr(`Through Zapier’s suggestions connector. It runs “${a.action}” in ${a.app} with exactly these fields.`, `Przez łącznik propozycji Zapiera. Uruchamia „${a.action}” w ${a.app} dokładnie z tymi polami.`),
    holdText: (c, id, a, s) => (a.fresh ? tr(`Enabling and running in Zapier in ${s} s. Undo turns nothing on.`, `Włączanie i uruchamianie w Zapierze za ${s} s. Cofnij niczego nie włącza.`) : tr(`Running in Zapier in ${s} s`, `Uruchamianie w Zapierze za ${s} s`)),
    doneToast: (c, a) => tr('Done in Zapier', 'Zrobione w Zapierze'),
    res: (c, id, a) => tr(`Done in ${a.app} through Zapier · Open in Zapier`, `Zrobione w ${a.app} przez Zapiera · Otwórz w Zapierze`),
    pop: (c, id, a) => `<div><span class="pk">Zapier</span> ${esc(a.app)}: ${esc(a.action)}</div><div class="pv">${esc(val(id, a.fields[1]))}</div>`
  };
  LA.kinds.crmtask = {
    ic: 'brief', hold: () => 6,
    sub: (c, id, a) => `${a.crm} · ${val(id, a.fields.find((f) => f.id === 'due'))}`,
    label: (c, id, a) => tr(`Create in ${a.crm}`, `Załóż w ${a.crm}`),
    form: (c, id, a) => fieldsForm(c, id, a),
    via: (c, id, a) => tr(`Created in ${a.crm} as you. ${a.crm} gets exactly these fields.`, `Zakładane w ${a.crm} jako Ty. ${a.crm} dostaje dokładnie te pola.`),
    holdText: (c, id, a, s) => tr(`Creating in ${a.crm} in ${s} s`, `Zakładanie w ${a.crm} za ${s} s`),
    doneToast: (c, a) => tr(`Created in ${a.crm}`, `Założono w ${a.crm}`),
    res: (c, id, a) => tr(`Created in ${a.crm} · Open in ${a.crm}`, `Założono w ${a.crm} · Otwórz w ${a.crm}`),
    pop: (c, id, a) => `<div><span class="pk">${a.crm}</span> ${esc(val(id, a.fields[0]))}</div><div class="pv">${esc(val(id, a.fields[1]))}</div>`
  };
  LA.kinds.slack = {
    ic: 'hash', hold: () => 10,
    sub: (c, id, a) => `Slack · ${a.fields[0].v[0][0]}`,
    label: () => tr('Send in Slack', 'Wyślij na Slacku'),
    form: (c, id, a) => fieldsForm(c, id, a),
    via: () => tr('Posted in the Brightline workspace as you. Slack gets exactly this message.', 'Wysyłane w przestrzeni Brightline jako Ty. Slack dostaje dokładnie tę wiadomość.'),
    holdText: (c, id, a, s) => tr(`Sending in Slack in ${s} s`, `Wysyłanie na Slacku za ${s} s`),
    doneToast: () => tr('Sent in Slack', 'Wysłano na Slacku'),
    res: (c, id, a) => tr('Sent to #sales · Open in Slack', 'Wysłano na #sales · Otwórz na Slacku'),
    pop: (c, id, a) => `<div><span class="pk">${tr('To', 'Do')}</span> ${esc(a.fields[0].v[0][0])}</div><div class="pv">${esc(val(id, a.fields[1]))}</div>`
  };
  LA.kinds.asana = {
    ic: 'circlecheck', hold: () => 6,
    sub: (c, id, a) => `Asana · ${val(id, a.fields[0])}`,
    label: () => tr('Create in Asana', 'Załóż w Asanie'),
    form: (c, id, a) => fieldsForm(c, id, a),
    via: () => tr('Through Asana’s connector. Asana gets exactly these fields.', 'Przez łącznik Asany. Asana dostaje dokładnie te pola.'),
    holdText: (c, id, a, s) => tr(`Creating in Asana in ${s} s`, `Zakładanie w Asanie za ${s} s`),
    doneToast: () => tr('Created in Asana', 'Założono w Asanie'),
    res: () => tr('Created in Asana · Open in Asana', 'Założono w Asanie · Otwórz w Asanie'),
    pop: (c, id, a) => `<div><span class="pk">${tr('Project', 'Projekt')}</span> ${esc(val(id, a.fields[0]))}</div><div class="pv">${esc(val(id, a.fields[1]))}</div>`
  };
  LA.kinds.crmrec = {
    ic: 'brief', hold: () => 6,
    sub: (c, id, a) => `${a.crm} · ${tr('saved by you', 'zapisane przez Ciebie')}`,
    label: (c, id, a) => tr(`Save to ${a.crm}`, `Zapisz w ${a.crm}`),
    form: (c, id, a) => {
      const f = a.fields.map((x) => (x.summary && S.sum === 'no' ? Object.assign({}, x, { v: '' }) : x));
      const note = S.sum === 'no' ? `<div class="hint" style="margin:6px 0 0">${tr('These notes have no summary. Write one, or save the meeting without it.', 'Te notatki nie mają podsumowania. Napisz je albo zapisz spotkanie bez niego.')}</div>` : '';
      return fieldsForm(c, id, Object.assign({}, a, { fields: f })) + note;
    },
    via: (c, id, a) => tr(`Saved in ${a.crm} as you. Only the fields above are saved: no transcript, no quote.`, `Zapisywane w ${a.crm} jako Ty. Zapisują się tylko pola powyżej: bez transkryptu i cytatu.`),
    holdText: (c, id, a, s) => tr(`Saving to ${a.crm} in ${s} s`, `Zapisywanie w ${a.crm} za ${s} s`),
    doneToast: (c, a) => tr(`Saved to ${a.crm}`, `Zapisano w ${a.crm}`),
    res: (c, id, a) => tr(`Saved to ${a.crm} · Open in ${a.crm}`, `Zapisano w ${a.crm} · Otwórz w ${a.crm}`),
    pop: (c, id, a) => `<div><span class="pk">${a.crm}</span> ${esc(val(id, a.fields[0]))}</div>`
  };


  // ---------- errors (every ConnectorError of the spec + D14) ----------
  const errCopy = (code, a) => {
    const n = appName(a);
    const tool = a.type === 'tool';
    const T = {
      timeout: [tr(`${n} didn’t answer in time`, `${n} nie odpowiedział na czas`), tr('The draft is kept here. Try again in a moment.', 'Szkic zostaje tutaj. Spróbuj za chwilę.')],
      serverError: [tr(`${n} had a problem`, `${n} ma problem`), tr('It’s on their side. The draft is kept here. Try again later.', 'To po ich stronie. Szkic zostaje tutaj. Spróbuj później.')],
      forbidden: [tr(`${n} says you don’t have permission`, `${n} mówi, że nie masz uprawnień`), tr(`Check your access in ${n}, or copy the text and do it there.`, `Sprawdź dostęp w ${n} albo skopiuj tekst i zrób to tam.`)],
      rejected: [tr(`${n} didn’t accept this`, `${n} tego nie przyjął`), tr('Check the fields below and try again.', 'Sprawdź pola poniżej i spróbuj ponownie.')],
      notFound: tool ? [tr(`${n} no longer has this action`, `${n} nie ma już tej akcji`), tr(`It may have been renamed or turned off in ${n}. Nothing was sent.`, `Mogła zostać zmieniona lub wyłączona w ${n}. Nic nie zostało wysłane.`)]
        : [tr(`${n} can’t find this`, `${n} tego nie znajduje`), tr('The project, channel or person may have been deleted or renamed. Nothing was sent.', 'Projekt, kanał lub osoba mogły zostać usunięte albo przemianowane. Nic nie zostało wysłane.')],
      rateLimited: [tr(`${n} is busy`, `${n} jest zajęty`), tr('Too many requests right now. Try again in a minute.', 'Za dużo żądań w tej chwili. Spróbuj za minutę.')],
      schemaChanged: [tr(`This ${n} action changed`, `Ta akcja ${n} się zmieniła`), tr('Its fields are different from when Lintel prepared this. Nothing was sent.', 'Jej pola różnią się od tych, gdy Lintel to przygotował. Nic nie zostało wysłane.')],
      unsupportedField: [tr('This action needs a field Lintel can’t fill in', 'Ta akcja wymaga pola, którego Lintel nie umie wypełnić'), tr(`${n} requires “${tr('Custom fields', 'Pola niestandardowe')}”. Copy the text and do it in ${n}.`, `${n} wymaga pola „${tr('Custom fields', 'Pola niestandardowe')}”. Skopiuj tekst i zrób to w ${n}.`)],
      unknownOutcome: [tr(`Lintel couldn’t confirm it went through. Check ${n} before trying again.`, `Lintel nie może potwierdzić, czy to dotarło. Sprawdź ${n}, zanim spróbujesz ponownie.`), '']
    };
    return T[code];
  };
  LA.hooks.preNotices = (c, id, a) => {
    const code = S.code[id];
    if (code === 'unsupportedField') { const [b, x] = errCopy(code, a); return `<div class="guard" role="status">${ic('lock')}<div><b>${b}</b>${x}</div></div>`; }
    if (code === 'schemaNative' && a.type === 'linear') return `<div class="guard" role="status">${ic('info')}<div><b>${tr('Linear changed its form', 'Linear zmienił swój formularz')}</b>${tr('Lintel shows a standard form instead of its own layout. Check each field.', 'Lintel pokazuje standardowy formularz zamiast własnego układu. Sprawdź każde pole.')}</div></div>`;
    if (a.type === 'zapagent' && a.fresh) return `<div class="guard" role="status">${ic('info')}<div><b>${tr('Not turned on in Zapier yet', 'Jeszcze niewłączona w Zapierze')}</b>${tr(`Lintel suggested this because of what was said. You haven’t turned “${a.action}” in ${a.app} on in Zapier. Approving turns it on and runs it. Nothing happens until you click.`, `Lintel zaproponował to na podstawie rozmowy. Akcja „${a.action}” w ${a.app} nie jest włączona w Zapierze. Zatwierdzenie włącza ją i uruchamia. Nic się nie stanie, dopóki nie klikniesz.`)}</div></div>`;
    return '';
  };
  LA.hooks.errNotice = (c, id, a) => {
    const code = S.code[id];
    if (!code || code === 'schemaNative') return '';
    const [b, x] = errCopy(code, a) || ['', ''];
    return `<div class="cerr" role="alert">${ic('warn')}<div><b>${code === 'unknownOutcome' ? b : tr('Didn’t go through', 'Nie udało się') + ' · ' + b}</b>${x}</div></div>`;
  };
  LA.hooks.blocked = (id) => { const code = S.code[id]; return code === 'unsupportedField' || code === 'notFound' || code === 'schemaChanged'; };
  LA.hooks.failActions = (c, id, a) => {
    const code = S.code[id], n = appName(a);
    if (code === 'schemaNative') return null; // the card stays approvable: it shows the standard form (I2)
    const copy = `<button class="btn lg" data-act="copytext" data-id="${id}">${ic('copy')}${S.copied === id ? tr('Copied', 'Skopiowano') : c.a.copyTxt}</button>`;
    const open = `<button class="btn ${code === 'unknownOutcome' || code === 'forbidden' ? 'pri' : ''} lg" data-v5="open:${id}">${ic('out')}${tr(`Open ${n}`, `Otwórz ${n}`)}</button>`;
    const retry = `<button class="btn ${code === 'unknownOutcome' ? '' : 'pri'} lg" data-act="approve" data-id="${id}">${c.a.retry}</button>`;
    if (code === 'unknownOutcome') return { pri: open, extra: retry };
    if (code === 'forbidden') return { pri: open, extra: copy };
    if (code === 'schemaChanged') return { pri: copy.replace('btn lg', 'btn pri lg'), extra: open };
    if (code === 'notFound') return { pri: copy.replace('btn lg', 'btn pri lg'), extra: open };
    if (code === 'rejected') return { pri: retry, extra: copy };
    return { pri: retry, extra: '' };
  };
  LA.hooks.statusOverride = (c, id, a, s) => {
    const code = S.code[id], L = c.a.st;
    if (s === 'done' && S.sent[id]) return `<span class="stt done">${ic('check')}${tr('Sent', 'Wysłane')}</span>`;
    if (code === 'unknownOutcome') return `<span class="stt fail">${L.notConfirmed}</span>`;
    if (code === 'unsupportedField') return `<span class="stt need">${L.cant}</span>`;
    if (code === 'schemaChanged' || code === 'notFound') return `<span class="stt fail">${code === 'notFound' ? tr('Not available', 'Niedostępne') : L.changed}</span>`;

    return null;
  };
  LA.act.open = (id) => { S.copied = ''; S.menu = 'openapp'; LA.render(); setTimeout(() => { if (S.menu === 'openapp') { S.menu = ''; LA.render(); } }, 1400); };
  const prevPre = LA.hooks.preNotices;

  // ---------- mail accounts (D17 = B; Settings “Send emails from” = last used by default, the card never waits for a choice) ----------
  const ACCTS = [['google', 'anna.nowak@brightline.example', 'Google'], ['microsoft', 'anna.nowak@brightline365.example', 'Microsoft']];
  LA.ACCTS = ACCTS;
  const dflt = () => (S.sendFrom === 'last' ? S.lastAcct : S.sendFrom);
  const acctOf = (id) => (S.acct[id] !== undefined ? S.acct[id] : dflt());
  const lastSub = (k) => (S.sendFrom === 'last' && k === S.lastAcct ? tr('Used for your last email', 'Użyte przy ostatnim mailu') : '');
  LA.hooks.acctMenu = (c, id) => {
    const cur = acctOf(id), a = ACCTS.find((x) => x[0] === cur), key = 'ac:' + id;
    const items = ACCTS.map((x) => ({ label: `${x[1]} (${x[2]})`, on: x[0] === cur, act: `acct:${id}|${x[0]}`, sub: lastSub(x[0]) }));
    return `${tr('Sends from', 'Wysyłka z')} <span class="mwrap"><button class="pop" data-v5="menu:${key}" aria-haspopup="menu">${esc(a[1])} (${a[2]})${ic('chevd')}</button>${menu(key, items)}</span>`;
  };
  LA.act.acct = (arg) => { const [id, k] = arg.split('|'); S.acct[id] = k; S.menu = ''; LA.render(); };
  LA.hooks.eventAcct = () => `${tr('Sent by the account of the calendar you pick.', 'Zaproszenia wyśle konto wybranego kalendarza.')} <span class="hint">${tr('Work (Google) sends from Google. Work (Microsoft) sends from Microsoft.', 'Praca (Google) wysyła z Google. Praca (Microsoft) wysyła z Microsoft.')}</span>`;
  LA.hooks.preApprove = (id, a) => { if (a.type === 'mail' && S.mail === 'both') S.lastAcct = acctOf(id); return false; };

  // ---------- webhooks on every card (D19, D20) ----------
  const HOOKS = ['Sales Zap', 'Pipeline alerts', 'n8n: CRM sync'];
  LA.HOOKS = HOOKS;
  LA.hooks.webhookBtn = (c, id, a) => {
    const n = S.hooks === 'none' ? 0 : S.hooks === 'one' ? 1 : 3;
    if (!n || ['done', 'sending', 'dismissed'].includes(S.st[id])) return '';
    const names = HOOKS.slice(0, n), key = 'wh:' + id;
    const note = tr('Sends the fields above, the meeting’s title and date, and the quote and speaker. Not the transcript, not the notes.', 'Wysyła pola powyżej, tytuł i datę spotkania oraz cytat i mówcę. Bez transkryptu i notatek.');
    if (n === 1) return `<button class="btn lg" data-v5="hook:${id}|0" title="${esc(note)}">${ic('send')}${tr(`Send to ${names[0]}…`, `Wyślij do ${names[0]}…`)}</button>`;
    return `<span class="mwrap"><button class="btn lg" data-v5="menu:${key}" aria-haspopup="menu">${ic('send')}${tr('Send to…', 'Wyślij do…')}${ic('chevd')}</button>${S.menu === key ? `<div class="menu" role="menu">${names.map((x, i) => `<button role="menuitem" class="mi2" data-v5="hook:${id}|${i}"><span class="ck"></span><span>${tr(`Send to ${x}…`, `Wyślij do ${x}…`)}</span></button>`).join('')}<div class="menunote">${esc(note)}</div></div>` : ''}</span>`;
  };
  LA.act.hook = (arg) => { const [id, i] = arg.split('|'); S.menu = ''; const a0 = LA.A(id); if ((LA.hooks.blocked && LA.hooks.blocked(id, a0)) || (LA.hooks.missing && LA.hooks.missing(id, a0))) { S.err[id] = 'req'; LA.render(); return; } LA.startHold(id, 10, { hook: HOOKS[+i] }); LA.nextOpen(id); LA.render(); };
  LA.hooks.holdHook = (c, T) => tr(`Sending to ${T.hook} in ${T.left} s`, `Wysyłanie do ${T.hook} za ${T.left} s`);

  // ---------- the Actions tab: Pipeline review (manual CRM card) and the meeting without detection ----------
  function crmBar(c) {
    if (S.crm === 'none') return '';
    const mk = (id, name) => (S.manual === id && S.st[id] !== 'done' ? '' : `<button class="btn" data-v5="crm:${id}">${ic('brief')}${tr(`Save to ${name}…`, `Zapisz w ${name}…`)}</button>`);
    const btns = (S.crm === 'hubspot' || S.crm === 'both' ? mk('m1', 'HubSpot') : '') + (S.crm === 'salesforce' || S.crm === 'both' ? mk('m2', 'Salesforce') : '');
    return btns ? `<div class="crmbar">${btns}<span class="hint">${tr('Log this meeting on a contact, company or deal. You write the summary.', 'Zapisz to spotkanie przy kontakcie, firmie lub szansie. Podsumowanie piszesz Ty.')}</span></div>` : '';
  }
  LA.act.crm = (id) => { S.manual = id; S.st[id] = 'ready'; S.open = id; LA.render(); };
  function pipeBlock(c) {
    const list = LA.ids('pipe'), n = list.length, w = LA.waiting('pipe');
    const nd = list.filter((id) => ['need', 'failed', 'expired', 'disconnected'].includes(S.st[id]) || LA.hooks.blocked(id, LA.A(id))).length;
    const d = list.filter((id) => S.st[id] === 'done').length, x = list.filter((id) => S.st[id] === 'dismissed').length;
    const head = w ? `<div class="ahead"><span class="t">${c.a.hdr(n, nd)}</span><span class="s">${c.a.hdrSub}</span></div>` : `<div class="ahead"><span class="t">${ic('check')} ${c.a.allDone}</span><span class="s">${c.a.allDoneSub(d, x)}</span></div>`;
    const man = S.manual ? LA.actionCard(c, S.manual) : '';
    return `${head}${crmBar(c)}<div class="alist">${man}${list.map((id) => LA.actionCard(c, id)).join('')}</div><div class="trust">${ic('lock')}${c.a.trust}</div>`;
  }
  function oldBlock(c) {
    const hs = LA.hooks.writerBlock ? LA.hooks.writerBlock(c) : '';
    if (S.det === 'failed') return `<div class="astate">${LA.ring('open', 64)}<h3>${tr('Lintel couldn’t find actions', 'Lintel nie mógł znaleźć akcji')}</h3><p>${tr('Something went wrong while it read this meeting. Your notes are fine.', 'Coś poszło nie tak przy czytaniu tego spotkania. Notatki są w porządku.')}</p><button class="btn pri lg" data-v5="retrydet">${c.a.retry}</button><button class="btn" data-tab="notes" style="margin-top:6px">${c.a.showNotes}</button></div>`;
    if (S.det === 'needsWriter') return hs;
    return ''; // no detection ran: the meeting has no Actions tab (D15), and “Save to <CRM>…” is not offered there (I4)
  }
  LA.act.retrydet = () => { S.det = 'none'; S.tab = 'notes'; LA.render(); };
  LA.hooks.actionsBlock = (c, item) => (item === 'pipe' ? pipeBlock(c) : item === 'old' ? oldBlock(c) : null);
  LA.hooks.inboxFoot = (c) => `<div class="inboxfoot">${S.days === 'forever' ? tr('Done and dismissed actions stay here. Change it in Settings → Meetings.', 'Zrobione i odrzucone akcje zostają tu zawsze. Zmienisz to w Ustawieniach → Spotkania.') : tr(`Done and dismissed actions stay here for ${S.days === '1' ? '1 day' : S.days + ' days'}. Change it in Settings → Meetings.`, `Zrobione i odrzucone akcje zostają tu przez ${S.days === '1' ? '1 dzień' : S.days + ' dni'}. Zmienisz to w Ustawieniach → Spotkania.`)}</div>`;


})();
