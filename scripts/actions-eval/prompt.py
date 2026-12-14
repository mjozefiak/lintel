"""The versioned draft prompts of action detection (spike only; nothing in the app uses it).

`messages(meeting, version)` returns `(system, user)`. `v1` is the first draft; `v2` adds a checklist, two more
example lines (an open condition, a bug report without the word "ticket") and the rule "one action per task, final
details", written AFTER reading the v1 errors on this corpus (so its scores here are in-sample). The system text holds the rules, the output format and one short
synthetic example; the user text holds the meeting header, a 21-day calendar computed by code (the model copies a
date instead of counting weekdays) and the transcript in the notes format (`[mm:ss] Speaker: text`).

Round 2 of the local-model measurement adds PARTS, changes to v2 that are switched on one at a time: `v2+ledger+days`
is v2 with the parts `ledger` and `days`, always in the order of `PARTS`. `chat()` builds the messages of such a
version, `schema()` the JSON schema of its answer and `normalise()` turns its answer into the format of v1 and v2.
"""

import datetime
import json
import re


VERSIONS = ("v1", "v2")

# The action types the prompt names. The holdout also holds `task`, `slack` and `crm` actions (written blind), which
# these prompts do not know; on the holdout only gold actions of these types are scored (see score.score_meeting).
TYPES = ("email", "calendar", "jira")

SYSTEM = """You read the transcript of a meeting recorded by the user of Lintel, a Mac app. List the follow-up \
actions that Lintel could prepare FOR THE USER in one of three tools:
- "email": an e-mail the user should send (Lintel would open a draft in the user's mail app);
- "calendar": an event the user should put in their calendar or invite people to;
- "jira": a ticket the user should create in Jira.

The user is the speaker whose label is given above the transcript. Other labels are other people.

List an action only when ALL of these hold:
1. The USER committed to it ("I'll send...", "Wyślę...", "Założę ticket...") or the user accepted a request \
addressed to the user ("Can you...?" - "Sure").
2. Nobody rejected, withdrew or replaced it later in the meeting. When the user corrected a detail (another day, \
another hour), use the corrected detail.
3. It is one of the three kinds. What OTHER people say THEY will do is never the user's action, even when they will \
send an e-mail, book a meeting or create a ticket. Vague wishes ("someday we should...", "fajnie by było kiedyś...") \
are not actions.
If the user committed under a condition that is still open at the end of the meeting, list the action and put the \
condition in "condition". If the meeting already ruled the condition out, do not list the action.

Fields of each action:
- "type": "email", "calendar" or "jira".
- "quote": the shortest part of ONE transcript line that shows the commitment, copied character for character (no \
paraphrase, no speaker label, no time).
- "speaker": the label of the line the quote comes from.
- "title": the e-mail subject, event title or ticket summary, in the language of the meeting, using only facts said \
in the meeting.
- "description": one or two sentences with the details said in the meeting, in the language of the meeting; numbers \
exactly as said, written with digits. "" when nothing more was said.
- "to": (email) the recipients as named in the meeting. "to_emails": addresses only if spoken in the meeting, else [].
- "participants": (calendar) the people to invite other than the user, as named in the meeting; [] if none named.
- "assignee": (jira) the person the ticket is for, only if said; else null.
- "date": (calendar) the day of the event, YYYY-MM-DD. "due": (email, jira) the deadline, YYYY-MM-DD. Take the day \
from the calendar above the transcript. null when the meeting gave no day. Never guess a day.
- "date_phrase": the exact words of the transcript that give that day (for example "w przyszły wtorek"), else null.
- "time": (calendar) HH:MM in 24-hour time if an hour was said, else null.
- "duration_min": (calendar) the length in minutes if said, else null.
- "condition": the open condition in the speaker's words, else null.
Leave out fields that do not belong to the type.

Answer with ONE JSON object {"actions": [...]} and nothing else. With no actions answer {"actions": []}.

Example (a different, fictional meeting):
Meeting date: 2030-03-04 (Monday). The user is "Lea". Language: English.
Calendar: 2030-03-04 Monday (meeting day), 2030-03-05 Tuesday, 2030-03-06 Wednesday, 2030-03-07 Thursday, \
2030-03-08 Friday
<transcript>
[00:02] Lea: Let's go through the list.
[00:05] Raj: Lea, can you send the price list to Mila from Corvo by Wednesday?
[00:10] Lea: Sure, I'll send it to Mila by Wednesday.
[00:14] Raj: And I'll book the room for the workshop myself.
[00:18] Tom: Should we open a ticket to rewrite the search page?
[00:21] Lea: No, not this year.
</transcript>
{"actions": [{"type": "email", "quote": "Sure, I'll send it to Mila by Wednesday", "speaker": "Lea", \
"title": "Price list", "description": "The price list for Corvo.", "to": ["Mila"], "to_emails": [], \
"due": "2030-03-06", "date_phrase": "by Wednesday", "condition": null}]}"""


