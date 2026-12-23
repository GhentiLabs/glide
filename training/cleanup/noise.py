"""Written text -> what a recognizer hears when someone says it, by rule, so the written text is the exact target.

What the first version of this data got wrong, and today's model with it: every correction had a cue ("no wait"), the word
taken back was a random capitalised one, and fillers nearly always sat between commas. So here most restarts have no cue,
the word taken back is one the speaker could have meant, and half the fillers have no punctuation at all.

    python training/cleanup/noise.py            # selftest
    python training/cleanup/noise.py "Send the file to Sarah by 5 today."
"""

import random
import re
import sys

from num2words import num2words

FILLERS = ["um"] * 8 + ["uh"] * 8 + ["er", "er", "ah", "hmm"] + ["like"] * 6 + ["you know"] * 4 + ["I mean"] * 3 + ["um like", "like you know", "uh um"]
CUES = ["no wait", "no", "wait no", "sorry", "no sorry", "actually", "actually no", "I mean", "or rather", "scratch that", "make that", "hmm no"]
SENTENCE_CUES = ["no wait", "actually no", "scratch that", "never mind", "wait", "sorry"]
# Words that carry no meaning alone, so a restart usually goes back to one: "to Tom to Sarah".
FUNCTION = set("""the a an to at on in for with from by of into about after before my your his her our their this that these those
    i you we they he she it i'll we'll you'll they'll i'm we're they're it's i'd we'd let's is are was were be will would can could
    should must have has had do does did don't didn't can't and or but if when where what how who than as no not""".split())
# A word is only ever mistaken for one from its own row.
CLASSES = [set(row.split()) for row in """monday tuesday wednesday thursday friday saturday sunday tomorrow tonight
january february march april june july august september october november december
one two three four five six seven eight nine ten eleven twelve fifteen twenty thirty forty fifty sixty hundred
morning afternoon evening night week month year weekend hour minute
first second third fourth last next previous
brother sister mother father son daughter wife husband cousin friend boss manager neighbour colleague teacher doctor nurse client customer
kitchen bedroom bathroom garage office hallway basement garden room floor door window wall table chair desk shelf
red blue green yellow black white grey orange purple brown
left right top bottom front back inside outside up down
bread milk cheese butter eggs rice pasta soup salad coffee tea water sugar salt flour chicken fish
car bus train bike plane ferry truck taxi
email message letter report document file folder invoice contract form list note page chapter draft slide deck spreadsheet
phone laptop tablet screen keyboard printer camera server browser app website database
button menu header footer sidebar field label icon link tab
bug test function class method variable branch commit build release version feature module package
send email call text write show give bring tell ask
buy order sell return rent borrow
open close start stop finish cancel move change update delete remove add create
went came left stayed called wrote sent bought sold told asked said
big small long short old new fast slow cheap expensive easy hard early late better worse
school hospital library station airport hotel restaurant bakery museum church park beach bank store market
john sarah tom anna james maria david laura peter emma paul julia mark nina daniel sophie simon clara oscar ingrid""".splitlines()]
NAMES = CLASSES[-1]
OPENINGS = """I was going to|I think we should|I was thinking|I wanted to|I need to|I'm trying to|I don't know if|I just|we need to|we were|we should
we could maybe|we have a|the problem is|the thing is|the reason is|the main|the first|the other|the best way is|there's a|there are some|it would be
it's a|it was|if we|if you|when I|when you|what if we|what I want is|can you|could you|do you|did you|is there|are you|how do I|how can we|why is the
where is the|this is|that's the|so the|so we|maybe we|you could|you should|he said|she was|they were|they want|let me|one of the
the last time|as far as I|in the|for the|with the|after the""".replace("\n", "|").split("|")
# Where a new clause starts mid-sentence, so an abandoned one can sit in front of it.
CLAUSE = {"but", "because", "so", "and"}
# What a broken-off opening can run into and still read as one sentence, by its last word.
STARTS = set("""i i'm i'll i've i'd we we're we'll we've you you're you'll he he's she she's they they're it it's there there's""".split())
ARTICLES = {"the", "a", "an", "my", "your", "our", "his", "her", "their", "this", "that", "these", "those", "some"}
ASKS = set("what what's how why where who which can could do does did is are was were would will should have has".split())
TAKES_CLAUSE = {"is", "if", "think", "thinking", "said", "say", "when", "because", "so", "that", "know", "time", "and", "but", "as", "what", "how", "why", "where", "maybe"}
TAKES_NOUN = {"was", "were", "are", "be", "to", "in", "for", "with", "of", "after", "at", "on", "by", "from", "about", "it's", "that's", "there's", "have", "need", "want", "all"}
PREPOSITIONS = {"at", "to", "for", "with", "from", "on", "in", "by", "about", "near", "before", "after"}
LINKS = PREPOSITIONS | set("of up down into onto over under out off between behind around through across along".split())  # "the piano up the stairs" is one phrase
# After these an article can't come next, so "we should the" is plainly given up; after any other function word it can.
DANGLING = set("his their i we they he she can could should would will must can't don't didn't i'll we'll i'm we're they're i'd we'd let's".split())
# Small words said one for another, where the two never stand side by side: "it was is ready", "put a the lid on".
SLIPS = [{"the", "a", "my", "your", "our"}, {"is", "was", "are", "were"}, {"can", "could", "will", "would", "should"}, {"we", "they", "he", "she"}]
JOINS = {"and", "or", "but", "not", "no", "as", "than"}  # said again they add: "and wash and dry" takes nothing back
VERBS = """add bring build check clean close copy cut explain find fold list lock make move open pack paint print read remove rinse save scan
send sign sort stack test turn update use wash write""".split()
NEGATIVE = {"never", "nothing", "nobody", "none"}
LISTED = re.compile(r" ((?:the|my|your|our|his|her|their|two|three|four|some) (?:[a-z]+ )?[a-z]{3,})\.$")  # a thing at the end of a sentence
DOUBLES = {"had", "that", "very", "really", "no", "bye", "so", "much", "many", "knock", "again", "ha"}


