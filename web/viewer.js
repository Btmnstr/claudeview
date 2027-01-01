var CHECKBOX = "input[type=checkbox]";
var untick = function (html) { return html.replaceAll(' checked=""', ""); };

// Renders a server-produced HTML string. Elm sets `docName` (which document)
// and `content` (its HTML). The element remembers each document's scroll
// position for the life of the page, so switching tabs and coming back lands
// you where you left off. Positions live in a per-instance Map; because Elm
// reuses this one element across every switch, the Map survives with it.
//
// A click on a checkbox is sent to the server, which ticks it in the document's file.
customElements.define("raw-html", class extends HTMLElement {
  constructor() {
    super();
    this._scrolls = new Map();   // doc name -> scrollTop, this session only
    this._doc = null;
    this._sending = Promise.resolve();   // the ticks so far, sent one at a time
    this.addEventListener("change", (event) => {
      if (event.target.dataset.task) this._sendTick(event.target);
    });
    // Continuously record the displayed document's position, so the outgoing
    // one is already saved by the time we switch away, and tell Elm whether we
    // are at the top so it can auto-pin the reader off the top.
    this.addEventListener("scroll", () => {
      if (this._doc !== null) this._scrolls.set(this._doc, this.scrollTop);
      this._reportTop();
    });
  }

  // `app` is the hoisted Elm handle below; guarded because the first content
  // apply can run before it is assigned.
  _reportTop() {
    if (app && app.ports.scrollState) app.ports.scrollState.send(this.scrollTop <= 8);
  }

  // The box already shows the click. When the server refuses (the document changed
  // under us) or is gone, go back to what the file last said and ask for news.
  _sendTick(box) {
    const body = JSON.stringify({
      document: this._doc, task: box.dataset.task, checked: box.checked
    });
    this._sending = this._sending
      .then(() => fetch("/tick", { method: "POST", body }))
      .then((response) => { if (!response.ok) throw new Error(response.status); })
      .catch(() => {
        this._showTicks(this._content);
        app.ports.sseMessage.send("changed");
      });
  }

  _showTicks(html) {
    const wanted = document.createElement("template");
    wanted.innerHTML = html;
    const boxes = this.querySelectorAll(CHECKBOX);
    wanted.content.querySelectorAll(CHECKBOX).forEach((box, i) => {
      boxes[i].checked = box.checked;
    });
  }

  // Replacing the page would take the keyboard focus and any selected text with it,
  // so when only ticks changed, change only those.
  _show(html) {
    const ticksOnly = this._nextDoc === this._doc && untick(html) === untick(this._content);
    this._content = html;
    if (ticksOnly) this._showTicks(html);
    else this.innerHTML = html;
  }

  set docName(value) { this._nextDoc = value; this._schedule(); }
  set content(value) { this._nextHtml = value; this._schedule(); }
  get content() { return this._content; }

  // Elm sets docName and content in the same DOM patch; coalesce them into a
  // single apply so restore runs once, after both are set — order-independent.
  _schedule() {
    if (this._queued) return;
    this._queued = true;
    queueMicrotask(() => {
      this._queued = false;
      if (this._nextHtml !== this._content) this._show(this._nextHtml);
      // Restore only on a real switch; a same-doc content update (an SSE
      // rewrite of the doc you're reading) keeps its position, not top.
      if (this._nextDoc !== this._doc) {
        this._doc = this._nextDoc;
        this.scrollTop = this._scrolls.get(this._doc) || 0;
      }
      // Report after applying, so restoring a scrolled doc re-pins it and a
      // fresh top-of-doc reports unpinned.
      this._reportTop();
    });
  }
});

// The dropdown of a tab group. It opens at its group's left edge, and moves left
// by as much as it takes to stay inside the window.
var WINDOW_MARGIN = 16;   // the tab bar's own side padding
customElements.define("group-menu", class extends HTMLElement {
  connectedCallback() {
    this._resizes = new ResizeObserver(() => this._keepInWindow());
    this._resizes.observe(this);
    this._resizes.observe(document.documentElement);
  }

  disconnectedCallback() { this._resizes.disconnect(); }

  _keepInWindow() {
    const groupLeft = this.parentElement.getBoundingClientRect().left;
    const room = document.documentElement.clientWidth - WINDOW_MARGIN - groupLeft;
    this.style.left = Math.min(0, room - this.offsetWidth) + "px";
  }
});

// The browser offers its clipboard only over HTTPS or on localhost. Elsewhere, such
// as a viewer on another machine, the older way is to copy a selection.
var copyText = async function (text) {
  if (navigator.clipboard) return navigator.clipboard.writeText(text);
  const focused = document.activeElement;
  const field = document.createElement("textarea");
  field.value = text;
  field.style.position = "fixed";   // in view already, so selecting it scrolls nothing
  document.body.append(field);
  field.select();
  const copied = document.execCommand("copy");
  field.remove();
  focused.focus();
  if (!copied) throw new Error("the browser refused to copy");
};

