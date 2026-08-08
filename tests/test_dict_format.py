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

from dict_format import format_xhtml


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


if __name__ == "__main__":
    unittest.main()
