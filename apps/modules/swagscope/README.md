# Swag Scope

## Inspect performance traces

Swag Scope opens Chrome Trace Event JSON and native Perfetto captures. For the native format,
install Perfetto Trace Processor or set `SWAG_SCOPE_TRACE_PROCESSOR` to its executable path.

A Chrome counter event (`ph: "C"`) can record several numeric fields in `args`. Scope draws a
track per field and reads the optional `unit` or per-field `args.units` when supplied. Explicit
`linear` and `step` interpolation connect samples within a series. A `null` value breaks the
line. Perfetto counter tracks use the recorded units and display individual samples.

Hover for the exact value and timestamp. Drag on the time ruler to read the recorded minimum and
maximum in each expanded counter track. Collapse a track to give it the same height as a slice
track. `scope.trace.listCounterSeries` lists the tracks and
`scope.trace.getCounterRange track: INDEX` returns the minimum, maximum and sample count for
the measured range or visible interval. Pass both `startUs:` and `endUs:` to query an
explicit range. Both endpoints include samples at that time.

Select an event or flow marker to see its upstream and downstream dependencies. Arrows connect
visible endpoints. Click a linked event in the inspector to reveal its track and jump to it at
the current zoom. The inspector indicates when an endpoint is missing from the capture.

Chrome Trace Event links come from scoped `s`, `t` and `f` records or explicit
`bind_id`, `flow_in` and `flow_out` on timed events. Native Perfetto links use the Trace
Processor flow table. Run `scope.trace.getDependencies` for the selected event and
`scope.trace.followDependency link: INDEX` to follow one of its links.

## Online movie posters and music covers

Folder exploration asks TMDB first for a film's poster, synopsis and rating. If TMDB has no exact
match, Apple is consulted, then Wikipedia and Wikidata supply an article and available credits.
TMDB uses a personal read access token in `%APPDATA%\Swag\scope\tmdb.token`, or the
`SWAG_SCOPE_TMDB_TOKEN` environment variable. A v3 API key in `tmdb.key` or
`SWAG_SCOPE_TMDB_KEY` is also supported when no token is present. Neither credential is shipped
with the application. Open **General Options** from the lens (`Ctrl+Space`) to edit the saved
credentials and to turn movie or music lookups on or off. Saved credentials live only in the
user's local Swag Scope configuration. Without one, the Apple and Wikipedia fallbacks still work.
Album information and artwork come from local file tags and nearby `cover.jpg`, `folder.jpg` or
their PNG variants first, then MusicBrainz and Cover Art Archive. Music lookup needs no account.
Two lens entries of the explored folder turn either online lookup off. Film filenames and music
tags are sent to those services to find a match; only an unambiguous title and year are taken.
An album cover found locally appears before any network request completes. A film that can be
looked up shows its poster first; Scope decodes a frame of the film when no poster is found. An
album without artwork keeps a neutral sleeve. Cached results expire after 120 days; refreshing an
unchanged folder reuses its previews. Wikipedia text is available under CC BY-SA; individual
images have their own licenses, which can be checked from the linked source article.
Folders containing album tracks appear as albums in their parent gallery; opening one shows its
track page, while the Play shortcut starts its first track.

