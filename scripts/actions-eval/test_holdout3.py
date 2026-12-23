"""Tests for the frozen third holdout (`holdout3/`): its content hash, its format and what LIN-54 asks it to cover.

The set is frozen: never edit a file of it. A new or corrected meeting goes into a new directory with its own hash.
Python 3 standard library only; offline; run with `-I`.
"""

import datetime
import hashlib
import os
import re
import unittest

import corpus

HOLDOUT_DIR = corpus.HERE + "/holdout3"

# SHA-256 over every file of `holdout3/` in the order of the names: name, a zero byte, the bytes, a zero byte.
# `ActionsHoldoutFreezeTests` (Swift, part of the build gate) holds the same value.
CONTENT_HASH = "e111a0863f5b620e7f87abef68a277a62953fb6cd778ef5f9ddddebb940d17e2"

TRAP_KINDS = {"other_speaker", "rejected", "condition_failed", "vague", "withdrawn", "hedge"}


def content_hash(directory):
    digest = hashlib.sha256()
    for name in sorted(n for n in os.listdir(directory) if not n.startswith(".")):
        with open(os.path.join(directory, name), "rb") as f:
            digest.update(name.encode("utf-8") + b"\0" + f.read() + b"\0")
    return digest.hexdigest()


class FrozenHoldoutTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.meetings = corpus.load_all(HOLDOUT_DIR)
        cls.actions = [(m, a) for m in cls.meetings for a in m.gold["actions"]]
        cls.traps = [(m, t) for m in cls.meetings for t in m.gold["traps"]]

    def test_the_content_is_frozen(self):
        self.assertEqual(content_hash(HOLDOUT_DIR), CONTENT_HASH)

    def test_counts_languages_and_ids(self):
        self.assertEqual(sorted(m.lang for m in self.meetings), ["en"] * 13 + ["pl"] * 13)
        self.assertEqual(len(self.actions), 65)
        self.assertEqual(len(self.traps), 59)
        others = [m.id for d in ("corpus", "holdout", "holdout2") for m in corpus.load_all(corpus.HERE + "/" + d)]
        self.assertFalse(set(m.id for m in self.meetings) & set(others))

    def test_what_the_quality_check_needs_is_covered(self):
        kinds = [t["kind"] for _, t in self.traps]
        self.assertEqual(set(kinds), TRAP_KINDS)
        self.assertGreaterEqual(kinds.count("withdrawn"), 10)
        messages = [a for _, a in self.actions if a["type"][0] in ("email", "slack")]
        self.assertTrue(all(isinstance(a.get("needs_file"), bool) for a in messages))
        self.assertGreaterEqual(sum(1 for a in messages if a["needs_file"]), 8)
        self.assertGreaterEqual(sum(1 for a in messages if a["type"] == ["email"] and not a["needs_file"]), 8)
        self.assertGreaterEqual(sum(1 for m in self.meetings if not m.gold["actions"]), 6)
        for types in (("email",), ("calendar",), ("jira", "task"), ("slack",)):
            self.assertGreaterEqual(sum(1 for _, a in self.actions if a["type"][0] in types), 8, types)

    def test_evidence_is_in_range_and_never_shared_by_an_action_and_a_trap(self):
        for m in self.meetings:
            actions = set(e for a in m.gold["actions"] for e in a["evidence"])
            traps = set(e for t in m.gold["traps"] for e in t["evidence"])
            self.assertFalse(actions & traps, m.id)
            self.assertTrue(all(1 <= e <= len(m.utterances) for e in actions | traps), m.id)
            ids = [x["id"] for x in m.gold["actions"] + m.gold["traps"]]
            self.assertEqual(len(ids), len(set(ids)), m.id)

    def test_fields_and_days(self):
        for m, a in self.actions:
            fields = a["fields"]
            self.assertTrue(fields["title"], m.id)
            for key in ("date", "due"):
                for value in fields.get(key) or []:
                    self.assertGreaterEqual(datetime.date.fromisoformat(value), m.date, m.id + " " + a["id"])
            if fields.get("time"):
                self.assertRegex(fields["time"], r"^\d{2}:\d{2}$")

    def test_every_address_is_fictional(self):
        for name in os.listdir(HOLDOUT_DIR):
            with open(os.path.join(HOLDOUT_DIR, name), encoding="utf-8") as f:
                for address in re.findall(r"\S+@\S+", f.read()):
                    self.assertRegex(address, r"\.example\W*$", name)


if __name__ == "__main__":
    unittest.main()
