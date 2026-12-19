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
S_CONTRACTIONS = {"it's", "he's", "she's", "that's", "there's", "here's", "what's", "who's",
                  "where's", "when's", "why's", "how's", "let's"}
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
    # The reflexive verb: before the word when the sentence says so ("ti
    # alzi" -> alzarsi), after it when it only might be ("per prepararti").
    reflexive = reflexive_reading(word, sentence, forms) if forms.italian else None
    if reflexive and reflexive["certain"]:
        terms.append(reflexive["lemma"])
    # After a pronoun or "non" the word is a verb: "mi manca" is mancare, not
    # the noun "manca"; "mi serve" is servire, not "serva". The noun stays as
    # the next reading.
    verb_context = forms.italian and w in tokens and _verb_context(tokens, tokens.index(w))
    if verb_context:
        at = tokens.index(w)
        # "me la porta": "la porta" is not the door here.
        if tokens[at - 1] in {"lo", "la", "li", "le"}:
            terms = [t for t in terms if t.split()[0] != tokens[at - 1]]
        verbs = [r[0] for r in _finite(forms, w)
                 if not r[0].endswith("rsi") and "negativo" not in r[1]]  # "non porti" is porsi's
        terms.extend(l for l in dict.fromkeys(verbs) if l not in terms and _main_lemma(forms, l))
    elided = ELISION.match(w)
    if elided and forms.lang == "en":
        # English has no elided article: "don't" is one word, not "t", and
        # "dog's" is about "dog" ("it's" is not about "it").
        if w.endswith("'s") and w not in S_CONTRACTIONS:
            terms.append(w[:-2])
        terms.append(w)
    elif elided:
        if forms.glosses(w):
            terms.append(w)
        terms.append(elided.group(2))
    else:
        terms.append(w)
        if forms.italian and not verb_context:
            # A gender or number form of an adjective or noun: "scema" is
            # also scemo, though the dictionary only answers with scemare.
            terms.extend(_word_lemmas(forms, w))
    if reflexive and not reflexive["certain"]:
        terms.append(reflexive["lemma"])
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


# ---------------------------------------------------------------------------
# Reflexive verbs. "Ti alzi" is alzarsi, "ti raggiungo" is raggiungere: the
# pronoun is reflexive when it is the subject's own person (ti + tu), and an
# object otherwise (ti + io). Enclitic infinitives follow the verb they hang
# on: "devi prepararti" (tu + ti) is prepararsi, "posso aiutarti" (io + ti)
# is aiutare; with no such verb in sight both readings are offered.

REFLEXIVE_PRONOUNS = {"mi": ("1", "singolare"), "ti": ("2", "singolare"), "si": ("3", ""),
                      "ci": ("1", "plurale"), "vi": ("2", "plurale")}
ELIDED_PRONOUN = re.compile(r"^([mtscv])'(.+)$")  # m'alzo, s'accorge, c'incontriamo
# Words between a verb and the infinitive hanging on it ("non devi mai prepararti").
BETWEEN_VERB_AND_INFINITIVE = {"non", "mai", "più", "anche", "già", "ancora", "proprio",
                               "sempre", "pure", "ben", "bene", "subito", "prima"}
MODALS = {"dovere", "potere", "volere", "sapere"}


# Pronouns that only ever stand before a verb. "la", "le", "lo", "li" and
# "gli" are left out: they are also articles ("la porta" is the door).
CLITICS_BEFORE_VERB = {"mi", "ti", "ci", "vi", "si", "ne", "non"}
# "me lo dice", "te la porto", "se ne va": the first pronoun of a pair.
CLITIC_PAIR = {"me", "te", "ce", "ve", "se", "glie"}


def _word_lemmas(forms, word):
    """Adjectives and nouns word is a form of ("scema" -> scemo, "belle" ->
    bello): no verbs, and no past participle's adjective ("tentata" ->
    tentato, already the verb tentare)."""
    found = []
    for lemma, description in forms.lookup(word):
        if (lemma == word or forms.label(description) or not forms.glosses(lemma)
                or not _main_lemma(forms, lemma)):
            continue
        if any(_participle(forms.label(d)) for _, d in forms.lookup(lemma)):
            continue
        found.append(lemma)
    return list(dict.fromkeys(found))


def _main_lemma(forms, lemma):
    """Not only a variant of another word ("dicere": Romanesco for dire)."""
    glosses = [g for _, gs in forms.glosses(lemma) for g in gs]
    return not glosses or not all(" form of " in f" {g.lower()} " for g in glosses)


def _verb_context(tokens, at):
    """The token before position at says a verb follows."""
    if at == 0:
        return False
    previous = tokens[at - 1]
    if previous in CLITICS_BEFORE_VERB:
        return True
    return previous in {"lo", "la", "li", "le", "ne"} and at >= 2 and tokens[at - 2] in CLITIC_PAIR