_V2_RULES = """
Also:
- A promise under a condition that is still open IS an action: list it and fill "condition". Do not skip an action \
because its day, its hour or its condition is not known yet; leave those fields null.
- The user does not have to name the tool. "zgłoszę to jako błąd", "I'll report it as a bug", "zakładam zadanie" \
mean a "jira" ticket; "umówię nas", "wpiszę spotkanie", "zaproszę", "put it on the calendar" mean "calendar"; \
"wyślę", "napiszę do", "prześlę", "I'll send" mean "email".
- One action per task. When the user later changes the day, the hour or the person of the same task, give ONE action \
with the final details, and quote the line with the final detail.
- For a weekday ("w piątek", "on Monday") take the first such day AFTER the meeting day from the calendar; a week \
later only when the speaker says so ("w przyszłym tygodniu", "next week", "za tydzień").
- Before answering, go through the user's lines one by one and check every promise against these rules.
"""

_V2_EXAMPLE_LINES = """[00:24] Lea: If the client approves the budget, I'll set up the demo with Raj.
[00:29] Raj: The export crashed again this morning.
[00:32] Lea: Then I'll report it as a bug and give it to Raj.
</transcript>"""

_V2_EXAMPLE_ACTIONS = """, {"type": "calendar", "quote": "If the client approves the budget, I'll set up the demo with Raj", \
"speaker": "Lea", "title": "Demo", "description": "", "participants": ["Raj"], "date": null, "date_phrase": null, \
"time": null, "duration_min": null, "condition": "If the client approves the budget"}, {"type": "jira", "quote": \
"Then I'll report it as a bug and give it to Raj", "speaker": "Lea", "title": "Export crashes", "description": \
"The export crashed again this morning.", "assignee": "Raj", "due": null, "date_phrase": null, "condition": null}]}"""


# The parts of round 2, written from the errors on the spike corpus only (never from the holdout):
#   fields  who belongs in an event, what is a condition and what is not, where a deadline may be said
#   days    the calendar one day per line; the model copies the day WITH its weekday, after the phrase that gives it
#   ledger  before the actions the model lists every candidate, what was said about it later, and a verdict
#   shots   two more example meetings (Polish and English) as earlier turns of the chat
PARTS = ("fields", "days", "ledger", "shots")
VERDICTS = ("keep", "same", "dropped", "other", "vague")


def split_version(version):
    """`"v2+ledger+days"` -> `("v2", ("days", "ledger"))`; raises `ValueError` for an unknown version or part."""
    base, *parts = version.split("+")
    if base not in VERSIONS or len(set(parts)) != len(parts) or any(p not in PARTS for p in parts):
        raise ValueError(version)
    if parts and base != "v2":
        raise ValueError("parts need v2: " + version)
    return base, tuple(p for p in PARTS if p in parts)


def canonical(version):
    """The version with its parts in the order of `PARTS`."""
    base, parts = split_version(version)
    return "+".join((base,) + parts)


_FIELD_RULES = """
Filling the fields:
- "participants": everybody the event is WITH or FOR except the user: the outside guest (a client, a candidate, a \
supplier, a whole team) AND every colleague who is asked to be there or says they will come. Use the names said in \
the meeting; when the guest is a speaker of this meeting, use that speaker's label.
- "to": when the user promises something to the person they are talking to ("I'll send you...", "wyślę ci..."), that \
person's speaker label.
- "condition": only something that decides WHETHER the action happens at all ("if they agree", "jeśli się zgodzą", \
"as soon as X is approved"). Work the user does first and the moment of doing it ("after lunch", "jak skończę", "when \
he is back") are not conditions: null.
- "due" may be said in the request, in the promise or in the lines right after it. "today", "tonight", "by end of \
day", "dziś wieczorem" mean the meeting day.
- "assignee", "due", "date", "time": when the meeting names one first and another later, the LAST one counts.
"""

