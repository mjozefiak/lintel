"""Tests of the prompt parts, the answer schema and the llama request of round 2 (offline; run with `-I`)."""

import datetime
import json
import os
import tempfile
import unittest

import corpus
import guard
import prompt
import run

ALL = "v2+fields+days+ledger+shots"


def _example(system):
    return json.loads(system.rpartition("\n</transcript>\n")[2])


def _shot_meeting(shot):
    text = "# id: shot\n# lang: %s\n# date: %s\n# self: %s\n%s" % (
        {"Polish": "pl", "English": "en"}[shot["language"]], shot["date"].isoformat(), shot["self"], shot["lines"])
    return corpus.parse(text, {"actions": []})


class VersionTests(unittest.TestCase):
    def test_parts_are_put_in_one_order(self):
        self.assertEqual(prompt.canonical("v2+shots+days"), "v2+days+shots")
        self.assertEqual(prompt.canonical("v1"), "v1")
        self.assertEqual(prompt.version_of(prompt.version_name("v2+days")), "v2+days")
        self.assertEqual(prompt.version_of(None), "v1")

    def test_unknown_versions_and_parts_are_refused(self):
        for bad in ("v3", "v2+nothing", "v2+days+days", "v1+days"):
            with self.assertRaises(ValueError, msg=bad):
                prompt.split_version(bad)


class PromptPartTests(unittest.TestCase):
    def test_every_combination_builds_and_its_example_is_json(self):
        for n in range(2 ** len(prompt.PARTS)):
            parts = [p for i, p in enumerate(prompt.PARTS) if n >> i & 1]
            example = _example(prompt.system_text("+".join(["v2"] + parts)))
            self.assertEqual("candidates" in example, "ledger" in parts)
            self.assertEqual(len(example["actions"]), 3)

    def test_without_parts_the_chat_is_the_old_system_and_user_text(self):
        m = corpus.load("pl01-sprint")
        system, user = prompt.messages(m, "v2")
        self.assertEqual(prompt.chat(m, "v2"), [{"role": "system", "content": system},
                                                {"role": "user", "content": user}])

    def test_shots_are_earlier_turns(self):
        chat = prompt.chat(corpus.load("en01-product"), ALL)
        self.assertEqual([c["role"] for c in chat], ["system", "user", "assistant", "user", "assistant", "user"])

    def test_the_calendar_table_names_the_polish_weekday_only_in_a_polish_meeting(self):
        day = datetime.date(2026, 11, 18)
        self.assertEqual(prompt.calendar_table(day, "Polish", 2),
                         "2026-11-18 Wednesday = środa (meeting day)\n2026-11-19 Thursday = czwartek")
        self.assertEqual(prompt.calendar_table(day, "English", 1), "2026-11-18 Wednesday (meeting day)")

    def test_the_example_answers_pass_the_guard_unchanged(self):
        for shot in prompt._SHOTS:
            m = _shot_meeting(shot)
            kept, report, _ = guard.check(m, shot["actions"])
            self.assertEqual(len(kept), len(shot["actions"]))
            findings = dict((k, v) for k, v in report.as_dict().items() if v and k not in ("proposed", "kept"))
            self.assertEqual(findings, {}, shot["self"])
            times = [u.time for u in m.utterances]
            for time, _, _, verdict in shot["candidates"]:
                self.assertIn(time, times)
                self.assertIn(verdict, prompt.VERDICTS)
            keep = sum(1 for c in shot["candidates"] if c[3] == "keep")
            self.assertEqual(keep, len(shot["actions"]))

    def test_the_examples_share_no_line_with_a_corpus(self):
        lines = set()
        for name in run.CORPORA:
            for m in run.load_corpus(name):
                lines.update(u.text.casefold() for u in m.utterances)
        for shot in prompt._SHOTS:
            for u in _shot_meeting(shot).utterances:
                self.assertNotIn(u.text.casefold(), lines)


