#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_BASE="${REPO_ROOT}/dist"
BUNDLE_NAME="b2course-linux-x86_64"
BUNDLE_DIR="${OUT_BASE}/${BUNDLE_NAME}"

echo "Building frontend production bundle..."
(cd "${REPO_ROOT}/frontend" && bun run build)

echo "Building Zig ReleaseSafe backend binary..."
(cd "${REPO_ROOT}/backend" && zig build -Doptimize=ReleaseSafe)

echo "Assembling portable bundle at ${BUNDLE_DIR}..."
rm -rf "${BUNDLE_DIR}"
mkdir -p "${BUNDLE_DIR}/frontend" "${BUNDLE_DIR}/sources"

cp "${REPO_ROOT}/backend/zig-out/bin/b2course" "${BUNDLE_DIR}/b2course"
chmod +x "${BUNDLE_DIR}/b2course"
cp -a "${REPO_ROOT}/frontend/dist" "${BUNDLE_DIR}/frontend/dist"
cp -a "${REPO_ROOT}/courses" "${BUNDLE_DIR}/courses"
cp -a "${REPO_ROOT}/plugins" "${BUNDLE_DIR}/plugins"
cp "${REPO_ROOT}/start.sh" "${BUNDLE_DIR}/start.sh"
chmod +x "${BUNDLE_DIR}/start.sh"
cp "${REPO_ROOT}/start.bat" "${BUNDLE_DIR}/start.bat"

cat > "${BUNDLE_DIR}/HOW_TO_START.txt" <<'EOF'
B2Course — Quick Launch Guide
=============================

Linux:
  Double-click `b2course` (or `start.sh`), or open a terminal in this folder and run:
    ./start.sh

It automatically starts the local learning server and opens B2Course in your web browser.
Press Ctrl+C in the terminal window to stop the app when finished.

Your saved progress & code workspaces are stored safely in:
  Linux:   ~/.local/share/b2course/
  Windows: %APPDATA%\b2course\
EOF

tar -C "${OUT_BASE}" -czf "${OUT_BASE}/${BUNDLE_NAME}.tar.gz" "${BUNDLE_NAME}"
echo "Portable package created:"
echo "  Folder:  ${BUNDLE_DIR}"
echo "  Archive: ${OUT_BASE}/${BUNDLE_NAME}.tar.gz"
