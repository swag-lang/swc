# Silence migration

Every entry moves part of the GUI toolkit or a standard application to the charter in
[README.md](README.md). Examples under `bin/examples/` keep teaching navigation and use shared Swag-drawn
chrome where specified in the charter.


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

- Evidence: the charter's Explorer, Home and archive pictures are copied from real Scope goldens
  by `tools/charter-images.py`. Film resume is covered by `playrecentvideo.swg`, chapter ticks have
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

### design.silence.019 — Give the explorer listing its charter measures

- Evidence: `Explorer.PageMargin` is 72 and `layoutTools` insets the page by
  `clamp(width / 16, 12, 72)`, so a 1280 window loses 146 px to side air, and the 48 px header
  line puts the first tile 110 below the window top. The French `explore_Selected` has no
  singular form, and `StrConv.toDisplaySize` prints `KB` and `MB` in a French listing.
- Next: apply `clamp(width / 40, 16, 32)` to the header, foot, listing, archive header and scroll
  margins, set the header line to 40 with the listing 6 under it, and give the foot's count,
  total size and selection localized units and singular forms.
- Done when: a 1280 by 800 Medium thumbnails listing shows seven columns from 98 px below the
  window top with its foot inset 32, and goldens cover one and several tabs, a narrow tiled cell,
  a filtered count and a multiple choice with Open and Compare.
- Related: design.silence.020

### design.silence.020 — Draw file tile hover, focus and selection as whole cells

- Evidence: `FileTile.paint` inflates the selection outline beyond the picture by
  `fileTile_RingWidth + fileTile_RingGap`, so the chosen tile looks larger than its neighbours.
  Hover is a `strongLine` outline on the picture alone, and keyboard focus has no mark of its own.
  Folder facts start the metadata line while file sizes end it. The caption glyph takes Arc on an
  unselected folder in Scope. Faint facts measure about 3.9:1 on the Encre ground.
- Next: raise the whole tile hit target on hover, select it with Arc at 8 % as the cell ground
  and a 1.5 px Arc line inside the cell, give focus the shared 2 px ring, put sizes and item counts
  at one side in soft ink, keep the caption glyph neutral unless selected and drop it when a
  preview shows, and elide names in their middle.
- Done when: the gui file tile goldens show rest, hover, selection and focus as distinct cell
  states in Encre and in Papier across different tests, and Scope and Capture library goldens are
  refreshed with the same cell measures.
- Related: design.silence.019

### design.silence.021 — Draw folder tiles as folders holding their previews

- Evidence: a folder tile shows its glyph alone in an empty 4:3 picture on the tile ground.
- Next: draw a folder tile as one hairline silhouette with a low tab cut at 45 degrees, in place
  of the picture ground, holding one to four cached previews of its first children, with "+N"
  beyond four and small silhouettes for subfolders.
- Done when: folders of photos, films, music, documents, code, models and subfolders read as
  folders before their contents in a Scope golden, and an empty folder shows "empty".
- Related: design.silence.020
