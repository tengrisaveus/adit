import html
import re
import xml.etree.ElementTree as ET


def clean(text):
    return re.sub(r"\s+", " ", text or "").strip()


def text_of(element):
    if element is None:
        return ""
    return clean("".join(element.itertext()))


def has_class(element, name):
    return name in element.attrib.get("class", "").split()


def first_with_class(element, name):
    for child in element.iter():
        if has_class(child, name):
            return child
    return None


def direct_with_class(element, name):
    for child in list(element):
        if has_class(child, name):
            return child
    return None


def unique(items):
    return list(dict.fromkeys(x for x in items if x))


def highlight_word(text, word):
    escaped = html.escape(text)
    if not word:
        return escaped

    pattern = re.compile(re.escape(html.escape(word)), re.IGNORECASE)
    return pattern.sub(lambda match: f"<b>{match.group(0)}</b>", escaped)


def add_header(out, pronunciation, part_of_speech):
    if not pronunciation and not part_of_speech:
        return

    out.append('<div style="margin-bottom:0.65em;">')

    if pronunciation:
        out.append(
            '<span style="opacity:0.65;">'
            f'/ {html.escape(pronunciation)} /'
            '</span>'
        )

    if part_of_speech:
        out.append(
            ' <i style="opacity:0.72;">'
            f'{html.escape(part_of_speech)}'
            '</i>'
        )

    out.append('</div>')


def add_examples(out, examples, word):
    if not examples:
        return

    example, translation = examples[0]
    out.append('<div style="margin:0.35em 0 0 1.3em;">')
    out.append('▸ ' + highlight_word(example, word))

    if translation:
        out.append(
            '<br><i style="opacity:0.68;">'
            + html.escape(translation)
            + '</i>'
        )

    out.append('</div>')

    if len(examples) > 1:
        out.append(
            '<details style="margin:0.3em 0 0 1.3em;">'
            '<summary style="cursor:pointer;opacity:0.7;">more examples</summary>'
        )

        for example, translation in examples[1:]:
            out.append('<div style="margin-top:0.35em;">')
            out.append('▸ ' + highlight_word(example, word))

            if translation:
                out.append(
                    '<br><i style="opacity:0.68;">'
                    + html.escape(translation)
                    + '</i>'
                )

            out.append('</div>')

        out.append('</details>')


def render_italian(entry):
    word = text_of(first_with_class(entry, "hw"))
    pronunciation = text_of(first_with_class(entry, "ph"))
    part_of_speech = text_of(first_with_class(entry, "ps"))
    senses = [element for element in entry.iter() if has_class(element, "semb")]

    out = ['<div class="dict-entry" style="line-height:1.45;text-align:left;">']
    add_header(out, pronunciation, part_of_speech)

    for sense in senses:
        number = text_of(direct_with_class(sense, "sn"))
        translation_lines = []

        for child in list(sense):
            groups = []

            if has_class(child, "trg"):
                groups = [child]
            elif has_class(child, "trgg"):
                groups = [
                    x for x in child.iter()
                    if x is not child and has_class(x, "trg")
                ]

            for group in groups:
                indication = text_of(first_with_class(group, "ind"))
                context = text_of(first_with_class(group, "co"))
                translations = unique([
                    text_of(x) for x in group.iter() if has_class(x, "trans")
                ])

                bits = []
                if indication:
                    bits.append(f'<i style="opacity:0.78;">{html.escape(indication)}</i>')
                if context:
                    bits.append(f'<span style="opacity:0.68;">{html.escape(context)}</span>')
                if translations:
                    bits.append('<b>' + " ".join(html.escape(x) for x in translations) + '</b>')
                if bits:
                    translation_lines.append(" ".join(bits))

        examples = []
        for child in list(sense):
            if not has_class(child, "exg"):
                continue

            example = text_of(first_with_class(child, "ex"))
            translations = unique([
                text_of(x) for x in child.iter() if has_class(x, "trans")
            ])
            if example:
                examples.append((example, " ".join(translations)))

        out.append('<div style="margin-top:0.8em;">')
        if number:
            out.append(
                '<b style="display:inline-block;min-width:1.3em;">'
                f'{html.escape(number)}</b>'
            )
        if translation_lines:
            out.append('<span>' + '<br>'.join(translation_lines) + '</span>')

        add_examples(out, examples, word)
        out.append('</div>')

    out.append('</div>')
    return "".join(out)


