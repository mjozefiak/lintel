/* Lintel actions prototype, iteration 6: data for the "promise needs a file" proposal. A meeting with four cards whose promise needs a file
   (a mail with the file name from the model, a mail without a name, a mail whose own text says "attached", and a Slack message with no draft).
   PROPOSAL for the owner. Loaded before the core (the core merges window.LA5COPY when it loads). Everything is fictional (*.example). */
(function () {
  'use strict';
  const C = window.LA5COPY;
  const ask = new URLSearchParams(location.search).get('item') === 'fp';
  const F = (id, k, type, v, o) => Object.assign({ id, k, type, v }, o || {});
  if (ask) {
    C.en.items.splice(3, 0, { id: 'fp', k: 'meeting', t: 'Follow-up call: Fjord Logistics', m: 'Meeting · 19 min', w: '14:30', g: 0 });
    C.pl.items.splice(3, 0, { id: 'fp', k: 'meeting', t: 'Rozmowa uzupełniająca: Fjord Logistics', m: 'Spotkanie · 19 min', w: '14:30', g: 0 });
  }
  C.en.fp = {
    meta: 'Today, 14:30 · 19 min · You, Marek Lis, Sigrid Dahl',
    sum: 'Fjord Logistics waits for a price list, a delivery plan and a signed order form. Four follow-ups are for you.',
    dec: ['Documents go out this week.'],
    tasks: [['You', 'Email Sigrid the price list', 'today', 'f1'], ['You', 'Email Marek the delivery plan', '', 'f2'], ['You', 'Email Sigrid the order form', '', 'f3'], ['You', 'Tell #sales the price list is ready', '', 'f4']],
    tr: [['You', 'Thanks for joining. Let’s go through what each of you needs.'], ['Sigrid Dahl', 'We need the price list and the order form.'], ['You', 'I’ll email Sigrid the price list today.', 'f1'], ['You', 'I’ll send Marek the delivery plan.', 'f2'], ['You', 'And I’ll email Sigrid the order form.', 'f3'], ['You', 'I’ll tell the sales channel the price list is ready.', 'f4']],
    mine: ['Ask Sigrid about the next order']
  };
  C.pl.fp = {
    meta: 'Dzisiaj, 14:30 · 19 min · Ty, Marek Lis, Sigrid Dahl',
    sum: 'Fjord Logistics czeka na cennik, plan dostaw i podpisany formularz zamówienia. Cztery kolejne kroki są po Twojej stronie.',
    dec: ['Dokumenty wychodzą w tym tygodniu.'],
    tasks: [['Ty', 'Wysłać Sigrid cennik', 'dziś', 'f1'], ['Ty', 'Wysłać Markowi plan dostaw', '', 'f2'], ['Ty', 'Wysłać Sigrid formularz zamówienia', '', 'f3'], ['Ty', 'Dać znać na #sales, że cennik jest gotowy', '', 'f4']],
    tr: [['Ty', 'Dzięki, że jesteście. Przejdźmy przez to, czego każde z Was potrzebuje.'], ['Sigrid Dahl', 'Potrzebujemy cennika i formularza zamówienia.'], ['Ty', 'Wyślę Sigrid cennik dzisiaj.', 'f1'], ['Ty', 'Markowi wyślę plan dostaw.', 'f2'], ['Ty', 'A Sigrid wyślę formularz zamówienia.', 'f3'], ['Ty', 'Dam znać na kanale sprzedaży, że cennik jest gotowy.', 'f4']],
    mine: ['Zapytać Sigrid o kolejne zamówienie']
  };
  Object.assign(C.en.A, {
    f1: { type: 'mail', by: 'You', file: 'new price list', t: 'Email Sigrid the price list', q: 'I’ll email Sigrid the price list today.',
      to: [['Sigrid Dahl', 'sigrid.dahl@fjord.example']], subject: 'New price list', body: 'Hi Sigrid,\n\nFollowing up on the new price list we discussed.\n\nBest,\nAnna' },
    f2: { type: 'mail', by: 'You', file: '', t: 'Email Marek the delivery plan', q: 'I’ll send Marek the delivery plan.',
      to: [['Marek Lis', 'marek.lis@brightline.example']], subject: 'Delivery plan', body: 'Hi Marek,\n\nFollowing up on the delivery plan.\n\nBest,\nAnna' },
    f3: { type: 'mail', by: 'You', file: 'order form', t: 'Email Sigrid the order form', q: 'And I’ll email Sigrid the order form.',
      to: [['Sigrid Dahl', 'sigrid.dahl@fjord.example']], subject: 'Order form', body: 'Hi Sigrid,\n\nThe order form is attached.\n\nBest,\nAnna' },
    f4: { type: 'slack', by: 'You', file: 'new price list', t: 'Slack: the price list is ready', q: 'I’ll tell the sales channel the price list is ready.',
      fields: [F('to', 'To', 'people', [['#sales', 'channel · 14 people']], { req: true, ph: 'Add a channel or a person' }),
        F('msg', 'Message', 'long', 'The new price list is ready. Sigrid gets it today.', { req: true, max: 600 })] }
  });
  Object.assign(C.pl.A, {
    f1: { type: 'mail', by: 'Ty', file: 'nowy cennik', t: 'Mail do Sigrid z cennikiem', q: 'Wyślę Sigrid cennik dzisiaj.',
      to: [['Sigrid Dahl', 'sigrid.dahl@fjord.example']], subject: 'Nowy cennik', body: 'Cześć Sigrid,\n\nzgodnie z ustaleniami wracam z nowym cennikiem.\n\nPozdrawiam,\nAnna' },
    f2: { type: 'mail', by: 'Ty', file: '', t: 'Mail do Marka z planem dostaw', q: 'Markowi wyślę plan dostaw.',
      to: [['Marek Lis', 'marek.lis@brightline.example']], subject: 'Plan dostaw', body: 'Cześć Marku,\n\nwracam z planem dostaw.\n\nPozdrawiam,\nAnna' },
    f3: { type: 'mail', by: 'Ty', file: 'formularz zamówienia', t: 'Mail do Sigrid z formularzem', q: 'A Sigrid wyślę formularz zamówienia.',
      to: [['Sigrid Dahl', 'sigrid.dahl@fjord.example']], subject: 'Formularz zamówienia', body: 'Cześć Sigrid,\n\nformularz zamówienia jest w załączniku.\n\nPozdrawiam,\nAnna' },
    f4: { type: 'slack', by: 'Ty', file: 'nowy cennik', t: 'Slack: cennik jest gotowy', q: 'Dam znać na kanale sprzedaży, że cennik jest gotowy.',
      fields: [F('to', 'Do', 'people', [['#sales', 'kanał · 14 osób']], { req: true, ph: 'Dodaj kanał albo osobę' }),
        F('msg', 'Wiadomość', 'long', 'Nowy cennik jest gotowy. Sigrid dostaje go dzisiaj.', { req: true, max: 600 })] }
  });
})();
