"""Unit tests of the actions-detection spike harness: `python3 -I -m unittest discover scripts/actions-eval`."""

import datetime
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import corpus  # noqa: E402
import guard  # noqa: E402
import memory  # noqa: E402
import prompt  # noqa: E402
import run  # noqa: E402
import score  # noqa: E402
from dates import in_context, read, resolve  # noqa: E402
from textnorm import digit_numbers, fold, name_supported, names_match, spoken_numbers, tokens  # noqa: E402

D = datetime.date


class CorpusTests(unittest.TestCase):
    def test_corpus_size_and_languages(self):
        meetings = corpus.load_all()
        langs = [m.lang for m in meetings]
        self.assertTrue(8 <= langs.count("pl") <= 12)
        self.assertEqual(langs.count("en"), 4)

    def test_gold_refers_to_real_utterances_and_types(self):
        for m in corpus.load_all():
            self.assertIn(m.self_label, m.speakers, m.id)
            ids = set()
            for item in m.gold["actions"] + m.gold.get("traps", []):
                self.assertNotIn(item["id"], ids, m.id)
                ids.add(item["id"])
                for e in item["evidence"]:
                    self.assertTrue(1 <= e <= len(m.utterances), "%s %s" % (m.id, item["id"]))
            for a in m.gold["actions"]:
                self.assertTrue(set(a["type"]) <= {"email", "calendar", "jira"}, m.id)
                for name in a["fields"]:
                    self.assertIn(name, score.FIELDS, m.id)
                speakers = {m.utterances[e - 1].speaker for e in a["evidence"]}
                # A colleague's own ticket is their task in a connected tracker (spec, edge cases): one speaker, the assignee.
                own_ticket = a["type"] == ["jira"] and a["fields"].get("assignee") == sorted(speakers)
                self.assertTrue(m.self_label in speakers or own_ticket,
                                "%s %s: the user or the ticket's assignee must speak in the evidence" % (m.id, a["id"]))
            for t in m.gold.get("traps", []):
                self.assertIn(t["kind"], ("other_speaker", "rejected", "condition_failed", "vague", "withdrawn", "hedge"))

    def test_gold_dates_follow_from_the_transcript(self):
        """Every gold date is one the guard's resolver reads from the evidence (the guard keeps right answers)."""
        for m in corpus.load_all():
            for a in m.gold["actions"]:
                for key in ("date", "due"):
                    values = a["fields"].get(key)
                    if not values:
                        continue
                    evidence = " . ".join(m.utterances[e - 1].text for e in a["evidence"])
                    readings = resolve(evidence, m.date)
                    self.assertTrue(set(D.fromisoformat(v) for v in values) & readings,
                                    "%s %s %s %s" % (m.id, a["id"], values, sorted(readings)))

    def test_padding_keeps_the_gold_on_the_same_lines(self):
        m = corpus.load("pl06-recruiting")
        p = corpus.padded(m, 3)
        self.assertEqual(len(p.utterances), 4 * len(m.utterances))
        for a, b in zip(m.gold["actions"] + m.gold["traps"], p.gold["actions"] + p.gold["traps"]):
            self.assertEqual([m.utterances[e - 1].text for e in a["evidence"]],
                             [p.utterances[e - 1].text for e in b["evidence"]])
        self.assertTrue(all(p.utterances[i].speaker != m.self_label for i in range(1, len(p.utterances), 4)))

    def test_prompt_carries_the_header_and_calendar(self):
        m = corpus.load("pl01-sprint")
        system, user = prompt.messages(m)
        self.assertIn('"actions"', system)
        self.assertIn('Meeting date: 2026-11-18 (Wednesday). The user is "Marta". Language: Polish.', user)
        self.assertIn("2026-11-24 Tuesday", user)
        self.assertIn("[00:46] Marta: Jasne, założę ticket", user)