def render_english(entry):
    word = text_of(first_with_class(entry, "hw"))
    pronunciation = text_of(first_with_class(entry, "ph"))
    part_of_speech = text_of(first_with_class(entry, "pos"))
    main_group = first_with_class(entry, "sg")

    senses = []
    if main_group is not None:
        senses = [
            element for element in main_group.iter()
            if has_class(element, "msDict")
            and text_of(first_with_class(element, "df"))
        ]

    out = ['<div class="dict-entry" style="line-height:1.45;text-align:left;">']
    add_header(out, pronunciation, part_of_speech)

    for number, sense in enumerate(senses, start=1):
        definition = text_of(first_with_class(sense, "df"))
        examples = []

        for example_group in sense.iter():
            if not has_class(example_group, "eg"):
                continue
            example = text_of(first_with_class(example_group, "ex"))
            if example:
                examples.append((example, ""))

        out.append('<div style="margin-top:0.8em;">')
        out.append(
            '<b style="display:inline-block;min-width:1.3em;">'
            f'{number}</b>'
        )
        out.append(f'<b>{html.escape(definition)}</b>')
        add_examples(out, examples, word)
        out.append('</div>')

    out.append('</div>')
    return "".join(out)


def find_entry(xhtml_bytes):
    root = ET.fromstring(xhtml_bytes)
    entry = next(
        (element for element in root.iter() if element.tag.endswith("entry")),
        None,
    )

    if entry is None:
        raise ValueError("Dictionary entry not found")
    return entry


def only_form(xhtml_bytes, form):
    """The entry cut down to the part about one of its forms, or None.
    Italian - English has the reflexive verb as a section of the plain one
    ("alzare" ... "II alzarsi · pronominal verb"); a card about "alzarsi"
    keeps that section and takes "alzarsi" as its headword."""
    root = ET.fromstring(xhtml_bytes)
    entry = next((e for e in root.iter() if e.tag.endswith("entry")), None)
    if entry is None:
        return None
    parents = {child: parent for parent in entry.iter() for child in parent}
    sections = [e for e in entry.iter() if has_class(e, "gramb")]
    wanted = [s for s in sections
              if any(has_class(e, "frm") and text_of(e).lower() == form.lower() for e in s.iter())]
    if not wanted:
        return None
    for section in sections:
        if section not in wanted and section in parents:
            parents[section].remove(section)
    entry.set(D_TITLE, form)
    return ET.tostring(root, encoding="utf-8")


PHRASE_BLOCKS = {"t_phrases": "phrase", "t_phrasalVerbs": "phrasal verb"}


def phrase_labels(text):
    """The spellings a phrase's heading stands for: "look forward to | ... |"
    -> {"look forward to"}, "kick ass (or kick butt)" -> both."""
    text = re.sub(r"\|[^|]*\|", " ", text).replace("’", "'").lower()
    also = re.findall(r"\((?:also|or)\s+([^)]*)\)", text)
    return {clean(x) for x in [re.sub(r"\([^)]*\)", " ", text), *also]} - {""}


def only_phrase(xhtml_bytes, phrase):
    """An English entry cut down to one phrase, as an entry of its own, or
    None. "give up" is a section of "give"; "chafing dish" already is an
    entry and stays whole."""
    root = ET.fromstring(xhtml_bytes)
    entry = next((e for e in root.iter() if e.tag.endswith("entry")), None)
    if entry is None:
        return None
    wanted = clean(phrase).replace("’", "'").lower()
    if clean(entry.attrib.get(D_TITLE, "")).replace("’", "'").lower() == wanted:
        return xhtml_bytes
    for block in [e for e in entry.iter() if has_class(e, "subEntryBlock")]:
        kind = next((name for cls, name in PHRASE_BLOCKS.items() if has_class(block, cls)), None)
        if not kind:
            continue
        for section in [e for e in block if has_class(e, "subEntry")]:
            if not len(section) or wanted not in phrase_labels(text_of(section[0])):
                continue
            for child in list(entry):
                entry.remove(child)
            entry.set(D_TITLE, phrase)
            ET.SubElement(entry, "span", {"class": "hw"}).text = phrase
            group = ET.SubElement(entry, "span", {"class": "sg"})
            ET.SubElement(group, "span", {"class": "pos"}).text = kind
            group.append(section)
            return ET.tostring(root, encoding="utf-8")
    return None


