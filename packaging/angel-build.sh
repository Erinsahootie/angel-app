#!/usr/bin/env bash
# Build Angel from the source the .deb installed. sudo angel-build
# SPDX-License-Identifier: GPL-3.0-or-later
set -u
SRC="${ANGEL_SRC:-/usr/share/angel-app/src}"
PREFIX="${ANGEL_PREFIX:-/usr}"
# Returns the fail.
fail() { echo "COMPLETELY FAILED!!! — angel build: $1"; exit 1; }
[ -d "$SRC" ] || fail "source not found at $SRC (reinstall the .deb)"
missing=""
for tool in cmake g++ cargo; do command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"; done
if [ -n "$missing" ]; then
  echo "Missing build tools:$missing"
  echo "Install them, one line:"
  echo "sudo apt install cmake g++ cargo qt6-base-dev qt6-declarative-dev"
  echo "Then re-run, one line:"
  echo "sudo angel-build"
  fail "build deps missing"
fi
WORK="$(mktemp -d /tmp/angel-build.XXXXXX)" || fail "mktemp"
trap 'rm -rf "$WORK"' EXIT
cp -r "$SRC/." "$WORK/" || fail "copy source"
cd "$WORK" || fail "cd"
export PATH="$HOME/.cargo/bin:$PATH"
echo "== Rust core tests =="
cargo test --offline || fail "cargo test"
echo "== CMake configure =="
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
  || fail "cmake configure — Qt6 dev missing? sudo apt install qt6-base-dev qt6-declarative-dev"
echo "== Build =="
cmake --build build -j"$(nproc)" || fail "compile"
echo "== QML load check =="
QT_QPA_PLATFORM=offscreen ./build/angel --check-qml || fail "QML failed to load"
echo "== Install to $PREFIX =="
rm -f "$PREFIX/bin/angel"
cmake --install build --prefix "$PREFIX" || fail "install (need sudo?)"
VERSION="$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2)"
sed -e "s|/usr/lib/angel-app/angel|$PREFIX/lib/angel-app/angel|" \
    -e "s|angel [0-9][0-9.]*|angel $VERSION|" packaging/angel.launcher > "$PREFIX/bin/angel" \
  || fail "install launcher"
chmod 0755 "$PREFIX/bin/angel"
GOT="$("$PREFIX/lib/angel-app/angel" --version)" || fail "installed --version"
[ "$GOT" = "angel $VERSION" ] || fail "installed is $GOT, expected angel $VERSION"
QT_QPA_PLATFORM=offscreen "$PREFIX/bin/angel" --check-qml || fail "installed QML check"
echo "Installed: $PREFIX/bin/angel ($GOT)"
echo "Run it, one line:"
echo "angel"
echo "COMPLETED SUCCESS!!!"
