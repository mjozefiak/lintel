"""Tests of `request.py`'s check. No CLI, no network."""

import json
import unittest

import request

MARKERS = {"user name": "usermarker"}


def captured(extra_text=None, headers=None, identifiers=None):
    identifiers = identifiers or {"device_id": "d", "account_uuid": "", "session_id": "s", "cc_entrypoint": "sdk-cli"}
    content = [{"type": "text", "text": request.CONTENT}]
    if extra_text:
        content.append({"type": "text", "text": extra_text})
    return [{
        "method": "POST", "path": "/v1/messages?beta=true", "headers": {"x-app": "cli", **(headers or {})},
        "body": {
            "model": "m", "metadata": {"user_id": json.dumps(identifiers)},
            "system": [{"type": "text", "text": request.SYSTEM}], "messages": [{"role": "user", "content": content}],
        },
    }]


class ProblemsTests(unittest.TestCase):
    def found(self, requests, login="key"):
        return request.problems(requests, MARKERS, login)

    def test_a_request_with_only_our_text_passes(self):
        self.assertEqual(self.found(captured()), [])

    def test_the_environment_block_fails(self):
        found = self.found(captured("# Environment\n - Primary working directory: /x"))
        self.assertIn("unknown text in a message", found)
        self.assertIn("environment block: Primary working directory", found)

    def test_the_date_fails(self):
        self.assertIn("environment block: Today's date", self.found(captured("Today's date is 2000-01-01.")))

    def test_a_marker_of_the_mac_fails_wherever_it_is(self):
        self.assertIn("of this Mac: user name", self.found(captured(headers={"user-agent": "x /Users/usermarker"})))

    def test_an_unknown_header_and_identifier_fail(self):
        found = self.found(captured(headers={"x-new": "1"}, identifiers={"host_name": "h"}))
        self.assertIn("unknown header: x-new", found)
        self.assertIn("unknown identifier: host_name", found)

    def test_the_email_reminder_passes_only_with_an_account_and_alone(self):
        reminder = f"<system-reminder>\n# userEmail\n{request.EMAIL}\n</system-reminder>\n"
        self.assertEqual(self.found(captured(reminder), login="account"), [])
        self.assertIn("unknown text in a message", self.found(captured(reminder), login="key"))
        more = reminder.replace("# userEmail", "# userEmail\n# gitStatus")
        self.assertIn("unknown text in a message", self.found(captured(more), login="account"))

    def test_a_second_request_and_no_request_fail(self):
        extra = {"method": "HEAD", "path": "/api/hello", "headers": {}, "body": None}
        self.assertEqual(self.found(captured() + [extra]), ["unexpected request: HEAD /api/hello"])
        self.assertEqual(self.found([extra]), ["no model request was made"])

    def test_the_switches_are_read_from_the_app(self):
        self.assertEqual(
            sorted(request.fixed_environment()),
            ["CLAUDE_CODE_DISABLE_CURRENT_DATE", "CLAUDE_CODE_DISABLE_ENVIRONMENT_INFO",
             "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"])


if __name__ == "__main__":
    unittest.main()
