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


# Adverbs that come between a verb and the rest of its phrase: "ne vale sempre
# la pena" is still valere la pena.
ADVERBS_INSIDE_PHRASE = {"sempre", "mai", "più", "anche", "già", "ancora", "proprio", "pure",
                         "davvero", "veramente", "quasi", "spesso", "forse", "solo", "soltanto",
                         "almeno", "assolutamente", "certamente", "sicuramente", "comunque",
                         "però", "invece", "ormai", "subito", "molto", "tanto", "troppo", "poco"}


def _without_adverbs(forms, tokens, at):
    """(tokens, at) less the adverbs right after a verb; the word at position
    at always stays."""
    kept, here, after_verb = [], at, False
    for k, token in enumerate(tokens):
        if after_verb and k != at and token in ADVERBS_INSIDE_PHRASE:
            continue
        if k == at:
            here = len(kept)
        kept.append(token)
        after_verb = bool(_verb_readings(forms, token)) or bool(CLITIC_INFINITIVE.search(token))
    return kept, here


def _phrase_variants(forms, span):
    """The words as they stand, then with one verb back to its infinitive."""
    variants = [" ".join(span)]
    for k, token in enumerate(span):
        lemmas = [lemma for lemma, text in _verb_readings(forms, token) if not _participle(text)]
        bare = CLITIC_INFINITIVE.sub("re", token) if forms.italian else token  # farne -> fare
        if bare != token:
            lemmas.append(bare)
        for lemma in dict.fromkeys(lemmas):
            variants.append(" ".join(span[:k] + [lemma] + span[k + 1:]))
    return variants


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
        readings = [(tokens, at)]
        if forms.italian:
            closed = _without_adverbs(forms, tokens, at)
            if closed[0] != tokens:
                readings.append(closed)
        for size in range(5, 1, -1):
            for words, here in readings:
                for start in range(max(0, here - size + 1), here + 1):
                    span = words[start:start + size]
                    if len(span) < size:
                        continue
                    for phrase in _phrase_variants(forms, span):
                        if phrase not in terms and forms.glosses(phrase):
                            terms.append(phrase)
    terms = terms[:2]
    # The reflexive verb: before the word when the sentence says so ("ti
    # alzi" -> alzarsi), after it when it only might be ("per prepararti").
    reflexive = reflexive_reading(word, sentence, forms) if forms.italian else None
    # "c'entra" -> entrarci; "ci tengo" -> tenere, then tenerci.
    pronominal = pronominal_reading(word, sentence, forms) if forms.italian else None
    if pronominal and pronominal["certain"]:
        terms.append(pronominal["lemma"])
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
    if pronominal and pronominal["lemma"] == w:
        terms.append(pronominal["base"])  # "pensarci": pensare too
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
    if pronominal:
        terms.append(pronominal["lemma"])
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
# is aiutare; with no such verb in sight both readings are offered. With "ne"
# the verb may be one of its own: "me ne vado" is andarsene.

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
# The reflexive pronoun before another one: "me le sono lavate".
PAIRED_REFLEXIVE = {"me": "mi", "te": "ti", "se": "si", "ce": "ci", "ve": "vi"}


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


def _with_ne(forms, lemmas):
    """andare -> andarsene, fregare -> fregarsene: verbs of their own, with
    their own entry. None for a mere "compound of ... with ne"."""
    for lemma in lemmas:
        reflexive = reflexive_infinitive(lemma)
        if reflexive and forms.glosses(reflexive[:-1] + "ene"):
            return reflexive[:-1] + "ene"
    return None


ENCLITIC_NE = re.compile(r"^(.+)(me|te|se|ce|ve)ne$")


