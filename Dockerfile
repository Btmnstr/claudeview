# Every binary below is an amd64 build; docker-compose.yml pins the platform to match.

# Stage 1 — download the pinned binaries, each verified against its checksum, so
# a replaced release fails the build instead of slipping into an image. When
# bumping a version, take the new checksum from the project's release page where
# it lists one (chroma, mmdr, shfmt); the others publish none.
FROM debian:bookworm-slim AS fetch
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl ca-certificates xz-utils \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /fetch

# The Elm compiler.
RUN curl -fsSL -o elm.gz \
      https://github.com/elm/compiler/releases/download/0.19.1/binary-for-linux-64-bit.gz \
    && echo "e44af52bb27f725a973478e589d990a6428e115fe1bb14f03833134d6c0f155c  elm.gz" | sha256sum -c - \
    && gunzip elm.gz \
    && chmod +x elm

# chroma — a single static Go binary for syntax highlighting.
RUN curl -fsSL -o chroma.tgz \
      https://github.com/alecthomas/chroma/releases/download/v2.14.0/chroma-2.14.0-linux-amd64.tar.gz \
    && echo "c5ac9a5d0b5f49f5a0c8870aad47fd246a33e0a8cd01fae8486b5731d7126033  chroma.tgz" | sha256sum -c - \
    && tar -xzf chroma.tgz chroma

# mmdr — a native Rust Mermaid→SVG renderer (no browser, Node or Puppeteer).
# Renders ```mermaid blocks server-side to inline SVG; ```dot blocks go to
# graphviz, so no headless browser is needed.
RUN curl -fsSL -o mmdr.tgz \
      https://github.com/1jehuang/mermaid-rs-renderer/releases/download/v0.3.1/mmdr-x86_64-unknown-linux-gnu.tar.gz \
    && echo "e1da47b758769bff21b82a480fad640a3b893a90fc0dc321551486f8b50c7200  mmdr.tgz" | sha256sum -c - \
    && tar -xzf mmdr.tgz ./mmdr

# The formatters and the shell linter used by `make check`.
RUN curl -fsSL -o elm-format.tgz \
      https://github.com/avh4/elm-format/releases/download/0.8.7/elm-format-0.8.7-linux-x64.tgz \
    && echo "44344c7b6f838dc5d9495dfe4253280a698c2251ee8cfa29b6d1a032b6efb13b  elm-format.tgz" | sha256sum -c - \
    && tar -xzf elm-format.tgz elm-format
RUN curl -fsSL -o shfmt \
      https://github.com/mvdan/sh/releases/download/v3.8.0/shfmt_v3.8.0_linux_amd64 \
    && echo "27b3c6f9d9592fc5b4856c341d1ff2c88856709b9e76469313642a1d7b558fe0  shfmt" | sha256sum -c - \
    && chmod +x shfmt
RUN curl -fsSL -o shellcheck.txz \
      https://github.com/koalaman/shellcheck/releases/download/v0.10.0/shellcheck-v0.10.0.linux.x86_64.tar.xz \
    && echo "6c881ab0698e4e6ea235245f22832860544f17ba386442fe7e9d629f8cbedf87  shellcheck.txz" | sha256sum -c - \
    && tar -xJf shellcheck.txz --strip-components=1 shellcheck-v0.10.0/shellcheck

# Stage 2 — compile the Elm viewer to a single elm.js.
FROM fetch AS elm
WORKDIR /web
COPY web/elm.json ./
COPY web/src ./src
RUN /fetch/elm make src/Main.elm --optimize --output=elm.js

# Stage 3 — Elixir plus the renderers the server shells out to. Shared by the app
# and the toolchain, so the tests run against the renderers that ship.
# Debian-based image: cmark-gfm (GFM tables etc.) is packaged there, not on Alpine.
FROM elixir:1.16 AS runtime
RUN apt-get update \
    && apt-get install -y --no-install-recommends cmark-gfm graphviz curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --from=fetch /fetch/chroma /fetch/mmdr /usr/local/bin/
RUN chroma --version && mmdr --version

# Stage 4 — the server, serving the compiled assets.
FROM runtime AS app
WORKDIR /app
# Mix loads Hex even to start a finished build, so it is installed where the
# ordinary user that compose runs the server as can read it.
ENV MIX_ENV=prod \
    MIX_HOME=/opt/mix
RUN mix local.hex --force && mix local.rebar --force
COPY server/mix.exs server/mix.lock ./
COPY server/config ./config
RUN mix deps.get --only prod --check-locked && mix deps.compile
COPY server/lib ./lib
RUN mix compile
COPY web/index.html web/theme.css web/theme.js web/viewer.js ./priv/web/
COPY web/JetBrainsMono-Regular.woff2 web/JetBrainsMono-Bold.woff2 ./priv/web/
COPY --from=elm /web/elm.js ./priv/web/elm.js
# The setup guide, seeded into an empty watch dir on first run (see Watcher).
# Outside priv/web, so it is seeded, not served.
COPY content/welcome.md ./priv/welcome.md
ENV WEB_DIR=/app/priv/web \
    WATCH_DIR=/content \
    CLAUDEVIEW_SEED=/app/priv/welcome.md \
    PORT=4790 \
    POLL_MS=1000
EXPOSE 4790
# The build is complete, and the user running it may not write to it.
CMD ["mix", "run", "--no-halt", "--no-compile", "--no-deps-check"]

# Stage 5 — the code-quality toolchain. `make check` runs the checks inside this
# image, so every machine uses the exact same pinned tool versions regardless of
# what (if anything) is installed on the host.
FROM runtime AS tools
RUN apt-get update \
    && apt-get install -y --no-install-recommends make git jq \
    && rm -rf /var/lib/apt/lists/*
COPY --from=fetch /fetch/elm /fetch/elm-format /fetch/shfmt /fetch/shellcheck /usr/local/bin/

WORKDIR /work
CMD ["make", "check"]