def say_number(tok: str) -> str:
    m = re.fullmatch(r"(\$?)(\d+(?:\.\d+)?)(%?)([.,!?]?)", tok)
    if clock := re.fullmatch(r"(\d{1,2}):([1-5]\d)([.,!?]?)", tok):
        return f"{num2words(int(clock[1]))} {num2words(int(clock[2]))}".replace("-", " ") + clock[3]
    if not m:
        return tok
    dollar, n, pct, p = m.groups()
    if "." in n:
        a, b = n.split(".")
        said = f"{num2words(int(a))} point {' '.join(num2words(int(d)) for d in b)}"
    else:
        year = len(n) == 4 and 1900 <= int(n) <= 2099 and not dollar
        said = num2words(int(n), to="year") if year else num2words(int(n))
    return said.replace("-", " ").replace(",", "") + (" dollars" if dollar else "") + (" percent" if pct else "") + p


def usable(sentence: str) -> bool:
    """False for a target that itself holds what cleanup removes: a hesitation, a filler set off by commas, a doubled word."""
    s = sentence.lower()
    if re.search(r"\b(u+h+m*|u+m+|erm?|h+m+)\b|(^|[,.] )(you know|like|i mean),|, (you know|like|i mean)[,.]"
                 r"|\blike (really|super|so|very|totally|pretty)\b|(^|[.?!] )like (i|it|it's|let's|we|he|she|they)\b|\b(to|both|of|the|a) like [a-z]", s):
        return False
    return all(a in DOUBLES for a in re.findall(r"\b([a-z']+),? \1\b", s))


def tricky(sentence: str) -> bool:
    """Good text that looks like something to clean: real uses of "like" and the cue words, doubled words, parallel phrases."""
    s = sentence.lower()
    return bool(re.search(r"\b(like|you know|i mean|actually|sorry|rather|wait|no)\b|\b(\w+),? \2\b|\b(\w+) \w+(,| or| and| then)+ \3 \w+", s))