def format_xhtml(profile, xhtml_bytes):
    entry = find_entry(xhtml_bytes)

    if profile == "it":
        return render_italian(entry)
    if profile == "en":
        return render_english(entry)

    raise ValueError(f"No formatter for profile: {profile}")


# ---------------------------------------------------------------------------
# Short fields for the card: headword, pronunciation, part of speech, the
# first few senses, one example. The full entry still goes to Dictionary.

D_TITLE = "{http://www.apple.com/DTDs/DictionaryService-1.0.rng}title"
LETTERS = r"[^\W\d_]"


def translation_groups(sense):
    """Italian-English sense -> [(indication, context, [translations])].
    Same walk as render_italian()."""
    found = []
    for child in list(sense):
        if has_class(child, "trg"):
            groups = [child]
        elif has_class(child, "trgg"):
            groups = [x for x in child.iter() if x is not child and has_class(x, "trg")]
        else:
            continue
        for group in groups:
            found.append((
                text_of(first_with_class(group, "ind")),
                text_of(first_with_class(group, "co")),
                unique([text_of(x) for x in group.iter() if has_class(x, "trans")]),
            ))
    return found


def as_list(items):
    if not items:
        return ""
    if len(items) == 1:
        return items[0]
    return "<ol>" + "".join(f"<li>{x}</li>" for x in items) + "</ol>"


def bold_whole_word(markup):
    """'he <b>frown</b>ed' -> 'he <b>frowned</b>'"""
    return re.sub(rf"({LETTERS}*)<b>([^<]*)</b>({LETTERS}*)", r"<b>\1\2\3</b>", markup)


def summarize(profile, xhtml_bytes, limit=3):
    entry = find_entry(xhtml_bytes)
    headword = clean(entry.attrib.get(D_TITLE, "")) or text_of(first_with_class(entry, "hw"))
    pronunciation = text_of(first_with_class(entry, "ph"))
    senses, examples = [], []

    if profile == "it":
        part_of_speech = text_of(first_with_class(entry, "ps"))
        seen = set()
        for sense in [e for e in entry.iter() if has_class(e, "semb")]:
            if len(senses) == limit:
                break
            lines = []
            for indication, _, translations in translation_groups(sense):
                key = " ".join(translations).lower()
                # "(organizzare) to coordinate" then "to coordinate" again:
                # the second adds nothing to a short definition.
                if translations and key not in seen:
                    seen.add(key)
                    line = html.escape(" ".join(translations), quote=False)
                    if indication:
                        line = f"<i>{html.escape(indication, quote=False)}</i> {line}"
                    lines.append(line)
            if lines:
                senses.append("; ".join(lines))
        examples = [text_of(first_with_class(e, "ex")) for e in entry.iter() if has_class(e, "exg")]
    elif profile == "en":
        part_of_speech = text_of(first_with_class(entry, "pos"))
        group = first_with_class(entry, "sg")
        if group is not None:
            for sense in group.iter():
                definition = text_of(first_with_class(sense, "df")) if has_class(sense, "msDict") else ""
                escaped = html.escape(definition, quote=False)
                if definition and len(senses) < limit and escaped not in senses:
                    senses.append(escaped)
            examples = [text_of(first_with_class(e, "ex")) for e in group.iter() if has_class(e, "eg")]
    else:
        raise ValueError(f"No formatter for profile: {profile}")

    example = next((x for x in examples if x), "")
    return {
        "headword": headword,
        "pronunciation": f"/{pronunciation}/" if pronunciation else "",
        "part_of_speech": part_of_speech,
        "definition": as_list(senses),
        "example": bold_whole_word(highlight_word(example, headword)) if example else "",
    }
