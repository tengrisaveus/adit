"""Run with: python3 tests/test_dict_format.py

The formatter is the only part that can be tested without a Mac and the
dictionaries installed, and it is also the part that keeps breaking when I
touch the XHTML handling, so it gets a few checks. The fixtures are hand
written, not copied from a real dictionary.
"""

import pathlib
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from dict_format import bold_whole_word, format_xhtml, only_form, only_phrase, phrase_labels, summarize
import safari_anki
from safari_anki import bold_selection, shorten, source_link


class SummaryTests(unittest.TestCase):
    def fixture(self, name):
        return (ROOT / "tests" / "fixtures" / name).read_bytes()

    def test_italian(self):
        s = summarize("it", self.fixture("italian.xhtml"))
        self.assertEqual(s["headword"], "provare")
        self.assertEqual(s["pronunciation"], "/proˈvare/")
        self.assertEqual(s["part_of_speech"], "verb")
        self.assertEqual(s["definition"], "<i>(tentare)</i> to try")
        self.assertEqual(s["example"], "<b>provare</b> ancora")

    def test_only_form(self):
        # "alzare" with the reflexive verb as its own section, hand written.
        xhtml = b"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns:d="http://www.apple.com/DTDs/DictionaryService-1.0.rng"><body>
<d:entry id="it-test" d:title="alzare" class="entry">
  <span class="hwg"><span class="hw">alzare</span></span>
  <span class="gramb"><span class="ps">transitive verb</span>
    <span class="semb"><span class="trg"><span class="trans">to lift</span></span></span></span>
  <span class="gramb"><span class="frmg"><span class="frm">alzarsi </span></span><span class="ps">pronominal verb</span>
    <span class="semb"><span class="trg"><span class="ind">(dal letto)</span><span class="trans">to get up</span></span></span></span>
</d:entry></body></html>"""
        s = summarize("it", only_form(xhtml, "alzarsi"))
        self.assertEqual(s["headword"], "alzarsi")
        self.assertEqual(s["part_of_speech"], "pronominal verb")
        self.assertEqual(s["definition"], "<i>(dal letto)</i> to get up")
        self.assertIsNone(only_form(xhtml, "lavarsi"))

    PHRASES = b"""<html xmlns:d="http://www.apple.com/DTDs/DictionaryService-1.0.rng"><body>