_DATE_LINE = '''- "date": (calendar) the day of the event, YYYY-MM-DD. "due": (email, jira) the deadline, YYYY-MM-DD. Take the day \
from the calendar above the transcript. null when the meeting gave no day. Never guess a day.
- "date_phrase": the exact words of the transcript that give that day (for example "w przyszły wtorek"), else null.
'''

_DAYS_LINE = '''- "date_phrase": the exact words of the transcript that give the day (for example "w przyszły wtorek"), else null.
- "date": (calendar) the day of the event. "due": (email, jira) the deadline. Find the weekday or the day of \
"date_phrase" in the calendar above the transcript and copy that calendar line, the date AND the weekday (for example \
"2030-03-06 Wednesday"). null when the meeting gave no day. Never guess a day.
'''

_LEDGER_RULES = """
Work in two steps, both in the same JSON object.
Step 1, "candidates": go through the whole transcript and list, in order, every promise, accepted request, proposal \
or plan that could become an e-mail, an event or a ticket, also those you will not list as actions. Each has:
- "time": the time of its line.
- "what": the task in a few words, with who does it.
- "later": what was said about the SAME task after that line (a changed day, hour or person, a refusal, somebody else \
taking it over, the condition turning out true or false), else null.
- "verdict": "keep" when the user still has to do it at the end of the meeting; "same" when it only repeats or changes \
a candidate above; "dropped" when it was rejected, withdrawn, taken over or its condition turned out false; "other" \
when somebody else does it for themselves; "vague" when nobody committed to it.
Step 2, "actions": exactly one action for each candidate with the verdict "keep", with the final details from \
"later", and none for the others.
"""


# The fictional meetings of the prompt: the one of the system text and the two of the part `shots`. Each candidate is
# (time, what, later, verdict); actions are in the format of v2.
_LEA_CANDIDATES = [
    ("00:10", "Lea sends the price list to Mila", None, "keep"),
    ("00:14", "Raj books the room for the workshop", None, "other"),
    ("00:18", "a ticket to rewrite the search page", "No, not this year", "dropped"),
    ("00:24", "Lea sets up the demo with Raj if the budget is approved", None, "keep"),
    ("00:32", "Lea reports the export crash as a bug for Raj", None, "keep"),
]

