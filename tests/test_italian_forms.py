"""Run with: python3 tests/test_italian_forms.py

Needs data/it-forms.sqlite (python3 tools/build_forms.py <kty-it-en dir>);
skipped otherwise. label() and the regular-participle rule are tested
without it.
"""

import os
import pathlib
import sqlite3
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from italian_forms import (DB_PATH, Forms, _regular_participle, analyse,  # noqa: E402
                           candidate_terms, label, reflexive_reading)

HAS_DATA = os.path.exists(DB_PATH)


class EnglishApostropheTests(unittest.TestCase):
    def test_no_elision(self):
        forms = Forms("/nonexistent", "en")
        self.assertEqual(candidate_terms("don't", "", forms), ["don't"])
        self.assertEqual(candidate_terms("dog\u2019s", "", forms), ["dog", "dog's"])
        self.assertEqual(candidate_terms("it's", "", forms), ["it's"])


class EnglishFormTests(unittest.TestCase):
    def setUp(self):
        self.forms = Forms("/nonexistent", "en")
        self.forms.db = sqlite3.connect(":memory:")
        self.forms.db.execute("create table forms (form, lemma, description)")
        self.forms.db.executemany("insert into forms values (?, ?, ?)", [
            ("grove", "grave", "simple past"), ("gave", "give", "simple past")])

    def test_word_as_it_stands_has_no_form(self):
        self.assertEqual(analyse("grove", "", "grove", self.forms)["text"], "")
        self.assertEqual(analyse("Grove", "", "grove", self.forms)["text"], "")

    def test_inflected_word_keeps_its_form(self):
        self.assertEqual(analyse("gave", "", "give", self.forms)["text"], "gave → simple past")


class WordLemmaTests(unittest.TestCase):
    """"scema" is scemare's present and scemo's feminine: both are readings."""

    def setUp(self):
        self.forms = Forms("/nonexistent", "it")
        self.forms.db = sqlite3.connect(":memory:")
        self.forms.db.execute("create table forms (form, lemma, description)")
        self.forms.db.execute("create table glosses (word, pos, glosses)")
        self.forms.db.executemany("insert into forms values (?, ?, ?)", [
            ("scema", "scemare", "third-person singular present indicative"),
            ("scema", "scemo", "feminine singular"),
            ("tentata", "tentato", "feminine singular"),
            ("tentato", "tentare", "past participle")])
        self.forms.db.executemany("insert into glosses values (?, ?, ?)", [
            ("scemare", "v", '["to lessen"]'), ("scemo", "adj", '["stupid"]'),
            ("tentato", "adj", '["attempted"]'), ("tentare", "v", '["to try"]')])

    def test_adjective_after_the_word(self):
        self.assertEqual(candidate_terms("scema", "grassa, brutta e scema", self.forms),
                         ["scema", "scemo"])

    def test_participle_adjective_left_out(self):
        self.assertEqual(candidate_terms("tentata", "ha tentata la fuga", self.forms), ["tentata"])


class LabelTests(unittest.TestCase):
    def test_labels(self):
        self.assertEqual(label("first-person singular conditional"),
                         "condizionale presente · 1ª persona singolare")
        self.assertEqual(label("third-person plural imperfect subjunctive"),
                         "congiuntivo imperfetto · 3ª persona plurale")
        self.assertEqual(label("third-person singular past indicative historic"),
                         "passato remoto · 3ª persona singolare")
        self.assertEqual(label("past participle"), "participio passato")
        self.assertEqual(label("feminine plural"), "")  # not a verb form

    def test_regular_participle(self):
        self.assertEqual(_regular_participle("sfracassato", "sfracassare"),
                         "participio passato · maschile singolare")
        self.assertEqual(_regular_participle("finite", "finire"),
                         "participio passato · femminile plurale")
        self.assertEqual(_regular_participle("tentativo", "tentare"), "")


@unittest.skipUnless(HAS_DATA, "data/it-forms.sqlite not built")
class AnalyseTests(unittest.TestCase):
    forms = Forms() if HAS_DATA else None

    def text(self, word, sentence, lemma):
        return analyse(word, sentence, lemma, self.forms)["text"]

    def test_simple_tenses(self):
        self.assertEqual(self.text("tenterei", "io tenterei", "tentare"),
                         "tenterei → condizionale presente · 1ª persona singolare")
        self.assertEqual(self.text("fece", "fece una smorfia", "fare"),
                         "fece → passato remoto · 3ª persona singolare")
        self.assertEqual(self.text("andrò", "domani andrò", "andare"),
                         "andrò → futuro semplice · 1ª persona singolare")

    def test_final_accent(self):
        # the data stores "russò" as "russo"
        self.assertEqual(self.text("russo", "non russo", "russare"),
                         "russo → indicativo presente · 1ª persona singolare")
        self.assertEqual(self.text("russò", "russò", "russare"),
                         "russò → passato remoto · 3ª persona singolare")

    def test_compound_tenses(self):
        self.assertEqual(self.text("tentato", "abbiamo tentato", "tentare"),
                         "abbiamo tentato → passato prossimo · 1ª persona plurale")
        self.assertEqual(self.text("tentato", "avevo già tentato tutto", "tentare"),
                         "avevo già tentato → trapassato prossimo · 1ª persona singolare")
        self.assertEqual(self.text("tentato", "se avessimo tentato", "tentare"),
                         "avessimo tentato → congiuntivo trapassato · 1ª persona plurale")
        self.assertEqual(self.text("andati", "sono andati via", "andare"),
                         "sono andati → passato prossimo · 3ª persona plurale")

    def test_adjective_use_and_lemma(self):
        found = analyse("mancato", "mi è mancato molto", "mancato", self.forms)
        self.assertTrue(found["compound"])
        self.assertEqual(found["lemma"], "mancare")
        self.assertEqual(self.text("mancato", "un tentativo mancato", None),
                         "mancato → participio passato")
        self.assertEqual(self.text("mancato", "un tentativo mancato", "mancato"),
                         "mancato → participio passato")

    def test_noun_is_no_participle(self):
        # "porta" is also the feminine of "porto", participle of porgere
        self.assertEqual(self.text("porta", "la porta è aperta", "porta"), "")
        self.assertEqual(self.text("volta", "una volta ero felice", "volta"), "")
        self.assertEqual(self.text("coperta", "una coperta calda", "coperta"), "")
        # a compound tense is still a verb, also behind an elided pronoun
        found = analyse("vista", "L'ho vista ieri.", "vista", self.forms)
        self.assertEqual(found["text"], "L'ho vista → passato prossimo · 1ª persona singolare")
        self.assertEqual(found["lemma"], "vedere")


