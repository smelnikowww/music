#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUNDLE="${1:-${ROOT}/build/linux/x64/release/bundle}"
VERSION="${2:-1.0.0}"
OUT_DIR="${3:-${ROOT}/build/linux/deb}"
ARCH="amd64"

if [[ ! -x "${BUNDLE}/music" ]]; then
  echo "Сборка не найдена: ${BUNDLE}/music" >&2
  echo "Сначала выполните: flutter build linux --release" >&2
  exit 1
fi

STAGE="$(mktemp -d)"
PKG_ROOT="${STAGE}/music_${VERSION}_${ARCH}"
mkdir -p \
  "${PKG_ROOT}/DEBIAN" \
  "${PKG_ROOT}/opt/music" \
  "${PKG_ROOT}/usr/bin" \
  "${PKG_ROOT}/usr/share/applications" \
  "${PKG_ROOT}/usr/share/icons/hicolor/256x256/apps" \
  "${PKG_ROOT}/usr/share/icons/hicolor/512x512/apps"

cp -a "${BUNDLE}/." "${PKG_ROOT}/opt/music/"
ln -s /opt/music/music "${PKG_ROOT}/usr/bin/music"

ICON_SRC="${ROOT}/assets/icon/music_icon.png"
if [[ ! -f "${ICON_SRC}" ]]; then
  ICON_SRC="${BUNDLE}/data/music.png"
fi
if command -v convert >/dev/null 2>&1; then
  convert "${ICON_SRC}" -resize 256x256 "${PKG_ROOT}/usr/share/icons/hicolor/256x256/apps/music.png"
  convert "${ICON_SRC}" -resize 512x512 "${PKG_ROOT}/usr/share/icons/hicolor/512x512/apps/music.png"
else
  cp "${ICON_SRC}" "${PKG_ROOT}/usr/share/icons/hicolor/256x256/apps/music.png"
  cp "${ICON_SRC}" "${PKG_ROOT}/usr/share/icons/hicolor/512x512/apps/music.png"
fi

sed "s|@EXEC@|/opt/music/music|g" \
  "${ROOT}/linux/packaging/com.smelnikowww.music.desktop.in" \
  > "${PKG_ROOT}/usr/share/applications/com.smelnikowww.music.desktop"
chmod 644 "${PKG_ROOT}/usr/share/applications/com.smelnikowww.music.desktop"

cat > "${PKG_ROOT}/DEBIAN/control" <<CONTROL
Package: music
Version: ${VERSION}
Section: sound
Priority: optional
Architecture: ${ARCH}
Maintainer: Sergey Melnikov <smelnikov@aimc.io>
Depends: libgtk-3-0t64 | libgtk-3-0, libsecret-1-0, libstdc++6, libglib2.0-0t64 | libglib2.0-0, libavcodec60, libavformat60, libavutil58, libavfilter9, libavdevice60, libswresample4, libswscale7, libplacebo338, libass9, libarchive13t64 | libarchive13, libdvdnav4, libbluray2, libpipewire-0.3-0t64 | libpipewire-0.3-0, libpulse0, libasound2t64 | libasound2, libjack-jackd2-0, libsdl2-2.0-0, libdrm2, libuchardet0, libzimg2, libcaca0, libcdio19t64 | libcdio19, libcdio-cdda2t64 | libcdio-cdda2, libcdio-paranoia2t64 | libcdio-paranoia2, librubberband2
Installed-Size: $(du -sk "${PKG_ROOT}/opt/music" | cut -f1)
Description: Local-first музыкальная библиотека
 Музыка в зашифрованных 7z-архивах с синхронизацией через Git.
CONTROL

cat > "${PKG_ROOT}/DEBIAN/postinst" <<'POSTINST'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f -t /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi
POSTINST
chmod 755 "${PKG_ROOT}/DEBIAN/postinst"
trap 'rm -rf "${STAGE}"' EXIT EXIT

mkdir -p "${OUT_DIR}"
DEB_FILE="${OUT_DIR}/music_${VERSION}_${ARCH}.deb"
dpkg-deb --root-owner-group --build "${PKG_ROOT}" "${DEB_FILE}"
echo "${DEB_FILE}"