_SHOTS = (
    {
        "date": datetime.date(2031, 5, 13), "self": "Renata", "language": "Polish",
        "lines": """[00:03] Renata: dobra to co mamy w tym tygodniu w remizie
[00:08] Olek: brama garażowa się zacina trzeba to komuś zgłosić
[00:13] Renata: to zgłoszę to na tablicę i dam tobie Olek
[00:18] Olek: okej
[00:21] Irena: a kto napisze do pana Zawady o pokazie ratowniczym
[00:26] Renata: ja mu wyślę propozycję w czwartek
[00:31] Irena: ja zamówię w tym czasie rękawice i napiszę do hurtowni
[00:37] Renata: umówię też spotkanie z panią Cichocką z gminy na poniedziałek na dziesiątą Irena przyjdziesz
[00:45] Irena: przyjdę
[00:48] Olek: miałaś jeszcze wysłać ochotnikom grafik dyżurów
[00:53] Renata: tak wyślę im grafik jutro
[00:58] Olek: a jakby padał deszcz to przeniesiemy ćwiczenia pod dach
[01:03] Irena: prognoza jest dobra nie będzie padać zostajemy na placu
[01:09] Olek: aha Irena mówiła że bramę zrobi pan Mietek z warsztatu
[01:15] Renata: a to zgłoszenie na bramę przypiszę panu Mietkowi nie tobie
[01:21] Irena: grafik do ochotników poszedł już wczoraj ode mnie
[01:26] Renata: o to ja już nie wysyłam dzięki
[01:30] Renata: jeśli gmina da nam dotację to wyślę zaproszenie na poświęcenie wozu całej drużynie
[01:37] Renata: czyli podsumowując propozycja do pana Zawady idzie ode mnie i widzimy się z gminą""",
        "candidates": [
            ("00:13", "Renata zgłasza zacinającą się bramę, dla Olka", "przypisze panu Mietkowi, nie Olkowi", "keep"),
            ("00:26", "Renata wysyła propozycję panu Zawadzie", "powtórzone na końcu", "keep"),
            ("00:31", "Irena zamawia rękawice i pisze do hurtowni", None, "other"),
            ("00:37", "Renata umawia spotkanie z panią Cichocką", "Irena przyjdzie", "keep"),
            ("00:53", "Renata wysyła ochotnikom grafik dyżurów", "Irena już wysłała, Renata nie wysyła", "dropped"),
            ("00:58", "przeniesienie ćwiczeń, gdyby padało", "nie będzie padać", "dropped"),
            ("01:15", "zgłoszenie na bramę dla pana Mietka", None, "same"),
            ("01:30", "Renata wysyła drużynie zaproszenie, jeśli będzie dotacja", None, "keep"),
            ("01:37", "propozycja do pana Zawady", None, "same"),
        ],
        "actions": [
            {"type": "jira", "quote": "a to zgłoszenie na bramę przypiszę panu Mietkowi nie tobie", "speaker": "Renata",
             "title": "Zacinająca się brama garażowa", "description": "Brama garażowa w remizie się zacina.",
             "assignee": "pan Mietek", "due": None, "date_phrase": None, "condition": None},
            {"type": "email", "quote": "ja mu wyślę propozycję w czwartek", "speaker": "Renata",
             "title": "Propozycja pokazu ratowniczego", "description": "Propozycja pokazu ratowniczego.",
             "to": ["pan Zawada"], "to_emails": [], "due": "2031-05-15", "date_phrase": "w czwartek",
             "condition": None},
            {"type": "calendar",
             "quote": "umówię też spotkanie z panią Cichocką z gminy na poniedziałek na dziesiątą",
             "speaker": "Renata", "title": "Spotkanie z panią Cichocką z gminy", "description": "",
             "participants": ["pani Cichocka", "Irena"], "date": "2031-05-19", "date_phrase": "na poniedziałek",
             "time": "10:00", "duration_min": None, "condition": None},
            {"type": "email",
             "quote": "jeśli gmina da nam dotację to wyślę zaproszenie na poświęcenie wozu całej drużynie",
             "speaker": "Renata", "title": "Zaproszenie na poświęcenie wozu", "description": "", "to": ["drużyna"],
             "to_emails": [], "due": None, "date_phrase": None, "condition": "jeśli gmina da nam dotację"},
        ],
    },
    {
        "date": datetime.date(2031, 9, 1), "self": "Colin", "language": "English",
        "lines": """[00:02] Colin: Right, the sailing club. Where are we?
[00:07] Priya: The booking page for the boats froze twice this morning.
[00:12] Colin: I'll log that as a ticket.
[00:16] Priya: I'll message the sailmaker about the torn jib, that's on me.
[00:22] Hugh: Colin, could you get the harbour rules over to the new members by Tuesday?
[00:28] Colin: No problem, I'll get them over by then.
[00:31] Hugh: And maybe one day we should build our own jetty.
[00:36] Colin: That would be nice one day.
[00:40] Priya: If the slipway is closed on Saturday, we'd have to email everybody about a new place.
[00:47] Hugh: I checked, the slipway is open.
[00:51] Colin: Great. I'll put a safety briefing in the calendar for Wednesday at six in the evening, with both of you.
[00:59] Priya: Wednesday I'm away. Could we do Friday?
[01:04] Colin: Fine, Friday then, same hour.""",
        "candidates": [
            ("00:12", "Colin files a ticket for the booking page", None, "keep"),
            ("00:16", "Priya messages the sailmaker", None, "other"),
            ("00:28", "Colin sends the harbour rules to the new members", None, "keep"),
            ("00:31", "building a jetty", None, "vague"),
            ("00:40", "an e-mail about a new place if the slipway is closed", "the slipway is open", "dropped"),
            ("00:51", "Colin puts the safety briefing in the calendar", "moved to Friday, same hour", "keep"),
            ("01:04", "the safety briefing on Friday", None, "same"),
        ],
        "actions": [
            {"type": "jira", "quote": "I'll log that as a ticket", "speaker": "Colin",
             "title": "Booking page for the boats freezes",
             "description": "The booking page for the boats froze twice this morning.", "assignee": None,
             "due": None, "date_phrase": None, "condition": None},
            {"type": "email", "quote": "No problem, I'll get them over by then", "speaker": "Colin",
             "title": "Harbour rules", "description": "The harbour rules for the new members.",
             "to": ["the new members"], "to_emails": [], "due": "2031-09-02", "date_phrase": "by Tuesday",
             "condition": None},
            {"type": "calendar", "quote": "Fine, Friday then, same hour", "speaker": "Colin",
             "title": "Safety briefing", "description": "", "participants": ["Priya", "Hugh"],
             "date": "2031-09-05", "date_phrase": "Friday", "time": "18:00", "duration_min": None, "condition": None},
        ],
    },
)


