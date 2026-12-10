/* Lintel actions prototype, iteration 5: Settings → Meetings (find actions, who writes them, the D8/R1 alert, inbox days, calendar switch)
   and the sheets that sit over the note screen. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic, tr = LA.tr;
  LA.param('wr', ['none', 'claude', 'server'], 'none');
  LA.param('dl', ['idle', 'progress', 'done'], 'idle');
  LA.param('days', ['1', '3', '7', '30', 'forever'], '7');
  S.find = true; S.wsub = ''; S.notnow = false; S.sheet = ''; S.wclosed = false;
  S.inboxDays = 7;
  const F = LA.sheet;

  LA.barRows.push((c, seg) => {
    if (S.screen !== 'settings' && !(S.screen === 'note' && S.item === 'old')) return '';
    const L = (en, pl) => `<label>${tr(en, pl)}</label>`;
    return `${L('This Mac (R1)', 'Ten Mac (R1)')}${seg('mac', [['strong', tr('Model installed', 'Model zainstalowany')], ['strongdl', tr('Can run it, not downloaded', 'Uniesie, niepobrany')], ['weak', tr('Too weak', 'Za słaby')]])}
      ${L('Chosen', 'Wybrane')}${seg('wr', [['none', '–'], ['claude', 'Claude'], ['server', tr('My server', 'Mój serwer')]])}${seg('dl', [['idle', tr('Not downloaded', 'Niepobrany')], ['progress', tr('Downloading', 'Pobieranie')], ['done', tr('Downloaded', 'Pobrany')]])}`;
  });
  LA.onSet.mac = (v) => { S.mac = v; S.wsub = ''; S.notnow = false; S.wclosed = false; S.dl = 'idle'; S.wr = 'none'; };
  LA.onSet.cal = (v) => { S.cal = v; };
  LA.onSet.days = (v) => { S.days = v; S.inboxDays = v === 'forever' ? 0 : +v; };

  const needsWriter = () => !(S.mac === 'strong' || S.dl === 'done' || S.wr !== 'none');
  const modelName = 'Qwen3 30B';
  const writerLine = () => (S.mac === 'strong' || S.dl === 'done' ? tr(`This Mac · ${modelName}`, `Ten Mac · ${modelName}`) : S.wr === 'claude' ? tr('Claude (your notes stay on this Mac)', 'Claude (notatki zostają na tym Macu)') : S.wr === 'server' ? tr('My server · 127.0.0.1:11434', 'Mój serwer · 127.0.0.1:11434') : tr('Not chosen yet', 'Jeszcze nie wybrano'));

  // ---------- the choice (alert) ----------
  function choice(c, where) {
    const dlSize = '18.6 GB';
    if (S.dl === 'progress') return `<div class="status"><div class="waitbox" style="flex:1">${F.spin()}<div style="flex:1"><div class="t">${tr(`Downloading the actions model… 41%`, 'Pobieram model akcji… 41%')}</div><div class="prog"><i style="width:41%"></i></div><div class="help">${tr('7.6 of 18.6 GB. You can keep working.', '7,6 z 18,6 GB. Możesz dalej pracować.')}</div></div><button class="btn" data-v5="dlcancel">${tr('Cancel', 'Anuluj')}</button></div></div>`;
    const dlBtn = S.mac === 'strongdl' ? `<button class="btn pri" data-v5="dlstart">${ic('download')}${tr(`Download (${dlSize})`, `Pobierz (${dlSize})`)}</button>` : '';
    const notnow = S.i7 === 'A' ? '' : `<button class="btn" data-v5="notnow">${tr('Not now', 'Nie teraz')}</button>`;
    const title = S.mac === 'strongdl' ? tr('Download the actions model?', 'Pobrać model akcji?') : tr('This Mac can’t run the actions model', 'Ten Mac nie uruchomi modelu akcji');
    const body = S.mac === 'strongdl'
      ? tr(`Lintel finds actions with a larger model that runs on this Mac and works without internet. It needs ${dlSize}. Or choose another way.`, `Lintel szuka akcji większym modelem, który działa na tym Macu i nie potrzebuje internetu. Zajmuje ${dlSize}. Albo wybierz inny sposób.`)
      : tr('Choose how Lintel finds actions. Your notes stay on this Mac either way.', 'Wybierz, jak Lintel ma szukać akcji. Notatki zostają na tym Macu w obu przypadkach.');
    const sub = S.wsub === 'claude'
      ? `<div class="subpanel">${F.note(tr('Your meeting’s transcript goes to Anthropic', 'Transkrypt spotkania trafia do Anthropic'), tr('Meeting transcripts, speaker names and your approved dictionary terms leave this Mac and go to Anthropic to find actions. Your notes stay on this Mac. Choosing this is your consent.', 'Transkrypty spotkań, imiona mówców i zatwierdzone terminy ze słownika opuszczają tego Maca i trafiają do Anthropic, żeby znaleźć akcje. Notatki zostają na tym Macu. Wybór tej opcji oznacza Twoją zgodę.'), 'lock')}<div class="acts">${F.B(tr('Back', 'Wstecz'), 'wsub:')}${F.B(tr('Use Claude', 'Użyj Claude'), 'usewr:claude', 'pri')}</div></div>`
      : S.wsub === 'server'
        ? `<div class="subpanel">${F.input(tr('Address', 'Adres'), 'http://127.0.0.1:11434', 'http://127.0.0.1:11434', false, false)}<div class="okline">${ic('check')}${tr('Found a server on this Mac · 2 models', 'Znaleziono serwer na tym Macu · modele: 2')}</div><div class="help">${tr('Works only with a server on this Mac. The quality of the actions depends on the model you run, and Lintel can’t check it.', 'Działa tylko z serwerem na tym Macu. Jakość akcji zależy od uruchomionego modelu, a Lintel nie może jej sprawdzić.')}</div><div class="acts">${F.B(tr('Back', 'Wstecz'), 'wsub:')}${F.B(tr('Use This Server', 'Użyj tego serwera'), 'usewr:server', 'pri')}</div></div>`
        : '';
    const acts = sub ? '' : `<div class="acts left">${dlBtn}<button class="btn" data-v5="wsub:claude">${tr('Use Claude…', 'Użyj Claude…')}</button><button class="btn" data-v5="wsub:server">${tr('Use My Server…', 'Użyj mojego serwera…')}</button>${notnow}</div>`;
    return `<div class="choice ${where}"><div class="status warnst" style="align-items:flex-start">${ic('warn')}<div style="flex:1"><div class="t">${title}</div><div>${body}</div>${acts}${sub}</div></div>${LA.tag('i7', S.i7)}</div>`;
  }
  LA.act.dlstart = () => { S.dl = 'progress'; LA.render(); };
  LA.act.dlcancel = () => { S.dl = 'idle'; LA.render(); };
  LA.act.wsub = (v) => { S.wsub = v; LA.render(); };
  LA.act.usewr = (v) => { S.wr = v; S.wsub = ''; S.wclosed = true; LA.render(); };
  LA.act.notnow = () => { S.notnow = true; S.wclosed = true; LA.render(); };
  LA.act.wclose = () => { S.wclosed = true; LA.render(); };
  LA.act.csclose = () => { S.sheet = ''; LA.render(); };
  LA.act.sw2 = (k) => { if (k === 'find') S.find = !S.find; if (k === 'cal') S.cal = S.cal === 'on' ? 'off' : 'on'; LA.syncURL(); LA.render(); };
  LA.act.dmenu = (v) => { S.days = v; S.inboxDays = v === 'forever' ? 0 : +v; S.menu = ''; LA.syncURL(); LA.render(); };

  LA.hooks.writerBlock = (c) => {
    if (!needsWriter()) return `<div class="astate">${LA.ring('open', 64)}<h3>${tr('Actions are ready to find', 'Akcje są gotowe do wyszukania')}</h3><p>${tr(`Lintel will look for actions in this meeting with ${writerLine()}.`, `Lintel poszuka akcji w tym spotkaniu: ${writerLine()}.`)}</p><button class="btn pri lg" data-v5="retrydet">${tr('Find Actions', 'Znajdź akcje')}</button></div>`;
    if (S.i8 === 'B') return `<div class="astate left">${LA.ring('open', 48)}<h3>${tr('Lintel hasn’t looked for actions yet', 'Lintel jeszcze nie szukał akcji')}</h3></div>${choice(c, 'inline')}${LA.tag('i8', S.i8)}`;
    if (S.i8 === 'C') return `<div class="astate">${LA.ring('open', 64)}<h3>${tr('Lintel hasn’t looked for actions yet', 'Lintel jeszcze nie szukał akcji')}</h3><p>${tr('Choose how it finds them in Settings → Meetings.', 'Wybierz, jak ma je znajdować, w Ustawieniach → Spotkania.')}</p><button class="btn pri lg" data-go="settings">${tr('Open Settings', 'Otwórz Ustawienia')}</button></div>${LA.tag('i8', S.i8)}`;
    return `<div class="astate">${LA.ring('open', 64)}<h3>${tr('Lintel hasn’t looked for actions yet', 'Lintel jeszcze nie szukał akcji')}</h3><p>${tr('It needs you to choose how first.', 'Najpierw musisz wybrać, jak.')}</p><button class="btn pri lg" data-v5="wopen">${tr('Choose…', 'Wybierz…')}</button></div>${LA.tag('i8', S.i8)}`;
  };
  LA.act.wopen = () => { S.wclosed = false; LA.render(); };

  // ---------- overlay on the note screen ----------
  LA.hooks.overlay = (c) => {
    if (S.sheet === 'crm' && S.manual) return `<div class="scrim" data-v5="csclose"><div class="sheet wide card" data-v5="stop" role="dialog" aria-modal="true"><div class="alist">${LA.actionCard(c, S.manual)}</div><div class="acts">${F.B(tr('Close', 'Zamknij'), 'csclose')}</div></div></div>`;
    if (S.item === 'old' && S.det === 'needsWriter' && S.i8 === 'A' && needsWriter() && !S.wclosed) return `<div class="scrim" data-v5="wclose"><div class="sheet wide" data-v5="stop" role="dialog" aria-modal="true">${choice(c, 'sheet')}${LA.tag('i8', S.i8)}<div class="acts">${S.i7 === 'A' ? F.B(tr('Close', 'Zamknij'), 'wclose') : ''}</div></div></div>`;
    return '';
  };

  // ---------- the page ----------
  const sw = (key, on, label) => `<button class="sw" role="switch" aria-checked="${on}" aria-label="${esc(label)}" data-v5="sw2:${key}"></button>`;
  const DAYS = () => (S.i22 === 'B' ? [['1', tr('1 day', '1 dzień')], ['7', tr('7 days', '7 dni')], ['30', tr('30 days', '30 dni')], ['forever', tr('Forever', 'Zawsze')]] : [['1', tr('1 day', '1 dzień')], ['3', tr('3 days', '3 dni')], ['7', tr('7 days', '7 dni')], ['30', tr('30 days', '30 dni')]]);
  LA.screens.settings = (c) => {
    const s = c.set;
    const PG = [['general', 'sliders'], ['dictation', 'mic'], ['meetings', 'meeting'], ['ai', 'spark'], ['apps', 'plug'], ['privacy', 'shield'], ['addons', 'puzzle'], ['about', 'info']];
    const side = `<aside class="side">${LA.lights()}<label class="field" style="margin:0 0 10px">${ic('search')}<input placeholder="${tr('Search settings', 'Szukaj w ustawieniach')}"></label>${PG.map(([k, i]) => `<button class="si ${k === 'meetings' ? 'on' : ''}" ${k === 'apps' ? 'data-go="apps"' : ''}>${ic(i)}<span>${s.side[k]}</span></button>`).join('')}</aside>`;
    const row = (name, help, right) => `<div class="row"><div class="lbl">${name}<div class="help">${help}</div></div>${right}</div>`;
    const days = DAYS(), curD = days.find((d) => d[0] === S.days) || days[2];
    const dmenu = S.menu === 'days' ? `<div class="menu" role="menu">${days.map((d) => `<button role="menuitem" class="mi2 ${d[0] === S.days ? 'on' : ''}" data-v5="dmenu:${d[0]}">${d[0] === S.days ? ic('check') : '<span class="ck"></span>'}<span>${d[1]}</span></button>`).join('')}</div>` : '';
    const banner = S.find && needsWriter() ? (S.notnow ? `<div class="status warnst quiet">${ic('warn')}<div style="flex:1"><div class="t">${tr('Actions are paused', 'Akcje są wstrzymane')}</div>${tr('Choose how Lintel finds them.', 'Wybierz, jak Lintel ma je znajdować.')}</div><button class="btn" data-v5="unnow">${tr('Choose…', 'Wybierz…')}</button></div>${LA.tag('i7', S.i7)}` : choice(c, 'settings')) : '';
    const body = `<h2 class="ph2">${ic('meeting')}${s.side.meetings}</h2>${banner}
      <div class="gh">${tr('Notes', 'Notatki')}</div><div class="group">${row(tr('Write notes after each meeting', 'Pisz notatki po każdym spotkaniu'), tr('On this Mac, or with the assistant you chose in AI assistant.', 'Na tym Macu albo asystentem wybranym w Asystencie AI.'), sw('notes', true, 'notes').replace('sw2:notes', 'noop'))}</div>
      <div class="gh">${tr('Actions', 'Akcje')}</div><div class="group">
        ${row(tr('Find actions after each meeting', 'Znajduj akcje po każdym spotkaniu'), tr('Lintel prepares emails, invites and tickets from what was agreed. Nothing is sent until you approve it. Needs notes.', 'Lintel przygotowuje maile, zaproszenia i tickety z tego, co ustalono. Nic nie zostanie wysłane, dopóki tego nie zatwierdzisz. Wymaga notatek.'), sw('find', S.find, 'find'))}
        ${row(tr('Actions are found by', 'Akcje znajduje'), writerLine(), `<span class="okdot ${needsWriter() ? 'warn' : ''}">${needsWriter() ? tr('Choose', 'Wybierz') : tr('Ready', 'Gotowe')}</span><button class="btn" data-v5="wsub:${S.mac === 'weak' ? 'claude' : ''}">${tr('Change…', 'Zmień…')}</button>`)}
        ${row(tr('Keep done actions in the inbox for', 'Trzymaj zrobione akcje w skrzynce przez'), tr('They stay in the meeting’s Actions tab. Waiting actions never leave the inbox.', 'W zakładce Akcje spotkania zostają zawsze. Czekające akcje nie znikają ze skrzynki.'), `<span class="mwrap"><button class="pop" data-v5="menu:days" aria-haspopup="menu">${curD[1]}${ic('chevd')}</button>${dmenu}</span>${LA.tag('i22', S.i22)}`)}
        ${row(tr('Use my calendar for meetings', 'Używaj mojego kalendarza dla spotkań'), tr('Lintel reads the guests of the invite for this meeting to fill addresses on cards and to name speakers. It never reads your other events. macOS asks for calendar access when you turn this on.', 'Lintel czyta gości zaproszenia do tego spotkania, żeby wypełniać adresy na kartach i nazywać mówców. Nigdy nie czyta innych wydarzeń. macOS poprosi o dostęp do kalendarza po włączeniu.'), sw('cal', S.cal === 'on', 'calendar'))}
      </div>
      <div class="foot">${LA.ring('mark', 13)}${tr('Off by default: “Use my calendar for meetings”. Without it, addresses are typed on the card.', 'Domyślnie wyłączone: „Używaj mojego kalendarza dla spotkań”. Bez tego adresy wpisuje się na karcie.')}</div>`;
    return `<div class="win setw wide">${side}<div class="spage">${body}</div></div>`;
  };
  LA.act.unnow = () => { S.notnow = false; S.wclosed = false; LA.render(); };
})();
