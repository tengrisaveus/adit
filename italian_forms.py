"""Which verb form is this? "tenterei" -> "condizionale presente · 1ª persona singolare".

Works for any language pair with a Wiktionary index (tools/build_forms.py ->
kty-<source>-<target>.sqlite). Italian gets Italian grammar names, compound
tenses and the Italian spelling rules; other languages show Wiktionary's own
description ("third-person singular simple present").

Apple's dictionaries map an inflected word to its lemma but never say which
form it was. The Wiktionary data does (data/it-forms.sqlite, built by
tools/build_forms.py). Compound tenses are read off the sentence: a past
participle after a form of avere/essere ("ho tentato") becomes passato
prossimo, trapassato prossimo, ... depending on the auxiliary's tense.
"""

import json
import os
import re
import sqlite3
import unicodedata

DB_PATH = os.environ.get("ADIT_FORMS_DB") or os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "data", "it-forms.sqlite")
DATA_DIR = os.environ.get("ADIT_DATA") or os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "data")


def db_path(source="it", target="en"):
    """Index for a language pair; Italian-English may also be the old file."""
    path = os.path.join(DATA_DIR, f"kty-{source}-{target}.sqlite")
    if not os.path.exists(path) and (source, target) == ("it", "en"):
        return DB_PATH
    return path

TENSES = [  # checked in order, first match wins
    ("imperfect subjunctive", "congiuntivo imperfetto"),
    ("present subjunctive", "congiuntivo presente"),
    ("subjunctive", "congiuntivo presente"),
    ("imperfect", "indicativo imperfetto"),
    ("historic", "passato remoto"),
    ("future", "futuro semplice"),
    ("conditional", "condizionale presente"),
    ("imperative negative", "imperativo negativo"),
    ("imperative", "imperativo"),
    ("past participle", "participio passato"),
    ("present participle", "participio presente"),
    ("gerund", "gerundio"),
    ("infinitive", "infinito"),
    ("present", "indicativo presente"),
]

COMPOUND = {
    "indicativo presente": "passato prossimo",
    "indicativo imperfetto": "trapassato prossimo",
    "passato remoto": "trapassato remoto",
    "futuro semplice": "futuro anteriore",
    "condizionale presente": "condizionale passato",
    "congiuntivo presente": "congiuntivo passato",
    "congiuntivo imperfetto": "congiuntivo trapassato",
    "infinito": "infinito passato",
    "gerundio": "gerundio passato",
}

# When an auxiliary has several readings ("abbiamo": also imperative,
# "avessimo": also an archaic passato remoto), prefer the common compounds;
# trapassato remoto is rare, so it comes last.
AUX_PREFERENCE = [
    "indicativo presente", "indicativo imperfetto", "condizionale presente",
    "congiuntivo presente", "congiuntivo imperfetto", "futuro semplice",
    "infinito", "gerundio", "passato remoto",
]

PERSONS = [
    ("first/second-person", "1ª/2ª"),
    ("first-person", "1ª"),
    ("second-person", "2ª"),
    ("third-person", "3ª"),
]

GENDER = [("feminine", "femminile"), ("masculine", "maschile")]
NUMBER = [("singular", "singolare"), ("plural", "plurale")]

AUXILIARIES = {"avere", "essere"}
WORD = re.compile(r"[^\W\d_]+(?:['’][^\W\d_]+)?")


def _strip_accents(word):
    nfd = unicodedata.normalize("NFD", word)
    return unicodedata.normalize("NFC", "".join(c for c in nfd if not unicodedata.combining(c)))


