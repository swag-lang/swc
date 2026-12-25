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
- [app.scope.diff.md](app.scope.diff.md) — diff and patch viewer
- [app.scope.log.md](app.scope.log.md) — log viewer
- [app.scope.json.md](app.scope.json.md) — JSON and JSON Lines viewer
- [app.scope.xml.md](app.scope.xml.md) — XML viewer
- [app.scope.config.md](app.scope.config.md) — configuration viewer
- [app.scope.comic.md](app.scope.comic.md) — comic book viewer
- [app.scope.docx.md](app.scope.docx.md) — DOCX viewer
- [app.scope.epub.md](app.scope.epub.md) — EPUB viewer
- [app.scope.html.md](app.scope.html.md) — HTML viewer
- [app.scope.markdown.md](app.scope.markdown.md) — Markdown viewer
- [app.scope.notebook.md](app.scope.notebook.md) — Jupyter notebook viewer
- [app.scope.odg.md](app.scope.odg.md) — ODG viewer
- [app.scope.odp.md](app.scope.odp.md) — ODP viewer
- [app.scope.ods.md](app.scope.ods.md) — ODS viewer
- [app.scope.odt.md](app.scope.odt.md) — ODT viewer
- [app.scope.pdf.md](app.scope.pdf.md) — PDF viewer
- [app.scope.pptx.md](app.scope.pptx.md) — PPTX viewer
- [app.scope.rtf.md](app.scope.rtf.md) — RTF viewer
- [app.scope.search.md](app.scope.search.md) — content search across files
- [app.scope.files.md](app.scope.files.md) — instant file name index across volumes
- [app.scope.xlsx.md](app.scope.xlsx.md) — XLSX viewer
- [app.scope.binary.md](app.scope.binary.md) — structured binary viewer
- [app.scope.archive.md](app.scope.archive.md) — archive viewer
- [app.scope.hexa.md](app.scope.hexa.md) — hexadecimal viewer
- [app.scope.image.md](app.scope.image.md) — image viewer
- [app.scope.audio.md](app.scope.audio.md) — sound viewer
- [app.scope.video.md](app.scope.video.md) — video viewer
- [app.scope.font.md](app.scope.font.md) — font viewer
- [app.scope.midi.md](app.scope.midi.md) — MIDI viewer
- [app.scope.model.md](app.scope.model.md) — 3D model viewer
- [app.scope.diskusage.md](app.scope.diskusage.md) — disk usage viewer
- [app.scope.trace.md](app.scope.trace.md) — performance trace viewer

Reusable engine work remains in the backlog of the standard module that owns it.

### app.scope.004 — Cold folder previews need latency profiling

- Tags: #optim #test #investigate #startup #video #image #markdown
- Evidence: visible previews run on the shared admission pool and the video path can seek
  several keyframes. Online movie artwork adds a poster lookup before fallback decoding.
  Warm direct decodes do not establish cold latency on local or mounted storage.
- Next: profile cold and warm child-process latency plus spinner frame cadence for Markdown, image,
  video, and one expensive structured viewer. If direct media decoders miss the first-preview budget,
  reduce their decode work while retaining a useful representative image.
- Done when: representative formats meet the first-preview and UI frame budgets without losing
  useful preview content.
- Related: app.scope.viewers.004, app.scope.viewers.009, app.scope.markdown.001

### app.scope.005 — Film matching needs correction and broader coverage

- Tags: #feature #ui #video #net
- Evidence: film lookup tries TMDB first, then Apple, then Wikipedia/Wikidata; automatic
  provider fallback does not provide an in-application candidate correction workflow.
- Next: offer a searchable list of candidates and cover TV series separately from films,
  retaining source attribution, privacy, cancellation and bounded requests.
- Done when: users can review candidate matches in the application and correct one without
  looking up an ID elsewhere; series identification remains distinct from film matching.
- Related: app.scope.004, std.net.003, std.net.005, std.net.006

### app.scope.006 — Music matching needs correction and broader tag coverage

- Tags: #feature #ui #audio #net
- Evidence: Explorer previews use MP3/FLAC album and artist tags to query MusicBrainz
  and retrieve artwork from Cover Art Archive. Results are cached, requests are spaced within
  the process, and missing or ambiguous results fall back to local previews. The
  [MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API/FAQ) supports release search
  without an API key and requires a meaningful user agent; its
  [rate policy](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting) normally limits each
  source IP to one request per second. A user can persist a MusicBrainz release-group ID against
  the identity of a file. Separate processes can still share the same rate limit.
- Next: offer a searchable list of candidates, admit the Ogg Vorbis and Opus tags that
  `SoundTags` already reads, extend tag support to more music formats, and coordinate rate limiting
  across processes sharing the same host when practical.
