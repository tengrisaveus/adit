#!/usr/bin/env python3
"""Selected word in Safari -> Apple Dictionary -> Anki note.

The selection is read from Safari's front tab by running safari-selection.js
through Apple Events (osascript). That works on every site, unlike the
Shortcuts "Run JavaScript on Active Safari Tab" action, which fails on pages
that forbid eval (YouTube, Reddit, ...). If stdin already carries
"word\x1fsentence[\x1furl\x1ftitle\x1fproblem]" from that action, it is used
as is. Everything is printed on stdout so the Shortcut can show it in a
notification.

    safari_anki.py it              add a note
    safari_anki.py it --dry-run    print the note instead of adding it
    safari_anki.py --check         check decks, note type and dictionaries
"""

import html
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

from dict_format import format_xhtml, only_form, summarize

HERE = os.path.dirname(os.path.abspath(__file__))
# The Adit app runs this script from its bundle and points these elsewhere.
CONFIG_PATH = os.environ.get("ADIT_CONFIG") or os.path.join(HERE, "config.json")
HELPER = os.environ.get("ADIT_HELPER") or os.path.join(HERE, "dict_record")
SELECTION_JS = os.path.join(HERE, "safari-selection.js")

# Runs the page script inline (no eval, so Trusted Types / CSP pages work)
# and hands back whatever it passed to completion().
JXA = """
function run(argv) {
    var safari = Application("Safari");
    if (!safari.running() || safari.windows.length === 0) return "\\u0000no-window";
    return safari.doJavaScript(argv[0], { in: safari.windows[0].currentTab }) || "";
}
"""

# The note type was reorganised (see Anki-new-design); both layouts work.
NEW_FIELDS = ["Word", "Sentence", "Definition", "PartOfSpeech",
              "Dictionary", "Source"]
# Filled when the note type has it (Italian verb form, see italian_forms.py).
OPTIONAL_FIELDS = ["Form"]
OLD_FIELDS = ["Word", "Definitions 1", "Definitions 2",
              "Example Sentence", "Sentence Translation"]
LETTER = r"[^\W\d_]"


# config.json "notify": true shows the result as a macOS notification, for
# Shortcuts that have no Show Notification action of their own. Not when the
# Adit app runs the script (ADIT_APP=1): Adit shows it under its own name.
NOTIFY = False
# config.json "max_words": longer sentences are cut to the clause around the word.
MAX_WORDS = 20
# config.json "word_audio": the word is read aloud by a macOS voice into
# WordAudio, which Anki plays when the back of the card opens.
WORD_AUDIO = False

# Novelty and robotic voices; a natural one of the language is picked instead.
ODD_VOICES = ("Albert", "Bad News", "Bahh", "Bells", "Boing", "Bubbles", "Cellos", "Good News",
              "Jester", "Organ", "Superstar", "Trinoids", "Whisper", "Wobble", "Zarvox", "Fred",
              "Junior", "Kathy", "Ralph", "Eddy", "Flo", "Grandma", "Grandpa", "Reed", "Rocko",
              "Sandy", "Shelley")

# One line per run, last 50 kept: when the Shortcut is started from Safari's
# Services menu nothing is visible, so this is the only way to see what
# happened there.
LOG_PATH = os.environ.get("ADIT_LOG") or os.path.expanduser("~/.local/state/safari-anki/runs.log")
RUN = {"input": "-", "notify": "-"}


def log_run(message):
    try:
        import datetime
        parent = subprocess.run(["ps", "-o", "comm=", "-p", str(os.getppid())],
                                capture_output=True, timeout=2).stdout.decode().strip()
        line = " | ".join([
            datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
            " ".join(sys.argv[1:]),
            "parent=" + os.path.basename(parent),
            "input=" + RUN["input"],
            "result=" + message,
            "notify=" + RUN["notify"],
        ])
        os.makedirs(os.path.dirname(LOG_PATH), exist_ok=True)
        lines = []
        if os.path.exists(LOG_PATH):
            with open(LOG_PATH, encoding="utf-8") as f:
                lines = f.read().splitlines()[-49:]
        with open(LOG_PATH, "w", encoding="utf-8") as f:
            f.write("\n".join(lines + [line]) + "\n")
    except Exception:
        pass


def out(message):
    print(message)
    if NOTIFY:
        try:
            shown = subprocess.run(["osascript",
                                    "-e", "on run argv",
                                    "-e", 'display notification (item 1 of argv) with title "Anki"',
                                    "-e", "end run", message],
                                   capture_output=True, timeout=5)
            RUN["notify"] = f"rc{shown.returncode} {clean(shown.stderr.decode('utf-8', 'replace'))[:120]}".strip()
        except Exception as error:
            RUN["notify"] = f"failed {error}"
    log_run(message)
    sys.exit(0)


