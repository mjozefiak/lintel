/* Lintel actions prototype, iteration 6 (LIN-49 / #425): data the iteration-5 core reads for the new meeting "Hiring check-in" and its two
   Apple Reminders cards. Loaded after v5-copy.js and before actions-v5.js, so it changes window.LA5COPY before the core merges it.
   Everything is fictional (*.example). Strings for the new screens (AI assistant, sheets, warnings) are inline in v6-*.js, like iteration 5. */
(function () {
  'use strict';
  const C = window.LA5COPY;
  const put = (l, o) => {
    const x = C[l];
    x.items.splice(2, 0, o.item); // after the two meetings that exist since iteration 4
    x.rem = o.rem;
    x.A.a2full = o.a2full; // the iteration-5 card (a 60-minute event) stays reachable with h30=off
    x.A.a2 = { time: '10:00 – 10:30', suggested: true }; // merged over the core's a2. PROPOSAL: nobody said how long, so Lintel suggests 30 minutes
    Object.assign(x.A, o.A);
    Object.assign(x.a.doneSt, { reminder: o.done });
    Object.assign(x.a.popVia, { reminder: o.via });
    Object.assign(x.v5.toast, { reminder: o.toast });
    // The calendar consent sentence (DECISIONS round 4) goes in front of the line under every event form. The rest is the iteration-5 text, unchanged.
    for (const k of Object.keys(CAL[l].rest)) x.a[k] = `${CAL[l].consent} ${CAL[l].rest[k]}`;
    // 12 January 2027 is a Tuesday (1 January 2027 is a Friday). The iteration-5 data says Monday; iterations 4 and 5 stay as they were, iteration 6 shows the right day.
    x.A.a2.when = DAY[l].fixed;
    x.A.a2full.when = DAY[l].fixed;
    (function walk(o) { for (const k of Object.keys(o)) { if (typeof o[k] === 'string') o[k] = o[k].split(DAY[l].wrong).join(DAY[l].fixed); else if (o[k] && typeof o[k] === 'object') walk(o[k]); } })(x);
    const sub = (k, parent) => (parent[k] = parent[k] || {});
    Object.assign(x, NUM[l].top);
    Object.assign(sub('note', x), NUM[l].note);
    Object.assign(x.a, NUM[l].a);
    Object.assign(sub('approve', x.a), NUM[l].approve);
    Object.assign(sub('after', x), NUM[l].after);
    Object.assign(sub('hold', x.v5), NUM[l].hold);
  };
  // Counts. Polish nouns follow the real rule: 1 = one form, 2-4 = few (but not 12-14), everything else = many (0, 5-21, 25-31 ...). 22, 23, 24 are "few" again.
  // A status counter next to a verb ("2 need you") is written as "label: number" in Polish ("Czeka na Ciebie: 2"), so no verb has to agree with a number.
  const plr = (n, one, few, many) => (n === 1 ? one : n % 10 >= 2 && n % 10 <= 4 && !(n % 100 >= 12 && n % 100 <= 14) ? few : many);
  const DAY = {
    en: { wrong: 'Mon 12 Jan 2027', fixed: 'Tue 12 Jan 2027' },
    pl: { wrong: 'pon. 12 sty 2027', fixed: 'wt. 12 sty 2027' }
  };
  const enActs = (n) => (n === 1 ? '1 action' : `${n} actions`);
  const plActs = (n) => `${n} ${plr(n, 'akcja', 'akcje', 'akcji')}`;
  const NUM = {
    en: {
      top: { acts: enActs },
      note: { toActions: (n) => `Lintel prepared ${enActs(n)} from this meeting.` },
      a: { hdr: (n, w) => (w ? `${enActs(n)} · ${w} ${w === 1 ? 'needs' : 'need'} you` : enActs(n)) },
      approve: { eventGuests: (n) => `Add and Invite ${n} ${n === 1 ? 'Person' : 'People'}` },
      after: { ready: (n) => (n ? `Ready · ${enActs(n)}` : 'Ready') },
      hold: { event: (s, g) => (g ? `Adding and inviting ${g} ${g === 1 ? 'person' : 'people'} in ${s} s` : `Adding to Calendar in ${s} s`) }
    },
    pl: {
      top: { acts: plActs },
      note: { toActions: (n) => `Lintel przygotował z tego spotkania: ${n === 1 ? '1 akcję' : `${n} ${plr(n, 'akcję', 'akcje', 'akcji')}`}.` },
      a: { hdr: (n, w) => (w ? `Akcje: ${n} · Czeka na Ciebie: ${w}` : `Akcje: ${n}`) },
      approve: { eventGuests: (n) => `Dodaj i zaproś ${n} ${plr(n, 'osobę', 'osoby', 'osób')}` },
      after: { ready: (n) => (n ? `Gotowe · ${plActs(n)}` : 'Gotowe') },
      hold: { event: (s, g) => (g ? `Dodanie i zaproszenie ${g} ${g === 1 ? 'osoby' : 'osób'} za ${s} s` : `Dodanie do kalendarza za ${s} s`) }
    }
  };
  window.LA6NUM = { plr, NUM }; // for the number check (see README)
  const CAL = {
    en: { consent: 'Lintel adds an event to your calendar only when you approve it.', rest: { calAs: 'Google sends the invitations from your account.', calMcp: 'Through your calendar connector. Invitations come from your account.', calIcs: 'No Google or Microsoft account: the event goes to Calendar on this Mac and the invitation opens as an email draft with an .ics file. Replies won’t update the event.', calMine: 'Goes to Calendar on this Mac. No one else is invited.' } },
    pl: { consent: 'Lintel dodaje wydarzenie do Twojego kalendarza dopiero wtedy, gdy je zatwierdzisz.', rest: { calAs: 'Zaproszenia wyśle Google z Twojego konta.', calMcp: 'Przez Twój łącznik kalendarza. Zaproszenia przyjdą z Twojego konta.', calIcs: 'Bez konta Google ani Microsoft: wydarzenie trafi do Kalendarza na tym Macu, a zaproszenie otworzy się jako szkic maila z plikiem .ics. Odpowiedzi gości nie zaktualizują wydarzenia.', calMine: 'Trafi do Kalendarza na tym Macu. Nikt inny nie jest zapraszany.' } }
  };
  put('en', {
    a2full: { type: 'event', by: 'You', t: 'Set up the kick-off on 12 January', q: 'January works. Let’s put the kick-off on the 12th at ten, with Marek.',
      title: 'Kick-off: Nordlys Energy', when: 'Mon 12 Jan 2027', time: '10:00 – 11:00', guests: [['Ingrid Halvorsen', 'ingrid.halvorsen@nordlys.example'], ['Marek Lis', 'marek.lis@brightline.example']], where: 'Google Meet', cal: 'Work',
      desc: 'Start of the Nordlys Energy project: plan, service levels, who does what in January.' },
    item: { id: 'rem', k: 'meeting', t: 'Hiring check-in: design team', m: 'Meeting · 24 min', w: '15:30', g: 0 },
    rem: {
      meta: 'Today, 15:30 · 24 min · You, Marek Lis, Ola Berg',
      sum: 'The design team hires one designer. The job post goes live on Monday and interviews start the week after.',
      dec: ['The job post goes live on Monday.', 'Interviews start on 7 December.'],
      tasks: [['You', 'Call the recruiter about the interview slots', 'tomorrow', 'r1'], ['You', 'Send Marek the job post', 'next Friday', 'r2'], ['Ola Berg', 'Book the interview room', ''], ['Marek Lis', 'Review the salary range', 'by Wednesday']],
      tr: [['You', 'Let’s start with the job post. Does it go live on Monday?'], ['Marek Lis', 'Yes, Monday morning.'], ['You', 'I’ll call the recruiter tomorrow morning about the interview slots.', 'r1'], ['Ola Berg', 'I’ll book the interview room.'], ['You', 'And I’ll send Marek the job post by next Friday.', 'r2'], ['Marek Lis', 'I’ll review the salary range by Wednesday.']],
      mine: ['Ask the recruiter about a second round']
    },
    A: {
      a4: { body: 'Hello,\n\nIngrid Halvorsen asked me to send you the contract draft for the work starting on 12 January. I will send it as soon as it is ready.\n\nBest regards,\nAnna Nowak' }, // no "I’ll attach it": Lintel attaches nothing and this text is what gets sent
      r1: { type: 'reminder', by: 'You', t: 'Reminder: call the recruiter', q: 'I’ll call the recruiter tomorrow morning about the interview slots.', rtitle: 'Call the recruiter about the interview slots', due: 'Fri 27 Nov', list: 'Work' },
      r2: { type: 'reminder', by: 'You', needsDay: true, t: 'Reminder: send Marek the job post', q: 'And I’ll send Marek the job post by next Friday.', rtitle: 'Send Marek the job post', due: '', list: 'Work', days: ['Fri 27 Nov', 'Fri 4 Dec'] }
    },
    done: 'Added', via: 'Apple Reminders', toast: 'Added to Reminders'
  });
  put('pl', {
    a2full: { type: 'event', by: 'Ty', t: 'Spotkanie startowe 12 stycznia', q: 'Styczeń pasuje. Umówmy start na dwunastego o dziesiątej, z Markiem.',
      title: 'Start projektu: Nordlys Energy', when: 'pon. 12 sty 2027', time: '10:00 – 11:00', guests: [['Ingrid Halvorsen', 'ingrid.halvorsen@nordlys.example'], ['Marek Lis', 'marek.lis@brightline.example']], where: 'Google Meet', cal: 'Praca',
      desc: 'Start projektu Nordlys Energy: plan, poziomy usług, kto co robi w styczniu.' },
    item: { id: 'rem', k: 'meeting', t: 'Rekrutacja: zespół projektowy', m: 'Spotkanie · 24 min', w: '15:30', g: 0 },
    rem: {
      meta: 'Dzisiaj, 15:30 · 24 min · Ty, Marek Lis, Ola Berg',
      sum: 'Zespół projektowy zatrudnia jedną osobę. Ogłoszenie ruszy w poniedziałek, a rozmowy zaczną się tydzień później.',
      dec: ['Ogłoszenie ruszy w poniedziałek.', 'Rozmowy zaczynają się 7 grudnia.'],
      tasks: [['Ty', 'Zadzwonić do rekrutera w sprawie terminów rozmów', 'jutro', 'r1'], ['Ty', 'Wysłać Markowi treść ogłoszenia', 'w przyszły piątek', 'r2'], ['Ola Berg', 'Zarezerwować salę na rozmowy', ''], ['Marek Lis', 'Sprawdzić widełki płacowe', 'do środy']],
      tr: [['Ty', 'Zacznijmy od ogłoszenia. Rusza w poniedziałek?'], ['Marek Lis', 'Tak, w poniedziałek rano.'], ['Ty', 'Zadzwonię do rekrutera jutro rano w sprawie terminów rozmów.', 'r1'], ['Ola Berg', 'Zarezerwuję salę na rozmowy.'], ['Ty', 'A Markowi wyślę treść ogłoszenia w przyszły piątek.', 'r2'], ['Marek Lis', 'Sprawdzę widełki płacowe do środy.']],
      mine: ['Zapytać rekrutera o drugi etap']
    },
    A: {
      a4: { body: 'Dzień dobry,\n\nIngrid Halvorsen poprosiła mnie o przesłanie projektu umowy na prace startujące 12 stycznia. Prześlę go, gdy tylko będzie gotowy.\n\nZ pozdrowieniami\nAnna Nowak' }, // bez „Dołączę go”: Lintel niczego nie dołącza, a ten tekst zostanie wysłany
      r1: { type: 'reminder', by: 'Ty', t: 'Przypomnienie: zadzwonić do rekrutera', q: 'Zadzwonię do rekrutera jutro rano w sprawie terminów rozmów.', rtitle: 'Zadzwonić do rekrutera w sprawie terminów rozmów', due: 'pt. 27 lis', list: 'Praca' },
      r2: { type: 'reminder', by: 'Ty', needsDay: true, t: 'Przypomnienie: wysłać Markowi ogłoszenie', q: 'A Markowi wyślę treść ogłoszenia w przyszły piątek.', rtitle: 'Wysłać Markowi treść ogłoszenia', due: '', list: 'Praca', days: ['pt. 27 lis', 'pt. 4 gru'] }
    },
    done: 'Dodane', via: 'Przypomnienia Apple', toast: 'Dodano do Przypomnień'
  });
})();