class Forms:
    def __init__(self, path=DB_PATH, lang="it"):
        self.db = sqlite3.connect(path) if os.path.exists(path) else None
        self.lang = lang
        self.italian = lang == "it"

    def label(self, description):
        return label(description) if self.italian else generic_label(description)

    def lookup(self, word):
        """[(lemma, description)] for a surface form, accents tolerated."""
        if self.db is None or not word:
            return []
        word = word.lower().replace("’", "'")
        query = "select lemma, description from forms where form = ?"
        rows = self.db.execute(query, (word,)).fetchall()
        if not rows and _strip_accents(word) != word:
            # The data stores "andrò" as "andro"; only fall back to that when
            # the exact spelling is unknown, or "russo" would also match "russò".
            rows = self.db.execute(query, (_strip_accents(word),)).fetchall()
        return list(dict.fromkeys(rows))

    def glosses(self, word):
        """Wiktionary definitions: [(part of speech, [gloss, ...])], without the
        useless ones ("compound of the infinitive tenere with mi")."""
        if self.db is None:
            return []
        try:
            rows = self.db.execute("select pos, glosses from glosses where word = ?",
                                   (word.lower().replace("’", "'"),)).fetchall()
        except sqlite3.OperationalError:
            return []
        found = []
        for pos, text in rows:
            useful = [g for g in json.loads(text) if not g.lower().startswith(USELESS_GLOSSES)]
            if useful:
                found.append((pos, useful))
        return found

    def lemma_pos(self, word):
        """Parts of speech of word as a dictionary entry ("privo" -> {"adj"})."""
        if self.db is None:
            return set()
        try:
            rows = self.db.execute("select pos from lemmas where word = ?",
                                   (word.lower(),)).fetchall()
        except sqlite3.OperationalError:  # index built before the lemmas table
            return set()
        return {row[0] for row in rows}


USELESS_GLOSSES = ("compound of", "inflection of", "plural of", "feminine of", "masculine of",
                   "alternative form of", "used other than figuratively", "apocopic form of",
                   "elided form of", "misspelling of")
TOKEN = re.compile(r"[^\W\d_]+(?:['’][^\W\d_]+)*")
CLITIC_INFINITIVE = re.compile(r"r(?:ne|ci|vi|si|mi|ti|lo|la|li|le|gli|glie\w+|[mtcsv]e(?:lo|la|li|le|ne))$")
ELISION = re.compile(r"^([^\W\d_]+)['’]([^\W\d_].*)$")


def candidate_terms(word, sentence="", forms=None):
    """What a clicked word may stand for, most specific first:
    a Wiktionary phrase around it ("ogni tanto", "faccio a meno" -> "fare a
    meno"), the elided token itself ("all'epoca"), then the bare word
    ("epoca", "astenia" from "dell'astenia")."""
    forms = forms or Forms()
    w = word.lower().replace("’", "'")
    terms = []
    tokens = [t.lower().replace("’", "'") for t in TOKEN.findall(sentence or "")]
    if w in tokens:
        at = tokens.index(w)
        for size in range(5, 1, -1):
            for start in range(max(0, at - size + 1), at + 1):
                span = tokens[start:start + size]
                if len(span) < size:
                    continue
                variants = [" ".join(span)]
                for k, token in enumerate(span):  # one verb back to its infinitive
                    lemmas = [lemma for lemma, text in _verb_readings(forms, token)
                              if not _participle(text)]
                    bare = CLITIC_INFINITIVE.sub("re", token) if forms.italian else token  # farne -> fare
                    if bare != token:
                        lemmas.append(bare)
                    for lemma in dict.fromkeys(lemmas):
                        variants.append(" ".join(span[:k] + [lemma] + span[k + 1:]))
                for phrase in variants:
                    if phrase not in terms and forms.glosses(phrase):
                        terms.append(phrase)
    terms = terms[:2]
    elided = ELISION.match(w)
    if elided:
        if forms.glosses(w):
            terms.append(w)
        terms.append(elided.group(2))
    else:
        terms.append(w)
    return list(dict.fromkeys(terms))


INFLECTION_WORDS = ("person", "participle", "gerund", "infinitive", "past", "present", "future",
                    "imperative", "subjunctive", "conditional", "plural", "singular", "tense",
                    "comparative", "superlative", "preterite", "imperfect")


def generic_label(description):
    """Other languages: Wiktionary's own words, if it describes an inflection."""
    text = description.strip()
    return text if any(w in text.lower() for w in INFLECTION_WORDS) else ""


def _participle(text):
    return text.startswith("participio passato") or "past participle" in text.lower()


