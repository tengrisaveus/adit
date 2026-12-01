#!/usr/bin/env python3
"""Build data/it-forms.sqlite from the Wiktionary Italian dictionary for Yomitan.

    curl -LO https://pub-c3d38cca4dc2403b88934c56748f5144.r2.dev/releases/latest/kty-it-en.zip
    unzip kty-it-en.zip -d kty-it-en
    python3 tools/build_forms.py kty-it-en            (unzipped folder)
    python3 tools/build_forms.py kty-it-en.zip out.sqlite   (zip, output path)

Keeps only the "non-lemma" entries, which map an inflected form to its lemma
and a description, e.g. "tenterei" -> ["tentare", "first-person singular
conditional"]. That is what Apple's dictionaries do not tell you.
Wiktionary content, CC BY-SA (https://kaikki.org/).
"""

import glob
import json
import os
import sqlite3
import sys
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "data", "it-forms.sqlite")


def plain_lemma(word):
    """Wiktionary marks stress (fàre, impedìre); drop it except on the last
    letter, where Italian spelling keeps it (città)."""
    if len(word) < 2:
        return word
    head = unicodedata.normalize("NFD", word[:-1])
    head = "".join(c for c in head if not unicodedata.combining(c))
    return unicodedata.normalize("NFC", head) + word[-1]


SKIP_CONTENT = {"tags", "tag", "extra-info", "backlink", "preamble"}


def _text(node):
    """Visible gloss text, without tags, examples, etymology or sub-lists."""
    if isinstance(node, str):
        return node
    if isinstance(node, list):
        # Sibling blocks are separate senses ("to make", "to create"): keep
        # them apart instead of gluing them into "to maketo create".
        parts = []
        for n in node:
            text = _text(n)
            if not text.strip():
                continue
            block = isinstance(n, dict) and n.get("tag") in ("div", "li", "p")
            if parts and block:
                parts.append("; ")
            parts.append(text)
        return "".join(parts)
    if isinstance(node, dict):
        content = (node.get("data") or {}).get("content", "")
        if (node.get("tag") in ("details", "summary", "ol", "ul") or content in SKIP_CONTENT
                or content.startswith("details-entry")):
            return ""
        return _text(node.get("content", ""))
    return ""


def glosses_of(glossary):
    found = []

    def walk(node):
        if isinstance(node, list):
            for n in node:
                walk(n)
        elif isinstance(node, dict):
            if node.get("tag") == "ol" and (node.get("data") or {}).get("content") == "glosses":
                items = node.get("content", [])
                for li in items if isinstance(items, list) else [items]:
                    if isinstance(li, dict) and li.get("tag") == "li":
                        text = " ".join(_text(li.get("content", "")).split())
                        if text:
                            found.append(text)
                return
            walk(node.get("content"))

    for item in glossary:
        if isinstance(item, dict) and item.get("type") == "structured-content":
            walk(item.get("content"))
        elif isinstance(item, str):
            found.append(item)
    return found


def term_banks(source):
    """Yield the parsed term_bank_*.json files of a folder or a .zip."""
    if source.endswith(".zip"):
        import zipfile
        with zipfile.ZipFile(source) as archive:
            for name in sorted(n for n in archive.namelist() if os.path.basename(n).startswith("term_bank_")):
                yield json.loads(archive.read(name).decode("utf-8"))
    else:
        for path in sorted(glob.glob(os.path.join(source, "term_bank_*.json"))):
            with open(path, encoding="utf-8") as f:
                yield json.load(f)


def main():
    global OUT
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    if len(sys.argv) == 3:
        OUT = sys.argv[2]
    forms = {}
    lemmas = set()  # (word, part of speech) of real entries: "privo" is an adjective
    glosses = []    # (word, part of speech, json list of glosses), for words Apple lacks
    for entries in term_banks(sys.argv[1]):
        for entry in entries:
            term, tags, rules, glossary = entry[0], entry[2], entry[3], entry[5]
            if "non-lemma" not in tags.split():
                pos = ((rules or tags).split() or [""])[0]
                lemmas.add((term.lower(), pos))
                texts = glosses_of(glossary)
                if texts:
                    glosses.append((term.lower(), pos, json.dumps(texts[:6], ensure_ascii=False)))
                continue
            for item in glossary:
                if not (isinstance(item, list) and len(item) == 2 and isinstance(item[1], list)):
                    continue
                lemma = plain_lemma(item[0])
                for description in item[1]:
                    pair = [lemma, description]
                    bucket = forms.setdefault(term.lower(), [])
                    if pair not in bucket:
                        bucket.append(pair)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    partial = OUT + ".partial"
    if os.path.exists(partial):
        os.remove(partial)
    db = sqlite3.connect(partial)
    db.execute("create table forms (form text, lemma text, description text)")
    db.executemany("insert into forms values (?, ?, ?)",
                   ((form, lemma, desc) for form, pairs in forms.items() for lemma, desc in pairs))
    db.execute("create index forms_form on forms (form)")
    db.execute("create table lemmas (word text, pos text)")
    db.executemany("insert into lemmas values (?, ?)", sorted(lemmas))
    db.execute("create index lemmas_word on lemmas (word)")
    db.execute("create table glosses (word text, pos text, glosses text)")
    db.executemany("insert into glosses values (?, ?, ?)", glosses)
    db.execute("create index glosses_word on glosses (word)")
    db.commit()
    db.execute("vacuum")
    db.close()
    os.replace(partial, OUT)  # never leave a half-built index in place
    print(f"{len(forms)} forms -> {OUT} ({os.path.getsize(OUT) / 1e6:.1f} MB)")


if __name__ == "__main__":
    main()