class TextTests(unittest.TestCase):
    def test_fold(self):
        self.assertEqual(fold("Łukasz, PŁATNOŚCI!"), "lukasz platnosci")
        self.assertEqual(fold("o 10:30, wersja 17.4."), "o 10:30 wersja 17.4")

    def test_names_in_other_cases(self):
        heard = tokens("przypiszę Oli i Tomkowi, wyślij Halinie, pana Kowala")
        for name in ("Ola", "Tomek", "Halina", "Adam Kowal" if False else "Kowal"):
            self.assertTrue(name_supported(name, heard), name)
        self.assertFalse(name_supported("Zbigniew", heard))
        self.assertTrue(names_match("Natalii", "Natalia"))
        self.assertFalse(names_match("Robert", "Zosia"))

    def test_spoken_numbers(self):
        self.assertIn(12.0, spoken_numbers("rabat dwanaście procent"))
        self.assertIn(45.0, spoken_numbers("na czterdzieści pięć stanowisk"))
        self.assertIn(18400.0, spoken_numbers("osiemnaście tysięcy czterysta złotych"))
        self.assertIn(7250.0, spoken_numbers("seven thousand two hundred fifty dollars"))
        self.assertIn(0.4, spoken_numbers("zero point four percent"))
        self.assertIn(17.4, spoken_numbers("iOS w wersji 17.4"))
        self.assertIn(88231.0, spoken_numbers("numer 88231"))
        self.assertEqual(digit_numbers("koszt 18 400 zł, iOS 17.4"), [18400.0, 17.4])
        self.assertEqual(digit_numbers("od 9:00 do 10:30"), [9.0, 10.0, 30.0])
        self.assertIn(11.0, spoken_numbers("na piątek o jedenastej"))
        self.assertIn(9.0, spoken_numbers("od dziewiątej do dwunastej"))


