# Petrichor

Форк `kushalpandya/Petrichor` (MIT). Один проект, два таргета: `Petrichor` (macOS 27+) и `PetrichoriOS` (iOS 26+).

## Слои и проверки

- `Views/` — только macOS; `iOS/` — экраны iPhone (пишутся заново); `Models`, `Core`, `Managers`, `Utilities` — общие.
- Архитектурные инварианты (шесть платформенных швов, пути через `LibraryPathStore`, безопасность) и стиль проверяются механически:

```bash
python3 Scripts/check-invariants.py
swiftlint lint --baseline .swiftlint-baseline.json
xcodebuild test -scheme Petrichor -destination 'platform=macOS'
xcodebuild test -scheme PetrichoriOS -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -only-testing:PetrichoriOSTests
```

## Принципы

- Обратную совместимость не тянем: устаревшие пути удаляются.
- Самая простая реализация под текущее требование, без спекулятивных абстракций.
- Багфикс начинается с красного теста. Для чистой логики `Core/` и швов пиши property-тесты Swift Testing (`@Test(arguments:)` с фиксированным seed в `Tests/PetrichoriOSTests/`). SwiftUI-вьюхи юнит-тестами не покрываются.
- Ветки и PR: короткая ветка от `main`, PR в `main`; агент сам мёржит PR после зелёного CI, кроме изменений поведения приложения (ждут подтверждения Сергея на телефоне).

## Жёсткие запреты

- `Configuration/Secrets.xcconfig` — не читай, не правь и не коммить (новые ключи добавляются в `Configuration/Secrets.xcconfig.template`).
- Никогда не удаляй приложение с телефона (`devicectl device uninstall` стирает музыкальную библиотеку). Переустановка поверх: `.claude/skills/petrichor-device/scripts/deploy.sh`.
