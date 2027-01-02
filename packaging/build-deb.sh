#!/usr/bin/env bash
# Build angel-app_<version>_all.deb (build-on-install, no Qt in sandbox).
# SPDX-License-Identifier: GPL-3.0-or-later
set -u
cd "$(dirname "$0")/.."
# Returns the fail.
fail() { echo "COMPLETELY FAILED!!! — angel deb: $1"; exit 1; }
command -v dpkg-deb >/dev/null || fail "dpkg-deb missing"
VERSION="$(grep -m1 '^version' Cargo.toml | cut -d'"' -f2)"
[ -n "$VERSION" ] || fail "version"
STAGE="$(mktemp -d /tmp/angel-deb.XXXXXX)" || fail "mktemp"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/DEBIAN" "$STAGE/usr/share/angel-app/src" \
  "$STAGE/usr/share/applications" \
  "$STAGE/usr/share/icons/hicolor/scalable/apps" \
  "$STAGE/usr/share/doc/angel-app" "$STAGE/usr/bin"
for item in Cargo.toml CMakeLists.txt README.md ANGEL-API.md LICENSE src qml cpp packaging tools assets; do
  cp -r "$item" "$STAGE/usr/share/angel-app/src/" || fail "copy $item"
done
[ -f Cargo.lock ] && cp Cargo.lock "$STAGE/usr/share/angel-app/src/"
rm -rf "$STAGE/usr/share/angel-app/src/target" "$STAGE/usr/share/angel-app/src/build"
find "$STAGE" -name __pycache__ -type d -exec rm -rf {} + 2>/dev/null
cp packaging/angel.desktop "$STAGE/usr/share/applications/"
cp assets/icons/angel.svg "$STAGE/usr/share/icons/hicolor/scalable/apps/"
for s in 16 24 32 48 64 128 256 512; do
  mkdir -p "$STAGE/usr/share/icons/hicolor/${s}x${s}/apps"
  cp "assets/icons/png/angel-${s}.png" "$STAGE/usr/share/icons/hicolor/${s}x${s}/apps/angel.png"
done
cp README.md ANGEL-API.md LICENSE "$STAGE/usr/share/doc/angel-app/"
install -m 0755 packaging/angel-build.sh "$STAGE/usr/bin/angel-build"
install -m 0755 tools/angelctl "$STAGE/usr/bin/angelctl"
sed "s|angel [0-9][0-9.]*|angel $VERSION|" packaging/angel.launcher > "$STAGE/usr/bin/angel"
chmod 0755 "$STAGE/usr/bin/angel"
cat > "$STAGE/DEBIAN/control" <<EOF
Package: angel-app
Version: $VERSION
Section: net
Priority: optional
Architecture: all
Maintainer: Erin and contributors
Depends: libc6, python3
Recommends: cmake, g++, cargo, qt6-base-dev, qt6-declarative-dev, libnotify-bin
Description: Angel standalone Linux app
 Native shell for Angel: approvals queue with Rocky Dock jiggle/badge,
 connectors status, clubhouse bridge, local chats/goals/ideas/library,
 and Muse web pages opened in your browser. No embedded webview.
 .
 Build-on-install: postinst compiles on this machine; if deps are
 missing it prints the apt line and leaves 'sudo angel-build' to re-run.
EOF
cat > "$STAGE/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = "configure" ]; then
  echo "Angel: building on this machine..."
  if /usr/bin/angel-build; then
    echo "Angel installed. Run it: angel"
  else
    echo "Angel: BUILD FAILED (see above). Fix deps, then re-run:"
    echo "sudo angel-build"
  fi
fi
exit 0
EOF
chmod 0755 "$STAGE/DEBIAN/postinst"
find "$STAGE" -type d -exec chmod 0755 {} +
OUT="angel-app_${VERSION}_all.deb"
dpkg-deb --build --root-owner-group "$STAGE" "$OUT" || fail "dpkg-deb"
echo "Built: $OUT"
echo "COMPLETED SUCCESS!!!"
