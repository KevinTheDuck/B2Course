#!/usr/bin/env bash
# Builds ready-to-run B2Course downloads for every supported OS from one machine.
#
#   scripts/package-release.sh [version]
#
# Output in dist/: one archive per target plus SHA256SUMS.
#   b2course-<version>-linux-x86_64.tar.gz    (static, any distro)
#   b2course-<version>-linux-arm64.tar.gz     (static, any distro)
#   b2course-<version>-windows-x86_64.zip
#   b2course-<version>-macos-x86_64.tar.gz
#   b2course-<version>-macos-arm64.tar.gz
#
# Each archive holds the app binary, the built frontend, the built-in plugins and an empty
# courses/ folder. No courses are shipped: learners import them (.b2c or Git).
#
# Env: ZIG (zig 0.17.1+ binary, default "zig"), TARGETS (space-separated subset of the names
# above, e.g. "linux-x86_64"), SKIP_FRONTEND=1 to reuse an existing frontend/dist.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${REPO_ROOT}/dist"
ZIG="${ZIG:-zig}"
VERSION="${1:-$(git -C "${REPO_ROOT}" describe --tags --always 2>/dev/null || echo dev)}"
VERSION="${VERSION#v}"

declare -A ZIG_TARGET=(
  [linux-x86_64]=x86_64-linux-musl
  [linux-arm64]=aarch64-linux-musl
  [windows-x86_64]=x86_64-windows
  [macos-x86_64]=x86_64-macos
  [macos-arm64]=aarch64-macos
)
TARGETS="${TARGETS:-linux-x86_64 linux-arm64 windows-x86_64 macos-x86_64 macos-arm64}"

zig_version="$("${ZIG}" version 2>/dev/null || true)"
case "${zig_version}" in
  0.17.*|0.18.*|0.19.*|0.2[0-9].*) ;;
  *) echo "Need Zig 0.17.1 or newer (found '${zig_version:-none}'). Set ZIG=/path/to/zig." >&2; exit 1 ;;
esac

if [[ "${SKIP_FRONTEND:-0}" != "1" ]]; then
  echo "==> Frontend"
  (cd "${REPO_ROOT}/frontend" && bun install --frozen-lockfile && bun run build)
fi
[[ -f "${REPO_ROOT}/frontend/dist/index.html" ]] || { echo "frontend/dist is missing" >&2; exit 1; }

mkdir -p "${OUT}"
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT

write_howto() {
  local os="$1" file="$2"
  {
    echo "B2Course ${VERSION}"
    echo "=================="
    echo
    case "${os}" in
      windows)
        echo "Start: double-click start.bat (or b2course.exe)."
        echo "Install with Start Menu and Desktop shortcuts: right-click install-windows.ps1 > Run with PowerShell."
        echo "If Windows SmartScreen warns about an unknown publisher: More info > Run anyway."
        echo
        echo "Your progress is stored in %APPDATA%\\b2course\\" ;;
      macos)
        echo "Start: double-click start.command."
        echo "First launch: macOS blocks apps from unidentified developers. Right-click start.command > Open,"
        echo "or run this once in Terminal from this folder:  xattr -dr com.apple.quarantine ."
        echo
        echo "Your progress is stored in ~/.local/share/b2course/" ;;
      linux)
        echo "Start: run ./start.sh (or ./b2course serve --open)."
        echo "Install with an app-menu entry: ./install-linux.sh"
        echo
        echo "Your progress is stored in ~/.local/share/b2course/" ;;
    esac
    echo
    echo "B2Course opens in your web browser. Close the terminal window (or press Ctrl+C) to stop it."
    echo "Add courses from the Library: Import .b2c or Clone Git."
  } > "${file}"
}

: > "${OUT}/SHA256SUMS.part"
for name in ${TARGETS}; do
  triple="${ZIG_TARGET[${name}]:-}"
  [[ -n "${triple}" ]] || { echo "Unknown target '${name}'" >&2; exit 1; }
  os="${name%%-*}"
  pkg="b2course-${VERSION}-${name}"
  dir="${STAGE}/${pkg}"
  echo "==> ${name} (${triple})"

  (cd "${REPO_ROOT}/backend" && "${ZIG}" build -Dtarget="${triple}" -Doptimize=ReleaseSafe -Dstrip=true \
    --prefix "${STAGE}/build-${name}")

  mkdir -p "${dir}/frontend" "${dir}/plugins" "${dir}/courses" "${dir}/sources"
  cp -a "${REPO_ROOT}/frontend/dist" "${dir}/frontend/dist"
  for p in "${REPO_ROOT}"/plugins/*/; do
    pid="$(basename "${p}")"
    mkdir -p "${dir}/plugins/${pid}"
    (cd "${p}" && tar --exclude='./tests' --exclude='__pycache__' --exclude='*.pyc' -cf - .) | tar -xf - -C "${dir}/plugins/${pid}"
  done

  if [[ "${os}" == "windows" ]]; then
    cp "${STAGE}/build-${name}/bin/b2course.exe" "${dir}/b2course.exe"
    cp "${REPO_ROOT}/start.bat" "${dir}/start.bat"
    cp "${REPO_ROOT}/scripts/install-windows.ps1" "${dir}/install-windows.ps1"
  else
    cp "${STAGE}/build-${name}/bin/b2course" "${dir}/b2course"
    chmod +x "${dir}/b2course"
    cp "${REPO_ROOT}/start.sh" "${dir}/start.sh"
    chmod +x "${dir}/start.sh"
    if [[ "${os}" == "macos" ]]; then
      cp "${REPO_ROOT}/start.sh" "${dir}/start.command"
      chmod +x "${dir}/start.command"
    else
      cp "${REPO_ROOT}/scripts/install-linux.sh" "${dir}/install-linux.sh"
      chmod +x "${dir}/install-linux.sh"
    fi
  fi
  write_howto "${os}" "${dir}/HOW_TO_START.txt"

  rm -f "${OUT}/${pkg}.zip" "${OUT}/${pkg}.tar.gz"
  if [[ "${os}" == "windows" ]]; then
    (cd "${STAGE}" && zip -qr -X "${OUT}/${pkg}.zip" "${pkg}")
    archive="${pkg}.zip"
  else
    tar -C "${STAGE}" -czf "${OUT}/${pkg}.tar.gz" "${pkg}"
    archive="${pkg}.tar.gz"
  fi
  (cd "${OUT}" && sha256sum "${archive}") >> "${OUT}/SHA256SUMS.part"
  echo "    ${OUT}/${archive} ($(du -h "${OUT}/${archive}" | cut -f1))"
done

mv "${OUT}/SHA256SUMS.part" "${OUT}/SHA256SUMS"
echo "==> Done. Checksums: ${OUT}/SHA256SUMS"
