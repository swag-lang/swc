# Swag Scope Application Backlog

This backlog covers the Swag Scope application shell: document lifecycle, process and window
management, viewer hosting, and persisted application state. Operating-system integration lives
in [platform.portability.md](platform.portability.md). Work
owned by a viewer lives in the corresponding domain:

- [app.scope.viewers.md](app.scope.viewers.md) — shared viewer contracts, coverage, and product scope
- [app.scope.text.md](app.scope.text.md) — plain text and shared source reading
- [app.scope.code.md](app.scope.code.md) — source code viewer
- [app.scope.subtitle.md](app.scope.subtitle.md) — subtitle viewer
- [app.scope.table.md](app.scope.table.md) — table viewer
- [app.scope.diff.md](app.scope.diff.md) — planned diff and patch viewer
- [app.scope.log.md](app.scope.log.md) — planned log viewer
- [app.scope.json.md](app.scope.json.md) — planned JSON and JSON Lines viewer
- [app.scope.xml.md](app.scope.xml.md) — planned XML viewer
- [app.scope.config.md](app.scope.config.md) — planned configuration viewer
- [app.scope.comic.md](app.scope.comic.md) — comic book viewer
- [app.scope.docx.md](app.scope.docx.md) — DOCX viewer
- [app.scope.epub.md](app.scope.epub.md) — EPUB viewer
- [app.scope.html.md](app.scope.html.md) — HTML viewer
- [app.scope.markdown.md](app.scope.markdown.md) — Markdown viewer
- [app.scope.notebook.md](app.scope.notebook.md) — Jupyter notebook viewer
- [app.scope.odp.md](app.scope.odp.md) — ODP viewer
- [app.scope.ods.md](app.scope.ods.md) — ODS viewer
- [app.scope.odt.md](app.scope.odt.md) — ODT viewer
- [app.scope.pdf.md](app.scope.pdf.md) — PDF viewer
- [app.scope.pptx.md](app.scope.pptx.md) — PPTX viewer
- [app.scope.rtf.md](app.scope.rtf.md) — RTF viewer
- [app.scope.xlsx.md](app.scope.xlsx.md) — XLSX viewer
- [app.scope.binary.md](app.scope.binary.md) — structured binary viewer
- [app.scope.archive.md](app.scope.archive.md) — archive viewer
- [app.scope.hexa.md](app.scope.hexa.md) — hexadecimal viewer
- [app.scope.image.md](app.scope.image.md) — image viewer
- [app.scope.audio.md](app.scope.audio.md) — sound viewer
- [app.scope.video.md](app.scope.video.md) — video viewer
- [app.scope.font.md](app.scope.font.md) — font viewer
- [app.scope.midi.md](app.scope.midi.md) — MIDI viewer

Reusable engine work remains in the backlog of the standard module that owns it.

### app.scope.013 — Each view needs one chrome: strip, stage and reading line

- Evidence: the goldens show three models for the foot of a view. Image, PDF, EPUB, XLSX and
  sound put a bordered box under the document in a band `Viewer.Host.createCommandGroup`
  reserves (`viewers/image/viewer.swg` builds its transport there). Video floats its controls
  over the picture on hover. Every viewer then adds the reading line. A single view closes its
  file from a lone cross at the bottom right, far from the centred name; a grid cell closes it at
  the far right of its foot; a tab closes it beside its name. Per-menu chevrons (zoom, options,
  rotate, slideshow) are separate 7 px targets. A grid cell's active mark sits under the strip,
  where it reads as a tab underline, and its facts are cut before less useful parts.
- Next: replace the reserved command band with a stage transport the host draws over the
  document, in the lens material, shown on pointer movement and kept while a menu is open, focus
  is inside, playback is paused or nothing stands behind it (sound). Migrate image, sound, PDF,
  EPUB and XLSX to it, then align video. Turn paged documents with edge zones and a
  `p. 3 / 12` reading that opens Go to Page; give XLSX its sheet names on the reading line. Put
  the close cross after the name it closes: beside the centred title in a single view, after the
  cell name in a grid; remove the bottom-right cross. Make each value and its chevron one target.
  Mark the active cell with an Arc rule along its own top edge and its name in Arc. Give the
  strip the shared Commands launcher after the mark, as the charter asks of a menu application.
