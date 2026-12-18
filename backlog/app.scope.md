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
- [app.scope.odg.md](app.scope.odg.md) — ODG viewer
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

### app.scope.004 — Cold folder previews need latency profiling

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

### app.scope.010 — Qualify Explorer preview recovery on a graphics device

- Evidence: the headless Explorer worker test retires a texture generation and verifies that the
  graphics recovery notification schedules a replacement preview for the same selection.
- Next: exercise the native path through `Pixel.Testing.submitDeviceHang` in an opt-in
  `integration.renderer.reset` journey.
- Done when: previews visible before a native device reset reappear without a manual refresh.
- Related: std.gui.057

### app.scope.011 — Reduce repeated rendering in Scope's visual tests

- Evidence: the Markdown and Explorer lens cases and `viewer.pictures.swg` return-caption
  case repeatedly paint full windows before cropping. Each `settleAnimations` call paints twice.
- Next: separate preparation from settling/capture in the picture helpers and measure the
  necessary paints at each checkpoint. Profile lens setup, CPU backdrop rendering and golden
  comparison separately before attributing its time to the Gaussian blur. Preserve whole-window
  composition checks and both themes; do not replace the real viewers or disable effects merely
  to shorten the campaign. Keep a focused test-file command for local changes.
- Done when: repeatable cached-run measurements show lower native test time with the same
  visual assertions and reviewed golden pixels, and individual test costs remain observable.

### app.scope.012 — Explorer fixture-folder tests can stop without completing

- Evidence: native Linux GPU/X11 runs have stopped after the menu or Explorer fixture emits
  its start event, while isolated runs finish. Capture differences have their own entry.
- Next: trace listing waits, popup completion and shutdown at the active test boundary;
  identify the outstanding task or event before changing retries or deadlines.
- Done when: the fixture-folder menu and failure-view tests complete reliably with three
  workers on the native headless host and the routine application campaign finishes.
- Related: app.scope.011, std.pixel.037

### app.scope.013 — Use localized page units in framed Scope goldens

- Evidence: `createFramedViewerWindow` builds the viewer without registering application strings.
  French snapshots therefore render English page units.
- Next: register Scope strings in the framed test host and verify paged readings in French.
- Done when: French framed snapshots show localized page units with the existing strip, stage,
  and reading-line layout.

### app.scope.024 — Search for files below the current Explorer folder