// Copies `text`, which Elm sets, when the button inside it is clicked. How that went
// shows for a moment as `data-result`, which theme.css turns into the button's icon.
var RESULT_MS = 1500;
customElements.define("copy-button", class extends HTMLElement {
  constructor() {
    super();
    this.addEventListener("click", () => {
      const text = this._text;
      copyText(text).then(() => "copied", () => "failed").then((result) => {
        if (text === this._text) this._show(result);
      });
    });
  }

  // Another document's path: the result shown is no longer about this one.
  set text(value) { this._text = value; this._clear(); }

  _show(result) {
    this._clear();
    this.dataset.result = result;
    this._timer = setTimeout(() => this._clear(), RESULT_MS);
  }

  _clear() {
    clearTimeout(this._timer);
    delete this.dataset.result;
  }
});

// The documents starred in this browser. Elm refuses to start on a flag of the
// wrong shape, so a damaged value has to read as no stars, not as a blank page.
var STARRED = "claudeview-starred";
var savedStars = function () {
  try {
    var names = JSON.parse(localStorage.getItem(STARRED));
    return names.filter(function (name) { return typeof name === "string"; });
  } catch (_) {
    return [];
  }
};

// Hand the resolved theme and the stars to Elm as flags; Elm owns both from here
// and asks us back (via setTheme and saveStars) to remember a new choice.
var app = Elm.Main.init({
  node: document.getElementById("app"),
  flags: {
    theme: document.documentElement.getAttribute("data-theme"),
    starred: savedStars()
  }
});

app.ports.setTheme.subscribe(function (t) {
  document.documentElement.setAttribute("data-theme", t);
  localStorage.setItem("claudeview-theme", t);
});

app.ports.saveStars.subscribe(function (names) {
  localStorage.setItem(STARRED, JSON.stringify(names));
});

// Raised only in the *other* windows of this browser; a null key means all of
// localStorage was cleared.
window.addEventListener("storage", function (event) {
  if (event.key === STARRED || event.key === null) {
    app.ports.starsChanged.send(savedStars());
  }
});

// EventSource reconnects on its own, so a server restart self-heals.
var events = new EventSource("/events");
events.onmessage = function (event) {
  app.ports.sseMessage.send(event.data);
};
events.onopen = function () {
  app.ports.sseStatus.send(true);
};
events.onerror = function () {
  app.ports.sseStatus.send(false);
};

// Browser-tab marker. The favicon is a self-contained SVG — it carries its
// own accent background, so it reads on a light or dark tab strip — and the
// badged variant adds a red corner dot. Elm raises notifyUpdate only when a
// refresh brought genuinely new content; we mark the tab if it is hidden, and
// both the favicon and a "●" title prefix clear when the tab is activated.
var favicon = document.getElementById("favicon");
var icon = function (badged) {
  return "data:image/svg+xml," + encodeURIComponent(
    "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'>" +
      "<rect width='32' height='32' rx='7' fill='#2f5fa0'/>" +
      "<rect x='9' y='9' width='14' height='2.6' rx='1.3' fill='#fff'/>" +
      "<rect x='9' y='14.7' width='14' height='2.6' rx='1.3' fill='#fff'/>" +
      "<rect x='9' y='20.4' width='9' height='2.6' rx='1.3' fill='#fff'/>" +
      (badged
        ? "<circle cx='25' cy='7' r='6.5' fill='#faf9f5'/>" +
          "<circle cx='25' cy='7' r='4.5' fill='#e5484d'/>"
        : "") +
    "</svg>");
};
var PLAIN = icon(false), BADGED = icon(true);
favicon.href = PLAIN;

var marked = false;
var markTab = function () {
  if (marked) return;
  marked = true;
  favicon.href = BADGED;
  document.title = "● ClaudeView";
};
var clearTab = function () {
  if (!marked) return;
  marked = false;
  favicon.href = PLAIN;
  document.title = "ClaudeView";
};

// Mark the tab strip only when the update arrives on a tab the user is not
// looking at — exactly the "wrong tab is active" case (document.hidden).
app.ports.notifyUpdate.subscribe(function () {
  if (document.hidden) markTab();
});

// A backgrounded tab can be frozen or throttled, and an SSE "changed" that
// arrives then may be dropped — the keep-alive holds the connection open, so
// no reconnect re-syncs it and the view goes stale. Treat re-activation as a
// sync point: clear any tab marker and replay the "changed" nudge Elm acts on.
// Switching browser tabs raises both events below at once; one sync is enough.
var justSynced = false;
var onActivate = function () {
  clearTab();
  if (justSynced) return;
  justSynced = true;
  setTimeout(function () { justSynced = false; }, 500);
  app.ports.sseMessage.send("changed");
};
document.addEventListener("visibilitychange", function () {
  if (document.visibilityState === "visible") onActivate();
});
window.addEventListener("focus", onActivate);
