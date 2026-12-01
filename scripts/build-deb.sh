#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter build linux --release
arch=$(dpkg --print-architecture)
case "$arch" in amd64) target=x64 ;; arm64) target=arm64 ;; *) exit 1 ;; esac
version=$(sed -n 's/^version: \([^+]*\).*/\1/p' pubspec.yaml)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage"/{DEBIAN,opt/tvsi-player,usr/bin,usr/share/applications,usr/share/icons/hicolor/256x256/apps} build/demo
cp -a "build/linux/$target/release/bundle/." "$stage/opt/tvsi-player/"
ln -s /opt/tvsi-player/tvsi-player "$stage/usr/bin/tvsi-player"
cp packaging/tvsi-player.png "$stage/usr/share/icons/hicolor/256x256/apps/"
cat > "$stage/usr/share/applications/ru.tvsi.player.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=TVSI Media Player
Exec=tvsi-player
Icon=tvsi-player
Categories=AudioVideo;Player;
Terminal=false
DESKTOP
mpv=$(ldd "$stage/opt/tvsi-player/lib/libmedia_kit_video_plugin.so" | awk '/libmpv.so/{print $1}')
case "$mpv" in libmpv.so.2) mpv_pkg=libmpv2 ;; libmpv.so.1) mpv_pkg=libmpv1 ;; *) echo "libmpv dependency missing"; exit 1 ;; esac
cat > "$stage/DEBIAN/control" <<CONTROL
Package: tvsi-player
Version: $version
Section: video
Priority: optional
Architecture: $arch
Maintainer: TVSI
Depends: ffmpeg, libgtk-3-0t64 | libgtk-3-0, $mpv_pkg, libepoxy0, libstdc++6
Description: TVSI Media Player for offline digital signage
CONTROL
dpkg-deb --root-owner-group --build "$stage" "build/demo/tvsi-player_${version}_${arch}.deb"
