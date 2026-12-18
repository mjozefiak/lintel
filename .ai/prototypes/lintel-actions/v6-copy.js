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
  };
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
      r1: { type: 'reminder', by: 'Ty', t: 'Przypomnienie: zadzwonić do rekrutera', q: 'Zadzwonię do rekrutera jutro rano w sprawie terminów rozmów.', rtitle: 'Zadzwonić do rekrutera w sprawie terminów rozmów', due: 'pt. 27 lis', list: 'Praca' },
      r2: { type: 'reminder', by: 'Ty', needsDay: true, t: 'Przypomnienie: wysłać Markowi ogłoszenie', q: 'A Markowi wyślę treść ogłoszenia w przyszły piątek.', rtitle: 'Wysłać Markowi treść ogłoszenia', due: '', list: 'Praca', days: ['pt. 27 lis', 'pt. 4 gru'] }
    },
    done: 'Dodane', via: 'Przypomnienia Apple', toast: 'Dodano do Przypomnień'
  });
})();
