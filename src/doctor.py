#!/usr/bin/env python3

import json
import os
import subprocess
import sys
import urllib.request

CONFIG_PATH = os.path.expanduser("~/.config/safari-anki/config.json")
DICT_HELPER = os.path.expanduser("~/.local/share/safari-anki/dict_record")
REQUIRED_FIELDS = {
    "Word",
    "Definitions 1",
    "Definitions 2",
    "Example Sentence",
    "Sentence Translation",
}


def request(url, action, params=None):
    payload = {"action": action, "version": 6}
    if params is not None:
        payload["params"] = params

    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=5) as response:
        result = json.loads(response.read().decode())

    if result.get("error"):
        raise RuntimeError(result["error"])
    return result.get("result")


def mark(ok, text):
    print(("✓" if ok else "✗") + " " + text)


def main():
    try:
        with open(CONFIG_PATH, "r", encoding="utf-8") as handle:
            config = json.load(handle)
    except Exception as error:
        print(f"✗ Config: {error}")
        return 1

    ok = True

    try:
        decks = set(request(config["anki"]["url"], "deckNames"))
        mark(True, "AnkiConnect reachable")
    except Exception as error:
        mark(False, f"AnkiConnect: {error}")
        return 1

    for name, profile in config.get("profiles", {}).items():
        exists = profile["deck"] in decks
        mark(exists, f"Deck [{name}]: {profile['deck']}")
        ok = ok and exists

    try:
        fields = set(request(
            config["anki"]["url"],
            "modelFieldNames",
            {"modelName": config["anki"]["model"]},
        ))
        missing = REQUIRED_FIELDS - fields
        fields_ok = not missing
        mark(fields_ok, f"Note model: {config['anki']['model']}")
        if missing:
            print("  Missing fields: " + ", ".join(sorted(missing)))
        ok = ok and fields_ok
    except Exception as error:
        mark(False, f"Note model: {error}")
        ok = False

    try:
        output = subprocess.check_output([DICT_HELPER, "--list"], text=True)
        dictionaries = {line.split("\t", 1)[0] for line in output.splitlines() if "\t" in line}
        for name, profile in config.get("profiles", {}).items():
            exists = profile["dictionary"] in dictionaries
            mark(exists, f"Dictionary [{name}]: {profile['dictionary']}")
            ok = ok and exists
    except Exception as error:
        mark(False, f"Dictionary check: {error}")
        ok = False

    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
