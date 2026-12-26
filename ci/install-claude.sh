#!/usr/bin/env bash
# Installs the Claude CLI pinned in ci/claude (npm ci checks every package's integrity
# hash) and puts it on PATH for the job's later steps. A bad release of the CLI can
# therefore not reach a run by itself. No package's install script
# runs except the CLI's own, which links its native binary.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/claude"
DEST="${CLAUDE_INSTALL_DIR:-${RUNNER_TEMP:?}/claude-cli}"
rm -rf "$DEST"; mkdir -p "$DEST"
cp "$SRC/package.json" "$SRC/package-lock.json" "$DEST/"
( cd "$DEST" && npm ci --ignore-scripts --no-audit --no-fund )
( cd "$DEST/node_modules/@anthropic-ai/claude-code" && node install.cjs )   # npm may skip install scripts
"$DEST/node_modules/.bin/claude" --version
[[ -z "${GITHUB_PATH:-}" ]] || echo "$DEST/node_modules/.bin" >> "$GITHUB_PATH"
