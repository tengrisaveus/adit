var selection = window.getSelection();
var word = selection.toString().trim();

function normalize(text) {
    return (text || "").replace(/\s+/g, " ").trim();
}

function sentenceContaining(text, index) {
    if (typeof Intl !== "undefined" && Intl.Segmenter) {
        var segmenter = new Intl.Segmenter(undefined, { granularity: "sentence" });
        var segments = segmenter.segment(text);

        for (var part of segments) {
            var start = part.index;
            var end = start + part.segment.length;
            if (index >= start && index < end) {
                return normalize(part.segment);
            }
        }
    }

    var left = 0;
    var right = text.length;

    for (var i = index - 1; i >= 0; i--) {
        if (text[i] === "." || text[i] === "!" || text[i] === "?" || text[i] === "\n") {
            left = i + 1;
            break;
        }
    }

    for (var j = index; j < text.length; j++) {
        if (text[j] === "." || text[j] === "!" || text[j] === "?" || text[j] === "\n") {
            right = j + 1;
            break;
        }
    }

    return normalize(text.slice(left, right));
}

if (!word || selection.rangeCount === 0) {
    completion("\u001F");
} else {
    var range = selection.getRangeAt(0);
    var node = range.startContainer;
    var element = node.nodeType === 3 ? node.parentElement : node;

    var root = element && element.closest
        ? element.closest("p, li, blockquote, figcaption, td, th, dd, dt, h1, h2, h3, h4, h5, h6")
        : null;

    if (!root && element) {
        var current = element;
        while (current && current !== document.body) {
            var display = window.getComputedStyle(current).display;
            var candidate = normalize(current.textContent);

            if ((display === "block" || display === "list-item" || display === "table-cell") &&
                candidate.length > word.length + 8) {
                root = current;
                break;
            }

            current = current.parentElement;
        }
    }

    root = root || element;

    var rawText = root ? (root.textContent || "") : "";
    var offset = 0;

    if (root) {
        try {
            var before = document.createRange();
            before.selectNodeContents(root);
            before.setEnd(range.startContainer, range.startOffset);
            offset = before.toString().length;
        } catch (error) {
            offset = rawText.toLowerCase().indexOf(word.toLowerCase());
            if (offset < 0) offset = 0;
        }
    }

    var sentence = sentenceContaining(rawText, offset);
    if (!sentence) {
        sentence = normalize(rawText);
    }

    completion(word + "\u001F" + sentence);
}