def bare(w: str) -> str:
    return w.lower().strip(".,!?;:\"'()")


def alternative(w: str, rng: random.Random, names: set[str] = frozenset(), alike: dict[str, list[str]] = {}) -> str | None:
    """A word the speaker could have said by mistake for `w`, written like it: one of its kind, or one in `alike` that starts the same."""
    b = bare(w)
    row = next((c for c in CLASSES if b in c), None) or (NAMES if w[:1].isupper() and b in names else None)
    if row is None and len(b) >= 5 and b not in names:
        row = {x for x in alike.get(b[:3], []) if not x.startswith(b) and not b.startswith(x)}
    wrong = rng.choice(sorted(row - {b})) if row and row - {b} else None
    if wrong is None:
        return None
    return wrong.capitalize() if w[:1].isupper() else wrong


def decapitalize(w: str, names: set[str]) -> str:
    return w if w == "I" or w.startswith("I'") or bare(w) in names or w[1:2].isupper() else w[:1].lower() + w[1:]


def take_back(words: list[str], rng: random.Random, names: set[str], cue: bool, alike: dict[str, list[str]] = {}) -> bool:
    """Says a wrong word first, usually backing up to the function words before it: "to Tom to Sarah". True if it could."""
    spots = [(i, a) for i, w in enumerate(words) if (i or not w[:1].isupper()) and (a := alternative(w, rng, names, alike))]
    if not spots:
        return False
    i, wrong = rng.choice(spots)
    k = 0
    while k < 3 and i - k > 0 and bare(words[i - k - 1]) in FUNCTION - (set() if cue else JOINS) and words[i - k - 1][-1].isalpha():
        k += 1
    back = rng.randint(1, k) if k else 0
    lead = words[i - back:i]
    late = words[i + 1:i + 1 + rng.choice([0, 0, 1, 1, 2])]  # often noticed a word or two later: "the bus leaves the train leaves at ten"
    if cue or i + 1 + len(late) >= len(words) or not all(w[-1].isalnum() and bare(w) not in JOINS | LINKS for w in words[i:i + 1] + late):
        late = []
    if k == 0 and not cue and not late:  # "the kitchen bedroom" alone reads as one phrase; "the kitchen is bedroom is cold" doesn't
        return False
    if k and not cue and not late and len(wrong) >= 4 and rng.random() < 0.25:
        wrong = wrong[:rng.randint(1, 2)]  # stopped inside the wrong word: "to Sa to Tom"
    said = lead + [wrong] + late
    if cue:
        said[-1] += rng.choice(["", ","])
        said += (rng.choice(CUES) + rng.choice(["", ","])).split()
        again = lead if rng.random() < 0.6 else []
        if i - back == 0 and said[0][:1].isupper() and again:
            again = [decapitalize(again[0], names)] + again[1:]
        words[i - back:i] = said + again
    else:
        said[-1] += rng.choice(["", "", "", ","])
        if i - back == 0:
            words[0] = decapitalize(words[0], names)
        words[i - back:i - back] = said
    return True


def slip(words: list[str], rng: random.Random):
    """A wrong small word right before the right one, or a "no" before the word that says it better: "the gate is no never locked"."""
    spots = [(i, row - {w}) for i, w in enumerate(words) if i and w.isalpha() and words[i - 1][-1].isalnum() for row in SLIPS if w in row]
    # Rarer in text than the small words, so they get more of the turns.
    spots += [(i, {"no"}) for i, w in enumerate(words) if i and bare(w) in NEGATIVE and words[i - 1][-1].isalnum() and bare(words[i - 1]) != "no"] * 4
    if spots:
        i, wrong = rng.choice(spots)
        words.insert(i, rng.choice(sorted(wrong)) + rng.choice(["", "", ","]))