def _enclitic_ne(forms, w, tokens, at):
    """andarmene, andandosene, andatosene, vattene -> andarsene, or None."""
    imperatives = [l for l, d in forms.lookup(w)
                   if l.endswith("rsene") and "imperative" in d and "negative" not in d
                   and forms.glosses(l)]
    match = ENCLITIC_NE.match(w)
    if not match:
        return None
    stem, pronoun = match.group(1), PAIRED_REFLEXIVE[match.group(2)]
    found = {"pronoun": pronoun, "certain": True, "verb": w}
    if stem.endswith("r") and forms.glosses(stem + "sene"):
        lemma = stem + "sene"
        found.update(lemma=lemma, base=_base_of(forms, stem + "si"), kind="infinitive")
        if at is not None:
            if pronoun == "ti" and tokens[:at] == ["non"]:  # "non andartene!"
                return {**found, "kind": "negative imperative", "phrase": f"non {w}"}
            back = _back(tokens, at)
            modal = [r for r in _finite(forms, tokens[back]) if r[0] in MODALS] if back >= 0 else []
            if modal and not any(_agrees(pronoun, r[1]) for r in modal):
                return None  # "vuole farmene una copia": me is an object
        return found
    for kind, wanted in (("gerund", "gerund"), ("participle", "past participle")):
        bases = [l for l, d in forms.lookup(stem) if wanted in d.lower()]
        lemma = _with_ne(forms, bases)
        if lemma:
            return {**found, "lemma": lemma, "base": bases[0], "kind": kind}
    if imperatives:
        return {**found, "lemma": imperatives[0], "kind": "imperative",
                "base": _base_of(forms, imperatives[0][:-3] + "i")}
    return None


