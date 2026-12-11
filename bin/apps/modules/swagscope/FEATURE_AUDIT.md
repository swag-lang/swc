# Swag Scope viewer feature audit

This audit compares all 27 plugins registered by `createViewerPluginRegistry` with published
features of dedicated readers. It is a feature inventory for local, read-only opening, reading,
navigation and inspection; the referenced product may also edit, synchronize or use cloud services.
Swag Scope is a read-only viewer: it will not create or edit publication content, notes, highlights
or annotations. Pre-authored EPUB Media Overlay audio is a reading feature; writing bookmarks into
the publication and text-to-speech are out of scope, not parity gaps or planned work. The proposed
resume position belongs to Swag's app-owned state; visual navigation aids do not change the book.
`Today` describes the Swag Scope reader, not all decoders or alternative viewers offered for a file.
The market documentation was checked on 2026-12-10. The [shared viewer backlog](../../../../backlog/app.scope.viewers.md)
defines the reading-first order and the quality gate. Current implementation details are in the
[application README](README.md).

The product gate applies to every row: one offline executable; all shipped decoders and viewers
implemented in Swag; no separately installed codec, renderer, helper binary or service; bounded
opening and scrolling; visible unsupported-content diagnostics. `app.scope.viewers.009` calls for
cold-open, first-content, adjacent-file and memory measurements on real licensed fixtures alongside
the named reference. `app.scope.viewers.014` covers clean-machine single-executable delivery.