- Done when: users can choose a release in the application, supported tagged formats have
  equivalent lookup behavior, and rate-limited or ambiguous responses remain safe and usable.
- Related: app.scope.005, app.scope.audio.008, std.net.006

### app.scope.010 — Qualify Explorer preview recovery on a graphics device

- Tags: #test #validate #robustness #gpu
- Evidence: the headless Explorer worker test retires a texture generation and verifies that the
  graphics recovery notification schedules a replacement preview for the same selection.
- Next: exercise the native path through `Pixel.Testing.submitDeviceHang` in an opt-in
  `integration.renderer.reset` journey.
- Done when: previews visible before a native device reset reappear without a manual refresh.
- Related: std.gui.057

### app.scope.011 — Reduce repeated rendering in Scope's visual tests

- Tags: #optim #test #rendering #markdown
- Evidence: the Markdown and Explorer lens cases and `viewer.pictures.swg` return-caption
  case repeatedly paint full windows before cropping. `settleAnimations` paints once more
  whenever an animation ran or the surface is still dirty.
- Next: separate preparation from settling/capture in the picture helpers and measure the
  necessary paints at each checkpoint. Profile lens setup, CPU backdrop rendering and golden
  comparison separately before attributing its time to the Gaussian blur. Preserve whole-window
  composition checks and both themes; do not replace the real viewers or disable effects merely
  to shorten the campaign. Keep a focused test-file command for local changes.
- Done when: repeatable cached-run measurements show lower native test time with the same
  visual assertions and reviewed golden pixels, and individual test costs remain observable.

### app.scope.012 — Explorer fixture-folder tests can stop without completing

- Tags: #bug #crash #test #flaky #investigate #concurrency #linux
- Evidence: native Linux GPU/X11 runs have stopped after the menu or Explorer fixture emits
  its start event, while isolated runs finish. Capture differences have their own entry.
- Next: trace listing waits, popup completion and shutdown at the active test boundary;
  identify the outstanding task or event before changing retries or deadlines.
- Done when: the fixture-folder menu and failure-view tests complete reliably with three
  workers on the native headless host and the routine application campaign finishes.
- Related: app.scope.011, std.pixel.037

### app.scope.013 — Use localized page units in framed Scope goldens

- Tags: #bug #test #i18n
- Evidence: `createFramedViewerWindow` builds the viewer without registering application strings.
  French snapshots therefore render English page units.
- Next: register Scope strings in the framed test host and verify paged readings in French.
- Done when: French framed snapshots show localized page units with the existing strip, stage,
  and reading-line layout.

### app.scope.024 — Extend the search below a folder to the listings it cannot walk

- Tags: #feature #validate #ui #windows #archive
- Evidence: Search Below walks a folder of the file system off the GUI thread, streams its
  matches with their relative locations, records the links, mounts, hidden and unreadable places
  it leaves out, and stops at 10,000 matches or 2,000,000 items. It is withheld inside an archive,
  in the File Store and in Places. The Linux traversal has functional coverage, including a
  symbolic link loop and a mount.
- Next: walk archive members and File Store folders behind the same scope, and qualify junctions,
  mounted volumes and cloud placeholders on native Windows. Measure a cold walk of a large local
  folder and of a network share.
- Done when: the same query works below every kind of folder Scope lists, and Windows reparse
  points follow the stated traversal rules.
- Related: app.scope.viewers.004, app.scope.viewers.015, app.scope.files.004

### app.scope.025 — Explain unresolved files when restoring a saved scene

- Tags: #feature #robustness #ui
- Evidence: `ViewerWorkspace.restoreScenes` runs a path scan, filters through `mayRemember` and
  drops rejected views. Files on a removable device can disappear from the restored scene with
  no way to retry or relink them there.
- Next: keep privacy-approved unavailable paths as inert placeholders with retry, relink and
  forget actions. Preserve the saved cell and classify missing, offline and permission failures.
- Done when: a disconnected local volume leaves a recoverable scene cell, reconnecting or
  choosing a replacement restores that cell, and rejected private paths remain unrecorded.
- Related: app.scope.viewers.003, app.scope.viewers.005

### app.scope.027 — Report Linux desktop actions that fail after launch

- Tags: #bug #robustness #ui #linux
- Evidence: `ViewerWindow.runFileAction` shows a localized failure when `Env` refuses Open, Open
  With or Reveal. On Linux, `Env.openFile` returns success as soon as `xdg-open` starts, so a
  missing handler reported by its exit code stays silent.
- Next: let `Env` report an early unsuccessful exit of the launcher without waiting for the opened
  application, and show it through the existing message. Keep platform calls behind `Env`; do not
  add shell extensions, native context-menu APIs, file associations or file mutation operations.