@unittest.skipUnless(HAS_DATA, "data/it-forms.sqlite not built")
class ReflexiveTests(unittest.TestCase):
    forms = Forms() if HAS_DATA else None

    def lemma(self, word, sentence):
        found = reflexive_reading(word, sentence, self.forms)
        return found and (found["lemma"], found["certain"])

    def test_pronoun_agrees_with_the_verb(self):
        self.assertEqual(self.lemma("alzi", "Ti alzi presto?"), ("alzarsi", True))
        self.assertEqual(self.lemma("lavo", "Mi lavo le mani."), ("lavarsi", True))
        self.assertEqual(self.lemma("trovano", "Le chiavi si trovano qui."), ("trovarsi", True))
        self.assertEqual(self.lemma("alzato", "Mi sono alzato tardi."), ("alzarsi", True))
        self.assertEqual(self.lemma("m'alzo", "M'alzo alle sette."), ("alzarsi", True))

    def test_pronoun_is_an_object(self):
        self.assertIsNone(self.lemma("raggiungo", "Ti raggiungo dopo."))
        self.assertIsNone(self.lemma("lavo", "Ti lavo la macchina."))
        self.assertIsNone(self.lemma("porti", "Mi porti un caffè?"))  # tu porti, not the subjunctive
        self.assertIsNone(self.lemma("accorgo", "Mi accorgo ora."))  # already accorgersi

    def test_enclitic_infinitive_follows_its_verb(self):
        self.assertEqual(self.lemma("prepararti", "Devi prepararti."), ("prepararsi", True))
        self.assertEqual(self.lemma("preparare", "Mi devo preparare."), ("prepararsi", True))
        self.assertIsNone(self.lemma("aiutarti", "Posso aiutarti?"))
        self.assertIsNone(self.lemma("tenermi", "Resta qui per tenermi compagnia."))
        # nothing decides it: offered after the plain verb
        self.assertEqual(self.lemma("prepararti", "Per prepararti meglio, leggi."), ("prepararsi", False))

    def test_imperative(self):
        self.assertEqual(self.lemma("alzati", "Alzati, è tardi!"), ("alzarsi", True))
        self.assertEqual(self.text("alzati", "Alzati, è tardi!", "alzarsi"),
                         "alzati → imperativo · 2ª persona singolare (riflessivo)")

    def test_form_text(self):
        self.assertEqual(self.text("alzato", "Mi sono alzato tardi.", "alzarsi"),
                         "mi sono alzato → passato prossimo · 1ª persona singolare (riflessivo)")
        self.assertEqual(self.text("prepararti", "Devi prepararti.", "prepararsi"),
                         "prepararti → infinito (riflessivo)")

    def test_order_of_readings(self):
        self.assertEqual(candidate_terms("alzi", "Ti alzi presto?", self.forms),
                         ["alzarsi", "alzare", "alzi"])
        self.assertEqual(candidate_terms("prepararti", "Per prepararti meglio, leggi.", self.forms),
                         ["prepararti", "prepararsi"])
        # ti is an object here: the plain verb, no reflexive reading
        self.assertEqual(candidate_terms("raggiungo", "Ti raggiungo dopo.", self.forms),
                         ["raggiungere", "raggiungo"])

    def text(self, word, sentence, lemma):
        return analyse(word, sentence, lemma, self.forms)["text"]


@unittest.skipUnless(HAS_DATA, "data/it-forms.sqlite not built")
class VerbAfterPronounTests(unittest.TestCase):
    forms = Forms() if HAS_DATA else None

    def terms(self, word, sentence):
        return candidate_terms(word, sentence, self.forms)

    def test_pronoun_makes_it_a_verb(self):
        self.assertEqual(self.terms("manca", "Mi manca molto."), ["mancare", "manca"])
        self.assertEqual(self.terms("serve", "Mi serve una mano."), ["servire", "serve"])
        self.assertEqual(self.terms("conto", "Ti conto una storia."), ["contare", "conto"])
        self.assertEqual(self.terms("manca", "Non manca niente."), ["mancare", "manca"])
        self.assertEqual(self.terms("porta", "Me la porta domani."), ["portare", "porta"])
        self.assertEqual(self.terms("porti", "Mi porti un caffè?"), ["portare", "porti"])
        self.assertEqual(self.terms("dico", "Ti dico la verità."), ["dire", "dico"])

    def test_article_is_not_a_pronoun(self):
        self.assertEqual(self.terms("conto", "Il conto, per favore."), ["conto"])
        self.assertNotIn("portare", self.terms("porta", "La porta è aperta."))


if __name__ == "__main__":
    unittest.main()
