"""Deterministic resolution of date phrases (Polish and English) against the meeting date.

`resolve(phrase, meeting_date)` returns the set of dates the phrase can mean; an empty set means the code found no
date expression it knows. Ambiguous phrases give every reading (`next Friday` -> two Fridays, `do końca tygodnia`
-> Friday and Sunday), so the guard only refuses a date no reading allows.

`read(phrase, meeting_date)` also says whether the phrase is open: it names a day the code cannot place ("Friday the
28th" when the 28th is a Thursday, "the 5th of next month"). The guard never puts another date in place of such a day.
The rules for a day of the month without its month follow `ActionDateResolver+DayOfMonth.swift`, in a shorter form.
"""

import calendar
import datetime
import re

from textnorm import ORDINALS, fold, ordinal_value

_PL_WEEKDAY = [
    r"poniedzial(?:ek|ku|kowe|kowy|kowego|kowym)",
    r"wtor(?:ek|ku|kowe|kowy|kowego|kowym)",
    r"srod(?:a|e|y|zie|owe|owy|owego|owym)",
    r"czwart(?:ek|ku|kowe|kowy|kowego|kowym)",
    r"piat(?:ek|ku|kowe|kowy|kowego|kowym)",
    r"sobot(?:a|e|y|nie|nia)",
    r"niedziel(?:a|e|i)",
]
_EN_WEEKDAY = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
_PL_MONTH = ["stycz", "lut", "mar", "kwie", "maj", "czerw", "lip", "sierp", "wrze", "pazdz", "listopad", "grud"]
_PL_MONTH_RE = (
    r"(stycznia|styczen|lutego|luty|marca|marzec|kwietnia|kwiecien|maja|maj|czerwca|czerwiec|lipca|lipiec|"
    r"sierpnia|sierpien|wrzesnia|wrzesien|pazdziernika|pazdziernik|listopada|listopad|grudnia|grudzien)"
)
_EN_MONTH = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
             "november", "december"]
_EN_MONTH_RE = r"(" + "|".join(_EN_MONTH) + r")"
_NEXT = r"(?:przyszl\w*|nastepn\w*|next|kolejn\w*)"


def _month_index(word):
    w = word.lower()
    for i, m in enumerate(_EN_MONTH):
        if w == m:
            return i + 1
    for i, stem in enumerate(_PL_MONTH):
        if w.startswith(stem):
            return i + 1
    return None


def _year_for(month, day, base):
    """The nearest such date not long before the meeting (a December date said in November is this year)."""
    for year in (base.year, base.year + 1):
        try:
            d = datetime.date(year, month, day)
        except ValueError:
            continue
        if d >= base - datetime.timedelta(days=31):
            return d
    return None


def _next_weekday(base, weekday):
    delta = (weekday - base.weekday()) % 7
    if delta == 0:
        delta = 7
    return base + datetime.timedelta(days=delta)


# --- a day of the month without the month -----------------------------------------------------------------------------

_WEEKDAY_RE = "|".join(_PL_WEEKDAY + _EN_WEEKDAY)
_TENS = ("twenty", "thirty", "dwudziesty", "dwudziestego", "trzydziesty", "trzydziestego")
# Words that may follow "the 28th" when it is a day; any other English word may be what is counted ("the first draft").
_AFTER_A_DAY = set((
    "a about after again also an and any are around as at be because been before but by can could day did do does for "
    "from had has have he her here him his how i if in instead into is it its just let ll m may maybe me might must my "
    "no not now of off ok okay on once only or our out over please re s shall she should since so still than thanks "
    "that the their them then there these they this those though through till to too unless until up us ve was we were "
    "what when where which while who will with works would yet you your everyone latest").split()) - {"day"}
# A Polish noun after "pierwszego" that it counts ends like this ("drugiego etapu", "pierwszego dnia").
_POLISH_COUNTED = re.compile(r"\w+(?:a|u|ego)")
_POLISH_AFTER_A_DAY = {"a", "da", "dla", "ja", "ma", "na", "za", "u", "tu", "trzeba", "mozna", "godzina", "tego",
                       "biezacego"}
_MOVES_A_DAY = {"after", "before", "po", "przed", "since", "past", "every", "each", "co", "kazdego", "kazdy", "last",
                "zeszlego", "ubieglego", "nie", "not"}
