# Pace & Plates 2.5.5 • en-US screenshots

The 36 portrait PNGs below are ready for a manual media review. Use the numbered PNGs from each chosen folder in ascending order. The three JPEG contact sheets, raw directories and manifest are for review and reproduction only.

| Store display | Folder | Pixels | Images | Alpha |
|---|---|---:|---:|---|
| iPhone medium, required | [final-medium](final-medium/) | 1206 × 2622 | 6 | No |
| iPhone 6.9″ | [final](final/) | 1320 × 2868 | 6 | No |
| iPhone 6.5″ | [final-6.5](final-6.5/) | 1284 × 2778 | 6 | No |
| iPad 13″ | [final-ipad-13](final-ipad-13/) | 2064 × 2752 | 6 | No |
| Watch Series 12, 46 mm | [watch-46mm](watch-46mm/) | 416 × 496 | 6 | No |
| Watch Ultra 4, 49 mm | [watch-ultra-49mm](watch-ultra-49mm/) | 422 × 514 | 6 | No |

Use **one Watch size across all languages**. I recommend the Series 12 set. The Ultra set is an alternative at the native Ultra 4 resolution. Apple requires a medium iPhone screenshot and a 13-inch iPad screenshot for this app. See [Apple’s screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) and [accurate metadata guidance](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata), checked December 28, 2026.

- [iPhone contact sheet](contact-sheet.jpg) shows 6.9″, 6.5″ and medium in successive rows.
- [iPad contact sheet](contact-sheet-ipad.jpg) reads left to right across two rows.
- [Watch contact sheet](contact-sheet-watch.jpg) shows Series 12 above Ultra 4.

## Sources and story

All screens are actual XCTest captures with fictional data from the local 2.5.5 QA revision, which still reports build 17. They do not establish which code is present in any uploaded binary. The local artwork is independent of the existing 2.5 pipeline and Fastlane upload configuration.

- iPhone 18 Pro and iPad Pro 13-inch (M5) ran OS 27.3. The captured screens show today’s plan, lifting volume, run statistics, weight history, Coach and a 5K plan. The iPhone uses the workout breakdown and the iPad uses the full workout chart. One iPhone capture set feeds three canvas sizes. iPad uses a full-screen tablet capture set. The status bar comes from Simulator at 9:41. Phone frames extend off the lower edge between rows so horizontal filters and partially visible controls stay out of the artwork.
- Watch Series 12 and Ultra 4 ran watchOS 27.3. Each set uses native screenshots without a bezel, overlay or resizing. The clock comes from watchOS and varies between captures. The sequence shows a template, four sets across two movements, Add Set with a live rest countdown, the selected Crown field, the 4,685 lb finish summary and the same workout pending sync after relaunch. The editor shows the change from eight reps to nine across the captures. The older 2.5.5-Watch captures remain separate.
- Recreate source captures with WorkingOutUITests.swift at line 747 and PacePlatesWatchUITests.swift at lines 131 and 190. Use isolated simulators. Dates, clock and countdown reflect capture time. The raw files stored here are the fixed inputs for deterministic rendering.

## Rebuild and verify

Use macOS, Python 3, Pillow 13.0.0 with LittleCMS, and the system Helvetica Neue collection. The font stays on the Mac. Run from this directory.

~~~bash
python3 create_screenshots.py
sips -g pixelWidth -g pixelHeight -g hasAlpha final*/*.png watch-*/*.png contact-sheet*.jpg
~~~

[create_screenshots.py](create_screenshots.py) holds the screen order, copy, colors, typography, crop heights, frame geometry and export sizes. [manifest.json](manifest.json) maps every final to its source, dimensions, SHA-256, locale and color profile. The exports use opaque RGB and an sRGB tag. Two consecutive renders matched byte for byte. All 36 PNGs and three sheets were visually reviewed and returned hasAlpha no. App Store Connect ingestion was not attempted.