def label(description):
    """English Wiktionary description -> Italian grammar label, or "" when it
    is not a verb form (plurals of nouns and so on)."""
    text = description.lower()
    tense = next((it for en, it in TENSES if en in text), "")
    if not tense:
        return ""
    person = next((it for en, it in PERSONS if en in text), "")
    number = next((it for en, it in NUMBER if en in text), "")
    gender = next((it for en, it in GENDER if en in text), "")
    if person:
        detail = f"{person} persona {number}".strip()
    else:
        detail = " ".join(x for x in (gender, number) if x)
    return f"{tense} · {detail}" if detail else tense


def _verb_readings(forms, word, lemma=None):
    """[(lemma, italian label)] for the verbal readings of word."""
    readings = []
    for found, description in forms.lookup(word):
        text = forms.label(description)
        if text:
            readings.append((found, text))
            continue
        if not forms.italian:
            continue
        # "tentata" = feminine singular of "tentato", which is the past
        # participle of "tentare": follow one step.
        for base, base_description in forms.lookup(found):
            if label(base_description).startswith("participio passato"):
                extra = " ".join(it for en, it in GENDER + NUMBER if en in description.lower())
                readings.append((base, f"participio passato · {extra}".strip(" ·")))
    if lemma and word.lower() == lemma.lower():
        # The card is about this very word. If it is an entry of its own and
        # never a verb ("tracollo" the noun, "privo" the adjective), the verb
        # readings belong to look-alikes ("tracollare", "privare"). A past
        # participle stays: "mancato" the adjective is also "è mancato".
        pos = forms.lemma_pos(word)
        if pos and "v" not in pos:
            readings = [r for r in readings if _participle(r[1])]
    elif lemma:
        # The card's word is the lemma. A reading of some other verb means the
        # word is not a verb here ("tracollo" the noun, not "tracollare");
        # only a past participle may differ ("mancato" the adjective is also
        # the participle of "mancare").
        matching = [r for r in readings if r[0] == lemma.lower()]
        readings = matching or [r for r in readings if _participle(r[1])]
    if not forms.italian:
        return list(dict.fromkeys(readings))
    # The data drops final accents ("russò" is stored as "russo"). Forms that
    # are always written with one cannot be meant when the word has none.
    if word and word[-1].lower() in "aoi":
        plain = [r for r in readings if r[1] not in ACCENTED_ENDINGS]
        readings = plain or readings
    elif word and word[-1].lower() in "àòìèé":
        accented = [r for r in readings if r[1] in ACCENTED_ENDINGS]
        readings = accented or readings
    return list(dict.fromkeys(readings))


ACCENTED_ENDINGS = {
    "passato remoto · 3ª persona singolare",   # parlò, finì
    "futuro semplice · 1ª persona singolare",  # parlerò
    "futuro semplice · 3ª persona singolare",  # parlerà
}


REGULAR_PARTICIPLE = {"are": "at", "ere": "ut", "ire": "it"}


def _regular_participle(word, lemma):
    """('sfracassato', 'sfracassare') -> 'participio passato · ...' for verbs
    the Wiktionary data does not list, using the regular ending."""
    if not lemma or len(lemma) < 4 or lemma[-3:] not in REGULAR_PARTICIPLE:
        return ""
    stem = lemma[:-3] + REGULAR_PARTICIPLE[lemma[-3:]]
    endings = {"o": "maschile singolare", "a": "femminile singolare",
               "i": "maschile plurale", "e": "femminile plurale"}
    low = word.lower()
    if low.startswith(stem) and low[len(stem):] in endings:
        return f"participio passato · {endings[low[len(stem):]]}"
    return ""


def analyse(word, sentence="", lemma=None, forms=None):
    """-> {"text": "ha tentato → passato prossimo · 3ª persona singolare",
           "lemma": "tentare", "compound": True}; text is "" if unknown."""
    forms = forms or Forms()
    readings = _verb_readings(forms, word, lemma)
    if not readings and lemma and forms.italian:
        regular = _regular_participle(word, lemma)
        readings = [(lemma.lower(), regular)] if regular else []
    if not readings:
        return {"text": "", "lemma": lemma, "compound": False}
    text = describe(word, sentence, lemma, forms, readings)
    lemmas = list(dict.fromkeys(r[0] for r in readings))
    return {"text": text, "lemma": lemmas[0] if len(lemmas) == 1 else lemma,
            "compound": " → " in text and " " in text.split(" → ")[0]}


