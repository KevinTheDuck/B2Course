#!/usr/bin/env bash
# Starts an unpacked B2Course release and checks the basics a learner needs on a fresh machine:
# the app starts, serves the UI, imports a .b2c (installing the plugins it carries), lists and
# opens the course, installs the dependency the course declares (downloaded from a local server,
# checksum-verified, unpacked, found on PATH), and exports the course again.
#
#   scripts/smoke-test.sh <unpacked-release-dir> <course.b2c> [deps-fixture-dir]
#
# Runs on Linux, macOS and Windows (Git Bash). Needs curl, and Python to serve the dependency
# fixture (tests/fixtures/deps by default). Uses a throwaway data folder and ports.
set -euo pipefail

REL="$(cd "$1" && pwd)"
BUNDLE="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
DEPS_FIXTURES="$(cd "${3:-$(dirname "${BASH_SOURCE[0]}")/../tests/fixtures/deps}" && pwd)"
DEPS_PORT=7498   # must match the URLs in tests/fixtures/smoke-course/course.json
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
# Like curl -f, but keeps the response body so a failure says what the server answered.
fetch() {
  local out="$1"; shift
  local code
  code="$(curl -sS -o "${out}" -w '%{http_code}' "$@")" || return 1
  [[ "${code}" == 2* ]] || { echo "HTTP ${code}: $(cat "${out}")" >&2; return 1; }
}

cleanup() {
  if [[ -n "${PID:-}" ]]; then kill "${PID}" 2>/dev/null || true; fi
  if [[ -n "${DEPS_PID:-}" ]]; then kill "${DEPS_PID}" 2>/dev/null || true; fi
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

fetch "${WORK}/import.json" -X POST -H 'Content-Type: application/octet-stream' --data-binary "@${BUNDLE}" \
  "${BASE}/api/v1/courses/import/bundle" || fail "import request failed"
grep -q '"id":"smoke-course"' "${WORK}/import.json" || fail "import: $(cat "${WORK}/import.json")"
grep -q '"installed_plugins":\["smoke-notes"\]' "${WORK}/import.json" || fail "carried plugin not installed: $(cat "${WORK}/import.json")"
pass "imports .b2c and installs its plugin"

curl -fsS "${BASE}/api/v1/plugins" | grep -q '"smoke-notes"' || fail "installed plugin not listed"
curl -fsS "${BASE}/api/v1/courses" | grep -q '"smoke-course"' || fail "imported course not listed"
pass "course and plugin listed"

curl -fsS "${BASE}/api/v1/courses/smoke-course/chapters/01-hello" | grep -q 'Reading a course' || fail "chapter did not open"
pass "opens a chapter"

PY="$(command -v python3 || command -v python || true)"
[[ -n "${PY}" ]] || fail "need python to serve the dependency fixture"
"${PY}" -m http.server "${DEPS_PORT}" --bind 127.0.0.1 --directory "${DEPS_FIXTURES}" > "${WORK}/deps-server.log" 2>&1 &
DEPS_PID=$!
for _ in $(seq 1 40); do curl -fsS -o /dev/null "http://127.0.0.1:${DEPS_PORT}/faketool.zip" 2>/dev/null && break; sleep 0.25; done

curl -fsS "${BASE}/api/v1/courses/smoke-course/deps" > "${WORK}/deps.json" || fail "deps request failed"
grep -q '"id":"faketool"' "${WORK}/deps.json" || fail "course dependency not listed: $(cat "${WORK}/deps.json")"
grep -q '"status":"missing"' "${WORK}/deps.json" || fail "fake tool should start missing: $(cat "${WORK}/deps.json")"
pass "lists the course's dependencies"

fetch "${WORK}/install.json" -X POST -H 'Content-Type: application/json' --data '{"course_id":"smoke-course","id":"faketool"}' \
  "${BASE}/api/v1/deps/install" || fail "install request failed"
JOB="$(sed -n 's/.*"job_id":\([0-9]*\).*/\1/p' "${WORK}/install.json")"
[[ -n "${JOB}" ]] || fail "install did not start: $(cat "${WORK}/install.json")"
for _ in $(seq 1 120); do
  fetch "${WORK}/job.json" "${BASE}/api/v1/deps/jobs/${JOB}" || fail "job request failed"
  grep -q '"state":"running"' "${WORK}/job.json" || break
  sleep 0.5
done
grep -q '"state":"done"' "${WORK}/job.json" || fail "install failed: $(cat "${WORK}/job.json")"
fetch "${WORK}/deps.json" "${BASE}/api/v1/courses/smoke-course/deps" || fail "deps recheck failed"
grep -q '"status":"ready","version":"1.2.3","where":"managed"' "${WORK}/deps.json" || fail "installed tool not found: $(cat "${WORK}/deps.json")"
pass "downloads, verifies, unpacks and finds a dependency"

fetch "${WORK}/export.b2c" "${BASE}/api/v1/courses/smoke-course/export" || fail "export request failed"
[[ "$(head -c 2 "${WORK}/export.b2c")" == "PK" ]] || fail "export is not a zip"
pass "exports .b2c ($(wc -c < "${WORK}/export.b2c" | tr -d ' ') bytes)"

echo "All smoke checks passed."