# A month the day may belong to that is not computed here: named without its day, cut short or in Roman figures.
_OTHER_MONTH = re.compile(
    r" (?:(?:next|following) (?:month|year)|(?:przyszlego|nastepnego|kolejnego|zeszlego) miesiaca"
    r"|w (?:przyszlym|nastepnym) miesiacu|in (?:%s)|w (?:styczniu|lutym|marcu|kwietniu|maju|czerwcu|lipcu|sierpniu"
    r"|wrzesniu|pazdzierniku|listopadzie|grudniu)|jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|sty|lut|kwi|cze|lip|sie"
    r"|wrz|paz|lis|gru|ii|iii|iv|vi|vii|viii|ix|xi|xii) " % "|".join(_EN_MONTH))


def _is_month(word):
    return bool(re.fullmatch(_PL_MONTH_RE, word) or re.fullmatch(_EN_MONTH_RE, word))


def _next_day_of_month(base, day):
    """The first date with this day that is not before the meeting; a month without it is passed over."""
    year, month = base.year, base.month
    for _ in range(13):
        if day <= calendar.monthrange(year, month)[1]:
            found = datetime.date(year, month, day)
            if found >= base:
                return found
        year, month = (year + 1, 1) if month == 12 else (year, month + 1)
    return None


def _day_at(words, i):
    """(day, number of words, whether it is certain without a weekday, whether it is Polish) said at `i`, or None."""
    word = words[i]
    after = words[i + 1] if i + 1 < len(words) else ""
    before = words[i - 1] if i else ""
    beside_weekday = bool(re.fullmatch(_WEEKDAY_RE, before))
    match = re.fullmatch(r"(\d{1,2})(st|nd|rd|th|ego|go)", word)
    if match:
        return int(match.group(1)), 1, True, match.group(2).endswith("go")
    if re.fullmatch(r"\d{1,2}", word):
        if after in ("go", "ego"):
            return int(word), 2, True, True
        if beside_weekday and after not in ("am", "pm", "h", "o", "oclock", "rano", "osob", "people"):
            return int(word), 1, False, False
        # No clock shows 24 or more, so "do 28" is a day, unless it counts something ("do 30 osób").
        if int(word) > 23 and before in ("do", "na", "on", "by", "until", "till", "dnia") and (
                not after or after in _AFTER_A_DAY or after in _POLISH_AFTER_A_DAY):
            return int(word), 1, True, False
        return None
    if before in ("tysiace", "tysiecy", "thousand"):
        return None
    size = 2 if word in _TENS and ordinal_value([word, after]) else 1
    day = ordinal_value(words[i:i + size])
    if day is None:
        return None
    if word.endswith("ego"):
        return day, size, True, True
    if word.endswith(("y", "i")) and word not in _TENS[:2]:
        return (day, size, False, True) if beside_weekday else None
    if re.fullmatch(r"[a-z]+(?:st|nd|rd|th)|twenty|thirty", word):
        certain = size == 2 or before == "the"
        return (day, size, certain, False) if certain or beside_weekday else None
    return None