- Outcome so far: the strip sets the window buttons apart from the application actions; a
  single image now floats its transport over the picture like video, with no reserved band, and
  the picture takes the whole stage. Every other viewer with commands now floats them the same
  way: document viewers reveal them on pointer movement and let them go once it rests, and sound
  keeps its transport on the stage in a single view, its wave above it. No viewer reserves the
  band any more; only the dedicated comparison sheet keeps one for its two transports.
  The close cross follows its name: a chip holding the name and its cross in the strip of a
  single view, the cell's name in a grid. The active cell carries an Arc rule on its own top
  edge and its name in Arc. A value and its chevron read as one control. Paged documents turn
  from their edge zones and read `p. 3 / 12` on the reading line, which opens Go to Page; XLSX
  and ODS list their sheets there. The strip opens with a Commands glyph after the mark that
  opens the charter's anchored command menu, built from the lens registrations: File, Tabs,
  View, Find, Folder, Playback and Application lead the root in that order
  (`Lens.View.addMenuFamily`), each with at most one subgroup level (This File, Layout, Group
  Playback, Theme, Language), current state, faint unavailable rows and keys; explorer controls,
  search options, comparison settings, view links and grid controls stay in the lens. `Ctrl Space`
  still opens the lens, and the tooltip names Commands only. An open popup menu now takes the
  keys from the focused window, so Esc and the arrows reach it from the keyboard.
  The tabs moved into the strip: one scene is one tab, drawn and handled as any number of them,
  centred between the commands and the actions where a single file's chip and the plain title
  used to be. The active tab is the raised chip with its cross; the others are faint names whose
  cross shows under the pointer, in room every tab keeps so nothing moves. A grid scene carries
  the grid glyph. Past what fits, inactive tabs close up to 84 px, then the rest go into a `+N`
  chip, or `k / n` beside the lone active tab, that lists them. No row opens under the strip any
  more, so a second file no longer moves the document; the explorer keeps its address in the
  page whenever tabs show. A window outside any workspace still names its file on the chip.
- Still open: French goldens read English page units because the framed test window does not
  register the app strings.
- Done when: every viewer and grid cell shows the same three layers, no viewer reserves a band
  under its document, the close cross always follows its name, and the Scope goldens show it.
- Related: app.scope.003

### app.scope.014 — Explorer video preview crash has no native diagnosis

- Evidence: the `browsemedialibrary.swg` journey intermittently exits Release with `0xC0000005`
  while switching Explorer previews to local video frames or replacing the pending folder.
  DevMode and Release runs with one, two or four fixture files pass; the full concurrent journey
  has failed intermittently. No native stack was captured, so a Swag borrow/lifetime defect has
  not been ruled in or out. The compiler also has the known borrowed-view-to-owning-cast analysis
  gap in compiler.safety.035, which makes the value provenance at this crash especially important.
- Next: capture a native crash stack for the full journey, trace the failing read/write through
  preview-task cancellation and retirement, and identify why static analysis accepted each source
  borrow that reaches it. If a borrowed value crosses that worker boundary, add a static rejection
  regression before fixing the caller.
- Done when: the default-worker Release journey passes repeated runs and any invalid borrow in the
  failing path is rejected statically.
- Related: compiler.safety.035

### app.scope.012 — Explorer fixture-folder tests can stop without completing

- Evidence: a native Linux GPU/X11 functional campaign passes 25 tests, starts
  `explorer.menus.swg:50`, then reports no pass/fail event before a 110-second timeout.
  The compiler-launched functional campaign also exceeds 100 seconds. The golden campaign
  can stop at `explorer.swg:41`, although another full golden invocation finishes. The
  unchanged menu/background captures are tracked in std.pixel.037; these stalls are a
  separate completion problem, and isolated video tests pass all 30 cases.
