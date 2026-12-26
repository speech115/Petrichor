# macOS parity с «Музыкой»: аудит

Дата съёмки: 2026-12-04. Эталон — Music.app (macOS 27.2), у нас — `Petrichor Dev`,
Debug-сборка ветки `claude/macos-apple-music-parity-8b1f87` (= `main` 8689213f) на
копии настоящей медиатеки (`org.Petrichor.debug`).

## Условия съёмки

- Оба окна в одной точке экрана: x=0 y=33, 1728×1084 pt, Retina ×2, тёмная тема,
  одни обои. Скриншоты — 3456×2168 px (1 pt = 2 px).
- **Оба окна неактивны** (key window у пользователя другое приложение). Всё, что в
  таблице помечено «неактивно», снято в этом состоянии. Активное окно, hover и
  pressed фоновым вводом не снимаются (нужно вывести окно вперёд — только с
  разрешения пользователя).
- Музыка не играет в обоих приложениях (плеер в состоянии «ничего не выбрано»).
- Данные разные: «Любимые песни» (669) против «Избранные песни» (94). Поэтому
  целиком окно попиксельно не сравнивается: diff всего окна (`raw/img/diff-favs-full.png`)
  показывает в основном другие треки. Сравниваются вырезки хрома и числа из AX.

## Источники чисел

- **AX** — фрейм из дерева доступности (cua-driver `get_window_state`). Это зона
  нажатия, а не видимая форма.
- **px** — замер по пикселям: bbox порогом (`magick -threshold -trim`) или
  сканлайн яркости (`tools/scan.py`). Видимая форма.

## Файлы

- `TABLE.md` — таблица расхождений.
- `img/` (в git) — только вырезки хрома без медиатеки: `sbs-player.png`,
  `sbs-toolbar.png` (Музыка | мы | diff, `compare -fuzz 6%`), `btn.png`, `hvcheck.png`.
- `raw/img/` (вне git) — снимки и вырезки, где видны треки, плейлисты или имя
  устройства: `*-stack.png`, `sbs-row1/sidebar/tablehead.png`, `sel.png` и др.
- `raw/` (в git не идёт) — полноразмерные PNG и AX-дампы JSON обоих приложений;
  `raw/themes`, `raw/play`, `raw/mouse`, `raw/anim`, `raw/insp`, `raw/fonts`,
  `raw/menus`, `raw/resources` — сырьё второго слоя.
- `tools/` — `snap.sh <pid> <wid> <prefix>` (AX + скрин), `axdump.py` (фреймы
  списком), `scan.py` (сканлайн яркости), `mouse.swift` (настоящий ход мыши через
  `CGEvent`), `wincap.swift` (захват одного окна ScreenCaptureKit до 120 к/с, в фоне),
  `binedge.py` / `bindiff.py` / `edge.py` (траектория по кадрам), `glasslab2-4.swift`
  (стенд вариантов Liquid Glass и материалов).

## Классы Music.app

`otool -L`: AppKit + SwiftUI + приватные `AMPDesktopUI`, `MusicUI`, `JetUI`,
`MediaCoreUI`. В ObjC-метаданных главного бинарника 2016 классов; из AppKit
унаследованы, среди прочего: `NSViewController` (45), `NSView` (45), `NSButton` (25),
`NSTableCellView` (16), `NSTableRowView`, `NSTableHeaderView`, `NSSearchField` (4),
`NSSlider` (5), `NSVisualEffectView`, `NSSplitViewController`,
`NSSplitViewItemAccessoryViewController` (2), `NSToolbarItem`, а также
`AMPRolloverTableView`/`AMPRolloverTableCell` (таблица с hover-состоянием).
Что именно стоит за каждым элементом на экране, бинарник не доказывает: основная
отрисовка в приватных фреймворках. Поэтому главная улика в таблице — AX role/subrole.

## Базовый pixel-diff (для повторных замеров после правок)

`compare -metric AE -fuzz 6%` по вырезкам 2× (меньше — лучше):

| Вырезка | AE, px | Доля | Годится как метрика |
|---|---|---|---|
| player (1460×150) | 3838 | 1.75 % | да: данных нет, только хром |
| toolbar (1000×104) | 2215 | 2.13 % | да |
| tablehead (3056×120) | 5603 | 1.53 % | частично: в вырезку попадает разная первая строка |
| sidebar (420×800) | 7033 | 2.09 % | нет: разные пункты меню |
| row1 (3056×112) | 7884 | 2.30 % | нет: разные треки |

## Целевая платформа

С PR #131 таргет macOS — 27.0 (решение пользователя: приложение только у него,
на macOS 27). Расхождения не списываются на «ограничение macOS 14+»; API macOS
26/27 берутся напрямую, без `#available` и запасных веток. Правки этого аудита
начинать после мёржа #131, rebase на `main`.
