#!/bin/bash
set -euo pipefail

rm -rf "$HOME/.local/share/safari-anki"
rm -f "$HOME/.local/bin/safari-anki"
rm -f "$HOME/.local/bin/safari-anki-doctor"

echo "Removed Safari Anki Miner runtime."
echo "Config was kept at ~/.config/safari-anki/config.json"
