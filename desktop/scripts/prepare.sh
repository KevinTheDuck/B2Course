#!/usr/bin/env bash
# Stages everything the desktop shell bundles. Tauri runs it before `cargo tauri dev` and
# `cargo tauri build` (see tauri.conf.json); it can also be run by hand.
#
#   desktop/binaries/b2course-<rust target triple>[.exe]   the backend, as a Tauri sidecar
#   desktop/resources/frontend/dist/                       the built Vue app
#   desktop/resources/plugins/<id>/                        the built-in plugins (no tests)
#
# Env: ZIG (zig 0.17.1+ binary, default "zig"), SKIP_FRONTEND=1 to reuse frontend/dist,
# TAURI_ENV_TARGET_TRIPLE / TAURI_ENV_DEBUG (set by the Tauri CLI) to pick the target and
# the build mode. Without them it builds a release backend for the host.
set -euo pipefail

DESKTOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "${DESKTOP}/.." && pwd)"
ZIG="${ZIG:-zig}"

triple="${TAURI_ENV_TARGET_TRIPLE:-$(rustc -vV | sed -n 's/^host: //p')}"
case "${triple}" in
  x86_64-unknown-linux-gnu)   zig_target=x86_64-linux-musl ;;
  aarch64-unknown-linux-gnu)  zig_target=aarch64-linux-musl ;;
  x86_64-pc-windows-msvc)     zig_target=x86_64-windows ;;
  aarch64-pc-windows-msvc)    zig_target=aarch64-windows ;;
  x86_64-apple-darwin)        zig_target=x86_64-macos ;;
  aarch64-apple-darwin)       zig_target=aarch64-macos ;;
  *) echo "prepare.sh: unsupported target '${triple}'" >&2; exit 1 ;;
esac
exe=""
[[ "${triple}" == *windows* ]] && exe=".exe"

zig_version="$("${ZIG}" version 2>/dev/null || true)"
case "${zig_version}" in
  0.17.*|0.18.*|0.19.*|0.2[0-9].*) ;;
  *) echo "prepare.sh: need Zig 0.17.1 or newer (found '${zig_version:-none}'). Set ZIG=/path/to/zig." >&2; exit 1 ;;
esac

if [[ "${SKIP_FRONTEND:-0}" != "1" ]]; then
  echo "==> Frontend"
  (cd "${REPO_ROOT}/frontend" && bun install --frozen-lockfile && bun run build)
fi
[[ -f "${REPO_ROOT}/frontend/dist/index.html" ]] || { echo "prepare.sh: frontend/dist is missing" >&2; exit 1; }

optimize=ReleaseSafe
[[ "${TAURI_ENV_DEBUG:-false}" == "true" ]] && optimize=Debug
echo "==> Backend sidecar (${zig_target}, ${optimize})"
build_dir="${DESKTOP}/target/zig-${triple}"
(cd "${REPO_ROOT}/backend" && "${ZIG}" build -Dtarget="${zig_target}" -Doptimize="${optimize}" --prefix "${build_dir}")
mkdir -p "${DESKTOP}/binaries"
cp "${build_dir}/bin/b2course${exe}" "${DESKTOP}/binaries/b2course-${triple}${exe}"
chmod +x "${DESKTOP}/binaries/b2course-${triple}${exe}"

echo "==> Resources"
res="${DESKTOP}/resources"
rm -rf "${res}"
mkdir -p "${res}/frontend" "${res}/plugins"
cp -R "${REPO_ROOT}/frontend/dist" "${res}/frontend/dist"
for p in "${REPO_ROOT}"/plugins/*/; do
  pid="$(basename "${p}")"
  mkdir -p "${res}/plugins/${pid}"
  (cd "${p}" && tar --exclude='./tests' --exclude='__pycache__' --exclude='*.pyc' -cf - .) | tar -xf - -C "${res}/plugins/${pid}"
done
echo "==> Ready: binaries/b2course-${triple}${exe}, resources/"