class NormaliseTests(unittest.TestCase):
    def test_the_weekday_is_cut_off_only_with_the_part_days(self):
        actions = [{"type": "email", "due": "2026-11-27 Friday"}, {"type": "calendar", "date": None}]
        self.assertEqual(prompt.normalise(actions, "v2+days"),
                         [{"type": "email", "due": "2026-11-27"}, {"type": "calendar", "date": None}])
        self.assertEqual(prompt.normalise(actions, "v2"), actions)

    def test_a_stored_answer_is_scored_with_the_version_it_was_made_with(self):
        m = corpus.load("en02-client")
        action = {"type": "email", "quote": "Yes, I'll send you the revised quote by end of day.", "speaker": "Dana",
                  "title": "Revised quote", "to": ["Marcus"], "due": "2026-11-23 Monday", "condition": None}
        text = json.dumps({"candidates": [], "actions": [action]})
        right = run.score_run([m], {m.id: {"text": text, "prompt": prompt.version_name("v2+days")}})
        wrong = run.score_run([m], {m.id: {"text": text, "prompt": prompt.version_name("v2")}})
        self.assertEqual(right["guarded"]["all_fields_ok"], 1)
        self.assertEqual(right["guard"]["date_fixed"], 0)
        self.assertEqual(wrong["guard"]["date_fixed"], 1)


class SchemaTests(unittest.TestCase):
    """A tiny checker for the subset of JSON Schema the harness writes: no dependency for it."""

    def check(self, schema, value):
        if "anyOf" in schema:
            return any(self.check(s, value) for s in schema["anyOf"])
        if "const" in schema:
            return value == schema["const"]
        if "enum" in schema:
            return value in schema["enum"]
        types = schema["type"] if isinstance(schema["type"], list) else [schema["type"]]
        if value is None:
            return "null" in types
        if isinstance(value, dict):
            return ("object" in types and list(value) == schema["required"]
                    and all(self.check(schema["properties"][k], v) for k, v in value.items()))
        if isinstance(value, list):
            return "array" in types and all(self.check(schema["items"], v) for v in value)
        if isinstance(value, int):
            return "integer" in types
        if "pattern" in schema:
            import re
            return re.search(schema["pattern"], value) is not None
        return "string" in types

    def test_the_example_answers_have_the_schemas_keys_in_its_order(self):
        for parts in ("", "+days", "+ledger", "+days+ledger"):
            version = "v2" + parts
            for shot in prompt._SHOTS:
                m = _shot_meeting(shot)
                answer = json.loads(prompt._answer(shot["actions"], shot["candidates"],
                                                   prompt.split_version(version)[1]))
                self.assertTrue(self.check(prompt.schema(m, version), answer), version)

    def test_the_schema_refuses_what_the_meeting_does_not_allow(self):
        shot = prompt._SHOTS[0]
        m = _shot_meeting(shot)
        for change in ({"speaker": "Nobody"}, {"type": "slack"}, {"due": "Thursday"}, {"due": "2031-05-15 Friday"}):
            answer = json.loads(prompt._answer(shot["actions"], [], ("days",)))
            answer["actions"][1].update(change)
            self.assertFalse(self.check(prompt.schema(m, "v2+days"), answer), change)


class RequestTests(unittest.TestCase):
    MESSAGES = [{"role": "user", "content": "x"}]

    def test_the_default_request_is_the_one_of_round_one(self):
        self.assertEqual(run.llama_body(self.MESSAGES), {
            "messages": self.MESSAGES, "temperature": 0, "max_tokens": 3000, "stream": False,
            "chat_template_kwargs": {"enable_thinking": False}})

    def test_schema_thinking_and_seed_are_added_when_asked(self):
        body = run.llama_body(self.MESSAGES, 9000, True, {"type": "object"}, 7)
        self.assertEqual(body["response_format"]["json_schema"]["schema"], {"type": "object"})
        self.assertEqual((body["seed"], body["max_tokens"]), (7, 9000))
        self.assertTrue(body["chat_template_kwargs"]["enable_thinking"])

    def test_only_the_loopback_is_called(self):
        for call in (lambda: run.server_props("http://example.com"), lambda: run.call_llama("http://10.0.0.1:1", {})):
            with self.assertRaises(SystemExit):
                call()


class ResumeTests(unittest.TestCase):
    def test_a_folder_is_resumed_only_with_the_configuration_it_was_made_with(self):
        made = {"prompt": "v2", "seed": None, "max_tokens": 3000, "server": {"context": 32768}}
        with tempfile.TemporaryDirectory() as out:
            base = os.path.join(out, "llama-v2")
            run.claim_folder(base, made)
            os.mkdir(os.path.join(base, "run1"))
            run.claim_folder(base, dict(made))
            for change in ({"seed": 7}, {"max_tokens": 6000}, {"server": {"context": 24576}}):
                with self.assertRaises(SystemExit, msg=change):
                    run.claim_folder(base, dict(made, **change))
            os.remove(os.path.join(base, "config.json"))
            with self.assertRaises(SystemExit):
                run.claim_folder(base, made)


if __name__ == "__main__":
    unittest.main()
