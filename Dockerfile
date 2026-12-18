# OpenCode v2 remote server, extended from the official image.
#
# Base (Alpine + opencode binary) is owned by upstream; this layer adds only
# the agent toolchain: git/gh/ssh, Node.js (Alpine apk), pnpm/yarn via
# Corepack, and the dev tools (codegraph, tokscale, wakatime, rtk, claude).
# Version pin = image tag (single source; see docker-compose.yaml).
# Designed for OpenCode v2: pinned to the v2 line. Override via build arg to
# bump; the build smoke test fails loudly on a bad pin.
ARG OPENCODE_VERSION=2.6.1
# `:-2.6.1` (not just `2.6.1`): Coolify forwards env vars as build args even
# when blank, and an empty build arg overrides the ARG default — the guard
# makes blank behave as unset so the default applies.
FROM ghcr.io/anomalyco/opencode:${OPENCODE_VERSION:-2.6.1}

USER root

# Node is pinned to 24 (Krypton, maintenance LTS): the base image's
# v3.25 repos ship nodejs 26.x (Lithium, current Active LTS), but
# CodeGraph 1.6.7 hard-blocks all Node >= 25 and declares engines
# <25 (the V8 turboshaft Zone OOM was Node 25.x; upstream PR #3236
# to allow Node 26 is open, unmerged), which fails the smoke test
# below. Revisit when a CodeGraph release allows Node 26. Node's
# ICU deps are pinned from the same v3.24 repo: v3.25's icu-libs 78.3
# breaks the \p{Emoji} regex CodeGraph loads on init, so indexing
# fails at runtime even though `codegraph --version` passes. Both
# pins are signed with keys already in the base image and must move
# together; npm and the rest stay on the base image's v3.25 repos.
# `:-24.24.0-r0` guards blank build args (Coolify forwards empties).
ARG NODEJS_VERSION=24.24.0-r0

# Agent toolchain (Alpine equivalents of the former Debian set)
RUN apk add --no-cache --repository=https://dl-cdn.alpinelinux.org/alpine/v3.24/main \
    bash curl ca-certificates git github-cli openssh-client \
    nodejs=${NODEJS_VERSION:-24.24.0-r0} icu-libs=78.1-r0 icu-data-en=78.1-r0 \
    npm procps xdg-utils \
    && rm -rf /var/cache/apk/*

# Non-root user (base image runs as root)
RUN adduser -D -s /bin/bash -h /home/opencode opencode \
    && mkdir -p /home/opencode/workspace \
    && mkdir -p /opt/npm-global/bin /opt/corepack \
    && chown -R opencode:opencode /home/opencode /opt/npm-global /opt/corepack

# Copy entrypoint to system path (outside home volume)
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

# Toolchain versions (override any via build args; the smoke test below
# validates every binary, so a bad version fails the build).
ARG PNPM_VERSION=12.29.0
ARG YARN_VERSION=4.19.0
ARG RTK_VERSION=v1.4.0
ARG CODEGRAPH_VERSION=latest
ARG TOKSCALE_VERSION=latest
ARG WAKATIME_VERSION=latest
ARG CLAUDE_CODE_VERSION=latest

# System toolchain locations (outside the home volume so named volumes can
# never shadow them; see ADR-0006). Runtime `npm install -g` still works for
# the opencode user because /opt/npm-global and /opt/corepack stay writable
# by them; ad-hoc global installs land in the image layer and are intentionally
# ephemeral — project-local installs persist via the workspace volume.
ENV NPM_CONFIG_PREFIX=/opt/npm-global
ENV COREPACK_HOME=/opt/corepack
ENV PATH=/opt/npm-global/bin:/usr/local/bin:/home/opencode/.opencode/bin:/home/opencode/.local/bin:$PATH

# Corepack shims go to /usr/local/bin (image layer) and activations to
# $COREPACK_HOME (/opt); a bare `corepack enable` would target a
# HOME-adjacent directory that the home volume shadows.
RUN npm install -g corepack \
    && corepack enable --install-directory /usr/local/bin \
    && corepack prepare pnpm@${PNPM_VERSION:-12.29.0} --activate \
    && corepack prepare yarn@${YARN_VERSION:-4.19.0} --activate \
    && chown -R opencode:opencode /opt/npm-global /opt/corepack

# RTK binary to /usr/local/bin (image layer). The installer defaults to
# $HOME/.local/bin, so relocate it; `rtk init` (config, home volume) runs in
# the entrypoint on every start instead of here.
RUN curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | RTK_VERSION=${RTK_VERSION} sh \
    && (test -x /usr/local/bin/rtk || mv /root/.local/bin/rtk /usr/local/bin/rtk) \
    && chmod +x /usr/local/bin/rtk

# Dev-tool binaries to the system npm prefix. MCP/plugin wiring is
# home-volume state and is ensured by the entrypoint, not baked here.
# Claude Code ships musl builds, so no wrapper is needed. npm 12
# (Alpine v3.25's npm) skips install scripts by default; Claude Code's
# postinstall links its native binary, so allow scripts for that
# package only — codegraph/tokscale/wakatime need none.
RUN npm install -g @colbymchenry/codegraph@${CODEGRAPH_VERSION:-latest} tokscale@${TOKSCALE_VERSION:-latest} opencode-wakatime@${WAKATIME_VERSION:-latest} @anthropic-ai/claude-code@${CLAUDE_CODE_VERSION:-latest} --allow-scripts=@anthropic-ai/claude-code \
    && chown -R opencode:opencode /opt/npm-global /opt/corepack

# CodeGraph's npm launcher execs a vendored glibc-linked Node that cannot run
# on musl (Alpine: "cannot execute: required file not found"). The bundle's JS
# runs fine on the image's system Node 24 (verified), so replace the bin shim
# with a wrapper that resolves the platform bundle at runtime. The shell
# installer (install.sh) is not an alternative: it fetches the same glibc
# bundle and installs into $HOME (the shadowed volume) unpinned by default.
RUN rm -f /opt/npm-global/bin/codegraph && printf '%s\n' \
    '#!/bin/sh' \
    '# codegraph ships a glibc-linked node that cannot execute on musl;' \
    '# run the bundle JS on the image system node instead.' \
    'for d in /opt/npm-global/lib/node_modules/@colbymchenry/codegraph/node_modules/@colbymchenry/codegraph-*/; do' \
    '  if [ -f "$d/lib/dist/bin/codegraph.js" ]; then' \
    '    exec /usr/bin/node "$d/lib/dist/bin/codegraph.js" "$@"' \
    '  fi' \
    'done' \
    'echo "codegraph: platform bundle not found under @colbymchenry" >&2' \
    'exit 1' \
    > /opt/npm-global/bin/codegraph \
    && chmod +x /opt/npm-global/bin/codegraph

