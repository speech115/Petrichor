# Petrichor для iPhone (iOS-порт)

Порт маковского [Petrichor](https://github.com/kushalpandya/Petrichor) на iPhone:
тот же проект, два таргета — `Petrichor` (macOS) и `PetrichoriOS` (iOS). Оба
таргета показывают одну и ту же библиотеку (своя копия на каждом устройстве) и
собираются из одного `Petrichor.xcodeproj`.

## Требования

- Xcode 26.6, macOS 26+ для сборки
- iOS 26.1+ на устройстве
- Форк `kushalpandya/Petrichor` (MIT © Kushal Pandya)

## Сборка и тесты

```bash
# iOS (симулятор)
xcodebuild -scheme PetrichoriOS -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' build
xcodebuild test -scheme PetrichoriOS -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max'

# macOS
xcodebuild -scheme Petrichor -destination 'platform=macOS' build
```

Выход на реальное устройство — `.claude/skills/petrichor-device/scripts/deploy.sh`.

## Как музыка попадает на телефон

Библиотека **переносится с мака целиком** (файл базы с переписыванием путей),
а не сканируется заново — часть метаданных и плейлистов существует только в
базе. На телефоне библиотека — это `Documents` приложения; на маке пути абсолютные.

## Ограничения

- Сборка на реальном устройстве — подпись бесплатным Apple ID: переустановка
  каждые 7 дней, без iCloud.
- Воспроизведение — только MP3 (AVFoundation): FLAC на iOS не играет.
- Избранное и прослушивания синхронизируются между устройствами через
  `PlaybackJournal` (`Sync/playback-journal.jsonl`).

## Скриншоты

| Home | Now Playing | Playlists |
|---|---|---|
| ![Home](docs/assets/ios/home.png) | ![Now Playing](docs/assets/ios/now-playing.png) | ![Playlists](docs/assets/ios/playlists.png) |

## Происхождение

Форк [kushalpandya/Petrichor](https://github.com/kushalpandya/Petrichor) (MIT).
`main` — одиночный squash-импорт апстрима; обратный мерж не планируется.