def carries_on(fragment: list[str], first: str) -> bool:
    """Whether a sentence starting with `first` could be the rest of `fragment`: "we should" + "start with". Then nobody can hear that
    it was given up, and a target without it teaches the model to drop words that were meant."""
    last = bare(fragment[-1])
    if last == first or any({last, first} <= row for row in SLIPS):
        return True  # "a look at the a map" is one wrong word, not a dropped sentence
    if first in ARTICLES:
        return last in TAKES_CLAUSE | TAKES_NOUN | FUNCTION - DANGLING
    if first in STARTS or bare(fragment[0]) == first:
        return last in TAKES_CLAUSE
    if first in ASKS:
        return last in TAKES_CLAUSE | {"i", "we", "you", "he", "she", "they", "it", "this"}
    return True  # a verb or a noun can follow nearly anything


def abandon(words: list[str], rng: random.Random, names: set[str], openings: dict[str, list[str]], cue: bool):
    """Starts another sentence, drops it and says this one: "I was going to I decided to stay home"."""
    at = 0
    clauses = [i + 1 for i, w in enumerate(words[:-3]) if w.lower() in CLAUSE and i > 2]
    # Or in the middle of one, from a word people go back to: "make sure the kitchen should the whole house is clean".
    middle = [i for i, w in enumerate(words[:-2]) if i > 1 and words[i - 1][-1].isalnum() and w in STARTS | ARTICLES and w in openings]
    if clauses and rng.random() < 0.25:
        at = rng.choice(clauses)
    elif middle and rng.random() < 0.25:
        at = rng.choice(middle)
    same = openings.get(bare(words[at]), [])
    tries = [(rng.choice(same) if same and (at in middle or rng.random() < 0.4) else rng.choice(OPENINGS)).split() for _ in range(6)]
    fragment = next((f for f in tries if f != words[at:at + len(f)] and (cue or not carries_on(f, bare(words[at])))), None)
    if not fragment:
        return
    fragment[0] = decapitalize(fragment[0], names) if at else fragment[0][:1].upper() + fragment[0][1:]
    fragment[-1] += rng.choice(["", "", "", "", "", ",", ",", ",", "...", " -", "."])
    if cue:
        fragment += (rng.choice(SENTENCE_CUES) + rng.choice(["", ","])).split()
    if fragment[-1][-1] != ".":
        words[at] = decapitalize(words[at], names)
    words[at:at] = fragment


def parallel(text: str, rng: random.Random, names: set[str]) -> str | None:
    """Something meant that is shaped like a restart: two sentences that open alike as one ("He came, he ate"), a choice ("is it on
    Monday or is it on Tuesday?"), or a list that repeats its preposition ("to Tom, to Anna and to Sarah")."""
    parts = re.split(r"(?<=[.!?]) ", text)
    for i, (a, b) in enumerate(zip(parts, parts[1:])):
        if a[-1] in ".?" and (a[-1] == ".") == (b[-1] != "?") and a.split()[0].lower() == b.split()[0].lower() and len(a.split()) <= 10 and len(b.split()) <= 12:
            first, _, rest = b.partition(" ")
            joint = f", {rng.choice(['', '', 'and ', 'but '])}" if a[-1] == "." else rng.choice([" or ", ", or "])
            return " ".join(parts[:i] + [f"{a[:-1]}{joint}{decapitalize(first, names)} {rest}"] + parts[i + 2:])
    if (m := re.fullmatch(r"((Is|Was) (?:it|(?:the|this|that|my|your|our) .+?) )(\w+) (\w+)\?", text)) and m[3] in PREPOSITIONS:
        if other := alternative(m[4], rng, names):
            return f"{m[1]}{m[3]} {m[4]}{rng.choice(['', ','])} or {m[2].lower()} it {m[3]} {other}?"
    words = text.split()
    spots = [i for i, w in enumerate(words) if i and w[-1].isalnum() and bare(words[i - 1]) in PREPOSITIONS and alternative(w, rng, names)]
    if not spots:
        return None
    i = rng.choice(spots)
    items = list(dict.fromkeys([words[i]] + [alternative(words[i], rng, names) for _ in range(rng.choice([1, 2, 2, 3]))]))
    if len(items) < 2:
        return None
    items = [f"{words[i - 1]} {x}" for x in items]
    items[1:] = [x[:1].lower() + x[1:] for x in items[1:]]
    joint = rng.choice([" and ", " or ", ", and ", ", "] if len(items) > 2 else [" and ", " or "])
    return " ".join(words[:i - 1] + [", ".join(items[:-1]) + joint + items[-1]] + words[i + 1:])


