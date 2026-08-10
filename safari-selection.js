var selection = window.getSelection();
var word = selection.toString().trim();
var node = selection.anchorNode;

var text = "";

if (node) {
    text = node.textContent || "";
}

var offset = selection.anchorOffset;
var start = 0;
var end = text.length;

// Find the start of the sentence containing the selection.
for (var i = offset - 1; i >= 0; i--) {
    if (
        text[i] === "." ||
        text[i] === "!" ||
        text[i] === "?" ||
        text[i] === "\n"
    ) {
        start = i + 1;
        break;
    }
}

// Find the end of the sentence containing the selection.
for (var j = offset + word.length; j < text.length; j++) {
    if (
        text[j] === "." ||
        text[j] === "!" ||
        text[j] === "?" ||
        text[j] === "\n"
    ) {
        end = j + 1;
        break;
    }
}

var sentence = text
    .slice(start, end)
    .replace(/\s+/g, " ")
    .trim();

completion(word + "\u001F" + sentence);