def _answer(actions, candidates, parts):
    """An example answer in the format of `parts`."""
    out = {}
    if "ledger" in parts:
        out["candidates"] = [dict(zip(("time", "what", "later", "verdict"), c)) for c in candidates]
    if "days" in parts:
        actions = [_with_weekdays(a) for a in actions]
    out["actions"] = actions
    return json.dumps(out, ensure_ascii=False)


def _with_weekdays(action):
    """The action as the part `days` asks for it: `date_phrase` before the day, the day with its weekday."""
    out = {}
    for key, value in action.items():
        if key == "date_phrase":
            continue
        if key in ("date", "due"):
            out["date_phrase"] = action.get("date_phrase")
            if value:
                value = "%s %s" % (value, _WEEKDAYS[datetime.date.fromisoformat(value).weekday()])
        out[key] = value
    return out


def _replaced(text, old, new):
    if text.count(old) != 1:
        raise AssertionError("the prompt text changed: %r" % old[:60])
    return text.replace(old, new)


def _with_parts(text, parts):
    """The system text of v2 with the rules and the example answer of `parts`."""
    head, _, example = text.rpartition("\n</transcript>\n")
    if "fields" in parts:
        head = _replaced(head, "\nAnswer with ONE JSON object", _FIELD_RULES + "\nAnswer with ONE JSON object")
    if "days" in parts:
        head = _replaced(head, _DATE_LINE, _DAYS_LINE)
        head = _replaced(
            head, "Calendar: 2030-03-04 Monday (meeting day), 2030-03-05 Tuesday, 2030-03-06 Wednesday, "
            "2030-03-07 Thursday, 2030-03-08 Friday",
            "Calendar:\n" + calendar_table(datetime.date(2030, 3, 4), "English", 5))
    if "ledger" in parts:
        head = _replaced(head, "\nAnswer with ONE JSON object {\"actions\": [...]} and nothing else. With no actions "
                         "answer {\"actions\": []}.",
                         _LEDGER_RULES + "\nAnswer with ONE JSON object {\"candidates\": [...], \"actions\": [...]} and "
                         "nothing else. With no actions leave \"actions\" empty.")
    if "ledger" in parts or "days" in parts:
        example = _answer(json.loads(example)["actions"], _LEA_CANDIDATES, parts)
    return head + "\n</transcript>\n" + example


def system_text(version="v1"):
    version, parts = split_version(version)
    if parts:
        return _with_parts(system_text(version), parts)
    if version == "v1":
        return SYSTEM
    if version != "v2":
        raise ValueError(version)
    text = SYSTEM.replace("\nFields of each action:", _V2_RULES + "\nFields of each action:", 1)
    text = text.replace("</transcript>", _V2_EXAMPLE_LINES, 1)
    assert text.endswith("]}")
    return text[:-2] + _V2_EXAMPLE_ACTIONS


def version_name(version):
    return "actions-detect-" + version


def version_of(name):
    """The version in a stored `version_name` (`v1` when an answer has none)."""
    return name[len("actions-detect-"):] if name else "v1"


_WEEKDAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")
_WEEKDAYS_PL = ("poniedziałek", "wtorek", "środa", "czwartek", "piątek", "sobota", "niedziela")


def calendar_table(date, language, days=21):
    """The calendar of the part `days`: one day per line, with the Polish weekday too in a Polish meeting."""
    out = []
    for n in range(days):
        d = date + datetime.timedelta(days=n)
        line = "%s %s" % (d.isoformat(), _WEEKDAYS[d.weekday()])
        if language == "Polish":
            line += " = " + _WEEKDAYS_PL[d.weekday()]
        out.append(line + (" (meeting day)" if n == 0 else ""))
    return "\n".join(out)