def voice_for(language):
    """The best installed macOS voice for a language code ("it"), or None."""
    try:
        listing = subprocess.run(["/usr/bin/say", "-v", "?"], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    voices = []
    for line in listing.splitlines():
        match = re.match(r"^(.+?)\s+([a-z]{2,3})_[A-Za-z0-9]+\s+#", line)
        if match and match.group(2) == language:
            voices.append(match.group(1).strip())
    if not voices:
        return None

    def rank(name):
        if "Premium" in name:
            return 0
        if "Enhanced" in name:
            return 1
        if name.split(" (")[0] in ODD_VOICES:
            return 4
        return 2
    return sorted(voices, key=rank)[0]


def speak(text, language, name):
    """An .m4a file of `text` read aloud, or None (no voice, or it failed)."""
    text = clean(re.sub(r"<[^>]+>", "", html.unescape(text or "")))
    voice = voice_for(language) if text else None
    if not voice:
        return None
    folder = tempfile.gettempdir()
    aiff = os.path.join(folder, name + ".aiff")
    m4a = os.path.join(folder, name + ".m4a")
    try:
        subprocess.run(["/usr/bin/say", "-v", voice, "-o", aiff, text], check=True, timeout=60,
                       capture_output=True)
        subprocess.run(["/usr/bin/afconvert", "-f", "m4af", "-d", "aac", aiff, m4a], check=True,
                       timeout=60, capture_output=True)
    except (OSError, subprocess.SubprocessError):
        return None
    finally:
        if os.path.exists(aiff):
            os.remove(aiff)
    return m4a if os.path.exists(m4a) else None


def click_audio(filename):
    """Sentence audio that plays only when tapped. A [sound:] tag would be
    played by Anki as soon as the card side opens; an <audio> element is not,
    and the card script turns it into a play button."""
    return f'<audio src="{html.escape(filename)}" controls preload="none"></audio>'


def load_config():
    global NOTIFY, MAX_WORDS, WORD_AUDIO
    if not os.path.exists(CONFIG_PATH):
        out("No config.json - copy config.example.json to config.json and edit it.")
    with open(CONFIG_PATH, encoding="utf-8") as f:
        config = json.load(f)
    NOTIFY = bool(config.get("notify")) and os.environ.get("ADIT_APP") != "1"
    MAX_WORDS = int(config.get("max_words", MAX_WORDS))
    WORD_AUDIO = bool(config.get("word_audio"))
    return config


def anki(url, action, **params):
    payload = {"action": action, "version": 6, "params": params}
    request = urllib.request.Request(
        url,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=5) as response:
        return json.loads(response.read().decode("utf-8"))


def dictionaries():
    """Short names and identifiers of the dictionaries switched on in Dictionary.app."""
    names = []
    for line in run_helper("--list").splitlines():
        parts = line.split("\t")
        if len(parts) >= 2:
            names.append(parts[0])
            if len(parts) >= 3 and parts[2]:
                names.append(parts[2])
    return names


def run_helper(*args):
    if not os.path.exists(HELPER):
        out("dict_record is not built - run `make` in the project folder.")
    result = subprocess.run([HELPER, *args], capture_output=True)
    if result.returncode != 0:
        out(result.stderr.decode("utf-8", "replace").strip())
    return result.stdout.decode("utf-8", "replace")


LOOKUP_ORDER = []  # [(dictionary, formatter)] of the current profile, set by lookup()


def lookup_quiet(word):
    """Same dictionaries as the last lookup(), but returns None instead of
    exiting. -> (xhtml bytes, formatter)"""
    for name, formatter in LOOKUP_ORDER:
        result = subprocess.run([HELPER, name, word], capture_output=True)
        if result.returncode == 0 and result.stdout.strip():
            return result.stdout, formatter
    return None


def lookup(profile_name, profile, word):
    """-> (xhtml bytes, formatter profile, tag or None).

    Tries the profile's dictionary, then its "fallback_dictionary" (for
    Italian: the monolingual Italian dictionary, which has words the
    Italian-English one lacks, e.g. "sfracassare"). Monolingual entries have
    the same layout as the English dictionary, so they use that formatter."""
    found = resolve(profile_name, profile, word)
    if found:
        return found
    tried = [name for name, _ in LOOKUP_ORDER]
    out(f"No dictionary entry for {word} ({', '.join(tried)})")


APPLE_FORMATS = {"bilingual": "it", "monolingual": "en"}


def settings_of(profile_name, profile):
    """A profile in one shape, whether old ("it", "en") or a language pair
    ("it-en", "en-tr" with "source", "target", "apple", "wiktionary").

    apple / wiktionary choose the sources: both on is the full behaviour
    (Apple's entry for a word, Wiktionary for phrases, verb forms and words
    Apple lacks); one of them alone uses only that source."""
    source = profile.get("source") or profile_name.split("-")[0]
    target = profile.get("target") or (profile_name.split("-")[1] if "-" in profile_name else "en")
    if profile_name in ("it", "en"):
        default_format = "bilingual" if profile_name == "it" else "monolingual"
    else:
        default_format = "bilingual" if source != target else "monolingual"
    return {
        "source": source,
        "target": target,
        "apple": bool(profile.get("apple", True) and profile.get("dictionary")),
        "wiktionary": bool(profile.get("wiktionary", True)),
        "format": APPLE_FORMATS.get(profile.get("apple_format", default_format), "it"),
        "fallback_format": APPLE_FORMATS.get(profile.get("fallback_format", "monolingual"), "en"),
    }


_FORMS = {}


def forms_for(profile_name, profile):
    """The Wiktionary index of this pair, or None (off, or not downloaded)."""
    pair = settings_of(profile_name, profile)
    if not pair["wiktionary"]:
        return None
    key = (pair["source"], pair["target"])
    if key not in _FORMS:
        from italian_forms import Forms, db_path
        forms = Forms(db_path(*key), pair["source"])
        _FORMS[key] = forms if forms.db is not None else None
    return _FORMS[key]


def resolve(profile_name, profile, word, which=("primary", "fallback"), record=""):
    """lookup() that returns None instead of exiting. which: the bilingual
    ("primary") and/or the monolingual ("fallback") dictionary. record: the
    id of one entry among several with the same headword (other_entries)."""
    if not os.path.exists(HELPER):
        out("dict_record is not built - run `make` in the project folder.")
    pair = settings_of(profile_name, profile)
    if not pair["apple"]:
        LOOKUP_ORDER[:] = []
        return None
    order = ((profile["dictionary"], pair["format"], None),
             (profile.get("fallback_dictionary"), pair["fallback_format"], "monolingual"))
    LOOKUP_ORDER[:] = [(name, formatter) for name, formatter, _ in order if name]
    for index, (name, formatter, tag) in enumerate(order):
        if not name or ("primary", "fallback")[index] not in which:
            continue
        # "dictionary_filter": only the Italian side of Italian - English.
        extra = [profile["dictionary_filter"]] if index == 0 and profile.get("dictionary_filter") else []
        if record:
            extra = [f'id="{record}"']
        result = subprocess.run([HELPER, name, word, *extra], capture_output=True)
        if extra and not record and result.returncode != 0 and profile.get("filter_guessed"):
            # A direction filter guessed for a dictionary we have not seen may
            # be wrong; an unfiltered entry beats none.
            result = subprocess.run([HELPER, name, word], capture_output=True)
        if result.returncode == 0 and result.stdout.strip():
            return result.stdout, formatter, tag
    return None


ENTRY_ID = re.compile(r'<d:entry\b[^>]*?\bid="([^"]+)"[^>]*?\bd:title="([^"]*)"')
MAX_OTHER_ENTRIES = 3


def apple_records(profile, word):
    """Every entry of the profile's own Apple dictionary filed under word."""
    extra = [profile["dictionary_filter"]] if profile.get("dictionary_filter") else []
    result = subprocess.run([HELPER, "--all", profile["dictionary"], word, *extra], capture_output=True)
    if result.returncode != 0:
        return []
    return [x for x in result.stdout.split(b"\x1e") if x.strip()]


def other_entries(profile_name, profile, term, forms):
    """The further Apple entries of a word, as terms for entry_for(): "lead"
    the metal besides "lead" the verb, "see" besides "saw" the tool. The entry
    is named by its id ("lead#m_en_gbus0570340")."""
    if " " in term or "'" in term or not settings_of(profile_name, profile)["apple"]:
        return []
    # A word it is only a variant spelling of ("lead": lede) is left out.
    titles = {term.lower()} | {lemma.lower() for lemma, _ in (forms.lookup(term) if forms else [])}
    found = [ENTRY_ID.search(x.decode("utf-8", "replace")) for x in apple_records(profile, term)]
    return [f"{term}#{m.group(1)}" for m in found[1:]
            if m and html.unescape(m.group(2)).lower() in titles]


def apple_phrase(profile_name, profile, term, surface, sentence, url, title):
    """Note for a phrase or contraction from Apple's English dictionary: its
    own entry ("chafing dish") or its section of a word's ("give up")."""
    from dict_format import only_phrase
    pair = settings_of(profile_name, profile)
    if not pair["apple"] or pair["source"] != "en" or pair["format"] != "en":
        return None
    for xhtml in apple_records(profile, term):
        cut = only_phrase(xhtml, term)
        if not cut:
            continue
        fields, tags = build_note(profile_name, surface, sentence, url, title, cut, pair["format"])
        if not fields["Definition"]:
            continue
        if sentence:
            fields["Sentence"] = bold_any(shorten(sentence, surface, MAX_WORDS), term, surface)
            tags = [t for t in tags if t != "dict-sentence"]
        return fields, tags
    return None


WIKTIONARY_POS = {"n": "noun", "v": "verb", "adj": "adjective", "adv": "adverb",
                  "prep_phrase": "prepositional phrase", "prep-phrase": "prepositional phrase",
                  "phrase": "phrase", "intj": "interjection", "prep": "preposition",
                  "conj": "conjunction", "pron": "pronoun", "proverb": "proverb"}


def bold_any(sentence, *candidates):
    """Bold the first candidate that occurs in the sentence."""
    for candidate in candidates:
        marked = bold_selection(sentence, candidate)
        if "<b>" in marked:
            return marked
    return html.escape(sentence)


def wiktionary_note(forms, term, surface, sentence, url, title):
    """Note from the Wiktionary data, for phrases ("ogni tanto", "all'epoca"),
    words the Apple dictionaries lack, and everything when Apple is off."""
    from italian_forms import analyse
    if forms is None:
        return None
    entries = forms.glosses(term)
    if not entries and " " not in term:
        # An inflected word ("fanno"): its lemma's entry.
        for lemma, _ in forms.lookup(term):
            if forms.glosses(lemma):
                term, entries = lemma, forms.glosses(lemma)
                break
    if not entries:
        return None
    pos, glosses = entries[0]
    short = [html.escape(g, quote=False) for g in glosses[:3]]
    definition = short[0] if len(short) == 1 else "<ol>" + "".join(f"<li>{g}</li>" for g in short) + "</ol>"
    dictionary = "".join(
        f"<div><i>{html.escape(WIKTIONARY_POS.get(p, p))}</i><ol>"
        + "".join(f"<li>{html.escape(g, quote=False)}</li>" for g in gs) + "</ol></div>"
        for p, gs in entries)
    # A phrase ("fare a meno") has no single verb form; a word does.
    form = "" if (" " in term or "'" in term) else analyse(surface, sentence, term, forms)["text"]
    return {
        "Word": term,
        "Sentence": bold_any(shorten(sentence, surface, MAX_WORDS), term, surface) if sentence else "",
        "Form": html.escape(form, quote=False),
        "Definition": definition,
        "PartOfSpeech": WIKTIONARY_POS.get(pos, pos),
        "Dictionary": dictionary,
        "Source": source_link(url, title),
    }, ["safari", "wiktionary"]


XREF = re.compile(r'class="xr(?:\s[^"]*)?"[^>]*>(?:<[^>]+>)*([^<]+)')  # the target, not "xrg" ("see")


def own_verb(forms, term):
    from italian_forms import own_entry
    return own_entry(term, forms)


def entry_for(profile_name, profile, term, surface, sentence, url, title, follow=True):
    """(fields, tags) for one lookup term, or None. Phrases and elided tokens
    ("all'epoca") come from Wiktionary, English ones from Apple's dictionary
    if it has them; single words from Apple's dictionary first, then
    Wiktionary (e.g. "astenia") — each only if switched on."""
    forms = forms_for(profile_name, profile)
    if forms is not None and (" " in term or "'" in term):
        return (apple_phrase(profile_name, profile, term, surface, sentence, url, title)
                or wiktionary_note(forms, term, surface, sentence, url, title))
    term, _, record = term.partition("#")
    if record:
        # One particular entry (other_entries); a stub ("past of see") is no card.
        found = resolve(profile_name, profile, term, ("primary",), record)
        built = found and build_note(profile_name, surface, sentence, url, title, *found, forms)
        if not built or not built[0]["Definition"]:
            return None
        if built[0]["Word"].lower() == surface.lower():
            built[0]["Form"] = ""  # "saw" the tool is no past tense
        return built
    # Bilingual dictionary, then Wiktionary (definitions in the target
    # language), then the monolingual dictionary of the source language.
    found = resolve(profile_name, profile, term, ("primary",))
    if found and forms is not None and forms.italian and (
            own_verb(forms, term) or term.endswith("rsi") and term != surface.lower()):
        # The reflexive verb of the clicked word ("ti alzi" -> alzarsi): Apple
        # answers with "alzare"; keep its "alzarsi" section, or else take
        # Wiktionary's own entry rather than repeat the plain verb. For
        # "andarsene" or "entrarci" it answers with "andare", "entrare", even
        # for the word itself.
        # Its "entrarci" and "farcela" stand inside a section of the plain
        # verb, whose meanings would come first: always Wiktionary's.
        cut = None if term.endswith(("rci", "rcela", "rsela")) else only_form(found[0], term)
        if not cut:
            return wiktionary_note(forms, term, surface, sentence, url, title)
        found = (cut, found[1], found[2])
    if not found:
        wiktionary = wiktionary_note(forms, term, surface, sentence, url, title)
        if wiktionary:
            return wiktionary
        found = resolve(profile_name, profile, term, ("fallback",))
    if found:
        xhtml, formatter, tag = found
        # "dell'astenia" looked up as "astenia": bold and analyse that part.
        word = term if term != surface.lower() and term in surface.lower() else surface
        built = build_note(profile_name, word, sentence, url, title, xhtml, formatter, tag, forms)
        if built[0]["Definition"]:
            return built
        # A stub that only points elsewhere ("ran: see run"): follow it once.
        target = XREF.search(xhtml.decode("utf-8", "replace"))
        if follow and target and target.group(1).strip().lower() != term.lower():
            followed = entry_for(profile_name, profile, target.group(1).strip(), surface,
                                 sentence, url, title, follow=False)
            if followed and followed[0]["Definition"]:
                return followed
        return wiktionary_note(forms, term, surface, sentence, url, title) or built
    return wiktionary_note(forms, term, surface, sentence, url, title)


def candidate_entries(profile_name, profile, word, sentence, url, title):
    """Every reading worth showing in the popup, phrase first."""
    forms = forms_for(profile_name, profile)
    if forms is not None:
        from italian_forms import candidate_terms
        terms = candidate_terms(word, sentence, forms)
    else:
        terms = [word]
    entries, seen = [], set()
    for term in terms:
        found = entry_for(profile_name, profile, term, word, sentence, url, title)
        if not found or found[0]["Word"].lower() in seen:
            continue
        group = [{"term": term, "fields": found[0], "tags": found[1]}]
        # The same spelling as another word: "lead" the metal, after the verb.
        if "wiktionary" not in found[1] and not (forms is not None and forms.italian and (term.endswith("rsi") or own_verb(forms, term))):
            for other in other_entries(profile_name, profile, term, forms):
                if len(group) > MAX_OTHER_ENTRIES:
                    break
                more = entry_for(profile_name, profile, other, word, sentence, url, title)
                if (more and more[0]["Word"].lower() not in seen
                        and all(more[0]["Definition"] != e["fields"]["Definition"] for e in group)):
                    group.append({"term": other, "fields": more[0], "tags": more[1]})
        seen.update(e["fields"]["Word"].lower() for e in group)
        entries.extend(group)
    if not entries and HYPHEN.search(word):
        # A compound no dictionary has ("post-credits"): its parts.
        for part in HYPHEN.split(word):
            for entry in candidate_entries(profile_name, profile, part, sentence, url, title):
                if entry["fields"]["Word"].lower() not in seen:
                    seen.add(entry["fields"]["Word"].lower())
                    entries.append(entry)
    return entries


HYPHEN = re.compile("[-‐‑]")


def layout(fields):
    if all(f in fields for f in NEW_FIELDS):
        return "new"
    if all(f in fields for f in OLD_FIELDS):
        return "old"
    return None


def check(config):
    problems = 0
    url = config["anki"]["url"]

    try:
        decks = anki(url, "deckNames")["result"]
        fields = anki(url, "modelFieldNames",
                      modelName=config["anki"]["model"]).get("result") or []
    except Exception as error:
        print(f"anki    FAIL  {error} (is Anki running with AnkiConnect?)")
        return 1

    print("anki    ok")

    kind = layout(fields)
    if kind:
        print(f"model   ok    {config['anki']['model']} ({kind} fields)")
    else:
        print(f"model   FAIL  {config['anki']['model']} needs {NEW_FIELDS}")
        problems += 1

    available = dictionaries()
    for name, profile in config["profiles"].items():
        if profile["deck"] in decks:
            print(f"deck    ok    {name} -> {profile['deck']}")
        else:
            print(f"deck    FAIL  {name} -> {profile['deck']} does not exist")
            problems += 1

        if not profile.get("dictionary") or profile.get("apple") is False:
            print(f"dict    --    {name} -> Apple off, Wiktionary only")
        elif profile["dictionary"] in available:
            print(f"dict    ok    {name} -> {profile['dictionary']}")
        else:
            print(f"dict    FAIL  {name} -> {profile['dictionary']} not enabled")
            print("              available: " + ", ".join(available))
            problems += 1

    return 1 if problems else 0


def clean(text):
    text = re.sub("[​‌‍⁠﻿]", "", text or "")  # zero-width
    return re.sub(r"\s+", " ", text).strip()


def read_stdin(wait=1.0):
    """Whatever a previous Shortcut action passed in, or "".

    Started from the Services menu with no input, Shortcuts can leave stdin
    open without ever writing or closing it, and a plain read() then hangs
    forever with no notification. So only read if something arrives soon."""
    import select
    if sys.stdin is None or sys.stdin.isatty():
        return ""
    try:
        ready, _, _ = select.select([sys.stdin], [], [], wait)
    except (OSError, ValueError):
        return ""
    if not ready:
        RUN["input"] = "stdin:open-no-data"
        return ""
    return sys.stdin.buffer.read().decode("utf-8", "replace")


def read_safari_selection():
    with open(SELECTION_JS, encoding="utf-8") as f:
        page_script = f.read()
    wrapped = ("(function () { var __result = '';"
               " var completion = function (value) { __result = String(value); };\n"
               + page_script +
               "\nreturn __result; })()")
    try:
        result = subprocess.run(["osascript", "-l", "JavaScript", "-e", JXA, wrapped],
                                capture_output=True, timeout=15)
    except subprocess.TimeoutExpired:
        out("Safari did not answer.")
    error = result.stderr.decode("utf-8", "replace")
    if result.returncode != 0:
        if "-1743" in error or "Not authorized" in error:
            out("Allow Shortcuts to control Safari: System Settings > Privacy & Security > Automation.")
        if "Allow JavaScript from Apple Events" in error:
            out("Turn on Safari > Settings > Developer > Allow JavaScript from Apple Events.")
        out("Could not read Safari: " + clean(error)[:120])
    data = result.stdout.decode("utf-8", "replace").rstrip("\n")
    if data == "\x00no-window":
        out("Safari has no open window.")
    return data


CLAUSE_BREAK = re.compile(r"(?<=[,;:)\]»”])\s+|\s+(?=[(\[«“])|\s+[–—]\s+|\s+-\s+")


# After . ! ? any next word starts a sentence (screen text reads "Io" as
# "lo"); after … only a capital does ("Era tardi… e poi").
SENTENCE_END = re.compile(
    r"(?<=[.!?])[\"'»”’)\]]*\s+(?=\S)"
    r"|(?<=…)[\"'»”’)\]]*\s+(?=[\"'«“¿¡(\[—–-]?\s*[A-ZÀ-ÖØ-ÞĀ-ſ0-9])")


ABBREVIATIONS = {
    "mr", "mrs", "ms", "dr", "st", "prof", "sr", "jr", "vs", "etc", "e.g", "i.e", "no", "vol", "fig",
    "sig", "sigg", "sig.ra", "dott", "dott.ssa", "avv", "ing", "arch", "prof.ssa", "ecc", "pag", "cfr", "es",
    "hr", "frau", "herr", "bzw", "z.b", "usw", "ca", "nr", "mme", "mlle", "m", "env", "p.ex", "sra", "srta",
    "av", "dra", "ud", "uds", "vd", "bkz", "vb", "yy", "doç", "alb", "yrd",
}


def own_sentence(text, word):
    """Only the sentence of text that holds word (OCR and page blocks often
    hold several)."""
    pattern = re.compile(rf"(?<!{LETTER}){re.escape(word)}(?!{LETTER})", re.IGNORECASE)
    hit = pattern.search(text)
    if not hit:
        return text
    start, end = 0, len(text)
    for brk in SENTENCE_END.finditer(text):
        before = re.search(r"(\S+)\.$", text[:brk.start()].rstrip("\"'»”’)]"))
        if before and (before.group(1).lower().strip("(") in ABBREVIATIONS or len(before.group(1)) == 1):
            continue  # "dott. Rossi", "Mr. Smith", "J. Smith"
        if brk.end() <= hit.start():
            start = brk.end()
        elif brk.start() >= hit.end():
            end = brk.start()
            break
    return text[start:end].strip()


def shorten(sentence, word, max_words=20):
    """Cut a long sentence down to the part around word.

    First split at clause punctuation (, ; : dashes brackets quotes) and keep
    the clause holding the word, adding neighbouring clauses while it stays
    within max_words. If that clause alone is too long, keep a window of
    max_words around the word. Cut ends get an ellipsis."""
    sentence = own_sentence(sentence, word)
    if not max_words or len([w for w in sentence.split() if w != "…"]) <= max_words:
        return sentence
    pattern = re.compile(rf"(?<!{LETTER}){re.escape(word)}(?!{LETTER})", re.IGNORECASE)
    hit = pattern.search(sentence)
    if not hit:
        return sentence

    clauses, start = [], 0
    for brk in CLAUSE_BREAK.finditer(sentence):
        clauses.append((start, brk.start()))
        start = brk.end()
    clauses.append((start, len(sentence)))
    at = next(i for i, (s, e) in enumerate(clauses) if s <= hit.start() < e or i == len(clauses) - 1)

    count = lambda i: len(sentence[clauses[i][0]:clauses[i][1]].split())
    lo = hi = at
    total = count(at)
    while total <= max_words:
        grown = False
        for side in ("after", "before"):
            if side == "after" and hi + 1 < len(clauses) and total + count(hi + 1) <= max_words:
                hi += 1; total += count(hi); grown = True
            elif side == "before" and lo > 0 and total + count(lo - 1) <= max_words:
                lo -= 1; total += count(lo); grown = True
        if not grown:
            break

    if total <= max_words:
        s, e = clauses[lo][0], clauses[hi][1]
    else:
        # one long clause: a window of words around the target
        spans = [m.span() for m in re.finditer(r"\S+", sentence)]
        w = next(i for i, (a, b) in enumerate(spans) if a <= hit.start() < b)
        first = max(0, min(w - max_words // 3, len(spans) - max_words))
        s, e = spans[first][0], spans[min(len(spans), first + max_words) - 1][1]

    part = sentence[s:e].strip().rstrip(",;:–—-").strip()
    if s > 0:
        part = "… " + part
    if e < len(sentence.rstrip()):
        part = part + " …"
    return part


def bold_selection(sentence, word):
    """Escape the sentence and wrap the selected word in <b>."""
    escaped = html.escape(sentence, quote=False)
    target = html.escape(word, quote=False)
    pattern = re.compile(rf"(?<!{LETTER}){re.escape(target)}(?!{LETTER})", re.IGNORECASE)
    marked, count = pattern.subn(lambda m: f"<b>{m.group(0)}</b>", escaped, count=1)
    return marked if count else escaped


def source_link(url, title):
    if not url.startswith(("http://", "https://")):
        return ""
    label = clean(title) or urllib.parse.urlparse(url).netloc
    return f'<a href="{html.escape(url, quote=True)}">{html.escape(label)}</a>'


def build_note(profile_name, word, sentence, url, title, xhtml, formatter=None, tag=None, forms=None):
    formatter = formatter or profile_name
    try:
        dictionary = format_xhtml(formatter, xhtml)
        summary = summarize(formatter, xhtml)
    except Exception as error:
        # Dictionaries use slightly different XHTML per language; if a new one
        # shows up here the formatter needs a branch for it.
        out(f"Could not parse the dictionary entry: {error}")

    tags = ["safari"] + ([tag] if tag else [])
    headword = summary["headword"] or word

    form = ""
    if forms is not None:
        try:
            from italian_forms import analyse
            found = analyse(word, sentence, headword, forms)
        except Exception:
            found = {"text": "", "lemma": headword, "compound": False}
        form = found["text"]
        # "ha tentato": the dictionary answered with the adjective "tentato";
        # in a compound tense the card should be about the verb "tentare".
        if found["compound"] and found["lemma"] and found["lemma"] != headword.lower():
            verb = lookup_quiet(found["lemma"])
            if verb:
                xhtml_verb, formatter_verb = verb
                try:
                    dictionary = format_xhtml(formatter_verb, xhtml_verb)
                    summary = summarize(formatter_verb, xhtml_verb)
                    headword = summary["headword"] or found["lemma"]
                except Exception:
                    pass
    # The old JS often returned only the word itself as the "sentence".
    if sentence and clean(sentence).lower() != word.lower():
        sentence_html = bold_selection(shorten(sentence, word, MAX_WORDS), word)
    else:
        sentence_html = summary["example"]
        if sentence_html:
            tags.append("dict-sentence")

    return {
        "Word": headword,
        "Sentence": sentence_html,
        "Form": html.escape(form, quote=False),
        "Definition": summary["definition"],
        "PartOfSpeech": summary["part_of_speech"],
        "Dictionary": dictionary,
        "Source": source_link(url, title),
    }, tags


def as_old_fields(fields):
    return {
        "Word": fields["Word"],
        "Definitions 1": fields["Dictionary"],
        "Definitions 2": "",
        "Example Sentence": fields["Sentence"],
        "Sentence Translation": "",
    }


def main():
    args = [a for a in sys.argv[1:] if a not in ("--dry-run", "--json", "--entries")]
    # --entries (with --json): print every reading of the word for the popup.
    want_entries = "--entries" in sys.argv[1:]
    dry_run = "--dry-run" in sys.argv[1:]
    # --json: the subtitle reader sends {"word", "sentence", "source",
    # "picture", "audio"} (media as file paths) instead of reading Safari.
    from_json = "--json" in sys.argv[1:]
    if len(args) != 1:
        print("usage: safari_anki.py <profile> [--dry-run] [--json] | --check", file=sys.stderr)
        return 2

    config = load_config()
    argument = args[0]
    global NOTIFY
    if dry_run:  # previews (the popup dictionary) must not post notifications
        NOTIFY = False

    if argument == "--check":
        return check(config)

    profile = config["profiles"].get(argument)
    if not profile:
        out(f"Unknown profile: {argument}")

    extra = {}
    if from_json:
        extra = json.loads(sys.stdin.buffer.read().decode("utf-8") or "{}")
        data = "\x1f".join([extra.get("word", ""), extra.get("sentence", ""),
                            extra.get("url", ""), extra.get("title", "")])
        RUN["input"] = "json"
    else:
        data = read_stdin()
    if RUN["input"] == "-":
        RUN["input"] = f"stdin:{len(data)}b"
    if "\x1f" not in data:
        # Nothing from a JavaScript action (or just the Shortcut's own input,
        # e.g. the page): ask Safari directly.
        data = read_safari_selection()
        RUN["input"] += f",safari:{len(data)}b"
    word, sentence, url, title, problem = (data.split("\x1f") + ["", "", "", ""])[:5]
    word, sentence, url, problem = clean(word), clean(sentence), url.strip(), clean(problem)
    if not word:
        out("Nothing selected in Safari.")
    # The JS fell back to the old sentence logic; say so in the notification.
    note_on_js = f" (JS: {problem})" if problem else ""

    if want_entries:
        NOTIFY = False
        entries = candidate_entries(argument, profile, word, sentence, url, title)
        for entry in entries:
            entry["fields"]["Source"] = html.escape(extra.get("source", ""), quote=False)
        if not entries:
            out(f"No dictionary entry for {word}")
        print(json.dumps({"entries": entries}, ensure_ascii=False))
        return 0

    # Which term to look up: the popup says which entry was chosen; otherwise
    # the word, and for Italian also the part after an elision ("dell'astenia").
    if extra.get("term"):
        terms = [extra["term"]]
    elif forms_for(argument, profile) is not None:
        from italian_forms import candidate_terms
        terms = candidate_terms(word, "", forms_for(argument, profile))
    else:
        terms = [word]
    built = None
    for term in terms:
        built = entry_for(argument, profile, term, word, sentence, url, title)
        if built:
            break
    if not built:
        out(f"No dictionary entry for {word}")
    fields, tags = built
    if from_json and (extra.get("source") or not url):
        # Read off the screen by Adit's popup. From a video: "IINA · 5.12.26
        # 14:02" as the source; from a page: the page's link (url/title sent).
        tags = ["ocr" if t == "safari" else t for t in tags]
        if not url:
            fields["Source"] = html.escape(extra.get("source", ""), quote=False)

    if dry_run:
        print(json.dumps({"fields": fields, "tags": tags}, ensure_ascii=False, indent=2))
        return 0

    url_anki = config["anki"]["url"]
    model_fields = anki(url_anki, "modelFieldNames",
                        modelName=config["anki"]["model"]).get("result") or []
    kind = layout(model_fields)
    if kind is None:
        out(f"Note type {config['anki']['model']} is missing fields - run --check.")
    if kind == "old":
        fields = as_old_fields(fields)
    else:
        fields = {k: v for k, v in fields.items() if k in NEW_FIELDS or k in model_fields}

    # Screenshot and the sentence as heard in the video, from the app.
    # The sentence audio plays only when tapped (click_audio).
    for key, field, wrap in (("picture", "Picture", lambda f: f'<img src="{html.escape(f)}">'),
                             ("audio", "SentenceAudio", click_audio)):
        path = extra.get(key)
        if path and os.path.exists(path) and field in model_fields:
            stored = anki(url_anki, "storeMediaFile",
                          filename=os.path.basename(path), path=path).get("result")
            if stored:
                fields[field] = wrap(stored)

    # The word read aloud by a macOS voice, if switched on. A [sound:] tag:
    # Anki plays it by itself when the back of the card opens.
    if WORD_AUDIO and "WordAudio" in model_fields and not fields.get("WordAudio"):
        language = settings_of(argument, profile)["source"]
        path = speak(fields.get("Word"), language, f"adit-word-{int(time.time() * 1000)}")
        if path:
            stored = anki(url_anki, "storeMediaFile",
                          filename=os.path.basename(path), path=path).get("result")
            if stored:
                fields["WordAudio"] = f"[sound:{html.escape(stored)}]"
            os.remove(path)

    response = anki(url_anki, "addNote", note={
        "deckName": profile["deck"],
        "modelName": config["anki"]["model"],
        "fields": fields,
        "tags": tags,
        "options": {"allowDuplicate": False},
    })

    error = response.get("error")
    if error and "duplicate" in error.lower():
        out(f"Already in {profile['deck']}: {fields['Word']}")
    if error:
        out(f"Anki: {error}")

    added = fields["Word"] if fields["Word"].lower() == word.lower() else f"{fields['Word']} ({word})"
    out(f"Added to {profile['deck']}: {added}{note_on_js}")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except urllib.error.URLError:
        out("Anki is not running (or AnkiConnect is off).")
    except Exception as error:
        out(f"safari-anki failed: {type(error).__name__}: {error}")