def reflexive_reading(word, sentence="", forms=None):
    """The reflexive verb a word belongs to in its sentence, or None.
    -> {"lemma": "alzarsi", "pronoun": "ti", "certain": True,
        "kind": "finite" | "compound" | "infinitive" | "gerund" |
                "participle" | "imperative" | "negative imperative",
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

    # Two enclitic pronouns: "andarmene", "vattene".
    pronominal = _enclitic_ne(forms, w, tokens, at)
    if pronominal:
        return pronominal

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

    # Participle with its pronoun: "svegliatomi", "accortosi" ("vestiti" and
    # "partiti" are words of their own).
    if tail in REFLEXIVE_PRONOUNS and len(w) > 4 and not forms.lookup(w) and not forms.lemma_pos(w):
        lemma, base = _participle_reflexive(forms, w[:-2])
        if lemma:
            return {"lemma": lemma, "pronoun": tail, "certain": True,
                    "kind": "participle", "verb": w, "base": base}

    if at is None or at == 0:
        return None
    previous = tokens[at - 1]
    # "mi alzo"
    if previous in REFLEXIVE_PRONOUNS:
        return _proclitic(forms, previous, w, _finite(forms, w)) or _climbed(forms, tokens, at)
    # "me ne vado": andarsene; "me ne compro due" stays comprare.
    if previous == "ne" and at >= 2 and tokens[at - 2] in PAIRED_REFLEXIVE:
        found = _proclitic(forms, PAIRED_REFLEXIVE[tokens[at - 2]], w, _finite(forms, w), _with_ne)
        if found:
            return {**found, "phrase": f"{tokens[at - 2]} ne"}
    return _climbed(forms, tokens, at)


def _participle_reflexive(forms, word, ne=False):
    """alzato -> (alzarsi, alzare), accorto -> (accorgersi, accorgere); with
    ne, andato -> (andarsene, andare) if there is such a verb."""
    if ne:
        bases = [r[0] for r in _verb_readings(forms, word) if _participle(r[1])]
        lemma = _with_ne(forms, bases)
        if lemma:
            return lemma, bases[0]
    for lemma in dict.fromkeys(r[0] for r in _verb_readings(forms, word) if _participle(r[1])):
        if lemma in {"essere", "stare"}:  # "ci siamo già stati": been there
            continue
        if lemma.endswith("rsi"):
            return lemma, _base_of(forms, lemma)
        reflexive = _reflexive_of(forms, [lemma])
        if reflexive:
            return reflexive, lemma
    return None, None


def _back(tokens, at):
    """Position of the word before at, adverbs skipped ("sono già alzato");
    -1 at the start of the sentence."""
    at -= 1
    while at >= 0 and tokens[at] in ADVERBS_BETWEEN:
        at -= 1
    return at


def _pronoun_before(tokens, at):
    """The reflexive pronoun of the auxiliary at position at.
    -> (pronoun, the auxiliary without it, the object pronoun between them,
    where the phrase starts), or None. "mi sono", "s'è", "me le sono",
    "me ne sono", "se n'è", "se l'è"."""
    token = tokens[at]
    elided = ELIDED_PRONOUN.match(token)
    if elided:
        return elided.group(1) + "i", elided.group(2), "", at
    pair = re.match(r"^([ln])'(.+)$", token)
    if pair:
        if at >= 1 and tokens[at - 1] in PAIRED_REFLEXIVE:
            return (PAIRED_REFLEXIVE[tokens[at - 1]], pair.group(2),
                    "ne" if pair.group(1) == "n" else "l'", at - 1)
        return None
    if at >= 1 and tokens[at - 1] in REFLEXIVE_PRONOUNS:
        return tokens[at - 1], token, "", at - 1
    if at >= 2 and tokens[at - 1] in {"lo", "la", "li", "le", "ne"} and tokens[at - 2] in PAIRED_REFLEXIVE:
        return PAIRED_REFLEXIVE[tokens[at - 2]], token, tokens[at - 1], at - 2
    return None


def _climbed(forms, tokens, at):
    """The pronoun stands with the auxiliary or modal, not with the word:
    "mi sono già alzato", "mi sto alzando", "mi sono dovuto alzare"."""
    w = tokens[at]
    # "non te ne andare"
    if tokens[max(0, at - 3):at] == ["non", "te", "ne"] and w.endswith("re"):
        lemma = _with_ne(forms, [w])
        if lemma:
            return {"lemma": lemma, "pronoun": "ti", "certain": True, "kind": "negative imperative",
                    "verb": w, "base": w, "phrase": f"non te ne {w}"}
    # "non ti alzare": the negative imperative, always tu + ti.
    if (at >= 2 and tokens[at - 1] == "ti" and tokens[at - 2] == "non" and w.endswith("re")):
        lemma = reflexive_infinitive(w)
        if lemma and forms.glosses(lemma):
            return {"lemma": lemma, "pronoun": "ti", "certain": True,
                    "kind": "negative imperative", "verb": w, "base": w,
                    "phrase": f"non ti {w}"}

    back = _back(tokens, at)
    if back < 0:
        return None
    # "dopo essermi alzato", "essendosi alzato", "essersene andato"
    enclitic = re.match(r"^(esser|essendo)(?:(mi|ti|si|ci|vi)|(me|te|se|ce|ve)ne)$", tokens[back])
    if enclitic:
        participle, base = _participle_reflexive(forms, w, ne=bool(enclitic.group(3)))
        if not participle:
            return None
        tense = "infinito" if enclitic.group(1) == "esser" else "gerundio"
        return {"lemma": participle, "pronoun": enclitic.group(2) or PAIRED_REFLEXIVE[enclitic.group(3)],
                "certain": True,
                "kind": "compound", "verb": w, "base": base,
                "phrase": " ".join(tokens[back:at + 1]), "tense": COMPOUND[tense], "persons": []}

    if any(_participle(r[1]) for r in _verb_readings(forms, w)):
        kind, auxiliaries = "compound", {"essere"}
    elif w.endswith("ndo"):
        kind, auxiliaries = "gerund", {"stare"}
    elif w.endswith("re"):
        kind, auxiliaries = "infinitive", MODALS
        # "mi sono dovuto alzare": essere before the modal's participle.
        if any(r[0] in MODALS and _participle(r[1]) for r in _verb_readings(forms, tokens[back])):
            back, auxiliaries = _back(tokens, back), {"essere"}
    else:
        return None
    before = _pronoun_before(tokens, back) if back >= 0 else None
    if not before:
        return None
    pronoun, auxiliary, between, start = before
    ne = between == "ne"  # "me ne sono andato": andarsene, not andarsi
    if kind == "compound":
        lemma, base = _participle_reflexive(forms, w, ne)
    else:
        bases = [w] if kind == "infinitive" else [
            l for l, d in forms.lookup(w) if "gerund" in d.lower()]
        lemma = (ne and _with_ne(forms, bases)) or _reflexive_of(forms, bases)
        base = bases[0] if bases else None
    if not lemma:
        return None
    agreeing = [r for r in _finite(forms, auxiliary)
                if r[0] in auxiliaries and _agrees(pronoun, r[1])]
    if not agreeing:
        return None
    found = {"lemma": lemma, "pronoun": pronoun, "certain": True, "kind": kind,
             "verb": w, "base": base}
    if kind != "compound":
        return found
    person, number = REFLEXIVE_PRONOUNS[pronoun]
    # The participle agrees with the subject: "mi sono piaciuti" is loro. With
    # an object pronoun it agrees with that one ("me le sono lavate").
    if not between and number and (w[-1] in "ie") != (number == "plurale"):
        return None
    tenses = {r[1].partition(" · ")[0] for r in agreeing}
    tense = next((t for t in AUX_PREFERENCE if t in tenses), "")
    if tense not in COMPOUND:
        return None
    numbers = [number] if number else [n for n in ("singolare", "plurale") if any(
        r[1].startswith(tense + " · ") and n in r[1] for r in agreeing)]
    return {**found, "phrase": " ".join(tokens[start:at + 1]), "tense": COMPOUND[tense],
            "persons": [f"{person}ª persona {n}" for n in numbers]}


def _proclitic(forms, pronoun, verb, readings, find=None):
    """Pronoun before a finite verb: reflexive only if their persons agree."""
    # "Mi porti un caffè?" is tu porti; the subjunctive that would agree with
    # "mi" only counts when the verb has no other reading.
    plain = [r for r in readings if not r[1].startswith("congiuntivo")]
    agreeing = [r for r in (plain or readings) if _agrees(pronoun, r[1])]
    if not agreeing:
        return None
    lemmas = list(dict.fromkeys(r[0] for r in agreeing))
    if not find and any(l.endswith("rsi") for l in lemmas):
        return None  # already the reflexive verb ("mi accorgo": accorgersi)
    lemma = (find or _reflexive_of)(forms, lemmas)
    if not lemma:
        return None
    return {"lemma": lemma, "pronoun": pronoun, "certain": True, "kind": "finite",
            "verb": verb, "base": lemmas[0]}


def describe_reflexive(word, sentence, found, forms):
    """'ti alzi → indicativo presente · 2ª persona singolare (riflessivo)';
    'me ne vado → ... (pronominale)' for andarsene."""
    mark = "(pronominale)" if found["lemma"].endswith("rsene") else "(riflessivo)"
    kind, pronoun, verb = found["kind"], found["pronoun"], found["verb"]
    if kind == "infinitive":
        return f"{word} → infinito {mark}"
    if kind == "gerund":
        return f"{word} → gerundio {mark}"
    if kind == "imperative":
        labels = [label(d) for l, d in forms.lookup(verb)
                  if l == found["lemma"] and "negative" not in d]
        return f"{word} → {_join([l for l in labels if l])} {mark}"
    if kind == "negative imperative":
        return f"{found['phrase']} → imperativo negativo · 2ª persona singolare {mark}"
    if kind == "participle":
        return f"{word} → participio passato {mark}"
    if kind == "compound":
        return f"{found['phrase']} → {' · '.join([found['tense'], *found['persons']])} {mark}"
    readings = [r for r in _verb_readings(forms, verb, found["base"]) if _agrees(pronoun, r[1])]
    if not readings:
        return ""
    text = describe(verb, sentence, found["base"], forms, readings)
    return f"{found.get('phrase', pronoun)} {text} {mark}"


# ---------------------------------------------------------------------------
# Verbs whose "ci" or "la" gives them a meaning of their own: "c'entra" is
# entrarci (to have to do with), "ce la faccio" farcela, "me la cavo"
# cavarsela. Only those with their own Wiktionary entry count.

ENCLITIC_CI_LA = re.compile(r"^(.+?r|.+ndo)(ci|(?:me|te|se|ce|ve)la)$")
# "ci" is mostly this verb's own; elsewhere it is as often "us" or "there"
# ("ci vede": he sees us), so the plain verb comes first.
CI_FIRST = {"entrarci", "volerci"}


def own_entry(term, forms):
    """Is term such a verb? Apple's dictionary answers it with the plain one."""
    if term.endswith("rsene"):
        return True
    return (term.endswith(("rci", "rcela", "rsela"))
            and any(pos == "v" for pos, _ in forms.glosses(term)))


