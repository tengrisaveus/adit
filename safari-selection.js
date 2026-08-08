var selection = window.getSelection();
var word = selection.toString().trim();

if (!word) {
    completion("\u001F");
} else {
    var node = selection.anchorNode;

    if (node && node.nodeType === 3) {
        node = node.parentElement;
    }

    var text = node
        ? (node.innerText || node.textContent || "")
        : "";

    text = text.replace(/\s+/g, " ").trim();

    completion(word + "\u001F" + text);
}
