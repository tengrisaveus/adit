<p align="center">
  <img src="assets/lockup/adit-lockup-ink-2000w.png" alt="adit" width="360">
</p>

# Adit

An *adit* is the horizontal entrance of a mine. Adit is a macOS menu bar app
for mining words out of whatever is on your screen into Anki: point at a word in
a subtitle, a web page or a PDF, tap `Shift`, read the definition in a popup next
to the pointer, and add it with one click — with the sentence it came from, its
verb form, a small screenshot and, from a video, the line as it was spoken.

## What it does

- **Popup dictionary anywhere** (tap `Shift` alone): the word under the pointer
  is read off the screen (ScreenCaptureKit + Vision, on device), so it works in
  video players, browsers, PDFs, anything. The popup lists every reading,
  Yomitan-style: a phrase around the word (`all'epoca`, `si vede`,
  `fare a meno`) and the word itself (`epoca`), each with its own **+**.
- **Any language Apple has a dictionary for**: pick the languages you learn and,
  for each, the language of the meanings — Italian → English, English → English,
  German → French… Sources per pair: Apple's dictionary, Wiktionary, or both.
- **Cards that teach**:
  - `Word` is the dictionary form (`tenermi` → `tenere`, `fanno` → `fare`),
  - `Form` says what the word was in the sentence
    (`ha tentato → passato prossimo · 3ª persona singolare`, Italian),
  - `Definition` is the first senses, short; the full entry goes to `Dictionary`,
  - the example is the word's own sentence, cut to the clause around it,
  - optional sentence audio from videos: Adit keeps the last 30 seconds of the
    Mac's sound in memory (ScreenCaptureKit) and, when you look a word up, cuts
    the line that was just spoken (the last stretch of speech before a pause).
    On the card it plays only when you tap its play button, never by itself,
  - optional word audio: the word read aloud by a macOS voice of its language,
    played by Anki when the back of the card opens.
- **Setup assistant and settings** in English, Turkish, Italian, German and
  French (the Mac's language by default).

Definitions come from the dictionaries Apple ships with macOS (English phrases
too); verb forms, other phrases and words Apple lacks come from Wiktionary ([kaikki.org](https://kaikki.org/)
data, CC BY-SA), downloaded by the app per language pair.

## Install

Download `Adit.dmg` from the [latest release](../../releases/latest), drag Adit
to Applications and open it. It is not signed with an Apple developer
certificate, so the first time macOS refuses to open it ("Apple could not
verify…"): click Done, then System Settings → Privacy & Security → scroll down
→ **Open Anyway** next to Adit, and confirm. (On macOS 14, right-click Adit →
Open → Open is enough.) Opened straight from the disk image, Adit offers to
move itself to Applications. From 1.1.2 on, Adit looks for new releases here at
launch and once a day (or from its menu ▸ Check for Updates…) and installs them
itself. The setup assistant then walks through the rest:

| Needs | Why |
|---|---|
| Python 3 (Apple's Command Line Tools) | the lookup and note-building scripts |
| [Anki](https://apps.ankiweb.net) + [AnkiConnect](https://ankiweb.net/shared/info/2055492159) | adding notes |
| Your languages' dictionaries switched on in Dictionary.app | definitions |
| Wiktionary data (1–130 MB per pair) | verb forms, phrases, missing words |
| Note type "Adit" + one deck per language | created by the app |
| Screen Recording permission | reading the word under the pointer |
| Accessibility permission | the `Shift` lookup, `Esc` to close |

Settings, Wiktionary data and logs live in
`~/Library/Application Support/Adit`.

## Build

```bash
make app        # build/Adit.app — universal (Apple silicon + Intel), ad-hoc signed
make dmg        # dist/Adit.dmg  — the app, an Applications link and a read-me
make test-app   # build/AditTest.app — separate settings and data, ⌃⌥ shortcuts
python3 tests/test_dict_format.py && python3 tests/test_italian_forms.py
```

Needs Xcode (Swift, macOS 14 SDK). The Italian forms tests need the index:
`python3 tools/build_forms.py kty-it-en.zip data/it-forms.sqlite`.

## How it fits together

```
hotkeys/          the app (Swift): menu bar, Shift lookup, popup, settings, setup
  ScreenWord      screenshot around the pointer -> Vision OCR -> word + sentence
  Lookup          popup; runs safari_anki.py --json --entries, then --json to add
  Languages       language pairs from Apple's dictionary catalog
  Localization    interface texts (Translations.swift for it / de / fr)
safari_anki.py    lookup + note building (run on its own, it reads Safari's selection)
  dict_record.m   pulls structured XHTML from Apple's dictionaries
  dict_format.py  XHTML -> card HTML + short fields
  italian_forms   Wiktionary index: verb forms, phrases, glosses
notetype/         Anki note type (fields, 3 card types, CSS) created on setup,
                  updated in Anki when spec.json's "version" goes up
assets/           logo pack: app icon, mark, lockup, menu bar template
tools/            build_forms.py (Wiktionary zip -> SQLite index)
```

`dict_record` uses **undocumented** DictionaryServices functions (resolved with
`dlsym`) to get the structured entry of one specific dictionary; the public API
only returns flat text from whichever dictionary matches first. Apple can break
this in any macOS release. Bilingual dictionaries hold both directions, so each
pair only accepts its own side's entries (`dictionary_filter`), otherwise
Italian `fare` would come back as the English noun.

### The scripts on their own

`safari_anki.py` still works without the app:

```bash
make dict_record && cp config.example.json config.json
python3 safari_anki.py --check            # decks, note type, dictionaries
python3 safari_anki.py it --dry-run       # note for the word selected in Safari
echo '{"word":"tenermi","sentence":"per tenermi compagnia."}' \
  | python3 safari_anki.py it --json --entries   # what the popup shows
```

## Known rough edges

- Card formatting and verb forms are tuned for Italian and English; other
  languages use the same layouts and are less tested.
- Japanese, Chinese, Korean and Thai are not offered yet (no spaces between
  words).
- OCR reads whatever is under the pointer: another popup dictionary on screen
  ends up in the sentence.
- No dictionary content is in this repo; test fixtures are hand-written XHTML.