def _agrees(pronoun, label_text):
    """'ti' and 'indicativo presente · 2ª persona singolare' -> True."""
    person, number = REFLEXIVE_PRONOUNS[pronoun]
    detail = label_text.partition(" · ")[2]
    persons = set(re.findall(r"(\d)ª", detail))
    return person in persons and (not number or number in detail)


def _finite(forms, token):
    """Readings of token that have a person ("devi" -> 2ª persona singolare)."""
    return [r for r in _verb_readings(forms, token) if "persona" in r[1]]


def reflexive_infinitive(lemma):
    """alzare -> alzarsi, porre -> porsi; None for anything else."""
    if lemma.endswith("rsi"):
        return lemma
    if lemma.endswith("rre"):
        return lemma[:-2] + "si"
    if lemma.endswith("re"):
        return lemma[:-1] + "si"
    return None


def _base_of(forms, reflexive):
    """alzarsi -> alzare, porsi -> porre (whichever Wiktionary knows)."""
    stem = reflexive[:-2]
    return next((b for b in (stem + "e", stem + "re") if forms.glosses(b)), stem + "e")


def _reflexive_of(forms, lemmas):
    """The first reflexive infinitive Wiktionary has an entry for."""
    for lemma in lemmas:
        reflexive = reflexive_infinitive(lemma)
        if reflexive and reflexive != lemma and forms.glosses(reflexive):
            return reflexive
    return None


def reflexive_reading(word, sentence="", forms=None):
    """The reflexive verb a word belongs to in its sentence, or None.
    -> {"lemma": "alzarsi", "pronoun": "ti", "certain": True,
        "kind": "finite" | "infinitive" | "gerund" | "imperative",
        "verb": the token carrying the tense, "base": "alzare"}
    certain is False when nothing in the sentence decides it."""
    forms = forms or Forms()
    if not forms.italian or forms.db is None or not word:
        return None
    w = word.lower().replace("’", "'")
    tokens = [t.lower().replace("’", "'") for t in TOKEN.findall(sentence or "")]
    at = tokens.index(w) if w in tokens else None

    # Elided pronoun inside the word: "m'alzo".
    elided = ELIDED_PRONOUN.match(w)
    if elided:
        pronoun, verb = elided.group(1) + "i", elided.group(2)
        return _proclitic(forms, pronoun, verb, [r for r in _finite(forms, verb)])

    # Enclitic pronoun: "prepararti", "alzandomi".
    tail = w[-2:]
    if tail in REFLEXIVE_PRONOUNS and len(w) > 4:
        stem = w[:-2]
        lemma = stem + "si"
        # A word that is a verb form of its own is not an infinitive with a
        # pronoun: "porti" is portare (tu porti), not porre + ti.
        own = [l for l, d in forms.lookup(w) if l != lemma and forms.label(d)]
        if stem.endswith("r") and not own:  # infinitive: prepararti, tradurti
            if not forms.glosses(lemma):
                return None
            base = _base_of(forms, lemma)
            certain = tail == "si" or None
            if certain is None and at is not None:
                for back in range(1, 5):
                    if at - back < 0:
                        break
                    token = tokens[at - back]
                    if token in BETWEEN_VERB_AND_INFINITIVE:
                        continue
                    readings = _finite(forms, token)
                    if readings:
                        if not any(_agrees(tail, r[1]) for r in readings):
                            return None  # "posso aiutarti": ti is an object
                        certain = True
                        break
            return {"lemma": lemma, "pronoun": tail, "certain": bool(certain),
                    "kind": "infinitive", "verb": w, "base": base}
        if stem.endswith("ndo"):  # gerund: alzandomi
            lemmas = [l for l, d in forms.lookup(stem) if "gerund" in d.lower()]
            lemma = _reflexive_of(forms, lemmas)
            if lemma:
                return {"lemma": lemma, "pronoun": tail, "certain": tail == "si",
                        "kind": "gerund", "verb": w, "base": lemmas[0]}

    # Imperative with its pronoun, listed as such: alzati, alzatevi, alziamoci.
    imperatives = [(l, d) for l, d in forms.lookup(w)
                   if l.endswith("rsi") and "imperative" in d and "negative" not in d]
    if imperatives:
        after_aux = at is not None and at > 0 and any(
            r[0] in AUXILIARIES for r in _verb_readings(forms, tokens[at - 1]))
        if not after_aux:  # "si sono alzati": a participle, see below
            lemma = imperatives[0][0]
            return {"lemma": lemma, "pronoun": w[-2:] if w[-2:] in REFLEXIVE_PRONOUNS else "ti",
                    "certain": True, "kind": "imperative", "verb": w,
                    "base": _base_of(forms, lemma)}

    if at is None or at == 0:
        return None
    previous = tokens[at - 1]
    # "mi alzo"
    if previous in REFLEXIVE_PRONOUNS:
        return _proclitic(forms, previous, w, _finite(forms, w))
    # "mi sono alzato": the pronoun goes with the auxiliary.
    if at >= 2 and tokens[at - 2] in REFLEXIVE_PRONOUNS:
        aux = [r for r in _finite(forms, previous) if r[0] == "essere"]
        if aux:
            participle = [r[0] for r in _verb_readings(forms, w) if _participle(r[1])]
            return _proclitic(forms, tokens[at - 2], w, aux, lemmas=participle, kind="compound")
        # "mi devo preparare": the pronoun climbs onto the modal.
        modal = [r for r in _finite(forms, previous) if r[0] in MODALS]
        if modal and w.endswith("re"):
            lemma = reflexive_infinitive(w)
            if lemma and forms.glosses(lemma):
                if not any(_agrees(tokens[at - 2], r[1]) for r in modal):
                    return None
                return {"lemma": lemma, "pronoun": tokens[at - 2], "certain": True,
                        "kind": "infinitive", "verb": w, "base": w}
    return None


