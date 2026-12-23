# Exploring embedded content in Swag Scope

The Explorer should open a readable child in the same viewer whether the bytes come from a folder,
an archive, a document, or another container. An embedded item can itself be a container. Its
breadcrumb, history, and context menu should work at any depth.

## Contents of a document

A file that holds other files keeps its own viewer by default. `Explore Contents`
(`scope.file.exploreContents`, Alt+Down) lists what it holds, and the same command returns to the
document. The caption shows it as a toggle beside View As when the open document has contents, and
every file menu offers it for the formats that can. It also works on a member of an archive.

[contents.swg](../../bin/apps/modules/swagscope/src/viewers/archive/contents.swg) presents these
contents as the members of an archive. Thumbnails, extraction, dragging, external opening, tabs,
history and nesting therefore need nothing of their own. A format adds one collector, which offers
its items in a stable order; listing, reading one item and the probe behind the caption button all
run through it.

| Source | Contents |
| --- | --- |
| EXE, DLL and other PE files | Icons and cursors with every size, bitmaps, manifests, pages, fonts and custom resources |
| MSI, DOC, XLS, PPT | Streams of an installer, pictures of a document |
| DOCX, PPTX, EPUB and other packages | The files of the package |
| EML, MSG, TNEF | Attachments |
| PDF | Attachments and page images |
| RTF, notebooks, HTML, Markdown, SVG | Embedded pictures |
| MP3, FLAC, M4A, MP4, MKV | Cover art, and the attachments of a Matroska file |
| GLB, glTF, FBX | Objects, and the textures of GLB, glTF and binary FBX |
| OBJ, STL, USD, COLLADA, 3D Studio | Objects |
| USDZ, 3MF | The files of the package, and its objects |
| SCC | Chunks |

The objects of a 3D scene are the nodes that place a mesh. The `Objects` folder follows the hierarchy:
a folder for a group, a file for an object, and both for an object that holds others. When a scene has
objects, its embedded textures move to a `Textures` folder; a scene of a single object lists its textures
alone. [contents.scenes.swg](../../bin/apps/modules/swagscope/src/viewers/archive/contents.scenes.swg)
converts an object to USDZ when it is previewed, opened or extracted, so its size is not listed. The
object keeps its place, materials, textures, skin and animation. Lights, cameras and the environment
stay out. The whole scene is imported once and shared while the Explorer shows it.

Not listed yet: SVG outputs of a notebook, embedded data of a text FBX, and the EMF or WMF
drawings of an older Office document.

## What Scope supports today

This audit covers all 28 file plugins and the Disk Usage location plugin in the
[viewer registry](../../bin/apps/modules/swagscope/src/viewerpluginregistry.swg). It also covers
the [Binary format dispatch](../../bin/apps/modules/swagscope/src/viewers/binary/document.swg)
and the formats registered at runtime by the image, audio, video, and model modules. It is a
source inventory. The existence of a selector, a signature, a report, or a decoder does not by
itself establish that a format can be opened as an Explorer location. Listed capabilities are
subject to the reader's supported variants and limits.

| Explorer source | Current capability and remaining work |
| --- | --- |
| Local files and [Swag File Store](../../bin/apps/modules/swagscope/src/explorer.swg) | Both have Explorer listings and open entries in normal viewers. File Store already has a distinct location and object identity. Both belong behind the same navigation contract as container children. |
| [Archives](../../bin/apps/modules/swagscope/src/viewers/archive/viewer.swg) | Existing listing and on-demand file access for ZIP/ZIP64, TAR, GZIP, bzip2, xz, Zstandard, 7z, RAR, CAB and cpio, with compressed-TAR aliases. Readable entries can open in a Scope viewer or be copied out. Coverage differs by compression method, archive variant and entry type. |
| ZIP-based packages | JAR, WAR, Android APK, AAR, WHL, NuGet, VSIX, XPI, EPUB, CBZ and several Office packages are eligible for the ZIP path. A CRX selector alone does not establish support for its wrapper. Check the package structure before advertising an alternate Explorer view. |
| Linux packages and native libraries | Debian DEB already lists its outer members. Following their payloads into nested TAR trees remains work. RPM and Alpine APK need their own format checks and adapters. Binary reports Unix AR libraries, including many `.a` or `.lib` files. An object member can open in Binary when its bytes can be supplied as an object source. |
| Optical images | The Archive reader handles ISO 9660 and Joliet. Its existing listing can become a source adapter. UDF and other optical layouts require separate capability checks or readers. |
| Virtual disks, partitions and raw filesystems | No Explorer reader was found for VHD/VHDX, VMDK, QCOW2, partitioned raw images, or standalone NTFS volumes. A read-only disk adapter must map logical block ranges, then pass them to a partition or filesystem reader. NTFS, FAT/exFAT and other filesystems warrant independent readers and tests. The mounted-volume MFT/USN index and the Disk Usage plugin serve live locations. |

Archive decoder and variant limits are tracked in the [archive backlog](../../backlog/app.scope.archive.md).

## Files with components

