import pathlib
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))

from formatter import format_xhtml


class FormatterTests(unittest.TestCase):
    def fixture(self, name):
        return (ROOT / "tests" / "fixtures" / name).read_bytes()

    def test_italian_formatter(self):
        output = format_xhtml("it", self.fixture("italian.xhtml"))
        self.assertIn("/ proˈvare /", output)
        self.assertIn("verb", output)
        self.assertIn("to try", output)
        self.assertIn("<b>provare</b> ancora", output)
        self.assertIn("more examples", output)

    def test_english_formatter(self):
        output = format_xhtml("en", self.fixture("english.xhtml"))
        self.assertIn("/ ˈsampəl /", output)
        self.assertIn("noun", output)
        self.assertIn("a small example used for testing", output)
        self.assertIn("<b>sample</b>", output)
        self.assertIn("a representative portion", output)


if __name__ == "__main__":
    unittest.main()
