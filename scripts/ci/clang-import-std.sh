#!/usr/bin/env bash
# Can a portable Clang build compile and run C++23 `import std;` on macOS?
# Builds libc++'s std module from the compiler's own module manifest, then a hello world, linked
# first against the system libc++ and, if that fails, against the libc++ shipped with the compiler.
#
# usage: scripts/ci/clang-import-std.sh <folder with clang++> <work folder>
set -uo pipefail
bin="$1"
work="$2"
mkdir -p "$work"
cd "$work" || exit 1
cxx="$bin/clang++"
"$cxx" --version | head -1

manifest="$("$cxx" -print-library-module-manifest-path 2>/dev/null)"
echo "module manifest: $manifest"
if [[ ! -f "$manifest" ]]; then
  echo "std.cppm files under the compiler:"
  find "$(dirname "$bin")" -name 'std.cppm' 2>/dev/null | head
  echo "RESULT: no libc++ module manifest, so no import std"
  exit 1
fi
rel="$(grep -o '"source-path"[^"]*"[^"]*std\.cppm"' "$manifest" | head -1 | sed 's/.*"\([^"]*\)"$/\1/')"
std_cppm="$(dirname "$manifest")/$rel"
echo "std module source: $std_cppm"

flags=(-std=c++23 -stdlib=libc++)
if [[ "$(uname)" == "Darwin" ]]; then
  flags+=(-isysroot "$(xcrun --show-sdk-path)")
fi

"$cxx" "${flags[@]}" -Wno-reserved-module-identifier --precompile "$std_cppm" -o std.pcm || { echo "RESULT: std module did not build"; exit 1; }
"$cxx" "${flags[@]}" -c std.pcm -o std.o || { echo "RESULT: std module object did not build"; exit 1; }
cat > main.cpp <<'EOF'
import std;
int main() {
  std::vector<int> v{3, 1, 2};
  std::ranges::sort(v);
  std::println("import std works: {}", v);
}
EOF
"$cxx" "${flags[@]}" -fmodule-file=std=std.pcm -c main.cpp -o main.o || { echo "RESULT: main.cpp did not compile"; exit 1; }

if "$cxx" "${flags[@]}" main.o std.o -o hello-system && ./hello-system; then
  echo "RESULT: import std works, linked against the system libc++"
  exit 0
fi
lib="$(dirname "$bin")/lib"
for d in "$lib" "$lib"/*-apple-darwin*; do
  [[ -e "$d/libc++.dylib" || -e "$d/libc++.a" ]] || continue
  if "$cxx" "${flags[@]}" -nostdlib++ main.o std.o -L"$d" -lc++ -Wl,-rpath,"$d" -o hello-own && ./hello-own; then
    echo "RESULT: import std works, linked against the compiler's own libc++ ($d)"
    exit 0
  fi
done
echo "RESULT: import std compiles but does not link or run"
exit 1
