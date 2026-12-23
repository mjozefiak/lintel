# Actions detection holdout 3

Frozen: nothing here is tuned on; edit only by adding a new directory. One exception, made before any model had
answered the set: `h3pl13` and `h3en13` were added and the hash was taken again (see the README of the parent
folder). The files of the first 24 meetings are byte for byte those of the first freeze.

Fictional meetings for the quality check of LIN-54. Written before the date rules of the same ticket were changed, and
never answered by a model. `test_holdout3.py` and `ActionsHoldoutFreezeTests` (Swift) keep the content hash.

Gold types are those of the earlier sets; the app proposes `mail` (`email`), `event` (`calendar`), `task` (`jira`,
`task`) and `message` (`slack`). A `crm` record is never proposed, so `crm` golds are left out of the app's recall and
precision. `needs_file` says whether the promise of a mail or message needs a file, `file_name` is the words that name
it.

Actions: 65 (calendar 10, crm 6, email 26, jira 6, slack 9, task 8). Traps: 59 (condition_failed 6, hedge 6, other_speaker 12, rejected 6, vague 7, withdrawn 22).

| ID | Lang | Industry | Actions | Traps by kind |
| --- | --- | --- | ---: | --- |
| h3en01-pipe-organs | en | Pipe organ building | 4 | other_speaker (1), withdrawn (2) |
| h3en02-laundry | en | Commercial linen laundering | 4 | condition_failed (1), withdrawn (2) |
| h3en03-sail-loft | en | Sailmaking | 4 | rejected (1), vague (1), withdrawn (1) |
| h3en04-bicycle-frames | en | Bicycle frame manufacturing | 4 | condition_failed (1), hedge (1), withdrawn (1) |
| h3en05-pencil-mill | en | Pencil manufacturing | 0 | hedge (1) |
| h3en06-shoe-repair | en | Shoe repair | 0 | — |
| h3en07-paint-counter | en | Custom paint tinting | 0 | hedge (1), other_speaker (1) |
| h3en08-coach-dispatch | en | Intercity coach dispatch | 0 | rejected (1) |
| h3en09-climbing-wall | en | Climbing wall | 5 | other_speaker (1), withdrawn (2) |
| h3en10-solar-installer | en | Solar installation | 5 | other_speaker (1), withdrawn (2) |
| h3en11-removals | en | Household removals | 4 | other_speaker (1), withdrawn (2) |
| h3en12-community-choir | en | Community choir | 0 | condition_failed (1), hedge (1), other_speaker (2), rejected (1), vague (1) |
| h3en13-food-bank | en | Food bank | 2 | vague (1) |
| h3pl01-kolej-linowa | pl | Aerial ropeway operations | 4 | withdrawn (2) |
| h3pl02-introligatornia | pl | Bookbinding | 4 | withdrawn (2) |
| h3pl03-stluczka | pl | Glass cullet recycling | 4 | condition_failed (1), other_speaker (1), withdrawn (1) |
| h3pl04-sprzet-pasieczny | pl | Beekeeping equipment manufacturing | 4 | hedge (1), rejected (1), withdrawn (1) |
| h3pl05-zegarki | pl | Mechanical watch repair | 0 | — |
| h3pl06-tlocznia-plyt | pl | Vinyl record pressing | 0 | rejected (1), vague (1) |
| h3pl07-uprawa-boczniaka | pl | Edible mushroom growing | 0 | condition_failed (1), vague (1) |
| h3pl08-szlif-soczewek | pl | Ophthalmic lens edging | 0 | — |
| h3pl09-szkola-jazdy | pl | Driving school | 5 | withdrawn (1) |
| h3pl10-biuro-tlumaczen | pl | Translation agency | 4 | other_speaker (1), withdrawn (2) |
| h3pl11-hurtownia-kwiatow | pl | Flower wholesale | 6 | other_speaker (1), withdrawn (1) |
| h3pl12-klub-wioslarski | pl | Rowing club | 0 | condition_failed (1), hedge (1), other_speaker (2), rejected (1), vague (1) |
| h3pl13-pracownia-ceramiki | pl | Pottery studio | 2 | vague (1) |
