#!/usr/bin/env python3

import json
import os
import subprocess
import sys
import urllib.request

from formatter import format_xhtml

CONFIG_PATH = os.path.expanduser("~/.config/safari-anki/config.json")
DICT_HELPER = os.path.expanduser("~/.local/share/safari-anki/dict_record")
REQUIRED_FIELDS = [
    "Word",
    "Definitions 1",
    "Definitions 2",
    "Example Sentence",
    "Sentence Translation",
]


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


def load_config():
    try:
        with open(CONFIG_PATH, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError:
        fail(f"Config not found: {CONFIG_PATH}. Run install.sh again.")
    except json.JSONDecodeError as error:
        fail(f"Invalid config: {error}")


def anki_request(url, action, params=None):
    payload = {
        "action": action,
        "version": 6,
    }
    if params is not None:
        payload["params"] = params

    request = urllib.request.Request(
        url,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )

    try:
        with urllib.request.urlopen(request, timeout=5) as response:
            result = json.loads(response.read().decode("utf-8"))
    except Exception as error:
        fail(f"Could not connect to AnkiConnect: {error}")

    if result.get("error"):
        fail(f"Anki error: {result['error']}")

    return result.get("result")


def main():
    if len(sys.argv) != 2:
        fail("Usage: safari-anki <profile>")

    profile_name = sys.argv[1]
    config = load_config()
    profile = config.get("profiles", {}).get(profile_name)

    if not profile:
        fail(f"Unknown profile: {profile_name}")

    data = sys.stdin.buffer.read().decode("utf-8")
    if "\x1f" not in data:
        fail("Invalid input from Safari Shortcut")

    word, sentence = data.split("\x1f", 1)
    word = word.strip()
    sentence = sentence.strip()

    if not word:
        fail("No word selected")

    lookup = subprocess.run(
        [DICT_HELPER, profile["dictionary"], word],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )

    if lookup.returncode != 0:
        fail(lookup.stderr.decode("utf-8", errors="replace").strip())

    try:
        definition_html = format_xhtml(profile_name, lookup.stdout)
    except Exception as error:
        fail(f"Dictionary formatting failed: {error}")

    anki = config["anki"]
    fields = {
        "Word": word,
        "Definitions 1": definition_html,
        "Definitions 2": "",
        "Example Sentence": sentence,
        "Sentence Translation": "",
    }

    note_id = anki_request(
        anki["url"],
        "addNote",
        {
            "note": {
                "deckName": profile["deck"],
                "modelName": anki["model"],
                "fields": fields,
                "options": {"allowDuplicate": False},
            }
        },
    )

    print(f"Added: {word} ({note_id})")


if __name__ == "__main__":
    main()
