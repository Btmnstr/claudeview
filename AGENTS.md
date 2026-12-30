# AGENTS.md

Orientation for an AI assistant working in this repo. Keep it small; read the
source — it is short and heavily commented.

## What it is

ClaudeView is a browser viewer for long-form Markdown that an AI writes to a
watched directory. Each `.md` file in `WATCH_DIR` (default `~/.claudeview/`) is a
tab; the newest-modified is auto-focused. "Claude controls the viewer" is just
Claude using the `Write` tool — no plugin, no protocol.

## Architecture

One rendering pipeline, one content store. Data flows one way:

```
file write → Watcher (poll) → Render (cmark-gfm + chroma) → Store (HTML per tab)
           → SSE ping "changed" → Elm viewer fetches GET /content → re-renders
```

**Server** — Elixir, `server/lib/claudeview/` (Bandit + Plug + Jason, no Phoenix):

| Module | Role |
|---|---|
| `application.ex` | Supervises Store, Watcher, Bandit; a crash restarts everything after it. |
| `config.ex` | Every setting, read from env vars. |
| `watch_dir.ex` | What a watched directory is: the `WATCH_DIR` specs, its documents, the newest one, and the file behind a tab or image name. |
| `watcher.ex` | Polls the watched directories by `{mtime, size}`; renders changed files into the Store. Polling (not inotify) is deliberate — it works over NFS. |
| `render.ex` | Markdown → HTML via the `cmark-gfm` CLI, then transforms each fenced block: `mermaid`/`dot`/`svg` → inline SVG (via `mmdr`/`dot`), other known languages → `chroma` highlighting, else verbatim. Relative `<img>` links are routed through `/media`, with the file's mtime so a replaced image is fetched again. Every transform is best-effort — a failure falls back to the verbatim block. |
| `task_list.ex` | Checkboxes: gives each one on the page its state and place in the file, and ticks it there by writing that one byte. A page behind the file is refused. |
| `store.ex` | GenServer: rendered HTML `%{html, mtime}` per tab + SSE subscribers. `mtime` is when the tab last had new content, so a tick leaves it alone. |
| `gc.ex` | Deletes the documents the viewer names, with the images named after them. |
| `router.ex` | HTTP: viewer + assets, `GET /content` (JSON snapshot, sets focus = newest), `GET /events` (SSE), `GET /media/<name>` (author images), `GET /download/<name>` (raw Markdown), `POST /push?tab=`, `POST /tick` (set a checkbox), `POST /delete` (remove the named docs). Bad input gets a 4xx, a cross-site POST a 403, and every response a `Content-Security-Policy`. |

**Client** — Elm, single file `web/src/Main.elm` (`Browser.element`). It never
parses Markdown: the server ships rendered HTML strings, injected via a
`raw-html` custom element (`web/viewer.js`). Inline scripts are blocked by the
policy, so browser code belongs in that file. SSE is a bare doorbell; the payload
always arrives via `GET /content`. Styling in `web/theme.css` (light/dark).

## Toolchain — never install Elixir/Elm locally

Everything runs in a pinned Docker image via the Makefile. The host needs only
Docker + make (host Elixir is too old — 1.14 vs required 1.15).

```
make check        # full gate: format-check, hex.audit, compile --warnings-as-errors, credo --strict, tests, elm make
make check-fast   # format + shell lint only (the pre-commit hook)
make format       # apply mix format / elm-format / shfmt in place
```

Run the app to eyeball a change: `docker compose build claudeview` then run the
`claudeview-claudeview` image with `-e WATCH_DIR=/content -v <dir>:/content`; both
images have `cmark-gfm`, `chroma`, `graphviz` and `mmdr` (the shared `runtime` stage).

Tests: `server/test/` (ExUnit) and `hooks/claudeview-lib-test.sh`, both part of
`make check`. For ExUnit alone: `... tools sh -c 'cd server && mix test'`.
`test_helper.exs` boots the app on a free port and scratch directories, so the
supervised `Store` is already running — reuse it with unique tab names rather than
`start_supervised` (which collides on the name). Get a temporary directory from
`setup {Claudeview.ScratchDir, :create}`, not `:tmp_dir`, which is unreliable on NFS.

## Config (server env vars — see docs/GUIDE.md "Configuration")

`PORT` `WATCH_DIR` `POLL_MS` `CLAUDEVIEW_LABEL` `WEB_DIR` `CLAUDEVIEW_SEED`.
`config/config.exs` is intentionally empty.

## Conventions

- Readability first: short, well-named functions; comments explain *why*, not how.
  Functions over methods; files are namespaces. Match the surrounding style.
- Idiomatic Elixir/Elm. Keep dependencies minimal and mature.
- Git: never `git add -A` (stage files individually); `git mv`/`git rm` to keep
  history; many small focused commits; messages complete "If applied, this commit
  will…" with a leading capital and no attribution footer. Work on a branch.
- Always run `make check` (or at least `make format`) before committing.
