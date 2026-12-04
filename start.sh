#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Portable unpacked release layout (b2course binary sits next to start.sh)
if [[ -x "${ROOT_DIR}/b2course" ]]; then
  exec "${ROOT_DIR}/b2course" serve --open "$@"
fi

BIN="${ROOT_DIR}/backend/zig-out/bin/b2course"
if [[ ! -x "${BIN}" ]]; then
  echo "First-time setup: building B2Course backend..."
  (cd "${ROOT_DIR}/backend" && zig build)
fi

if [[ ! -f "${ROOT_DIR}/frontend/dist/index.html" ]]; then
  echo "First-time setup: building B2Course frontend..."
  (cd "${ROOT_DIR}/frontend" && bun install && bun run build)
fi

exec "${BIN}" serve --open "$@"
