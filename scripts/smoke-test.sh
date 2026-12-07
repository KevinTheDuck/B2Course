#!/usr/bin/env bash
# Starts an unpacked B2Course release and checks the basics a learner needs on a fresh machine:
# the app starts, serves the UI, imports a .b2c (installing the plugins it carries), lists and
# opens the course, and exports it again.
#
#   scripts/smoke-test.sh <unpacked-release-dir> <course.b2c>
#
# Runs on Linux, macOS and Windows (Git Bash). Needs curl. Uses a throwaway data folder and port.
set -euo pipefail

REL="$(cd "$1" && pwd)"
BUNDLE="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
PORT="${SMOKE_PORT:-7499}"
BASE="http://127.0.0.1:${PORT}"
WORK="$(mktemp -d)"

BIN="${REL}/b2course"
[[ -f "${BIN}.exe" ]] && BIN="${BIN}.exe"
[[ -f "${BIN}" ]] || { echo "No b2course binary in ${REL}" >&2; exit 1; }

# Throwaway data folder on every OS.
export XDG_DATA_HOME="${WORK}/data" APPDATA="${WORK}/data" HOME="${WORK}/home"
mkdir -p "${XDG_DATA_HOME}" "${HOME}"

fail() { echo "FAIL: $*" >&2; [[ -f "${WORK}/server.log" ]] && { echo "--- server log ---" >&2; tail -50 "${WORK}/server.log" >&2; }; exit 1; }
pass() { echo "ok   $*"; }

cleanup() {
  if [[ -n "${PID:-}" ]]; then kill "${PID}" 2>/dev/null || true; fi
  if command -v taskkill >/dev/null 2>&1; then taskkill //F //IM b2course.exe >/dev/null 2>&1 || true; fi
  rm -rf "${WORK}"
}
trap cleanup EXIT

"${BIN}" serve --port "${PORT}" > "${WORK}/server.log" 2>&1 &
PID=$!

for _ in $(seq 1 60); do
  curl -fsS "${BASE}/api/v1/health" > "${WORK}/health.json" 2>/dev/null && break
  sleep 0.5
done
grep -q '"status":"ok"' "${WORK}/health.json" 2>/dev/null || fail "server did not start"
pass "starts: $(cat "${WORK}/health.json")"

curl -fsS "${BASE}/" | grep -q 'id="app"' || fail "UI (index.html) not served"
pass "serves the UI"

curl -fsS "${BASE}/api/v1/courses" | grep -q '"courses":\[\]' || fail "fresh install should have no courses"
pass "fresh library is empty"

curl -fsS -X POST -H 'Content-Type: application/octet-stream' --data-binary "@${BUNDLE}" \
  "${BASE}/api/v1/courses/import/bundle" > "${WORK}/import.json" || fail "import request failed"
grep -q '"id":"smoke-course"' "${WORK}/import.json" || fail "import: $(cat "${WORK}/import.json")"
grep -q '"installed_plugins":\["smoke-notes"\]' "${WORK}/import.json" || fail "carried plugin not installed: $(cat "${WORK}/import.json")"
pass "imports .b2c and installs its plugin"

curl -fsS "${BASE}/api/v1/plugins" | grep -q '"smoke-notes"' || fail "installed plugin not listed"
curl -fsS "${BASE}/api/v1/courses" | grep -q '"smoke-course"' || fail "imported course not listed"
pass "course and plugin listed"

curl -fsS "${BASE}/api/v1/courses/smoke-course/chapters/01-hello" | grep -q 'Reading a course' || fail "chapter did not open"
pass "opens a chapter"

curl -fsS "${BASE}/api/v1/courses/smoke-course/export" -o "${WORK}/export.b2c" || fail "export request failed"
[[ "$(head -c 2 "${WORK}/export.b2c")" == "PK" ]] || fail "export is not a zip"
pass "exports .b2c ($(wc -c < "${WORK}/export.b2c" | tr -d ' ') bytes)"

echo "All smoke checks passed."
