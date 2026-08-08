#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$HOME/.local/share/safari-anki"
BIN_DIR="$HOME/.local/bin"
CONFIG_DIR="$HOME/.config/safari-anki"
CONFIG_FILE="$CONFIG_DIR/config.json"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Safari Anki Miner requires macOS." >&2
  exit 1
fi

for command in clang python3 curl; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "Missing requirement: $command" >&2
    exit 1
  fi
done

mkdir -p "$APP_DIR" "$BIN_DIR" "$CONFIG_DIR"

echo "Compiling DictionaryServices helper..."
clang -fobjc-arc "$ROOT/src/dict_record.m" \
  -framework Foundation \
  -framework CoreServices \
  -o "$APP_DIR/dict_record"

cp "$ROOT/src/safari_anki.py" "$APP_DIR/safari_anki.py"
cp "$ROOT/src/formatter.py" "$APP_DIR/formatter.py"
cp "$ROOT/src/doctor.py" "$APP_DIR/doctor.py"
chmod +x "$APP_DIR/safari_anki.py" "$APP_DIR/doctor.py"

cat > "$BIN_DIR/safari-anki" <<WRAPPER
#!/bin/bash
exec /usr/bin/env python3 "$APP_DIR/safari_anki.py" "\$@"
WRAPPER

cat > "$BIN_DIR/safari-anki-doctor" <<WRAPPER
#!/bin/bash
exec /usr/bin/env python3 "$APP_DIR/doctor.py" "\$@"
WRAPPER

chmod +x "$BIN_DIR/safari-anki" "$BIN_DIR/safari-anki-doctor"

if [[ -f "$CONFIG_FILE" ]]; then
  echo "Keeping existing config: $CONFIG_FILE"
else
  echo
  echo "Anki must be open with AnkiConnect installed to configure decks."

  if ! deck_json="$(curl -fsS -X POST -H 'Content-Type: application/json' \
      -d '{"action":"deckNames","version":6}' http://127.0.0.1:8765 2>/dev/null)"; then
    echo "Could not reach AnkiConnect at http://127.0.0.1:8765" >&2
    echo "Open Anki, install/enable AnkiConnect, then rerun ./install.sh" >&2
    exit 1
  fi

  echo "Available decks:"
  python3 - "$deck_json" <<'PY'
import json, sys
for deck in json.loads(sys.argv[1]).get("result", []):
    print("  - " + deck)
PY

  echo
  read -r -p "Italian deck [ITA]: " IT_DECK
  IT_DECK="${IT_DECK:-ITA}"
  read -r -p "English deck [EN]: " EN_DECK
  EN_DECK="${EN_DECK:-EN}"
  read -r -p "Anki note model [Refold Sentence Miner: Word Only]: " MODEL
  MODEL="${MODEL:-Refold Sentence Miner: Word Only}"

  python3 - "$CONFIG_FILE" "$IT_DECK" "$EN_DECK" "$MODEL" <<'PY'
import json, sys
path, it_deck, en_deck, model = sys.argv[1:]
config = {
    "anki": {
        "url": "http://127.0.0.1:8765",
        "model": model,
    },
    "profiles": {
        "it": {
            "deck": it_deck,
            "dictionary": "Italian - English",
        },
        "en": {
            "deck": en_deck,
            "dictionary": "English",
        },
    },
}
with open(path, "w", encoding="utf-8") as f:
    json.dump(config, f, indent=2, ensure_ascii=False)
    f.write("\n")
PY
fi

echo
echo "Running checks..."
"$BIN_DIR/safari-anki-doctor" || true

echo
echo "Installed."
echo "Next: create the two Safari Shortcuts described in README.md."
