/* Lintel actions prototype, iteration 6 (LIN-49 / #425): Settings → AI assistant. Who writes the notes and finds the actions:
   the built-in model, Ollama and LM Studio on this Mac (running / not running / no model), Claude through the user's own `claude` program or with an API key
   (the key sheet), and the user's own server over HTTPS (the consent sheet that names the host). Everything is fictional (*.example).
   PLACEMENT is a proposal: the pane is drawn as "AI assistant" because the iteration-5 footers already say “Change it in AI assistant”. */
(function () {
  'use strict';
  const LA = window.LA, S = LA.S, esc = LA.esc, ic = LA.ic, tr = LA.tr, F = LA.sheet;

  LA.param('chosen', ['mac', 'ollama', 'lms', 'cli', 'key', 'server'], 'mac');
  LA.param('ollama', ['running', 'down', 'nomodel', 'checking'], 'running');
  LA.param('lms', ['running', 'down', 'nomodel', 'checking'], 'running');
  LA.param('key', ['none', 'saved'], 'none');
  LA.param('srv', ['none', 'saved'], 'none');
  LA.param('sh', ['', 'claudekey', 'server'], '');
  LA.param('sp', ['start', 'filled', 'testing', 'ok', 'invalid', 'noaccess', 'limit', 'offline', 'http', 'redirect', 'unreachable', 'badkey'], 'start');
  LA.param('narrow', ['', '1'], '');
  LA.param('long', ['', '1'], '');
  Object.assign(LA.P, { eye: '<path d="M1.8 8S4 3.8 8 3.8 14.2 8 14.2 8 12 12.2 8 12.2 1.8 8 1.8 8Z"/><circle cx="8" cy="8" r="1.8"/>' });

  let typedAddr = ''; // what the visitor typed in the address field (kept only in this page, never in the URL)
  const typedHost = () => { try { const u = new URL(/^[a-z]+:\/\//i.test(typedAddr) ? typedAddr : `https://${typedAddr}`); return u.hostname.slice(0, 120); } catch (e) { return ''; } };
  const HOST = () => (typedAddr && typedHost()) || (S.long === '1' ? 'llm-gateway.platform.internal.brightline-energy-group.example' : 'ai.brightline.example');
  const wbr = (h) => esc(h).replace(/\./g, '.<wbr>'); // lets a long host break after a dot instead of in the middle of a word
  const mid = (h, n) => (h.length <= n ? h : `${h.slice(0, Math.ceil(n * 0.55))}…${h.slice(h.length - Math.floor(n * 0.4))}`);
  const MODELS = { ollama: 'qwen3:30b', lms: 'qwen3-30b-a3b' };

  // ---------- the pane ----------
  const radio = (v, label) => `<button class="radbtn" role="radio" aria-checked="${S.chosen === v}" aria-label="${esc(label)}" data-v5="choose:${v}"><span class="rad"></span></button>`;
  const prow = (v, cls, ab, name, help, right, extra) => `<div class="row prow ${S.chosen === v ? 'hl' : ''}">${radio(v, name)}<span class="appi ${cls}">${ab}</span><div class="lbl">${name}<div class="help">${help}</div>${extra || ''}</div><div class="rt">${right}</div></div>`;
  const dot = (kind, txt) => `<span class="okdot ${kind}">${txt}</span>`;
  const spinner = () => F.spin().replace('width="40" height="40"', 'width="18" height="18"');

  function localRow(k) {
    const name = k === 'ollama' ? 'Ollama' : 'LM Studio', port = k === 'ollama' ? '127.0.0.1:11434' : '127.0.0.1:1234', st = S[k];
    const cls = k === 'ollama' ? 'c' : 'c', ab = k === 'ollama' ? 'O' : 'L';
    const re = `<button class="btn" data-v5="recheck:${k}">${ic('refresh')}${tr('Check Again', 'Sprawdź ponownie')}</button>`;
    const open = `<button class="btn" data-v5="noop">${tr(`Open ${name}`, k === 'ollama' ? 'Otwórz Ollamę' : 'Otwórz LM Studio')}</button>`;
    if (st === 'checking') return prow(k, cls, ab, name, tr(`Asking ${name} at ${port}…`, `Pytam ${name} pod ${port}…`), `<span class="okdot off">${spinner()}${tr('Checking…', 'Sprawdzam…')}</span>`);
    if (st === 'down') {
      const h = k === 'ollama' ? tr(`Lintel can’t reach it at ${port}. Open Ollama, then check again.`, `Lintel nie łączy się z nią pod ${port}. Otwórz Ollamę i sprawdź ponownie.`)
        : tr(`Lintel can’t reach it at ${port}. Open LM Studio and start its local server.`, `Lintel nie łączy się z nim pod ${port}. Otwórz LM Studio i uruchom jego serwer lokalny.`);
      return prow(k, cls, ab, name, h, `${dot('warn', tr('Not running', 'Nie działa'))}${open}${re}`);
    }
    if (st === 'nomodel') {
      if (k === 'ollama') {
        const cmd = 'ollama pull qwen3:30b';
        return prow(k, cls, ab, name, tr('It runs, but no model is downloaded. Ollama loads a model when Lintel asks, so download one first.', 'Działa, ale nie pobrano żadnego modelu. Ollama ładuje model, gdy Lintel o to poprosi, więc najpierw pobierz jakiś.'), `${dot('warn', tr('No model', 'Brak modelu'))}${re}`,
          `<div class="cmd"><code>${cmd}</code><button class="btn" data-v5="noop">${ic('copy')}${tr('Copy Command', 'Kopiuj polecenie')}</button></div><div class="help">${tr('Run it in Terminal. Then check again.', 'Uruchom je w Terminalu. Potem sprawdź ponownie.')}</div>`);
      }
      return prow(k, cls, ab, name, tr('The server answers, but no model is loaded. Load one in LM Studio, or turn on just-in-time loading.', 'Serwer odpowiada, ale żaden model nie jest załadowany. Załaduj model w LM Studio albo włącz ładowanie na żądanie.'), `${dot('warn', tr('No model loaded', 'Brak załadowanego modelu'))}${open}${re}`);
    }
    return prow(k, cls, ab, name, `${port} · ${tr('model', 'model')}: ${MODELS[k]}`, `${dot('', tr('Running', 'Działa'))}<button class="pop" data-v5="noop" aria-label="${tr('Model', 'Model')}">${MODELS[k]}${ic('chevd')}</button>`);
  }

  function banner() {
    const k = S.chosen;
    if (k === 'ollama' || k === 'lms') {
      const name = k === 'ollama' ? 'Ollama' : 'LM Studio', st = S[k];
      const noFall = tr('Nothing switches to another recipient by itself.', 'Nic nie przełącza się samo na innego odbiorcę.');
      if (st === 'checking') return `<div class="status quiet" role="status">${spinner()}<div style="flex:1"><div class="t">${tr(`Checking ${name}…`, `Sprawdzam ${name}…`)}</div></div></div>`;
      if (st === 'down') return `<div class="status warnst quiet" role="status">${ic('warn')}<div style="flex:1"><div class="t">${tr(`${name} isn’t running`, k === 'ollama' ? 'Ollama nie działa' : 'LM Studio nie działa')}</div>${tr('Lintel can’t write notes or find actions until it is.', 'Lintel nie napisze notatek ani nie znajdzie akcji, dopóki nie zacznie działać.')} ${noFall}</div><button class="btn" data-v5="recheck:${k}">${tr('Check Again', 'Sprawdź ponownie')}</button></div>`;
      if (st === 'nomodel') return `<div class="status warnst quiet" role="status">${ic('warn')}<div style="flex:1"><div class="t">${k === 'ollama' ? tr('Ollama has no model', 'Ollama nie ma modelu') : tr('LM Studio has no model loaded', 'LM Studio nie ma załadowanego modelu')}</div>${tr('Lintel can’t write notes or find actions without one.', 'Bez modelu Lintel nie napisze notatek ani nie znajdzie akcji.')} ${noFall}</div><button class="btn" data-v5="recheck:${k}">${tr('Check Again', 'Sprawdź ponownie')}</button></div>`;
    }
    const who = { mac: tr('the built-in model on this Mac', 'modelu wbudowanego na tym Macu'), ollama: 'Ollama', lms: 'LM Studio', cli: tr('Claude through your claude program', 'Claude przez Twój program claude'), key: tr('Claude with your API key', 'Claude z Twoim kluczem API'), server: HOST() }[k];
    return `<div class="status quiet" role="status">${ic('check')}<div style="flex:1"><div class="t">${tr('Notes and actions are ready', 'Notatki i akcje są gotowe')}</div>${tr(`They are written with ${who}.`, `Powstają z użyciem: ${who}.`)}</div></div>`;
  }

  function leaves() {
    const k = S.chosen, host = HOST();
    const sent = tr('The transcript with speaker names and times. For actions also the Tasks lines, the meeting date and the names of your connected apps.', 'Transkrypt z imionami mówców i czasami. Dla akcji także linie zadań, data spotkania i nazwy połączonych aplikacji.');
    const never = (terms) => tr(`Never audio${terms ? '' : ' or dictionary terms'}.`, `Nigdy audio${terms ? '' : ' ani terminów ze słownika'}.`);
    let t1, body;
    if (k === 'cli') { t1 = tr('Your transcripts go to Anthropic', 'Twoje transkrypty trafiają do Anthropic'); body = `${tr('Through your claude program.', 'Przez Twój program claude.')} ${sent} ${tr('For notes, your approved dictionary terms go too.', 'Do notatek dołączają też zatwierdzone terminy ze słownika.')} ${never(true)}`; }
    else if (k === 'key') { t1 = tr('Your transcripts go to Anthropic', 'Twoje transkrypty trafiają do Anthropic'); body = `${tr('With your API key.', 'Z Twoim kluczem API.')} ${sent} ${never(false)} ${tr('You pay per use, also for the runs after each meeting.', 'Płacisz za użycie, także za przebiegi po każdym spotkaniu.')}`; }
    else if (k === 'server') { t1 = tr(`Your transcripts go to ${host}`, `Twoje transkrypty trafiają do ${host}`); body = `${sent} ${never(false)} ${tr('Lintel sees the address, not who runs the server, what it keeps or where it processes data.', 'Lintel widzi adres, ale nie wie, kto prowadzi serwer, co zachowuje ani gdzie przetwarza dane.')}`; }
    else { t1 = tr('Nothing leaves this Mac', 'Nic nie opuszcza tego Maca'); body = k === 'mac' ? tr('Notes and actions are written on this Mac by the built-in model.', 'Notatki i akcje pisze na tym Macu model wbudowany.') : tr('Notes and actions are written on this Mac. This server runs here too.', 'Notatki i akcje powstają na tym Macu. Ten serwer też działa tutaj.'); }
    return `<div class="status leaves" role="note">${ic(k === 'mac' || k === 'ollama' || k === 'lms' ? 'shield' : 'lock')}<div style="flex:1"><div class="t">${t1}</div>${body}</div></div>`;
  }

  LA.screens.ai = (c) => {
    const s = c.set;
    const PG = [['general', 'sliders'], ['dictation', 'mic'], ['meetings', 'meeting'], ['ai', 'spark'], ['apps', 'plug'], ['privacy', 'shield'], ['addons', 'puzzle'], ['about', 'info']];
    const side = `<aside class="side">${LA.lights()}<label class="field" style="margin:0 0 10px">${ic('search')}<input placeholder="${tr('Search settings', 'Szukaj w ustawieniach')}"></label>${PG.map(([k, i]) => `<button class="si ${k === 'ai' ? 'on' : ''}" ${k === 'apps' ? 'data-go="apps"' : k === 'meetings' ? 'data-go="settings"' : ''}>${ic(i)}<span>${s.side[k]}</span></button>`).join('')}</aside>`;
    const keyRow = prow('key', 'k', 'C', tr('Claude with your API key', 'Claude z Twoim kluczem API'),
      S.key === 'saved' ? tr('Key saved in your keychain. You pay Anthropic per use.', 'Klucz zapisany w Twoim pęku kluczy. Płacisz Anthropic za użycie.') : tr('Your key stays in your keychain. You pay Anthropic per use.', 'Klucz zostaje w Twoim pęku kluczy. Płacisz Anthropic za użycie.'),
      S.key === 'saved' ? `${dot('', tr('Key saved', 'Klucz zapisany'))}<button class="btn" data-v5="sheet:claudekey">${tr('Change Key…', 'Zmień klucz…')}</button><button class="btn" data-v5="rmkey">${tr('Remove', 'Usuń')}</button>` : `<button class="btn" data-v5="sheet:claudekey">${tr('Add Key…', 'Dodaj klucz…')}</button>`);
    const host = HOST();
    const srvRow = prow('server', 'w', '↗', tr('Your own server', 'Własny serwer'),
      S.srv === 'saved' ? `<span class="hostwrap">${wbr(host)}</span> · ${tr('key in your keychain', 'klucz w Twoim pęku kluczy')}` : tr('Any OpenAI-compatible address over https, for example your company’s.', 'Dowolny adres zgodny z OpenAI przez https, na przykład firmowy.'),
      S.srv === 'saved' ? `${dot('', tr('Chosen host', 'Wybrany host'))}<button class="btn" data-v5="sheet:server">${tr('Change…', 'Zmień…')}</button><button class="btn" data-v5="rmsrv">${tr('Remove', 'Usuń')}</button>` : `<button class="btn" data-v5="sheet:server">${tr('Set Up…', 'Skonfiguruj…')}</button>`);
    const body = `<h2 class="ph2">${ic('spark')}${s.side.ai}</h2>${banner()}
      <p class="lead">${tr('Choose who writes your notes and finds actions. Your audio never leaves this Mac.', 'Wybierz, kto pisze notatki i znajduje akcje. Twoje audio nigdy nie opuszcza tego Maca.')}</p>
      <div class="gh">${tr('On this Mac', 'Na tym Macu')}</div><div class="group" role="radiogroup" aria-label="${tr('On this Mac', 'Na tym Macu')}">
        ${prow('mac', 'c', ic('meeting'), tr('Built-in model', 'Model wbudowany'), tr('Runs on this Mac. Works without internet.', 'Działa na tym Macu. Nie wymaga internetu.'), dot('', tr('Ready', 'Gotowy')))}${localRow('ollama')}${localRow('lms')}
      </div>
      <div class="gh">${tr('Claude (Anthropic)', 'Claude (Anthropic)')}</div><div class="group" role="radiogroup" aria-label="Claude">
        ${prow('cli', 'k', 'C', tr('Claude through your claude program', 'Claude przez Twój program claude'), tr('Uses the claude program you signed in to. Your transcripts go to Anthropic through it.', 'Używa programu claude, w którym jesteś zalogowany. Transkrypty trafiają przez niego do Anthropic.'), dot('', tr('Found, signed in', 'Znaleziony, zalogowany')))}${keyRow}
      </div>
      <div class="gh">${tr('Another server', 'Inny serwer')}</div><div class="group" role="radiogroup" aria-label="${tr('Another server', 'Inny serwer')}">${srvRow}</div>
      <div class="gh">${tr('What leaves this Mac', 'Co opuszcza tego Maca')}</div>${leaves()}
      <div class="foot">${LA.ring('mark', 13)}${tr('Choosing a recipient is your consent. Lintel sends nothing to one you haven’t chosen, and after an error it doesn’t switch to another by itself.', 'Wybór odbiorcy jest Twoją zgodą. Lintel nie wysyła nic do odbiorcy, którego nie wybrano, a po błędzie sam nie przełącza się na innego.')}</div>`;
    return `<div class="win setw ai ${S.narrow ? 'narrow' : ''} ${S.sh ? 'sheeted' : ''}">${side}<div class="spage">${body}</div>${sheet(c)}</div>`;
  };

  // ---------- sheets ----------
  const sc = (h) => h.replace('data-v5="scrim"', 'data-v5="sscrim"');
  const err = (a, b) => F.err(a, b);
  const waitbox = (t, sub) => `<div class="waitbox">${F.spin()}<div><b>${t}</b><div class="help">${sub}</div></div></div>`;
  const keyDots = '••••••••••••••••••••';
  let typedKey = ''; // typed in this page only; never stored, never in the URL
  function keySheet() {
    const p = S.sp, empty = p === 'start', bad = ['invalid', 'noaccess', 'limit', 'offline'].includes(p), busy = p === 'testing', ok = p === 'ok';
    const E = {
      invalid: [tr('Anthropic didn’t accept this key', 'Anthropic nie przyjął tego klucza'), tr('Check that you copied the whole key. Nothing was saved.', 'Sprawdź, czy skopiowano cały klucz. Nic nie zostało zapisane.')],
      noaccess: [tr('This key can’t use Claude models', 'Ten klucz nie ma dostępu do modeli Claude'), tr('Its workspace may not allow them. Check it in the Anthropic Console. Nothing was saved.', 'Jego obszar roboczy może ich nie dopuszczać. Sprawdź to w konsoli Anthropic. Nic nie zostało zapisane.')],
      limit: [tr('This key is out of credit or asked too often', 'Temu kluczowi skończyły się środki albo pytań jest za dużo'), tr('Add credit in the Anthropic Console, or try again in a minute.', 'Dodaj środki w konsoli Anthropic albo spróbuj za minutę.')],
      offline: [tr('Lintel couldn’t reach Anthropic', 'Lintel nie połączył się z Anthropic'), tr('Check your internet connection and try again. Nothing was saved.', 'Sprawdź połączenie z internetem i spróbuj ponownie. Nic nie zostało zapisane.')]
    };
    const res = busy ? waitbox(tr('Checking with Anthropic…', 'Sprawdzam w Anthropic…'), tr('Sends the key only, no meeting content.', 'Wysyła tylko klucz, bez treści spotkań.')) : ok ? `<div class="okline">${ic('check')}${tr('Anthropic accepted this key.', 'Anthropic przyjął ten klucz.')}</div>` : bad ? err(...E[p]) : '';
    const body = `<div class="fg2"><span class="k">${tr('Provider', 'Dostawca')}</span><span class="mwrap"><button class="pop" aria-haspopup="menu" data-v5="noop">Claude (Anthropic)${ic('chevd')}</button></span></div>
      <div class="fg2"><span class="k">${tr('API key', 'Klucz API')}</span><input class="in2 ${p === 'invalid' ? 'req' : ''}" type="password" data-v6key="1" value="${esc(typedKey) || (empty ? '' : keyDots)}" placeholder="sk-ant-…" aria-label="${tr('API key', 'Klucz API')}" autocomplete="off"></div>
      <div class="note-ln">${ic('lock')}<span>${tr('Lintel keeps the key in your keychain. It never appears in settings, logs or messages, and Lintel doesn’t show it again.', 'Lintel trzyma klucz w Twoim pęku kluczy. Nigdy nie trafia do ustawień, logów ani komunikatów, a Lintel nie pokaże go ponownie.')}</span></div>
      <div class="status sendsbox">${ic('shield')}<div style="flex:1"><div class="t">${tr('What Lintel sends to Anthropic', 'Co Lintel wysyła do Anthropic')}</div>${tr('The transcript with speaker names and times, to write notes and find actions. For actions also the Tasks lines, the meeting date and the names of your connected apps.', 'Transkrypt z imionami mówców i czasami, żeby pisać notatki i szukać akcji. Dla akcji także linie zadań, datę spotkania i nazwy połączonych aplikacji.')} <b>${tr('Never audio or dictionary terms.', 'Nigdy audio ani terminów ze słownika.')}</b> ${tr('You pay Anthropic per use, also for the runs after each meeting.', 'Płacisz Anthropic za użycie, także za przebiegi po każdym spotkaniu.')}</div></div>
      ${res}`;
    const acts = `${F.closeB()}<button class="btn" data-v5="stest" ${empty || busy ? 'disabled aria-disabled="true"' : ''}>${tr('Test Connection', 'Sprawdź połączenie')}</button><button class="btn pri" data-v5="ssave" ${empty || busy || bad ? 'disabled aria-disabled="true"' : ''}>${tr('Save Key', 'Zapisz klucz')}</button>`;
    return sc(F.frame(tr('Add a Claude API Key', 'Dodaj klucz API Claude'), tr('Test Connection sends the key only, never meeting content.', 'Sprawdzenie połączenia wysyła tylko klucz, nigdy treść spotkań.'), body, acts, 'wide')).replace('data-v5="close"', 'data-v5="sclose"');
  }
  function serverSheet() {
    const p = S.sp, host = HOST(), empty = p === 'start', http = p === 'http', busy = p === 'testing', ok = p === 'ok';
    const bad = ['http', 'redirect', 'unreachable', 'badkey'].includes(p);
    const addr = typedAddr || (empty ? '' : http ? `http://${host}/v1` : `https://${host}/v1`);
    const E = {
      http: [tr('This address isn’t secure', 'Ten adres nie jest bezpieczny'), tr('Lintel talks to a remote server only over https. Nothing was sent.', 'Lintel łączy się ze zdalnym serwerem tylko przez https. Nic nie zostało wysłane.')],
      redirect: [tr('The server sent Lintel to another address', 'Serwer odesłał Lintela pod inny adres'), tr(`${host} redirected to llm.partner.example. Lintel doesn’t follow redirects. Enter the final address.`, `${host} przekierował pod llm.partner.example. Lintel nie idzie za przekierowaniami. Wpisz adres docelowy.`)],
      unreachable: [tr(`${host} didn’t answer`, `${host} nie odpowiada`), tr('Check the address and your internet connection. Nothing was saved.', 'Sprawdź adres i połączenie z internetem. Nic nie zostało zapisane.')],
      badkey: [tr('The server didn’t accept this key', 'Serwer nie przyjął tego klucza'), tr('Check the key. Nothing was saved.', 'Sprawdź klucz. Nic nie zostało zapisane.')]
    };
    const named = !empty && !http;
    const hostbox = named ? `<div class="hostbox"><span class="k2">${tr('Lintel will send to', 'Lintel będzie wysyłać do')}</span><b class="hostname">${wbr(host)}</b></div>` : '';
    const consent = named
      ? `<div class="status sendsbox" role="note">${ic('shield')}<div style="flex:1"><div class="t">${tr('Choosing this server is your consent', 'Wybór tego serwera jest Twoją zgodą')}</div><ul class="cons"><li>${tr(`To ${wbr(host)}: the transcript with speaker names and times. For actions also the Tasks lines, the meeting date and the names of your connected apps.`, `Do ${wbr(host)}: transkrypt z imionami mówców i czasami. Dla akcji także linie zadań, data spotkania i nazwy połączonych aplikacji.`)}</li><li><b>${tr('Never audio or dictionary terms.', 'Nigdy audio ani terminów ze słownika.')}</b></li><li>${tr('Lintel sees the address, not who runs the server, what it keeps or where it processes data. It may pass requests on to another company.', 'Lintel widzi adres, ale nie wie, kto prowadzi serwer, co zachowuje ani gdzie przetwarza dane. Serwer może przekazać zapytania innej firmie.')}</li><li>${tr('If the server charges, you pay per use.', 'Jeśli serwer jest płatny, płacisz za użycie.')}</li></ul></div></div>`
      : `<div class="note-ln">${ic('shield')}<span>${tr('Only https addresses. Lintel refuses redirects and sends nothing until you choose the server.', 'Tylko adresy https. Lintel odrzuca przekierowania i nic nie wysyła, dopóki nie wybierzesz serwera.')}</span></div>`;
    const res = busy ? waitbox(tr('Asking the server for its models…', 'Pytam serwer o listę modeli…'), tr('Sends the key only, no meeting content.', 'Wysyła tylko klucz, bez treści spotkań.')) : ok ? `<div class="okline">${ic('check')}${tr('The server answered. 3 models found.', 'Serwer odpowiedział. Znaleziono 3 modele.')}</div>` : bad ? err(...E[p]) : '';
    const model = ok ? `<div class="fg2"><span class="k">${tr('Model', 'Model')}</span><span class="mwrap"><button class="pop" data-v5="noop" aria-haspopup="menu">brightline-llm-70b${ic('chevd')}</button></span></div>` : '';
    const body = `<div class="fg2"><span class="k">${tr('Address', 'Adres')}</span><input class="in2 ${http || p === 'redirect' ? 'req' : ''}" value="${esc(addr)}" placeholder="https://…" aria-label="${tr('Address', 'Adres')}" data-v6addr="1"></div>
      <div class="fg2"><span class="k">${tr('API key', 'Klucz API')}</span><input class="in2 ${p === 'badkey' ? 'req' : ''}" type="password" value="${empty ? '' : keyDots}" placeholder="${tr('Kept in your keychain', 'Zostaje w Twoim pęku kluczy')}" aria-label="${tr('API key', 'Klucz API')}" autocomplete="off"></div>
      ${hostbox}${consent}${res}${model}`;
    const useLabel = tr(`Use ${mid(host, 26)}`, `Użyj ${mid(host, 26)}`);
    const acts = `${F.closeB()}<button class="btn" data-v5="stest" ${empty || busy ? 'disabled aria-disabled="true"' : ''}>${tr('Test Connection', 'Sprawdź połączenie')}</button><button class="btn pri usebtn" data-v5="ssave" ${ok ? '' : 'disabled aria-disabled="true"'} title="${esc(tr(`Use ${host}`, `Użyj ${host}`))}">${esc(useLabel)}</button>`;
    return sc(F.frame(tr('Use Your Own Server', 'Użyj własnego serwera'), tr('Any OpenAI-compatible server over https, for example your company’s.', 'Dowolny serwer zgodny z OpenAI przez https, na przykład firmowy.'), body, acts, 'wide')).replace('data-v5="close"', 'data-v5="sclose"');
  }
  function sheet() { return S.sh === 'claudekey' ? keySheet() : S.sh === 'server' ? serverSheet() : ''; }

  // ---------- interactions ----------
  const go = () => { LA.syncURL(); LA.render(); };
  LA.act.noop = () => {};
  LA.act.choose = (v) => {
    if (v === 'key' && S.key === 'none') { S.sh = 'claudekey'; S.sp = 'start'; return go(); }
    if (v === 'server' && S.srv === 'none') { S.sh = 'server'; S.sp = 'start'; return go(); }
    S.chosen = v; go();
  };
  LA.act.sheet = (v) => { S.sh = v; S.sp = 'start'; typedAddr = ''; typedKey = ''; go(); };
  LA.act.sclose = () => { S.sh = ''; S.sp = 'start'; typedAddr = ''; typedKey = ''; go(); };
  LA.act.sscrim = (a, el, e) => { if (e.target === el) LA.act.sclose(); };
  LA.act.stest = () => { if (S.sh === 'server' && /^http:\/\//i.test(typedAddr)) { S.sp = 'http'; go(); return; } S.sp = 'testing'; go(); setTimeout(() => { if (S.sp === 'testing') { S.sp = 'ok'; go(); } }, 1600); };
  LA.act.ssave = () => { if (S.sh === 'claudekey') { S.key = 'saved'; S.chosen = 'key'; } else { S.srv = 'saved'; S.chosen = 'server'; } S.sh = ''; S.sp = 'start'; typedAddr = ''; typedKey = ''; go(); };
  LA.act.rmkey = () => { S.key = 'none'; if (S.chosen === 'key') S.chosen = 'mac'; go(); };
  LA.act.rmsrv = () => { S.srv = 'none'; if (S.chosen === 'server') S.chosen = 'mac'; go(); };
  LA.act.recheck = (k) => { const was = S[k]; S[k] = 'checking'; go(); setTimeout(() => { if (S[k] === 'checking') { S[k] = was === 'checking' ? 'running' : was; go(); } }, 1400); };
  document.addEventListener('input', (e) => {
    const el = e.target;
    if (!el.dataset || !(el.dataset.v6key || el.dataset.v6addr)) return;
    const which = el.dataset.v6addr ? 'data-v6addr' : 'data-v6key', pos = el.selectionStart;
    if (el.dataset.v6addr) typedAddr = el.value; else typedKey = el.value;
    const wasStart = S.sp === 'start', hostWas = S.sh === 'server' ? HOST() : '';
    if (S.sp === 'start' || S.sp === 'ok' || ['http', 'redirect', 'unreachable', 'badkey', 'invalid', 'noaccess', 'limit', 'offline'].includes(S.sp)) S.sp = 'filled'; // editing a field clears the old result: it must be tested again
    if (wasStart || S.sp === 'filled') {
      go();
      const n = document.querySelector(`[${which}]`);
      if (n) { n.focus(); try { n.setSelectionRange(pos, pos); } catch (x) {} }
    }
    LA.syncURL();
  });

  // toolbar rows (not part of the design)
  LA.barRows.push((c, seg) => {
    if (S.screen !== 'ai') return '';
    const L = (en, pl) => `<label>${tr(en, pl)}</label>`;
    const st = [['running', tr('Running', 'Działa')], ['down', tr('Not running', 'Nie działa')], ['nomodel', tr('No model', 'Brak modelu')], ['checking', tr('Checking', 'Sprawdza')]];
    return `${L('Chosen', 'Wybrane')}${seg('chosen', [['mac', tr('Built-in', 'Wbudowany')], ['ollama', 'Ollama'], ['lms', 'LM Studio'], ['cli', 'claude'], ['key', tr('API key', 'Klucz')], ['server', tr('Own server', 'Własny serwer')]])}
      ${L('Ollama', 'Ollama')}${seg('ollama', st)}${L('LM Studio', 'LM Studio')}${seg('lms', st)}${L('Key', 'Klucz')}${seg('key', [['none', tr('None', 'Brak')], ['saved', tr('Saved', 'Zapisany')]])}${L('Server', 'Serwer')}${seg('srv', [['none', tr('None', 'Brak')], ['saved', tr('Saved', 'Zapisany')]])}
      <span class="sk-br"></span>${L('Sheet', 'Arkusz')}${seg('sh', [['', '–'], ['claudekey', tr('Claude key', 'Klucz Claude')], ['server', tr('Own server', 'Własny serwer')]])}
      ${S.sh === 'claudekey' ? seg('sp', ['start', 'filled', 'testing', 'ok', 'invalid', 'noaccess', 'limit', 'offline'].map((k) => [k, k])) : ''}${S.sh === 'server' ? seg('sp', ['start', 'filled', 'testing', 'ok', 'http', 'redirect', 'unreachable', 'badkey'].map((k) => [k, k])) : ''}
      ${L('Window', 'Okno')}${seg('narrow', [['', tr('Normal', 'Zwykłe')], ['1', tr('Narrow', 'Wąskie')]])}${L('Host', 'Host')}${seg('long', [['', tr('Short', 'Krótki')], ['1', tr('Long', 'Długi')]])}`;
  });
  LA.onSet.sh = (v) => { S.sh = v; S.sp = 'start'; };
  const prevApply = LA.hooks.applyState;
  LA.hooks.applyState = () => { if (prevApply) prevApply(); };
})();
