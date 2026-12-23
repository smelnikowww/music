# Формат музыкальной библиотеки

## Репозиторий

```text
README.md
config.7z
media/<uuid>.7z
```

- `config.7z` — зашифрованный 7z с одним файлом `config.json`; создаётся тем же
  `TrackArchiveService`, что и треки, и проверяется (AES-256, `-mhe=on`, 7z t,
  заголовки, 7zAES).
- `media/<uuid>.7z` — один аудиофайл внутри; при воспроизведении распаковывается
  в `appData/cache/audio`.
- Открытый `config.json` хранится только в локальном состоянии приложения
  (`appData/state/config.json`) и в Git не попадает.
- Локальный кэш удаляется/ограничивается LRU; пароль 7z и PAT хранятся в
  системном хранилище ОС (без PIN).

## config.json

```json
{
  "schemaVersion": 1,
  "tracks": {
    "<uuid>": {
      "name": "track.flac",
      "ext": "flac",
      "title": "Track",
      "artist": "",
      "durationMs": 180000,
      "archiveSize": 12345,
      "archiveSha256": "...",
      "sourceSha256": "...",
      "createdAt": "..."
    }
  },
  "tree": [
    {"type": "folder", "id": "f1", "name": "Альбом", "children": [
      {"type": "track", "id": "<uuid>"}
    ]}
  ]
}
```

## Бэкап

В выбранной папке создаётся новый каталог `Музыка` (при существовании —
`Музыка (2)`, ...) с `README.md`, `config.7z` и `media/*.7z`. На Android
используется выбранное SAF-дерево, создаётся дочерняя папка `Музыка`, прогресс
копирования передаётся в UI.
