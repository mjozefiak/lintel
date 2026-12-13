---
paths:
  - "docs/design-gallery.md"
  - "Sources/LintelUI/Gallery/**"
  - "Sources/LintelApp/QA/Gallery/**"
  - "Sources/*Plugin/**/*+*Gallery.swift"
  - "Sources/MeetingsPlugin/UI/Gallery/**"
  - "Tests/*/Gallery/**"
---

# Design gallery

Read first: `docs/design-gallery.md`, `.ai/specs/2026-11-23-swiftui-design-gallery.md`, `Sources/LintelUI/Gallery/`, `Sources/MeetingsPlugin/UI/MeetingsPlugin+Gallery.swift`.

## Scenes and goldens

`GalleryRenderer` makes 2x sRGB bitmaps through an invisible window; texts come from the language of the process: both languages are compared from the app bundle with `-AppleLanguages "(en)"`/`"(pl)"` via `--qa-gallery-compare` (`swift test` lacks the accent colour and the string catalog, so it does not compare pictures). Goldens are recorded on the CI runner (`gallery-goldens.yml`); a PR that changes golden PNGs has `needs-qa` and a "Golden changes" section, and nobody records again to make a test pass. A new UI PR adds scenes for the screen it touches. **The golden PNGs are Git LFS objects** (owner decision 2026-11-27, `.gitattributes`, spec Q5): `git lfs install --skip-repo` once per machine, `git lfs pull` in a fresh checkout; a copied golden commits as a pointer, so a push is followed by `git lfs push --all origin <branch>`, and a PR opened before the LFS move renormalises its goldens after merging `main` (`git add --renormalize Tests/MeetingsPluginTests/Gallery/Goldens`, `docs/design-gallery.md`).
