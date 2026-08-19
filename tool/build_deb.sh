#!/usr/bin/env bash
# Packages the Linux release bundle into a .deb.
# Usage: tool/build_deb.sh <version> <dist-dir>
# Expects `flutter build linux --release` to have run already (the Makefile
# `deb` target takes care of that).
set -euo pipefail

VERSION="${1:?usage: build_deb.sh <version> <dist-dir>}"
DIST="${2:?usage: build_deb.sh <version> <dist-dir>}"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE="$REPO_ROOT/build/linux/x64/release/bundle"
PKG="dayforge"          # installed package / menu identity
BIN="advanced_todo"     # Flutter's compiled executable name (unchanged)
ICON_SRC="$REPO_ROOT/assets/icon/dayforge.png"
ARCH="amd64"
STAGING="$REPO_ROOT/build/deb/${PKG}_${VERSION}_${ARCH}"

# The GTK application id, read from the Flutter runner rather than repeated
# here so the two cannot drift apart.
#
# This is the value that makes the taskbar icon work, and it is worth
# spelling out why. The runner calls g_set_prgname(APPLICATION_ID), so the
# window announces itself to the desktop as `com.itzzinfinity.advanced_todo`.
# GNOME matches a window to a .desktop entry by that entry's *basename*, or
# by its StartupWMClass, or by the basename of its Exec. While the entry was
# `dayforge.desktop` with no StartupWMClass, none of those matched the
# window: the shell had no entry to take an icon from, and the taskbar fell
# back to a generic gear. So the entry is now named after the app id (which
# is what Wayland matches on) and carries StartupWMClass (which is what X11
# matches on).
APP_ID=$(grep -oP 'set\(APPLICATION_ID "\K[^"]+' "$REPO_ROOT/linux/CMakeLists.txt")
[[ -n "$APP_ID" ]] || {
  echo "error: no APPLICATION_ID in linux/CMakeLists.txt" >&2; exit 1; }

# Sizes the hicolor theme is expected to carry. A panel that can only find
# 512px art for a 24px slot renders a soft, badly downscaled icon; shipping
# the real sizes is what makes it look crisp.
ICON_SIZES=(16 24 32 48 64 128 256 512)

if [[ ! -x "$BUNDLE/$BIN" ]]; then
  echo "error: $BUNDLE/$BIN not found — run 'flutter build linux --release' first" >&2
  exit 1
fi

rm -rf "$STAGING"
mkdir -p "$STAGING/DEBIAN" \
         "$STAGING/opt/$PKG" \
         "$STAGING/usr/bin" \
         "$STAGING/usr/share/applications"

cp -r "$BUNDLE/." "$STAGING/opt/$PKG/"

# Icons are named for the app id, which is what Icon= points at below.
for size in "${ICON_SIZES[@]}"; do
  dir="$STAGING/usr/share/icons/hicolor/${size}x${size}/apps"
  mkdir -p "$dir"
  if [[ "$size" -eq 512 ]] || ! command -v convert >/dev/null 2>&1; then
    cp "$ICON_SRC" "$dir/$APP_ID.png"
  else
    convert "$ICON_SRC" -resize "${size}x${size}" "$dir/$APP_ID.png"
  fi
done
command -v convert >/dev/null 2>&1 ||
  echo "deb: note — ImageMagick missing, every icon size is the master PNG"

# Wrapper instead of a symlink: the binary resolves its data/ and lib/
# directories relative to the executable path.
cat > "$STAGING/usr/bin/$PKG" <<EOF
#!/bin/sh
exec /opt/$PKG/$BIN "\$@"
EOF
chmod 755 "$STAGING/usr/bin/$PKG"

cat > "$STAGING/usr/share/applications/$APP_ID.desktop" <<EOF
[Desktop Entry]
Name=DayForge
Comment=Forge daily habits — recurring tasks with streaks, reminders and cloud sync
Exec=/usr/bin/$PKG
Icon=$APP_ID
StartupWMClass=$APP_ID
Terminal=false
Type=Application
Categories=Utility;
X-GNOME-Category=Office;
Keywords=habit;todo;tasks;streak;tracker;
EOF

INSTALLED_SIZE=$(du -sk "$STAGING" | cut -f1)
cat > "$STAGING/DEBIAN/control" <<EOF
Package: $PKG
Version: $VERSION
Section: utils
Priority: optional
Architecture: $ARCH
Installed-Size: $INSTALLED_SIZE
Depends: libgtk-3-0, libstdc++6
Maintainer: ItzzInfinity <prasadanjan25@gmail.com>
Description: DayForge — recurring daily task tracker
 Forge daily habits: track recurring daily tasks with per-day remarks,
 streaks, progress calendars, reminders and Firebase cloud sync.
EOF

# The shell caches both databases; without a refresh the new entry and its
# icon can take a login cycle to show up.
cat > "$STAGING/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
  update-desktop-database -q /usr/share/applications 2>/dev/null || true
  gtk-update-icon-cache -qf /usr/share/icons/hicolor 2>/dev/null || true
fi
EOF
chmod 755 "$STAGING/DEBIAN/postinst"

# postrm is called with remove/purge/upgrade, never `configure`, so it needs
# its own script rather than a copy of postinst — otherwise uninstalling
# leaves a dead menu entry in the cache.
cat > "$STAGING/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
case "$1" in
  remove|purge)
    update-desktop-database -q /usr/share/applications 2>/dev/null || true
    gtk-update-icon-cache -qf /usr/share/icons/hicolor 2>/dev/null || true
    ;;
esac
EOF
chmod 755 "$STAGING/DEBIAN/postrm"

mkdir -p "$DIST"
dpkg-deb --build --root-owner-group "$STAGING" \
  "$DIST/${PKG}_${VERSION}_${ARCH}.deb"
echo "deb: built $DIST/${PKG}_${VERSION}_${ARCH}.deb"
