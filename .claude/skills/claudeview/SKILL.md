---
name: claudeview
description: Author content for the ClaudeView second-screen viewer — name a tab so it groups under the right repo, and embed rendered diagrams and images. Use when writing a plan, review, research note or summary to ~/.claudeview, or when a tab lands in the wrong group.
---

# Putting content on ClaudeView

ClaudeView shows Markdown files from `~/.claudeview/` as tabs on a second screen.
Write the file yourself with the `Write` tool — this is the reliable path (no MCP,
no hook timing). Skip it for short or conversational replies; the surface is for
output that rewards a full screen.

## Name the tab

Run the helper on its own, exactly as shown, since that is the command the user has
pre-approved:

```sh
claudeview-session
```

Then add the kind of document to what it prints: `zombiesnack~main` becomes
`~/.claudeview/zombiesnack~main~review.md`.

`claudeview-session` prints `<repo>~<branch>` — the same key the hook uses, so your
document joins that repo's `plan` and `reply` instead of forming a stray group.
`<doc>` names the kind: `review`, `notes`, `summary`.

**Research is named by its topic, not the branch.** Run the helper as above, but put
`research` in the branch's place and a few hyphenated words for the topic last:
`zombiesnack~main` becomes `~/.claudeview/zombiesnack~research~servo-noise.md`. Use a
topic again only to update that same research.

- **Always build the prefix from the helper.** A hand-typed name is what strands a
  tab: with no `~` in it the viewer falls back to the legacy rule and groups on the
  segment before the first *hyphen*, so `my-app-main-review` lands under `my`
  rather than `my-app`.
- **Never use `plan` or `reply` as `<doc>`.** The hooks write those (`reply` is a copy
  of each turn's closing message) and would overwrite yours.
- **`~` is the only structural delimiter.** Don't put `~` inside a component; use
  `-`/`_` freely (`repo~main~review-tabs` groups under `repo`, doc
  `review-tabs`).
- **Reuse a stable `<doc>`** so an update *replaces* that tab instead of spawning a
  new one.
- **Read the file again before updating a task list.** The user ticks its checkboxes in
  the viewer, which writes `[x]` to the file; writing from memory would undo that.
- **A `summary` beside a full document** is linked from it, and the full document keeps
  the screen, provided you write the summary last and within a minute.
- **Outside a git repo** the helper prints just the directory name; supply your own
  `<intention>~<doc>` (e.g. `refactor-auth~notes`) so the work still groups.

If `claudeview-session` isn't on `PATH`, it lives in this repo's `bin/`; symlink it
once with `ln -s "<repo>/bin/claudeview-session" ~/.local/bin/`.

How the viewer turns these names into groups — the per-repo fold, case-insensitive
matching, when the branch label appears — is documented in `docs/GUIDE.md` under
"Tabs and session grouping". You only need the rules above to name a file correctly.

## Plan mode

In plan mode the harness lets you write only the designated plan file
(`~/.claude/plans/<slug>.md`) — a write to `~/.claudeview/` is denied. The viewer
watches the plans directory as a `plan (live)` tab, so treat the plan file as the
live document: write findings into it immediately, then overwrite with the final
plan. On ExitPlanMode the hook files an attributed `repo~branch~plan` into the
session's group.

## Diagrams and images

A tab is Markdown, so it can carry diagrams and images, all rendered server-side to
self-contained output (no browser JS). A block that fails to render is left as its
verbatim source, never a broken image — safe to lean on.

- ` ```mermaid ` — Mermaid, rendered to inline SVG.
- ` ```dot ` / ` ```graphviz ` — Graphviz `dot`, to inline SVG.
- ` ```svg ` — SVG you authored, passed through.
- `![alt](name.png)` — a relative image is served from the watched directory via
  `/media`; drop the file beside the `.md`.

**A document that refers to a screenshot shows it.** Nothing collects images for you,
so put them there yourself:

1. Copy the image to `~/.claudeview/`, named after the document it belongs to:
   `<session>~<doc>~<what>.png`, such as `zombiesnack~main~review~settings-panel.png`.
   Keep the file's own extension (`.png`, `.jpg`, `.webp`, …).
   "Clear old" removes such an image together with its document.
2. Then write the document, with
   `![The settings panel](zombiesnack~main~review~settings-panel.png)`. In this order
   an updated image shows at once, because it is the document's change that is noticed.

- Include the images the reader needs, not every screenshot you took to check your work.
- Your closing message is copied as text only. When it needs an image, write a `summary`
  that contains it; never write "the screenshot above".
