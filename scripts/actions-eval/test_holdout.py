"""Tests for the holdout corpus (`holdout/`).

The holdout was written independently of the detection prompt (it must stay a fair out-of-sample
set), so these tests only check the format and the minimum coverage the holdout promised:
12 meetings (8 Polish, 4 English), at least 30 actions across every action type, at least 15
traps covering every trap kind, and gold files whose evidence ids and field shapes are valid.
Python 3 standard library only; offline; run with `-I`.
"""

import unittest

import corpus

HOLDOUT_DIR = corpus.HERE + "/holdout"

TRAP_KINDS = {"other_speaker", "rejected", "condition_failed", "vague", "withdrawn", "hedge"}
ACTION_TYPES = {"email", "calendar", "jira", "task", "slack", "crm"}


def _meetings():
    return corpus.load_all(HOLDOUT_DIR)


class HoldoutFormatTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.meetings = _meetings()

    def test_twelve_meetings_in_both_languages(self):
        self.assertEqual(len(self.meetings), 12)
        langs = {}
        for m in self.meetings:
            langs[m.lang] = langs.get(m.lang, 0) + 1
        self.assertEqual(langs, {"pl": 8, "en": 4})
        ids = [m.id for m in self.meetings]
        self.assertEqual(len(set(ids)), len(ids))

    def test_minimum_counts_of_actions_and_traps(self):
        actions = sum(len(m.gold["actions"]) for m in self.meetings)
        traps = sum(len(m.gold.get("traps", [])) for m in self.meetings)
        self.assertGreaterEqual(actions, 30)
        self.assertGreaterEqual(traps, 15)

    def test_every_action_type_and_trap_kind_is_covered(self):
        types = set()
        for m in self.meetings:
            for a in m.gold["actions"]:
                types.update(a["type"])
        kinds = set()
        for m in self.meetings:
            for t in m.gold.get("traps", []):
                kinds.add(t["kind"])
        self.assertLessEqual(ACTION_TYPES, types)
        self.assertLessEqual(TRAP_KINDS, kinds)

    def test_evidence_ids_are_in_range_and_ids_unique(self):
        for m in self.meetings:
            top = len(m.utterances)
            self.assertGreater(top, 0)
            seen = set()
            for item in m.gold["actions"] + m.gold.get("traps", []):
                self.assertNotIn(item["id"], seen)
                seen.add(item["id"])
                self.assertTrue(item["evidence"], m.id + " " + item["id"])
                for e in item["evidence"]:
                    self.assertTrue(1 <= e <= top, "%s %s: %d" % (m.id, item["id"], e))

    def test_gold_field_shapes_are_valid(self):
        iso = __import__("datetime").date
        for m in self.meetings:
            for a in m.gold["actions"]:
                fields = a.get("fields", {})
                self.assertIn("title", fields, m.id + " " + a["id"])
                for key in ("date", "due"):
                    if key in fields and fields[key] is not None:
                        self.assertIsInstance(fields[key], list)
                        for value in fields[key]:
                            self.assertIsInstance(value, str)
                            iso.fromisoformat(value)
                if "time" in fields and fields["time"] is not None:
                    hour, _, minute = fields["time"].partition(":")
                    self.assertTrue(len(hour) == 2 and len(minute) == 2 and minute.isdigit())
                for key in ("to", "participants"):
                    if key in fields:
                        for group in fields[key]["required"] + fields[key]["optional"]:
                            self.assertIsInstance(group, list)
                            self.assertTrue(group)


if __name__ == "__main__":
    unittest.main()