def describe(word, sentence="", lemma=None, forms=None, readings=None):
    """'tenterei → condizionale presente · 1ª persona singolare', or ''."""
    forms = forms or Forms()
    readings = readings if readings is not None else _verb_readings(forms, word, lemma)
    if not readings:
        return ""
    lemmas = {r[0] for r in readings}
    labels = list(dict.fromkeys(r[1] for r in readings))
    if not forms.italian:
        return f"{word} → " + " / ".join(labels)
    # "riguarda" is also the tu-imperative; outside an exclamation the
    # indicative is meant.
    if (any(l.startswith("indicativo") for l in labels)
            and not sentence.rstrip().endswith("!")):
        labels = [l for l in labels if not l.startswith("imperativo")] or labels

    # Compound tense: an auxiliary right before the participle, or separated
    # from it only by adverbs ("ho già tentato").
    if sentence and any(l.startswith("participio passato") for l in labels):
        tokens = [m.group(0) for m in WORD.finditer(sentence)]
        lowered = [t.lower() for t in tokens]
        if word.lower() in lowered:
            at = lowered.index(word.lower())
            for back in range(1, 4):
                if at - back < 0:
                    break
                aux = tokens[at - back]
                if aux.lower() in BETWEEN_AUX_AND_PARTICIPLE:
                    continue
                if aux.lower() == "e":  # the conjunction, not "è"
                    break
                aux_readings = [r for r in _verb_readings(forms, aux)
                                if r[0] in AUXILIARIES and r[0] not in lemmas]
                if aux_readings:
                    # "abbiamo" is also an imperative; take the reading that
                    # forms a compound tense, in COMPOUND's order.
                    tenses = {r[1].partition(" · ")[0] for r in aux_readings}
                    tense = next((t for t in AUX_PREFERENCE if t in tenses), "")
                    compound = COMPOUND.get(tense)
                    if compound:
                        phrase = " ".join(tokens[at - back:at + 1])
                        persons = list(dict.fromkeys(
                            r[1].partition(" · ")[2] for r in aux_readings
                            if r[1].partition(" · ")[0] == tense))
                        # With essere the participle agrees: "sono andato" is
                        # io, "sono andati" is loro.
                        if aux_readings[0][0] == "essere" and len(persons) > 1:
                            number = "plurale" if word[-1:].lower() in "ie" else "singolare"
                            persons = [p for p in persons if p.endswith(number)] or persons
                        detail = " / ".join(p for p in persons if p)
                        return f"{phrase} → {compound}" + (f" · {detail}" if detail else "")
                break  # some other word: not a compound tense

    return f"{word} → " + _join(labels)


BETWEEN_AUX_AND_PARTICIPLE = {
    "già", "mai", "ancora", "appena", "sempre", "più", "anche", "solo",
    "soltanto", "proprio", "davvero", "poi", "ben", "bene", "tutto", "spesso",
    "forse", "quasi", "stato", "stata", "stati", "state", "non",
}


def _join(labels):
    """'indicativo presente · 3ª persona plurale' + '... · 1ª persona singolare'
    -> 'indicativo presente · 3ª persona plurale / 1ª persona singolare'."""
    grouped = {}
    for text in labels:
        tense, _, detail = text.partition(" · ")
        details = grouped.setdefault(tense, [])
        if detail and detail not in details:
            details.append(detail)
    parts = []
    for tense, details in grouped.items():
        # "femminile" adds nothing next to "femminile singolare".
        details = [d for d in details
                   if not any(o != d and (o.startswith(d) or o.endswith(d)) for o in details)]
        parts.append(f"{tense} · " + " / ".join(details) if details else tense)
    return " / ".join(parts)
