# Safari Anki Miner

Add vocabulary from Safari to Anki with the macOS dictionaries you already use in **Look Up**.

Safari Anki Miner captures a selected word and its surrounding text, retrieves a structured dictionary entry from macOS DictionaryServices, formats it for Anki, and creates a note through AnkiConnect.

Current profiles:

- **Italian** → Italian–English dictionary → configurable Anki deck
- **English** → English dictionary → configurable Anki deck

The profile system is intentionally extensible so additional languages can be added later.

## What it does

1. Select a word in Safari.
2. Run a macOS Shortcut / keyboard shortcut.
3. The Shortcut sends the selected word and surrounding text to `safari-anki`.
4. `safari-anki` queries the configured Apple dictionary.
5. The structured XHTML dictionary record is parsed and converted into compact HTML.
6. The note is added to Anki through AnkiConnect.

The formatter keeps definitions readable instead of flattening the entire dictionary entry into one long line. Extra examples can be collapsed under `more examples`.

## Requirements

- macOS
- Safari
- Anki
- [AnkiConnect](https://ankiweb.net/shared/info/2055492159)
- Python 3
- Xcode Command Line Tools (`clang`)

> [!WARNING]
> This project uses undocumented DictionaryServices functions to select individual macOS dictionaries and retrieve their structured XHTML records. It is intended for personal macOS automation, not App Store distribution, and may require updates after a future macOS release.

No dictionary data is bundled or redistributed by this repository. Dictionary entries are read locally from dictionaries installed on the user's Mac.

## Install

Clone the repository and run:

```bash
git clone https://github.com/YOUR_USERNAME/safari-anki.git
cd safari-anki
./install.sh
```

The installer:

- compiles the DictionaryServices helper;
- installs the runtime under `~/.local/share/safari-anki`;
- installs `safari-anki` under `~/.local/bin`;
- checks AnkiConnect;
- lists available decks;
- creates `~/.config/safari-anki/config.json`.

If `~/.local/bin` is not in your shell `PATH`, this does not affect the Shortcuts below because they call the executable by its full path.

## Safari and Shortcuts permissions

### Safari

Enable:

1. **Safari → Settings → Advanced → Show features for web developers**
2. **Develop → Allow JavaScript from Apple Events**

### Shortcuts

Enable:

**Shortcuts → Settings → Advanced → Allow Running Scripts**

## Create the Safari Shortcuts

Create one Shortcut for each profile. Both use the same JavaScript from [`shortcuts/safari-selection.js`](shortcuts/safari-selection.js).

### 1. Add Italian to Anki

Add **Run JavaScript on Active Safari Tab** and paste the contents of `shortcuts/safari-selection.js`.

Then add **Run Shell Script**:

```bash
~/.local/bin/safari-anki it
```

Set **Pass Input** to **to stdin**.

In Shortcut Details, enable **Use as Quick Action → Services Menu** and assign a keyboard shortcut if desired.

### 2. Add English to Anki

Duplicate the Italian Shortcut and change only the shell command:

```bash
~/.local/bin/safari-anki en
```

## Default Anki field mapping

The default configuration targets this note type:

```text
Refold Sentence Miner: Word Only
```

with fields:

```text
Word
Definitions 1
Definitions 2
Example Sentence
Sentence Translation
```

The mapping is:

| Anki field | Value |
| --- | --- |
| `Word` | selected Safari word |
| `Definitions 1` | formatted dictionary entry |
| `Definitions 2` | empty |
| `Example Sentence` | surrounding Safari text |
| `Sentence Translation` | empty |

Deck names and the note type are configurable in `~/.config/safari-anki/config.json`.

## Configuration

Example:

```json
{
  "anki": {
    "url": "http://127.0.0.1:8765",
    "model": "Refold Sentence Miner: Word Only"
  },
  "profiles": {
    "it": {
      "deck": "ITA",
      "dictionary": "Italian - English"
    },
    "en": {
      "deck": "EN",
      "dictionary": "English"
    }
  }
}
```

To add another language later, add a profile and create another Shortcut that calls it. Formatter support may need to be added if that dictionary uses a different XHTML schema.

## Troubleshooting

Run:

```bash
~/.local/bin/safari-anki-doctor
```

It checks:

- AnkiConnect connectivity;
- configured decks;
- note model and required fields;
- configured macOS dictionaries.

If a dictionary is missing, enable/download it in the macOS Dictionary settings first.

## Limitations

- The Safari JavaScript currently captures the selected word and the text of its immediate parent element. On many reading sites this is the complete sentence; on some sites it may be a full paragraph.
- DictionaryServices rich-record APIs used here are undocumented.
- XHTML structures differ between dictionaries. Italian–English and English formatters are implemented explicitly.

## Uninstall

```bash
./uninstall.sh
```

By default this keeps your config file. Remove it manually if you no longer need it:

```bash
rm -rf ~/.config/safari-anki
```

## License

MIT
