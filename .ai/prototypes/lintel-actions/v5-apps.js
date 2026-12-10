/* Lintel actions prototype, iteration 5: Settings → Connected apps with every connect flow, webhooks, disconnect and remove. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic, tr = LA.tr;
  LA.param('svc', ['', 'google', 'microsoft', 'jira', 'linear', 'asana', 'zapier', 'zapierAgent', 'make', 'hubspot', 'salesforce', 'slack', 'webhook', 'webhookEdit', 'disconnect', 'remove', 'missing'], '');
  LA.param('ph', ['start', 'waiting', 'failed', 'limit', 'admin', 'testing', 'insecure', 'ok', 'empty'], 'start');
  LA.param('ed', ['cloud', 'dc'], 'cloud');
  LA.param('auth', ['oauth', 'url'], 'oauth');
  LA.param('zp', ['', 'open'], '');
  Object.assign(LA.P, { arrowup: '<path d="M8 13V3M4 7l4-4 4 4"/>', server2: '<rect x="2.5" y="3" width="11" height="4" rx="1"/><rect x="2.5" y="9" width="11" height="4" rx="1"/>' });

  const SVC = {
    google: { n: 'Google', cls: 'g', ab: 'G', ph: ['start', 'waiting', 'failed', 'limit'] },
    microsoft: { n: 'Microsoft 365', cls: 'c', ab: 'M', ph: ['start', 'waiting', 'failed', 'admin'] },
    jira: { n: 'Jira', cls: 'j', ab: 'J', ph: ['start', 'testing', 'failed', 'insecure'] },
    linear: { n: 'Linear', cls: 'l', ab: 'L', ph: ['start', 'waiting', 'failed'] },
    asana: { n: 'Asana', cls: 'a', ab: 'A', ph: ['start', 'waiting', 'failed'] },
    zapier: { n: 'Zapier', cls: 'z', ab: 'Z', ph: ['start', 'waiting', 'failed', 'ok'] },
    zapierAgent: { n: tr('Zapier suggestions', 'Propozycje Zapiera'), cls: 'z', ab: 'Z', ph: ['start', 'waiting', 'failed', 'ok'] },
    make: { n: 'Make', cls: 'mk', ab: 'M', ph: ['start', 'testing', 'failed', 'ok'] },
    hubspot: { n: 'HubSpot', cls: 'h', ab: 'H', ph: ['start', 'waiting', 'failed'] },
    salesforce: { n: 'Salesforce', cls: 's', ab: 'S', ph: ['start', 'waiting', 'failed', 'admin'] },
    slack: { n: 'Slack', cls: 'k', ab: 'S', ph: ['start', 'waiting', 'failed', 'admin'] },
    webhook: { n: tr('Add a webhook', 'Dodaj webhook'), cls: 'w', ab: '↗', ph: ['start', 'insecure', 'testing', 'ok', 'failed'] },
    webhookEdit: { n: tr('Webhook', 'Webhook'), cls: 'w', ab: '↗', ph: ['start', 'testing', 'ok', 'failed'] },
    disconnect: { n: tr('Disconnect Google', 'Odłącz Google'), cls: 'g', ab: 'G', ph: ['start'] },
    remove: { n: tr('Remove Jira', 'Usuń Jirę'), cls: 'j', ab: 'J', ph: ['start'] },
    missing: { n: tr('Missing an app?', 'Brakuje aplikacji?'), cls: 'c', ab: '?', ph: ['start'] }
  };
  const PHN = { start: ['Start', 'Start'], waiting: ['Waiting', 'Czekanie'], failed: ['Failed', 'Nieudane'], limit: ['Google’s limit', 'Limit Google'], admin: ['Admin consent', 'Zgoda admina'], testing: ['Checking', 'Sprawdzanie'], insecure: ['Not https', 'Bez https'], ok: ['Connected', 'Połączono'] };
  const conn = (k) => {
    if (S.conn && S.conn[k] !== undefined) return S.conn[k];
    return ({ google: S.mail !== 'nomail', microsoft: S.mail === 'both', jira: S.state !== 'offline', linear: true, asana: true, zapier: true, zapierAgent: S.zag === 'on', make: true, hubspot: S.crm === 'hubspot' || S.crm === 'both', salesforce: S.crm === 'salesforce' || S.crm === 'both', slack: true })[k];
  };
  S.conn = {};

  LA.barRows.push((c, seg) => {
    if (S.screen !== 'apps') return '';
    const L = (en, pl) => `<label>${tr(en, pl)}</label>`;
    const ks = Object.keys(SVC), cur = SVC[S.svc];
    return `${L('Connect sheet', 'Arkusz łączenia')}${seg('svc', [['', '–'], ...ks.map((k) => [k, SVC[k].n.replace(tr('Add a webhook', 'Dodaj webhook'), tr('Add webhook', 'Dodaj webhook'))])])}
      ${cur && cur.ph.length > 1 ? `${seg('ph', cur.ph.map((p) => [p, tr(PHN[p][0], PHN[p][1])]))}` : ''}
      ${S.svc === 'jira' ? seg('ed', [['cloud', 'Cloud'], ['dc', 'Data Center']]) : ''}${S.svc === 'zapier' || S.svc === 'zapierAgent' ? `${L('Sign-in (pending step 0.3)', 'Logowanie (czeka na krok 0.3)')}${seg('auth', [['oauth', 'OAuth'], ['url', tr('Secret link', 'Tajny link')]])}` : ''}
      ${L('Zapier tools', 'Narzędzia Zapier')}${seg('zp', [['', tr('Folded', 'Zwinięte')], ['open', tr('Open', 'Otwarte')]])}`;
  });
  LA.onSet.svc = (v) => { S.svc = v; S.ph = 'start'; S.screen = 'apps'; };

  // ---------- the page ----------
  const TOOLS = { zapier: ['Add lead to Google Sheet', 'Draft message with Zapier AI', 'Send Gmail email', 'Add Notion comment', 'Add row to Airtable', 'Post message in Discord'], make: ['Create Trello card', 'Add Google Calendar event', 'Create Todoist task'] };
  function toolRows(k) {
    const list = TOOLS[k].filter((x) => !(S.i3 === 'C' && x === 'Draft message with Zapier AI'));
    return list.map((x, i) => `<div class="trow"><span class="quoted">“${esc(x)}”</span>${S.i13 === 'A' ? `<button class="sw" role="switch" aria-checked="${S['tool' + k + i] !== false}" aria-label="${esc(x)}" data-v5="toolsw:${k}${i}"></button>` : ''}</div>`).join('');
  }
  LA.act.toolsw = (k) => { S['tool' + k] = S['tool' + k] === false; LA.render(); };
  LA.act.zagsw = () => { S.zag = S.zag === 'on' ? 'off' : 'on'; LA.syncURL(); LA.render(); };
  LA.act.zp = () => { S.zp = S.zp === 'open' ? '' : 'open'; LA.render(); };
  function appsPage(c) {
    const row = (cls, ab, name, help, right, extra) => `<div class="row"><span class="appi ${cls}">${ab}</span><div class="lbl">${name}<div class="help">${help}</div>${extra || ''}</div>${right}</div>`;
    const btn = (k, label) => `<button class="btn" data-v5="svc:${k}">${label}</button>`;
    const stateRow = (k, help, opts) => {
      const o = opts || {};
      const on = conn(k), exp = S.state === 'offline' && k === 'google';
      const right = exp ? `<span class="okdot warn">${c.a.st.expired}</span>${btn(k, c.a.signIn)}` : on ? `<span class="okdot">${c.set.connected}</span>${btn(o.rm || 'disconnect', o.rm ? c.set.remove : c.set.disconnect)}` : `<span class="okdot off">${c.set.notConn}</span>${btn(k, c.set.connect)}`;
      return row(SVC[k].cls, SVC[k].ab, SVC[k].n, on ? help[0] : help[1], right);
    };
    const s = c.set;
    const hooksN = S.hooks === 'none' ? 0 : S.hooks === 'one' ? 1 : 3;
    const hookRows = LA.HOOKS.slice(0, hooksN).map((nm, i) => row('w', '↗', esc(nm), tr('https://hooks.example/…' + (i + 1) + ' · sends the card’s fields, title, date, quote and speaker', 'https://hooks.example/…' + (i + 1) + ' · wysyła pola karty, tytuł, datę, cytat i mówcę'), `<span class="okdot">${tr('Ready', 'Gotowy')}</span><button class="btn" data-v5="svc:webhookEdit">${tr('Edit…', 'Edytuj…')}</button>`)).join('') + `<div class="row"><span class="appi w">+</span><div class="lbl">${tr('Your own automation', 'Własna automatyzacja')}<div class="help">${tr('Zapier, Make, n8n or any HTTPS address. Cards can be sent there after you click.', 'Zapier, Make, n8n lub dowolny adres HTTPS. Karty można tam wysłać po Twoim kliknięciu.')}</div></div><button class="btn" data-v5="svc:webhook">${tr('Add Webhook…', 'Dodaj webhook…')}</button></div>`;
    const zp = (k) => {
      const open = k === 'zapier' && S.zp === 'open';
      const total = k === 'zapier' ? 46 : 3, shown = k === 'zapier' ? 40 : 3;
      const help = k === 'zapier'
        ? `${tr(`${shown} of ${total} tools offered`, `Oferowanych narzędzi: ${shown} z ${total}`)}${S.i3 === 'C' ? ` · ${tr('1 not offered: it takes an instruction that Zapier’s AI reads', '1 nieoferowane: przyjmuje polecenie, które czyta AI Zapiera')}` : ''} · <button class="link" data-v5="zp">${open ? tr('Hide tools', 'Ukryj narzędzia') : tr('Show tools', 'Pokaż narzędzia')}</button>`
        : tr('Toolbox · 3 scenarios you chose in Make', 'Toolbox · scenariusze wybrane przez Ciebie w Make: 3');
      const cap = k === 'zapier' ? `<div class="help capnote">${ic('info')}${tr(`${total - shown} tools aren’t offered: Lintel offers at most 40 per app. The ones you enabled in Zapier come first.`, `Narzędzi nieoferowanych: ${total - shown}. Lintel oferuje najwyżej 40 na aplikację. Najpierw te włączone u Ciebie w Zapierze.`)}</div>` : '';
      return row(SVC[k].cls, SVC[k].ab, SVC[k].n, help, `<span class="okdot">${s.connected}</span>${btn(k, k === 'make' ? tr('Change Token…', 'Zmień token…') : tr('Manage…', 'Zarządzaj…'))}`, (open ? `<div class="tools">${toolRows(k)}${cap}${LA.tag('i13', S.i13)}</div>` : '') + (k === 'zapier' && S.i25 === 'B' ? `<div class="trow" style="margin-top:6px"><span>${tr('Also let Lintel suggest actions I haven’t turned on', 'Pozwól też proponować akcje, których nie włączono')}<span class="help">${tr('Each one still needs your click, and it’s turned on only then.', 'Każda nadal wymaga Twojego kliknięcia i włącza się dopiero wtedy.')}</span></span><button class="sw" role="switch" aria-checked="${S.zag === 'on'}" aria-label="${tr('Zapier suggestions', 'Propozycje Zapiera')}" data-v5="zagsw"></button>${LA.tag('i25', S.i25)}</div>` : ''));
    };
    const agentRow = S.i25 === 'A' ? row('z', 'Z', tr('Zapier suggestions', 'Propozycje Zapiera'), conn('zapierAgent') ? tr('Lintel may suggest Zapier actions you haven’t turned on. You still approve each one, and it’s turned on only when you click.', 'Lintel może proponować akcje Zapiera, których nie włączono. Każdą nadal zatwierdzasz i włącza się dopiero po Twoim kliknięciu.') : tr('Let Lintel suggest Zapier actions, including ones you haven’t turned on. Each needs your click.', 'Pozwól Lintelowi proponować akcje Zapiera, także niewłączone. Każda wymaga Twojego kliknięcia.'), conn('zapierAgent') ? `<span class="okdot">${s.connected}</span><button class="btn" data-v5="svc:zapierAgent">${s.disconnect}</button>` : `<span class="okdot off">${s.notConn}</span><button class="btn" data-v5="svc:zapierAgent">${s.connect}</button>`, LA.tag('i25', S.i25)) : '';
    const autoGroup = `<div class="gh">${tr('Automations', 'Automatyzacje')}${LA.tag('i14', S.i14)}</div><div class="group">${zp('zapier')}${agentRow}${zp('make')}${hookRows}</div>`;
    const body = `<h2 class="ph2">${ic('plug')}${s.side.apps}</h2><p class="lead">${s.lead}</p>
      <div class="gh">${s.mailH}</div><div class="group">${stateRow('google', [s.google[1], tr('Sends the emails and invites you approve', 'Wysyła zatwierdzone przez Ciebie maile i zaproszenia')])}${S.mail === 'both' || true ? stateRow('microsoft', [tr('anna.nowak@brightline365.example · Outlook mail and calendar', 'anna.nowak@brightline365.example · poczta i kalendarz Outlook'), s.ms[1]]) : ''}${row('c', ic('cal'), s.macCal[0], s.macCal[1], `<span class="okdot">${s.allowed}</span>`)}</div>
      <div class="gh">${s.toolsH}</div><div class="group">${stateRow('jira', [s.jira[1], tr('Cloud or Data Center · your key is kept in your keychain', 'Cloud lub Data Center · klucz jest w Twoim pęku kluczy')], { rm: 'remove' })}${stateRow('linear', [s.linear[1], s.linear[1]])}${stateRow('asana', [s.asana[1], s.asana[1]])}${stateRow('hubspot', [tr('Logs meetings and creates tasks you approve', 'Zapisuje spotkania i zakłada zatwierdzone zadania'), tr('Log meetings and create tasks you approve', 'Zapisuj spotkania i zakładaj zatwierdzone zadania')])}${stateRow('salesforce', [tr('Logs meetings and creates tasks you approve', 'Zapisuje spotkania i zakłada zatwierdzone zadania'), tr('Log meetings and create tasks you approve', 'Zapisuj spotkania i zakładaj zatwierdzone zadania')])}${stateRow('slack', [tr('Brightline · sends the messages you approve', 'Brightline · wysyła zatwierdzone wiadomości'), tr('Send the messages you approve', 'Wysyłaj zatwierdzone wiadomości')])}${S.i14 === 'B' ? `${zp('zapier')}${agentRow}${zp('make')}${hookRows}` : ''}</div>
      ${S.i14 === 'B' ? LA.tag('i14', S.i14) : autoGroup}
      <div class="foot" style="margin-top:8px"><button class="link" style="color:var(--sec)" data-v5="svc:missing">${s.missing}</button></div>
      <div class="foot">${LA.ring('mark', 13)}${s.foot}</div>`;
    const PG = [['general', 'sliders'], ['dictation', 'mic'], ['meetings', 'meeting'], ['ai', 'spark'], ['apps', 'plug'], ['privacy', 'shield'], ['addons', 'puzzle'], ['about', 'info']];
    const side = `<aside class="side">${LA.lights()}<label class="field" style="margin:0 0 10px">${ic('search')}<input placeholder="${tr('Search settings', 'Szukaj w ustawieniach')}"></label>${PG.map(([k, i]) => `<button class="si ${k === 'apps' ? 'on' : ''}" ${k === 'meetings' ? 'data-go="settings"' : ''}>${ic(i)}<span>${s.side[k]}</span></button>`).join('')}</aside>`;
    return { side, body };
  }

  // ---------- sheets ----------
  const spin = () => `<svg class="ring r-live spin" width="40" height="40" viewBox="0 0 256 256" aria-hidden="true"><path class="rp" d="${LA.RING || 'M99.01 19.82A112 112 0 1 1 19.82 99.01L64.25 110.92A66 66 0 1 0 110.92 64.25Z'}"/><circle class="rd" cx="128" cy="128" r="34"/></svg>`;
  const frame = (title, sub, body, acts, cls) => `<div class="scrim" data-v5="scrim"><div class="sheet ${cls || ''}" role="dialog" aria-modal="true" aria-label="${esc(title)}" data-v5="stop"><h3>${esc(title)}</h3>${sub ? `<div class="help" style="margin-bottom:10px">${sub}</div>` : ''}${body}<div class="acts">${acts}</div></div></div>`;
  const B = (label, v5, cls) => `<button class="btn ${cls || ''}" data-v5="${v5}">${label}</button>`;
  const closeB = (label) => B(label || tr('Cancel', 'Anuluj'), 'close');
  LA.act.close = () => { S.svc = ''; S.ph = 'start'; LA.syncURL(); LA.render(); };
  LA.act.scrim = (a, el, e) => { if (e.target === el) LA.act.close(); };
  LA.act.stop = () => {};
  LA.act.phase = (p) => { S.ph = p; LA.syncURL(); LA.render(); };
  LA.act.signed = () => { S.conn[S.svc] = true; LA.act.close(); };
  LA.act.removeit = () => { const k = S.svc === 'disconnect' ? 'google' : 'jira'; S.conn[k] = false; LA.act.close(); };
  LA.act.copyreq = () => { S.copiedReq = true; LA.render(); };
  LA.act.ed = (v) => { S.ed = v; S.ph = 'start'; LA.render(); };
  const proto = (c) => `<button class="link protolink" data-v5="signed">${tr('Prototype: finish sign-in', 'Prototyp: zakończ logowanie')}</button>`;
  const err = (t1, t2) => `<div class="cerr" role="alert">${ic('warn')}<div><b>${t1}</b>${t2}</div></div>`;
  const note = (t1, t2, icn) => `<div class="guard" role="status">${ic(icn || 'info')}<div><b>${t1}</b>${t2}</div></div>`;
  const input = (label, v, ph, secure, bad) => `<div class="fg2"><span class="k">${label}</span><input class="in2 ${bad ? 'req' : ''}" ${secure ? 'type="password"' : ''} value="${esc(v)}" placeholder="${esc(ph || '')}" aria-label="${esc(label)}"></div>`;

  function oauthSheet(k, c) {
    const n = SVC[k].n, ph = S.ph;
    const what = {
      google: tr('After you sign in, Lintel can send the emails you approve and add the events you approve from your Google account. Lintel keeps the sign-in in your keychain.', 'Po zalogowaniu Lintel może wysyłać zatwierdzone przez Ciebie maile i dodawać zatwierdzone wydarzenia z Twojego konta Google. Lintel trzyma logowanie w Twoim pęku kluczy.'),
      microsoft: tr('After you sign in, Lintel can send the emails you approve and add the events you approve from your Microsoft account. Lintel keeps the sign-in in your keychain.', 'Po zalogowaniu Lintel może wysyłać zatwierdzone przez Ciebie maile i dodawać zatwierdzone wydarzenia z Twojego konta Microsoft. Lintel trzyma logowanie w Twoim pęku kluczy.'),
      linear: tr('Lintel opens Linear in your browser. After you sign in, it can create the issues you approve, with exactly the fields you see on the card.', 'Lintel otwiera Linear w przeglądarce. Po zalogowaniu może zakładać zatwierdzone zgłoszenia, dokładnie z polami widocznymi na karcie.'),
      asana: tr('Lintel opens Asana in your browser. After you sign in, it can create the tasks you approve, with exactly the fields you see on the card.', 'Lintel otwiera Asanę w przeglądarce. Po zalogowaniu może zakładać zatwierdzone zadania, dokładnie z polami widocznymi na karcie.'),
      hubspot: tr('Lintel opens HubSpot in your browser. After you sign in, it can save meetings and create the tasks you approve.', 'Lintel otwiera HubSpot w przeglądarce. Po zalogowaniu może zapisywać spotkania i zakładać zatwierdzone zadania.'),
      salesforce: tr('Lintel opens Salesforce in your browser. After you sign in, it can save meetings and create the tasks you approve.', 'Lintel otwiera Salesforce w przeglądarce. Po zalogowaniu może zapisywać spotkania i zakładać zatwierdzone zadania.'),
      slack: tr('Lintel opens Slack in your browser. After you sign in, it can send the messages you approve, as you.', 'Lintel otwiera Slacka w przeglądarce. Po zalogowaniu może wysyłać zatwierdzone wiadomości jako Ty.'),
      zapier: tr('Lintel opens Zapier in your browser. After you sign in, the actions you turned on in Zapier become cards you can approve. Lintel can’t see what an action does inside Zapier.', 'Lintel otwiera Zapiera w przeglądarce. Po zalogowaniu akcje włączone u Ciebie w Zapierze stają się kartami do zatwierdzenia. Lintel nie widzi, co akcja robi w Zapierze.'),
      zapierAgent: tr('Lintel opens Zapier in your browser. After you sign in, Lintel may suggest Zapier actions you haven’t turned on, such as one that creates a Notion page. Before a suggestion is shown, Lintel asks Zapier for its fields. Each suggestion needs your click, and the action is turned on only then. Lintel can’t see what an action does inside Zapier.', 'Lintel otwiera Zapiera w przeglądarce. Po zalogowaniu Lintel może proponować akcje Zapiera, których nie włączono, np. utworzenie strony w Notion. Zanim pokaże propozycję, pyta Zapiera o jej pola. Każda propozycja wymaga Twojego kliknięcia, a akcja włącza się dopiero wtedy. Lintel nie widzi, co akcja robi w Zapierze.'),
      make: tr('Lintel opens Make in your browser. After you sign in, the scenarios you enabled in Make become cards you can approve. Lintel can’t see what a scenario does inside Make.', 'Lintel otwiera Make w przeglądarce. Po zalogowaniu scenariusze włączone u Ciebie w Make stają się kartami do zatwierdzenia. Lintel nie widzi, co scenariusz robi w Make.')
    }[k];
    if (k === 'make') return makeSheet(c);
    if ((k === 'zapier' || k === 'zapierAgent') && S.auth === 'url' && ph !== 'ok') {
      const bad = ph === 'failed';
      return frame(tr(`Connect ${n}`, `Połącz ${n}`), `<span class="vnote2">${tr('Pending step 0.3: how ' + n + ' signs in is not confirmed yet. This is the secret-link variant.', 'Czeka na krok 0.3: sposób logowania do ' + n + ' nie jest jeszcze potwierdzony. To wariant z tajnym linkiem.')}</span>`,
        `<p>${tr(`Paste your ${n} MCP link. Anyone with this link can run your actions, so treat it like a password. Lintel keeps it in your keychain.`, `Wklej swój link MCP z ${n}. Każdy, kto go ma, może uruchamiać Twoje akcje, więc traktuj go jak hasło. Lintel trzyma go w Twoim pęku kluczy.`)}</p>${input(tr('Link', 'Link'), bad ? 'https://mcp.example/old-link' : '', 'https://…', true, bad)}${bad ? err(tr(`${n} didn’t accept this link`, `${n} nie przyjął tego linku`), tr('Copy it again from your MCP settings. Nothing was connected.', 'Skopiuj go ponownie z ustawień MCP. Nic nie zostało połączone.')) : ''}`,
        `${closeB()}${B(tr('Connect', 'Połącz'), 'phase:ok', 'pri')}`);
    }
    if (ph === 'start') return frame(tr(`Connect ${n}`, `Połącz ${n}`), (k === 'zapier' || k === 'zapierAgent') ? `<span class="vnote2">${tr('Pending step 0.3: how ' + n + ' signs in is not confirmed yet. This is the OAuth variant.', 'Czeka na krok 0.3: sposób logowania do ' + n + ' nie jest jeszcze potwierdzony. To wariant z OAuth.')}</span>` : '', `<p>${what}</p>`, `${closeB()}${B(tr('Open Browser', 'Otwórz przeglądarkę'), 'phase:waiting', 'pri')}`);
    if (ph === 'waiting') return frame(tr(`Connect ${n}`, `Połącz ${n}`), '', `<div class="waitbox">${spin()}<div><b>${tr(`Waiting for ${k === 'google' || k === 'microsoft' ? n : n}…`, `Czekam na ${n}…`)}</b><div class="help">${tr('Finish signing in in your browser. Lintel continues here.', 'Dokończ logowanie w przeglądarce. Lintel kontynuuje tutaj.')} <button class="link">${tr('Open the browser again', 'Otwórz przeglądarkę ponownie')}</button></div></div></div>${proto(c)}`, closeB());
    if (ph === 'failed') return frame(tr(`Connect ${n}`, `Połącz ${n}`), '', err(tr('Couldn’t sign in', 'Nie udało się zalogować'), tr(`${n} didn’t confirm the sign-in. Nothing was connected.`, `${n} nie potwierdził logowania. Nic nie zostało połączone.`)), `${closeB(tr('Close', 'Zamknij'))}${B(tr('Try Again', 'Spróbuj ponownie'), 'phase:waiting', 'pri')}`);
    if (ph === 'limit') return frame(tr('Connect Google', 'Połącz Google'), '', note(tr('Google limits sign-ins for Lintel right now', 'Google ogranicza teraz logowania do Lintela'), tr('Lintel is still waiting for Google to verify the app, and its sign-in limit is full. Until then emails open as drafts in your mail app. You can connect Microsoft instead.', 'Lintel nadal czeka, aż Google zweryfikuje aplikację, a limit logowań jest pełny. Do tego czasu maile otwierają się jako szkice w Twojej aplikacji pocztowej. Możesz zamiast tego połączyć Microsoft.'), 'lock'), `${closeB(tr('Close', 'Zamknij'))}${B(tr('Connect Microsoft…', 'Połącz Microsoft…'), 'svc:microsoft', 'pri')}`);
    if (ph === 'admin') return frame(tr(`Connect ${n}`, `Połącz ${n}`), '', note(tr('Your organization needs to approve Lintel', 'Twoja organizacja musi zatwierdzić Lintela'), k === 'microsoft' ? tr('Microsoft says only an administrator can allow Lintel to send mail for your organization. Copy a request to send them, then try again.', 'Microsoft mówi, że tylko administrator może zezwolić Lintelowi na wysyłanie poczty w Twojej organizacji. Skopiuj prośbę dla niego i spróbuj ponownie.') : k === 'slack' ? tr('Your Slack workspace needs an admin to approve Lintel first. Copy a request to send them, then try again.', 'Twoja przestrzeń Slack wymaga najpierw zgody administratora dla Lintela. Skopiuj prośbę dla niego i spróbuj ponownie.') : tr('Salesforce needs an administrator to allow Lintel in your org first. Copy a request to send them, then try again.', 'Salesforce wymaga najpierw zgody administratora dla Lintela w Twojej organizacji. Skopiuj prośbę dla niego i spróbuj ponownie.'), 'lock'), `${closeB(tr('Close', 'Zamknij'))}${B(S.copiedReq ? tr('Copied', 'Skopiowano') : tr('Copy Request for Admin', 'Skopiuj prośbę dla admina'), 'copyreq', 'pri')}`);
    if (ph === 'ok') return frame(tr(`${n} is connected`, `${n} połączono`), '', `<p>${tr('12 tools are offered, 6 are not (the limit is 40 per app).', 'Oferowanych narzędzi: 12, nieoferowanych: 6 (limit to 40 na aplikację).')}</p>`, B(tr('Done', 'Gotowe'), 'signed', 'pri'));
    return '';
  }
  function makeSheet(c) {
    const ph = S.ph, bad = ph === 'failed';
    const msg = bad ? err(tr('Make didn’t accept this token', 'Make nie przyjął tego tokenu'), tr('Copy it again from your toolbox settings in Make. Nothing was connected.', 'Skopiuj go ponownie z ustawień toolboxa w Make. Nic nie zostało połączone.')) : ph === 'testing' ? `<div class="waitbox">${spin()}<div><b>${tr('Checking with Make…', 'Sprawdzam w Make…')}</b></div></div>` : ph === 'ok' ? `<div class="okline">${ic('check')}${tr('Connected. 3 scenarios are in your toolbox.', 'Połączono. W Twoim toolboxie są 3 scenariusze.')}</div>` : '';
    return frame(tr('Connect Make', 'Połącz Make'), '', `<p>${tr('In Make, create a toolbox, add the scenarios Lintel may use, and copy its token. Lintel uses only the scenarios in that toolbox, never your other scenarios.', 'W Make utwórz toolbox, dodaj scenariusze, z których Lintel może korzystać, i skopiuj jego token. Lintel używa tylko scenariuszy z tego toolboxa, nigdy innych Twoich scenariuszy.')}</p>${input(tr('Toolbox token', 'Token toolboxa'), ph === 'start' ? '' : '••••••••••••', '', true, bad)}${msg}<div class="note-ln">${ic('lock')}<span>${tr('Your token is kept in your keychain. Lintel uses it only to run the scenarios you approve.', 'Token jest w Twoim pęku kluczy. Lintel używa go tylko do uruchamiania zatwierdzonych scenariuszy.')}</span></div>${ph === 'testing' ? proto(c) : ''}`, ph === 'ok' ? B(tr('Done', 'Gotowe'), 'signed', 'pri') : `${closeB()}${B(tr('Connect', 'Połącz'), ph === 'testing' ? 'signed' : 'phase:testing', 'pri')}`, 'wide');
  }
  function jiraSheet(c) {
    const dc = S.ed === 'dc', ph = S.ph;
    const seg = `<div class="seg" role="group" style="margin-bottom:10px"><button data-v5="ed:cloud" aria-pressed="${!dc}">Jira Cloud</button><button data-v5="ed:dc" aria-pressed="${dc}">Jira Data Center</button></div>`;
    const bad = ph === 'failed' || ph === 'insecure';
    const form = dc
      ? `${input(tr('Server address', 'Adres serwera'), ph === 'insecure' ? 'http://jira.brightline.example' : 'https://jira.brightline.example', 'https://jira.example.com', false, ph === 'insecure')}${input(tr('Personal access token', 'Osobisty token dostępu'), '••••••••••••', '', true, ph === 'failed')}<div class="help">${tr('Create it in Jira under your profile → Personal Access Tokens.', 'Utwórz go w Jirze w profilu → Personal Access Tokens.')}</div>`
      : `${input(tr('Site', 'Witryna'), 'brightline.atlassian.net', 'yourcompany.atlassian.net', false, false)}${input(tr('Email', 'E-mail'), S.me || 'anna.nowak@brightline.example', '', false, ph === 'failed')}${input(tr('API token', 'Token API'), '••••••••••••', '', true, ph === 'failed')}<div class="help"><button class="link">${tr('Create a token…', 'Utwórz token…')}</button> ${tr('in your Atlassian account.', 'na koncie Atlassian.')}</div>`;
    const msg = ph === 'insecure' ? err(tr('This address isn’t secure', 'Ten adres nie jest bezpieczny'), tr('Lintel connects only over https://. Use an address that starts with https://.', 'Lintel łączy się tylko przez https://. Użyj adresu zaczynającego się od https://.')) : ph === 'failed' ? err(tr('Jira didn’t accept this', 'Jira tego nie przyjęła'), dc ? tr('Check the address and the token. Nothing was connected.', 'Sprawdź adres i token. Nic nie zostało połączone.') : tr('Check the email and the token. Nothing was connected.', 'Sprawdź e-mail i token. Nic nie zostało połączone.')) : ph === 'testing' ? `<div class="waitbox">${spin()}<div><b>${tr('Checking with Jira…', 'Sprawdzam w Jirze…')}</b></div></div>` : '';
    return frame(tr('Connect Jira', 'Połącz Jirę'), '', `${seg}${form}${msg}<div class="note-ln">${ic('lock')}<span>${tr('Your token is kept in your keychain. Lintel uses it only to create the tickets you approve.', 'Token jest w Twoim pęku kluczy. Lintel używa go tylko do zakładania zatwierdzonych ticketów.')}</span></div>${ph === 'testing' ? proto(c) : ''}`, `${closeB()}${B(tr('Connect', 'Połącz'), ph === 'testing' ? 'signed' : 'phase:testing', 'pri')}`, 'wide');
  }
  function webhookSheet(edit) {
    const ph = S.ph;
    const what = tr('When you send a card here, Lintel sends the fields on the card, the meeting’s title and date, and the quote and who said it. Never the transcript or the notes. Lintel can’t see what your automation does with it.', 'Gdy wyślesz tu kartę, Lintel wysyła pola karty, tytuł i datę spotkania oraz cytat i mówcę. Nigdy transkryptu ani notatek. Lintel nie widzi, co Twoja automatyzacja z tym robi.');
    const res = ph === 'insecure' ? err(tr('Webhook addresses must start with https://', 'Adresy webhooków muszą zaczynać się od https://'), tr('Lintel sends nothing over plain http.', 'Lintel nie wysyła nic zwykłym http.')) : ph === 'testing' ? `<div class="waitbox">${spin()}<div><b>${tr('Sending a test…', 'Wysyłam test…')}</b></div></div>` : ph === 'ok' ? `<div class="okline">${ic('check')}${tr('Test sent. The address answered. Nothing from your meetings was included.', 'Test wysłany. Adres odpowiedział. Nic z Twoich spotkań nie zostało dołączone.')}</div>` : ph === 'failed' ? err(tr('The address didn’t answer', 'Adres nie odpowiedział'), tr('Check the address and try the test again.', 'Sprawdź adres i spróbuj testu ponownie.')) : '';
    const fields = `${input(tr('Name', 'Nazwa'), edit ? 'Pipeline alerts' : '', tr('Sales Zap', 'Sales Zap'), false, false)}${edit ? `<div class="fg2"><span class="k">${tr('Address', 'Adres')}</span><div class="fixed">${ic('lock')}<span>https://hooks.example/•••••••</span><span class="hint">${tr('Kept in your keychain', 'W Twoim pęku kluczy')}</span></div></div>` : input(tr('Address', 'Adres'), ph === 'insecure' ? 'http://hooks.example/abc' : '', 'https://…', false, ph === 'insecure')}${edit ? '' : input(tr('Secret (optional)', 'Sekret (opcjonalny)'), '', tr('Sent in a header so your automation can check it', 'Wysyłany w nagłówku, żeby automatyzacja mogła go sprawdzić'), true, false)}`;
    return frame(edit ? tr('Edit Webhook', 'Edytuj webhook') : tr('Add a Webhook', 'Dodaj webhook'), '', `${fields}<div class="note-ln">${ic('shield')}<span>${what}</span></div>${res}`, edit ? `<button class="btn danger" data-v5="svc:remove2" style="margin-right:auto">${tr('Remove…', 'Usuń…')}</button>${B(tr('Test', 'Test'), 'phase:testing')}${B(tr('Done', 'Gotowe'), 'close', 'pri')}` : `${closeB()}${B(tr('Test', 'Test'), 'phase:testing')}${B(tr('Add', 'Dodaj'), 'close', 'pri')}`, 'wide');
  }
  function confirmSheet(kind) {
    if (kind === 'disconnect') return frame(tr('Disconnect Google?', 'Odłączyć Google?'), '', `<p>${tr('Lintel stops sending from anna.nowak@brightline.example. Actions that need it wait and ask you to sign in again. Nothing already sent is changed.', 'Lintel przestaje wysyłać z anna.nowak@brightline.example. Akcje, które tego potrzebują, czekają i proszą o ponowne logowanie. To, co już wysłano, się nie zmienia.')}</p>`, `${B(tr('Cancel', 'Anuluj'), 'close', 'pri')}${B(tr('Disconnect', 'Odłącz'), 'removeit', 'danger')}`);
    return frame(tr('Remove Jira?', 'Usunąć Jirę?'), '', `<p>${tr('Lintel deletes the token from your keychain. Tickets Lintel already created stay in Jira. Waiting tickets say “Jira isn’t connected”.', 'Lintel usuwa token z Twojego pęku kluczy. Tickety, które Lintel już założył, zostają w Jirze. Czekające tickety pokażą „Jira nie jest połączona”.')}</p>`, `${B(tr('Cancel', 'Anuluj'), 'close', 'pri')}${B(tr('Remove', 'Usuń'), 'removeit', 'danger')}`);
  }
  function missingSheet() {
    const a = S.i18 === 'A';
    return frame(tr('Missing an app?', 'Brakuje aplikacji?'), '', `<p>${a ? tr('Lintel opens a problem report with the subject “Missing app:” filled in. Tell us which app you need there. Lintel adds nothing about you or your meetings.', 'Lintel otwiera zgłoszenie problemu z wpisanym tematem „Brakująca aplikacja:”. Napisz tam, której aplikacji potrzebujesz. Lintel nie dodaje nic o Tobie ani o Twoich spotkaniach.') : tr('Lintel opens the feature requests page in your browser, where you can ask for an app or vote for one.', 'Lintel otwiera w przeglądarce stronę próśb o funkcje, gdzie możesz poprosić o aplikację lub zagłosować na nią.')}</p>${LA.tag('i18', S.i18)}`, `${closeB()}${B(a ? tr('Open Report', 'Otwórz zgłoszenie') : tr('Open Page', 'Otwórz stronę'), 'close', 'pri')}`);
  }
  LA.act.svc = (k) => { if (k === 'remove2') { S.svc = 'remove'; S.ph = 'start'; } else { S.svc = k; S.ph = 'start'; } S.menu = ''; LA.syncURL(); LA.render(); };
  function sheet(c) {
    const k = S.svc; if (!k) return '';
    if (k === 'jira') return jiraSheet(c);
    if (k === 'webhook') return webhookSheet(false);
    if (k === 'webhookEdit') return webhookSheet(true);
    if (k === 'disconnect' || k === 'remove') return confirmSheet(k);
    if (k === 'missing') return missingSheet();
    return oauthSheet(k, c);
  }
  LA.sheet = { frame, B, closeB, err, note, input, spin };

  LA.screens.apps = (c) => {
    const { side, body } = appsPage(c);
    return `<div class="win setw wide">${side}<div class="spage">${body}</div>${sheet(c)}</div>`;
  };
})();