def _bare_days(text, base):
    """(dates, the text without the days it read, whether a day is left open)."""
    words = text.split()
    dates, is_open, kept = set(), False, []
    i = 0
    while i < len(words):
        said = None if _is_month(words[i]) else _day_at(words, i)
        if said is None or not 1 <= said[0] <= 31:
            # A year is passed over whole: "dwa tysiące dwudziestego siódmego".
            size = 2 if words[i] in _TENS and i and words[i - 1] in ("tysiace", "tysiecy", "thousand") else 1
            kept.extend(words[i:i + size])
            i += size
            continue
        day, size, certain, polish = said
        rest = words[i + size:]
        follows = rest[0] if rest else ""
        back = [w for w in kept if w not in ("the", "on", "dnia")]
        month_before = bool(back) and _is_month(back[-1])
        month_after = bool(rest) and (_is_month(follows) or (follows == "of" and len(rest) > 1 and _is_month(rest[1])))
        joined = follows in ("or", "lub", "albo", "i", "and", "to", "do") and any(_is_month(w) for w in rest[1:4])
        if month_before or month_after or joined:
            kept.extend(words[i:i + size])
            i += size
            continue
        if polish:
            counts = bool(_POLISH_COUNTED.fullmatch(follows)) and follows not in _POLISH_AFTER_A_DAY \
                and not re.fullmatch(_WEEKDAY_RE, follows) and follows not in ("przyszlego", "nastepnego")
        else:
            counts = bool(follows) and follows not in _AFTER_A_DAY and not re.fullmatch(_WEEKDAY_RE, follows)
        small = ("the", "on", "by", "na", "w", "we", "do", "dnia", "czyli")
        weekday = None
        k = len(kept) - 1
        while k >= 0 and kept[k] in small:
            k -= 1
        if k >= 0 and re.fullmatch(_WEEKDAY_RE, kept[k]):
            weekday = next(n % 7 for n, p in enumerate(_PL_WEEKDAY + _EN_WEEKDAY) if re.fullmatch(p, kept[k]))
        date = _next_day_of_month(base, day)
        if weekday is not None and date.weekday() == weekday:
            # The weekday and the number name one day, so the weekday has no nearest day of its own.
            if k and kept[k - 1] in _MOVES_A_DAY:
                is_open = True
            else:
                dates.add(date)
            del kept[k:]
            kept.append("_")
        elif counts or (weekday is None and not certain):
            kept.extend(words[i:i + size])
        elif weekday is not None or (k >= 0 and kept[k] in _MOVES_A_DAY):
            is_open = True
            del kept[k:]
            kept.append("_")
        else:
            dates.add(date)
            kept.append("_")
        i += size
    if dates and (_OTHER_MONTH.search(text) or (
            re.search(r" (this month|tego miesiaca) ", text) and any(d.month != base.month for d in dates))):
        is_open = True
    return dates, " " + " ".join(kept) + " ", is_open


_WHICH = r"(?:(?:the|this|next|coming|following) )*"


def _weeks_from(text, base):
    """"A week from Friday" is the Friday after the coming one. (dates, the text without these words, whether another
    number of weeks is left)."""
    dates = set()

    def read(match):
        shift = 14 if match.group(1) == "two" else 7
        said = match.group(2)
        if said in ("today", "tomorrow"):
            dates.add(base + datetime.timedelta(days=shift + (1 if said == "tomorrow" else 0)))
            return " _ "
        first = _next_weekday(base, _EN_WEEKDAY.index(said))
        dates.add(first + datetime.timedelta(days=shift))
        # "For a week from Friday" may also be how long it takes, and on a Friday "Friday" may be today.
        if re.search(r" for $", text[:match.start() + 1]):
            dates.add(first)
        if first == base + datetime.timedelta(days=7):
            dates.add(base + datetime.timedelta(days=shift))
        return " _ "

    rest = re.sub(r" (a|one|two) weeks? from (%s|today|tomorrow) " % "|".join(_EN_WEEKDAY), read, text)
    # "Three weeks from Friday" and "a week from this Friday" are not computed, as in the app.
    uncounted = r" weeks? from %s(?:%s|today|tomorrow) " % (_WHICH, "|".join(_EN_WEEKDAY))
    return dates, rest, bool(re.search(uncounted, rest))


def in_context(phrase, text):
    """The phrase with the words of the text that change its weekday: "Thursday" out of "Thursday the 28th" and
    "Friday" out of "a week from Friday". The phrase as it is when the text does not hold it."""
    said = fold(phrase)
    is_day = re.match(r"%s(?:%s)\b" % (_WHICH, "|".join(_EN_WEEKDAY)), said)
    before = r"(?:(?:for )?\w+ weeks? from %s)?" % _WHICH if is_day else ""
    days = (w for w in ORDINALS if not w.endswith(("a", "ej", "e")))
    ordinal = r"(?:%s|\d{1,2}(?:st|nd|rd|th|go|ego))" % "|".join(days)
    after = r"(?: (?:(?:the|on|na|do|czyli) )*(?:(?:%s) )?%s\b(?: (?:of )?(?:%s|%s))?)?" % (
        "|".join(_TENS), ordinal, _PL_MONTH_RE, _EN_MONTH_RE) if re.search(r"\b(?:%s)$" % _WEEKDAY_RE, said) else ""
    match = re.search(r"(?<!\S)%s%s(?!\S)%s" % (before, re.escape(said), after), fold(text)) if said else None
    return match.group(0) if match else phrase


def resolve(phrase, base):
    return read(phrase, base)[0]


