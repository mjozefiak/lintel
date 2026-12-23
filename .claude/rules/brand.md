---
paths:
  - "Sources/LintelUI/Brand/**"
  - "Sources/LintelApp/Brand/**"
  - "Resources/Brand/**"
  - "Resources/Assets.xcassets/**"
  - ".ai/prototypes/lintel-brand/**"
  - ".ai/scripts/rename-to-lintel.sh"
---

# Brand and identity

Read first: `.ai/prototypes/lintel-brand/index.html` (the design: tokens, every state in light and dark), `Sources/LintelUI/Brand/` (`LintelBrand`: the Verdigris and status tokens as dynamic colours, `BrandPalette`: the same values as numbers with the WCAG contrast helper), `Sources/LintelApp/Brand/` (`LintelMark`), `Resources/Brand/` (SVG masters), `Resources/Assets.xcassets` (AppIcon, AccentColor), `.ai/scripts/rename-to-lintel.sh`.

## Colour, mark and name

Text in the accent uses `accentText` (the plain accent is 3.2:1 on a selected row in the light theme); an accent fill carries `onAccent` text. `BrandContrastTests` (`LintelUITests`) check every pair for WCAG, the status colours as graphics (3:1); `LintelMarkTests` and `BrandAssetCatalogTests` stay in `LintelAppTests`. The mark is `LintelMark`/`LintelMarkRing`: ring 112/66 with a 60° cut at -135°, core r34; the small cut is for 24 pt and below. To repeat the rename on a branch written against the old names run `.ai/scripts/rename-to-lintel.sh --apply`.

## Hum

Hum, the mascot, is `HumView` (`Sources/LintelUI/Brand/`, spec `2026-12-23-hum-pills`), drawn from the numbers of the website's brand sheet: flat, `LintelBrand` colours only, never under 32 pt, always hidden from VoiceOver. It moves only through `lintelRingMotion`; it never replaces the mark, the menu bar icon or the app icon.
