# Silence migration

These entries track the GUI toolkit, standard applications and examples against
[the Silence charter](../docs/design/silence/README.md).

## Entries

### design.silence.006 — Fit file-box rows and columns to the dialog

- Evidence: `FileBrowserCtrl` measures the date column and hides the size column in folder mode.
  The list still fills the central area for very few rows, and its normal columns can overflow at
  narrow widths. All modes share `browser_FilterHint`. Recent places already have a History glyph.
  KDE separates its name filter hint from its directory locator. [KDE file dialog](https://github.com/KDE/kio/blob/master/src/filewidgets/kfilewidget.cpp).
- Next: fit list height within bounds, constrain columns to the available width, and give folder
  mode its own hint.
- Done when: distinct Encre and Papier dialog scenarios cover a short list, a narrow window and
  folder selection. Dates remain readable at fractional display scales.

### design.silence.007 — Verify the remaining viewer compositions against Silence

- Evidence: several Explorer and grid pictures differ from the current Scope goldens. Run
  `python3 tools/design/refresh-charter-images.py --check` to identify them. Film resume is
  covered by `playrecentvideo.swg`, chapter ticks have
  a video paint path, and the font specimen already draws its own face. The remaining viewer
  pictures still need explicit checks against current layout and metadata.
- Next: compare the film time labels and mixed-board film, music artwork and waveform cells,
  photo facts, PDF reading line and position thread, text column menu, and file panel with their
  pictures. Check the table row pitch, HTML code cards/current section/address, font labels, hex
  tag-byte tint and inspector, and binary report navigation and colors in their existing goldens.
- Done when: every listed composition agrees with a current whole-window golden, and an
  outstanding behavior needed by a picture has a concrete entry in its viewer's backlog.
- Related: app.scope.audio.003, app.scope.binary.007, app.scope.pdf.004, app.scope.video.004

### design.silence.017 — Use Swag-drawn caption and border chrome in examples

- Evidence: GUI examples use `Gui.Surface` with `SurfaceWnd` chrome. Pixel and OpenGL examples
  still call `Core.Env.createWindow` and rely on the operating system for the title and border.
- Next: move the low-level rendering examples into a host that preserves their renderer-specific
  content and uses the toolkit for caption, resize and close. Keep their teaching navigation and
  theme selectors visible where present.
- Done when: every desktop example window has a Swag-drawn title and border, remains resizable
  and closable, and its complete layout has been reviewed in the applicable themes.

### design.silence.018 — Reconcile remaining charter measures and remove unused band styles

- Evidence: the charter specifies a floating shadow of `0 30px 80px` at 45–60 % on Encre and
  12–16 % on Papier. `ThemeMetrics` instead specifies a 64 px blur and 24 px offset, with palette
  shadow scaling in `ThemeColors`. The charter calls for a 10.5 px section label and a 16 px
  action glyph in a 32 px cell; `sectionLabel_FontSize` is 10 and `action_IconSize` is 20.
  `DocPage.cpp` uses a deeper `--swag-active` on light documentation pages. Old information,
  command and tool bar style names and metrics remain in the theme, with teaching-example callers
  to inventory. The lens footer has no `Tab` hint for reachable inline controls.
- Next: compare each visual rule with current consumers and both palettes. Decide the reference
  values and documentation contrast policy, then retire only band styles with no callers.
- Done when: measures, focus hints and contrast choices agree with documented rules and golden
  scenarios, and remaining band styles have an identified consumer.

### design.silence.019 — Use neutral ink for folder glyphs

- Evidence: `Theme.icon(.Folder)` assigns Arc to the shared folder glyph, making ordinary folders
  appear blue in Papier even at rest.
- Next: use the existing neutral foreground role for ordinary folder glyphs and review the shared
  file browser and Scope Explorer in Encre and Papier.
- Done when: unselected folders use neutral ink in both themes and selected folders follow the
  same selection treatment as other items.
