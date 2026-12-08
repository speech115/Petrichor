# Petrichor

Форк `kushalpandya/Petrichor` (MIT). Один проект, два таргета: `Petrichor` (macOS 27+) и `PetrichoriOS` (iOS 26+).

## Слои и проверки

- `Views/` — только macOS; `iOS/` — экраны iPhone (пишутся заново); `Packages/PetrichorCore` (чистые алгоритмы без UI/БД), `Models`, `Core`, `Managers`, `Utilities` — общие.
- Архитектурные инварианты (шесть платформенных швов, пути через `LibraryPathStore`, безопасность) и стиль проверяются механически:

```bash
python3 Scripts/check-invariants.py
swiftlint lint --baseline .swiftlint-baseline.json
./Scripts/xc.sh test-core     # 1–2 с: SwiftPM-тесты Packages/PetrichorCore
./Scripts/xc.sh test-mac      # ~10 с: нативные юнит-тесты PetrichorTests без симулятора
./Scripts/xc.sh test-ios      # iOS Simulator: для iOS/ и финальной проверки перед PR
```

## Локальная скорость и параллелизм

- Все сборки и тесты запускай **только через `./Scripts/xc.sh`** (или `xc.sh slot <1|2|3> <branch>` / `xc.sh manifest [dir]`): общий кэш SwiftPM (`~/Library/Caches/Petrichor/spm`), `lockf`-семафор на билд и симулятор, `-jobs 6`, постоянный DerivedData слота и штамп для `.githooks/pre-commit`.
- Не более 2–3 параллельных агентов суммарно (1 уровень параллелизма: без вложенного «сессии × субагенты»).
- Запрещено создавать новые iOS-симуляторы (`xcrun simctl create`) и плодить одноразовые `-derivedDataPath /tmp/...` без `-clonedSourcePackagesDirPath`.
- Не прогоняй локальный baseline на чистом `HEAD` (`git archive HEAD` + холодный билд) — `main` уже проверен CI.
- Для рефакторинга с существующими тестами работай батчами (`./Scripts/xc.sh manifest` → правки + `swiftlint` + `check-invariants.py` → один `./Scripts/xc.sh test-mac` на пачку) без лишней церемонии (`poteto-mode` субагентов, characterization-тестов, `cua-driver` скриншотов).

## Принципы

- Обратную совместимость не тянем: устаревшие пути удаляются.
- Самая простая реализация под текущее требование, без спекулятивных абстракций.
- Багфикс начинается с красного теста. Для чистой логики (`Packages/PetrichorCore` / `Core/`) и швов пиши property-тесты Swift Testing (`@Test(arguments:)` с фиксированным seed). SwiftUI-вьюхи юнит-тестами не покрываются.
- Ветки и PR: короткая ветка от `main`, PR в `main`; агент сам мёржит PR после зелёного CI, кроме изменений поведения приложения (ждут подтверждения Сергея на телефоне).

## Жёсткие запреты

- `Configuration/Secrets.xcconfig` — не читай, не правь и не коммить (новые ключи добавляются в `Configuration/Secrets.xcconfig.template`).
- Никогда не удаляй приложение с телефона (`devicectl device uninstall` стирает музыкальную библиотеку). Переустановка поверх: `.claude/skills/petrichor-device/scripts/deploy.sh`.