- Evidence: in the extracted libjpeg-turbo 3.1.1 release, querying `jconfig` at the root shows
  `0 of 17 items` in Scope Release (`f35a4760d0`). Thunar 4.20.2 shows `jconfig.h.in`,
  `jconfig.txt` and `jconfigint.h.in` with `src` as their location. Scope shows those same
  three files when the query runs inside `src`. [libjpeg-turbo 3.1.1](https://github.com/libjpeg-turbo/libjpeg-turbo/releases/tag/3.1.1)
- Next: add an explicit current-folder versus descendants scope and stream local name/path
  matches into a virtual list with their relative locations. Apply the existing privacy policy
  and define link and mount traversal.
- Done when: users can locate and reveal matching files below the folder, abort an unfinished
  traversal, and see skipped or unreadable locations. Opening or leaving a result keeps the
  previous folder and scroll position available.
- Related: app.scope.viewers.004, app.scope.viewers.015

### app.scope.025 — Explain unresolved files when restoring a saved scene

- Evidence: `ViewerWorkspace.restoreScenes` runs a path scan, filters through `mayRemember` and
  drops rejected views. Files on a removable device can disappear from the restored scene with
  no way to retry or relink them there.
- Next: keep privacy-approved unavailable paths as inert placeholders with retry, relink and
  forget actions. Preserve the saved cell and classify missing, offline and permission failures.
- Done when: a disconnected local volume leaves a recoverable scene cell, reconnecting or
  choosing a replacement restores that cell, and rejected private paths remain unrecorded.
- Related: app.scope.viewers.003, app.scope.viewers.005

### app.scope.026 — Pin read-only folder places independently of recent history

- Evidence: Home exposes a small set of system folders and recently explored folders. Explorer
  accepts typed paths, but a folder cannot be explicitly pinned as a durable Scope place.
- Next: add a pin and unpin action for the current folder and store only paths the user explicitly
  pins. Keep unavailable places visible and let the existing Explorer report access failures when
  the user opens them; do not enumerate volumes or probe pinned paths during startup.
- Done when: pinned places survive restart, can be removed from Scope, open through the existing
  read-only Explorer, and remain visible while their location is unavailable.

### app.scope.027 — Report failed read-only desktop file actions

- Evidence: Scope delegates Open, Open With and Reveal to `Env` actions, whose Boolean result is
  currently ignored by `ViewerWindow.runFileAction`.
- Next: preserve and report an unsuccessful generic desktop action in Scope with a localized,
  actionable message. Keep platform calls behind `Env`; do not add shell extensions, native
  context-menu APIs, file associations or file mutation operations.
- Done when: unsupported or failed Open, Open With and Reveal actions are visible to the user on
  each supported host, and successful actions remain quiet.
- Related: platform.portability.015

### app.scope.028 — Compose Explorer filters across file facts

- Evidence: Explorer now supports selecting several file kinds together, alongside its bounded
  filename query. The same field now accepts `ext:`, `size:` and `modified:` criteria. They
  compose with each other and the filename and kind filters; the whole query can be cleared from
  its header chip.
- Next: expose each active file-fact criterion as its own removable chip while preserving the name
  query and the other criteria. Keep the recursive search scope as a separate choice.
- Done when: users can clear each criterion independently, the visible count and empty state
  reflect the combined result, and changing filters never opens or changes a file.
- Related: app.scope.024
### app.scope.029 — Fill the remaining Explorer specimens from cheap reads

- Evidence: a tile without a picture now draws `FileTile.Specimen`, filled by `probeEntry` in
  `explorerlisting.swg`. Four parts of the agreed design still have nothing to read: a film's
  length and proportions before its thumbnail (MP4 `mvhd`/`tkhd`, Matroska `Info`), a glTF
  model's triangle count from its accessors, a typeface drawn in its own face, and the name of a
  binary signature (`Viewers.Binary.signatureName` needs a whole `BinaryImage`).
- Next: read the film header and the glTF accessor counts in bounded head reads.
- Done when: each of those specimens shows its measure, and a listing of a large
  folder reads no more than a few kilobytes per probed file.

### app.scope.030 — Group Explorer tiles under sticky headers

- Evidence: the Explorer now names its order in a quiet sort anchor (`Explorer.sortButton`) in
  thumbnail and Names modes, but a long folder sorted by date, kind or size still reads as one
  undivided run of tiles.
- Next: when the order is by date, kind or size, cut the listing into groups (Today, Yesterday,
  This week, earlier months; one group per kind; size bands) whose header stays pinned at the top
  of the scroll while its group is in view. The groups follow the sort anchor; they add no option.
- Done when: every sorted mode except Name shows its groups in tiles, Names and Details, the
  pinned header always names the group under it, and keyboard navigation crosses groups.

### app.scope.031 — Measure folder sizes on demand

- Evidence: the Explorer weighs only the files of the folder it shows; folders have no size, so
  sorting by size or reading a folder tile says nothing of what a subfolder holds.
- Next: measure subfolders on a background worker, bounded in entries and time, starting with the
  visible rows; show a folder's size once known and mark a folder that exceeded the bound as huge
  instead of blocking. Cache measures per folder stamp.
- Done when: sizes appear without stalling the listing, a huge folder never pins a worker, and a
  changed folder is measured again.
- Related: app.scope.024

### app.scope.033 — Let the linked Explorer fill several content cells

- Evidence: the Linked Pane (Alt P), the linked mark, the pane's "follows" link and next/previous
  in the Explorer's order now tie one Explorer to one content cell. Several chosen files still open
  in a new tab (foot Open/Compare), and a chained Explorer in the three-column setup does not say
  which Explorer it follows.
- Next: when the scene has several content cells, a multi-selection fills them in order, the
  first file in the first cell; Compare stays the way to a dedicated scene. The chained Explorer's
  header shows a quiet "follows <folder>" link, as the content cell's foot does.
- Done when: choosing two to four files in an Explorer of a grid scene shows them side by side,
  and every linked cell names the Explorer that feeds it.

### app.scope.034 — Fit the Explorer's density to its cell

- Evidence: the header now gives up its parts in order so the folder name survives the narrowest
  cell, but the mode stays what the reader chose: a 300 pixel cell still shows Large tiles and a
  Details listing with every column.
- Next: an Auto mode, the default, that picks tiles, Names or Details from the cell's width, and
  Details columns that leave by rank (Type, then Created, then Size) before the name is cut.
  Typing in the listing jumps to the first matching name instead of opening the filter; the filter
  keeps Ctrl F and the search glyph.
- Done when: resizing a cell of a grid changes the density without changing the reader's explicit
  choice, and type-to-jump works in every mode.

### app.scope.035 — Show photo folders as photos

- Evidence: a folder of camera pictures shows each picture with its file name and facts line,
  which for photos is noise (`IMG_2041.JPG`).
- Next: detect a folder made mostly of photos, hide the captions by default, sort by the EXIF date
  when present, and lay the pictures in justified rows that keep each picture's proportions.
- Done when: a photo folder reads as a contact sheet, the captions come back on hover and with the
  existing captions option, and other folders are unchanged.

### app.scope.036 — Finish the Explorer view menu and hidden items

- Evidence: the view menu labels now use title case and Ctrl 1 to 5 choose the modes, but hidden
  files are always listed like the others, and an empty filtered folder only says it is empty.
- Next: a Hidden Items option, off by default, that lists hidden and dot files faded when on; under
  an empty filter result, two quiet actions: Search below (app.scope.024) and Clear filter. Check
  that Refresh and Pin read in the text color, the Arc kept for the chosen row only.
- Done when: hidden items follow the option in every mode and archive listings, and an empty
  filter result offers both ways out.
- Related: app.scope.024, app.scope.028

### app.scope.039 — Step through files from every reader

- Evidence: `ViewerWindow` exposes `scope.previousFile` and `scope.nextFile` in the lens.
  `navigate` normally walks its cached siblings and wraps at either end. A linked Explorer
  walks visible file rows, uses the pending file as its cursor, and reveals the selected row.
  The ordinary folder route uses the displayed file as its cursor. The image reader has its own
  image-only buttons and arrow keys. Its footer derives a rank from the window's sibling list,
  which can include files those buttons skip. Other readers have their own page, slide, sheet,
  scroll or playback keys. The window already queues an open and can retain the outgoing view
  until the replacement is presentable.
- Next: resolve a single file sequence for each active document cell, use it for command
  availability and the reading line, then make queued file steps supersede earlier requests in
  that cell. Use the interaction and acceptance cases below.
- Done when: the pointer, keyboard, lens and MCP use the same order and availability in a mixed
  directory, including while opening a slow file. There are focused cases for the sequence and
  request lifecycle and a native journey covering the visible behavior.
- Related: app.scope.004, app.scope.028, app.scope.033, app.scope.viewers.003,
  app.scope.viewers.004, app.scope.viewers.021

#### What has to change

| Surface | Change |
| --- | --- |
| Document window | Resolve exactly one file sequence and cursor per active document cell. Expose the logical destination, the ordinal, the count and whether each direction has a neighbor. Use the pending destination as the cursor during repeated steps. |
| Explorer and links | Share the visible-file projection between a linked content cell and an Explorer that opens a reader in place. Keep the order, filter and row identity when a reader replaces its Explorer. Retain the scope of recursive results and the logical archive-member identity. |
| Reading line and commands | Give every document reader the same file-step affordance and command state. Distinguish its ordinal from format-specific page, frame, slide and sheet counts. Derive the image sequence indicator from the image sequence when the image-only controls display one. |
| File-open lifecycle | Keep the latest requested destination per cell, cancel superseded work where supported and discard its completion everywhere. Commit the file, its viewer and reading state together when it can be shown. |

#### Which files the commands walk

| How the file was opened | Sequence |
| --- | --- |
| From a linked Explorer | The visible file rows in the linked Explorer's sort and filter order. The file opens into the same content cell and the Explorer reveals its row without taking focus. |
| From an Explorer that becomes the reader | The ordered file rows of the listing the reader left. Closing the reader returns to that listing at the last displayed member. Open archive members with the original Explorer route and keep their identity inside the archive, even when opening creates a temporary file. |
| Directly from disk, including Open and drag and drop | The existing folder order. The current same-kind preference filters this sequence when enabled. Enumerate off the UI thread and reuse the folder list while it is current. |

Directories are excluded. Home, a vacant cell, an active comparison and a sequence with fewer
than two files have both directions disabled. The first and last file stop at the respective
end. This changes the current wraparound of the general file commands. The separate image
stepping and media continuation policies retain their own behavior and commands.

Use the linked Explorer's latest published order for each new step. If a changed filter removes
the cursor, disable both directions until the displayed file is visible again or the reader
chooses a new starting file in the Explorer. Apply later sorts and filters to subsequent steps.
An open request retains its logical target if its row moves. If the file disappears between
enumeration and opening, show the missing-file outcome for that target and keep the sequence
position from which the reader can proceed. Refresh the list before the next independent browse.

#### Where the reader sees it

Place one compact group in the active cell's existing reading line, near the file name. A group
such as `‹  3 / 12  ›` means file 3 of 12. The accessible names are **Previous File** and **Next
File**, and the count is described as “File 3 of 12”. The French buttons are **Fichier
précédent** and **Fichier suivant**. Tooltips include the current binding. On narrow cells,
the ordinal yields before either button. At an endpoint the unavailable button is disabled.
The group follows the reading line's usual visibility in fullscreen and during playback.

Proposed defaults are `F8` for next and `Shift F8` for previous, following the direction of the
`F7` difference shortcut. Verify native Windows and Linux routing before fixing the defaults.
Reuse `scope.previousFile` and `scope.nextFile` from the pointer, shortcut, lens and MCP. These
routes use the same active cell and availability rules. Keep keyboard focus in the content cell
after a step. An active text entry, modal dialog or lens gets its existing key handling. Plain
arrows remain available to the viewer. `Ctrl Page Up` and `Ctrl Page Down` step inside a
document, `Alt` with an arrow retains its history or pane action, and `Ctrl Tab` switches scenes.

#### Opening, cancellation and history

Reuse the queued file open and staged viewer swap. Each cell owns an increasing request identity
and its latest desired file. On `Next`, `Next`, `Previous` during a slow open, compute every step
from the last requested member so the result is the file one step from the starting member.
Signal cancellation on the outgoing request and use the request identity to reject late
classification, rendering, errors and callbacks from a retired view. Changing the active cell
does not move or publish the request in another cell. Closing a scene retires its requests.

Keep the outgoing content and file name paired while the loading indicator names the pending
file. Commit the new name, count, viewer and Explorer selection as one visible transition.
Only a committed document changes the recent-file entry and resume position. Returning to a
committed file restores its saved position. When the latest request fails, present the normal
localized reason on that file and keep previous and next available for any valid neighbors.

#### Verification

1. Check the same paths and enabled state from buttons, the registered shortcut, lens and MCP.
   Cover a mixed folder, only one file, same-kind filtering, both endpoints, recursive results,
   archive members, a linked filter change and two independent cells.
2. Run a native journey through PDF, DOCX, XLSX, PPTX, image and video. Walk in both directions,
   verify the linked selection and the return to the in-place Explorer, and exercise page,
   slide, sheet, image and seek keys in their readers. Check Tab focus, accessible button names,
   fullscreen controls and the narrow reading line.
3. Delay and fail an open, issue repeated steps, then close or switch cells while a request is
   active. Assert the final file, the displayed error when applicable, and the absence of
   stale views, stale errors and skipped files in recents. Measure cold and warm time from
   command to first presentable content by format before considering prefetch.