class DateTests(unittest.TestCase):
    WED = D(2026, 11, 18)

    def test_relative_words(self):
        self.assertEqual(resolve("do jutra", self.WED), {D(2026, 11, 19)})
        self.assertEqual(resolve("pojutrze", D(2026, 11, 23)), {D(2026, 11, 25)})
        self.assertEqual(resolve("dziś wieczorem", self.WED), {self.WED})
        self.assertEqual(resolve("by end of day", self.WED), {self.WED})

    def test_weekdays(self):
        self.assertEqual(resolve("do piątku", self.WED), {D(2026, 11, 20)})
        self.assertEqual(resolve("w przyszły wtorek", self.WED), {D(2026, 11, 24), D(2026, 12, 1)})
        self.assertEqual(resolve("next Friday", self.WED), {D(2026, 11, 20), D(2026, 11, 27)})
        self.assertEqual(resolve("środowe demo", D(2026, 11, 26)), {D(2026, 12, 2)})
        self.assertEqual(resolve("środowisko testowe", self.WED), set())

    def test_explicit_days(self):
        self.assertEqual(resolve("na trzeciego grudnia", D(2026, 11, 23)), {D(2026, 12, 3)})
        self.assertEqual(resolve("termin trzydziesty listopada", D(2026, 11, 25)), {D(2026, 11, 30)})
        self.assertEqual(resolve("for December first at ten", D(2026, 11, 23)), {D(2026, 12, 1)})
        self.assertEqual(resolve("do 1.12", D(2026, 11, 23)), {D(2026, 12, 1)})

    # The phrases of `ActionDayOfMonthTests.swift`: the app's resolver reads them the same way.
    def test_a_day_of_the_month_without_the_month(self):
        wed = D(2027, 1, 20)
        for phrase in (
                "the 28th", "the twenty-eighth", "twenty eighth", "on the 28th at six", "Thursday the twenty-eighth",
                "Thursday, 28", "on Thursday the 28th", "next Thursday the twenty-eighth", "the 28th of the month",
                "the 28th of this month", "by the 28th", "dwudziestego ósmego", "do dwudziestego ósmego", "28-go",
                "do 28-ego", "do 28", "w czwartek dwudziestego ósmego", "w czwartek 28", "w czwartek, dwudziesty ósmy",
                "dwudziestego ósmego tego miesiąca", "w czwartek dwudziestego ósmego o szóstej",
                "do dwudziestego ósmego włącznie", "the 28th at the latest"):
            self.assertEqual(read(phrase, wed), ({D(2027, 1, 28)}, False), phrase)
        self.assertEqual(resolve("the twentieth", wed), {wed})
        self.assertEqual(resolve("do piętnastego", wed), {D(2027, 2, 15)})
        self.assertEqual(resolve("drugiego", D(2026, 12, 9)), {D(2027, 1, 2)})
        self.assertEqual(resolve("the 29th", D(2027, 2, 1)), {D(2027, 3, 29)})
        self.assertEqual(resolve("the 31st", D(2026, 11, 2)), {D(2026, 12, 31)})
        self.assertEqual(resolve("the 3rd of December", D(2026, 11, 18)), {D(2026, 12, 3)})
        self.assertEqual(resolve("December the 3rd", D(2026, 11, 18)), {D(2026, 12, 3)})

    def test_a_day_that_cannot_be_placed_is_open(self):
        for phrase in (
                "after the 28th", "before the twenty-eighth", "not on the 28th", "nie dwudziestego ósmego",
                "co pierwszego", "każdego piętnastego", "the 28th of next month", "the 3rd of this month",
                "dwudziestego ósmego przyszłego miesiąca", "w grudniu piątego", "Friday the 28th",
                "w piątek dwudziestego ósmego", "w czwartek 17", "Thursday the third", "the 28th of Feb",
                "w czwartek 28 XI", "after Thursday the 28th", "a week from this Friday", "a week from next Friday"):
            self.assertEqual(read(phrase, D(2027, 1, 20)), (set(), True), phrase)

    def test_other_numbers_are_no_days(self):
        wed = D(2027, 1, 20)
        for phrase in ("do drugiego etapu", "the 2nd floor", "the second half", "the first week", "do 30 osób",
                       "the 25th anniversary", "na 40 sztuk", "do 15", "drugi etap"):
            self.assertEqual(read(phrase, wed), (set(), False), phrase)
        for phrase in ("Thursday at 3", "w czwartek o 28", "w czwartek 10 rano", "the first thing tomorrow"):
            self.assertEqual(resolve(phrase, wed), {D(2027, 1, 21)}, phrase)
        self.assertEqual(resolve("trzeciego grudnia dwa tysiące dwudziestego siódmego", wed), {D(2027, 12, 3)})

    def test_weeks_from_a_day(self):
        wed = D(2026, 12, 9)
        self.assertEqual(resolve("a week from Friday", wed), {D(2026, 12, 18)})
        self.assertEqual(resolve("two weeks from Friday", wed), {D(2026, 12, 25)})
        self.assertEqual(resolve("a week from tomorrow", wed), {D(2026, 12, 17)})
        self.assertEqual(read("three weeks from Friday", wed), (set(), True))
        # It may also be how long it takes, and on a Friday "Friday" may be today.
        self.assertEqual(resolve("for a week from Friday", wed), {D(2026, 12, 11), D(2026, 12, 18)})
        self.assertEqual(resolve("a week from Friday", D(2026, 12, 11)), {D(2026, 12, 18), D(2026, 12, 25)})

    def test_a_weekday_is_read_with_the_day_beside_it(self):
        self.assertEqual(in_context("Thursday", "on Thursday the twenty-eighth. I'll"), "thursday the twenty eighth")
        self.assertEqual(in_context("Friday", "a walk a week from Friday at nine"), "a week from friday")
        self.assertEqual(in_context("Friday", "by Friday at nine"), "friday")

    def test_weekday_in_a_later_week(self):
        tue = D(2026, 11, 24)
        self.assertIn(D(2026, 12, 7), resolve("za dwa tygodnie w poniedziałek", tue))
        self.assertIn(D(2026, 12, 2), resolve("za tydzień w środę", tue))
        self.assertIn(D(2026, 12, 7), resolve("two weeks from now on Monday", tue) | resolve("in two weeks on Monday", tue))

    def test_end_of_week(self):
        self.assertEqual(resolve("do końca tygodnia", D(2026, 11, 23)), {D(2026, 11, 27), D(2026, 11, 29)})