| Registered viewer or reader | Existing evidence and candidate children |
| --- | --- |
| DOCX, XLSX, PPTX | The package readers already resolve parts and the viewers display images and drawings. Expose original media, embedded workbooks or OLE payloads when the part is readable. Pages, sheets and slides remain viewer destinations. The PPTX plugin also selects PPSX, PPTM, POTX and POTM, plus legacy PPT, PPS and POT. Check the container and relationships for each variant. Keep the rendered view as the default. |
| ODT, ODS, ODP, ODG | The OpenDocument package readers already render the documents. Offer images and embedded objects from supported package parts. FODG is flat XML; its embedded values need a format-aware adapter. |
| EPUB, Comic | EPUB already reads ZIP parts for chapters and covers. CBZ reads page images from ZIP. Both can offer original assets through the same path as an archive while retaining their reading views. Other comic wrappers need format and codec validation. |
| PDF | The [component inventory](../../bin/apps/modules/swagscope/src/viewers/pdf/components.swg) already enumerates attachments and page-image occurrences. Attachment reads and image export can feed viewer actions. Preserve attachment bytes. Describe a decoded image as a rendered image when the original PDF stream alone is insufficient to open it. Pages and layers remain viewer destinations. |
| RTF, Notebook | [RTF](../../bin/apps/modules/swagscope/src/viewers/rtf/document.swg) already reads bounded raster pictures. [Notebook](../../bin/apps/modules/swagscope/src/viewers/notebook/viewer.swg) already reads saved outputs and Markdown attachments. Expose readable raster and typed output bytes; cells remain destinations within the notebook. RTF object payloads require separate verification. Browsing a notebook can use saved data with no kernel. |
| Html, MarkdownText | Valid embedded data such as a typed data URL or inline SVG can become an item when the adapter supports it. A link or a reference to a local or remote asset is a separate destination. |
| Picture | [Pixel](../../bin/std/modules/pixel/src/image/decode/decode.swg) supplies the codec registry. ICO/CUR variants, TIFF pages, GIF/APNG/WebP/MNG and other decoded animation frames, HEIF items, camera RAW previews, PSD/XCF layers, EXR parts, FITS image units, and DDS/KTX2 texture surfaces require type-specific capabilities. Some decoders return a single raster or composite. That alone establishes neither layer listing nor independent child reads. Picture also selects SVG/SVGZ. JPEG and other still pictures are usually leaves, but can include thumbnails, previews, or metadata. Pixel knows [EXIF GPS fields](../../bin/std/modules/pixel/src/image/exif.swg). Opening the same source bytes retains its metadata for the image viewer; a GPS map is additional viewer work. |
| Film, Sound | [Video](../../bin/std/modules/video/src/decode) registers ISO Base Media (MP4/MOV and relatives), Matroska (MKV/WebM/MKA), AVI, Y4M, MJPEG and raw H.264/H.265. MP4 and Matroska offer track selection. Tracks belong to the media timeline unless an adapter supplies a standalone representation. Matroska attachments, cover art, subtitle payloads and ISO Base Media items need explicit capabilities. The Matroska reader identifies the attachments element; it has no attachment action. Sound selects M4A/M4B/MKA and [Audio's registry](../../bin/std/modules/audio/src/file/soundfile.swg) of WAV, AIFF, FLAC, MP3, AAC, AC-3, E-AC-3, DTS and Ogg. Tagged artwork is a candidate where the source exposes the image. An elementary stream typically has no standalone child files. |
| Model | [Prism's importers](../../bin/std/modules/prism/src/import) register glTF/GLB, USD, OBJ, FBX, COLLADA, 3D Studio, 3MF, STL and PLY. glTF/GLB can supply images from embedded buffers or data URIs. Referenced textures, buffers and OBJ sidecars are separate sources. Nodes that place a mesh are exported to USDZ on demand. Materials and animations are logical destinations. |
| Typeface, Midi | The font viewer selects TTF, TTC, OTF and WOFF. Faces in a collection, glyphs and font tables can be inspected with the appropriate viewer operation. Binary also recognizes font structures and WOFF2 has an explicit selector. MIDI tracks are logical destinations and may need a generated MIDI export if opened separately. |
| Code, PlainText, Captions, Table, Trace | Source code, text, standalone subtitles, CSV/TSV/TAB, and Perfetto traces primarily expose structured parts of one document. Use their existing line, row, cue or event navigation. A child merits an Explorer entry when there is a readable, independently typed payload. Hex remains a byte-level fallback. |

The built-in image registry also covers BMP/DIB, TGA, JPEG, QOI, WBMP, XBM, SGI, XWD, DPX,
Cineon, RLA, XPM, PES/PEC, PICT, Photo CD, WPG, JPEG 2000, JPEG XR, JPEG XL, SFW, Netpbm,
PCX, Sun Raster and Radiance HDR. Scope registers AVIF and HEIF through Video. Treat these
as image sources first. Where a file carries an additional preview, resolution, page or
item, expose it only through the reader that understands that format's boundaries.
[Built-in image registry](../../bin/std/modules/pixel/src/image/decode/decode.swg#L325)
[Scope image registration](../../bin/apps/modules/swagscope/src/viewers/image/viewer.swg#L5)

The Binary plugin also has its own formats and format-specific readers.

| Binary family | Existing evidence and candidate children |
| --- | --- |
| Swag Chunk Container | The [SCC report](../../bin/apps/modules/swagscope/src/viewers/binary/format.scc.swg) enumerates the manifest and chunks. The [preview reader](../../bin/apps/modules/swagscope/src/viewers/binary/preview.swg) already reads capture image chunks. Use manifest references, chunk identifiers and roles to expose every supported typed payload. Check the container signature because `.scc` can also mean a caption file. Capture media stored beside a container remains a separate source. |
| PE, COFF, ELF, Mach-O, WASM | [PE reporting](../../bin/apps/modules/swagscope/src/viewers/binary/format.pe.swg) walks Windows resources in executables, libraries and drivers. One PE icon group should open as one ICO with its variants. Bitmap, cursor, manifest and other typed resources can follow. Object sections, WASM custom sections and Mach-O slices need independent capability checks. Inspecting executable contents does not run them. [Microsoft icon resources](https://learn.microsoft.com/en-us/windows/win32/menurc/resource-file-formats#cursor-and-icon-resources) |
| CFB, mail and projects | CFB reports directory streams in legacy Office, installer and other OLE containers. An MSI inventory does not imply access into embedded CABs. The [EML](../../bin/apps/modules/swagscope/src/viewers/binary/format.eml.swg), [MSG/OFT](../../bin/apps/modules/swagscope/src/viewers/binary/format.msg.swg) and [TNEF](../../bin/apps/modules/swagscope/src/viewers/binary/format.tnef.swg) readers retain attachment data for export. Typed attachments and nested messages can reuse it. Project XML reports tasks, resources and assignments as document destinations. |
| XPS/OXPS and VSDX | The [XPS](../../bin/apps/modules/swagscope/src/viewers/binary/format.xps.swg) and [Visio](../../bin/apps/modules/swagscope/src/viewers/binary/format.vsdx.swg) reports already resolve ZIP package parts. Images and font parts can be exposed where readable, with pages and diagrams remaining document destinations. |
| SQLite and GeoPackage | The [catalog reader](../../bin/apps/modules/swagscope/src/viewers/binary/format.sqlite.catalog.swg) inspects database structure. Tables and views are query destinations. A declared tile or typed blob could be a child via a dedicated adapter. |
| DICOM, DjVu, DXF and chunked inspection | Binary inspects [DICOM](../../bin/apps/modules/swagscope/src/viewers/binary/format.dicom.swg) and can render some pixel data. DjVu reports its chunk inventory and DXF can generate drawing previews. Rendered frames and pages are viewer destinations; encoded payloads need their own readable item contract. PNG, RIFF and icon reports describe byte structures, including items also handled by dedicated viewers. A report selector such as `.pdb`, `.class`, `.dex`, `.ps`, `.eps`, or `.winmd` alone does not establish a readable child. |

## Explorer and viewer contract

1. Each source lists children lazily and returns a stable child identifier, display name, precise
   type when known, and capabilities. An identifier includes its parent source and revision.
   Duplicate names and targets captured before a refresh must remain unambiguous.
2. Resolve and open a child through the existing viewer registry. Give the viewer bounded reads
   or a seekable content source, with access to relative siblings where a format needs it. A
   compressed member can decode on demand. A legacy path-only viewer can use a managed cache
   during migration. Export and opening in another app may require a filesystem copy.
3. Use the same named actions from Explorer, Lens and commands. Open in a Scope viewer by
   default; allow location navigation for directories and a deliberate Explore Contents action
   for documents. Show Open With, Copy, Reveal or Export when the item and source can perform the
   operation. Carry the typed location across tabs, split views, bookmarks and Back/Forward.
4. Report unavailable capabilities at the entry. Enforce reader bounds, cancel work when a view
   closes, and avoid eagerly decoding an entire file or directory tree. Enumeration must not run
   macros, notebooks, executables or scripts, follow external references, or write beside a source.

The first end-to-end fixtures should cover an archive member, a DOCX image retaining EXIF, an SCC
chunk, a PE icon group, an ISO member and a PDF or mail attachment. Also cover a nested archive,
duplicate names, replacement of an open container, and cancellation of an expensive read. VHD
and raw NTFS are additional fixtures when their block and filesystem readers exist. These fixtures
exercise the contract; any format with a qualifying payload can implement it.

Implementation is tracked in [app.scope.archive.014](../../backlog/app.scope.archive.md#appscopearchive014--explore-embedded-items-through-the-standard-viewers).

## Verification

The Release checks for this inventory passed 71 tests across the Archive, Binary, PDF, DOCX and
EPUB suites. They cover archive decoding, Debian packages, binary reports, MIME attachment export,
compound files, Visio packages, PDF components, DOCX drawings and EPUB covers. The separate 44-test
Archive, Explorer menu and provenance run exercised the new archive member actions, including
opening a text member in its viewer. These runs cover existing readers and archive navigation.
The rest of the matrix records inspected capabilities and work still needed.