- Done when: opening a file without a handler on Linux tells the user, and successful actions
  remain quiet.
- Related: platform.portability.015

### app.scope.029 — Fill the remaining Explorer specimens from cheap reads

- Tags: #feature #ui #video #3d
- Evidence: a tile without a picture now draws `FileTile.Specimen`, filled by `probeEntry` in
  `explorerlisting.swg`. Four parts of the agreed design still have nothing to read: a film's
  length and proportions before its thumbnail (MP4 `mvhd`/`tkhd`, Matroska `Info`), a glTF
  model's triangle count from its accessors, a typeface drawn in its own face, and the name of a
  binary signature (`Viewers.Binary.signatureName` needs a whole `BinaryImage`).
- Next: read the film header and the glTF accessor counts in bounded head reads.
- Done when: each of those specimens shows its measure, and a listing of a large
  folder reads no more than a few kilobytes per probed file.

### app.scope.031 — Measure folder sizes on demand

- Tags: #feature #concurrency #ui
- Evidence: the Explorer shows and sorts by folder sizes, marked `≥` when incomplete, only where a
  file index with metadata covers the folder: a saved Disk Usage analysis, the folder scan a Lens
  search falls back to on Windows, or an explicit `scope.files.index`. Elsewhere, including an NTFS
  volume indexed by name only, folders have no size. Name changes replayed from the
  journal do not refresh the published sizes.
- Next: measure uncovered subfolders on a background worker, bounded in entries and time, starting
  with the visible rows; mark a folder that exceeded the bound as huge instead of blocking. Cache
  measures per folder stamp.
- Done when: sizes appear without stalling the listing, a huge folder never pins a worker, and a
  changed folder is measured again.
- Related: app.scope.024

### app.scope.033 — Let the linked Explorer fill several content cells

- Tags: #feature #ui
- Evidence: the Linked Pane (Alt P), the linked mark, the pane's "follows" link and next/previous
  in the Explorer's order now tie one Explorer to one content cell. Several chosen files still open
  in a new tab (foot Open/Compare), and a chained Explorer in the three-column setup does not say
  which Explorer it follows.
- Next: when the scene has several content cells, a multi-selection fills them in order, the
  first file in the first cell; Compare stays the way to a dedicated scene. The chained Explorer's
  header shows a quiet "follows <folder>" link, as the content cell's foot does.
- Done when: choosing two to four files in an Explorer of a grid scene shows them side by side,
  and every linked cell names the Explorer that feeds it.

### app.scope.035 — Show photo folders as photos

- Tags: #feature #ui #image
- Evidence: a folder of camera pictures shows each picture with its file name and facts line,
  which for photos is noise (`IMG_2041.JPG`).
- Next: detect a folder made mostly of photos, hide the captions by default, sort by the EXIF date
  when present, and lay the pictures in justified rows that keep each picture's proportions.
- Done when: a photo folder reads as a contact sheet, the captions come back on hover and with the
  existing captions option, and other folders are unchanged.

### app.scope.039 — Finish file stepping across reader scenes

- Tags: #test #validate #ui #windows
- Evidence: a reader cell uses one sequence and a separate requested cursor. Linux journeys
  exercise the mixed readers, linked Explorer filtering and keyboard focus, and superseded
  requests across cells. A filtered archive journey opens its members in order and returns to
  the last member. The missing-file and loading-progress states have focused regressions.
  Results found below a folder are stepped through in their order, and closing the reader
  returns to them.
- Next: verify the native Windows shortcut routing with a reader, the lens, a focused text
  field and fullscreen, then review the reader and loading goldens on that host. Qualify the
  file-step commands over the MCP transport. Measure controlled cold and warm time from the
  command to first presentable content by format.
  Preserve the source listing when a tab suspends a reader opened in its
  Explorer cell, including an archive member's logical path.
- Done when: both native hosts show the same order, availability and focus across input
  routes, the reader resumes with its source listing, and first-presentation timings are
  reproducible by format.
- Related: app.scope.033

### app.scope.040 — Install, inspect and remove local models

- Tags: #feature #security #ui #net
- Evidence: transcription, text recognition and picture search need model files from a few
  megabytes to 1.5 GB with their own licenses, which cannot ship inside the executable.
- Next: add a settings page that lists each model family from std.neural.014 with size, license,
  source and installed state. Download a chosen model only after the user confirms it, resume an
  interrupted transfer, verify its SHA-256, and also accept a model folder the user already has.
- Done when: a user can install, verify and remove each model without leaving Scope, nothing is
  downloaded without confirmation, a feature whose model is missing offers to install it, and
  Scope runs fully offline once models are installed.
