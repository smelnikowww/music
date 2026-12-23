#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUNDLE="${1:-${ROOT}/build/linux/x64/release/bundle}"
INSTALL_DIR="${MUSIC_INSTALL_DIR:-${HOME}/.local/opt/music}"
DATA_HOME="${XDG_DATA_HOME:-${HOME}/.local/share}"
APPS_DIR="${DATA_HOME}/applications"
ICONS_DIR="${DATA_HOME}/icons/hicolor"

if [[ ! -x "${BUNDLE}/music" ]]; then
  echo "Сборка не найдена: ${BUNDLE}/music" >&2
  echo "Сначала выполните: flutter build linux --release" >&2
  exit 1
fi

mkdir -p "${INSTALL_DIR}" "${APPS_DIR}" "${ICONS_DIR}/256x256/apps" "${ICONS_DIR}/512x512/apps"
cp -a "${BUNDLE}/." "${INSTALL_DIR}/"

ICON_SRC="${ROOT}/assets/icon/music_icon.png"
if [[ ! -f "${ICON_SRC}" ]]; then
  ICON_SRC="${BUNDLE}/data/music.png"
fi
if [[ -f "${ICON_SRC}" ]]; then
  if command -v convert >/dev/null 2>&1; then
    convert "${ICON_SRC}" -resize 256x256 "${ICONS_DIR}/256x256/apps/music.png"
    convert "${ICON_SRC}" -resize 512x512 "${ICONS_DIR}/512x512/apps/music.png"
  else
    cp "${ICON_SRC}" "${ICONS_DIR}/256x256/apps/music.png"
    cp "${ICON_SRC}" "${ICONS_DIR}/512x512/apps/music.png"
  fi
fi

sed "s|@EXEC@|${INSTALL_DIR}/music|g" \
  "${ROOT}/linux/packaging/com.smelnikowww.music.desktop.in" \
  > "${APPS_DIR}/com.smelnikowww.music.desktop"
chmod 644 "${APPS_DIR}/com.smelnikowww.music.desktop"

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "${APPS_DIR}" >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f -t "${ICONS_DIR}" >/dev/null 2>&1 || true
fi

echo "Установлено:"
echo "  приложение: ${INSTALL_DIR}/music"
echo "  ярлык:      ${APPS_DIR}/com.smelnikowww.music.desktop"
echo "  иконка:     ${ICONS_DIR}/256x256/apps/music.png"