def read(phrase, base):
    """(the dates the phrase can mean, whether it names a day the code cannot place)."""
    text = " " + fold(phrase) + " "
    text = re.sub(r" of (?=%s )" % _EN_MONTH_RE, " ", re.sub(r"(?<= )%s the (?=\S)" % _EN_MONTH_RE, r"\1 ", text))
    out, text, is_counted = _weeks_from(text, base)
    days, text, is_open = _bare_days(text, base)
    is_open = is_open or is_counted
    out |= days

    def day(n):
        out.add(base + datetime.timedelta(days=n))

    if re.search(r" (pojutrze|day after tomorrow) ", text):
        day(2)
    elif re.search(r" (jutro|jutra|jutrze|tomorrow) ", text):
        day(1)
    if re.search(r" (dzis|dzisiaj|dzisiejsz\w*|wieczorem|today|tonight|end of (the )?day|eod|this evening) ", text):
        day(0)
    if re.search(r" (za tydzien|in a week|a week from now|in one week) ", text):
        day(7)
    if re.search(r" (za dwa tygodnie|in two weeks|in 2 weeks|za 2 tygodnie) ", text):
        day(14)
    if re.search(r" (do )?konc\w* (tego )?tygodnia | end of (the |this )?week ", text):
        friday = base + datetime.timedelta(days=(4 - base.weekday()) % 7)
        out.add(friday)
        out.add(friday + datetime.timedelta(days=2))
    if re.search(r" (do )?konc\w* (tego )?miesiaca | end of (the |this )?month ", text):
        out.add(datetime.date(base.year, base.month, calendar.monthrange(base.year, base.month)[1]))

    for weeks, words in ((1, r"za tydzien|in a week|in one week|a week from now"),
                         (2, r"za dwa tygodnie|za 2 tygodnie|in two weeks|in 2 weeks|two weeks from now")):
        for index, pattern in enumerate(_PL_WEEKDAY + _EN_WEEKDAY):
            if re.search(r" (?:%s) (?:\w+ )?(?:%s) " % (words, pattern), text):
                later = base + datetime.timedelta(days=7 * weeks)
                out.add(later + datetime.timedelta(days=(index % 7) - later.weekday()))

    for index, pattern in enumerate(_PL_WEEKDAY + _EN_WEEKDAY):
        weekday = index % 7
        for match in re.finditer(r" (?:(%s) )?(?:\w+ )?(%s) " % (_NEXT, pattern), text):
            first = _next_weekday(base, weekday)
            out.add(first)
            if match.group(1) or re.search(r"(w przyszlym tygodniu|next week)", text):
                out.add(first + datetime.timedelta(days=7))

    # 3 grudnia / trzeciego grudnia / 3.12 / December 1st / 1 December / December first
    for match in re.finditer(r" (\d{1,2}) " + _PL_MONTH_RE + " ", text):
        d = _year_for(_month_index(match.group(2)), int(match.group(1)), base)
        if d:
            out.add(d)
    words = text.split()
    for i, w in enumerate(words):
        if _month_index(w) and (re.fullmatch(_PL_MONTH_RE, w) or re.fullmatch(_EN_MONTH_RE, w)):
            month = _month_index(w)
            candidates = []
            for size in (2, 1):
                before = words[max(0, i - size):i]
                if len(before) == size:
                    candidates.append(ordinal_value(before))
                after = words[i + 1:i + 1 + size]
                if len(after) == size:
                    candidates.append(ordinal_value(after))
            if i + 1 < len(words):
                m = re.fullmatch(r"(\d{1,2})(st|nd|rd|th)?", words[i + 1])
                if m:
                    candidates.append(int(m.group(1)))
            if i > 0:
                m = re.fullmatch(r"(\d{1,2})(st|nd|rd|th)?", words[i - 1])
                if m:
                    candidates.append(int(m.group(1)))
            for n in candidates:
                if n:
                    d = _year_for(month, n, base)
                    if d:
                        out.add(d)
                        break
    for match in re.finditer(r" (\d{1,2})\.(\d{1,2})(?:\.(\d{4}))? ", text):
        try:
            month, n = int(match.group(2)), int(match.group(1))
            d = datetime.date(int(match.group(3)), month, n) if match.group(3) else _year_for(month, n, base)
        except ValueError:
            d = None
        if d:
            out.add(d)
    for match in re.finditer(r" (\d{4})-(\d{2})-(\d{2}) ", text):
        try:
            out.add(datetime.date(int(match.group(1)), int(match.group(2)), int(match.group(3))))
        except ValueError:
            pass
    return (set() if is_open else out), is_open
