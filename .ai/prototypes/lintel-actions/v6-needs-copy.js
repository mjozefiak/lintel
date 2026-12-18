/* Lintel actions prototype, iteration 6: data for the "Needs you" proposal: one meeting with three cards, one for each reason a card waits for you.
   PROPOSAL for the owner. Loaded after v6-copy.js and before the core (the core merges window.LA5COPY when it loads). Everything is fictional (*.example). */
(function () {
  'use strict';
  const C = window.LA5COPY;
  // The meeting is in the list only when it is asked for (item=ny), so the other states look as before.
  if (new URLSearchParams(location.search).get('item') === 'ny') C.en.items.splice(3, 0, { id: 'ny', k: 'meeting', t: 'Planning call: Fjord Logistics', m: 'Meeting · 31 min', w: '14:30', g: 0 });
  if (new URLSearchParams(location.search).get('item') === 'ny') C.pl.items.splice(3, 0, { id: 'ny', k: 'meeting', t: 'Rozmowa planistyczna: Fjord Logistics', m: 'Spotkanie · 31 min', w: '14:30', g: 0 });
  C.en.ny = {
    meta: 'Today, 14:30 · 31 min · You, Marek Lis, Sigrid Dahl',
    sum: 'Fjord Logistics wants a new price list and a faster delivery schedule. Three follow-ups are for you.',
    dec: ['The new price list goes out this week.', 'Deliveries move to a weekly schedule.'],
    tasks: [['You', 'Email Sigrid the price list', 'today', 'n1'], ['?', 'Update the delivery schedule', '', 'n2'], ['You', 'Send Marek the delivery plan', '', 'n3']],
    tr: [['You', 'Thanks for joining, everyone. Let’s start with the price list.'], ['Sigrid Dahl', 'We need the new schedule before the next order.'], ['You', 'I’ll email Sigrid the price list today.', 'n1'], ['?', 'I’ll update the delivery schedule.', 'n2'], ['You', 'And I’ll send Marek the delivery plan.', 'n3']],
    mine: ['Ask Sigrid about the next order']
  };
  C.pl.ny = {
    meta: 'Dzisiaj, 14:30 · 31 min · Ty, Marek Lis, Sigrid Dahl',
    sum: 'Fjord Logistics chce nowego cennika i szybszego harmonogramu dostaw. Trzy kolejne kroki są po Twojej stronie.',
    dec: ['Nowy cennik wychodzi w tym tygodniu.', 'Dostawy przechodzą na harmonogram tygodniowy.'],
    tasks: [['Ty', 'Wysłać Sigrid cennik', 'dziś', 'n1'], ['?', 'Zaktualizować harmonogram dostaw', '', 'n2'], ['Ty', 'Wysłać Markowi plan dostaw', '', 'n3']],
    tr: [['Ty', 'Dzięki, że jesteście. Zacznijmy od cennika.'], ['Sigrid Dahl', 'Potrzebujemy nowego harmonogramu przed kolejnym zamówieniem.'], ['Ty', 'Wyślę Sigrid cennik dzisiaj.', 'n1'], ['?', 'Zaktualizuję harmonogram dostaw.', 'n2'], ['Ty', 'A Markowi wyślę plan dostaw.', 'n3']],
    mine: ['Zapytać Sigrid o kolejne zamówienie']
  };
  Object.assign(C.en.A, {
    n1: { type: 'mail', by: 'You', why: 'person', t: 'Email Sigrid the price list', q: 'I’ll email Sigrid the price list today.',
      to: [['Sigrid Dahl', 'sigrid.dahl@fjord.example']], subject: 'New price list', body: 'Hi Sigrid,\n\nFollowing up on the new price list we discussed.\n\nBest,\nAnna' },
    n2: { type: 'jira', by: '', why: 'speaker', t: 'Ticket: update the delivery schedule', q: 'I’ll update the delivery schedule.',
      project: 'OPS · Operations', itype: 'Task', summary: 'Update the delivery schedule for Fjord Logistics', assignee: 'Anna Nowak', due: '',
      desc: 'Fjord Logistics needs the new schedule before their next order.' },
    n3: { type: 'reminder', by: 'You', why: 'words', t: 'Reminder: send Marek the delivery plan', q: 'And I’ll send Marek the delivery plan.', rtitle: 'Send Marek the delivery plan', due: '', list: 'Work' }
  });
  Object.assign(C.pl.A, {
    n1: { type: 'mail', by: 'Ty', why: 'person', t: 'Mail do Sigrid z cennikiem', q: 'Wyślę Sigrid cennik dzisiaj.',
      to: [['Sigrid Dahl', 'sigrid.dahl@fjord.example']], subject: 'Nowy cennik', body: 'Cześć Sigrid,\n\nzgodnie z ustaleniami wracam z nowym cennikiem.\n\nPozdrawiam,\nAnna' },
    n2: { type: 'jira', by: '', why: 'speaker', t: 'Ticket: zaktualizować harmonogram dostaw', q: 'Zaktualizuję harmonogram dostaw.',
      project: 'OPS · Operacje', itype: 'Zadanie', summary: 'Zaktualizować harmonogram dostaw dla Fjord Logistics', assignee: 'Anna Nowak', due: '',
      desc: 'Fjord Logistics potrzebuje nowego harmonogramu przed kolejnym zamówieniem.' },
    n3: { type: 'reminder', by: 'Ty', why: 'words', t: 'Przypomnienie: wysłać Markowi plan dostaw', q: 'A Markowi wyślę plan dostaw.', rtitle: 'Wysłać Markowi plan dostaw', due: '', list: 'Praca' }
  });
  if (new URLSearchParams(location.search).get('nv') === '2') { C.en.A.n1.to = []; C.pl.A.n1.to = []; } // variant: nothing is chosen from two people
})();