- Related: std.neural.014, std.net.013, app.scope.audio.014

### app.scope.042 — Let the ten-second playlist journey pass with software OpenGL

- Tags: #design #test #flaky #rendering #linux #video
- Evidence: `closelongfolderplaylist` waits up to 30 s for each film. A film took about 310 to 340 drawn frames, and
  llvmpipe on four loaded cores gave 10 to 24 frames per second, so one film took 14 to 29 s. The test failed in release
  and in devmode. With a limit of 90 s in a scratch copy, it passed in both.
- Next: decide whether the player may skip frames when drawing is late, or whether the journey uses shorter films. A
  film of ten seconds that takes thirty is also what a person sees on such a machine.
- Done when: the journey passes on a loaded machine without a GPU, or the owner keeps it for machines with one.

### app.scope.043 — Make the reported video test stable

- Tags: #bug #crash #test #flaky #investigate #video
- Owner: the session "Release officielle GitHub", which changes the tests whose result depends on the load.
- Evidence: `tests/cases/functional/viewers/video/video.swg:2225` panics at line 2252, `subtitle cue index exceeds the cue
  count`, in 1 run of 24 under load. The track that it decodes holds fewer than its 4 cues. `matroska.swg` publishes the
  picture subtitles several times, and `publishedPictureSubtitles` gives the seek window first.
- Evidence: waiting for 4 cues before the assertions is not enough: 2 runs of 30 still failed. Reproduce it with two runs
  at a time and no pinning to a processor; pinned, 40 runs of 40 passed with that wait.
- Evidence: `golden/viewers/video/video.swg:209` and `:217` differed from their images, both in the same 3 of these 30 runs.
  The cause is unknown.
- Evidence: two tests of `explorer.swg`, near lines 238 and 485, look at the home page just after `window.closeFile()`.
  `completeViewerClosing` after it is the likely correction; no failure was counted.
- Evidence: in the compiler module, the time test `semantic.scale.swg:86` failed once under a load of 10, then passed 6 times.
- Evidence: three other tests failed once each in a full run on Linux, and not when they ran again:
  - `library.similarity.swg:137` of `swagcapture`, 3 runs of 40 with two compilers: line 164 expects the first order, and the
    worker of the ranking can already be done.
  - `source.linux.swg:247` of `screen`, 3 runs of 40 with one compiler and 4 of 40 with another: the count of shared segments
    is not back after 100 ms. A name space of its own for the segments does not change it.
  - `comic.swg:279` of `swagscope`, line 312, about 2 runs of 100 with two compilers, three at a time. While a page waits for the retirement of a
    picture, `isLoading` of `comic/viewer.swg` is false, and the test can look too early. Supposed.
- Evidence: the player was not at fault. It asks the reader for the track again each time, and releases replaced tracks
  only while no worker reads one; the test kept a track across a seek, which `releaseReplacedTracks` does not allow.
  The test now waits for the whole index first. The other captures pin the frame and wait for the sound, and the two
  `explorer.swg` tests finish closing the viewer.
- Next: check whether a window of cues can replace a fuller list, and whether `releaseReplacedTracks` can free the track that
  the test keeps across `seekSeconds`. The player is then at fault, and a change of the test would hide it.
- Done when: the tests pass repeatedly under load.

### app.scope.044 — Click in a pane again in the test of the replaced video

- Tags: #bug #test #investigate #ui #video
- Evidence: `tests/cases/desktop/replacegridvideowithkeyboard.swg:7` fails every time since the panes have a top bar, with
  the compiler of `master` too: `desktopinput.swg:105`, `desktop click target did not become stable and actionable`. It clicks
  in the middle of `documentPanel` of the left of two panes. Only the integrations run it (`integration.desktop.input`).
- Next: see what covers or moves that target, and whether a person has the same trouble.
- Done when: the test passes with the pane design.

### app.scope.045 — Filter accented text the same way everywhere

- Tags: #bug #dedup #ui #i18n
- Next: use `Text.NameMatcher` in the command list, file index query, trace tracks, XLSX filter
  picker and recent files.
- Done when: a test finds an accented capital from its lowercase form in each filter.
- Evidence: two sites fold Latin-1 only and three use a raw search; inferred from the flags, not
  tested.

### app.scope.046 — Reuse shared file identity, caches and naming

- Tags: #refactor #dedup #office #archive
- Next: compare revisions with `File.version` (Capture too), share the unique-name numbering and
  decide whether the LRU caches need one byte-bounded type; let document properties read parts
  through `PartReader`.
- Done when: those helpers exist once.
- Evidence: size and time are compared by hand, three numbering schemes exist, and
  `package/docproperties.swg` reads a part without removing its BOM.