<d:entry d:title="give"><span class="hw">give</span><span class="sg"><span class="se1"><span class="pos">verb</span>
<span class="msDict"><span class="df">hand over to</span></span></span></span>
<span class="subEntryBlock t_phrasalVerbs"><span class="gp">PHRASAL VERBS</span>
<span class="subEntry"><span class="l">give up </span><span class="msDict"><span class="df">cease making an effort</span>
<span class="eg"><span class="ex">he did not give up easily</span></span></span></span>
<span class="subEntry"><span class="x_xoh">give up on | \xcb\x8con |</span><span class="msDict"><span class="df">stop having faith</span></span></span>
</span></d:entry></body></html>"""

    def test_only_phrase(self):
        cut = only_phrase(self.PHRASES, "give up")
        s = summarize("en", cut)
        self.assertEqual(s["headword"], "give up")
        self.assertEqual(s["part_of_speech"], "phrasal verb")
        self.assertEqual(s["definition"], "cease making an effort")
        self.assertNotIn("hand over", format_xhtml("en", cut))
        self.assertEqual(summarize("en", only_phrase(self.PHRASES, "give up on"))["definition"], "stop having faith")
        self.assertIsNone(only_phrase(self.PHRASES, "give in"))
        self.assertEqual(only_phrase(self.PHRASES, "give"), self.PHRASES)  # its own entry: whole

    def test_phrase_labels(self):
        self.assertEqual(phrase_labels("kick ass (or kick butt)"), {"kick ass", "kick butt"})

    def test_english(self):
        s = summarize("en", self.fixture("english.xhtml"))
        self.assertEqual(s["headword"], "sample")
        self.assertEqual(s["part_of_speech"], "noun")
        self.assertEqual(s["definition"], "<ol><li>a small example used for testing</li>"
                                          "<li>a representative portion</li></ol>")
        self.assertEqual(s["example"], "this is a <b>sample</b>")

    def test_repeated_sense_is_dropped(self):
        xhtml = self.fixture("italian.xhtml").replace(
            b'<span class="exg">',
            b'</span><span class="semb"><span class="sn">2</span>'
            b'<span class="trg"><span class="trans">to try</span></span>'
            b'<span class="trg"><span class="trans">to feel</span></span>'
            b'<span class="exg">', 1)
        s = summarize("it", xhtml)
        self.assertEqual(s["definition"], "<ol><li><i>(tentare)</i> to try</li><li>to feel</li></ol>")

    def test_bold_whole_word(self):
        self.assertEqual(bold_whole_word("he <b>frown</b>ed"), "he <b>frowned</b>")

    def test_bold_selection(self):
        self.assertEqual(bold_selection("Tom & the other one", "other"),
                         "Tom &amp; the <b>other</b> one")
        # whole words only: "art" must not match inside "start"
        self.assertEqual(bold_selection("start the art", "art"), "start the <b>art</b>")

    def test_shorten_stays_in_own_sentence(self):
        text = "Non ce la faccio più. Lui ha tentato di tutto, ma niente. Domani vedremo."
        self.assertEqual(shorten(text, "tentato", 20), "Lui ha tentato di tutto, ma niente.")
        self.assertEqual(shorten("Il dott. Rossi è arrivato. Poi è andato via.", "arrivato", 20),
                         "Il dott. Rossi è arrivato.")
        self.assertEqual(shorten("Era tardi… Sì, lo so. Ma non importa.", "so", 20), "Sì, lo so.")

    def test_shorten_keeps_clause(self):
        long = ("Ultimamente però si sono accumulati diversi segnali che mi mettono in "
                "allarme, e sinceramente non so più cosa pensare di tutta questa situazione.")
        self.assertEqual(shorten(long, "segnali", 15),
                         "Ultimamente però si sono accumulati diversi segnali che mi mettono in allarme …")
        self.assertEqual(shorten("Short one with a word.", "word", 15), "Short one with a word.")

    def test_shorten_window_without_commas(self):
        words = " ".join(f"w{i}" for i in range(40)) + " target " + " ".join(f"x{i}" for i in range(40))
        out = shorten(words, "target", 12)
        self.assertIn("target", out)
        self.assertTrue(out.startswith("… ") and out.endswith(" …"))
        self.assertEqual(len(out.split()), 14)  # 12 words + two ellipses

    def test_source_link(self):
        self.assertEqual(source_link("https://x.it/a?b=1&c=2", "Titolo"),
                         '<a href="https://x.it/a?b=1&amp;c=2">Titolo</a>')
        self.assertEqual(source_link("data:text/html,hi", "x"), "")


class FormatterTests(unittest.TestCase):
    def fixture(self, name):
        return (ROOT / "tests" / "fixtures" / name).read_bytes()

    def test_italian(self):
        output = format_xhtml("it", self.fixture("italian.xhtml"))
        self.assertIn("to try", output)
        self.assertIn("<b>provare</b> ancora", output)
        self.assertIn("more examples", output)

    def test_english(self):
        output = format_xhtml("en", self.fixture("english.xhtml"))
        self.assertIn("a small example used for testing", output)
        self.assertIn("<b>sample</b>", output)
        # one example per sense, so nothing should be collapsed
        self.assertNotIn("more examples", output)

    def test_unknown_profile(self):
        with self.assertRaises(ValueError):
            format_xhtml("de", self.fixture("english.xhtml"))

    def test_not_a_dictionary_entry(self):
        with self.assertRaises(ValueError):
            format_xhtml("en", b"<html><body><p>nope</p></body></html>")


class HyphenTests(unittest.TestCase):
    """A hyphenated word is looked up whole, and by its parts only when no
    dictionary has it. entry_for stands in for the dictionaries."""

    def setUp(self):
        known = {"self-loathing", "post", "credits"}
        self.saved = safari_anki.entry_for, safari_anki.forms_for
        safari_anki.forms_for = lambda *a: None
        safari_anki.entry_for = lambda p, pr, term, *a: (
            ({"Word": term, "Definition": term}, ["wiktionary"]) if term in known else None)

    def tearDown(self):
        safari_anki.entry_for, safari_anki.forms_for = self.saved

    def words(self, word):
        return [e["fields"]["Word"] for e in safari_anki.candidate_entries("en", {}, word, "", "", "")]

    def test_compound_whole(self):
        self.assertEqual(self.words("self-loathing"), ["self-loathing"])

    def test_parts_when_compound_is_unknown(self):
        self.assertEqual(self.words("post-credits"), ["post", "credits"])
        self.assertEqual(self.words("zorbly-credits"), ["credits"])

    def test_part_is_bold_in_sentence(self):
        self.assertEqual(bold_selection("the post-credits scene", "credits"),
                         "the post-<b>credits</b> scene")


if __name__ == "__main__":
    unittest.main()