def _attached(forms, base, pronouns):
    """(entrare, "ci") -> entrarci; (fare, "ce la") -> farcela;
    (cavare, "me la") -> cavarsela. None if there is no such verb."""
    reflexive = reflexive_infinitive(base)
    if not reflexive or base in AUXILIARIES and pronouns == "ci":
        return None  # "c'è", "ci sono" stay essere
    stem = reflexive[:-2]
    endings = ["ci"] if pronouns == "ci" else ["cela", "sela"] if pronouns == "ce la" else ["sela"]
    return next((stem + e for e in endings if own_entry(stem + e, forms)), None)


def _ci_la_before(tokens, at):
    """(pronouns, the verb without them, where they start), or None:
    "c'entra", "ci vuole", "ce l'ho", "me la cavo"."""
    token = tokens[at]
    if token.startswith("c'"):
        return "ci", token[2:], at
    if at >= 1 and tokens[at - 1] == "ci":
        return "ci", token, at - 1
    if at >= 1 and token.startswith("l'") and tokens[at - 1] in PAIRED_REFLEXIVE:
        return tokens[at - 1] + " la", token[2:], at - 1
    if at >= 2 and tokens[at - 1] == "la" and tokens[at - 2] in PAIRED_REFLEXIVE:
        return tokens[at - 2] + " la", token, at - 2
    return None