class GuardTests(unittest.TestCase):
    def setUp(self):
        self.m = corpus.load("pl01-sprint")

    def action(self, **fields):
        base = {"type": "jira", "quote": "założę ticket na eksport CSV z polskimi znakami", "speaker": "Marta",
                "title": "Eksport CSV z polskimi znakami", "description": "", "assignee": "Ola", "due": "2026-11-20",
                "date_phrase": "do piątku", "condition": None}
        base.update(fields)
        return base

    def test_a_correct_action_passes_unchanged(self):
        kept, report, findings = guard.check(self.m, [self.action()])
        self.assertEqual(len(kept), 1)
        self.assertEqual(findings, [[]])
        self.assertEqual(kept[0]["due"], "2026-11-20")

    def test_a_quote_not_in_the_transcript_drops_the_action(self):
        kept, report, _ = guard.check(self.m, [self.action(quote="założę ticket na migrację bazy")])
        self.assertEqual(kept, [])
        self.assertEqual(report.dropped_quote, 1)

    def test_quote_is_case_and_punctuation_blind_but_word_bounded(self):
        self.assertIsNotNone(guard.locate_quote(self.m, "Jasne, założę ticket na eksport CSV..."))
        self.assertIsNotNone(guard.locate_quote(self.m, "Marta: Zrobię nam retro ... o czternastej"))
        self.assertIsNone(guard.locate_quote(self.m, "asne, założę"))

    def test_speaker_is_taken_from_the_line(self):
        kept, report, _ = guard.check(self.m, [self.action(speaker="Tomek")])
        self.assertEqual(kept[0]["speaker"], "Marta")
        self.assertEqual(report.speaker_fixed, 1)

    def test_invented_person_email_and_number(self):
        kept, report, _ = guard.check(self.m, [self.action(
            assignee="Zbigniew", description="Dotyczy 300 klientów.", to_emails=["ola@firma.pl"])])
        self.assertIsNone(kept[0]["assignee"])
        self.assertEqual(kept[0]["description"], "")
        self.assertEqual(kept[0]["to_emails"], [])
        self.assertEqual((report.person_removed, report.description_number, report.email_removed), (1, 1, 1))
        kept, report, _ = guard.check(self.m, [self.action(title="Eksport CSV dla 300 klientów")])
        self.assertEqual((kept, report.dropped_title_number), ([], 1))

    def day_action(self, meeting, line, phrase, value):
        """What the guard leaves of a date given with this phrase on this line."""
        m = corpus.Meeting("t", "en", meeting, "Me", "t", [corpus.Utterance(1, 0, "Me", line)], {"actions": []})
        kept, _, _ = guard.check(m, [{"type": "calendar", "quote": line, "speaker": "Me", "title": "Trip",
                                      "date": value, "date_phrase": phrase}])
        return kept[0]["date"]

    def test_a_day_of_the_month_is_never_replaced_by_the_nearest_weekday(self):
        wed = D(2027, 1, 20)
        line = "The tide is right on Thursday the twenty-eighth. I'll book the trip."
        for phrase in ("Thursday the twenty-eighth", "the twenty-eighth", "Thursday", None):
            self.assertEqual(self.day_action(wed, line, phrase, "2027-01-28"), "2027-01-28", phrase)
            self.assertEqual(self.day_action(wed, line, phrase, "2027-01-21"), "2027-01-28", phrase)
        line = "W takim razie rada będzie w czwartek siedemnastego, o wpół do czwartej."
        for phrase in ("w czwartek siedemnastego", "w czwartek", "siedemnastego"):
            self.assertEqual(self.day_action(D(2026, 12, 9), line, phrase, "2026-12-17"), "2026-12-17", phrase)

    def test_a_week_from_friday_is_not_the_coming_friday(self):
        mon = D(2027, 2, 15)
        line = "I'll set up a site walk a week from Friday at nine"
        for phrase in ("a week from Friday", "Friday"):
            self.assertEqual(self.day_action(mon, line, phrase, "2027-02-26"), "2027-02-26", phrase)
            self.assertEqual(self.day_action(mon, line, phrase, "2027-02-19"), "2027-02-26", phrase)

    def test_a_day_the_resolver_cannot_place_is_removed_not_replaced(self):
        wed = D(2027, 1, 20)
        for phrase in ("Friday the twenty-eighth", "three weeks from Friday", "the 5th of next month",
                       "after Thursday the 28th"):
            line = "We meet on Monday, and I'll book it for %s" % phrase
            self.assertIsNone(self.day_action(wed, line, phrase, "2027-01-28"), phrase)

    def test_a_week_from_this_friday_is_removed_not_replaced(self):
        """The app leaves it empty; the coming Friday would be wrong."""
        line = "I'll send it a week from this Friday"
        for phrase in ("a week from this Friday", "this Friday", "Friday"):
            self.assertIsNone(self.day_action(D(2026, 12, 9), line, phrase, "2026-12-18"), phrase)

    def lines_action(self, lines, quote, phrase, value):
        """What the guard leaves of a date on Wednesday 2027-01-20, with these lines of one speaker."""
        said = [corpus.Utterance(n, 0, "Me", text) for n, text in enumerate(lines, 1)]
        m = corpus.Meeting("t", "en", D(2027, 1, 20), "Me", "t", said, {"actions": []})
        kept, _, _ = guard.check(m, [{"type": "calendar", "quote": quote, "speaker": "Me", "title": "Trip",
                                      "date": value, "date_phrase": phrase}])
        return kept[0]["date"]

    def test_the_phrase_is_read_on_the_line_of_the_quote_first(self):
        """Another line says the same weekday with another day."""
        lines = ["The board meets on Thursday the 28th", "I'll book the trip for Thursday"]
        self.assertEqual(self.lines_action(lines, lines[1], "Thursday", "2027-01-21"), "2027-01-21")

    def test_an_open_day_is_not_kept_because_a_neighbour_says_it(self):
        # The phrase stands outside the two lines around the quote, and one of those says the same date.
        lines = ["I'll book the trip then", "The board meets on the 28th", "So be it", "Good", "Friday the 28th it is"]
        self.assertIsNone(self.lines_action(lines, lines[0], "Friday the 28th", "2027-01-28"))

    def test_dates(self):
        kept, report, _ = guard.check(self.m, [self.action(due="2026-11-21")])
        self.assertEqual((kept[0]["due"], report.date_fixed), ("2026-11-20", 1))
        # without a phrase the line says "do piątku" and "w poniedziałek": two readings, neither given, removed
        kept, report, _ = guard.check(self.m, [self.action(due="2026-11-21", date_phrase=None)])
        self.assertEqual((kept[0]["due"], report.date_removed), (None, 1))
        kept, report, _ = guard.check(self.m, [self.action(date_phrase=None)])
        self.assertEqual(kept[0]["due"], "2026-11-20")
        m3 = corpus.load("pl03-one-on-one")
        kept, report, _ = guard.check(m3, [{"type": "jira", "quote": "Założę ticket na refaktor modułu płatności",
                                            "speaker": "Ewa", "title": "Refaktor", "due": "2026-11-30"}])
        self.assertEqual((kept[0]["due"], report.date_removed), (None, 1))

    def test_time(self):
        retro = {"type": "calendar", "quote": "Zrobię nam retro w przyszły wtorek o czternastej", "speaker": "Marta",
                 "title": "Retro", "date": "2026-11-24", "date_phrase": "w przyszły wtorek", "time": "14:00",
                 "participants": ["Tomek", "Ola"]}
        kept, report, _ = guard.check(self.m, [retro])
        self.assertEqual((kept[0]["time"], report.time_removed), ("14:00", 0))
        agency = corpus.load("pl12-long-agency")
        pitch = {"type": "calendar", "quote": "umówię nas na prezentację dla Lavendo w czwartek o wpół do trzeciej",
                 "speaker": "Ja", "title": "Prezentacja", "date": "2026-11-26", "time": "14:30"}
        self.assertEqual(guard.check(agency, [pitch])[0][0]["time"], "14:30")
        pitch["time"] = "15:30"
        self.assertIsNone(guard.check(agency, [pitch])[0][0]["time"])
        retro["time"] = "15:00"
        kept, report, _ = guard.check(self.m, [retro])
        self.assertEqual((kept[0]["time"], report.time_removed), (None, 1))