The TMDB mark in About is the unmodified [approved TMDB logo](https://www.themoviedb.org/about/logos-attribution)
from TMDB's own asset host. TMDB data and images are attributed in About and in each film's
information sheet.

## Explore folders and archives

Opening a folder, or choosing Explore Folder (`Ctrl+E`), shows one header line in the cell: its
Tree, Folder and File icons, the breadcrumb, a search glyph, the pane menu and, in a split view, a close button.
A divider separates these three modes from the path. Below 440 pixels, or when the path
needs more room, the active mode opens a menu with all three choices.
The pane menu offers Back, Forward and Parent Folder. The View button in the footer opens a sheet with the view mode,
sort order, filter by type, search options, and, depending on the mode, Extract All for an archive,
Organization, Framing, Artwork and Captions for thumbnails, the Columns of Details, and Refresh.
ZIP files use the same navigation.
Click the breadcrumb or press Ctrl+L to edit the location. Enter opens the
typed path and Escape restores the breadcrumbs. A missing location leaves the field open for
correction. The house at the start of the path lists hidden ancestors, then **Select Folder…**
and **Places** in all three views. The picker starts at the current folder, or the folder
containing the file or archive. Below the separator, switch between tree and flat views or
reveal the file in the system file manager, and copy the location. Use the pane menu for
**Left Panel**.
Right-click a breadcrumb, row or thumbnail to copy its path or use the system file
manager. For entries inside an archive, the menu copies their archive path and can reveal the
archive on disk.
Every tile has the same size and the grid fills the page: a mixed folder shows each file on a
tile a little wider than tall, a folder of films its posters upright, with the name and one mono
line of facts under each. The search glyph, a slash or Ctrl+F opens the filename field in place on the header line. The
filter stays in effect when the field closes, as a chip, after navigating, and after opening a
file and returning to the explorer; pressing its chip or clearing the field restores all files.
A single foot line under the listing gives the item count, the selection and, while filtering, how
many items pass ("N of M items"); with several files chosen it offers Open and Compare.
The item chosen is ringed in Arc and described in the information sheet (`I`). An archive offers
Extract All… on its title line and Extract… in the sheet: the files go into a folder the reader
chooses, a file already there is kept, and a toast says how it went. Double-click or press Enter to open an item; closing its viewer returns to the
explorer with the selection, display mode and filename filter preserved. Opening an ordinary file directly still
opens its viewer without requiring exploration. The lens lists recent files, neighboring files
and recently viewed folders. Alt+Left/Right navigate history, Alt+Up or Backspace goes up, and
F5 refreshes the location.

In a grid, click an empty cell or move to it with Alt and an arrow key. A vacant cell of a tiled
scene shows a short sentence above Open File… and Explore Folder. Side-by-side and stacked scenes
accept three views, and the 3 Columns layout always keeps three cells (Ctrl+Alt+1), whatever the
number of views. The Explorer Setups group of the Layout menu and lens holds two actions that set the
layout, the cells and the Explorer links in one go from a lone file: Explorer and File (Side by
Side) and Explorer, Explorer and File (3 Columns). With Link Explorer to Content, a file chosen in an explorer opens in the next
cell, and a folder selected in an explorer navigates a following explorer, so an explorer, a second
explorer and a viewer can chain. Ctrl+O opens a file
there and Ctrl+E opens a folder. Dropping one file into the cell also opens it in place.
Ctrl+W leaves an empty cell or closes the selected document. Closing down to one document
returns it to the full window. Drag a row or column divider to resize its cells, or
double-click it to give that axis equal space again. The lens also offers **Equalize Grid
Cells** for both axes and **Swap View** actions for neighboring cells. Ctrl+Alt and an arrow
key swaps a view with its neighbor or moves it into a free cell. F6 maximizes the selected
view and Esc returns to the grid. Text and Code use Ctrl+Shift+W to wrap long lines.

Initial enumeration, metadata, archive extraction and thumbnail decoding run asynchronously.
Changing the sort reorders the current listing and keeps its preview cache. Lists and thumbnail
grids render only their visible rows. Background jobs produce previews through the viewer
registry. Image, Video, Comic, PDF, Sound and 3D models supply decoded content previews.
Model thumbnails use the reader's initial framing and Prism's studio lighting and material shading.

The 3D viewer opens with the scene lights and a photographic HDR sky for ambient light and
reflections. New views start with Prism's High preset. The model's renderer options expose
the tone mapper and local exposure strength. Resetting a view restores Prism's defaults.
In **Lighting**, choose **Load HDR Sky...** to use an equirectangular Radiance HDR, RGBE or OpenEXR
panorama. It also lights the models opened later, until **Use Built-in HDR Sky** restores the
default. Switching **Sky** off removes both the background and its light.
For models without lights or an embedded environment, a concentrated bright region above
the horizon can cast shadows. Prism subtracts that light from the panorama and rotates
it with the sky. A diffuse sky continues to light the scene as a whole.
The bundled [Kiara 1 Dawn](https://polyhaven.com/a/kiara_1_dawn) panorama is
distributed by Poly Haven under [CC0](https://creativecommons.org/publicdomain/zero/1.0/).

OpenDocument drawings and presentations can show their first page with authored shapes and text.
MP3 and FLAC use local cover art when available and otherwise try a waveform. Textual previews
use a bounded source sample. Other formats show a card with file facts. Thumbnail work does not
play media or persist reader preferences.
Obsolete requests are cancelled, and at most 128 thumbnails are retained in the renderer. A
decoder failure leaves the file's type icon available for opening it normally. Visible previews
are restored automatically after a graphics device reset.

### Unreal Engine previews

Swag Scope opens editor Unreal packages directly in the Prism model viewer. Keep the pack's
`Content` directory and its original subdirectories together.

- Open a `.umap` to see the static meshes placed in the map. Scope also reads static mesh
  components in the matching `__ExternalActors__` directory when present. Saved streaming
  sublevels and Level Instance actors are placed at their authored transforms in the editor
  preview, including Level Instance actors stored in external actor packages.
- The map reader also places Landscape heightmap patches, serialized instanced meshes including
  foliage, decal projections and water surfaces. Bounded water uses horizontal static planes from
  water Blueprints and planes with a translucent water material. An Unreal Water Body Ocean supplies
  a camera-centered ocean at its elevation.
- Landscape paint uses the saved weightmap channels and up to four material layers per tile.
  When the weightmaps need an unavailable decoder, the map reader can use the authored dominant
  layer IDs from editor collision data. The import report identifies this approximation.
- Open a static-mesh or supported skeletal-mesh `.uasset` to inspect it on its own.
- Open a `.uproject` to see its sole map or, for a project with no map, see its static meshes
  arranged side by side. For a project with several maps, open the desired `.umap` file.

The model viewer opens maps in the free camera. Select a perspective or orthographic camera in the
camera controls to use its authored placement and field of view or orthographic size.

The reader handles RawMesh source geometry in UE4.20 assets, versioned UE4.25 through UE4.27 editor
packages, and tested UE5 editor package layouts. It handles unused edge slots in legacy mesh
descriptions. Scope assigns materials by mesh
slot, applies placed component overrides and follows inherited material parameters and static switches.
It reads local texture source pixels and evaluates supported graph
operations, including color curves, arithmetic, contrast and normal flattening, for Prism’s base
color, normal, metallic, roughness, occlusion, emission and opacity inputs. Large meshes and
textures stay in their packages: Prism reads and cooks them from there when the view needs them,
with no intermediate file. The information bar reports unresolved references
and materials that required approximation. An approximated material retains the inputs the reader
can translate and uses representative values where it cannot preserve the original graph.
The `scope.model.unreal.report` command lists the affected assets and the reason available for
each missing dependency, source geometry substitution, or material approximation.

If an editor mesh description uses an unsupported format, Scope can recover geometry from a
single original FBX kept beside the mesh package. The filename and checksum must match Unreal's
recorded import data. Scope keeps the Unreal material slots and component assignments, and reports
the source geometry as a substitution. It may differ from the rebuilt mesh in Unreal.
Scope can also preview saved collision boxes, spheres and indexed convex shapes when editor
geometry and the original FBX are unavailable. The report names the cause and the fallback.

Supported UE5 skeletal packages open in their reference pose using the saved editor model.
Placed Skeletal Mesh components keep their authored placement and material assignments.
The preview displays this pose throughout the scene.

When a placed static mesh component omits its mesh, Scope can recover it from the matching
Blueprint component template, along with omitted placement and material settings.
Placed attachments and explicit overrides take precedence.

Scope reads directional, point, spot and rectangle lights, including Blueprint component defaults
and visibility. It maps skylight intensity, height fog and unbound exposure settings to Prism.
When the map supplies a skylight and a sun, the daylight panorama follows the imported sun
direction and uses serialized sky colors where available. The heightmap path uses the landscape's
base material when available. If a supported UE5 landscape stores editor collision heights,
those heights can supply a preview when the texture payload uses an unsupported format. The
import report identifies each terrain patch recovered this way. Scope also reads built lighting
atlases and reflection captures from supported UE4.26 static lighting packages. Coverage remains
limited for terrain holes, runtime vegetation, water splines, custom shaders, Blueprint execution
and cooked packages.

The reader resolves `/Game/` under the project's `Content`, including for maps opened inside a
plugin. Named plugin mounts use the `Content` beside each `.uplugin` descriptor under the project's
`Plugins` directory, including nested groups such as `GameFeatures`. On Windows, Scope looks for
the project's numbered Unreal installation under `Epic Games` in Program Files and the user
profile. It requires a single project descriptor and a matching major and minor version in
`Engine/Build/Build.version`. Set `SWAGSCOPE_UNREAL_ENGINE_CONTENT` to an `Engine/Content`
directory to override discovery or use another installation. When the original package is
absent, Scope can show a generic cube, plane, sphere or
template floor at the authored placement. The information bar counts these substitutions separately from
unresolved mesh references.

Uncompressed and LZ4 UE5 editor payloads work with the Swag Scope executable alone. For Oodle
payloads, Scope calls a native Oodle-compatible library in the same process. A build distributed
with a compatible decoder can put `oo2core_9_win64.dll` or `liboo2corelinux64.so.9` beside Scope.
`SWAGSCOPE_OODLE_LIBRARY` can provide the path to an existing compatible library. Scope reports
when a package needs the decoder and the library is absent.

## Search indexed files

Use the Lens or command interface to run `scope.files.index root: FOLDER`.
Indexing runs in the background. Read `scope.files.indexStatus` to see the
current root, progress state and unreadable directory count. Once the index is
ready, `scope.files.search text: NAME` returns the total number of matching
names and up to 200 paths. The optional `limit:` accepts up to 1000 paths.

A query can combine these terms, in the Lens as in `text:`:

| Query | Finds |
|---|---|
| `bistro .glb` | names answering both terms, in any order; a folder above can answer one of them |
| `bistro .glb\|.gltf` | either extension |
| `bistro !night` | names without `night` |
| `"red chair"` | the exact phrase |
| `*.glb`, `chair?.png` | whole names matching the pattern |
| `textures/ .png` | PNG files below a matching folder |

The index is saved in Scope's application data unless the location's mount
forbids persistent records. Opening a saved index serves its snapshot while
Scope checks the volume journal. It applies the recorded name changes to the index, and
rebuilds the index in the background when they cannot be applied or the journal is unavailable.
On Windows, an accessible NTFS volume root can use bulk name enumeration.
This requires existing volume access and may omit additional hard-link names.
Other locations use parallel directory reads. Disk Usage attempts NTFS volume
records with parallel metadata queries and hard-link enumeration. If volume
access fails, it uses the directory scan. Inaccessible entries are omitted
and their parent folders are counted as unreadable. The completed status
identifies the method used. Use
`scope.files.index root: FOLDER refresh: true` to force a rebuild. Disk Usage
shares these snapshots and labels saved results until Refresh Scan verifies
them. A refresh also replaces the saved snapshot when all directories could
be read.

When Windows denies access to a local NTFS volume, a notice above the Lens results offers
**Restart as Administrator**. Accept the Windows prompt to reopen the session and use
the volume index. The old window stays open until the replacement finishes startup.
The elevated instance holds its file index in memory.

## Analyze disk usage

In Explorer, use **Analyze Space in This Folder** from the folder's context menu or the lens.
**Analyze Disk Space…** in the lens opens a volume picker. To analyze one or more paths
directly, use `swagscope --location-viewer=diskusage FOLDER [FOLDER ...]` or the command
`scope.location.openDiskusage paths: FOLDER [FOLDER ...]`.

The viewer scans in the background and publishes results as directories finish. Pause, resume,
stop and refresh act on the scan. The disk reads, aggregation, result sorting and report writes
run on a low-priority worker dedicated to the viewer. The visible results stay available
while it builds the next projection. The directory tree, file types and space map share the
selection. The results can show logical or allocated bytes, the largest files, or groups of
duplicates found on demand. When the NTFS change journal can be read, a completed scan follows
later changes and updates its results. A stopped scan keeps its partial results. The report exports
to CSV
or JSON. Explorer returns to its prior layout and selection when the analysis began in that cell.

A location viewer registers a `Viewer.LocationPlugin` beside the file plugins in the integrated
registry. Its descriptor supplies its names, glyph and factory. The host generates its open and
selection commands and passes the chosen absolute directories to the factory. The view owns its
results and exposes any refresh and retirement callbacks, plus its own commands. Location
viewers use the same scene cells and are discovered from their descriptors.

## Integrated viewer registry

`src/viewerpluginregistry.swg` is the only registry, and it holds no format knowledge: an ordered
list of descriptors, each returned by the viewer that implements it. A descriptor binds a stable
key, a display name, a glyph, a smoke fixture, and a set of lowercase extensions or exact file names
to one creation callback. Image, video, sound and scene selectors are derived from their modules'
decoder registries, so their application coverage cannot drift behind the formats the modules expose.
There is no runtime index, dynamic library, exported entry point, or versioned ABI yet.

A file is classified in three passes: its name, then its content, then the fallbacks. Several
viewers may claim the same extension, so the selector lists format-specific viewers first, then the
viewers that recognized the file from its own bytes, then `Basic text` when the file reads as text
and nothing that claimed it reads as something else, and finally the `Binary` and `Hexadecimal`
fallbacks, each beside the glyph its viewer owns. Changing the selector reuses a view already
opened for the current file or creates it on demand; it does not reopen the window. A video or a
sound that was playing pauses when another viewer takes its place, and is still paused when the
reader comes back to it.

The title button beside Information opens every viewer offered for the current file. Its first
entry is marked Default, set apart from the alternatives, and clears the current file's temporary
alternative.
An Arc frame and fill mark the button while an alternative is in use. The button remains available when
the Archive alternative is exploring an EPUB, CBZ or other packaged file, so the original reader
can be restored from that folder page.

The content pass is what a name cannot answer. A descriptor may carry a probe, and the host reads
the first four kilobytes of the file once and shows the same bytes to every one of them, so an
extensionless note, a log named `.dat`, a UTF-16 export, a renamed PDF, font, MIDI file, ZIP
container or HTML page all reach the viewer that can open them. A probe sees whether an earlier
viewer already claimed the file, which is how a signature states a fact while a last-resort reader
declines what a format viewer took.

The first choice is the default. An alternative is remembered only for that exact file in the
current window session, including when returning to it or reloading it. Other files use their
default viewer. Choosing Default removes the temporary exception. Viewer overrides are never
saved, and old type-wide associations are ignored when reading application state.

Basic text is available for a readable text file no other viewer answers for, for the text formats
it owns by name, and for every format whose descriptor declares that its bytes are text: Markdown,
HTML, source code, tables and subtitles are documents and are also files a reader may want to read
raw, so they offer the rendered document first and its source right after it. It never offers
itself for a document another viewer claims as binary: a PDF, an office file and a font all open
with enough printable bytes to pass a content probe, and offering to read one as a page of text
says something untrue about the file. It loads small UTF-8 segments
on demand and stays about two viewports ahead, so a large source file does not need to fit in
memory before its first screen appears. Its options wrap long lines, choose the
encoding, and number the lines, counted in the units of the file's encoding across the whole file;
the numbering follows the reader to the next file.
Binary content directs the reader to the hexadecimal alternative instead of guessing an encoding.

Subtle dividers separate grid cells below the title bar. A short vertical mark in the header
identifies the active pane. The cross on the right of a cell's header removes that pane and
reduces the layout when the remaining panes fit. Ctrl+W closes the active document,
keeping a linked reader available for the next selection. The header shows the file name or Explorer path. Hover the viewer icon
to read its name, or click it to choose another viewer. When the icon moves into the pane
menu, the file glyph returns beside the name. Each scene has its own tab.

The reading line keeps the current position, dimensions or count relevant to the viewer.
It drops trailing fields as space runs out and restores them as the pane grows. Open
Information for file size and technical details. In the 3D viewer, the renderer’s Overlay
options enable frame times, memory usage, resolution and the preparation log.

## Shipped viewers

The caption places Outline, View As, Information, Full Screen and Appearance in that order,
showing the actions each viewer offers. Appearance opens an option sheet for the theme and
language. Match Document is the default for new profiles. It matches the app to an authored
page background, the selected Markdown reading preset or the paper of a PDF or workbook grid,
and follows the system when the document has no appearance preference. Dark, Light and System
are also available.

- `Code` streams source with syntax coloring for Swag, C-family languages, JavaScript and
  TypeScript, Go, Rust, Python, shell languages, structured data, shaders, build files, and the
  other extensions and common exact file names declared by the registry. An otherwise unregistered
  script with a shebang is recognized from its first line. Swag vocabulary follows the compiler's
  current keywords, intrinsics, directives, and modifiers. A gutter numbers the lines of the whole
  file, including a window streamed from deep inside a long one. A background pass counts the
  lines of the whole file and how they end for the information sheet. HTML keeps its rendered viewer first
  and offers Code as the source alternative. Its zoom uses the same percentage
  menu and keyboard gestures as the other text readers. Code reads in a centered column of at most
  900 pixels, and Basic text as prose: a 680-pixel column of the body face at 16 on a 29 pitch.
- `Markdown` adapts the reusable GUI `Markdown.View`. It supports headings, prose, GFM alerts,
  nested lists and tasks, fenced code, aligned tables, metadata, footnotes, references, a table of
  contents, inline formatting, and native mathematical layout. Reader themes and reading widths
  are selectable, and the two of them that set their own reading measure justify their body
  column. Text selects across blocks with the pointer or Ctrl+A and copies with Ctrl+C, as plain
  text: inline formatting resolves to the words it decorated, a table to tabs and lines, and a
  formula to its mathematical source. Rendering is offline and executes no embedded HTML or
  script. Reading width and appearance are the options of the viewer; zoom is a clickable
  percentage on the line of readings. When the window leaves room, the left margin lists the
  headings of the first two levels, the one being read on an Arc rule, and a thin Arc thread along
  the top edge grows with the share of the document already read.
  GitHub, Newsprint, Night, Pixyll, and Whitey follow their Typora typography, including heading
  weights, italics, line boxes, collapsing block margins, and heading rules. Fonts resolve from
  installed system families with the theme's fallback order; missing optional fonts are never
  downloaded or installed.
- `HTML` adapts the reusable GUI `HtmlView`. It streams document blocks into a centered page,
  keeps links explicit, follows the active palette, and applies the supported CSS subset. Head,
  script, style, template, and embedded-document content never executes. Default document text
  size follows the common zoom control. The hosted page keeps a reading inset at narrow widths,
  including beside the outline; authored CSS margins remain inside that inset.
- `PDF` displays pages progressively as they enter the viewport, with text selection, shared
  document search and zoom. The optional outline opens to the document’s bookmarks, or to page
  thumbnails when it has none. Choose **Pages** to browse the thumbnails with the wheel and click
  one to read that page. The grid adapts to the width of the pane. Supported Standard security
  handlers include RC4, AES-128 and AES-256. A password-protected document asks for its user
  password. Cancel leaves it locked with an **Open Protected PDF** action to try again.
  Bounded isolated transparency groups are composited before page painting. Supported axial and
  radial shadings retain soft masks, and JBIG2 Huffman text regions can use shared and local
  symbol dictionaries. Annotation appearances are
  painted, and the information sheet inventories annotations, form fields and values, attachments, layers,
  signature fields and restrictions. Attachments and page images can be extracted, a region can
  be copied as a picture, and a presentation mode and link history are available. Embedded actions
  and scripts are ignored rather than executed.
- `EPUB` reads the package manifest and spine, presents XHTML chapters in their declared order,
  keeps local CSS and images available, and offers a filterable EPUB 2/3 table of contents,
  EPUB 3 landmarks, previous/next chapter navigation and text zoom. Contents entries and local
  chapter links follow their fragment destinations and keep the chapter counter in sync. Marked
  footnote and endnote references can open their local note page; Back/Forward returns to the
  reference position. Books without authored contents fall back to their spine order. The book is
  extracted to a bounded in-memory folder while it is open. Script and remote resources do not
  execute or load. A Flow or Paged layout can be chosen for reflowable chapters; fixed-layout
  pages use their authored viewport and a mixed spine returns to Flow for reflowable chapters.
  Book and chapter search, a session bookmark, same-book reading-position resume and authored
  Media Overlay audio are available. Declared narration tracks are extracted on first playback.
  Print-page labels are listed in the outline. Two-page spreads, visual cue tracking and following
  the current print page remain planned.
  The lens also selects compact (520 px), comfortable (680 px) and wide (900 px) default
  reading columns. Zoom and column changes retain the visible text passage instead of its old
  pixel scroll position; authored CSS keeps priority. These choices last for the open book.
  Back/Forward in the lens, or `Alt+Left` / `Alt+Right` while reading, returns through chapter
  and fragment visits at the previous text passage. History keeps up to 128 visits in each
  direction for the open book; a new destination clears the forward branch.
- `Comic book` reads image members of CBZ archives in natural filename order, including nested
  folders, and offers previous/next page navigation and a direct page jump. It reads
  `ComicInfo.xml`, honors or toggles right-to-left manga order, resumes the page and direction
  for the same archive revision, and supplies the Explorer thumbnail. CBR, spreads and continuous
  scroll are not offered. Other archive members remain available in the Archive alternative.
- `Word document` reads `.docx`, `.docm`, `.dotx` and `.dotm`; VBA stays inert. It shows paragraphs, numbered and bulleted lists, nested tables, grid-spanned
  cells, vertical merges, bounded inline raster, WMF and EMF pictures, and default header/footer text. Paragraph
  and character styles inherit document defaults, named parent styles and basic theme fonts/colors;
  direct formatting can override them. Font sizes, emphasis, highlights, spacing and indents are
  retained, and styled headings populate the filterable outline. Referenced footnotes and endnotes
  open from their markers and link back to every reference; classic comments open from inline
  references and return to their text ranges. Internal bookmarks and safe HTTP(S)/mailto links
  navigate, while unsafe or missing links show a notice. Authored colors use paper contrast;
  unavailable fonts use the GUI's fallback. Broken optional parts keep prose readable with a
  simplification notice; unsupported pictures are named and external image relationships are not
  loaded. Per-section page geometry is kept, and first, even and default headers and footers
  are rendered on each page. Odd and even section starts insert an intervening page when needed.
  Long footnotes can continue at measured line boundaries, with body
  blocks reflowed to keep note references and text in reading order. A continuation can share a page
  with the body after an authored break when the page geometry matches. Supported continuation
  captions appear before the continued text. Tracked changes show their
  markup or their accepted projection, with next and previous change navigation, and comments
  return to their authored ranges. Equations keep their fractions, scripts, radicals, matrices and
  operators, and a notice says when some are simplified. Text boxes, shapes, groups,
  charts and wrapped pictures are drawn at their place; commented text is tinted and replies follow
  their comment. Multi-column sections, SmartArt and revisions inside headers, footnotes and comments
  are not reproduced.
- `OpenDocument Text` reads ODT paragraphs, styled headings, nested lists, tables and
  bounded embedded raster pictures. Common and automatic styles preserve inherited typography,
  relative sizes, spacing, indents and paper colors; headings populate the filterable outline.
  Bookmarks and internal links stay within the document. Repeated table cells/rows retain their
  reading order. Footnotes, endnotes and comments link to their place in the text and back.
  A long text shows its first pages while the rest is read.
  Tracked changes show their markup or their accepted projection, with next and previous change
  navigation. Unsupported pictures and embedded objects are labelled. External resources and
  macros never load or execute. Master-page columns, column and
  soft page breaks, text sections with balanced columns, anchored frames (wrapped, run-through
  or inline) and math formulas are laid out. Repeated headers and footers and complex table layout
  are not reproduced; encrypted
  packages report that a password is required. Archive remains available as an alternative.
- `Rich text document` reads RTF paragraphs, common character styles, alignment, Unicode escapes,
  tabs, named styles, list numbering and tables with merged and nested cells. Sheets keep
  their page geometry, headers and footers. Notes, comments, fields and tracked changes are shown,
  and the words of drawn boxes are read in place. Bounded embedded PNG and JPEG pictures appear
  inline; modern pictures
  and their compatibility fallbacks are shown once. Unsupported pictures and embedded objects are
  labelled. Bounded font/color tables preserve faces, sizes, foreground colors, highlights and
  paragraph spacing/indents. Simplified styles and unsupported font code pages are reported.
  Windows, DOS, Mac and East Asian double-byte code pages are read, including a font-local one, as
  are
  the Symbol and Wingdings fonts. Text columns are shown as one; frames, drawn shapes and EMF/WMF
  pictures are not reproduced.
- `Workbook` reads `.xlsx`, `.xlsm`, `.xltx` and `.xltm`; VBA stays inert. It opens the saved active sheet first. In large workbooks it reads bounded source
  ranges for charts, sparklines and validation lists. Other sheets load in full when selected or
  searched. Arrows,
  Ctrl+Page Up/Down and the filterable outline switch sheets in workbook order. Hidden and
  very-hidden sheets require the explicit Show Hidden Sheets command. It presents shared or inline text, numbers,
  booleans and cached formula values at their row and column coordinates, with visible headings.
  Formulas without cached values show their expression or an explicit unavailable-result label.
  Common number formats preserve currency, grouping, percentages, decimal precision, dates and
  elapsed time, including the 1900 and 1904 date systems. Unsupported formats retain the stored
  value with a visible limitation notice. The native grid retains authored widths/heights,
  sparse addresses and disjoint merged cells, with selection and copy. Hidden rows/columns
  require an explicit reveal; a text mode reflows the same values. Undefined widths fit ordinary
  labels, while authored widths take precedence. Only visible rows are painted, including
  million-row gaps. Direct/base cell styles retain sizes, emphasis, theme/indexed colors, solid
  fills, common borders, alignment, wrapping and Normal-font indents; faces use available sans/mono
  substitutes. Unsupported visual effects are labelled simplified, and numeric overflow uses hashes
  while selection and copy retain the value. Saved cells without a direct style inherit the
  row's custom format, then the column default; explicit cell styles, including Normal, win.
  Blank regions are painted from those row and column defaults. The reading grid is capped at 512
  columns.
  Frozen panes, the autofilter and its picker, bar, line, area, pie, scatter, stacked, 3D and
  combined charts, drawings, shapes and pictures, conditional formats with data bars and icon
  sets, sparklines, pivot tables, data validation, cell notes, cell search and printing are
  supported. Shapes keep their preset or custom outline, dashes, line heads, picture and pattern
  fills; pictures keep their crop, frame and opacity. WMF and EMF pictures are drawn. Connectors and nested groups keep their place,
  flips and rotation. The sheet's details count the drawings that are not shown and state when some are
  simplified, and a chart names the trendlines and error bars it leaves out. Print preview and PDF output use one saved rectangular print area and repeat up to
  39 saved title rows. Supported paper sizes, orientations and four page margins apply to the print
  grid, which uses uniform cells. Disjoint areas use the whole visible sheet. Formulas
  are not calculated, and formula search is not reproduced.
- `OpenDocument Spreadsheet` opens ODS in the same native grid, sheet outline and text mode.
  Saved display strings retain the producer's number/date formatting; when only a typed value is
  present, its number style is translated, and an unsupported style shows the stored value with a
  limitation notice. Cached formula
  results remain readable, and formulas without a saved result show their expression. Common
  inherited cell styles, solid fills, borders, alignment, wrapping, column widths, row heights,
  disjoint merges and saved visibility survive. Row/column default cell styles apply before direct
  cell styles. Empty repeated tails stay sparse; populated content is capped at 100,000 cells,
  512 columns and one million row addresses. The grid shares its selection, copy, navigation and
  explicit hidden-range reveal with XLSX. Formulas and external links never run. Column, bar, line,
  area, pie, ring and scatter charts, combinations, secondary axes and labels,
  number styles in seven languages, pictures, text boxes and common shapes, frozen and free splits
  and cell annotations (kept as searchable notes) are supported. Conditional formats, data bars, icon
  sets, sparklines and validation lists show as in XLSX, from saved values; a rule outside that set
  marks the sheet simplified. Database ranges, stored filter criteria and exact font metrics are not
  reproduced.
- `OpenDocument Presentation` reads ODP through the same fitted canvas, title outline, slide
  navigation and text mode. Authored page dimensions, common graphic/presentation/text style
  inheritance, basic master backgrounds/static shapes, positioned text boxes, rectangles and
  bounded raster pictures survive. Master placeholder samples and speaker notes stay out of the
  slide; hidden slides are labelled. The slide can hide master objects or its background.
  Unsupported transforms and drawings use an explicit simplified reading layout; unavailable
  images and embedded objects are named. Gradients, hatches, dashes, line markers and paths are
  drawn, and so are static tables, embedded charts, custom shapes, list labels and paragraph spacing.
  Animations, media, full master placeholder geometry and exact font reproduction are not supported. Macros,
  actions and external links never execute or fetch resources.
  Read Speaker Notes in the lens opens the slide's text notes separately, retaining emphasis
  in a theme-aware reading flow. Notes-page counters, thumbnails, dates and footers stay out.
  Shared search covers the whole deck, as in `Presentation`; the series and
  values of a chart are found in the text mode.
- `OpenDocument Drawing` opens `.odg` packages and `.fodg` flat XML pages in the fitted canvas.
  Positioned text frames, rectangles, whole and partial ellipses, lines, straight, curved and
  multi-segment connectors, polygons, open and curved paths, custom shapes with a saved path and
  embedded raster pictures retain their authored order and supported bounds. Shapes and lines can be
  rotated or sheared. Solid, gradient and hatched fills, solid and dashed
  strokes, line markers and fill or stroke opacity are drawn. Page names and screen-visible layers
  are retained. Children of a group keep their absolute bounds, and bounds or a transform on the
  group itself are ignored, as in LibreOffice Draw.
  Captions, measurements, 3D scenes, custom shapes without a saved path, bitmap page backgrounds,
  visible shadows, image opacity and filters, vector pictures and embedded objects use a simplified reading layout or omission marker.
  Macros and external resources remain inert.
- `Presentation` reads `.pptx`, `.ppsx` and `.pptm` as static slide decks. VBA stays inert; legacy
  `.ppt`/`.pps` presentations and `.pot`/`.potx`/`.potm` templates receive a format-specific
  unsupported notice. It fits one slide at a time at its authored aspect ratio. The first
  visible slide can appear while the rest of the deck is decoded. Text boxes, bounded
  raster pictures, solid, picture, pattern and gradient backgrounds, common shapes, connectors with their
  authored line ends, inherited bullets and numbering, turned text, groups,
  and static tables keep their supported positions and sizes. WMF and EMF pictures and the saved previews
  of embedded objects are drawn; the objects stay inert. Supported shapes and their text follow authored rotation
  and flips, including within groups. Title placeholders inherit layout/master bounds
  and basic theme colors and text sizes. Cached bar, column, line, area, scatter, pie and doughnut
  charts render with direct or theme colors, including stacked series and smoothed lines.
  Cached combo charts can plot clustered columns and a line group on separate value axes.
  Individual chart points can override saved label text, visibility, format and supported positions.
  The optional outline switches between searchable titles and a responsive slide gallery. Decks
  without titles open the gallery directly. The wheel browses thumbnails and a click selects a
  slide in the current reading mode. Arrows and Page Up/Down navigate slides, and the lens
  offers a theme-aware text reading mode. Unsupported geometry falls back to an explicitly labelled
  simplified layout.
  Read Speaker Notes in the lens opens the current slide's text notes
  with emphasis and the normal slide navigation; empty notes are stated explicitly. Notes are
  capped at 1 MiB per slide and share the deck's text budget. Notes-page thumbnails, counters,
  dates and footers stay out. Shared search covers the text of every slide, tables and chart
  labels included, in the current reading mode, so speaker notes are found while they are the text
  being read. A match opens its slide and is marked there. Words inside a picture and its
  description are not searched. Animation, unsupported chart families, advanced drawings, embedded
  media and exact font reproduction remain unsupported; actions and external relationships never
  run.
- `Table` reads CSV, TSV, and tabular `.tab` files into a virtual multi-column list. It detects
  comma, semicolon, tab, or pipe separators, understands quoted separators and embedded line
  breaks, keeps the first row as a fixed header, and participates in shared search. A click on a
  header sorts the rows by that column, quantities as numbers and words in natural order, with
  empty cells last; Shift and a click add a further sort column. Columns can be filtered, moved,
  hidden, frozen and resized, and the visible rows export to CSV, TSV or JSON Lines; columns of
  quantities are aligned on the right. Ctrl+C copies the selected
  rows with their complete values, tab-separated, ready to paste into a spreadsheet. The first
  row can be toggled between header and data, a type profile appears in the information sheet,
  Column Frequencies opens a sheet of its own, and Go to Row addresses a row directly. For files
  over 32 MiB, complete
  rows from the opening chunk can appear while the worker builds a sparse record index.
  Newly indexed rows become available in batches while the reader keeps its place. Visible row
  previews are decoded on a worker from the indexed revision. The source limit is 512 MiB.
  Basic Text remains available.
- `Image` maps encoded raster and SVG input read-only, so decoding does not first allocate a
  second file-sized heap buffer. Its selectors follow the registered decoders: among others BMP,
  DDS, EXR, GIF, ICO, JPEG, JPEG 2000, JPEG XL, JPEG XR, KTX2, PNG, PSD, QOI, TGA, TIFF and WebP
  from Pixel, HEIF and AVIF (`.heic`, `.heif`, `.hif`, `.avif`, `.avifs`) from Video, and camera RAW files
  (CR2, CR3, NEF, ARW, RAF, ORF, RW2, DNG and other vendor formats) through their embedded
  preview or a sensor decoder, plus Pixel's SVG parser. It plays GIF, APNG, WebP and AVIF
  animations and navigates TIFF pages, icon variants, PSD raster layers, texture subresources,
  and EXR parts within Pixel's supported subsets. A photograph stands upright as the EXIF
  orientation its camera recorded asks, in the viewer and in its thumbnail. Ctrl+C, or Copy image in
  the orientation menu, puts the upright picture on the clipboard. A pixel probe reads values under
  the pointer, a reduced preview appears while a large image is still decoding, and the
  information sheet identifies an embedded ICC profile. A picture whose profile, or whose HEIF or AVIF
  code points, describe other colors than sRGB is shown converted to sRGB. The probe, the histogram and Copy image then
  give the displayed values, and the probe marks them `sRGB`. PSD layer effects and masks are not rendered;
  unsupported compression and image layouts report a decoder error. Its centered lower group
  provides sibling navigation, orientation commands, and playback. Image sets use the shared page
  arrows and current/total readout. Like every viewer, the panel stays visible in a window and follows
  pointer activity in full screen. The clickable percentage provides zoom presets, fit, and actual size. The transform button indicates a temporary
  orientation and describes it in its tooltip.
- `Video` uses the Video and Audio modules for YUV4MPEG2, AVI, ISO-BMFF, Matroska, IVF, MPEG
  transport and program streams, and raw H.264, H.265, Motion JPEG and MPEG-1/2 streams. Its
  transport provides play/pause, stop, ten-second seeks, a time-based timeline, elapsed/total time,
  mute, volume, and matching keyboard controls. The options button groups playback settings;
  the track button groups audio and subtitles. The 0.25x-2x playback rate changes pitch, and its
  time labels stay in source time. These controls share the same bottom panel as other viewers.
  Clicking the time, or pressing Ctrl+G, opens a validated source-time address: `mm:ss`,
  `hh:mm:ss`, plain seconds, or a relative `+30` / `-10` seconds. Playback keeps its paused or
  playing state. Return Before Last Jump in the options or lens returns to the previous position.
  Subtitles can be loaded from the track menu or dropped on the picture, including a file whose
  name differs from the film's. Loading runs in the background; a damaged replacement leaves
  the current subtitles and playback intact. Timing adjusts by 50 ms per step, separately for
  each film's reading state; subtitle appearance remains shared. The introductory shortcut
  hints leave after three playback gestures and can be shown again through the options or lens.
  It indexes packets without decoding the file up front and keeps bounded picture and audio
  queues alongside codec reference buffers.
  A-B loops, chapter marks, frame export and ISO-BMFF and AVC color declarations are available.
  AVI accepts Motion JPEG, MPEG-1, MPEG-2, MPEG-4 Part 2, H.264, H.265, or uncompressed picture
  tracks and integer PCM or MPEG Layer II or III sound.
  MP4, M4V, and MOV accept Motion JPEG, MPEG-1, MPEG-2, MPEG-4 Part 2, H.264, H.265, VP9, AV1, or
  ProRes picture tracks and AAC-LC, AC-3, or MPEG Layer II or III sound. MKV and WebM accept H.264,
  H.265, MPEG-1, MPEG-2, MPEG-4 Part 2, RealVideo 4, ProRes, VP8, VP9, or AV1 pictures and every
  AAC-LC, AC-3, independent
  E-AC-3, DTS Core, FLAC, MPEG Layer II or III, Vorbis, or Opus track, chosen among the options when
  several are present. Transport streams carry H.264, H.265, MPEG-1, or MPEG-2 pictures; program
  streams carry MPEG-1 or MPEG-2. The decoded run-ahead targets a 64 MiB budget, with a two-picture
  floor for high-resolution streams.
  The output-device sample cursor is the master clock: slow picture decoding drops to a clean
  video sync frame without moving or stretching sound.
- `Sound` uses the Audio module to stream WAV (PCM, float, and ADPCM), AIFF, FLAC, MP3, MPEG
  Layer II, AAC (ADTS and LATM), AC-3, E-AC-3, DTS, Ogg FLAC, Ogg Vorbis, Opus, WavPack, Monkey's Audio,
  Matroska sound (`.mka`), and MPEG-4 sound (`.m4a`, `.m4b`) files. A Matroska, WebM or MP4 movie with a decodable sound track and
  an unsupported picture track opens in Sound, which names the unavailable picture codec and
  offers the playable audio tracks. A loop can be set, the markers and the loops that WAV, AIFF and
  CAF files hold stand on the waveform and can be played, and ID3, FLAC, Vorbis and Opus tags and
  artwork are shown. Its transport provides the same
  basic time, seek, mute, volume, and keyboard controls as video, and names the recording by the title,
  artist, album, and year of its ID3 or Vorbis tags. Playback does not retain the
  complete payload, and a low-priority worker builds the waveform from bounded blocks.
- `Font` renders TrueType and CFF OpenType fonts as a live specimen with editable sample text;
  a face chooser lists every readable face of a collection. Its paged character map walks mapped
  Unicode scalars without materializing the whole map; the current range opens shortcuts to
  common Unicode blocks, and a glyph can be found by identifier or glyph name. Variable-axis
  controls, shaping and kerning are not offered, and WOFF1 (`.woff`) opens like any other font while WOFF2 is not supported.
- `MIDI` parses Standard MIDI Files into a dedicated piano roll. It shows musical duration,
  tempo changes, meter, key signature, General MIDI instrument and percussion names, named tracks
  with channel and key ranges, and note ranges; notes can be selected from the keyboard. Its options choose an all-tracks or
  per-track view, the pitch names and the keyboard width, and it provides horizontal zoom through the common zoom control.
  The score plays through the synthesizer of the `audio` module, `Audio.Midi`: simple voices for the General MIDI families and
  the percussion kit, computed in Swag. This is a decision, not a stopgap: no SoundFont is read and no sound bank is shipped, so
  every machine plays the same samples and there is no bank to license. The play head follows tempo changes, a press on
  the time moves it, and tracks can be muted or soloed. Without an audio output the score plays silently against a clock and
  everything else works the same. The tracks of a format 2 file are independent pieces, so only a file with one of them plays.
- `Archive` opens ZIP and ZIP64 containers, including JAR, APK, EPUB, office and package formats,
  as well as TAR (ustar and PAX, with link targets), GZIP and `.tar.gz` (including concatenated
  members with per-member CRC-32 verification), `.tar.zst`, `.tar.bz2` and `.tar.xz` (up to 64 MiB of
  input), standalone `.zst`, `.bz2` and `.xz` files, 7z (LZMA, LZMA2, Deflate, bzip2 and stored folders behind BCJ and delta
  filters, including encoded headers), RAR4 (stored members), RAR5 (stored and independently compressed
  members in single-volume, unencrypted, non-solid archives), CAB (stored, MSZIP and LZX folders),
  ISO 9660 with Joliet or Rock Ridge names,
  cpio (newc and odc), and the outer members of Debian `.deb` packages, in the common folder explorer, as quiet rows: glyph, name, a thin Arc bar of how well the member
  packed, its size and date in mono. EPUB, CBZ, DOCX, ODT, XLSX, ODS, PPTX and ODP offer their reading viewers first;
  Archive remains available to inspect their package members. CAB Quantum entries are listed. The count in the bottom line adds the packed and extracted
  weights; the information sheet gives a member's sizes, compression and CRC-32, and opens it.
  Opening an entry asynchronously prepares a bounded temporary
  copy, verifies its declared size and CRC-32, and opens it through the ordinary viewer registry.
  In Explorer, **Test Archive** checks stored and Deflate ZIP members in bounded chunks. Member
  reads and integrity checks reconcile local headers and data descriptors with the central directory.
  A summary reports the outcome, and the selected member's information shows its status and any error. The
  test can be cancelled during a check.
  Closing the viewer returns to the archive. Stored and Deflate entries are decoded; encrypted entries,
  multi-disk archives, unsupported compression methods, oversized directories, and previews above
  256 MiB stop with an exact explanation. Nested archives use the same navigation history and
  retain their logical paths while their temporary sources remain owned by exploration.
- `Shortcut` shows where a shortcut leads: Windows shell links (`.lnk`), internet shortcuts (`.url`,
  `.website`), freedesktop launchers (`.desktop`) and macOS location files (`.webloc`, `.inetloc`,
  `.fileloc`, as XML or binary property lists). The page gives the target, its arguments, starting
  folder, shortcut key, window, icon and administrator request, then the size, dates, volume, share
  and computer Windows recorded, and says when data follows the shortcut in its file. Reading a
  shortcut never resolves or starts what it names. Open Target, or a press on the target, shows a
  file or a folder in Scope and opens a web address in the browser; a target missing at its recorded
  path is looked for at the path relative to the shortcut. A desktop entry is read in its reference
  language, and an ANSI shell link as Windows-1252. The property store and console settings of a
  shell link are not shown.
- `Binary` displays a format's structure tree with field name, decoded value, file offset, and
  meaning. Its bounded 64 MiB prefix is read through a mapping and scanned pages are released from
  the process working set once the owned report is built. It recognizes Windows images, COFF and
  `ar` libraries, ELF, Mach-O, WebAssembly, ZIP, RIFF, Standard MIDI Files, sfnt fonts, Windows
  icons, PNG, compound files, SQLite databases, DICOM (with a pixel preview), DjVu, DXF, `.eml`
  and Apple Mail `.emlx` messages, Outlook `.msg` messages, TNEF streams such as `winmail.dat`,
  XPS, Visio VSDX, Project MSPDI, and Swag Chunk Containers. A mail message shows its envelope,
  plain text and attachments, never its HTML, remote resources or attachment content; for Outlook
  and TNEF files they come from the MAPI properties and the `.msg` mini stream. Extract Attachments… (the
  structure menu, or `scope.binary.extractAttachments folder: <path>`) writes the decoded attachments of any
  of these messages, up to 256 files and 64 MiB, into a folder: a file already there is kept, and two
  attachments of one name are numbered. Unknown files still receive signature, size, and entropy
  analysis. Shared search indexes every decoded report column and reveals folded matches by
  outlining only the matching text. A compact centered lower
  group walks visited rows backward or forward and opens the structure-command menu for copying,
  expansion, collapse, and file-offset navigation. Go To accepts hexadecimal, `0d` decimal,
  percentages, `caret`, `filesize`, arithmetic, parentheses, and `align(value, boundary)`; a leading
  sign is relative to the selected row. Binary has no configured base address or session bookmark,
  so those named origins are unavailable there.
- `Hexadecimal` is available for every file. It keeps one 256 KiB resident window whose reads are
  aligned to 64 KiB boundaries, uses 64-bit offsets, and its options set the row width and an
  independent scalar width, representation, and explicit Little/Big byte order; zoom sets the
  fixed-width font. Its
  reading line shows the active value and caret. Its tooltip includes selection bounds,
  length and whole-file percentage. The inspector
  shows the same bytes as signed and unsigned integers, `f16`/`f32`/`f64`, ULEB128/SLEB128, packed
  BCD, FAT date and time, `FILETIME`, IPv4 and IPv6 addresses, RGBA8, and GUID readings; the
  commands lens copies either the main value or any individual reading.
  Go To accepts hexadecimal, `0d` decimal, percentages, `caret`, `filesize`,
  `bookmark` and `base` origins, arithmetic with parentheses, and `align(value, boundary)`. The
  leading `+` or `-` remains caret-relative. Set `base` from the commands lens; it maps a virtual
  base address to file offset zero. A visible commands button exposes copy, navigation, and row
  layout without requiring a right click. Search accepts byte and nibble wildcards (`4D 5A ??`, `?A`,
  `A?`), exact UTF-8 through `text:`, and the active scalar and byte order through `value:`. Every
  visible result is marked while the shared animated marker identifies the current occurrence.
  Prefix a query with `selection:` (for example, `selection: hex: 4D 5A`) to search only the byte
  selection active when the query starts; matches must fit fully inside that range. Use
  `range:<offset>:<length>:<pattern>` to search another half-open byte range, for example
  `range:0x100:0d4096:hex:4D 5A`. Bare numbers and `0x` are hexadecimal; `0d` selects decimal.
  The range must be nonempty and contained in the file, and matches cannot cross either boundary.
  A cancellable, streaming analysis of the selection or whole file adds a 256-value byte map,
  exact counts, entropy, zero and printable ratios, and bounded inferred ASCII and UTF-16 strings;
  it also reports entropy across up to 256 blocks and exact repeats among complete 64 KiB blocks
  aligned to the analyzed range. The virtual findings list lets you navigate to each inferred
  string or either occurrence of a repeated block. The repeat scan retains at most 256 distinct
  block copies and 256 repeated pairs, and labels results when either limit omits later findings.
  Analyze reruns on the live selection instead of replaying the range that originally opened the
  panel. CRC-32, CRC-64, MD5, SHA-1, SHA-256 and SHA-512 digests can be computed, and the grid
  publishes a bounded accessibility tree of rows, bytes and the selection.

Text-oriented viewers handle normal keyboard and scrollbar navigation while content is streaming.
Home, End, distant scrollbar jumps, and search open a bounded resident window near the requested
offset. Ctrl+F scans in asynchronous 256 KiB chunks, while viewers such as PDF and Binary replace
that scan with format-aware search. Search is case-insensitive by default; `Aa` requires the same
case and the bracketed word glyph restricts matches to whole words. The result counter reports the
current and total occurrences, F3 and Shift+F3 move forward and backward with wrapping, and every
viewer supplies
only match geometry to the same animated, theme-derived current-result marker. Binary-pattern
search hides the text-only case and whole-word switches and explains its syntax in the field.
The document
shows a spinner once the active viewer has kept it waiting for 400 ms, keeps it for at least half
a second so that it never flickers, and leaves the previous document on screen meanwhile, so a
file that arrives quickly changes without any mark at all; switching viewers retires hidden
progressive work.

The window keeps the document dominant. Every command is an entry of the lens, which
`Ctrl Space` opens: opening, exploring, closing and reloading, the files beside the open
one and the recent files and folders (`/`), the viewers the file can be seen in, find and its
options, full screen, the play modes, the explored folder's history and order, the theme, the
language and About, and every command of the viewer on screen under its name. The Commands
glyph after the mark opens the same catalog as a menu anchored under it: File, Tabs, View, Find,
Folder, Playback and Application, each with its current state and keys, Theme and Language as
submenus; the fine-grained and contextual commands stay in the lens. The readings of the
open file are in the information sheet (`I`) and, faint, on the line at the foot of the document;
the viewer's controls share a persistent, centered panel in a reserved area above that line.
Search (`Ctrl+F`) opens centered above the document. In a tiled scene one row above the grid names the
active file. Selecting another searchable pane moves the controls to that file and recalls
its own query. `Esc` closes the field. The explorer filter, Trace navigation and comparison
search stay with their respective views.

Information (`I`) follows the active pane in a single inspector on the right. It stands beside
the whole grid when every column has room for its file header. Otherwise it covers the right
edge until dismissed with `Esc`, `I` or Close. Search and Information can stay open together.
A single document keeps its adjustable side panel and uses a floating sheet in full screen
or a narrow window. Hexadecimal analysis shares that document's side panel.
The viewer's outline or inspector can stand beside the document when requested. Recent files,
neighboring files and folder history are available in the lens (`Ctrl+Space`, then `/`);
the home keeps recent files and explored folders at hand.

Each explorer cell keeps Back, Forward and Parent Folder at the start of its header line, with the
path beside them; Refresh stands at the foot of the View sheet. The View sheet and the lens
share the same choices and checked state, including automatic layout, grid, covers and posters.
Each thumbnail caption places a small type icon beside the filename. Show thumbnail captions
switches the entire caption on or off. Under Framing, Crop by Attention centers the crop on
visually salient content. Crop by Entropy keeps more detailed edges, and Center Crop uses the
middle of the source. Show Whole Image fits the full preview inside its tile. Each folder
remembers its choice.
Counts and other statistics use the same read-only bottom line as file viewers, with the full
text available in its tooltip. At narrow widths, secondary labels collapse to icons; an album stacks
its cover and tracks when the information sheet needs the space beside it.

Without a file the window is its home, a page of what was read lately. The last file stands as a
card with its preview, its folder and when it was opened, and the action that takes it up again
where it was left: the time in a film or a recording, the page of a PDF, the share read of any
other document. Leaving a file of the history records that point; a file read through, or left at
its very start, keeps none, and "Start Over" opens it from the beginning. The five files before it
are tiles with their previews, which are rendered in the background and only for formats that
decode a picture or read as text; `Enter` opens the chosen tile where it was left, `Delete` or the
cross on the tile under the pointer removes it, and "Clear…" at the end of their label removes the
files that no longer exist or those opened more than a month ago, and, apart, clears the whole
history after asking. Under them, recently explored directories are chips that open those places
again. ZIP, CBZ and EPUB archives remain files in the recent list. A first launch shows the Scope
mark, an invitation to drop a file or a folder, the Open… and Explore Folder actions, and the
system's own Pictures, Videos, Music, Documents and
Downloads folders. Folder availability is checked in the background so an offline drive never
delays the home. Older files are in the lens under `/`.

The application stores its palette, language, window state, recent files, bounded recent-folder
history in the user's application-data folder. Viewer overrides stay with one file during the
current window session; another file or a new launch uses its default viewer. It toggles full
screen with F11 — full screen hides every panel, and the viewer's controls still come with the
pointer — reloads with F5, opens with Ctrl+O, and accepts one file dropped anywhere on the
surface. The lens shows each file's viewer glyph
and returns to the last file viewed in a selected recent folder. Audio and video claim bare Left/Right for
ten-second seeks while active, and use Space for play/pause, M for mute, Up/Down for volume, and
Home for the start. Paged viewers share Previous, `page / total`, and Next in the bottom command
panel, with `Ctrl+PageUp` / `Ctrl+PageDown`; endpoints are disabled. EPUB chapters and comic pages
use this group too. Comics contribute their embedded image controls to the same footer. Zoom is always a percentage
at the right of the bottom line, with `Ctrl++`, `Ctrl+-`, `Ctrl+0` and `Ctrl+Wheel`. In MIDI,
`Ctrl+Shift++`, `Ctrl+Shift+-` and `Ctrl+Shift+Wheel` change pitch spacing separately. The plain arrows and Home
move through the score there, so its ten-second seeks, volume and return to the start take Ctrl.
An installer may run `swagscope.exe --register-file-types`; normal launches never write the registry.

The image and video controls offer the same play-mode button, and the lens the same modes. They decide what follows a file
that has been played through: stop there, play it again, continue with the next file of the same
kind in its folder, or continue
with a random one that has not had its turn in that folder yet, every file once before any comes
again. Video and sound hand over when their stream ends, an animated picture when its animation
has run one cycle, and a still picture after the time per picture the image viewer's options set, which turns
a folder of pictures into a slideshow. The mode holds across files and sessions, the folder is
walked independently of the same-kind navigation filter, and a file the mode brings up stays out
of the history.

A lens entry, and the primary action of the information sheet, open the current file with the
operating system's registered default application. A right click names the same action and the
rest of what a file offers. On the line of readings at the foot of the document it answers for the
open file: show it in the system file explorer, open it with the default application, hand it
to the system chooser of applications, or copy its full path or file name. The home and lens can
remove history entries or clear the history. Nothing here writes to the file, and external
applications run in their own processes.

## Step through neighboring files

Use **Previous File** and **Next File** beside the file details, in the lens, or with
Shift+F8 and F8. The reading line shows the current file's position in this sequence. The
buttons stop at the ends. Narrow cells keep both buttons when the count must give way.

- A linked reader follows the visible files of the Explorer that feeds it, in its latest sort
  and filter order. A filter that hides the current file disables both steps. Opening a file
  reveals its row without moving focus out of the reader.
- A reader opened in place follows the files in the listing it left. Closing it returns to the
  same listing at the last file read. Archive paths keep the member name even when Scope
  extracts a temporary copy.
- A file opened directly follows its folder's natural order. **Only Files of the Same Kind** narrows that
  order to files sharing its viewer.

During a wait, the reading line stays with the displayed file while the loading message names
the request. Repeated steps advance from the last request. The final request changes the file
and the reading line together. Page, slide, sheet, image and media keys keep their own controls
and counts.

## Shared controls and space in the reading view

| Readers | What can be shared | What earns space while reading |
| --- | --- | --- |
| PDF, PPTX, OpenDocument Presentation | One thumbnail gallery handles layout, scrolling, keyboard selection and focus. PDF supplies page previews and labels. Both presentation formats supply rendered slides and titles. | A mode selector appears when there are bookmarks or slide titles. A thumbnails-only outline starts with the first thumbnail. The navigation control owns the ordinal and total. PDF places export beside zoom in the footer, so a single page has no empty navigation bar. |
| XLSX, OpenDocument Spreadsheet | The same workbook surface uses the common page controls to step through visible sheets. | The grid starts with the column headers. The footer identifies the sheet and selection. In text mode the sheet name is already the document heading. The pager only appears when another visible sheet can be reached. |
| EPUB, Comic book | Both use the shared page steps. EPUB turns chapters and CBZ turns pages. Both accept a direct address from the counter. | The ordinal belongs in the navigation control. The book title identifies an EPUB across chapters. CBZ lets the embedded reader report on the current page. |
| DOCX, OpenDocument Text, RTF | One formatted reading page owns loading, the HTML view, its lifetime and the footer. Adapters choose document width, authored colors, outline and link handling. | Decoded document facts and notices about simplified content help explain the result. Styles and margins come from the document or its reader. |
| Markdown, Notebook | Both follow heading offsets through the same outline control. Markdown loads headings from a file and Notebook supplies headings from its generated text. Shared search covers both, saved outputs and table cells included. | Markdown reports reading statistics. Notebook reports the number of cells. An authored heading identifies its Markdown cell. Output notices stay with their cells and technical metadata follows the last cell. |
| HTML, Markdown, EPUB, Code, Plain text | The same zoom control and gesture mapping handle Ctrl+wheel, Ctrl+plus/minus and reset. The two streamed editors also share their loading budget, look-ahead and paint guard. | Zoom stays with the adjustment. Code identifies the detected language and plain text reports encoding and reading position. |
| Image, Font | The shared page controls step through images or glyph ranges. The font reader also offers a character-block chooser in the lens. Image controls adapt separately for still images, image sets and animations. | An independent image reports its own dimensions once. A paused animation can report its frame delay. The font specimen chooses characters the selected face actually covers. |
| Video, Sound | Both transports use the same clock formatting, time-address parsing and validated Go to Time sheet, including relative jumps. | The transport shows elapsed and total time when the track has enough room. The footer keeps channel count and playback changes. Information holds technical details. |
| Subtitles, MIDI | Both use the shared media-clock formatting. The transcript follows cues and the score uses musical positions. | The transcript opens on its first cue. The reading line keeps the cue count and playhead time. The score summary gives tracks and duration. |
| Table | The virtual grid reports selection and structure through the host reading line. | Column headers identify the data. The margin contracts when the columns need the width. File facts, focused row and column sum share one footer. |
| Archive, Binary, Hexadecimal | These readers use the host's search and inspection entry points. Archives reuse the registered reader for an opened entry. | Archive listing and entry preview have distinct contexts. Binary inspection identifies decoded structures and reveals history controls after navigation. Hexadecimal reports byte values and exact offsets, including selection bounds. |

## Whole-file search results

In Text and Code, Search Results lists each indexed match with its source line, byte offset,
and a bounded excerpt. The overview shows where matches fall across the file. Select a populated
interval to reveal its first match. On a result row, press Ctrl Enter to expand its context or
Shift F10 to choose 12, 24, or 48 Unicode code points on each side.

Matches Only shows those same source ranges in the document area. Navigate with the result list
or Find Next and Find Previous. Press Enter to reveal the selected occurrence in the source or
Escape to resume at the previous scroll position. The ranges belong to the indexed file revision.

## The viewer plugin API

`src/api/` is the whole surface a viewer is written against, published under the `Viewer`
namespace: `Viewer.Plugin` describes a viewer, `Viewer.Host` is what its creation callback
receives, `Viewer.Embedded` hosts a file through the same registry inside another viewer, and
`Viewer.SearchApi`, `Viewer.LifecycleApi`, `Viewer.BackgroundLoad`, `Viewer.LineCounter`,
`Viewer.History`, and the search, page, zoom and clock helpers beside them are the support the
host offers. Nothing else is available to a
viewer. No plugin receives `ViewerWindow`, its parts, its session structure, or application-private
callbacks, and the application never names a format.

Every viewer is written this way, the plain text one included. That is the point of the
arrangement: a viewer compiled into the executable and a viewer that will one day arrive as a
separate binary have the same shape, so the API is kept honest by every viewer already
using it rather than by intention. Runtime discovery of external binaries is future work — it
needs a native entry point, a trust and discovery policy, and an ABI adapter that checks
`Viewer.ApiVersion` — and the source API deliberately does not pretend that loading arbitrary
libraries is already safe or supported.

## Adding a viewer

Put the implementation under `src/viewers/<format>/` and give the folder three things: one
`func <format>ViewerPlugin()->Viewer.Plugin` describing the viewer, one
`func create<Format>Viewer(host: Viewer.Host)` building it, and a `localization.swg` owning its
own strings. Use `Viewer.createZoomButton` for zoom and the shared page controls from `src/api/navigation.swg`
for pagination. The host owns search, reading statistics and command placement; plugins supply
their content and existing actions. Then add one `register` line to `createViewerPluginRegistry`, in the position the
viewer should be offered from. That is the only file outside the folder that changes.

The descriptor carries a stable lowercase key, a static or resolved display name, the vector
document and cell its glyph lives in, an immutable smoke fixture, its selectors, whether its bytes
are text a reader may also want raw, an optional content probe, and an optional `attach` that
prepares the viewer for the application it joined.
A plugin publishes its embedded translations from `attach`, so its name reads in the reader's
language before any file is opened.

The creation callback calls `attachView` for its document and can create at most one action,
information, and command group through the host, plus one optional side panel: the window writes
the information and action groups on the faint line at the foot of the document, floats the
command group in a reserved bottom panel, and names the side panel in the lens. Full screen
lets the shared panel fade while the pointer rests. A viewer whose only command is its options
puts them on the line of readings, before its zoom, with `Viewer.createInfoOptionsButton`, rather than floating a group of one button
over the document. A viewer gives the lens a row for every command it offers through
`setLensSource`, answering a `Viewer.LensEntries` under its name. It declares
optional search and progressive-lifecycle behavior through `setSearch` and `setLifecycle`;
retained asynchronous notifications come only from `host.services()`. A viewer that plays its
file reports the end through `reportFinished` and acts on the answer, and one showing a still
picture reports it through `reportShown`, which is how the reader's play mode carries from one
file to the next without any viewer knowing the folder. Reject malformed content
with the exact decoder reason before attaching a view; the application presents every plugin
failure on the same error surface and owns cleanup of all contributed windows.

While the loading card is needed, the host polls `LifecycleApi.readLoadingProgress` on the GUI
thread. Return the active phase and an optional percentage, or supply localized `LoadingProgress.detail`
for a viewer-specific step. The host displays that reading below the loading label.

Playback controls belong to the viewer's command group. The image viewer creates a
`Viewer.PlaybackButton` there with `host.services().playback`; it shows the mode in force and
opens an option sheet with the play mode and the time per picture. The video viewer adds the same
rows to its own options through `PlaybackApi.addOptionRows`, beside its speed, sound track and
subtitles. The host stores the shared policy and handles file continuation; it creates no
playback button or options.

The fixture lives in `tests/fixtures/<extension>`, is unique to that descriptor, and is a valid file the
plugin can open. The key is never translated or reused because reading-state records refer to it.
A built-in glyph remains a 24-unit cell in `datas/icons.svg` with a matching `ViewerIcons`
case in grid order; a separately built plugin would name a cell of the document it embeds itself.

Keep every viewer's tests under `tests/cases/`, separated by type; preserve viewer-specific
grouping in an area folder such as `functional/viewers/<viewer>`. Keep its checked-in fixtures in
`tests/fixtures/<extension>`, and image goldens in `tests/goldens`. Viewer plans use
`assertScopeImageGolden` to compare the application goldens. External fixtures record their source URLs, license, and hashes in
[`tests/README.md`](tests/README.md).
Each viewer's category reference product and remaining work are recorded in its `backlog/app.scope.<viewer>.md` file.
Run a focused test with:

```text
python tools/tool.py apps safe test swagscope --test-file <plan>.swg
```

`python tools/tool.py apps build swagscope -bc release` builds one executable containing all viewers
and the shader compiler of Prism on Windows and Linux. The build does not need the Vulkan SDK. The
Linux Release executable uses system graphics and C libraries and can open the registered
fixtures offline from a directory containing only the executable.

`python tools/tool.py apps safe smoke swagscope` checks bounded startup of the shipped executable. Add
`--run-arg=--review-viewers=<absolute-fixture-directory>` to open every plugin's registered fixture
and select that plugin explicitly. This optional review waits for presentable content and returns
a nonzero exit code when a fixture is missing or a plugin cannot open it.

Run the optional viewer control sweep with a Vulkan device or software driver:
`python tools/tool.py apps test swagscope -bc release --test-tag integration.controls --run-timeout 900`.
It opens each registered fixture in single, side-by-side and grid layouts at 780 and 1440 pixels,
checks pointer targets and opens menus. Window close is intercepted to keep the test host alive.

Run `python tools/tool.py apps test swagscope -bc release --test-tag integration.panes --run-timeout 900`
to check document clearance, Information and Find in the same three layouts. The test resizes each
viewer through 600, 780, 900, 1440 and 1920 pixels and checks the live control bounds.

Realistic user journeys follow the shared plan in
[`docs/testing/application-scenarios.md`](../../../docs/testing/application-scenarios.md): one named plan and
one `#test` per `journeys/` file, tagged `integration.application.journey`. Scope keeps its
fixture and readiness diagnostics in `tests/helpers/`.
`tests/cases/journeys/browsemedialibrary.swg` exercises a temporary mixed-format media library,
through the native window, workers and presentation path. Large preview-cache eviction coverage lives in
`tests/cases/stress/previewcache.swg`. Both are excluded from default headless tests. Run the
journeys on the normal Windows desktop with
`python tools/tool.py apps test swagscope -bc release --test-tag integration.application.journey`.
For a mounted Vault video comparison, build with `--tag vault.preview.integration`.
Set `SWAG_VAULT_PREVIEW_VIDEO` to the original video and place a copy with the same file name in
the directory named by `SWAG_VAULT_PREVIEW_ROOT`. Select `integration.vault.preview` to compare
decoded key pictures and thumbnails. Select `integration.vault.explorer` to check that Explorer
presents previews from the mounted directory. `SWAG_VAULT_PREVIEW_ONLINE=1` enables poster lookup
in the Explorer case.
`tests/cases/journeys/viewers/video/playrecentvideo.swg` opens a recent film, checks sustained playback,
and returns to history twice. `tests/cases/journeys/choosefolderhistory.swg` opens the Explore
folder dialog, checks its history popup twice with an unavailable saved location, and browses the
selected folder. See the
[shared scenario contract](../../../docs/testing/application-scenarios.md) for its checks and limits.