def calendar_lines(date, days=21):
    names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    out = []
    for n in range(days):
        d = date + datetime.timedelta(days=n)
        label = "%s %s" % (d.isoformat(), names[d.weekday()])
        if n == 0:
            label += " (meeting day)"
        out.append(label)
    return ", ".join(out)


def _user_text(date, self_label, language, transcript, parts=()):
    if "days" in parts:
        calendar = "\n" + calendar_table(date, language)
    else:
        calendar = " " + calendar_lines(date)
    return (
        "Meeting date: %s (%s). The user is \"%s\". Language: %s.\n"
        "Calendar:%s\n"
        "<transcript>\n%s\n</transcript>"
        % (date.isoformat(), _WEEKDAYS[date.weekday()], self_label, language, calendar, transcript)
    )


def messages(meeting, version="v1"):
    language = {"pl": "Polish", "en": "English"}.get(meeting.lang, "the language of the transcript")
    return system_text(version), _user_text(
        meeting.date, meeting.self_label, language, meeting.transcript_lines(), split_version(version)[1])


def chat(meeting, version="v1"):
    """The messages of one request: system text, the example meetings of the part `shots`, the meeting."""
    _, parts = split_version(version)
    system, user = messages(meeting, version)
    out = [{"role": "system", "content": system}]
    for shot in _SHOTS if "shots" in parts else ():
        out.append({"role": "user", "content": _user_text(
            shot["date"], shot["self"], shot["language"], shot["lines"], parts)})
        out.append({"role": "assistant", "content": _answer(shot["actions"], shot["candidates"], parts)})
    out.append({"role": "user", "content": user})
    return out


def normalise(actions, version):
    """The actions of an answer in the format of v2: the part `days` writes the weekday after the date."""
    if "days" not in split_version(version)[1]:
        return actions
    out = []
    for action in actions:
        action = dict(action)
        for key in ("date", "due"):
            match = re.match(r"\s*(\d{4}-\d{2}-\d{2})\b", action[key]) if isinstance(action.get(key), str) else None
            if match:
                action[key] = match.group(1)
        out.append(action)
    return out


def schema(meeting, version="v1"):
    """The JSON schema of an answer (`llama-server`: `response_format`), closed over what the meeting allows: the
    action types, the speaker labels and, with the part `days`, calendar lines as days. The keys are generated in
    the order written here, which is the order of the prompt's examples."""
    _, parts = split_version(version)
    text, names = {"type": "string"}, {"type": "array", "items": {"type": "string"}}
    maybe = {"type": ["string", "null"]}
    day = {"anyOf": [{"type": "string", "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"}, {"type": "null"}]}
    if "days" in parts:
        dates = [meeting.date + datetime.timedelta(days=n) for n in range(120)]
        day = {"enum": ["%s %s" % (d.isoformat(), _WEEKDAYS[d.weekday()]) for d in dates] + [None]}
    phrase = [("date_phrase", maybe)]

    def dated(key):
        return phrase + [(key, day)] if "days" in parts else [(key, day)] + phrase

    def action(kind, fields):
        properties = dict([
            ("type", {"const": kind}), ("quote", text), ("speaker", {"enum": meeting.speakers}), ("title", text),
            ("description", text)] + fields + [("condition", maybe)])
        return {"type": "object", "properties": properties, "required": list(properties),
                "additionalProperties": False}

    hour = {"anyOf": [{"type": "string", "pattern": "^[0-2][0-9]:[0-5][0-9]$"}, {"type": "null"}]}
    kinds = [
        action("email", [("to", names), ("to_emails", names)] + dated("due")),
        action("calendar", [("participants", names)] + dated("date") + [
            ("time", hour), ("duration_min", {"type": ["integer", "null"]})]),
        action("jira", [("assignee", maybe)] + dated("due")),
    ]
    properties = {"actions": {"type": "array", "items": {"anyOf": kinds}}}
    if "ledger" in parts:
        fields = dict([
            ("time", {"type": "string", "pattern": "^[0-9]{2}:[0-9]{2}$"}), ("what", text), ("later", maybe),
            ("verdict", {"enum": list(VERDICTS)})])
        properties = dict([("candidates", {"type": "array", "items": {
            "type": "object", "properties": fields, "required": list(fields), "additionalProperties": False}})]
            + list(properties.items()))
    return {"type": "object", "properties": properties, "required": list(properties), "additionalProperties": False}