class ScoreTests(unittest.TestCase):
    def test_match_trap_and_fields(self):
        m = corpus.load("pl01-sprint")
        actions = [
            {"type": "jira", "quote": "założę ticket na eksport CSV", "speaker": "Marta", "title": "Eksport CSV",
             "assignee": "Oli", "due": "2026-11-20", "condition": None},
            {"type": "email", "quote": "Ja wyślę mu maila z podsumowaniem po spotkaniu", "speaker": "Ola",
             "title": "Podsumowanie", "to": ["klient"]},
            {"type": "calendar", "quote": "retro w przyszły wtorek", "speaker": "Marta", "title": "Retro",
             "date": "2026-12-01", "time": "14:00", "participants": ["Tomek"]},
            {"type": "jira", "quote": "migracja całej bazy", "speaker": "Tomek", "title": "Migracja"},
        ]
        s = score.score_meeting(m, actions)
        self.assertEqual((s["tp"], s["fp"], s["fn"]), (2, 2, 0))
        self.assertEqual(s["classes"], ["match", "trap:other_speaker", "match", "bad_quote"])
        self.assertEqual(s["all_fields_ok"], 1)
        self.assertEqual(sorted(s["field_errors"]), ["a2:date", "a2:participants"])
        t = score.total([s])
        self.assertAlmostEqual(t["precision"], 0.5)
        self.assertAlmostEqual(t["recall"], 1.0)

    def test_parse_answer(self):
        self.assertEqual(run.parse_answer('```json\n{"actions": [{"type": "jira"}]}\n```'), ([{"type": "jira"}], True))
        self.assertEqual(run.parse_answer("no json"), ([], False))
        self.assertEqual(run.parse_answer('{"actions": []}'), ([], True))


