"""Run with: python3 tests/test_italian_forms.py

Needs data/it-forms.sqlite (python3 tools/build_forms.py <kty-it-en dir>);
skipped otherwise. label() and the regular-participle rule are tested
without it.
"""

import os
import pathlib
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from italian_forms import DB_PATH, Forms, _regular_participle, analyse, label  # noqa: E402

HAS_DATA = os.path.exists(DB_PATH)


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


if __name__ == "__main__":
    unittest.main()