def either(a: str, b: str, rng: random.Random, names: set[str]) -> str:
    """Two questions asked as one choice, where both halves are meant: "Is there a map or do we follow the river?"."""
    first, _, rest = b.partition(" ")
    return f"{a[:-1]}{rng.choice(['', '', ','])} or {decapitalize(first, names)} {rest}"


def lookalike(text: str, rng: random.Random, names: set[str], nouns: list[str]) -> tuple[str, str] | None:
    """(heard, meant) for something meant that sounds taken back: a list said without its commas ("bring the tent the stove two lamps"),
    two alike things with a small word between ("the trail by the train"), "And wash and dry the towels", "What it is is a clock", "on
    Tuesday, not Thursday", or two sentences in one breath."""
    *before, last = re.split(r"(?<=[.!?]) ", text)
    words = last.split()
    ways = []  # of the last sentence
    if (m := LISTED.search(last)) and nouns:
        items = list(dict.fromkeys([m[1], *rng.sample(nouns, min(len(nouns), rng.choice([2, 2, 3, 4])))]))
        if len(items) > 2:
            joint = rng.choice([", ", ", and ", " and "])
            lead = last[:m.start(1)]
            ways += [(lead + " ".join(items[:-1]) + joint.replace(",", "") + items[-1] + ".", lead + ", ".join(items[:-1]) + joint + items[-1] + ".")] * 4
    things = {n.split()[-1] for n in nouns}
    spots = [(i, row) for i, w in enumerate(words) if i and bare(words[i - 1]) in ARTICLES - {"a", "an"} and w in things
             and (row := sorted(t for t in things if t[:3] == w[:3] and t != w))]
    if spots:
        i, row = rng.choice(spots)
        between = rng.choice(["and", "or", *sorted(LINKS - {bare(words[i - 2]) if i > 1 else ""})])
        ways.append((" ".join(words[:i] + [rng.choice(row), between, words[i - 1].lower()] + words[i:]),) * 2)
    if last[-1] == "." and (other := alternative(words[-1], rng, names)):
        ways += [(f"{last[:-1]}, not {other}.",) * 2] * 2
    if words[0].lower() in VERBS:
        other = rng.choice([v for v in VERBS if v != words[0].lower()])
        first = f"And {other}" if rng.random() < 0.6 else other.capitalize()
        ways.append((" ".join([first, "and", words[0].lower()] + words[1:]),) * 2)
    if m := re.fullmatch(r"(It|This|That) is ((?:a|an|the|my|our) .+\.)", last):
        ways.append((f"What {m[1].lower()} is is {m[2]}",) * 2)
    first, _, rest = last.partition(" ")
    joined = before and rest and before[-1][-1] == last[-1] == "." and len(before[-1].split()) + len(words) <= 30 and first.lower() not in JOINS | {"so"}
    if joined and (not ways or rng.random() < 0.2):
        return (" ".join([*before[:-1], f"{before[-1][:-1]} and {decapitalize(first, names)} {rest}"]),) * 2
    return tuple(" ".join([*before, x]) for x in rng.choice(ways)) if ways else None