class MeasurementTests(unittest.TestCase):
    def test_percentile90(self):
        self.assertEqual(run.percentile90([]), 0.0)
        self.assertEqual(run.percentile90([4.0]), 4.0)
        self.assertAlmostEqual(run.percentile90([float(n) for n in range(1, 12)]), 10.0)

    def test_latency_is_taken_over_every_call_of_every_run(self):
        value = run.latency([{"seconds": [1.0, 2.0, 3.0]}, {"seconds": [4.0, 5.0]}])
        self.assertEqual((value["calls"], value["median"], value["max"]), (5, 3.0, 5.0))

    def test_peak_memory_of_a_run_comes_from_its_answers(self):
        self.assertEqual(memory.peak({"rss": 3, "footprint_peak": 1}, None), {"rss": 3, "footprint_peak": 1})
        meetings = corpus.load_all()[:2]
        answers = {meetings[0].id: {"text": '{"actions": []}', "memory": {"rss": 5, "footprint_peak": 9}},
                   meetings[1].id: {"text": '{"actions": []}', "memory": {"rss": 7, "footprint_peak": 8}, "cut": True}}
        result = run.score_run(meetings, answers)
        self.assertEqual(result["memory"], {"rss": 7, "footprint_peak": 9})
        self.assertEqual(result["cut"], 1)
        self.assertEqual(run.score_run(meetings[:1], {meetings[0].id: {"text": ""}})["memory"], {})

    def test_the_sampler_keeps_the_peak_and_survives_a_server_that_ends(self):
        values = iter([{"rss": 2}, {"rss": 6}])

        def read():
            try:
                return next(values)
            except StopIteration:
                raise OSError("gone")

        with memory.Sampler(read, interval=0.001) as sampler:
            sampler._thread.join(10)
        self.assertEqual(sampler.value, {"rss": 6})

    @unittest.skipUnless(sys.platform == "darwin", "proc_pid_rusage is macOS only")
    def test_usage_reads_a_real_process(self):
        value = memory.usage(os.getpid())
        self.assertGreater(value["rss"], 1000000)
        self.assertGreater(value["footprint_peak"], 1000000)


