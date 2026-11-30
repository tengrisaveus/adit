function sentenceSplitter() {
    if (typeof Intl === "undefined" || !Intl.Segmenter) return null;
    var lang = (document.documentElement.lang || "").replace(/_/g, "-");
    try {
        return new Intl.Segmenter(lang || undefined, { granularity: "sentence" });
    } catch (e) {
        return new Intl.Segmenter(undefined, { granularity: "sentence" });
    }
}

function surroundingSentence(range) {
    var node = range.startContainer;
    if (node.nodeType === 3) node = node.parentElement;

    var block = node;
    while (block && block !== document.body) {
        var display = getComputedStyle(block).display;
        if (display !== "inline" && display !== "contents" && display !== "inline-block") break;
        block = block.parentElement;
    }
    block = block || document.body;

    var before = document.createRange();
    before.selectNodeContents(block);
    before.setEnd(range.startContainer, range.startOffset);
    var offset = before.toString().length;
    var text = block.textContent || "";

    var sentences = [];
    var splitter = sentenceSplitter();
    if (splitter) {
        var iterator = splitter.segment(text)[Symbol.iterator]();
        for (var step = iterator.next(); !step.done; step = iterator.next()) {
            sentences.push({ start: step.value.index, text: step.value.segment });
        }
    } else {
        var re = /[^.!?\u2026]+[.!?\u2026]*["'\u00BB\u201D\u2019)]*\s*/g;
        var m = re.exec(text);
        while (m) {
            sentences.push({ start: m.index, text: m[0] });
            m = re.exec(text);
        }
    }

    for (var i = sentences.length - 1; i >= 0; i--) {
        if (sentences[i].start <= offset) return sentences[i].text;
    }
    return text;
}

var selection = window.getSelection();
var word = selection.toString().replace(/\s+/g, " ").trim();

if (!word || selection.rangeCount === 0) {
    completion("\u001F");
} else {
    var sentence = "";
    var problem = "";
    try {
        sentence = surroundingSentence(selection.getRangeAt(0));
    } catch (e) {
        problem = String((e && e.message) || e);
        var parent = selection.anchorNode;
        if (parent && parent.nodeType === 3) parent = parent.parentElement;
        sentence = parent ? (parent.textContent || "") : "";
    }

    completion([
        word,
        sentence.replace(/\s+/g, " ").trim(),
        location.href,
        document.title,
        problem
    ].join("\u001F"));
}
