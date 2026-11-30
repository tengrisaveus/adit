<p align="center">
  <img src="assets/lockup/adit-lockup-ink-2000w.png" alt="adit" width="360">
</p>

# Adit

An *adit* is the horizontal entrance of a mine. Adit is a macOS menu bar app
for mining words out of whatever is on your screen into Anki: point at a word in
a subtitle, a web page or a PDF, press a shortcut, read the definition in a
popup next to the pointer, and add it with one click — with the sentence it
came from, its verb form and a small screenshot.

It started as a Safari-to-Anki script for reading Italian articles; Italian and
English are the languages it knows.

## What it does

- **Popup dictionary anywhere** (default `⌃⌘D`, or tap `Shift`): the word under
  the pointer is read off the screen (ScreenCaptureKit + Vision, on device), so
  it works in video players, browsers, PDFs, anything. The popup lists every
  reading, Yomitan-style: a phrase around the word (`all'epoca`, `si vede`,
  `fare a meno`) and the word itself (`epoca`), each with its own **+**.
- **Safari selection** (default `⌃⌘I` Italian, `⌃⌘E` English): adds the selected
  word with the sentence around it and a link to the page. Works on sites that
  block Shortcuts' JavaScript (Reddit, YouTube).
- **Cards that teach**:
  - `Word` is the dictionary form (`tenermi` → `tenere`, `fanno` → `fare`),
  - `Form` says what the word was in the sentence
    (`ha tentato → passato prossimo · 3ª persona singolare`),
  - `Definition` is the first senses, short; the full entry goes to `Dictionary`,
  - long sentences are cut to the clause around the word.
- **Settings window** for shortcuts, popup language, screenshot size/quality,
  sentence length, decks and permissions; **setup checklist** that checks and
  fixes everything a new Mac needs.

Definitions come from the dictionaries Apple ships (Oxford Italian–English,
Italian, New Oxford American); phrases, verb forms and words Apple lacks come
from Wiktionary ([kaikki.org](https://kaikki.org/) data, CC BY-SA), downloaded
by the app on first run.

## Install

Download `Adit.dmg`, drag Adit to Applications and open it. It is not signed
with an Apple developer certificate, so the first time: right-click Adit → Open
→ Open. The **Adit Kurulum** (setup) window then walks through the rest:

| Needs | Why |
|---|---|
| Python 3 (Apple's Command Line Tools) | the lookup and note-building scripts |
| [Anki](https://apps.ankiweb.net) + [AnkiConnect](https://ankiweb.net/shared/info/2055492159) | adding notes |
| Dictionary.app: *Italian - English*, *Italian*, *English* enabled | definitions |
| Wiktionary index (~25 MB download) | verb forms, phrases, missing words |
| Note type "Adit" + decks ITA / EN | created by the app |
| Screen Recording permission | reading the word under the pointer |
| Accessibility permission (optional) | tap-Shift lookup, Esc to close |

Settings, the Wiktionary index and logs live in
`~/Library/Application Support/Adit`.

## Build

```bash
make app     # build/Adit.app — universal (Apple silicon + Intel), ad-hoc signed
make dmg     # dist/Adit.dmg  — the app, an Applications link and a read-me
python3 tests/test_dict_format.py && python3 tests/test_italian_forms.py
```

Needs Xcode (Swift, macOS 14 SDK). The Italian forms tests need the index:
`python3 tools/build_forms.py kty-it-en.zip data/it-forms.sqlite`.

## How it fits together

```
hotkeys/          the app (Swift): menu bar, shortcuts, popup, settings, setup
  ScreenWord      screenshot around the pointer -> Vision OCR -> word + sentence
  Lookup          popup; runs safari_anki.py --json --entries, then --json to add
safari_anki.py    lookup + note building; reads Safari itself via osascript
  dict_record.m   pulls structured XHTML from Apple's dictionaries
  dict_format.py  XHTML -> card HTML + short fields
  italian_forms   Wiktionary index: verb forms, phrases, glosses
notetype/         Anki note type (fields, 3 card types, CSS) created on setup
assets/           logo pack: app icon, mark, lockup, menu bar template
tools/            build_forms.py (Wiktionary zip -> SQLite index)
```

`dict_record` uses **undocumented** DictionaryServices functions (resolved with
`dlsym`) to get the structured entry of one specific dictionary; the public API
only returns flat text from whichever dictionary matches first. Apple can break
this in any macOS release. Bilingual dictionaries hold both directions, so for
Italian it only accepts Italian-side entries (`dictionary_filter`), otherwise
`fare` would come back as the English noun.

### The scripts on their own

`safari_anki.py` still works without the app:

```bash
make dict_record && cp config.example.json config.json
python3 safari_anki.py --check            # decks, note type, dictionaries
python3 safari_anki.py it --dry-run       # note for the word selected in Safari
echo '{"word":"tenermi","sentence":"per tenermi compagnia."}' \
  | python3 safari_anki.py it --json --entries   # what the popup shows
```

Shortcuts' *Run JavaScript on Active Safari Tab* fails on every site that
forbids `eval` and reports it as *"Allow JavaScript from Apple Events"*; it also
seems to run the code as one line, so a `//` comment disables everything after
it. That is why the script runs `safari-selection.js` through `osascript`
itself and the file has no comments.

## Known rough edges

- Only Italian and English are implemented in `dict_format.py`.
- OCR reads whatever is under the pointer: another popup dictionary on screen
  ends up in the sentence.
- No dictionary content is in this repo; test fixtures are hand-written XHTML.