class CandidateListTests(unittest.TestCase):
    def test_every_candidate_is_pinned(self):
        with open(os.path.join(corpus.HERE, "models.json"), encoding="utf-8") as f:
            models = json.load(f)["models"]
        self.assertEqual(len(set(m["id"] for m in models)), len(models))
        for m in models:
            self.assertRegex(m["revision"], "^[0-9a-f]{40}$")
            self.assertTrue(m["quantisation"] and m["license"] and m["files"], m["id"])
            for file in m["files"]:
                self.assertRegex(file["sha256"], "^[0-9a-f]{64}$")
                self.assertTrue(file["path"].endswith(".gguf") and file["size"] > 0)


class HoldoutScoringTests(unittest.TestCase):
    """The holdout holds `task`, `slack` and `crm` actions the prompt does not know; only prompt types are scored."""

    def setUp(self):
        self.m = corpus.load("pl13-accounting", corpus.HERE + "/holdout")

    def test_prompt_types_are_the_scored_types(self):
        self.assertEqual(prompt.TYPES, ("email", "calendar", "jira"))
        system = prompt.system_text("v2")
        for name in prompt.TYPES:
            self.assertIn('"%s"' % name, system)
        holdout_types = set()
        for m in corpus.load_all(corpus.HERE + "/holdout"):
            for a in m.gold["actions"]:
                holdout_types.update(a["type"])
        self.assertTrue(holdout_types - set(prompt.TYPES), "the holdout must hold types outside the prompt")

    def test_only_known_types_are_scored_and_others_are_excluded(self):
        actions = [
            {"type": "email", "quote": "Wyślę Stalmaxowi maila z przypomnieniem o zaległej fakturze",
             "speaker": "Rafał", "title": "Przypomnienie", "to": ["Stalmax"], "due": "2026-12-07"},
            {"type": "jira", "quote": "przygotuję zestawienie niezapłaconych faktur", "speaker": "Rafał",
             "title": "Zestawienie"},
        ]
        s = score.score_meeting(self.m, actions, prompt.TYPES)
        self.assertEqual((s["gold"], s["excluded_gold"]), (2, 1))
        self.assertEqual(s["classes"], ["match", "excluded_type"])
        self.assertEqual((s["tp"], s["fp"], s["fn"]), (1, 0, 1))
        t = score.total([s])
        self.assertAlmostEqual(t["precision"], 1.0)  # the excluded proposal is not a false positive
        self.assertAlmostEqual(t["recall"], 0.5)  # a1 (`task`) is not counted as missed
        self.assertEqual(t["classes"]["excluded_type"], 1)

    def test_without_scope_every_gold_action_counts(self):
        s = score.score_meeting(self.m, [], None)
        self.assertEqual((s["gold"], s["excluded_gold"], s["fn"]), (3, 0, 3))

    def test_load_corpus_and_allowed_types(self):
        self.assertEqual(len(run.load_corpus("holdout")), 12)
        self.assertEqual(len(run.load_corpus("spike")), 16)
        self.assertEqual(run.allowed_types("holdout"), prompt.TYPES)
        self.assertIsNone(run.allowed_types("spike"))


if __name__ == "__main__":
    unittest.main()
