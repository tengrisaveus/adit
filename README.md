# safari-anki

I read Italian articles in Safari and I got tired of copying words into Anki by
hand. This is the script I ended up with: select a word, press a shortcut, and
the card is in Anki with the dictionary entry and the sentence I found it in.

It uses the same macOS dictionaries as Look Up, so the definitions are the
Oxford ones Apple ships, not a web lookup.

## How it works

```
Safari selection  ->  Shortcut (JS)  ->  safari_anki.py
                                            |-- dict_record   (DictionaryServices)
                                            |-- dict_format   (XHTML -> card HTML)
                                            `-- AnkiConnect   (localhost:8765)
```

`dict_record.m` is a small Objective-C helper. The documented API
(`DCSCopyTextDefinition`) returns flat text from whichever dictionary matches
first, which is useless when you have several dictionaries enabled and want the
Italian-English one specifically. So the helper resolves a few **undocumented**
DictionaryServices symbols with `dlsym` and pulls the structured XHTML record
instead. Their signatures are not documented either, so I guessed them from
usage - it works on my machine, on macOS 14, and Apple can break it whenever
they like. Don't build anything serious on top of this.

## Setup

You need Anki with [AnkiConnect](https://ankiweb.net/shared/info/2055492159),
Xcode Command Line Tools, and the dictionaries you want enabled in
Dictionary.app (Settings -> tick the ones you use).

```bash
git clone https://github.com/tengrisaveus/safari-anki.git
cd safari-anki
make
cp config.example.json config.json
```

Edit `config.json` - deck names, your note type, and the dictionary names as
macOS spells them. Then:

```bash
python3 safari_anki.py --check
```

It tells you which decks, fields and dictionaries are missing, and prints the
dictionary names it can actually see.

The note type in my config is `Refold Sentence Miner: Word Only`. Any note type
works as long as it has these five fields, because the mapping is hardcoded:
`Word`, `Definitions 1`, `Definitions 2`, `Example Sentence`,
`Sentence Translation`. Only `Word`, `Definitions 1` and `Example Sentence` get
filled; I write the translation myself when I review.

## The Shortcut

Turn these on first:

- Safari -> Settings -> Advanced -> Show features for web developers, then
  Develop -> Allow JavaScript from Apple Events
- Shortcuts -> Settings -> Advanced -> Allow Running Scripts

Then build a shortcut with three actions:

1. **Run JavaScript on Active Safari Tab** - paste `safari-selection.js`
2. **Run Shell Script** - `python3 /path/to/safari-anki/safari_anki.py it`,
   Pass Input: **to stdin**
3. **Show Notification** - the shell script's result

The third one matters. The script always prints one line and exits 0
(`Added to ITA: provare`, `Already in ITA: provare`, `Anki is not running`), so
the notification is the only feedback you get.

In Shortcut Details enable *Use as Quick Action -> Services Menu* and give it a
key combo. Duplicate the shortcut and change `it` to `en` for the English
dictionary.

## Known rough edges

- The JS takes the selected word and the text of its parent element. On article
  pages that's the sentence; on some sites it's the whole paragraph.
- Only Italian-English and English are implemented in `dict_format.py`. Other
  dictionaries use different XHTML classes and need their own branch.
- Inflected words work by accident: the lookup returns the lemma's record, and
  if no headword matches exactly the helper takes the first record.
- No dictionary content is in this repo. The test fixtures are XHTML I wrote by
  hand to match the structure.

## Tests

```bash
python3 tests/test_dict_format.py
```

Only the formatter is covered - it's the one part that doesn't need a Mac with
the dictionaries installed.

MIT.
