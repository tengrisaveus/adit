/* Shared by the card templates; the app inlines it where a template says
   MARK_JS. Anki re-runs card scripts on each card and on the back side, so
   everything here has to be idempotent. */
(function () {
  function stemOf(word) {
    return word.length > 5 ? word.slice(0, Math.max(4, word.length - 3)) : word;
  }

  /* If the sentence already has <b>/<strong>, trust it. Otherwise find the
     target word (or an inflected form sharing its stem) and wrap it. */
  function mark(el) {
    if (el.getAttribute("data-marked") || el.querySelector("b, strong")) return;
    el.setAttribute("data-marked", "1");

    var word = (el.getAttribute("data-word") || "").trim().toLowerCase();
    if (!word) return;

    var walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, null);
    var nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);

    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i];
      var text = node.nodeValue;
      var start = -1, end = -1;

      if (/\s/.test(word)) {
        start = text.toLowerCase().indexOf(word);
        end = start + word.length;
      } else {
        var stem = stemOf(word);
        var re = /[\p{L}\p{M}]+/gu, m;
        while ((m = re.exec(text))) {
          var token = m[0].toLowerCase();
          if (token === word || token.indexOf(stem) === 0) {
            start = m.index;
            end = m.index + m[0].length;
            break;
          }
        }
      }

      if (start < 0) continue;
      var hit = node.splitText(start);
      hit.splitText(end - start);
      var b = document.createElement("b");
      b.className = "mc-auto";
      hit.parentNode.replaceChild(b, hit);
      b.appendChild(hit);
      return;
    }
  }

  /* Production cards: hide the target word, keep its first letter. */
  function cloze(el) {
    if (el.getAttribute("data-clozed")) return;
    el.setAttribute("data-clozed", "1");
    var targets = el.querySelectorAll("b, strong");
    for (var i = 0; i < targets.length; i++) {
      var answer = targets[i].textContent.trim();
      var blank = document.createElement("span");
      blank.className = "mc-blank";
      blank.textContent = answer.charAt(0);
      blank.style.minWidth = Math.max(3, answer.length) * 0.62 + "em";
      targets[i].parentNode.replaceChild(blank, targets[i]);
    }
  }

  /* Sentence audio is an <audio> element, not a [sound:] tag, so Anki does
     not play it when the card opens. Turn it into a play button that plays
     it only when tapped. Old notes with [sound:] keep Anki's own button. */
  var PLAY = '<svg viewBox="0 0 64 64" aria-hidden="true"><circle cx="32" cy="32" r="29"></circle>' +
             '<path d="M56.502,32.301l-37.502,20.101l0.329,-40.804l37.173,20.703Z"></path></svg>';

  function playButton(audio) {
    if (audio.getAttribute("data-button")) return;
    audio.setAttribute("data-button", "1");
    audio.removeAttribute("controls");
    audio.removeAttribute("autoplay");
    audio.pause();
    var button = document.createElement("button");
    button.type = "button";
    button.className = "replay-button mc-play";
    button.setAttribute("aria-label", "[[Play]]");
    button.innerHTML = PLAY;
    button.addEventListener("click", function (event) {
      event.preventDefault();
      event.stopPropagation();
      if (!audio.paused) { audio.pause(); return; }
      try { audio.currentTime = 0; } catch (e) {}
      var playing = audio.play();
      if (playing && playing.catch) playing.catch(function () {});
    });
    audio.addEventListener("play", function () { button.classList.add("mc-playing"); });
    audio.addEventListener("pause", function () { button.classList.remove("mc-playing"); });
    audio.addEventListener("ended", function () { button.classList.remove("mc-playing"); });
    audio.parentNode.insertBefore(button, audio);
  }

  var audios = document.querySelectorAll(".mc audio");
  for (var a = 0; a < audios.length; a++) playButton(audios[a]);

  var sentences = document.querySelectorAll(".mc-sentence[data-word]");
  for (var i = 0; i < sentences.length; i++) mark(sentences[i]);

  var clozes = document.querySelectorAll(".mc-cloze");
  for (var j = 0; j < clozes.length; j++) cloze(clozes[j]);
})();