# Build-time smoke test: every toolchain binary must execute, and
# CodeGraph must actually index (a passing `--version` does not prove
# indexing works — see the ICU pin above). A tool that installs but
# cannot run (e.g. a musl-incompatible bundle) fails the build
# instead of shipping a broken image.
RUN pnpm --version \
    && yarn --version \
    && codegraph --version \
    && tokscale --version \
    && rtk --version \
    && claude --version \
    && test -d /opt/npm-global/lib/node_modules/opencode-wakatime \
    && mkdir -p /tmp/codegraph-smoke/src \
    && printf 'export function smoke() { return 1; }\n' > /tmp/codegraph-smoke/src/smoke.js \
    && (cd /tmp/codegraph-smoke && CODEGRAPH_TELEMETRY=0 codegraph init -i) \
    && test -d /tmp/codegraph-smoke/.codegraph \
    && rm -rf /tmp/codegraph-smoke

# Switch to opencode user for all subsequent commands
USER opencode
ENV HOME=/home/opencode

# Create config/data directories (home-volume state). ~/.opencode/bin is
# opencode's own self-update location and ~/.local/bin is the conventional
# user bin dir; both stay on PATH after the system entries. The obsolete
# ~/.npm-global prefix is intentionally absent: globals live in /opt.
RUN mkdir -p ~/.config/opencode ~/.local/share/opencode ~/.local/bin

WORKDIR /home/opencode

EXPOSE 4096

# Static OCI labels only: no version label, so a version bump can never leave
# a stale label behind (the pinned base image tag is the version source).
LABEL org.opencontainers.image.title="opencode-dock" \
      org.opencontainers.image.description="OpenCode v2 remote server with agent toolchain (Coolify or plain Docker)" \
      org.opencontainers.image.source="https://github.com/agustinusnathaniel/opencode-dock"

# No Dockerfile HEALTHCHECK: docker-compose.yaml defines the single healthcheck
# (compose overrides the image value whenever both exist), so one definition
# lives there and none can drift.

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
# Absolute image path (not bare `opencode`): an upgraded opencode-home volume
# may still contain a previous ~/.opencode/bin/opencode that shadows PATH and
# cannot execute on this base (e.g. v1 glibc binary on Alpine/musl). The server
# must always be the image-pinned binary.
CMD ["/usr/local/bin/opencode", "serve", "--hostname", "0.0.0.0", "--port", "4096"]
