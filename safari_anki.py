#!/usr/bin/env python3
"""Selected word in Safari -> Apple Dictionary -> Anki note.

Input comes from the Safari Shortcut on stdin as "word\x1fsurrounding text".
Everything is printed on stdout so the Shortcut can show it in a notification.
"""

import html
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request

from dict_format import format_xhtml

HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG_PATH = os.path.join(HERE, "config.json")
HELPER = os.path.join(HERE, "dict_record")

FIELDS = ["Word", "Definitions 1", "Definitions 2",
          "Example Sentence", "Sentence Translation"]


def out(message):
    print(message)
    sys.exit(0)


def load_config():
    if not os.path.exists(CONFIG_PATH):
        out("No config.json - copy config.example.json to config.json and edit it.")
    with open(CONFIG_PATH, encoding="utf-8") as f:
        return json.load(f)


def anki(url, action, **params):
    payload = {"action": action, "version": 6, "params": params}
    request = urllib.request.Request(
        url,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=5) as response:
        return json.loads(response.read().decode("utf-8"))


def dictionaries():
    return [line.split("\t", 1)[0]
            for line in run_helper("--list").splitlines() if "\t" in line]


def run_helper(*args):
    if not os.path.exists(HELPER):
        out("dict_record is not built - run `make` in the project folder.")
    result = subprocess.run([HELPER, *args], capture_output=True)
    if result.returncode != 0:
        out(result.stderr.decode("utf-8", "replace").strip())
    return result.stdout.decode("utf-8", "replace")


def check(config):
    problems = 0
    url = config["anki"]["url"]

    try:
        decks = anki(url, "deckNames")["result"]
        fields = anki(url, "modelFieldNames",
                      modelName=config["anki"]["model"]).get("result") or []
    except Exception as error:
        print(f"anki    FAIL  {error} (is Anki running with AnkiConnect?)")
        return 1

    print("anki    ok")

    missing = [f for f in FIELDS if f not in fields]
    if missing:
        print(f"model   FAIL  {config['anki']['model']} is missing {missing}")
        problems += 1
    else:
        print(f"model   ok    {config['anki']['model']}")

    available = dictionaries()
    for name, profile in config["profiles"].items():
        if profile["deck"] in decks:
            print(f"deck    ok    {name} -> {profile['deck']}")
        else:
            print(f"deck    FAIL  {name} -> {profile['deck']} does not exist")
            problems += 1

        if profile["dictionary"] in available:
            print(f"dict    ok    {name} -> {profile['dictionary']}")
        else:
            print(f"dict    FAIL  {name} -> {profile['dictionary']} not enabled")
            print("              available: " + ", ".join(available))
            problems += 1

    return 1 if problems else 0


def main():
    if len(sys.argv) != 2:
        print("usage: safari_anki.py <profile>|--check", file=sys.stderr)
        return 2

    config = load_config()
    argument = sys.argv[1]

    if argument == "--check":
        return check(config)

    profile = config["profiles"].get(argument)
    if not profile:
        out(f"Unknown profile: {argument}")

    data = sys.stdin.buffer.read().decode("utf-8")
    word, _, sentence = data.partition("\x1f")
    word, sentence = word.strip(), sentence.strip()
    if not word:
        out("Nothing selected in Safari.")

    xhtml = run_helper(profile["dictionary"], word)
    try:
        definition = format_xhtml(argument, xhtml.encode("utf-8"))
    except Exception as error:
        # Dictionaries use slightly different XHTML per language; if a new one
        # shows up here the formatter needs a branch for it.
        out(f"Could not parse the dictionary entry: {error}")

    response = anki(config["anki"]["url"], "addNote", note={
        "deckName": profile["deck"],
        "modelName": config["anki"]["model"],
        "fields": {
            "Word": html.escape(word),
            "Definitions 1": definition,
            "Definitions 2": "",
            "Example Sentence": html.escape(sentence),
            "Sentence Translation": "",
        },
        "options": {"allowDuplicate": False},
    })

    error = response.get("error")
    if error and "duplicate" in error.lower():
        out(f"Already in {profile['deck']}: {word}")
    if error:
        out(f"Anki: {error}")

    out(f"Added to {profile['deck']}: {word}")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except urllib.error.URLError:
        out("Anki is not running (or AnkiConnect is off).")