| Registered viewer | Category reference | Today | Largest reading/inspection gaps | Backlog |
| --- | --- | --- | --- | --- |
| HTML | [Firefox Reader View](https://support.mozilla.org/en-US/kb/firefox-reader-view-clutter-free-web-pages) | Offline safe-subset render plus Code and text alternatives | Reader mode, encoding override, resource diagnostics, DOM/source mapping, broader layout fidelity | `app.scope.html.001–006`, `std.gui.html` |
| Code | [VS Code editor](https://code.visualstudio.com/docs/editing/codebasics) | Streamed colored source and [whole-file search results](README.md#whole-file-search-results) | Outline, folding, minimap, exact full-file selection, language/encoding diagnostics | `app.scope.code.001–006`, `app.scope.text.005` |
| Markdown | [Typora](https://support.typora.io/Markdown-Reference/) | Rendered document, source alternative and heading outline | Nested blocks, cross-window references, exact search, fragment/footnote navigation, source sync, optional diagrams | `std.gui.markdown.002–012`, `app.scope.markdown.001–004` |
| Notebook | Jupyter notebook format | Static Markdown cells, code and safe output previews, navigable cell headings | Interactive kernel and rich MIME execution are outside the reading model | See the application README |
| Subtitles | [Subtitle Edit](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/audio-visualizer.md) | Timed cue transcript | Styled/source modes, cue timeline, media synchronization, waveform context, cue-aware interchange | `app.scope.subtitle.001–004` |
| Image | [XnView MP](https://www.xnview.com/en/image-viewer/) and [Gwenview](https://docs.kde.org/trunk_kf6/en/gwenview/gwenview/introduction.html) | Raster/SVG view, transform, zoom and metadata | Probe/histogram, profiles and HDR, frame/layer navigation, compare, huge-image behavior | `app.scope.image.001–015`, `std.pixel.image` |
| Video | [VLC](https://docs.videolan.me/vlc-user/desktop/3.0/en/basic/settings/adjustmentsandeffects.html) and [mpv](https://mpv.io/manual/stable/) | Native decoded playback with timeline and subtitles for supported codecs | Exact frame/time address, A/B, chapters, track details, sync, transforms, color/HDR, performance path | `app.scope.video.001–013`, `app.scope.video.015–016`, `std.video` |
| PDF | [Okular](https://docs.kde.org/stable_kf6/en/okular/okular/index.html) and [Acrobat Reader](https://helpx.adobe.com/uk/acrobat/using/reading-pdfs-reflow-accessibility-features.html) | Pages, text search/selection and bookmarks | Partial-page robustness, thumbnails/facing, forms/annotations/security, reflow, accessible order, region/table selection | `app.scope.pdf.001–009`, `std.gui.pdf` |
| Sound | [VLC](https://docs.videolan.me/vlc-user/desktop/3.0/en/basic/playback.html) | Native decoded playback and waveform | Zoom/loop, chapters, channel/frequency/loudness probes, tags and ReplayGain, output diagnostics | `app.scope.audio.001–011`, `std.audio` |
| Font | [FontForge metrics view](https://fontforge.org/docs/ui/mainviews/metricsview.html) | First-face TrueType specimen and character map | Collection faces, CFF, glyph search/detail, shaping, kerning, variable/color fonts | `app.scope.font.001–013`, `std.truetype` |
| MIDI | [Synthesia](https://www.synthesiagame.com/support/guide/displaySheetMusic) | Static zoomable piano roll | Playback, exact event and musical-time navigation, automation lanes, optional interpreted score | `app.scope.midi.001–014` |
| 3D model | [Khronos glTF Sample Viewer](https://github.com/KhronosGroup/glTF-Sample-Viewer) | glTF and GLB scene with metallic-roughness shading and an orbit camera | Pan and standard views, node tree and statistics, inspection modes, OBJ/STL/PLY, thumbnails, animation | `app.scope.model.001–007`, `std.prism` |
| Table | [Modern CSV](https://www.moderncsv.com/documentation/basics/) | Virtualized CSV/TSV grid up to 32 MiB | Streamed huge files, dialect corrections, sort/filter/freeze, formatting, selection/export | `app.scope.table.001–007` |
| RTF | [Word Read Mode](https://support.microsoft.com/en-gb/word/read-documents-in-word) | Formatted prose and simple tables | Fonts/colors, pagination, images, complex tables, encoded text | `app.scope.rtf.001` |
| DOCX | [Word Read Mode](https://support.microsoft.com/en-gb/word/read-documents-in-word) | Styled prose and lists; nested tables and vertical merges; bounded inline images; default header/footer text; navigable footnotes, endnotes, classic comments, bookmarks and safe HTTP(S)/mailto links | Authored page/section geometry and pagination, exact footnote/comment placement, repeated header/footer variants, complex table/drawing fidelity, search and restore | `app.scope.docx.001–004` |
| OpenDocument Drawing | [LibreOffice Draw Guide](https://books.libreoffice.org/en/DG75/DG75-DrawGuide.pdf) | Fitted `.odg` and `.fodg` pages, named outline, text frames, unbounded groups with absolute child bounds, nested translations, common vector primitives and freeform polygons, straight connectors, filled regular polygons, standard custom triangles/diamonds/pentagons/hexagons/stars/octagons/parallelograms/trapezoids/crosses/arrows, common flowchart nodes, solid paint, raster pictures, visible layers and static masters | Bounded groups, rotated or scaled groups and shapes, paths, stroked or self-intersecting freeform polygons, advanced shapes, bitmap backgrounds, curved or multi-segment connectors, complex stroke effects and exact font metrics | `app.scope.odg.001` |
| OpenDocument Presentation | [LibreOffice Impress Guide](https://books.libreoffice.org/en/IG75/IG75-ImpressGuide.pdf) | Ordered slide text and pictures | Master/theme fidelity, authored geometry, notes, overview and animation | `app.scope.odp.001` |
| OpenDocument Spreadsheet | [LibreOffice Calc Guide](https://books.libreoffice.org/en/CG75/CG75-CalcGuide.pdf) | Sheets and displayed cell values | Number styles, charts, annotations, advanced geometry and exact font metrics | `app.scope.ods.001` |
| OpenDocument Text | [LibreOffice Writer Guide](https://books.libreoffice.org/en/WG75/WG75-WriterGuide.pdf) | Paragraphs, lists, simple tables and pictures | Physical pages, headers/footers, notes, comments and complex drawings | `app.scope.odt.001` |
| XLSX | [Excel](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns) | Sheets and values in bounded grid | Authored widths/merges/styles/number formats, freeze/filter, large-sheet navigation | `app.scope.xlsx.001` |
| PPTX | [PowerPoint Reading View](https://support.microsoft.com/en-us/powerpoint/how-certain-features-behave-in-web-based-powerpoint) | Ordered slide text and pictures | Object geometry, masters/themes, notes, slide overview and presentation | `app.scope.pptx.001` |
| EPUB | [calibre viewer](https://manual.calibre-ebook.com/viewer.html) and [Thorium Reader](https://thorium.edrlab.org/) | EPUB 2/3 TOC; EPUB 3 landmarks; ordered XHTML spine; book/chapter search; session-only return bookmark and Back/Forward history; flow columns/zoom; authored SMIL audio playback; same-file chapter/source-offset resume; marked footnote/endnote navigation with reference return | True paged/flow choice; fixed-layout and mixed-rendition handling; finer line-level restore across reopen; resource-aware lazy extraction; visual SMIL cue tracking | `app.scope.epub.001–002`, `app.scope.viewers.003` |
| Comic book | [OpenComic](https://github.com/ollm/OpenComic) | Natural-order single CBZ pages | Spread, manga direction, continuous scroll, thumbnails, ComicInfo and position restore | `app.scope.comic.001` |
| Archive | [7-Zip](https://www.7-zip.org/) | ZIP/ZIP64 tree and bounded stored/Deflate entry preview | ZIP variant/integrity contract, nested provenance, encrypted-entry policy; other families later | `app.scope.archive.001–002`, `app.scope.viewers.020` |
| Plain text | [VS Code editor](https://code.visualstudio.com/docs/editing/codebasics) | Streamed text, encoding detection, and [whole-file search results](README.md#whole-file-search-results) with bounded context, an overview and a Matches Only projection | Exact Go To, bookmarks, invisible characters, non-resident copy | `app.scope.text.002–005`, `app.scope.text.027–030` |
| Binary | [010 Editor templates](https://www.sweetscape.com/010editor/templates.html) | Known-structure report with raw-byte alternative | Semantic filter/compare, provenance, container previews, damage/security findings | `app.scope.binary.001–007`, `app.scope.binary.009`, `app.scope.binary.011–014`, `app.scope.viewers.020` |
| Hexadecimal | [010 Editor](https://www.sweetscape.com/010editor/manual/Compare.htm) | Mapped byte grid, inspector, search and entropy | Precise compare, structures, history/landmarks, checksum, large-file responsiveness, accessibility | `app.scope.hexa.001–022` |

The order for implementation is reader fidelity and common navigation on already registered
formats, then advanced inspection. New format selectors remain after those quality gates. The
reference products are feature evidence, not code or runtime dependencies.


## Shared controls and space in the reading view

| Readers | What can be shared | What earns space while reading |
| --- | --- | --- |
| PDF, PPTX, OpenDocument Presentation | One thumbnail gallery handles layout, scrolling, keyboard selection and focus. PDF supplies page previews and labels. Both presentation formats supply rendered slides and titles. | A mode selector appears when there are bookmarks or slide titles. A thumbnails-only outline starts with the first thumbnail. The navigation control owns the ordinal and total. PDF places export beside zoom in the footer, so a single page has no empty navigation bar. |
| XLSX, OpenDocument Spreadsheet | The same workbook surface uses the common page controls to step through visible sheets. | The grid starts with the column headers. The footer identifies the sheet and selection. In text mode the sheet name is already the document heading. The pager only appears when another visible sheet can be reached. |
| EPUB, Comic book | Both use the shared page steps. EPUB turns chapters and CBZ turns pages. Both accept a direct address from the counter. | The ordinal belongs in the navigation control. The book title identifies an EPUB across chapters. CBZ lets the embedded reader report on the current page. |
| DOCX, OpenDocument Text, RTF | One formatted reading page owns loading, the HTML view, its lifetime and the footer. Adapters choose document width, authored colors, outline and link handling. | Decoded document facts and notices about simplified content help explain the result. Styles and margins come from the document or its reader. |
| Markdown, Notebook | Both follow heading offsets through the same outline control. Markdown loads headings from a file and Notebook supplies headings from its generated text. | Markdown reports reading statistics. Notebook reports the number of cells. An authored heading identifies its Markdown cell. Output notices stay with their cells and technical metadata follows the last cell. |
| HTML, Markdown, EPUB, Code, Plain text | The same zoom control and gesture mapping handle Ctrl+wheel, Ctrl+plus/minus and reset. The two streamed editors also share their loading budget, look-ahead and paint guard. | Zoom stays with the adjustment. Code identifies the detected language and plain text reports encoding and reading position. |
| Image, Font | The shared page controls step through images or glyph ranges. The font reader also offers a character-block chooser in the lens. Image controls adapt separately for still images, image sets and animations. | An independent image reports its own dimensions once. A paused animation can report its frame delay. The font specimen chooses characters the selected face actually covers. |
| Video, Sound | Both transports use the same clock formatting, time-address parsing and validated Go to Time sheet, including relative jumps. | The transport shows elapsed and total time. The footer adds picture dimensions and frame rate, or sample rate, channels and bit depth. |
| Subtitles, MIDI | Both use the shared media-clock formatting. The transcript follows cues and the score uses musical positions. | The transcript opens on its first cue. Cue position, format and playhead time share the reading line. The score summary gives meter, tracks, notes and duration. |
| Table | The virtual grid reports selection and structure through the host reading line. | Column headers identify the data. The margin contracts when the columns need the width. File facts, focused row and column sum share one footer. |
| Archive, Binary, Hexadecimal | These readers use the host's search and inspection entry points. Archives reuse the registered reader for an opened entry. | Archive listing and entry preview have distinct contexts. Binary inspection identifies decoded structures and reveals history controls after navigation. Hexadecimal reports byte values and exact offsets, including selection bounds. |


## EPUB reader comparison

This focused comparison covers book reading and navigation. It excludes library management,
catalogues, sync services, conversion and editing features. Competitor editing, annotations and
TTS are comparison context only; none is a Swag Scope gap or target. Swag Scope's product gate
still requires bounded local reading in one executable with its own Swag implementation.

| Capability | Swag Scope | calibre E-book viewer | Thorium Reader 3.5.0 |
| --- | --- | --- | --- |
| Layout | Flow reading with three column widths and zoom; no book-level paged/flow mode | User-selectable paged and flow modes | Supports fixed-layout EPUB and mixed fixed/reflowable publications |
| Navigation and locations | EPUB 2/3 contents, spine chapters, local links, whole-book and chapter search, and session Back/Forward. Same-file app state resumes at a chapter and source offset; pixel scroll is the fallback where no text offset exists | TOC, Back/Forward, remembered last position, EPUB-embedded bookmarks and percentage/reference location addresses | Persistent bookmarks and annotations; EPUB CFI import/export is listed in the 3.2.1 release notes |
| Publication marks | Swag Scope does not edit or annotate publication content; this is an intentional product boundary | Text highlights with notes and colors, a per-book highlights panel and library-wide browsing (competitor feature, out of scope for Swag Scope) | Bookmarks and annotations with JSON/HTML export, EPUB CFI support and named highlight colors (competitor feature, out of scope for Swag Scope) |
| Audio | Plays authored EPUB Media Overlay SMIL audio clips and follows their text fragments | TTS read-aloud using Piper or operating-system speech, with spoken word/sentence highlighting (comparison only; out of scope for Swag Scope) | Media Overlay playback and TTS fallback; configurable sentence/word highlights and playback-speed controls (TTS is out of scope for Swag Scope) |
| Accessibility | Does not present EPUB accessibility metadata as a reading feature | Displays declared EPUB accessibility information | Displays EPUB accessibility metadata and reports screen-reader support for the reading view |

## Proposed EPUB update order

Rendition metadata is now retained in the read-only book model: package default layout, per-spine
overrides, fixed viewport dimensions (including device dimensions) and progression direction. A
generated mixed-publication fixture covers those values. The reader does not yet render fixed or
paginated layouts.

1. Add real pagination to the shared HTML layout path, opt-in for EPUB. Build page boundaries from
   the existing laid-out line boxes, compose the visible pages horizontally, and use the same
   fragment mapping for paint, hit testing, search, links and reading-position restore. Keep the
   current flow renderer pixel-identical by default. Start with ordinary block/inline text; route
   tables, floats, positioned content, nested scrolling regions and oversized replacements back to
   flow with a clear per-chapter reason until their fragmentation rules are supported. A
   PageUp/PageDown viewport step alone does not satisfy this parity item.
2. Expose a reader-owned Flow/Paged choice for reflowable chapters and honor fixed-layout pages as
   authored. Preserve chapter, mode and logical source location in app-owned, identity-checked resume
   state; keep TOC, landmarks, search, footnote return and Back/Forward usable in either mode.
3. Validate both layouts with functional tests for page bounds, passage restoration, fixed-layout
   aspect/viewport, mixed-spine transitions and progression direction. Add and review a focused EPUB
   paged golden; keep existing flow goldens unchanged.
4. Improve authored Media Overlay playback: visually track the active text cue while playing the
   EPUB's supplied audio. This displays authored cues; it does not generate speech.

5. Investigate lazy extraction after defining how EPUB-relative CSS, image, font and footnote
   resources stay available and bounded. Do not defer package members until that resource contract
   is clear.

These are viewer changes only. They do not add content editing, note/annotation creation, or TTS.

The comparison sources are the [calibre E-book viewer manual](https://github.com/kovidgoyal/calibre/blob/master/manual/viewer.rst),
[Thorium Reader 3.5.0 release notes](https://github.com/edrlab/thorium-reader/blob/v3.5.0/changelogs/CHANGELOG-v3.5.0.md),
and [Thorium Reader 3.2.1 release notes](https://github.com/edrlab/thorium-reader/blob/v3.2.1/changelogs/CHANGELOG-v3.2.1.md).
The Thorium notes record configurable Media Overlay/TTS highlighting, speech speed controls,
fixed-layout improvements, EPUB accessibility metadata and screen-reader fixes in 3.5.0; the
3.2.1 notes describe Media Overlay playback with TTS fallback and bookmark/annotation export.
Thorium's [current development package metadata](https://github.com/edrlab/thorium-reader/blob/develop/src/package.json)
identifies 3.6.0-beta.1; this comparison uses the versioned 3.5.0 release notes for verifiable
released-feature claims.
Calibre's manual documents paged/flow layout, persistent EPUB bookmarks and locations, search,
highlights and TTS read-aloud. Marks and speech are documented only to make the comparison clear;
they are not recommendations for Swag Scope. Reference products are feature evidence, not code or
runtime dependencies.