- Next: trace listing waits, popup completion and shutdown at the active test boundary;
  identify the outstanding task or event before changing retries or deadlines.
- Done when: the fixture-folder menu and failure-view tests complete reliably with three
  workers on the native headless host and the routine application campaign finishes.
- Related: app.scope.011, std.pixel.037

### app.scope.011 — Reduce repeated rendering in Scope's visual tests

- Evidence: with the existing DevMode compiler, devmode artifacts and three workers,
  `tools/apps.bat dm test swagscope` reuses its test executable and passes 353 tests in
  282.6 seconds; native execution accounts for about 280 seconds. A separate cached
  `--test-tag golden` run passes 70 tests in about 210 seconds (209 in execution), compared
  with 20.5 seconds for the 51 tests in `viewerwindow.swg` and 7.1 seconds for the
  28 tests in `video.swg`. These are single runs, not matched benchmark medians.
  Terminal progress attributes approximately 32 and 35 seconds to the Markdown and Explorer
  lens cases in `viewerwindow.swg`, and 31 seconds to the return-caption case in
  `viewer.pictures.swg`. That case opens 15 viewers in both themes, paints full
  1280-by-800 windows repeatedly through `framedViewerWindow`, settling and capture, then
  crops to the caption. Each `settleAnimations` call paints twice; it does not sleep.
- Next: separate preparation from settling/capture in the picture helpers and measure the
  necessary paints at each checkpoint. Profile lens setup, CPU backdrop rendering and golden
  comparison separately before attributing its time to the Gaussian blur. Preserve whole-window
  composition checks and both themes; do not replace the real viewers or disable effects merely
  to shorten the campaign. Keep a focused test-file command for local changes.
- Done when: repeatable cached-run measurements show lower native test time with the same
  visual assertions and reviewed golden pixels, and individual test costs remain observable.

### app.scope.010 — Explorer previews stay generic after a graphics device reset

- Evidence: after a GPU reset, `RenderOgl.recoverLostDevice` retires every texture, and the
  explorer's preview textures read as invalid. `explorer.swg` then draws the generic tile, but
  its entries are already `attempted`, so the previews are only decoded again by a refresh.
  The theme, icons and glyphs come back on their own; only the library previews do not.
- Next: on `NotifyEvent.Kind.ThemeChanged` or a first paint that finds an entry with a handle
  whose texture is no longer valid, clear `attempted` for those entries so the preview workers
  decode them again; cover it with `Pixel.Testing.submitDeviceHang` in an opt-in
  `integration.renderer.reset` journey.
- Done when: previews visible before a device reset reappear without a manual refresh.
- Related: std.gui.057

### app.scope.001 — One document per window