def stutter(words: list[str], rng: random.Random, names: set[str]):
    """Breaks off inside a word and says it again, often from a few words back: "on the t on the table"."""
    spots = [i for i, w in enumerate(words) if len(bare(w)) >= 4 and bare(w).isalpha()]
    if not spots:
        return
    i = rng.choice(spots)
    back = rng.choice([0, 1, 1, 2, 2, 3])
    while back and (back > i or not all(w[-1].isalnum() for w in words[i - back:i])):
        back -= 1
    most = max(3, len(bare(words[i])) - 2)  # "the rehear the rehearsal": people also stop near the end of a long word
    cut = words[i][:rng.choice([1, 1, 2, 2, 3, rng.randint(3, most)])] + rng.choice(["", "", "", "-", "-", ",", "..."])
    said = words[i - back:i] + [cut]
    if i - back == 0:
        words[0] = decapitalize(words[0], names)
    words[i - back:i - back] = said


def pause(words: list[str], rng: random.Random):
    """A pause for thought that the recognizer took for the end of a sentence: "We can meet. At the station"."""
    spots = [i for i in range(3, len(words) - 1) if bare(words[i]) in FUNCTION and words[i - 1][-1].isalnum()]
    if spots:
        i = rng.choice(spots)
        words[i - 1] += rng.choice([".", ".", ".", "?", "..."])
        if rng.random() < 0.8:
            words[i] = words[i][:1].upper() + words[i][1:]


def opening(sentence: str, rng: random.Random) -> str | None:
    """The first few words of a sentence, cut where someone might give up: after a function word."""
    w = sentence.split()[:7]
    cuts = [n for n in range(2, len(w)) if bare(w[n - 1]) in FUNCTION and all(x[-1].isalnum() for x in w[:n])]
    return " ".join(w[:rng.choice(cuts)]) if cuts else None


def spoken(clean: str, rng: random.Random, names: set[str] = frozenset(), openings: dict[str, list[str]] = {}, alike: dict[str, list[str]] = {}) -> str:
    """`clean` as a recognizer might give it back. About one in four has nothing to remove, only format to fix."""
    text = clean.replace("&", "and")
    if rng.random() < 0.7:
        text = " ".join(say_number(t) for t in text.split())
    sents = [s.split() for s in re.split(r"(?<=[.!?])\s+", text)]
    if rng.random() < 0.85:
        for words in sents:
            r = rng.random()
            if r < 0.22:
                take_back(words, rng, names, False, alike) or abandon(words, rng, names, openings, cue=False)
            elif r < 0.40:
                abandon(words, rng, names, openings, cue=False)
            elif r < 0.52:
                take_back(words, rng, names, True, alike)
            elif r < 0.55:
                abandon(words, rng, names, openings, cue=True)
            if rng.random() < 0.15:
                stutter(words, rng, names)
            if rng.random() < 0.05:
                slip(words, rng)
            if rng.random() < 0.10:
                pause(words, rng)
        fill, repeat = rng.choice([0, 0.04, 0.08, 0.15]), rng.choice([0, 0.02, 0.06])
        commas = rng.choice(["none", "none", "after", "both"])
        for n, words in enumerate(sents):
            out: list[str] = []
            for i, w in enumerate(words):
                if rng.random() < fill * (2 if i == 0 else 1):
                    f = rng.choice(FILLERS) + ("," if commas != "none" else "")
                    if i == 0:
                        f, w = f[:1].upper() + f[1:], decapitalize(w, names)
                    elif commas == "both" and out[-1][-1].isalnum():
                        out[-1] += ","
                    out.append(f)
                if rng.random() < repeat and w[-1].isalpha():
                    phrase = [w] if rng.random() < 0.6 else words[i:i + rng.choice([2, 3])]
                    if all(x[-1].isalpha() for x in phrase) and all(bare(x) not in DOUBLES for x in phrase):
                        # Said twice, now and then three times; the copy that follows is the sentence's own.
                        out += phrase * (2 if rng.random() < 0.1 else 1)
                        w = decapitalize(w, names) if i == 0 else w
                out.append(w)
            sents[n] = out
        for a, b in zip(sents, sents[1:]):  # a full stop the recognizer missed: the first half is meant, not taken back
            if a[-1][-1] in ".?" and rng.random() < 0.08:
                a[-1], b[0] = a[-1][:-1], decapitalize(b[0], names)
    text = " ".join(" ".join(s) for s in sents)
    style = rng.random()
    if style < 0.25:  # a recognizer with no punctuation or casing at all
        text = re.sub(r"[.,!?;:]+(?=\s|$)", "", text).lower()
    elif style < 0.45:
        text = re.sub(r"[.!?]$", "", text)
    elif style < 0.6:
        text = re.sub(r",(?= )", "", text)
    return text


