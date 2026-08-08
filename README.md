# safari-anki

A small macOS tool for sending vocabulary from Safari to Anki.

Select a word in Safari, run a Shortcut, and the tool adds the word, its surrounding text, and a formatted entry from the macOS Dictionary to Anki through AnkiConnect.

Currently supports:

- Italian → English
- English → English

## How it works

```text
Safari selection -> Shortcut (JavaScript) -> safari_anki.py
                                             |-- dict_record.m
                                             |-- dict_format.py
                                             `-- AnkiConnect
```

`dict_record.m` uses DictionaryServices to select a specific macOS dictionary and retrieve its structured XHTML entry. Because the richer record APIs are undocumented, they may break on future macOS versions.

## Setup

Requires macOS, Python 3, Xcode Command Line Tools, Anki, AnkiConnect, and the relevant dictionaries enabled in Dictionary.app.

```bash
git clone https://github.com/tengrisaveus/safari-anki.git
cd safari-anki
make
cp config.example.json config.json
```

Edit `config.json`, then create a Safari Shortcut using `safari-selection.js` and run `safari_anki.py` with either `it` or `en`.

Use this to verify the configuration:

```bash
python3 safari_anki.py --check
```

## Notes

- The surrounding text comes from the selected word's parent element, so it may be a sentence or a paragraph depending on the page.
- Italian-English and English dictionaries have dedicated XHTML formatters.
- No dictionary content is included in this repository; the test fixtures are synthetic.

## Tests

```bash
python3 tests/test_dict_format.py
```