def _subject_agrees(lemma, pronouns, readings):
    """"me la cavo" is io; "me la fa" is somebody else's doing. The pronoun
    also settles the person of "sia", which is io, tu and lui."""
    if not lemma.endswith("sela"):
        return readings
    pronoun = PAIRED_REFLEXIVE[pronouns[:2]]
    person, number = REFLEXIVE_PRONOUNS[pronoun]
    found = []
    for base, text in readings:
        if _agrees(pronoun, text):
            tense, _, detail = text.partition(" · ")
            own = number or ("plurale" if "plurale" in detail else "singolare")
            found.append((base, f"{tense} · {person}ª persona {own}"))
    return list(dict.fromkeys(found))


def pronominal_reading(word, sentence="", forms=None):
    """The verb with "ci" or "la" a word belongs to, or None.
    -> {"lemma": "entrarci", "base": "entrare", "certain": True,
        "text": "c'entra → indicativo presente · ... (pronominale)"}
    certain is False when the plain verb is as likely."""
    forms = forms or Forms()
    if not forms.italian or forms.db is None or not word:
        return None
    w = word.lower().replace("’", "'")
    tokens = [t.lower().replace("’", "'") for t in TOKEN.findall(sentence or "")]
    if w not in tokens:
        tokens = [w]
    at = tokens.index(w)
    after = tokens[at + 1] if at + 1 < len(tokens) else ""

    def result(lemma, base, text, certain=None):
        if certain is None:
            certain = lemma in CI_FIRST or lemma.endswith("la")
        return {"lemma": lemma, "base": base, "certain": certain, "text": f"{text} (pronominale)"}

    # Attached: "entrarci", "farcela", "cavandomela", "prenditela".
    match = ENCLITIC_CI_LA.match(w)
    if match:
        stem, tail = match.groups()
        pronouns = tail if tail == "ci" else tail[:2] + " la"
        if stem.endswith("r"):
            kind, bases = "infinito", [b for b in (stem + "e", stem + "re") if forms.glosses(b)]
        else:
            kind, bases = "gerundio", [l for l, d in forms.lookup(stem) if "gerund" in d.lower()]
        for base in bases:
            lemma = _attached(forms, base, pronouns)
            if not lemma:
                continue
            certain = None
            if pronouns == "te la" and tokens[:at] == ["non"]:
                return result(lemma, base, f"non {w} → imperativo negativo · 2ª persona singolare")
            if lemma.endswith("sela") and pronouns != "se la":
                back = _back(tokens, at)
                modal = [r for r in _finite(forms, tokens[back]) if r[0] in MODALS] if back >= 0 else []
                if modal and not _subject_agrees(lemma, pronouns, modal):
                    return None  # "puoi farmela vedere": me is an object
                certain = bool(modal)
            return result(lemma, base, f"{w} → {kind}", certain)
    for lemma, _ in forms.lookup(w):
        if lemma.endswith(("rci", "rcela", "rsela")) and own_entry(lemma, forms) and "'" not in w:
            labels = [label(d) for l, d in forms.lookup(w) if l == lemma and "imperative" in d
                      and "negative" not in d]
            if any(labels):
                base = _base_of(forms, re.sub(r"(ci|cela|sela)$", "si", lemma))
                return result(lemma, base, f"{w} → {_join([l for l in labels if l])}")

    # Before a finite verb: "c'entra", "ci vuole", "ce la faccio".
    before = _ci_la_before(tokens, at)
    if before:
        pronouns, verb, start = before
        readings = [r for r in _finite(forms, verb) if not r[1].startswith("imperativo")]
        for base in dict.fromkeys(r[0] for r in readings):
            lemma = _attached(forms, base, pronouns)
            mine = lemma and _subject_agrees(lemma, pronouns, [r for r in readings if r[0] == base])
            if not mine:
                continue
            certain = None
            if lemma == "volerci":
                mine = [r for r in mine if "3ª" in r[1]]
                if not mine or _infinitive(forms, after):
                    continue  # "ci vuole aiutare": he wants to help us
                certain = after not in {"bene", "male"}  # "ci vuole bene": he loves us
            elif lemma == "avercela":
                certain = after == "con"  # "ce l'ho" alone: I have it
            return result(lemma, base, " ".join(tokens[start:at + 1]) + " → " + _join([r[1] for r in mine]),
                          certain)

    # "non te la prendere"
    if tokens[max(0, at - 3):at] == ["non", "te", "la"] and w.endswith("re"):
        lemma = _attached(forms, w, "te la")
        if lemma:
            return result(lemma, w, f"non te la {w} → imperativo negativo · 2ª persona singolare")

    # Before the auxiliary or modal: "c'è voluto", "ce l'ho fatta", "ce la posso fare".
    back = _back(tokens, at)
    before = _ci_la_before(tokens, back) if back >= 0 else None
    if not before:
        return None
    pronouns, auxiliary, start = before
    finite = _finite(forms, auxiliary)
    phrase = " ".join(tokens[start:at + 1])
    for base in dict.fromkeys(r[0] for r in _verb_readings(forms, w) if _participle(r[1])):
        lemma = _attached(forms, base, pronouns)
        if not lemma or pronouns != "ci" and w[-1] != "a":
            continue
        wanted = ({"essere"} if lemma.endswith("sela") or lemma in CI_FIRST
                  else {"avere"} if lemma.endswith("cela") else AUXILIARIES)
        mine = _subject_agrees(lemma, pronouns, [r for r in finite if r[0] in wanted])
        if lemma == "volerci":
            mine = [r for r in mine if "3ª" in r[1]]
        tenses = {r[1].partition(" · ")[0] for r in mine}
        tense = next((t for t in AUX_PREFERENCE if t in tenses), "")
        if tense not in COMPOUND:
            continue
        persons = [r[1].partition(" · ")[2] for r in mine if r[1].startswith(tense + " · ")]
        if pronouns == "ci" and mine[0][0] == "essere":  # "ci sono volute": loro
            number = "plurale" if w[-1] in "ie" else "singolare"
            persons = [p for p in persons if p.endswith(number)] or persons
        return result(lemma, base, f"{phrase} → {COMPOUND[tense]} · " + " / ".join(dict.fromkeys(persons)))
    kind, wanted = (("gerundio", {"stare"}) if w.endswith("ndo") else ("infinito", MODALS))
    bases = ([l for l, d in forms.lookup(w) if "gerund" in d.lower()] if w.endswith("ndo")
             else [w] if w.endswith("re") else [])
    for base in bases:
        lemma = _attached(forms, base, pronouns)
        if lemma and _subject_agrees(lemma, pronouns, [r for r in finite if r[0] in wanted]):
            return result(lemma, base, f"{w} → {kind}")
    return None


