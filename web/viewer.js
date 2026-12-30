// Renders a server-produced HTML string. Elm sets `docName` (which document)
// and `content` (its HTML). The element remembers each document's scroll
// position for the life of the page, so switching tabs and coming back lands
// you where you left off. Positions live in a per-instance Map; because Elm
// reuses this one element across every switch, the Map survives with it.
customElements.define("raw-html", class extends HTMLElement {
  constructor() {
    super();
    this._scrolls = new Map();   // doc name -> scrollTop, this session only
    this._doc = null;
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
      if (this._nextHtml !== this._content) {
        this._content = this._nextHtml;
        this.innerHTML = this._content;
      }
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
