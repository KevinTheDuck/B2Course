#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Works from a release folder (b2course next to this script) or from the repo (scripts/).
if [[ -x "${HERE}/b2course" ]]; then REPO_ROOT="${HERE}"; else REPO_ROOT="$(cd "${HERE}/.." && pwd)"; fi
APP_HOME="${HOME}/.local/share/b2course-app"
BIN_LINK="${HOME}/.local/bin/b2course"
DESKTOP_FILE="${HOME}/.local/share/applications/b2course.desktop"

if [[ -x "${REPO_ROOT}/b2course" ]]; then
  BIN_SRC="${REPO_ROOT}/b2course"
elif [[ -f "${REPO_ROOT}/backend/build.zig" ]]; then
  echo "Building B2Course backend & frontend..."
  (cd "${REPO_ROOT}/backend" && zig build -Doptimize=ReleaseSafe)
  BIN_SRC="${REPO_ROOT}/backend/zig-out/bin/b2course"
else
  BIN_SRC="${REPO_ROOT}/b2course"
fi

if [[ -f "${REPO_ROOT}/frontend/package.json" && ! -f "${REPO_ROOT}/frontend/dist/index.html" ]]; then
  (cd "${REPO_ROOT}/frontend" && bun install && bun run build)
fi

echo "Installing B2Course to ${APP_HOME}..."
mkdir -p "${APP_HOME}/frontend" "${HOME}/.local/bin" "${HOME}/.local/share/applications"
cp "${BIN_SRC}" "${APP_HOME}/b2course"
chmod +x "${APP_HOME}/b2course"
rm -rf "${APP_HOME}/frontend/dist"
cp -a "${REPO_ROOT}/frontend/dist" "${APP_HOME}/frontend/dist"
# Keep the learner's courses and any plugins that imported courses installed; only refresh the
# built-in plugins this package ships.
mkdir -p "${APP_HOME}/courses" "${APP_HOME}/plugins" "${APP_HOME}/sources"
for p in "${REPO_ROOT}"/plugins/*/; do
  pid="$(basename "${p}")"
  rm -rf "${APP_HOME}/plugins/${pid}"
  cp -a "${p%/}" "${APP_HOME}/plugins/${pid}"
done

ln -sf "${APP_HOME}/b2course" "${BIN_LINK}"

cat > "${DESKTOP_FILE}" <<EOF
[Desktop Entry]
Type=Application
Name=B2Course
Comment=Interactive Technical Book Learning Studio
Exec=${APP_HOME}/b2course serve --open
Terminal=false
Categories=Education;Development;
EOF

echo "Installed!"
echo "  App menu entry: ${DESKTOP_FILE}"
echo "  Command-line launcher: ${BIN_LINK} (launch with 'b2course')"