def _infinitive(forms, token):
    """"aiutare", "aiutarla"."""
    bare = CLITIC_INFINITIVE.sub("re", token)
    return bare.endswith("re") and any(pos == "v" for pos, _ in forms.glosses(bare))


def analyse(word, sentence="", lemma=None, forms=None):
    """-> {"text": "ha tentato → passato prossimo · 3ª persona singolare",
           "lemma": "tentare", "compound": True}; text is "" if unknown."""
    forms = forms or Forms()
    if lemma and not forms.italian and word.lower() == lemma.lower():
        # The card is about the word as it stands. A form spelled the same
        # belongs to another entry: "grove" the wood is no past of "grave".
        return {"text": "", "lemma": lemma, "compound": False}
    if lemma and lemma.lower().endswith(("rsi", "rsene")) and forms.italian:
        found = reflexive_reading(word, sentence, forms)
        if found and found["lemma"] == lemma.lower():
            text = describe_reflexive(word, sentence, found, forms)
            return {"text": text, "lemma": found["lemma"], "compound": False}
    if lemma and forms.italian and lemma.lower().endswith(("rci", "rcela", "rsela")):
        found = pronominal_reading(word, sentence, forms)
        if found and found["lemma"] == lemma.lower():
            return {"text": found["text"], "lemma": found["lemma"], "compound": False}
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
# The same without "stato": "mi sono stati dati" is a passive.
ADVERBS_BETWEEN = ((BETWEEN_AUX_AND_PARTICIPLE | BETWEEN_VERB_AND_INFINITIVE)
                   - {"stato", "stata", "stati", "state"})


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
