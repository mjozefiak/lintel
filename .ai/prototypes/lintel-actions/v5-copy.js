/* Lintel actions prototype, iteration 5: data and strings that the iteration-4 core reads (merged into COPY by actions-v5.js).
   Everything is fictional (*.example). Every string is a proposal in EN and PL (Polish stays gender-neutral: "Połączono", not "Połączyłeś"). */
(function () {
  'use strict';
  const F = (id, k, type, v, o) => Object.assign({ id, k, type, v }, o || {});

  const en = {
    items: [
      { id: 'nordlys', k: 'meeting', t: 'Client call: Nordlys Energy', m: 'Meeting · 42 min', w: '11:30', g: 0 },
      { id: 'sync', k: 'meeting', t: 'Weekly sales sync', m: 'Meeting · 28 min', w: '9:00', g: 0 },
      { id: 'pipe', k: 'meeting', t: 'Pipeline review: Q1 deals', m: 'Meeting · 31 min', w: '14:00', g: 0 },
      { id: 'marta', k: 'dictation', t: 'Email to Marta about the Q4 budget', m: 'Dictation · 118 words', w: '16:10', g: 1 },
      { id: 'interview', k: 'meeting', t: 'Interview: product designer', m: 'Meeting · 35 min', w: '13:00', g: 1 },
      { id: 'old', k: 'meeting', t: 'Quarterly check-in with Fjord Logistics', m: 'Meeting · 50 min', w: '15:00', g: 2 },
      { id: 'board', k: 'dictation', t: 'Notes for the board update', m: 'Dictation · 240 words', w: '10:15', g: 2 }
    ],
    pipe: {
      meta: 'Today, 14:00 · 31 min · You, Marek Lis, Ola Berg',
      sum: 'The Q1 pipeline is on track. Nordlys goes into the pipeline sheet today, the pricing page update needs a card, and the Q1 forecast moves to 20 January.',
      dec: ['The Q1 forecast moves to 20 January.', 'Fjord Logistics gets a renewal reminder.'],
      tasks: [['You', 'Add the Nordlys lead to the pipeline sheet', 'today', 'p1'], ['Ola Berg', 'Make a card for the pricing page update', 'by Friday', 'p2'], ['You', 'Follow up with Ingrid next week', '', 'p3'], ['Marek Lis', 'Tell #sales that the forecast moved', '', 'p4'], ['Ola Berg', 'Set up the Fjord Logistics onboarding project', '', 'p5'], ['You', 'Draft a renewal reminder for Fjord Logistics', '', 'p6'], ['Marek Lis', 'Put the meeting notes in Notion', '', 'p7']],
      tr: [['You', 'Let’s go through the pipeline. Nordlys is in, I’ll add them to the pipeline sheet today.', 'p1'], ['Ola Berg', 'The pricing page update needs a card on our board. I’ll do it by Friday.', 'p2'], ['You', 'I’ll follow up with Ingrid next week.', 'p3'], ['Marek Lis', 'I’ll tell the sales channel that the forecast moved to the twentieth.', 'p4'], ['Ola Berg', 'I’ll set up the onboarding project for Fjord Logistics.', 'p5'], ['You', 'And I’ll ask the assistant to draft a renewal reminder for Fjord.', 'p6'], ['Marek Lis', 'Please put the notes from today in our Notion workspace, in the meeting notes database.', 'p7']],
      mine: ['Nordlys: ask about the deal size next time', 'Ola: pricing page copy by Friday']
    },
    old: {
      meta: 'Friday, 15:00 · 50 min · You, Marek Lis, Sigrid Dahl',
      sum: 'Fjord Logistics is happy with the service and wants to renew in March.',
      dec: ['Renewal talks start in February.'],
      tasks: [['You', 'Send Sigrid the renewal terms', ''], ['Marek Lis', 'Check the usage report for February', '']],
      tr: [['You', 'Thanks for coming, Sigrid. Shall we start with the usage?'], ['Sigrid Dahl', 'Yes. We want to renew in March if the terms stay the same.'], ['You', 'I’ll send you the renewal terms.'], ['Marek Lis', 'I’ll check the usage report for February.']],
      mine: []
    },
    a: {
      st: { creating: 'Creating…', needs: 'Needs you', notConfirmed: 'Not confirmed', changed: 'Changed', cant: 'Can’t be approved' },
      doneSt: { tool: 'Done', crmtask: 'Created', slack: 'Sent', asana: 'Created', crmrec: 'Saved' },
      popVia: { tool: 'Zapier or Make action', crmtask: 'CRM task', slack: 'Slack message', asana: 'Asana task', crmrec: 'CRM record' }
    },
    A: {
      p1: { type: 'tool', server: 'Zapier', toolTitle: 'Add lead to Google Sheet', by: 'You', t: 'Add Nordlys to the pipeline sheet', q: 'Nordlys is in, I’ll add them to the pipeline sheet today.',
        fields: [
          F('sheet', 'Spreadsheet', 'choice', 'Pipeline 2027', { req: true, opts: ['Pipeline 2027', 'Pipeline 2026 (archive)'] }),
          F('name', 'Name', 'text', 'Ingrid Halvorsen · Nordlys Energy', { req: true, max: 120 }),
          F('contact', 'Contact', 'people', [['Ingrid Halvorsen', 'ingrid.halvorsen@nordlys.example']], { fromInvite: true }),
          F('notes', 'Notes', 'long', 'Accepts the price if work starts in January. Needs the service levels in writing before signing.', { max: 500 }),
          F('deal', 'Deal size', 'number', '', { req: true, min: 0, max: 10000000, unit: 'EUR', ph: 'Not said in the meeting', miss: true }),
          F('close', 'Expected close', 'date', 'Mon 12 Jan 2027'),
          F('remind', 'Reminder', 'datetime', 'Fri 8 Jan 2027, 9:00'),
          F('hot', 'Hot lead', 'switch', false),
          F('tags', 'Tags', 'list', ['nordlys', 'q1'], { maxItems: 5 }),
          F('source', 'Source', 'fixed', 'Lintel')
        ] },
      p2: { type: 'tool', server: 'Make', toolTitle: 'Create Trello card', by: 'Ola Berg', t: 'Trello card: update the pricing page', q: 'The pricing page update needs a card on our board. I’ll do it by Friday.',
        fields: [
          F('board', 'Board', 'choice', 'Marketing site', { req: true, opts: ['Marketing site', 'Product', 'Support'] }),
          F('list', 'List', 'choice', 'To do', { req: true, opts: ['To do', 'Doing', 'Done'] }),
          F('title', 'Card title', 'text', 'Update the pricing page', { req: true, max: 120 }),
          F('desc', 'Description', 'long', 'New plans and the January discount rule. Copy from the pricing review.', { max: 800 }),
          F('due', 'Due', 'date', 'Fri 4 Dec'),
          F('labels', 'Labels', 'list', ['pricing', 'web'], { maxItems: 8 }),
          F('pos', 'Position', 'choice', 'Top', { opts: ['Top', 'Bottom'] }),
          F('color', 'Cover colour', 'choice', '', { opts: ['None', 'Green', 'Blue', 'Red'] }),
          F('start', 'Start date', 'date', ''),
          F('est', 'Estimate (hours)', 'number', '', { min: 0, max: 200 }),
          F('check', 'Checklist', 'list', [], { maxItems: 20 }),
          F('watch', 'Watch the card', 'switch', true),
          F('urgent', 'Mark as urgent', 'switch', false),
          F('src', 'Source', 'fixed', 'Lintel'),
          F('members', 'Members', 'people', [], { fromInvite: true }),
          F('attach', 'Attachments', 'unsup', '', { kind: 'a list of files' }),
          F('cf', 'Custom fields', 'unsup', '', { kind: 'a group of settings', reqOnErr: true })
        ] },
      p3: { type: 'crmtask', crm: 'HubSpot', by: 'You', t: 'HubSpot task: follow up with Ingrid', q: 'I’ll follow up with Ingrid next week.',
        fields: [
          F('about', 'Contact', 'choice', 'Ingrid Halvorsen · Nordlys Energy', { req: true, opts: ['Ingrid Halvorsen · Nordlys Energy', 'Sigrid Dahl · Fjord Logistics'] }),
          F('title', 'Task', 'text', 'Follow up with Ingrid', { req: true }),
          F('due', 'Due', 'date', 'Mon 14 Dec'),
          F('owner', 'Owner', 'choice', 'Anna Nowak', { opts: ['Anna Nowak', 'Marek Lis'] }),
          F('type', 'Type', 'choice', 'To-do', { opts: ['To-do', 'Call', 'Email'] }),
          F('notes', 'Notes', 'long', 'Check whether the service levels reached her board.', { max: 500 })
        ] },
      p3s: { type: 'crmtask', crm: 'Salesforce', by: 'You', t: 'Salesforce task: follow up with Ingrid', q: 'I’ll follow up with Ingrid next week.',
        fields: [
          F('about', 'Related to', 'choice', 'Nordlys Energy · Renewal 2027 (opportunity)', { req: true, opts: ['Nordlys Energy · Renewal 2027 (opportunity)', 'Ingrid Halvorsen (contact)'] }),
          F('title', 'Subject', 'text', 'Follow up with Ingrid', { req: true }),
          F('due', 'Due date', 'date', 'Mon 14 Dec'),
          F('owner', 'Assigned to', 'choice', 'Anna Nowak', { opts: ['Anna Nowak', 'Marek Lis'] }),
          F('prio', 'Priority', 'choice', 'Normal', { opts: ['High', 'Normal', 'Low'] }),
          F('notes', 'Comments', 'long', 'Check whether the service levels reached her board.', { max: 500 })
        ] },
      p4: { type: 'slack', by: 'Marek Lis', t: 'Slack: the forecast moved', q: 'I’ll tell the sales channel that the forecast moved to the twentieth.',
        fields: [
          F('to', 'To', 'people', [['#sales', 'channel · 14 people']], { req: true, ph: 'Add a channel or a person' }),
          F('msg', 'Message', 'long', 'Heads-up: the Q1 forecast moves to 20 January. Numbers will be in the sheet by then.', { req: true, max: 600 })
        ] },
      p5: { type: 'asana', by: 'Ola Berg', t: 'Asana project: Fjord Logistics onboarding', q: 'I’ll set up the onboarding project for Fjord Logistics.',
        fields: [
          F('proj', 'Project', 'choice', 'Customer onboarding', { req: true, opts: ['Customer onboarding', 'Renewals'] }),
          F('title', 'Task', 'text', 'Set up the Fjord Logistics onboarding project', { req: true }),
          F('who', 'Assignee', 'choice', 'Ola Berg', { opts: ['Ola Berg', 'Anna Nowak', 'Marek Lis'] }),
          F('due', 'Due', 'date', ''),
          F('desc', 'Description', 'long', 'Kick-off checklist and access for the Fjord Logistics team.', { max: 600 })
        ] },
      p6: { type: 'tool', server: 'Zapier', toolTitle: 'Draft message with Zapier AI', ai: true, by: 'You', t: 'Zapier: draft a renewal reminder for Fjord', q: 'And I’ll ask the assistant to draft a renewal reminder for Fjord.',
        fields: [
          F('to', 'Recipient', 'text', 'Sigrid Dahl', { req: true }),
          F('instr', 'Instruction', 'long', 'Write a short, friendly renewal reminder for Fjord Logistics. Renewal is in March.', { req: true, ai: true, max: 500 })
        ] },
      p7: { type: 'zapagent', server: 'Zapier', app: 'Notion', action: 'Create page', fresh: true, by: 'Marek Lis', t: 'Notion: put the meeting notes in the database', q: 'Please put the notes from today in our Notion workspace, in the meeting notes database.',
        fields: [
          F('db', 'Database', 'choice', 'Meeting notes', { req: true, opts: ['Meeting notes', 'Projects', 'Customers'] }),
          F('title', 'Page title', 'text', 'Pipeline review: Q1 deals', { req: true, max: 120 }),
          F('body', 'Content', 'long', 'Nordlys is in. Pricing page update by Friday. Forecast moved to the 20th.', { max: 2000 }),
          F('tags', 'Tags', 'list', ['pipeline', 'Q1'], { maxItems: 10 })
        ] },
      m1: { type: 'crmrec', crm: 'HubSpot', manual: true, t: 'Save this meeting to HubSpot',
        fields: [
          F('rec', 'Log it on', 'choice', 'Ingrid Halvorsen · Nordlys Energy (contact)', { req: true, opts: ['Ingrid Halvorsen · Nordlys Energy (contact)', 'Nordlys Energy (company)', 'Nordlys · Renewal 2027 (deal)'] }),
          F('title', 'Title', 'text', 'Pipeline review: Q1 deals', { req: true }),
          F('when', 'Date', 'date', 'Today, 14:00'),
          F('sum', 'Summary', 'long', 'The Q1 pipeline is on track. Nordlys goes into the pipeline sheet today, the pricing page update needs a card, and the Q1 forecast moves to 20 January.', { req: false, max: 2000, summary: true })
        ] },
      m2: { type: 'crmrec', crm: 'Salesforce', manual: true, t: 'Save this meeting to Salesforce',
        fields: [
          F('rec', 'Log it on', 'choice', 'Nordlys Energy · Renewal 2027 (opportunity)', { req: true, opts: ['Nordlys Energy · Renewal 2027 (opportunity)', 'Ingrid Halvorsen (contact)', 'Nordlys Energy (account)'] }),
          F('title', 'Subject', 'text', 'Pipeline review: Q1 deals', { req: true }),
          F('when', 'Date', 'date', 'Today, 14:00'),
          F('sum', 'Summary', 'long', 'The Q1 pipeline is on track. Nordlys goes into the pipeline sheet today, the pricing page update needs a card, and the Q1 forecast moves to 20 January.', { req: false, max: 2000, summary: true })
        ] }
    },
    v5: {
      bar: { bothAcct: 'Google + Microsoft', calL: 'My calendar (D23)', on: 'On', off: 'Off', settings: 'Settings → Meetings' },
      tagTitle: 'Not decided: an open question for the owner (see DECYZJA-actions-proto.txt). The prototype shows the variant picked in the bar.',
      manualFrom: 'You started this from the Actions tab. It has no sentence from the meeting.',
      emptyTo: ['Lintel doesn’t take addresses from the conversation. Type it, or turn on “Use my calendar for meetings” to take guests from the invite.', 'Add an address, or use your calendar in Settings.'],
      emptyGuests: ['Lintel doesn’t take addresses from the conversation. Type them to invite people.', 'Add addresses to invite people.'],
      toast: { hook: 'Sent', dismissed: 'Action dismissed' },
      hold: {
        mail: (s) => `Sending in ${s} s`,
        event: (s, g) => (g ? `Adding and inviting ${g} people in ${s} s` : `Adding to Calendar in ${s} s`),
        jira: (s) => `Creating in Jira in ${s} s`, linear: (s) => `Creating in Linear in ${s} s`
      },
      sentTo: (n, tm) => `Sent to ${n} at ${tm}`
    }
  };

  const pl = {
    items: [
      { id: 'nordlys', k: 'meeting', t: 'Rozmowa z klientem: Nordlys Energy', m: 'Spotkanie · 42 min', w: '11:30', g: 0 },
      { id: 'sync', k: 'meeting', t: 'Cotygodniowy sync sprzedaży', m: 'Spotkanie · 28 min', w: '9:00', g: 0 },
      { id: 'pipe', k: 'meeting', t: 'Przegląd lejka: oferty na Q1', m: 'Spotkanie · 31 min', w: '14:00', g: 0 },
      { id: 'marta', k: 'dictation', t: 'Mail do Marty o budżecie na Q4', m: 'Dyktowanie · 118 słów', w: '16:10', g: 1 },
      { id: 'interview', k: 'meeting', t: 'Rozmowa rekrutacyjna: projektant produktu', m: 'Spotkanie · 35 min', w: '13:00', g: 1 },
      { id: 'old', k: 'meeting', t: 'Kwartalne podsumowanie z Fjord Logistics', m: 'Spotkanie · 50 min', w: '15:00', g: 2 },
      { id: 'board', k: 'dictation', t: 'Notatki do raportu dla zarządu', m: 'Dyktowanie · 240 słów', w: '10:15', g: 2 }
    ],
    pipe: {
      meta: 'Dzisiaj, 14:00 · 31 min · Ty, Marek Lis, Ola Berg',
      sum: 'Lejek na Q1 idzie zgodnie z planem. Nordlys trafia dziś do arkusza lejka, aktualizacja strony z cennikiem potrzebuje karty, a prognoza na Q1 przesuwa się na 20 stycznia.',
      dec: ['Prognoza na Q1 przesuwa się na 20 stycznia.', 'Fjord Logistics dostaje przypomnienie o odnowieniu.'],
      tasks: [['Ty', 'Dodać lead Nordlys do arkusza lejka', 'dziś', 'p1'], ['Ola Berg', 'Zrobić kartę na aktualizację strony z cennikiem', 'do piątku', 'p2'], ['Ty', 'Odezwać się do Ingrid w przyszłym tygodniu', '', 'p3'], ['Marek Lis', 'Dać znać na #sales, że prognoza się przesunęła', '', 'p4'], ['Ola Berg', 'Założyć projekt wdrożenia Fjord Logistics', '', 'p5'], ['Ty', 'Przygotować przypomnienie o odnowieniu dla Fjord Logistics', '', 'p6'], ['Marek Lis', 'Wrzucić notatki ze spotkania do Notion', '', 'p7']],
      tr: [['Ty', 'Przejdźmy przez lejek. Nordlys jest, dodam ich dziś do arkusza lejka.', 'p1'], ['Ola Berg', 'Aktualizacja cennika potrzebuje karty na naszej tablicy. Zrobię ją do piątku.', 'p2'], ['Ty', 'Odezwę się do Ingrid w przyszłym tygodniu.', 'p3'], ['Marek Lis', 'Dam znać na kanale sprzedaży, że prognoza przesunęła się na dwudziestego.', 'p4'], ['Ola Berg', 'Założę projekt wdrożenia dla Fjord Logistics.', 'p5'], ['Ty', 'A asystenta poproszę o przygotowanie przypomnienia o odnowieniu dla Fjord.', 'p6'], ['Marek Lis', 'Wrzućmy dzisiejsze notatki do naszego Notiona, do bazy notatek ze spotkań.', 'p7']],
      mine: ['Nordlys: następnym razem zapytać o wartość oferty', 'Ola: tekst na stronę z cennikiem do piątku']
    },
    old: {
      meta: 'Piątek, 15:00 · 50 min · Ty, Marek Lis, Sigrid Dahl',
      sum: 'Fjord Logistics jest zadowolony z usługi i chce odnowić umowę w marcu.',
      dec: ['Rozmowy o odnowieniu zaczynają się w lutym.'],
      tasks: [['Ty', 'Wysłać Sigrid warunki odnowienia', ''], ['Marek Lis', 'Sprawdzić raport użycia za luty', '']],
      tr: [['Ty', 'Dzięki, że jesteś, Sigrid. Zaczniemy od wykorzystania?'], ['Sigrid Dahl', 'Tak. Chcemy odnowić w marcu, jeśli warunki zostaną te same.'], ['Ty', 'Wyślę Ci warunki odnowienia.'], ['Marek Lis', 'Sprawdzę raport użycia za luty.']],
      mine: []
    },
    a: {
      st: { creating: 'Zakładam…', needs: 'Czeka na Ciebie', notConfirmed: 'Niepotwierdzone', changed: 'Zmienione', cant: 'Nie da się zatwierdzić' },
      doneSt: { tool: 'Zrobione', crmtask: 'Założone', slack: 'Wysłane', asana: 'Założone', crmrec: 'Zapisane' },
      popVia: { tool: 'Akcja Zapier lub Make', crmtask: 'Zadanie w CRM', slack: 'Wiadomość na Slacku', asana: 'Zadanie w Asanie', crmrec: 'Wpis w CRM' }
    },
    A: {
      p1: { type: 'tool', server: 'Zapier', toolTitle: 'Add lead to Google Sheet', by: 'Ty', t: 'Dodać Nordlys do arkusza lejka', q: 'Nordlys jest, dodam ich dziś do arkusza lejka.',
        fields: [
          F('sheet', 'Arkusz', 'choice', 'Lejek 2027', { req: true, opts: ['Lejek 2027', 'Lejek 2026 (archiwum)'] }),
          F('name', 'Nazwa', 'text', 'Ingrid Halvorsen · Nordlys Energy', { req: true, max: 120 }),
          F('contact', 'Kontakt', 'people', [['Ingrid Halvorsen', 'ingrid.halvorsen@nordlys.example']], { fromInvite: true }),
          F('notes', 'Notatki', 'long', 'Przyjmie cenę, jeśli prace ruszą w styczniu. Przed podpisem potrzebuje poziomów usług na piśmie.', { max: 500 }),
          F('deal', 'Wartość oferty', 'number', '', { req: true, min: 0, max: 10000000, unit: 'EUR', ph: 'Nie padła na spotkaniu', miss: true }),
          F('close', 'Planowane zamknięcie', 'date', 'pon. 12 sty 2027'),
          F('remind', 'Przypomnienie', 'datetime', 'pt. 8 sty 2027, 9:00'),
          F('hot', 'Gorący lead', 'switch', false),
          F('tags', 'Tagi', 'list', ['nordlys', 'q1'], { maxItems: 5 }),
          F('source', 'Źródło', 'fixed', 'Lintel')
        ] },
      p2: { type: 'tool', server: 'Make', toolTitle: 'Create Trello card', by: 'Ola Berg', t: 'Karta Trello: aktualizacja cennika', q: 'Aktualizacja cennika potrzebuje karty na naszej tablicy. Zrobię ją do piątku.',
        fields: [
          F('board', 'Tablica', 'choice', 'Strona marketingowa', { req: true, opts: ['Strona marketingowa', 'Produkt', 'Wsparcie'] }),
          F('list', 'Lista', 'choice', 'Do zrobienia', { req: true, opts: ['Do zrobienia', 'W toku', 'Gotowe'] }),
          F('title', 'Tytuł karty', 'text', 'Zaktualizować stronę z cennikiem', { req: true, max: 120 }),
          F('desc', 'Opis', 'long', 'Nowe plany i zasada rabatu styczniowego. Teksty z przeglądu cennika.', { max: 800 }),
          F('due', 'Termin', 'date', 'pt. 4 gru'),
          F('labels', 'Etykiety', 'list', ['cennik', 'www'], { maxItems: 8 }),
          F('pos', 'Pozycja', 'choice', 'Góra', { opts: ['Góra', 'Dół'] }),
          F('color', 'Kolor okładki', 'choice', '', { opts: ['Brak', 'Zielony', 'Niebieski', 'Czerwony'] }),
          F('start', 'Data rozpoczęcia', 'date', ''),
          F('est', 'Szacunek (godziny)', 'number', '', { min: 0, max: 200 }),
          F('check', 'Lista kontrolna', 'list', [], { maxItems: 20 }),
          F('watch', 'Obserwuj kartę', 'switch', true),
          F('urgent', 'Oznacz jako pilne', 'switch', false),
          F('src', 'Źródło', 'fixed', 'Lintel'),
          F('members', 'Członkowie', 'people', [], { fromInvite: true }),
          F('attach', 'Załączniki', 'unsup', '', { kind: 'lista plików' }),
          F('cf', 'Pola niestandardowe', 'unsup', '', { kind: 'grupa ustawień', reqOnErr: true })
        ] },
      p3: { type: 'crmtask', crm: 'HubSpot', by: 'Ty', t: 'Zadanie w HubSpot: odezwać się do Ingrid', q: 'Odezwę się do Ingrid w przyszłym tygodniu.',
        fields: [
          F('about', 'Kontakt', 'choice', 'Ingrid Halvorsen · Nordlys Energy', { req: true, opts: ['Ingrid Halvorsen · Nordlys Energy', 'Sigrid Dahl · Fjord Logistics'] }),
          F('title', 'Zadanie', 'text', 'Odezwać się do Ingrid', { req: true }),
          F('due', 'Termin', 'date', 'pon. 14 gru'),
          F('owner', 'Właściciel', 'choice', 'Anna Nowak', { opts: ['Anna Nowak', 'Marek Lis'] }),
          F('type', 'Typ', 'choice', 'Do zrobienia', { opts: ['Do zrobienia', 'Telefon', 'E-mail'] }),
          F('notes', 'Notatki', 'long', 'Sprawdzić, czy poziomy usług dotarły do jej zarządu.', { max: 500 })
        ] },
      p3s: { type: 'crmtask', crm: 'Salesforce', by: 'Ty', t: 'Zadanie w Salesforce: odezwać się do Ingrid', q: 'Odezwę się do Ingrid w przyszłym tygodniu.',
        fields: [
          F('about', 'Dotyczy', 'choice', 'Nordlys Energy · Odnowienie 2027 (szansa)', { req: true, opts: ['Nordlys Energy · Odnowienie 2027 (szansa)', 'Ingrid Halvorsen (kontakt)'] }),
          F('title', 'Temat', 'text', 'Odezwać się do Ingrid', { req: true }),
          F('due', 'Termin', 'date', 'pon. 14 gru'),
          F('owner', 'Przypisane do', 'choice', 'Anna Nowak', { opts: ['Anna Nowak', 'Marek Lis'] }),
          F('prio', 'Priorytet', 'choice', 'Normalny', { opts: ['Wysoki', 'Normalny', 'Niski'] }),
          F('notes', 'Komentarze', 'long', 'Sprawdzić, czy poziomy usług dotarły do jej zarządu.', { max: 500 })
        ] },
      p4: { type: 'slack', by: 'Marek Lis', t: 'Slack: prognoza się przesunęła', q: 'Dam znać na kanale sprzedaży, że prognoza przesunęła się na dwudziestego.',
        fields: [
          F('to', 'Do', 'people', [['#sales', 'kanał · 14 osób']], { req: true, ph: 'Dodaj kanał albo osobę' }),
          F('msg', 'Wiadomość', 'long', 'Uwaga: prognoza na Q1 przesuwa się na 20 stycznia. Liczby będą wtedy w arkuszu.', { req: true, max: 600 })
        ] },
      p5: { type: 'asana', by: 'Ola Berg', t: 'Projekt w Asanie: wdrożenie Fjord Logistics', q: 'Założę projekt wdrożenia dla Fjord Logistics.',
        fields: [
          F('proj', 'Projekt', 'choice', 'Wdrożenia klientów', { req: true, opts: ['Wdrożenia klientów', 'Odnowienia'] }),
          F('title', 'Zadanie', 'text', 'Założyć projekt wdrożenia Fjord Logistics', { req: true }),
          F('who', 'Osoba', 'choice', 'Ola Berg', { opts: ['Ola Berg', 'Anna Nowak', 'Marek Lis'] }),
          F('due', 'Termin', 'date', ''),
          F('desc', 'Opis', 'long', 'Lista startowa i dostępy dla zespołu Fjord Logistics.', { max: 600 })
        ] },
      p6: { type: 'tool', server: 'Zapier', toolTitle: 'Draft message with Zapier AI', ai: true, by: 'Ty', t: 'Zapier: przypomnienie o odnowieniu dla Fjord', q: 'A asystenta poproszę o przygotowanie przypomnienia o odnowieniu dla Fjord.',
        fields: [
          F('to', 'Adresat', 'text', 'Sigrid Dahl', { req: true }),
          F('instr', 'Polecenie', 'long', 'Napisz krótkie, życzliwe przypomnienie o odnowieniu umowy z Fjord Logistics. Odnowienie w marcu.', { req: true, ai: true, max: 500 })
        ] },
      p7: { type: 'zapagent', server: 'Zapier', app: 'Notion', action: 'Utwórz stronę', fresh: true, by: 'Marek Lis', t: 'Notion: notatki ze spotkania do bazy', q: 'Wrzućmy dzisiejsze notatki do naszego Notiona, do bazy notatek ze spotkań.',
        fields: [
          F('db', 'Baza', 'choice', 'Notatki ze spotkań', { req: true, opts: ['Notatki ze spotkań', 'Projekty', 'Klienci'] }),
          F('title', 'Tytuł strony', 'text', 'Przegląd lejka: oferty na Q1', { req: true, max: 120 }),
          F('body', 'Treść', 'long', 'Nordlys jest na tak. Aktualizacja strony z cennikiem do piątku. Prognoza przesunięta na 20.', { max: 2000 }),
          F('tags', 'Tagi', 'list', ['lejek', 'Q1'], { maxItems: 10 })
        ] },
      m1: { type: 'crmrec', crm: 'HubSpot', manual: true, t: 'Zapisz to spotkanie w HubSpot',
        fields: [
          F('rec', 'Zapisz przy', 'choice', 'Ingrid Halvorsen · Nordlys Energy (kontakt)', { req: true, opts: ['Ingrid Halvorsen · Nordlys Energy (kontakt)', 'Nordlys Energy (firma)', 'Nordlys · Odnowienie 2027 (szansa)'] }),
          F('title', 'Tytuł', 'text', 'Przegląd lejka: oferty na Q1', { req: true }),
          F('when', 'Data', 'date', 'Dzisiaj, 14:00'),
          F('sum', 'Podsumowanie', 'long', 'Lejek na Q1 idzie zgodnie z planem. Nordlys trafia dziś do arkusza lejka, aktualizacja strony z cennikiem potrzebuje karty, a prognoza na Q1 przesuwa się na 20 stycznia.', { req: false, max: 2000, summary: true })
        ] },
      m2: { type: 'crmrec', crm: 'Salesforce', manual: true, t: 'Zapisz to spotkanie w Salesforce',
        fields: [
          F('rec', 'Zapisz przy', 'choice', 'Nordlys Energy · Odnowienie 2027 (szansa)', { req: true, opts: ['Nordlys Energy · Odnowienie 2027 (szansa)', 'Ingrid Halvorsen (kontakt)', 'Nordlys Energy (konto)'] }),
          F('title', 'Temat', 'text', 'Przegląd lejka: oferty na Q1', { req: true }),
          F('when', 'Data', 'date', 'Dzisiaj, 14:00'),
          F('sum', 'Podsumowanie', 'long', 'Lejek na Q1 idzie zgodnie z planem. Nordlys trafia dziś do arkusza lejka, aktualizacja strony z cennikiem potrzebuje karty, a prognoza na Q1 przesuwa się na 20 stycznia.', { req: false, max: 2000, summary: true })
        ] }
    },
    v5: {
      bar: { bothAcct: 'Google + Microsoft', calL: 'Mój kalendarz (D23)', on: 'Wł.', off: 'Wył.', settings: 'Ustawienia → Spotkania' },
      tagTitle: 'Nie zdecydowane: otwarte pytanie do właściciela (zob. DECYZJA-actions-proto.txt). Prototyp pokazuje wariant wybrany na pasku.',
      manualFrom: 'Zaczęto to z zakładki Akcje. Nie ma zdania ze spotkania.',
      emptyTo: ['Lintel nie bierze adresów z rozmowy. Wpisz go albo włącz „Używaj mojego kalendarza dla spotkań”, żeby wziąć gości z zaproszenia.', 'Dodaj adres albo użyj kalendarza w Ustawieniach.'],
      emptyGuests: ['Lintel nie bierze adresów z rozmowy. Wpisz je, żeby kogoś zaprosić.', 'Dodaj adresy, żeby kogoś zaprosić.'],
      toast: { hook: 'Wysłano', dismissed: 'Akcja odrzucona' },
      hold: {
        mail: (s) => `Wysyłka za ${s} s`,
        event: (s, g) => (g ? `Dodanie i zaproszenie ${g} osób za ${s} s` : `Dodanie do kalendarza za ${s} s`),
        jira: (s) => `Zakładanie w Jirze za ${s} s`, linear: (s) => `Zakładanie w Linear za ${s} s`
      },
      sentTo: (n, tm) => `Wysłano do: ${n} o ${tm}`
    }
  };

  window.LA5COPY = { en, pl };
})();