def _proclitic(forms, pronoun, verb, readings, lemmas=None, kind="finite"):
    """Pronoun before a finite verb: reflexive only if their persons agree."""
    # "Mi porti un caffè?" is tu porti; the subjunctive that would agree with
    # "mi" only counts when the verb has no other reading.
    plain = [r for r in readings if not r[1].startswith("congiuntivo")]
    agreeing = [r for r in (plain or readings) if _agrees(pronoun, r[1])]
    if not agreeing:
        return None
    lemmas = lemmas or list(dict.fromkeys(r[0] for r in agreeing))
    if any(l.endswith("rsi") for l in lemmas):
        return None  # already the reflexive verb ("mi accorgo": accorgersi)
    lemma = _reflexive_of(forms, lemmas)
    if not lemma:
        return None
    return {"lemma": lemma, "pronoun": pronoun, "certain": True, "kind": kind,
            "verb": verb, "base": lemmas[0]}


def describe_reflexive(word, sentence, found, forms):
    """'ti alzi → indicativo presente · 2ª persona singolare (riflessivo)'."""
    kind, pronoun, verb = found["kind"], found["pronoun"], found["verb"]
    if kind == "infinitive":
        return f"{word} → infinito (riflessivo)"
    if kind == "gerund":
        return f"{word} → gerundio (riflessivo)"
    if kind == "imperative":
        labels = [label(d) for l, d in forms.lookup(verb)
                  if l == found["lemma"] and "negative" not in d]
        return f"{word} → {_join([l for l in labels if l])} (riflessivo)"
    if kind == "compound":
        text = describe(verb, sentence, found["base"], forms)
        phrase = text.split(" → ")[0]
        return f"{pronoun} {text} (riflessivo)" if not phrase.startswith(pronoun) else f"{text} (riflessivo)"
    readings = [r for r in _verb_readings(forms, verb, found["base"]) if _agrees(pronoun, r[1])]
    if not readings:
        return ""
    text = describe(verb, sentence, found["base"], forms, readings)
    return f"{pronoun} {text} (riflessivo)"


def analyse(word, sentence="", lemma=None, forms=None):
    """-> {"text": "ha tentato → passato prossimo · 3ª persona singolare",
           "lemma": "tentare", "compound": True}; text is "" if unknown."""
    forms = forms or Forms()
    if lemma and not forms.italian and word.lower() == lemma.lower():
        # The card is about the word as it stands. A form spelled the same
        # belongs to another entry: "grove" the wood is no past of "grave".
        return {"text": "", "lemma": lemma, "compound": False}
    if lemma and lemma.lower().endswith("rsi") and forms.italian:
        found = reflexive_reading(word, sentence, forms)
        if found and found["lemma"] == lemma.lower():
            text = describe_reflexive(word, sentence, found, forms)
            return {"text": text, "lemma": found["lemma"], "compound": False}
    readings = _verb_readings(forms, word, lemma)
    if not readings and lemma and forms.italian:
        regular = _regular_participle(word, lemma)
        readings = [(lemma.lower(), regular)] if regular else []
    if not readings:
        return {"text": "", "lemma": lemma, "compound": False}
    text = describe(word, sentence, lemma, forms, readings)
    lemmas = list(dict.fromkeys(r[0] for r in readings))
    compound = " → " in text and " " in text.split(" → ")[0]
    # A card about a noun ("porta" the door, "volta" the time) is no
    # participle, even if Wiktionary also lists it as one ("porta": feminine
    # of "porto", participle of porgere). A compound tense still is ("l'ho
    # vista"), and an adjective keeps it ("mancato").
    if (not compound and forms.italian and lemma and word.lower() == lemma.lower()
            and all(_participle(r[1]) for r in readings)):
        pos = forms.lemma_pos(word)
        if "n" in pos and not pos & {"v", "adj"}:
            return {"text": "", "lemma": lemma, "compound": False}
    return {"text": text, "lemma": lemmas[0] if len(lemmas) == 1 else lemma,
            "compound": compound}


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
                # "l'ho vista", "m'ha detto": the auxiliary behind an elided pronoun.
                aux = re.sub(r"^[lmtscv]['’]", "", aux, flags=re.IGNORECASE)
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