def selftest():
    assert say_number("3.5") == "three point five"
    assert say_number("2026,") == "twenty twenty six,"
    assert say_number("40%") == "forty percent" and say_number("$40.") == "forty dollars."
    assert say_number("9:30") == "nine thirty" and say_number("v2") == "v2"
    assert usable("She had had enough of tools like hammers.") and not usable("It was, you know, fine.")
    assert not usable("Take the the bus.") and not usable("Um, yes.") and usable("I like that, you know that.")
    assert tricky("It tastes like tea.") and tricky("To Rome or to Pisa.") and not tricky("Close the door.")
    clean, sentence = "Send the file to Sarah by 5 today.", "send the file to sarah by"
    seen = {"swap": 0, "fragment": 0, "same": 0}
    for seed in range(800):
        s = spoken(clean, random.Random(seed), {"sarah"}, {"send": ["Send the"]})
        low = re.sub(r"[^a-z0-9 ]", "", s.lower())
        assert "sarah" in low and "today" in low, s  # the right words always survive
        seen["swap"] += bool(re.search(r"\bto (?!sarah)\w+ to sarah", low))
        seen["fragment"] += low.endswith(("5 today", "five today")) and sentence in low and not low.startswith(("send", "um", "uh"))
        seen["same"] += low.replace("five", "5") == "send the file to sarah by 5 today"
    assert all(n >= 15 for n in seen.values()), seen
    # One word given up on reads as part of the sentence ("treaties and my agreements"), which would teach dropping real words.
    assert all(len(o.split()) > 1 for o in OPENINGS)
    assert usable("Do you like pizza? I'd like to know.") and usable("It looks like the sort of thing we like.")
    assert not usable("Like I said it early.") and not usable("We had to like jump in.")
    assert carries_on("we should".split(), "start") and carries_on("the thing is".split(), "we") and carries_on("I think".split(), "we")
    assert not carries_on("we should".split(), "the") and not carries_on("I was going to".split(), "i") and not carries_on("write a".split(), "write")
    for seed in range(200):
        words = "Start with the easy questions.".split()
        abandon(words, random.Random(seed), set(), {}, cue=False)
        assert " ".join(words) == "Start with the easy questions.", words
    cuts = set()
    for seed in range(300):
        words = "Put it on the table.".split()
        stutter(words, random.Random(seed), set())
        assert words[-1] == "table." and len(words) > 5, words
        cuts.add(" ".join(words))
    assert {"Put it on the t on the table.", "Put it on the ta- the table."} <= cuts, cuts
    cuts = set()
    for seed in range(300):
        words = "Check the rehearsal.".split()
        stutter(words, random.Random(seed), set())
        cuts.add(" ".join(words))
    assert "Check the rehear the rehearsal." in cuts and not any("rehearsa " in c for c in cuts), cuts
    made = {parallel("Send it to Tom today.", random.Random(s), {"tom"} | NAMES) for s in range(40)} - {None}
    assert len(made) > 10 and all(re.fullmatch(r"Send it to Tom((, | and | or |, and )to [A-Z][a-z]+)+ today\.", m) for m in made), made
    assert parallel("He ran home. He ate.", random.Random(0), set()) in {f"He ran home, {j}he ate." for j in ("", "and ", "but ")}
    assert parallel("Is it open? Is it far?", random.Random(0), set()) in ("Is it open or is it far?", "Is it open, or is it far?")
    assert re.fullmatch(r"Is the party on Friday,? or is it on \w+\?", parallel("Is the party on Friday?", random.Random(0), set()))
    words = "We can meet at the station.".split()
    pause(words, random.Random(1))
    assert re.sub(r"[.?]", "", " ".join(words)).lower() == "we can meet at the station" and " ".join(words[:-1]).count("."), words
    assert carries_on("the kitchen in".split(), "the") and carries_on("a look at the".split(), "a") and not carries_on("the kitchen should".split(), "the")
    middles = set()
    for seed in range(400):
        words = "Please make sure the whole house is clean.".split()
        abandon(words, random.Random(seed), set(), {"the": ["The kitchen should", "The kitchen in"]}, cue=False)
        middles.add(" ".join(words))
    assert "Please make sure the kitchen should the whole house is clean." in middles, middles
    assert not any("kitchen in" in m for m in middles), middles
    words = "The soup is ready.".split()
    slip(words, random.Random(0))
    assert re.fullmatch(r"The soup (was|are|were),? is ready\.", " ".join(words)), words
    slips = set()
    for seed in range(40):
        words = "The gate is never locked.".split()
        slip(words, random.Random(seed))
        slips.add(" ".join(words))
    assert "The gate is no never locked." in slips, slips
    assert alternative("concrete", random.Random(0), alike={"con": ["concrete", "concretes", "concert"]}) == "concert"
    assert either("Is it far?", "Do we need a map?", random.Random(0), set()) in ("Is it far or do we need a map?", "Is it far, or do we need a map?")
    late = set()
    for seed in range(200):
        words = "The train leaves at ten.".split()
        take_back(words, random.Random(seed), set(), cue=False)
        late.add(" ".join(words))
    assert any(re.match(r"The \w{1,2},? the train", w) for w in late), late
    assert "The bus leaves the train leaves at ten." in late and all(w.endswith("the train leaves at ten.") or w.startswith("The train leaves at") for w in late), late
    for seed in range(200):
        words = "Buy eggs and milk today.".split()
        take_back(words, random.Random(seed), set(), cue=False)
        assert not re.search(r"\band \w+ and milk", " ".join(words)), words
    for seed in range(200):
        words = "We got the garage up the stairs today.".split()
        take_back(words, random.Random(seed), set(), cue=False)
        assert " ".join(words).count(" up") == 1, words
    nouns = ["the stove", "two lamps", "the blue map", "the trail", "the train"]
    seen_ways = [{lookalike(t, random.Random(seed), set(), nouns) for seed in range(200)} - {None} for t in
                 ("Please bring the tent.", "The train leaves at ten.", "Fold the towels.", "It is a very old clock.", "The shop is shut. We left early.")]
    assert any(h.startswith("Please bring the tent ") and "," not in h and m.replace(",", "") == h and "," in m for h, m in seen_ways[0]), seen_ways[0]
    assert ("The trail by the train leaves at ten.",) * 2 in seen_ways[1], seen_ways[1]
    assert any(h == m and re.fullmatch(r"And \w+ and fold the towels\.", h) for h, m in seen_ways[2])
    assert ("What it is is a very old clock.",) * 2 in seen_ways[3], seen_ways[3]
    assert ("The shop is shut and we left early.",) * 2 in seen_ways[4]
    assert ("We meet on Monday, not Tuesday.",) * 2 in {lookalike("We meet on Monday.", random.Random(seed), set(), nouns) for seed in range(60)}
    assert lookalike("The shop is shut. Yes.", random.Random(0), set(), nouns) is None
    # The last take is always the right one, whatever was taken back.
    for seed in range(200):
        words = "The meeting is on Monday.".split()
        assert take_back(words, random.Random(seed), set(), cue=False) and words[-1] == "Monday.", words
    print("noise ok", seen)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        for seed in range(12):
            print(spoken(sys.argv[1], random.Random(seed)))
    else:
        selftest()