- Evidence: `src/main.swg` creates one `ViewerWindow`, which owns one active file and viewer.
  Opening another file replaces that document; there is no document-tab host.
  [File Viewer Plus 7](https://fileviewerplus.com/support/overview) keeps several opened files
  in tabs.
- Next: adopt the GUI document-host contract with independent document ownership, close behavior,
  focus and saved reading state. Keep process reuse behind platform.portability.022's messaging
  contract, and side-by-side presentation separate.
- Done when: several documents can remain open as tabs in one window, and switching or closing
  a tab preserves the other documents' state and outstanding-work ownership.
- Related: std.gui.029, platform.portability.022, app.scope.003, design.multiview.001

### app.scope.003 — Two documents cannot be shown side by side

- Evidence: `ViewerWindow` has one active viewer surface. The application has no pair of independently
  focused document panes; hexadecimal difference analysis remains a separate viewer capability.
  [File Viewer Plus 7](https://fileviewerplus.com/features) displays two files side by side
  in its shared application interface.
- Next: add a split presentation for two open documents with explicit focus and command routing,
  preserving each viewer's reading state when moving between tabs and split panes.
- Done when: two documents remain visible and independently usable, and closing or replacing
  either pane leaves the other's state and input intact.
- Related: app.scope.001, app.scope.hexa.003, design.multiview.003

### app.scope.004 — Cold folder previews need latency profiling

- Evidence: `Explorer` submits visible previews as background tasks to the runtime's shared
  admission pool. A cold video preview opens a reader and seeks to as many as five key pictures
  until it finds a lively frame. An isolated passwordless Swag Vault mount with eight copies of
  a ten-minute H.264 video produced eight visible local Explorer previews in 322 ms. Warm direct
  thumbnail extraction was 1.2–1.5 times slower through the mount than from the host filesystem;
  parallel extraction was 1.08 times slower in one run. These measurements do not cover cold
  storage. With online movie artwork enabled, Explorer looks up the poster before decoding a
  fallback frame. Four fresh ten-minute H.264 files on the mount took 9.87 s to show all four
  pictures in one warm run; the first appeared after 0.99 s. The Apple catalogue imposes about
  20 searches per minute, so a batch of unmatched titles remains limited by its request cadence.
  A 150 MB 1920 × 1080 Motion JPEG MP4 exposed a separate frame cost: the previous thumbnail
  path decoded five key pictures (3.84 s local, 4.08 s mounted) because bilinear reduction made
  the first detailed image appear flat to the contrast test. Analysing before reduction kept that
  first picture (0.75 s local, 0.78 s mounted), without replacing the poster-first policy.
- Next: profile cold and warm child-process latency plus spinner frame cadence for Markdown, image,
  video, and one expensive structured viewer. If direct media decoders miss the first-preview budget,
  reduce their decode work while retaining a useful representative image.
- Done when: representative formats meet the first-preview and UI frame budgets without losing
  useful preview content.
- Related: app.scope.viewers.004, app.scope.viewers.009, app.scope.markdown.001

### app.scope.005 — Film matching needs correction and broader coverage

- Evidence: film lookup tries TMDB first, then Apple, then Wikipedia/Wikidata; automatic
  provider fallback does not provide an in-application candidate correction workflow.
- Next: offer a searchable list of candidates and cover TV series separately from films,
  retaining source attribution, privacy, cancellation and bounded requests.
- Done when: users can review candidate matches in the application and correct one without
  looking up an ID elsewhere; series identification remains distinct from film matching.
- Related: app.scope.004, std.net.003, std.net.005, std.net.006

### app.scope.006 — Music matching needs correction and broader tag coverage

- Evidence: Explorer previews use MP3/FLAC album and artist tags to query MusicBrainz
  and retrieve artwork from Cover Art Archive. Results are cached, requests are spaced within
  the process, and missing or ambiguous results fall back to local previews. The
  [MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API/FAQ) supports release search
  without an API key and requires a meaningful user agent; its
  [rate policy](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting) normally limits each
  source IP to one request per second. A user can persist a MusicBrainz release-group ID against
  the identity of a file. Separate processes can still share the same rate limit.
- Next: offer a searchable list of candidates, extend tag support to more music formats, and
  coordinate rate limiting across processes sharing the same host when practical.
- Done when: users can choose a release in the application, supported tagged formats have
  equivalent lookup behavior, and rate-limited or ambiguous responses remain safe and usable.
- Related: app.scope.005, app.scope.audio.008, std.net.006

### app.scope.008 — Online services and viewer settings have no global options page

- Evidence: online film and music information is switched by two lens commands
  (`ViewerCommands.OnlineMovies`, `OnlineMusic`); MusicBrainz is chosen per album through an
  identifier box (`explore_ChooseMusic`). Services that need a key (TMDB, later IMDb) have no
  place to receive it. Each viewer keeps its own settings (`g_ViewerSettings` in the Markdown and
  MIDI viewers) reachable only from its own options sheet, while the viewer is open.
- Next: give Swag Scope one global options page reached from the lens; let a viewer plugin
  declare the global options it offers (a `Viewer.Plugin` callback filling an `OptionSheet.Page`)
  and let the explorer's online services declare theirs, keys included; persist them with the
  window settings, never in a golden or a log.
- Done when: every online service and every viewer setting can be changed from the global page
  without opening a file, and a key entered there is used by its service.
- Related: app.scope.005, app.scope.006
