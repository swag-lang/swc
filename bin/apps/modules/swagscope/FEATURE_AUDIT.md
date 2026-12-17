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
| HTML | [Firefox Reader View](https://support.mozilla.org/en-US/kb/firefox-reader-view-clutter-free-web-pages) | Offline safe-subset render, Reader View toggle, plus Code and text alternatives | Encoding override, resource diagnostics, DOM/source mapping, broader layout fidelity | `app.scope.html.001–006`, `std.gui.html` |
| Code | [VS Code editor](https://code.visualstudio.com/docs/editing/codebasics) | Streamed colored source, foldable outlines for strict JSON, XML, TOML and INI, a file and hunk outline for unified patches, and [whole-file search results](README.md#whole-file-search-results) | Language symbol outline, general folding, minimap, exact full-file selection, language/encoding diagnostics | `app.scope.code.001–003`, `app.scope.code.005–008`, `app.scope.text.005` |
| Markdown | [Typora](https://support.typora.io/Markdown-Reference/) | Rendered document, source alternative and heading outline | Nested blocks, cross-window references, exact search, fragment/footnote navigation, source sync, optional diagrams | `std.gui.markdown.002–012`, `app.scope.markdown.001–004` |
| Notebook | Jupyter notebook format | Static Markdown cells, code and safe output previews (PNG/JPEG, flat tables), kernel and metadata display, navigable cell headings | Cell search; interactive kernel and rich MIME execution are outside the reading model | `app.scope.notebook.001–004` |
| Subtitles | [Subtitle Edit](https://github.com/SubtitleEdit/subtitleedit/blob/main/docs/features/audio-visualizer.md) | Cue transcript with overlap ruler, minimum-duration filter, Inspect Cue with WebVTT settings, reading speed and normalized-transcript export | Styled/source modes, media synchronization, waveform context | `app.scope.subtitle.002`, `app.scope.subtitle.003`, `app.scope.subtitle.005` |
| Image | [XnView MP](https://www.xnview.com/en/image-viewer/) and [Gwenview](https://docs.kde.org/trunk_kf6/en/gwenview/gwenview/introduction.html) | Raster/SVG view for the registered decoders (including JPEG 2000, JPEG XL, JPEG XR, HEIF, AVIF and camera RAW previews or sensor decoders), transform, zoom, pixel probe, page/layer/frame navigation, ICC identity and metadata | Histogram and metadata tree, HDR handling, animation timestamps, raw-versus-sensor choice, compare, huge-image behavior | `app.scope.image.001–007`, `app.scope.image.009–010`, `app.scope.image.016–017`, `std.pixel.image` |
| Video | [VLC](https://docs.videolan.me/vlc-user/desktop/3.0/en/basic/settings/adjustmentsandeffects.html) and [mpv](https://mpv.io/manual/stable/) | Native decoded playback with timeline, subtitles, A-B loop, Go to Time, chapter marks, frame export and color declarations for MP4/MOV, MKV/WebM (H.264, H.265, MPEG-4 Part 2, VP8), AVI, MJPEG and Y4M | VP9 and AV1 decoding in WebM/Matroska, sound-only fallback and alternate picture-track selection, HDR/tone mapping, deinterlace, performance path | `app.scope.video.001–013`, `app.scope.video.015–016`, `std.video` |
| PDF | [Okular](https://docs.kde.org/stable_kf6/en/okular/okular/index.html) and [Acrobat Reader](https://helpx.adobe.com/uk/acrobat/using/reading-pdfs-reflow-accessibility-features.html) | Pages, thumbnails, text search/selection, bookmarks, annotation appearances, an inventory of annotations, forms, attachments, layers and signatures, attachment and image extraction, region copy, presentation mode, link history, RC4/AES-128 documents with an empty password | Password prompt and AES-256, facing pages, interactive rotation, signature verification, layer toggle, reflow, accessible order, region/table export, OCR | `app.scope.pdf.001`, `app.scope.pdf.003–004`, `app.scope.pdf.006–007`, `app.scope.pdf.009–010`, `app.scope.pdf.012`, `std.gui.pdf` |
| Sound | [VLC](https://docs.videolan.me/vlc-user/desktop/3.0/en/basic/playback.html) | Native decoded playback, waveform, loop, and ID3/FLAC/Vorbis/Opus tags with artwork for WAV, AIFF, FLAC, MP3, AAC, AC-3, E-AC-3, DTS and Ogg | Audio-only MP4/Matroska (`.m4a`, `.mka`), ReplayGain, channel/frequency/loudness probes, output diagnostics | `app.scope.audio.001–011`, `std.audio` |
| Font | [FontForge metrics view](https://fontforge.org/docs/ui/mainviews/metricsview.html) | TrueType and CFF OpenType specimen with editable sample text, a face chooser for collections, glyph lookup by identifier or name, character map; the engine also reads CFF2 and COLR | Variable-axis controls, shaping, kerning, glyph detail view, WOFF registration | `app.scope.font.002–012`, `app.scope.font.014`, `std.truetype` |
| MIDI | [Synthesia](https://www.synthesiagame.com/support/guide/displaySheetMusic) | Zoomable piano roll with track lanes (channel, key range), tempo changes, General MIDI instrument and percussion names, musical positions and keyboard note selection | Playback, exact event navigation, automation lanes, optional interpreted score | `app.scope.midi.001–014` |
| 3D model | [Khronos glTF Sample Viewer](https://github.com/KhronosGroup/glTF-Sample-Viewer) | glTF/GLB and OBJ scenes with metallic-roughness shading, orbit camera and camera commands, animation, diagnostic inspection views, counts, thumbnails and HDR sky lighting | STL and PLY importers, node tree, standard views | `app.scope.model.001–011`, `std.prism` |
| Table | [Modern CSV](https://www.moderncsv.com/documentation/basics/) | Virtualized CSV/TSV grid up to 32 MiB with delimiter detection, column sort, header toggle, column frequencies and type profile, row copy and Go to Row | Streamed huge files, dialect corrections, filter/freeze/hide, range selection and export | `app.scope.table.001–010` |
| RTF | [Word Read Mode](https://support.microsoft.com/en-gb/word/read-documents-in-word) | Formatted prose, simple tables, PNG/JPEG pictures, font sizes, colors and highlights, and Windows-1250/1251/1252/1253 text | Named styles and lists, headers/footers, notes, fields, pagination, complex tables, EMF/WMF, East Asian and OEM code pages | `app.scope.rtf.001–003`, `app.scope.rtf.006` |
| DOCX | [Word Read Mode](https://support.microsoft.com/en-gb/word/read-documents-in-word) | Styled prose and lists; nested tables and vertical merges; bounded inline images; per-section page geometry; first, even and default headers and footers; tracked changes with navigation; comment ranges; navigable footnotes, endnotes, bookmarks and safe HTTP(S)/mailto links | Multi-column sections, odd/even section starts, automatic footnote overflow, revisions in headers/footnotes/comments, complex table/drawing fidelity, search and restore | `app.scope.docx.001–006`, `app.scope.docx.008–010` |
| OpenDocument Drawing | [LibreOffice Draw Guide](https://books.libreoffice.org/en/DG75/DG75-DrawGuide.pdf) | Fitted `.odg` and `.fodg` pages, named outline, text frames, unbounded groups with absolute child bounds, nested translations, common vector primitives and freeform polygons, straight connectors, filled regular polygons, standard custom triangles/diamonds/pentagons/hexagons/stars/octagons/parallelograms/trapezoids/crosses/arrows, common flowchart nodes, solid paint, raster pictures, visible layers and static masters | Bounded groups, rotated or scaled groups and shapes, paths, stroked or self-intersecting freeform polygons, advanced shapes, bitmap backgrounds, curved or multi-segment connectors, complex stroke effects and exact font metrics | `app.scope.odg.001–004` |
| OpenDocument Presentation | [LibreOffice Impress Guide](https://books.libreoffice.org/en/IG75/IG75-ImpressGuide.pdf) | Slides with masters and static master shapes, gradients, hatches, dashes, line markers, paths, rotated shapes, speaker notes and a thumbnail gallery | Charts, static tables, deck search, deferred loading, placeholder geometry, animation | `app.scope.odp.001–003` |
| OpenDocument Spreadsheet | [LibreOffice Calc Guide](https://books.libreoffice.org/en/CG75/CG75-CalcGuide.pdf) | Sheets and displayed values with number styles in seven languages, charts (column, bar, line, scatter, combinations), cell annotations, frozen splits and view settings | Database and named ranges, stored filter criteria, non-chart drawings, exact font metrics, `.fods` | `app.scope.ods.001–003` |
| OpenDocument Text | [LibreOffice Writer Guide](https://books.libreoffice.org/en/WG75/WG75-WriterGuide.pdf) | Paragraphs, lists, tables, pictures, master-page columns, text sections, anchored frames and math projection | Repeated headers/footers, notes joined to source ranges, tracked changes, landscape section transitions | `app.scope.odt.001–004` |
| XLSX | [Excel](https://support.microsoft.com/en-gb/excel/get-started/freeze-panes-to-lock-rows-and-columns) | Sheets with authored widths, merges, styles and number formats; freeze panes, autofilter, charts, shapes and pictures, conditional formats, sparklines, pivots, validation, notes, search and print pages | Formula search and evaluation, defined names, print areas and titles, Calc-exact column widths | `app.scope.xlsx.001–005`, `app.scope.xlsx.026–028` |
| PPTX | [PowerPoint Reading View](https://support.microsoft.com/en-us/powerpoint/how-certain-features-behave-in-web-based-powerpoint) | Positioned shapes, groups, custom geometry, tables, gradients, theme/layout/master inheritance, speaker notes, thumbnail gallery, cached charts and print pages | Full-screen reading, deck-wide search, combination charts, lazy loading, hidden-slide identity, animation, legacy `.ppt` | `app.scope.pptx.002`, `app.scope.pptx.004–006`, `app.scope.pptx.010–012` |
| EPUB | [calibre viewer](https://manual.calibre-ebook.com/viewer.html) and [Thorium Reader](https://thorium.edrlab.org/) | EPUB 2/3 TOC; EPUB 3 landmarks; ordered XHTML spine; book/chapter search; session-only return bookmark and Back/Forward history; flow columns/zoom; Flow or Paged layout for reflowable chapters; fixed-layout pages at their authored viewport with mixed spines returning to Flow; authored SMIL audio playback; same-file chapter/source-offset resume; marked footnote/endnote navigation with reference return | Two-page fixed spreads; print-page labels; named locations; accessibility metadata; CJK and vertical writing; finer line-level restore across reopen; resource-aware lazy extraction; visual SMIL cue tracking | `app.scope.epub.001–009`, `app.scope.viewers.003` |
| Comic book | [OpenComic](https://github.com/ollm/OpenComic) | Natural-order CBZ pages, page jump, ComicInfo.xml, right-to-left reading, page and direction resume, Explorer thumbnail | Spreads, continuous scroll, page thumbnails, named bookmarks, CBR | `app.scope.comic.001–003` |
| Archive | [7-Zip](https://www.7-zip.org/) | ZIP/ZIP64 tree and bounded stored/Deflate preview, TAR (ustar and PAX) with link targets, GZIP, tar.gz, tar.zst and the outer members of `.deb`, with a shared preview pool and provenance | xz, 7z, RAR, bzip2, CAB and cpio decoders, inner `.deb` TAR browsing, ZIP UTC times, encrypted-entry policy | `app.scope.archive.001–011`, `app.scope.viewers.020` |
| Plain text | [VS Code editor](https://code.visualstudio.com/docs/editing/codebasics) | Streamed text, encoding detection (UTF-8, UTF-16/32, Windows-1252), persisted bookmarks, whitespace and line-end marks, log follow and navigation, and [whole-file search results](README.md#whole-file-search-results) with bounded context, an overview and a Matches Only projection | Exact distant Go To, legacy encodings, control-character and BOM marks, non-resident copy | `app.scope.text.003–005`, `app.scope.text.027–030`, `app.scope.text.046` |
| Binary | [010 Editor templates](https://www.sweetscape.com/010editor/templates.html) | Structure reports for PE/COFF, ELF, Mach-O, WebAssembly, `ar`, ZIP, RIFF, MIDI, sfnt, ICO, PNG, SCC, CFB, SQLite, DICOM (with pixel preview), DjVu, DXF, `.eml`, XPS, VSDX and MSPDI, with a raw-byte alternative | MP4/Matroska box trees, SQLite records, ASN.1/X.509, Java class/DEX, ISO 9660, address spaces, findings and field filters, compare | `app.scope.binary.001–007`, `app.scope.binary.009`, `app.scope.binary.011–014`, `app.scope.binary.016–024`, `app.scope.viewers.020` |
| Hexadecimal | [010 Editor](https://www.sweetscape.com/010editor/manual/Compare.htm) | Mapped byte grid, inspector, search with wildcards and ranges, entropy and byte map, CRC and MD5/SHA digests, bookmark, accessibility tree | Range compare and alignment, named bookmarks and state restore, overview minimap, multi-range selection, byte export | `app.scope.hexa.001–005`, `app.scope.hexa.007–008`, `app.scope.hexa.010–016`, `app.scope.hexa.019–023` |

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
| Layout | Flow or Paged layout with three column widths and zoom; fixed-layout pages use their authored viewport and a mixed spine returns to Flow for reflowable chapters | User-selectable paged and flow modes | Supports fixed-layout EPUB and mixed fixed/reflowable publications |
| Navigation and locations | EPUB 2/3 contents, spine chapters, local links, whole-book and chapter search, and session Back/Forward. Same-file app state resumes at a chapter and source offset; pixel scroll is the fallback where no text offset exists | TOC, Back/Forward, remembered last position, EPUB-embedded bookmarks and percentage/reference location addresses | Persistent bookmarks and annotations; EPUB CFI import/export is listed in the 3.2.1 release notes |
| Publication marks | Swag Scope does not edit or annotate publication content; this is an intentional product boundary | Text highlights with notes and colors, a per-book highlights panel and library-wide browsing (competitor feature, out of scope for Swag Scope) | Bookmarks and annotations with JSON/HTML export, EPUB CFI support and named highlight colors (competitor feature, out of scope for Swag Scope) |
| Audio | Plays authored EPUB Media Overlay SMIL audio clips and follows their text fragments | TTS read-aloud using Piper or operating-system speech, with spoken word/sentence highlighting (comparison only; out of scope for Swag Scope) | Media Overlay playback and TTS fallback; configurable sentence/word highlights and playback-speed controls (TTS is out of scope for Swag Scope) |
| Accessibility | Does not present EPUB accessibility metadata as a reading feature | Displays declared EPUB accessibility information | Displays EPUB accessibility metadata and reports screen-reader support for the reading view |

## Proposed EPUB update order

Rendition metadata is now retained in the read-only book model: package default layout, per-spine
overrides, fixed viewport dimensions (including device dimensions) and progression direction. A
generated mixed-publication fixture covers those values. The reader now has a Paged mode for
reflowable chapters and renders fixed-layout pages at their authored viewport (steps 1 to 3
below are largely delivered; two-page spreads remain open). Steps 4 and 5 are still open.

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
