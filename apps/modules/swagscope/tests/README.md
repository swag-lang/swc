# Swag Scope test fixtures

All immutable test inputs live under `tests/fixtures/<extension>/`. Keep each fixture in the folder named for its file extension, use a lowercase kebab-case name that describes its contents or test case, and retain the real extension. Tests refer to each fixture by its extension-qualified relative path below `fixtures`, through `scopeTestFixturePath`.

Fixtures generated for the repository use the repository licence. Any special real-world fixture, its source, licence, changes and checksum are documented below.

# Swag Scope fixture sources and licences

## Repository-generated fixtures

`json/trace-dispatch.json` records a synthetic telemetry handoff across four tracks. It
contains a chain, reused scoped IDs, bound slices and missing endpoints. The native
`perfetto-trace/trace-forward.perfetto-trace` uses standard Perfetto TrackEvent descriptors
and flow IDs to connect three synthetic events, with one direct link that bypasses the middle
event. Both fixtures are authored for this repository.

`ts/mpeg2-clip.ts` is an MPEG transport stream of FFmpeg 6.1.1's synthetic `testsrc2` picture, made with
`-f lavfi -i testsrc2=s=64x48:r=25:d=0.4 -c:v mpeg2video -g 5 -bf 0 -q:v 12 -bitexact -threads 1 -f mpegts`,
SHA-256 `6c35282d421e5afe67ac6b3f7862409075e9140c5147eff4965e67978105135b`. `ts/area.ts` is TypeScript,
written for this repository.

These two hold sound alone, in a container of films. FFmpeg 6.1.1 made them from its synthetic sine of 440 Hz with
`-c:a libmp3lame -b:a 64k -ac 1 -bitexact -f flv` and `-c:a mp2 -b:a 64k -ac 1 -bitexact -f mpegts`.
`mxf/generated-sound.mxf` is the fixture `generated-mxf-sound.mxf` of the video module.

| Fixture | SHA-256 |
| --- | --- |
| `flv/ffmpeg-sine-mp3.flv` | `36d217a4ad3f0f1614251432fe65df69e03f53d4eb493adb8420b835bb7896d5` |
| `ts/ffmpeg-sine-mp2.ts` | `1024e2c4a5990eff8e813e6d8a0bbfb7f6183fa8dc3a23586bdb09a878b3e7d8` |
| `mxf/generated-sound.mxf` | `1e582292e7ac036488a3733aec55c1a7561080ccb101d9d212ce3291c4e55304` |

`sfs/media-demo.sfs/` is a browsable Swag File Store fixture. Open the directory in Swag Scope's
Explorer. Its `catalog.sfs` indexes 16 media and document items and five virtual folders, including
an empty folder and a folder nested under Videos. The readme item references `basin.png` and
`survey-flight.mp4` by GUID.

The media bytes are copied from the repository fixtures below into separate SCC objects. Each item
indexes its media category as a tag and its format and byte count as properties. The fixtures retain
the source files' licences.

| Virtual folder | Items and original fixtures |
| --- | --- |
| Images | `png/sample.png`, `jpg/progressive.jpg`, `gif/imageset-animation.gif`, `webp/imageset-animation.webp`, `qoi/sample.qoi`, `svg/watershed-map.svg` |
| Videos | `mp4/synthetic-field.mp4`, `mp4/ffmpeg-h264-baseline.mp4` |
| Videos/Containers | `mkv/ffmpeg-h264-two-aac.mkv`, `avi/sample.avi` |
| Audio containers | `m4a/sine-aac.m4a`, `mka/sine-aac.mka`, `mka/sine-flac.mka`, `m4b/chapters.m4b`, `mka/chapters.mka` |
| 3D meshes | `stl/tetrahedron.stl`, `ply/tetrahedron.ply`, `usda/tetrahedron.usda`, `usdz/tetrahedron.usdz`, `dae/tetrahedron.dae`, `zae/tetrahedron.zae`, `3ds/tetrahedron.3ds` |
| Documents | `txt/field-notes.txt`, `csv/sample.csv`, `json/document.json`, `srt/sample.srt`, `txt/comprehensive.txt` |
| Store root | `md/sample.md` |

`glb/scene.glb` is a binary glTF 2.0 scene authored for Swag Scope's 3D model viewer. It places
two nodes: a unit cube with a copper metallic material, turned 45 degrees around Y, and an
octahedron of radius 0.6 with a blue dielectric material. Positions, flat normals and 16-bit
indices are written by a repository script; the scene has 20 triangles and no texture. The
fixture is covered by this repository's licence.

- SHA-256: `b96cb0fe3f731b4497d4a9b75a2d1855606c7855ea2551371c6e099d78566a8e`

`zip/project.zip` is a deterministic ZIP bundle authored for Swag Scope's archive reader. Its
fictional field-survey project has seven UTF-8 files: a root README and fixture licence, nested
site configuration, observation data, handling notes, and source/catalog files. The archive uses
Deflate compression at level 6, fixed timestamps (`2020-01-02 03:04:06`), and Unix regular-file
permissions (`0644`) so it is reproducible. The UTF-8 source text is authored in this document's
listed file order and written with Python's `zipfile.ZipFile`/`ZipInfo`. All content is generated
for this repository, including the embedded MIT License; the fixture is covered by this
repository's licence.

- SHA-256: `76b4133ee454c0ae2f2a8c6a8f941ea4b2504c3a46d2a0c78ade98fdf2d979c1`

`eml/sample.eml` is an original fictional North Basin message with CRLF line endings and fixed
`example.invalid` addresses and date. It combines a mixed multipart envelope with plain-text and
HTML alternatives. The folded RFC 2047 subject decodes to `North Basin Réception`, and the
quoted-printable ISO-8859-1 text starts with `Relevé du matin au bassin nord.`. The attachment's
RFC 2231 filename decodes to `relevé.csv`. Its Base64 payload is the original ASCII text
`site,reading\r\nNorth Basin,12.5\r\n`, where `\r\n` denotes CRLF bytes.
`eml/truncated.eml` is a byte-for-byte prefix ending after the first 17 Base64 characters, without
an attachment line ending or a final mixed boundary. Both fixtures are covered by this
repository's licence and carry no third-party content or private correspondence.

| Fixture | SHA-256 |
| --- | --- |
| `eml/sample.eml` | `537273cfd2f5b2a3dd9806ed69ff79195b308b3a1c49d0730ce048a04d5c7a26` |
| `eml/truncated.eml` | `c700fdf23f963d15b4b14de67076019dba067822c323f3a0cfedbebc151c2789` |

`dcm/grayscale.dcm` and `dcm/deflated.dcm` are original generated DICOM Part 10
fixtures with fictional UIDs and no patient data. Both contain a 32 x 48 unsigned 12-bit grayscale
frame in 16-bit little-endian words. The upper half is a linear ramp, and the lower half reverses it.
The deflated example wraps the same data set in raw DEFLATE. These fixtures are covered by this
repository's licence. The fixed-package tests also generate original two-page XPS and OpenXPS files
with basic vector paths and a declared page order that differs from the ZIP order.

| Fixture | SHA-256 |
| --- | --- |
| `dcm/grayscale.dcm` | `a90be2af41cd7684454ed58dfaf54444142d52ab631ec02952b45d3c519600aa` |
| `dcm/deflated.dcm` | `4567fc8e068be0d0ac70e561de67da20204bde09841286aa1cca44f92daa512f` |

The DjVu, VSDX, MSPDI and DXF survey fixtures are original synthetic data covered by this repository's licence.
`djvu/survey-outline.djvu` uses DjVuLibre's `cjb2` at 150 dpi to encode a 96 x 64 bitonal frame
and ruled lines. `djvu/survey-bundle.djvu` adds a 64 x 96 RGB gradient encoded at the same
resolution with `c44`, bundled by `djvm`. The input images are generated Netpbm rasters. DjVuLibre
3.5.27 `djvudump` and `ddjvu` confirm the page order, dimensions and JB2/IW44 image chunks. The
decoded first page matches its original bitonal pixels.

`vsdx/north-basin.vsdx` contains two pages with original rectangular annotations and a named
layer. The second page precedes the first in ZIP order. The package uses deterministic ZIP
timestamps and Deflate level 6. LibreOffice imports both labels in authored order. The MSPDI XML
fixture `xml/north-basin-project.xml` has a summary task, two dependent tasks and a milestone.
MPXJ 16.12.0 confirms their saved dates, outline levels and predecessor links. The ASCII R12
`dxf/north-basin.dxf` uses CRLF and group codes for two layers, line, arc, circle, text and solid.
The GDAL DXF reader confirms five entities and the 120 x 80 model-space bounds.

| Fixture | SHA-256 |
| --- | --- |
| `djvu/survey-outline.djvu` | `58075ba6c148f5d0f566e7113d24caca5f531e487e4242fcac806dbc8c601edd` |
| `djvu/survey-bundle.djvu` | `6a7f05de6ea3f81746d7d4c06a5e6719a38d8393f16c726baabba132c8967f23` |
| `vsdx/north-basin.vsdx` | `1a4aeb5a6d4f543e8f30893f42b846740d095a37947aa6a62c1b51451c88bfdf` |
| `xml/north-basin-project.xml` | `4b43fe43c902a0d4595a27a58f0ed04525b77eadb583d38e281f3b213786ddf5` |
| `dxf/north-basin.dxf` | `2992d25e077ce86d72ae6f151c9fe2073c5eb5e4d3f77324d9fef9be0c5469cd` |

`mid/ensemble.mid` is a generated Standard MIDI File format 1 score with four tracks: a
conductor carrying tempo, meter and key metadata, plus piano, bass and percussion. Its notes and
track labels are original test data; no musical composition is copied. The file is emitted from
absolute-tick events, sorted per track and encoded with MIDI variable-length deltas.

- SHA-256: `8925cde1fbcebb5a3a7b7c973d317c57d1dd32ce4f0c3c212a7f53b2caf63b85`

The original table, text, code, caption and MIDI fixtures are committed here. The
field notes and timed captions describe fictional North Basin observations. The Markdown, HTML and
MIDI examples retain their format and visual-regression cases while using repository-authored
content. All are covered by this repository's licence. The format tests copy the HTML, MIDI and
TSV fixtures to filenames ending in `.htm`, `.midi` and `.tab` to exercise those extensions.

| Fixture | SHA-256 |
| --- | --- |
| `csv/sample.csv` | `24722bb5a9db1c8a06c197826ce09ad2c307a1e4aac676cd9229321804c08035` |
| `cpp/code-example.cpp` | `e133a8b6e37f6c3522ad21c27b14324a6000062e58006dca04aa29fe6f12b0b8` |
| `svg/logo.svg` | `2e5bc368f6ba73a8040fe72a20f6c8aec069cf29a57c95d6d1307da05bbf84a8` |
| `tsv/sample.tsv` | `991a55334925c2915c4ba87c769a15260e2dc9bb7364b9aa4c85caa0db68b6bb` |
| `txt/sample.txt` | `a04b9fbc1391d2c6fa0aa99e19d4267b13b6dcd5c9d51140513ffd726980997b` |
| `md/sample.md` | `40d91bde4d5bc8bb4c3ab0967fbbba05ba83203485c628017e7376db242ee183` |
| `markdown/sample.markdown` | `ff9ebfd100c4a6e4175c310087e9414b70ef3df3e236b6aa2440f6c880f3319b` |
| `html/sample.html` | `66116fcd25c258950d17807ff06aad6c58139c6343ff17b8032f4bbfd4d448a6` |
| `xhtml/sample.xhtml` | `cc8af806e5e4372a8b6f0a53c19c8cb1b7af7ec20763e955c2320e0d0f6edddf` |
| `xml/sample.xml` | `a5776c4fdda29984424ea3049e6a8fe4f0586e6b41add0cfab700c03151ebbcb` |
| `json/document.json` | `d5094c581af24caea570a83945a26cfb02c18bac578e0d4b0644d59b9302623a` |
| `py/sample.py` | `5bf9aea87f54b7c5abed730fff2f85d5342152ee1c3298f90085a1acd6e92384` |
| `swg/sample.swg` | `6cb82fa24f014806c00359cb4b9a42669ed24b9c3d1405188c89177f888b6b9c` |
| `rst/sample.rst` | `ca37eeb35ad2b8c804ad707736a341a6744c424a5820d739331eda5b37c4b0cf` |
| `hex/sample.hex` | `f2e0d8bb355d3fecbbab042598f968b4cebe019cd0b5204f5a3dcdfeb0bf3d8d` |
| `html/page.html` | `281c80ede04529183d6aefbab9fdd6400ec88b96c417d714c99eacf77f1e61e6` |
| `srt/sample.srt` | `918a46f17e90ebebae98c23647c2719c9f05286e87da47f9a41cb1794da6cc95` |
| `vtt/sample.vtt` | `f678e40149785285239d9c13e7657816c0e1c123fe05d1d640e415c36f1b7e90` |
| `ass/sample.ass` | `87f5d6a5ba8b08975596d75237da8e5589a8aa00efa8bae0e27a935d22d346e4` |
| `ssa/sample.ssa` | `cbd0165daad9dd704da9e93b8c9adea7c265b9522705cc0db727911f6c6a952d` |
| `lrc/sample.lrc` | `b839798de0198c4b8f0c1dad6478037c1e9fd2ebf6ea2fc96d9a9229167a0e31` |
| `sub/sample.sub` | `90a4c464a23766e375e5c6bab35528445a8545b79849019d8f47d84183ef55fc` |
| `srt/reading.srt` | `23aeeb959500d708475ab260ca7fd71c73d61d3180a9863b9212edc4e0fd06d2` |
| `mid/sample.mid` | `ee70c63ebf2fc85a33be54fc7db56c4924059fba9b6f72db9168dec00ed32d1e` |
| `mid/groove.mid` | `4ec87798a4c829f24e8b64853f7b87a510f5b1a4d6adb61860f9d5d33e02e5b2` |

`mid/sample.mid` is an original format-0, one-track, seven-note melody with 120 BPM, 4/4 and C-major
metadata. `mid/groove.mid` is an original format-1 arrangement with conductor, piano, bass,
strings and drums; it preserves the existing multi-track and percussion display cases. `srt/reading.srt`
is an original short harbour story whose cue numbers and text are retained by the subtitle golden.

- License: same as this repository. No third-party text, caption track or musical composition is used.

`pdf/mixed-text-scan.pdf` is repository-authored. Its first page
contains selectable report text and its second page embeds a synthetic raster scan with no text
layer. The scan pixels, report copy and metadata are authored for this repository; it contains no
external fonts, photographs or observations. Regenerate with Python, Pillow and ReportLab.

- SHA-256: `7e0284eaafa1a42f2f410f9e85c88cf31ca6a9df4d545be6fbe4188aabef269e`

`pdf/partial-decode.pdf` is a repository-authored, byte-identical copy of
`std/modules/gui/tests/fixtures/pdf/partial-decode.pdf`; its construction is described in
`std/modules/gui/tests/README.md`. Its first page holds readable marks beside an unsupported
image, a damaged image and a damaged form, and the viewer must show the page and name each omission.

- SHA-256: `b8dbec733ab542afbdb153a98520e85af178145f8ee111f641decee59d7ccfd5`
- License: same as this repository.

`pdf/password-r6.pdf` is the byte-identical AES-256 password fixture from the GUI module.
The test user password is `scope-test`. See [the GUI fixture notes](../../../../std/modules/gui/tests/README.md#password-protected-pdf-fixtures).

`pdf/inventory.pdf` and `pdf/inventory-encrypted.pdf` are repository-authored, byte-identical copies
of the files of the same name in `std/modules/gui/tests/fixtures/pdf`, whose README describes
their generation and the Poppler comparison. They give the Information sheet annotations,
attachments, form fields, layers, a signature, script actions, page images and restricted
permissions to list.

- SHA-256: `054abc21b746b82af0a6585ab8a8ef5a4e22f8d0737da2d369cdac76e4e8af43` and
  `14546ae7d3f71bfba5eb421e68cf6a1647f7b16e9e31bd2b969ca15d79423221`.
- License: same as this repository.

`webp/synthetic-review.webp` is a generated 33-frame, 512 × 512 animated WebP showing fictional
watershed fields, a river and a moving sample marker. It includes synthetic EXIF metadata and uses
no external image, font or photograph.

- SHA-256: `3999244502b3a7d471440b54d132b4189d9ab9b587a3018cf3119625e186f2e5`

`webp/icc-profile.webp` is a 48 × 32 generated color patch with a deterministic synthetic ICC
header and ASCII `desc` tag. The metadata is a profile-identity probe only; it deliberately does
not claim a usable color transform.

- SHA-256: `85aa7f2de7f429d5c23390fdc131c34da0e987f9008a2611af92689f94b42875`

`tif/icc-p3.tif` and `jpg/icc-p3.jpg` are the Pixel fixtures of the same names: eight flat patches of Display P3
with a made-up matrix profile, which its `tests/README.md` describes.

`jpg/icc-profile.jpg` is the same generated patch encoded as JPEG with the same synthetic ICC
identity profile, split into APP2 `ICC_PROFILE` records. It exercises segment assembly and profile
inspection without claiming a color transform.

- SHA-256: `78c7af11601f010f4528411b90296fbf9fb7e7cdf97fcf0b2fc2f62408e1c1db`

`webp/icc-profile-mluc.webp` is a generated 48 × 32 color patch whose synthetic ICC profile has
French and English UTF-16 `mluc` descriptions, in that order. It verifies English locale selection
through the WebP decoder without claiming a usable color transform.

- SHA-256: `bd8beccfcbebd73b11ecf9bd450937f3da071b8a12e53a114f9ff1e5fc66b40e`

`webp/xmp.webp` and `jpg/xmp.jpg` are generated 48 × 32 color patches with one shared
synthetic XMP packet. Their fictional title, creator, description, rights, subject, and date plus
the artwork are original test data.

- `jpg/xmp.jpg` SHA-256: `0b72acb1138f9afcfdf3065a2c36463f715ba2076364a189672fdc4789ef97b1`
- `webp/xmp.webp` SHA-256: `edc7e3c0772f31f1a9dea7d1dc0df6330b2bbadb76b5f52314dcb998778d0f0a`

`cbz/sample.cbz` is a deterministic archive containing a generated two-page mini-comic.
The fictional pages are original Pillow drawings of a river field survey; `notes.txt` is included
to exercise non-image member filtering. Archive member names (`2.png`, `10.png`) test natural page
order. The format tests also classify a temporary copy named `comic.cbz`.

- SHA-256: `9ea2e60093e80839a0a18265283c62a2b0973edf54c52aaa331181861ae81bc0`

`html/field-guide.html` and `csv/field-observations.csv` are paired fictional examples for
the HTML and table readers. The HTML page has a linked contents list, three report sections,
a checklist table and safety-note quotation. The CSV records twelve generated readings over four
weeks at three fictional sites; no real people, places or measurements are represented.

- `html/field-guide.html` SHA-256: `1649fcb02a7509c581b4cc5f646b3de8cd2a6668aaa0f9f0fcf9f5b1c68b9751`
- `csv/field-observations.csv` SHA-256: `8649835ee61d91160f18368df907d8f74b23193b65f3e6322fdda48927cdbd32`

`vtt/field-notes.vtt`, `txt/field-notes.txt` and `cpp/field-station.cpp` are original
generated Swag Scope fixtures. The VTT has twelve fictional cues with metadata blocks and speaker
tags; the UTF-8 field report uses French accents and is searched in the text viewer; the C++20
sample calculates a fictional station summary and provides lexer tokens for comments, strings,
keywords and numeric literals. No external sources or real observations are included.

- `vtt/field-notes.vtt` SHA-256: `6b28f3dd20565305a6c1772d63c904f21514330855dcbaeffdaf9fb4a9956fd7`
- `txt/field-notes.txt` SHA-256: `88b0f147543053a67fc885872c4142b588a6635aa32373c2d7fd9a36f0ff0cb5`
- `cpp/field-station.cpp` SHA-256: `4af8a47e9e90434a9b7f5f6ba1ca8f0fd35e242dfc68b824f8ea79bf21739d43`

`elf/field-station.elf` is built from the original fictional C source at
`c/field-station.c`, included beside the data fixtures. GCC 14.2.0 builds it as a
dynamically linked x86-64 PIE with DWARF information and no build ID. The recorded flags use
`-O0 -g -fno-omit-frame-pointer`, `-ffile-prefix-map` for the source path, and
`-Wl,--build-id=none`; `SOURCE_DATE_EPOCH=1735689600` fixes timestamps. Both source and ELF are
original and covered by this repository's licence.

- `c/field-station.c` SHA-256: `d1ba3db7d7604450a256b0673a1569ad6ef93fa5b94776d1f4b7a777ebb97d2c`
- `elf/field-station.elf` SHA-256: `30b0e45227430b3fd670e25c97347551af8e4448cecf75968303b69fa1cc0c2e`

`bin/hex-telemetry.bin` is a generated 656-byte binary dump of twenty fictional sensor
records. Each record has a fixed header, relative timestamp and integer measurements to give the
Hex reader realistic offsets, groups and values without copying a real capture.

- SHA-256: `ede13694abb3290cceaea0fade61f0eb00c1b1bcbe0daf116171b9aa8a64fe37`

`wav/sample.wav` is a generated six-second, 22.05 kHz, stereo PCM16 fixture with varying tonal
envelopes, short transients and silences. A RIFF INFO list carries a fictional title, generator name,
date and comment for metadata and waveform checks. The generated signal is covered by this
repository's licence.

- SHA-256 `dfe8f874d71272ca136d869641fd7ec38c637d15b156ceb852a76215d703acd0`

`m4a/sine-aac.m4a` is a generated 0.6-second 44.1 kHz stereo 440 Hz sine, AAC-LC at 64 kb/s in an
audio-only MP4, produced by FFmpeg with bit-exact flags and no metadata. It is covered by this
repository's licence. `mka/sine-aac.mka` and `mka/sine-flac.mka` are the same sine in Matroska files
without a picture track, encoded as AAC-LC at 64 kb/s and as FLAC.

`m4b/chapters.m4b` and `mka/chapters.mka` are four generated seconds of a 440 Hz sine, 8 kHz mono AAC-LC at 8 kb/s,
with three chapters, produced by FFmpeg with bit-exact flags. They are covered by this repository's licence.

`webm/unsupported-opus-late-tracks.webm` is a byte-identical copy of the synthetic fixture in
[`std/modules/video/tests/README.md`](../../../../std/modules/video/tests/README.md).
Its playable Opus tracks and picture track of an unregistered codec test the sound fallback when
the Tracks element starts beyond the initial probe. SHA-256:
`0cc735a0ae6b89ab584dd57c41021431c89808ac4569e21d41ba322491fca883`.

`mov/ffmpeg-animation-aac.mov` is a byte-identical copy of the synthetic fixture in the same file. Its
pictures have no decoder and its two AAC tracks have one. SHA-256:
`0c420c8fdfbeaed3fe7252c12ac4bb47719b6770435e7633be47493b5a0636a0`.

`stl/tetrahedron.stl` and `ply/tetrahedron.ply` are the same generated four-triangle tetrahedron as
binary STL and ASCII PLY with vertex colors, written by a short Python script and covered by this
repository's licence. SHA-256: `7e5d8d5f74a722f1da434e3f7d5af75b01297e00cad2bac7f3c5b9737f4d6733`
(STL) and `c01ee874f222b2544629aed1d56c606d19b827fd65f621d9cc68780cda856fd9` (PLY).
`usda/tetrahedron.usda` and `usdz/tetrahedron.usdz` hold the same tetrahedron, written by OpenUSD
26.11 from a short Python script: a `Mesh` prim with vertex colors, and its package. SHA-256:
`6d0f80217458fb800f0c595cefdf1929fe5c336bf4b630c70bd5ca8510e862ce` (USDA) and
`5c0c6130cf43b3f537dcb3f657cb8a846f4d29c5876c19b4f0c7a226e41db6e7` (USDZ).
`dae/tetrahedron.dae` is the same tetrahedron as a COLLADA 1.4.1 document with vertex colors, written by
a short Python script and covered by this repository's licence. SHA-256:
`48364ae279fbcd1b7873a7208c7f8f09420c8735f84196b52c45573c63aa371e`. `zae/tetrahedron.zae` is the package of
that document and a manifest, written by Python's `zipfile`. SHA-256:
`d2ae93b3f92dfcda14650f38c0f2017cf7e9e67884711e8b3854ad50acf86870`.
`3ds/tetrahedron.3ds` is the same tetrahedron with one copper material, written the same way. SHA-256:
`e5d6a471633426e4d18037871b9baed5636660505dba4b5085a7815c727e9b6b`.

`mp4/synthetic-field.mp4` is a generated six-second 320×180 H.264 clip at 25 fps. FFmpeg's
`lavfi` color source and animated drawboxes create three moving field markers, with synthetic
title/comment metadata and no recorded footage or external media. The clip is encoded with
`libx264`, CRF 22, YUV 4:2:0 and fast-start metadata. It is covered by this repository's licence.

- SHA-256: `e2d9dbfe88f4228fafc6165f821798e16e9564b95eec7c341fd7a45385759b5c`

`svg/watershed-map.svg` is an original vector map generated for the image viewer. Its fictional
landscape combines a river, footpaths, wooded areas, sampling markers, a clipped grid and a subtle
gradient. The SVG uses no external fonts, images or linked stylesheets.

- SHA-256: `5e14ff32c8d56db5ba4ba0f172e85ddfd75e6cfebf84a93b6f0d84678148656d`

`jar/sample.jar` is a generated executable Java archive for the Archive viewer. It contains a
manifest, a minimal Java 8 `FixtureApp.class` with an empty `main`, a readme and a CSV resource.
The class bytes and resources are authored as test data; the fixture does not depend on a JDK or
external source corpus. The archive is Deflate-compressed with fixed timestamps and Unix `0644`
file permissions.

- SHA-256: `c226639ef6abb3cf09f82fe0a4ff90505ba1886600219d6eb066986709b444e0`

`odp/watershed.odp` is a generated extension of the repository-authored `odp/sample.odp` deck.
Python `zipfile` and `ElementTree` add a slide with a rounded label, ellipse, line, text frame and
speaker notes; the source photo and unused picture/thumbnail entries are removed. The content is
fictional, has no external resources and is covered by this repository's licence. A LibreOfficeDev
26.8.0.0.alpha0 headless PDF export confirms package interoperability.

- SHA-256: `7f7289c2ec6c467a0752b64ec8a30007bc59652f29f2f09929237ccebd0d0c6d`

`pptx/master-inheritance.pptx` is a generated five-slide deck for slide master, layout and drawing
inheritance. A deterministic Python script (python-pptx 1.0.2 plus `lxml`, fixed zip timestamps,
no thumbnail) starts from the library's default template at 16:9 and rewrites the master: a theme
palette, title and body text styles with colors, bold, bullets and levels, and a band across the
top. A title layout adds its own accent color with `lumMod` and an italic subtitle. The slides then
cover inherited placeholders without geometry, master bullets, theme colors with `lumMod`, `lumOff`,
`tint`, `shade` and `alpha`, a gradient, rotated and flipped shapes, a dashed outline, groups with
non-uniform scale, nesting and rotation, straight and elbow connectors, a table and autofit text.
The content is fictional, has no external resources and is covered by this repository's licence.

LibreOffice 24.2 headless PDF export is the reference for the positions and colors the tests assert.

- SHA-256: `9ef77c481292325ad333f3dbc40748eb46d4415fa20c41e6c268bffb16dd4dbc`

`odp/master-inheritance.odp` is a generated six-page presentation for Impress master, style and
drawing inheritance. A deterministic Python script (`zipfile`, fixed timestamps, no thumbnail)
writes a master page with presentation styles, centred titles, linear, axial, radial and ellipsoid
gradients, hatches in single, double and triple form, a gradient page background, and rectangles,
ellipses, custom shapes and frames rotated with `draw:transform`. LibreOffice 24.2 rendered the
reference pages. SHA-256 `4950d8bb07125b17d286f7a48fd187573435bf71f73f3354d3af081d8b98bbef`. The
content is fictional, has no external resources and is covered by this repository's licence.

`pptx/drawing/presets.pptx` and `pptx/drawing/shapes.pptx` are generated 16:9 decks for shape outlines. A
deterministic Python script (python-pptx 1.0.2 plus `lxml`, blank layout, raw DrawingML, fixed core properties,
zip entries sorted with the fixed timestamp 2026-01-01) writes both. The first draws every DrawingML preset
with an outline once, at its default adjustments, with its name below. Slide 1 of the second holds adjusted
presets with gradients, dashes, a turn and flips; slide 2 custom outlines with quadratic and cubic curves, an
arc, a `gdLst` guide, a hole and two separately painted paths, then `curvedConnector2` to `curvedConnector5`;
slide 3 a SmartArt process with its saved `dsp:drawing`, a SmartArt list without one and a graphic frame of an
unknown kind. The content is fictional, has no external resources and is covered by this repository's licence.
LibreOffice 24.2 headless PDF export is the reference. It reroutes curved connectors with its own algorithm.
SHA-256: `a0e72a2c3d1302c0758b349e1df76c57719c236044cf7f3e2b89e54d7997fbca` and
`fbd35d11670571bda7a938de19e1b2de14747c06b46980bcde606993a9328b1c`.

`pptx/slide-transforms.pptx` is a generated three-slide 16:9 deck (12192000 x 6858000 EMU) for
connector, flip and group-scale geometry. A deterministic Python script (python-pptx 1.0.2 plus
`lxml`, blank layout, raw DrawingML appended to each slide's shape tree, fixed core properties,
zip entries sorted with the fixed timestamp 2026-01-01 and the thumbnail and its relationship
removed) writes every coordinate in pixels times 9525. Slide 1 holds fourteen connectors with a 3 px
`C2542D` stroke and triangle ends: `bentConnector2` (plain, `flipH`, `flipV` with a head),
`bentConnector3` (`adj1` 25000, `flipV`, `flipH` and `flipV` with both ends, `adj1` 150000),
`bentConnector4` (plain, `adj1` 20000 and `adj2` 80000 with `flipH`), `bentConnector5` (plain,
`adj1` -30000, `adj2` 40000 and `adj3` 130000), and a `bentConnector3` turned by `rot` 5400000, by
16200000 with `flipH`, and a `bentConnector2` turned by 10800000. Slide 2 holds filled boxes with
centered white text under no flip, `flipH`, `flipV`, both flips, a 30 degree turn with `flipV` and
with `flipH`, and an italic run. Slide 3 holds groups of two boxes (14 pt text, 3 px `1F3A5F` outline)
at scale 2 and 0.5, a `flipH` group and a `flipV` group at scale 2, an unscaled group, and a scale 2
group of an elbow and a straight connector. The content is fictional, has no external resources and is
covered by this repository's licence. LibreOffice 24.2 headless PDF export is the reference: it
draws `bentConnector3` exactly as the preset path in every flip and turn, reroutes the other
presets by its own algorithm, keeps text at its authored size inside a scaled group, leaves text
unmirrored after `flipH` and turns it upside down after `flipV`. LibreOfficeDev 26.8 repeats the
same text and fill orientation on slides 2 and 3. Scope's functional test samples slide 2's
rotated fill in the fitted raster and in a print tile. The HTML renderer tests also cover text
selection after a turn.

- SHA-256: `cab89a1164f60dce1fd2ca37035c84f322b848dc436a831e2e41d3a2ef7fb3d7`

`pptx/connector-dashes.pptx` is a generated two-slide 16:9 deck (12192000 x 6858000 EMU) for preset dash
patterns on connectors. A deterministic Python script (python-pptx 1.0.2 plus `lxml`, blank layout, raw
DrawingML appended to each slide's shape tree, fixed core properties, zip entries sorted with the fixed
timestamp 2026-01-01 and the thumbnail and its relationship removed) writes a 3 px `C2542D` stroke
in pixels times 9525. Slide 1 holds ten horizontal `line` connectors, one for each of `dash`, `sysDash`,
`dot`, `sysDot`, `dashDot`, `lgDash`, `lgDashDot`, `lgDashDotDot`, `sysDashDot` and `sysDashDotDot`, then a
diagonal `dash` line, a horizontal `dash` line with both triangle ends, a vertical `sysDot`
`straightConnector1` with a tail and a `flipH` `lgDash` diagonal. Slide 2 holds dashed
`bentConnector2` to `bentConnector5` in several widths with flips and a 90 degree turn. The content is
fictional, has no external resources and is covered by this repository's licence. LibreOffice 24.2
headless PDF export is the reference: it draws each preset as a repeating mark and gap pattern in
multiples of the line width (`dash` 4:3, `sysDash` 3:1, `dot` and `sysDot` 1:1, `lgDash` 8:3, and the
dash-dot forms as the usual alternations), starting with a mark at the start of the connector, with
butt ends, and routes `bentConnector4` and `bentConnector5` with its own algorithm.

- SHA-256: `023d2731ff41d113f182f6a483e2656c8ae604f340ee1267008d5e2ca180dbc5`

`pptx/text-anchor.pptx` is a generated three-slide 4:3 deck (python-pptx 1.0.2 default template) for
vertical text anchoring and shape paint precedence. A deterministic Python script (fixed core
properties, zip entries sorted with the fixed timestamp 2026-01-01, the thumbnail and its
relationship removed) writes slide 1 from the Title Slide layout and slide 2 from Title and Content,
both with text only so the title, subtitle and body take their anchors from the layout and master.
Slide 3 uses the Blank layout: three text boxes and three rectangles of the same size filled with
solid colors, no outline, 20 pt text and `anchor` top, middle and bottom with wrapping on and
autofit off, and an unanchored text box. The content is fictional, has no external resources and is
covered by this repository's licence. LibreOffice 24.2 headless PDF export is the reference: it
centers the Title Slide title at 42 percent of the slide height and the Title and Content title in
its band, anchors the body at the top, honors each explicit anchor, and lets an explicit fill and an
explicit `noFill` outline win over the shape style's `fillRef` and `lnRef`.

- SHA-256: `de7481af4d52e39dd7bafad8a8fbd2098fda58a714d920c8e1b444f3967adeec`

`pptx/chart-families.pptx` is a generated eight-slide 16:9 deck (12192000 x 6858000 EMU) for the chart families.
A deterministic Python script (python-pptx 1.0.2 `add_chart` on the Blank layout, one graphic frame of
10363200 x 5486400 EMU at 914400, 685800 per slide, then the embedded workbooks, the thumbnail and the
`externalData` relationships removed so only cached values remain, fixed core properties, zip entries sorted
with `[Content_Types].xml` first and the fixed timestamp 2026-01-01) writes: a clustered column chart with data
labels and number formats, a stacked column chart in theme colors, a horizontal clustered bar chart with
negative values, a horizontal stacked bar chart, a line chart with markers and a fixed scale, a marker-only
XY scatter chart, a doughnut chart with percent labels and a pie chart with value labels. The content is
fictional, has no external resources and is covered by this repository's licence. LibreOffice 24.2 headless
PDF export is the reference for the plot area, the title and legend bands, the 1, 2 and 5 axis steps with
headroom, the bar widths and the label positions.

- SHA-256: `c00cb69e9abd26b89b417bc5b1efbcf9b42b8560372abd7381acab35d87b5a9c`

`pptx/chart-variants.pptx` is a generated seven-slide deck made with the same script settings as
`pptx/chart-families.pptx`: a percent-stacked column chart with centered labels, a smoothed line chart without
markers, legend or category axis, a standard area chart, a stacked area chart with a top legend, a horizontal
bar chart with a reversed category axis, inside-end labels and a left legend, a smoothed XY scatter chart with
fixed axes, and a ten-category column chart with a currency number format and long category labels. The
content is fictional, has no external resources and is covered by this repository's licence. LibreOffice 24.2
is the reference, except that it ignores the authored title size and draws marker-only series in a light blue.

- SHA-256: `9669d06fb6c67b197be1731d908a47e5c0a3b30e42a93bc28943a88b22479291`

`pptx/chart-secondary-axis.pptx` is an original 16:9 Blank slide generated with python-pptx 1.0.2
and fixed ZIP timestamps. Its clustered Orders columns use a 0 to 4,000 value axis at intervals of
1,000. Its Margin line shares the four category slots and uses a separate 20% to 80% axis at
20-point intervals. The category and value axis IDs are stored on each chart group. The final
column (4,100) and line point (85%) exceed the visible range. The file has only cached values,
without an embedded workbook or external assets. LibreOffice Impress PDF export clips both marks
at their authored limits and prints both sets of tick labels.

- SHA-256: `3f87174ec3c7b7c991981256585ea129399799cac14f574fb82bfca230b5cbb5`

`pptx/chart-point-labels.pptx` is an original variant of the two-axis chart, with its final marks
inside both scales and fixed ZIP timestamps. The Orders labels show the cached values in whole
units. Margin defaults to a whole percent label above each mark. The North point replaces that
label with two rich-text lines at its left, West deletes only the label, and South places a
one-decimal percentage below its mark. East retains the default. LibreOfficeDev 26.8 renders
the custom text to the left of North, masks the West label and formats South as `65.0%` below
its point. It places East to the right of its point and adds category and series names to South
and East. The XML sets East's default position to top and disables those name switches.

- SHA-256: `73e54d0b7fcea7c562ce481e2d344e1c95d7c27c7433b178260efc30012a3c80`

`pptx/table-layout.pptx` is a generated five-slide 16:9 deck (12192000 x 6858000 EMU) for DrawingML tables.
A deterministic Python script (python-pptx 1.0.2 plus `lxml`, blank layout, one raw `p:graphicFrame` per
table with `a:tbl` written in pixels times 9525, fixed core properties, `ppt/tableStyles.xml` replaced by one
custom style, zip entries sorted with `[Content_Types].xml` first and the fixed timestamp 2026-01-01, the
thumbnail and its relationship removed) writes: slide 1, merges (`gridSpan` with `hMerge` continuation cells,
`rowSpan` with `vMerge` cells, a two by two block, spans of three, four and two columns) in a table without a
style; slide 2, per-cell `lnL`, `lnR`, `lnT` and `lnB` lines (widths 2 to 10 px, a dashed box, no-line cells and
adjacent conflicting lines), direct fills, `anchor` top, centre and bottom, `marL`, `marR`, `marT` and `marB`,
right and centred paragraphs and a row shorter than its text; slide 3, four tables of one custom style with
whole-table, `firstRow`, `lastRow`, `firstCol`, `lastCol`, `band1H`, `band2H`, `band1V` and `band2V` regions
and borders under the flag combinations `firstRow` + `bandRow`, + `firstCol`, `lastRow` + `lastCol` + `bandCol`
and all six; slides 4 and 5, sixteen small tables naming built-in style GUIDs (Medium 1 to 4, Light 1 to 3, Dark
1 and 2, Themed 1, No Style and Table Grid, plain and Accent 1 and 2) under `firstRow` + `bandRow`, then
`firstRow` + `firstCol` + `lastRow` + `bandCol`. The content is fictional, has no external resources and is
covered by this repository's licence. LibreOffice 24.2 headless PDF export is the reference: it honors the
merge attributes of `a:tc`, draws a table without a style as a thin black grid, centres each line on its cell
edge, keeps the row at least as tall as authored and grows it for taller text, applies the cell insets (0.1 in
and 0.05 in by default) and anchor, lets a column region win over a row region and a vertical band over a
horizontal one (`firstCol` over `firstRow`, `lastCol` over `lastRow`), and draws the built-in families with
its own palette rules.

- SHA-256: `b0530c10d490c55a720c2971478234a561fc30a05de913e07a11a6404f328ee3`

## pptx/pictures-layout.pptx

`pptx/pictures-layout.pptx` is a generated five-slide 16:9 deck (12192000 x 6858000 EMU) for DrawingML pictures
and picture fills. A deterministic Python script (python-pptx 1.0.2, Pillow and `lxml`, blank layout, fixed core
properties, zip entries sorted with `[Content_Types].xml` first and the fixed timestamp 2026-01-01, the thumbnail
removed) draws a 200 x 100 gradient test PNG (coloured corner blocks, a diagonal, a disc and a black frame) and a
two-colour checker tile with Pillow, and writes: slide 1, `srcRect` crops (positive, negative padded, with
lines); slide 2, `rot` with `flipH` and `flipV` combined with crops and lines; slide 3, `alphaModFix` at 100, 50
and 20 percent, ellipse, rounded rectangle and diamond geometry, a line, and a tiled shape fill strip; slide 4,
non-picture shapes with `blipFill` as stretch, `fillRect` insets, `tile` at 100 and 50 percent and a mirrored 150
percent tile with offsets; slide 5, an SVG picture (`asvg:svgBlip` extension with a PNG fallback), plain and
rotated with a line. The content is generated, original, has no external resources and is covered by this
repository's licence. LibreOffice 24.2 headless PDF export is the reference: it honors crops (negative crops pad),
rotation and flips, `alphaModFix`, geometry masks, lines and the SVG alternative, and paints a shape's picture
fill whole over its frame, ignoring `fillRect` and `srcRect`.

- SHA-256: `9ec5ff80345ef8a95e428a589ab8f91c6d15f7f0f3f44eabe04aba39fb0eaa6f`

## pptx/text/ and pptx/paint/

Two repository-authored decks generated by a Python script for Swag Scope tests, with no third-party
content and compared with LibreOffice Impress 24.2.

- `text/typography.pptx` SHA-256: `d5e94431bb1e86d371f1b16e29ae6e7806d4061336891162f91b3e84781fbca6`
- `paint/arrows-patterns.pptx` SHA-256: `af90fd0845787dd80f9cd067766d6efdee8dda77d442d9816d4e1d3d94bb10ba`
- License: same as this repository.

## pptx/paragraph-spacing.pptx

`pptx/paragraph-spacing.pptx` is a generated six-slide 16:9 deck (12192000 x 6858000 EMU) for DrawingML
paragraph spacing. A deterministic Python script (python-pptx 1.0.2 and `lxml`, fixed core properties, zip
entries sorted with `[Content_Types].xml` first and the fixed timestamp 2026-01-01, the thumbnail removed)
writes: slide 1, plain text boxes with `spcBef` and `spcAft` in points and in percent of the font size; slide 2,
`lnSpc` as 100, 150 and 70 percent and as 36, 18 and 24 points over wrapped text, plus empty paragraphs with
their own line spacing, space above and size; slide 3, a `lstStyle` with `lnSpc`, `spcBef`, `spcAft` and bullets
on two levels, mixed run sizes and a 200 percent line over runs of 12 and 24 pt; slide 4, `normAutofit` with
`fontScale` and `lnSpcReduction`; slide 5, a table whose cells carry spacing; slide 6, the python-pptx default
layout's body placeholder inheriting the master body style with an empty paragraph and two levels. The content
is generated, original, has no external resources and is covered by this repository's licence. LibreOffice 24.2
headless PDF export is the reference: it ignores the space above the first paragraph, adds the space below
one paragraph to the space above the next, measures a percentage of space against the font size, sets a line
at 1.2 times the font size of Carlito and puts extra line space above the first line.

- SHA-256: `a26dbca0022779b8d0ce4f87b8308e97c24d2fa7a41004be37c30704d76c6c3a`

`odp/text-anchor.odp` is a generated two-page 28 x 15.75 cm presentation for `draw:textarea-vertical-align`.
A deterministic Python script (standard `zipfile`, uncompressed `mimetype` first, entries
`content.xml`, `styles.xml` and `META-INF/manifest.xml` with the fixed timestamp 2020-01-02 03:04)
writes it. Page 1 holds a `draw:rect`, a rectangular `draw:custom-shape` and a `draw:ellipse` for each
of `top`, `middle` and `bottom`, 18 pt text, with automatic growth off. Page 2 holds a presentation title
frame (`middle`, centered) and outline frame (`top`) from the presentation styles, and a rectangle and
a custom shape without any anchor. The content is fictional, has no external resources and is covered
by this repository's licence. LibreOffice 24.2 headless PDF export is the reference: it honors each
anchor and puts text at the top when none is authored.

- SHA-256: `6cae32891c567484faf81755edf2a3cceb937dbf200bc38d941537b17cee1462`

`odp/drawing-paint.odp` is a generated five-page 28 x 15.75 cm presentation for ODP gradient, hatch
and group paint. A deterministic Python script (standard `zipfile`, uncompressed `mimetype` first,
entries `content.xml`, `styles.xml` and `META-INF/manifest.xml` with the fixed timestamp
2020-01-02 03:04) writes it. Page 1 holds a linear gradient, square gradients (plain and turned 30
degrees with border 10 and centre 30/70) and rectangular gradients (plain and turned 45 degrees with
centre 60/40). Page 2 has a single-hatch page background over a `F6E58D` backdrop and three hatched
shapes (single with a backdrop, double and triple without). Page 3 has a double-hatch page without a
backdrop. Page 4 holds dashed, dotted and dash-dot lines, arrow and square markers, a 40 percent
opaque fill and a 40 percent opaque stroke. Page 5 holds a plain group and a group written with
`draw:transform="translate(12cm 2cm)"`. The content is fictional, has no external resources and is
covered by this repository's licence. LibreOffice 24.2 headless PDF export is the reference: it
draws square and rectangular gradients with the start color at the edge, hatches page backgrounds
without their backdrop color, ignores `draw:transform` on a group, draws dashes with butt ends from
the start of the line (also for the round style), puts a marker's top center on the line end, and
centers a stroke on the outline of its shape.

- SHA-256: `35490a663310280ab14603db6721443ee70dcf378a01fe03ad0b7a914d8e31a9`

## Arabic font fixtures

`ttf/arabic.ttf` and `ttc/arabic.ttc` were subset using FontTools 4.61.1. The input faces are the
Noto Sans Arabic Regular and Bold TTFs from the Noto project (`NotoSansArabic-Regular.ttf` and
`NotoSansArabic-Bold.ttf`), distributed under SIL Open Font License 1.1. The subset retains the
complete basic Arabic block plus punctuation and digits, keeps layout features
for Arabic shaping, renames the family to `Swag Scope Arabic Fixture`, and fixes font timestamps
for reproducible output. The TTC contains the Regular face at index 0 and Bold at index 1.

- Source: [Noto Sans Arabic](https://github.com/notofonts/arabic), Noto fonts source; packaged
  copies are from Debian `fonts-noto-core`.
- Source input hashes: Regular `504d7407d86875acf7d04dfaa0fd7524d0b8797723bc4aa18022f29db25b0b6e`,
  Bold `ded6fc7359ca36d15d7aab9ef0c066e21ce48b26a069994d6602fa2cb9a1b952`.
The full OFL text is in [txt/noto-font-license.txt](fixtures/txt/noto-font-license.txt).
- `ttf/arabic.ttf` SHA-256: `612831f6faf1e8c712a69bbc321623f75ad3fe5387f7c3ecf2245e0161d9b5fa`.
- `ttc/arabic.ttc` SHA-256: `0dfa5f0b46c0edf1c6e8e1cfb3ccc344ca84c8ad9e932feb3c17fe96b6ec93e7`.

## Text and font fixtures

The shared `txt/comprehensive.txt` sample uses accented Latin and Greek characters covered
by the embedded UI and fixed-width fonts. Keep it independent of installed fonts so that
single windows, comparisons and grids render the same text on every host.
The CJK subset serves as the OpenType reader fixture. Its CFF outlines exercise the same
font-viewer path as TrueType outlines.

- `otf/cjk.otf`: six characters (U+65E5, U+672C, U+8A9E, U+AD6D, U+C5B4,
  U+D55C) from Noto Sans CJK KR Regular, renamed **Swag Scope Fixture CJK**.
  Copyright 2014–2021 Adobe. Source: [Noto Sans CJK KR](https://github.com/notofonts/noto-cjk/blob/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/Korean/NotoSansCJKkr-Regular.otf).
  Retrieved 2026-11-17; subset with FontTools 4.65.0, retaining layout tables and name records.
  Original SHA-256: `6bcb2a0703aa137e874fc2dffa85f6c21ba9a67fa329e81b8c801663af7e992a`.
  Subset SHA-256: `190b8aa15ff6f2a1393a1259393b26f60ac65c705c5f2e48b12be429272d1bbb`.
  License: SIL Open Font License 1.1, reproduced in [txt/noto-font-license.txt](fixtures/txt/noto-font-license.txt).
- `woff/arabic.woff`: `ttf/arabic.ttf` rewrapped as WOFF1 (zlib level 9 per table, no metadata or private
  block), generated with a short Python script, so it carries the same glyphs under the same OFL 1.1
  licence. SHA-256: `4e98c23c381f7e3bb12a2c13d56e93de98ef6310c8356333785255edf4688b46`.
- `otf/damaged.otf`: generated from `otf/cjk.otf` by replacing the CFF table's
  32-bit offset at byte 36 with `0xFFFFFFFF`. The CFF table begins at byte 2692 in the source,
  so the changed offset is outside the 4840-byte file. SHA-256:
  `292a0937575cc47debbe27cc7fc8e4469232fa9faee10e405881454460ec36cc`. License: SIL Open Font
  License 1.1, as for the source font.
- `ttf/font-fixture-emoji.ttf`: unchanged copy of Gui's `tests/fixtures/ttf/font-fixture-emoji.ttf`,
  the U+1F642 subset of Noto Emoji 3.002 at weight 400. Copyright 2013 Google LLC.
  SHA-256: `202b3a64e8a7da0ffd9a0ba8b35b671544c24f7cf9aada577bafd14f08390fc5`.
  License: SIL Open Font License 1.1, reproduced in `txt/emoji-font-license.txt`.
  Original provenance is recorded in `std/modules/gui/tests/README.md`.

- `fonts/html-blocks.ttf`: unchanged copy of Gui's repository-authored font of solid letter blocks. The
  EPUB protection tests package it plain and mangled. Provenance is recorded in
  `std/modules/gui/tests/README.md`.

## Khronos glTF sample models

`glb/avocado.glb` is the unmodified `glTF-Binary` variant of the *Avocado* sample model from
the Khronos [glTF-Sample-Assets](https://github.com/KhronosGroup/glTF-Sample-Assets) repository:
one node, one mesh of 682 triangles, and base color, metallic-roughness and normal maps. Other
glTF viewers load the same file, so it serves as a shared reference for the 3D model viewer.

- Source: [`Models/Avocado/glTF-Binary/Avocado.glb`](https://github.com/KhronosGroup/glTF-Sample-Assets/blob/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/Avocado/glTF-Binary/Avocado.glb).
- Author: Microsoft (2017).
- Retrieved: 2026-12-11.
- License: [CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/), as stated by
  the model's `metadata.json` and `LICENSE.md`.
- Changes: renamed from `Avocado.glb` and placed under `fixtures/glb/`; content not altered.
- SHA-256: `ccc9c3ce56423720b09399c2351537207cd5a65f859f9e6e2f30922762f3abd4`.

## Licensed comic pages

`cbz/peppercarrot-ep01.cbz` and `cbz/peppercarrot-ep36.cbz` contain the 3 story pages of
*The Potion of Flight* and the 15 story pages of *The Surprise Attack*, from David Revoy's
*Pepper&Carrot*. The official source pages publish both episodes under Creative Commons
Attribution 4.0 International (CC BY 4.0). The image pixels are unchanged; the pages are
repackaged as CBZ files and named by their one-based reading order for the fixtures.

- Sources: [Episode 1](https://www.peppercarrot.com/en/webcomic-sources/ep01_Potion-of-Flight.html),
  [Episode 36](https://www.peppercarrot.com/en/webcomic-sources/ep36_The-Surprise-Attack.html).
- Retrieved: 2026-11-15 from the official low-resolution English page exports.
- License: [Creative Commons Attribution 4.0 International](https://creativecommons.org/licenses/by/4.0/).
- Attribution: *The Potion of Flight* — art and scenario by David Revoy; proofreading by Amireeti
  and Alex Gryson. *The Surprise Attack* — art and scenario by David Revoy; English translation by
  Arlo James Barnes, Bobby Hiltz, Estefania de Vasconcellos Guimaraes, Frederic Mora, GunChleoc,
  Karl Ove Hufthammer, Pierre-Antoine Angelini and Zane Waldman; proofreading by Craig Maloney;
  beta-reading by Arlo James Barnes, Bobby Hiltz, Christian Aribaud, Craig Maloney, Estefania de
  Vasconcellos Guimaraes, GunChleoc, Karl Ove Hufthammer, Nicolas Artance, Pierre-Antoine Angelini
  and Valvin. Both stories are based on the Hereva universe created by David Revoy, maintained by
  Craig Maloney, with writers Craig Maloney, Nicolas Artance, Scribblemaniac and Valvin, and
  correctors Alex Gryson, CGand, Hali, Marno van der Maas, Moini and Willem Sonke.
- Changes: page images were placed in a CBZ archive and renamed to `01.jpg` through `03.jpg` or
  `01.jpg` through `15.jpg`; image content was not altered.
- `cbz/peppercarrot-ep01.cbz` — SHA-256:
  `c86463519b9092d79ca015255f4bae8544a64a7ae6d418842acf61cd910e2655`.
- `cbz/peppercarrot-ep36.cbz` — SHA-256:
  `12de822bae7714e8b1ee92654959c37ca8d91b3267520b22639d3029f400b37d`.

## Published reading documents

`rtf/libreoffice.rtf` is an unmodified formatting regression document from LibreOffice's
RTF import corpus. Its repeated body paragraphs exercise a document produced outside this
repository, beyond the small format probes.

- Source: [`sw/qa/extras/rtfimport/data/165483.rtf`](https://github.com/LibreOffice/core/blob/34554daa75201720d66f503661ab6a6ea558eb73/sw/qa/extras/rtfimport/data/165483.rtf).
- Retrieved: 2026-11-14.
- SHA-256: `0202eae51297de1451e60025ca5d958c0cf3519542cc109e59cdcf0f665e9e63`.
- License: [LibreOffice's MPL 2.0 and LGPL 3.0 or later licensing](https://github.com/LibreOffice/core/blob/34554daa75201720d66f503661ab6a6ea558eb73/COPYING).

`epub/christmas-carol.epub` is an unmodified EPUB 3 download of *A Christmas Carol in
Prose; Being a Ghost Story of Christmas* by Charles Dickens, with the original illustrations
by John Leech. It tests a complete illustrated book with several spine entries.

- Source: [Project Gutenberg eBook 46](https://www.gutenberg.org/ebooks/46),
  [EPUB 3 download](https://www.gutenberg.org/ebooks/46.epub3.images).
- Retrieved: 2026-11-14.
- SHA-256: `8557960c8d5e62e23ebfeedacad8ad0a4ebf8d056c1ad37210b2a528c2a2d6cb`.
- Rights: the work and its 1843 illustrations are in the public domain; Project Gutenberg
  [marks this edition as public domain in the USA](https://www.gutenberg.org/ebooks/46).
  The Project Gutenberg name and redistribution terms are explained in its
  [permission policy](https://www.gutenberg.org/policy/permission.html).

`odt/christmas-carol.odt` is a generated Writer package from the same public-domain text. A
Python 3 standard-library conversion reads the two narrative spine XHTML bodies after the cover
from `epub/christmas-carol.epub`, preserves their paragraphs, headings, links and inline text,
and omits image, script and style elements. LibreOfficeDev 26.8.0.0.alpha0 (build
`2c87e51eeaa2b413ff4ae097b2705eea1995d8e5`) imports it with `--infilter='HTML (StarWriter)'`
and exports with `--headless --convert-to odt:writer8`. The result has 813 paragraphs and 26
headings, and no embedded images.

- Source EPUB SHA-256: `8557960c8d5e62e23ebfeedacad8ad0a4ebf8d056c1ad37210b2a528c2a2d6cb`.
- ODT SHA-256: `9db339a46c9272a2cfbad4e6d76bdc0a6bfe44dd177e2b482cdb88575290db0e`.
- Rights: the same public-domain text and Project Gutenberg terms recorded for the source EPUB.

`rtf/christmas-carol.rtf` is a LibreOffice RTF export of the same two narrative XHTML
chapters in the Gutenberg eBook 46 EPUB. The story text is public domain in the United States;
the export omits source images, scripts and styles while retaining headings, paragraphs and
Unicode punctuation. LibreOffice reads normalized UTF-8 HTML and writes RTF with
`--headless --convert-to 'rtf:Rich Text Format'`. It contains 813 paragraphs.

- Source EPUB SHA-256: `8557960c8d5e62e23ebfeedacad8ad0a4ebf8d056c1ad37210b2a528c2a2d6cb`
- RTF SHA-256: `2027bd808192553bd0ed6df32ee0b704402fa14867d8376279ca2ecb101c6e03`
- Rights: the same public-domain text and Project Gutenberg terms recorded for the source EPUB.

`docx/christmas-carol.docx` is a LibreOfficeDev 26.8.0.0.alpha0 conversion of the generated
`odt/christmas-carol.odt` using `--headless --convert-to 'docx:Office Open XML Text'`. It
retains 812 paragraphs from the two public-domain Gutenberg chapters and omits embedded images.
The source EPUB has SHA-256 `8557960c8d5e62e23ebfeedacad8ad0a4ebf8d056c1ad37210b2a528c2a2d6cb`.

- SHA-256: `3d7cd4710b19df2342f1003b45682253de5f284d6b1af93f474a71cc8612e1c4`
- Rights: the same public-domain text and Project Gutenberg terms recorded for the source EPUB.

`ods/number-formats.ods` is a two-sheet Calc workbook generated from fictional North Basin
budget and field-visit data. Openpyxl 3.1.5 writes the XLSX source; LibreOfficeDev 26.8.0.0.alpha0
converts it with `--headless --convert-to ods:calc8`. A deterministic ZIP post-processing step
removes the 30 cached display strings from numeric, date and time cells while retaining their
raw values, styles and data-style declarations. It is covered by this repository's licence.

- SHA-256: `2e958dc52c2dfdb551b6b5a31f1a6a4e0af2827c4b49a078c4abb63d70931b46`

`xlsx/row-fitting.xlsx` is an original one-sheet workbook of 12 rows that isolates merged cells,
frozen panes, hidden rows and columns, stored and missing row heights and wrapped text. An
openpyxl 3.1.5 script sets the column widths A 12, B 20, D 15 (hidden), E 30 and F 4.5, merges
`A1:C1`, `E2:E4` and `B8:C9`, hides row 3, stores heights of 30 pt (row 1), 60 pt (row 5), and
9 pt (row 11), leaves rows 6 and 12 without a height, wraps `B5`, `B6` and `B8`, uses a 20 pt
font in `B12`, and freezes panes at `B3`. The core properties carry the fixed date 2026-01-01
and a second script re-zips every member in sorted order with a 2026-01-01 timestamp. It is
covered by this repository's licence. LibreOffice 24.2.7.2 converts the same workbook to ODS and
PDF for the geometry comparison: it sizes the unstored wrapped row to 73.6 px and the 20 pt row
to 32.6 px, where Excel's one-line step of the font height plus two pixels gives 80 and 35 px.

- SHA-256: `0248dc479a63a8ed1bf0e527dc7927ca77715fd46b717ae6fbed96d48275cbb2`

`xlsx/chart-combos.xlsx` is an original one-sheet workbook, `Combo`, of fictional monthly figures
(A1:E7: Month, Sales, Costs, Profit and Margin for January to June) that carries three charts at
G2, G18 and G34, each 14 x 7.5 cm. An openpyxl 3.1.5 script writes it: a clustered `BarChart`
(Sales) plus a `LineChart` (Profit, circle markers, not smoothed) on the shared axis pair with the
legend at the bottom; a stacked `BarChart` (Sales and Costs, `$#,##0` value axis) plus a
`LineChart` (Margin, diamond markers, `0%` axis titled `Margin`, axis identifier 200 crossing at
the maximum) on a secondary value axis; and a horizontal percent-stacked `BarChart` of Sales and
Costs with value labels and the legend at the top. The core properties carry the creator `Swag
Scope tests` and the fixed date 2026-12-16, and a second script re-zips every member in sorted
order, Deflate, with a 2026-12-16 00:00:00 timestamp and mode 0644. It is covered by this
repository's licence. LibreOffice 24.2.7.2 converts the same workbook to PDF for the comparison:
it draws both groups, the right-hand `0%` axis with its title, centered labels in the stacked
and percent bars, and the legend above the plot.

- SHA-256: `eb9db278c1ca29d00f382d56485a420f8169ff5d74029747967c66db0e46fc95`

`xlsx/chart-legends.xlsx` is an original one-sheet workbook, `Legends`, of fictional monthly figures
(A1:C7: Month, Sales and Costs for January to June) and an XY series (E1:F7) that carries three
charts at H2, H18 and H34, each 14 x 7.5 cm. An openpyxl 3.1.5 script writes it: a `LineChart` of
Sales (smoothed) and Costs (not smoothed) with the legend at the left; a clustered `BarChart` of
Sales and Costs whose data labels use the number format `$#,##0` (the re-zip step adds
`sourceLinked="0"` to that `c:numFmt`, as Excel writes it) with the legend at the left; and a
`ScatterChart` in `smoothMarker` style with one smoothed series and the legend at the top. The sheet
is fitted to one portrait page for the comparison. The core properties carry the creator `Swag Scope
tests` and the fixed date 2026-12-16, and a second script re-zips every member in sorted order,
Deflate, with a 2026-12-16 00:00:00 timestamp and mode 0644. It is covered by this repository's
licence. LibreOffice 24.2.7.2 converts the workbook to PDF for the comparison: it puts the legend
column at the left edge, centered on the height, with the title centered over the whole chart,
draws the labels as `$1,200`, and draws smooth curves as cubic splines that overshoot more than
Excel's Bezier curves.

- SHA-256: `397730de09f3d337d264497ee29ae4f9784230d507cbd1d920239ec69fbdc789`

`xlsx/chart-groups.xlsx` is an original one-sheet workbook, `Groups`, of fictional monthly figures
(A1:E7: Month, Sales, Costs, Profit and Share for January to June) that carries two charts at G2
and G18, each 14 x 7.5 cm. An openpyxl 3.1.5 script writes it: a clustered `BarChart` of Sales and
Costs combined with a second clustered `BarChart` of Share whose value axis has the identifier
200, the `0%` format and crosses at the maximum (a secondary column group, titled `Sales and
share`, legend at the bottom); and a clustered `BarChart` of Sales combined with an `AreaChart` of
Costs on the shared axes (titled `Sales with a cost area`). The sheet is fitted to one landscape
page for the comparison. The core properties carry the creator `Swag Scope tests` and the fixed
date 2026-12-16, and a second script re-zips every member in sorted order, Deflate, with a
2026-12-16 00:00:00 timestamp and mode 0644. It is covered by this repository's licence.
LibreOffice 24.2.7.2 converts the workbook to PDF for the comparison: it draws the Share columns
as a cluster of their own, one column wide as the slot allows, centered on the category and in
front of the Sales and Costs pair, against the right-hand axis from -10% to 50%, and draws the
area behind the columns. Scope draws the columns the same way and names the area group it leaves
out in the chart.

- SHA-256: `5d30014940b65cdc3d24c0082651d9e9571e389872197d8cd21b6a4cc71b421a`

`xlsx/drawings/pictures-and-strokes.xlsx` is an original one-sheet workbook, `Drawings`, covered by
this repository's licence and written by a script with two generated bitmaps. It isolates cropped,
turned, flipped, framed and faded pictures, picture and pattern fills, dashes, line heads and labels
whose paragraphs differ.

- SHA-256: `1b1a80a686a6949569522b310625f1518441f3ae2f5f5317c4170532e957b682`

`xlsx/rules-gallery.xlsx` is an original three-sheet workbook of fictional figures. `Rules` holds
seven rows of data over columns B to H, each with its own conditional format: a data bar, a three
color scale, `3Arrows` icons with thresholds 0, 33 and 67, two cell-is rules (greater than 40 in
red, between 10 and 30 in bold green), a top-two rule in bold blue, a text-contains rule and a
duplicate-values rule; below it sit an external and an internal hyperlink, a note by `Tester` on A12
and the defined name `Total`. `Tbl` and `Tbl2` each hold a five-row table with the styles
`TableStyleMedium9` and `TableStyleLight15`. An openpyxl 3.1.5 script writes it, and a second
script re-zips every member in sorted order, Deflate, with a 2026-12-16 00:00:00 timestamp and mode
0644; the core properties carry the creator `Swag Scope tests` and the date 2026-12-16. It is
covered by this repository's licence. LibreOffice 24.2.7.2 converts the workbook to PDF for the
comparison: it draws the rules as Scope does, including the between rule, underlines hyperlinks
(Excel does not unless the cell style does) and draws no table style at all.

- SHA-256: `c547f9db3b0e9532581ca2f505007d0abdb8473707522a657cde5583a8cf3cb4`

`ods/chart-styles.ods` is an original one-sheet spreadsheet, `Styles`, of fictional monthly figures
(A1:C7: Month, Sales and Costs for January to June) with two embedded charts at E2 and E18, each
14 x 7.5 cm. An openpyxl 3.1.5 script writes an `xlsx` source (a `LineChart` of Sales with circle
markers and Costs, both `c:smooth`, titled `Smooth sales`, with a manual legend layout; and a
`BarChart` of Sales titled `Labelled sales` whose data labels show only the value in the number
format `$#,##0` with `sourceLinked="0"`), and LibreOffice 24.2.7.2 converts it
(`soffice --headless --convert-to ods`). A Python 3 script then edits `Object 1/content.xml`: it
adds an automatic style `ch2s` (10 pt, `#595959`) and, after `chart:title`, the element
`<chart:subtitle svg:x="4.7cm" svg:y="1.15cm" chart:style-name="ch2s"><text:p>Fictional monthly
figures</text:p></chart:subtitle>` (the converter writes no subtitle), and re-zips every member in
the original order with a 2026-12-16 00:00:00 timestamp, mode 0644, Deflate (`mimetype` stored).
It is covered by this repository's licence. Calc reads the converted package and draws the
subtitle under the title, the legend inside the chart at the saved box (`style:legend-expansion`
custom, 8.68 cm, 0.9 cm, 2.8 x 1.5 cm) with its entries spread over the box, the line series as
cubic splines (`chart:interpolation="cubic-spline"` on the plot-area style), and `$1,200` data
labels from the series style's own currency number style (`chart:link-data-style-to-source`
false).

- SHA-256: `296e48ead4859ff203bbd1bc9f91f6ad456a0e1ade3effb6f2d89604279aee25`

`ods/chart-combos.ods` is the LibreOffice 24.2.7.2 conversion of local `xlsx/chart-combos.xlsx`
(`soffice --headless --convert-to ods chart-combos.xlsx`), unmodified. It is covered by this
repository's licence. Its three embedded `chart:bar` objects store the same groups as Calc's own
combined chart types: a `chart:class="chart:line"` series among bar series, a series attached to
`secondary-y`, `chart:stacked`, `chart:percentage` and `chart:vertical` on the plot-area style, and
value-axis number styles. Calc draws the stacked chart's primary axis as `$4,000` at the top,
where its empty `number:currency-symbol` carries no `$` for the shared format engine.

- SHA-256: `fa52952375a491c2a469f0dcc4586959147a05eb2caf3980d31c641d64e3bf5f`

`ods/number-styles.ods` is an original single-sheet ODF 1.3 spreadsheet of 50 rows. Column A holds
a label and column B a number-styled value without any cached display text. A Python 3 zipfile
script writes `mimetype` (stored), `META-INF/manifest.xml`, `content.xml` and `styles.xml` with
fixed 2026-01-01 timestamps and mode 0644. `content.xml` declares, as automatic styles, number
styles for fixed decimals, grouping, minimum integer digits, prefix and suffix text, display
factors, percentages, scientific notation, fractions (free and fixed denominators), four
currencies, ISO and textual dates with weekday names, 12 and 24 hour times, fractional seconds,
elapsed hours and minutes (`truncate-on-overflow="false"`), a Boolean style, and two
`style:map` conditional styles. Each cell references its style through a `style:data-style-name`
cell style. The expected texts in `ods/numberstyles.swg` come from LibreOffice 24.2.7.2
`--convert-to 'csv:Text - txt - csv (StarCalc):44,34,76,1,,1033,false,true,true,false,false,-1'`,
whose ninth token exports cells as shown. It is covered by this repository's licence.

- SHA-256: `104e4532c6a5d33cccdd96f1c57cddfcadd6af47ec305e2e20513667d541c0e9`

`ods/column-charts.ods` is an original ODF 1.3 spreadsheet of one sheet, `Dashboard`, with
fictional crew-retention figures. A Python 3 zipfile script writes `mimetype` (stored),
`META-INF/manifest.xml`, `content.xml`, `styles.xml`, `Object 1/content.xml` and
`Object 2/content.xml` with a fixed 2026-12-16 00:00:00 timestamp, mode 0644 and Deflate. Twelve
columns are 1.1 in wide and rows 1 to 3 and 5 to 8 are 0.25 in high; row 4 is 3.4 in high. Cell
A4 holds a 5.4 x 3.1 in frame at offset 0.1 in, 0.1 in that embeds Object 1, a `chart:bar` with
two series (`#004586` Stayed, `#ff420e` Left) over four tenure bands, an axis title on each axis,
major grid lines, an end legend and a plain wall. Cell G4 holds a frame saved as 4 x 2 in at offset
0.05 in, 0.1 in with `table:end-cell-address="Dashboard.K4"`, `table:end-x="0.35in"` and
`table:end-y="3.2in"`; it embeds Object 2, a two-series chart of three categories whose Yes series
has no cell under `Unknown`. Each chart's cached `local-table` holds the data. LibreOffice 24.2.7.2
resizes the second frame to 4.7 x 3.1 in from its end cell and draws the Yes gap
(`--convert-to pdf`). It is covered by this repository's licence.

- SHA-256: `9d63deb2a3d794ab68cb88b3aa59d8825ce8382a663554c5b15716ab14901162`

`ods/frozen-panes.ods` is an original three-sheet workbook written by LibreOffice 24.2.7.2 through
its UNO API so that Calc itself records the view settings. A Python 3 script starts a headless
`soffice`, creates an empty spreadsheet, renames the first sheet `Both` and adds `Rows` and
`Free`, writes `Col 1` to `Col 12` into row 1 and the number `row * 100 + column` into rows 2 to 40
of columns A to L on every sheet, and sets the view zoom to 130 percent. On `Both` it calls
`freezeAtPosition(2, 3)`, scrolls to the right and selects G13. On `Rows` it calls
`freezeAtPosition(0, 1)` and selects D6. On `Free` it calls `splitAtPosition(300, 200)` for a free
split. Sheet `Both` is made active and the document is stored with filter `calc8`. A second
Python 3 script rewrites the package with `zipfile`, keeping the member order, using a fixed
2026-12-16 00:00:00 timestamp, mode 0644 and Deflate (`mimetype` stored), and replacing the
creation and modification dates of `meta.xml` with `2026-12-16T00:00:00`. The saved
`settings.xml` records for `Both` the split modes 2 and 2, split positions 2 and 3, `PositionRight` 5,
`PositionBottom` 3 and cursor 6, 12; for `Rows` the modes 0 and 2 and `PositionBottom` 1; for
`Free` the modes 1 and 1. It is covered by this repository's licence.

- SHA-256: `7de20995e492de0f563108eff2d6b3aa541feb1ebfa1730728063897c0a4cc79`

`ods/mixed-splits.ods` is an original two-sheet workbook, `Cols` and `Rows`, covered by this
repository's licence. GENERATION METHOD: a Python 3 script starts a headless LibreOffice 24.2.7.2,
creates a spreadsheet through the UNO API, renames the first sheet `Cols` and adds `Rows`, writes
`Col 1` to `Col 12` into row 1 and the number `row * 100 + column` into rows 2 to 40 of columns A to
L on both, calls `splitAtPosition(0, 200)` on `Cols` and `freezeAtPosition(0, 1)` on `Rows`, and
stores the document with filter `calc8`. Calc's UNO API cannot combine a frozen axis with a free one,
so a second script rewrites the saved `settings.xml` by hand to the combination Calc also saves from
its window: `Cols` gets `HorizontalSplitMode` 2 and position 2 (two frozen columns) beside
`VerticalSplitMode` 1 at 200 pixels, `PositionRight` 4, `PositionTop` 1, `PositionBottom` 12, cursor
G15; `Rows` gets `VerticalSplitMode` 2 and position 1 (one frozen row) beside `HorizontalSplitMode` 1
at 300 pixels, `PositionLeft` 1, `PositionRight` 5, `PositionBottom` 6, active range 2, cursor C8.
LibreOffice 24.2 loads the patched file and stores the same modes, positions and origins again. The
script then re-zips the package with `zipfile`, keeping the member order, with a fixed 2026-12-16
00:00:00 timestamp, mode 0644 and Deflate (`mimetype` stored), and sets the `meta.xml` dates to
`2026-12-16T00:00:00`.

- SHA-256: `cbd4949e1e55338647b79b5fc5c9f63539998850f39079e8f681f72712a7f0f8`

`ods/scatter-charts.ods` is an original single-sheet workbook named `Points` covered by this
repository's licence. GENERATION METHOD: a Python 3 script starts a headless LibreOffice 24.2.7.2,
creates a spreadsheet through the UNO API, renames the first sheet `Points`, writes the headers
`Dose`, `Response` and `Control` into row 1 and seven rows of numbers into A2:C8, and inserts three
XY charts through `Charts.addNewByName` at fixed sheet positions: `Dose` (lines and symbols, two
series, titles `Dose response`, `Dose (mg)` and `Response`), `Points` (symbols only) and `Curve`
(`CurveStyle` cubic spline). The package is re-zipped with `zipfile`, keeping the member order, with
a fixed 2026-12-16 00:00:00 timestamp, mode 0644 and Deflate (`mimetype` stored), and the
`meta.xml` dates set to `2026-12-16T00:00:00`.

- SHA-256: `895aa363aa8dd813ddd519f5cf217a35aab87743433cadf5da15be62d1f34723`

`ods/chart-callouts.ods` is an original single-sheet workbook named `Releases` covered by this
repository's licence. GENERATION METHOD: a Python 3 script starts a headless LibreOffice 24.2.7.2,
writes `Month` and `Downloads` with seven months into A1:B8, inserts the line chart `Callout`
titled `Release downloads` without a legend at A:B from 3.5 cm, and adds to its draw page through
the chart document's UNO API a `TextShape` reading `1.8 released` (3.6 by 1.3 cm at 8 cm, 0.9 cm;
red border, light yellow fill, text centered) and a `LineShape` from 7.2 cm, 1.5 cm to 8 cm, 3.2 cm
with the `Arrow` end marker. Calc saves them after the plot area as `draw:frame` with a
`draw:text-box` and a `draw:line`. The package is re-zipped as above.

- SHA-256: `e9f27b1f1168fe73b7fff114ece34088ddf82fecdc03b33b6faf8c014a6f4865`

`ods/drawings.ods` is an original two-sheet workbook, `Charts` and `Drawings`, covered by this
repository's licence. GENERATION METHOD: a Python 3 script starts a headless LibreOffice 24.2.7.2
and builds it through the UNO API. `Charts` holds four fictional goods with two series in A1:C5 and
five charts inserted by `Charts.addNewByName`: a pie with percentages (`Share`), a two-series ring
(`Rings`), overlaid and stacked areas (`Overlaid`, `Stacked`) and a pie with values whose
`StartingAngle` is 0 (`Turned`). `Drawings` holds an original Pillow PNG of a blue banner at two
sizes, custom shapes of the types rectangle, ellipse, round-rectangle, isosceles-triangle,
right-arrow, diamond, trapezoid, rectangular-callout and a rectangle turned by 20 degrees, a text
shape, a rectangle, a line with the `Arrow` end marker, and a group of an ellipse and a rectangle.
Its picture and shapes are anchored to the sheet. The package is re-zipped as above with 2026-12-22
dates.

- SHA-256: `0ecc8ee30ee4a6c9a55c8cc8ae639e7bc4cd3060a88754b2f51bdd8c1d36682c`

`ods/rules-gallery.ods` and `ods/sparklines-tables.ods` are the LibreOffice 24.2.7.2 conversions of
the local `xlsx/rules-gallery.xlsx` and `xlsx/sparklines-tables.xlsx`, covered by this repository's
licence. They carry the same rules and sparklines in Calc's own elements.

- SHA-256 (`rules-gallery.ods`): `44dd55d130bf20e382253233a9297e5231d3eb8eb05d184c5ded18cbb4e3f201`
- SHA-256 (`sparklines-tables.ods`): `895b274be8e0e080c1fcccf2b0074522935b2376e8b56d2950935247a9fa50e1`

`ods/number-locales.ods` is an original single-sheet ODF 1.3 spreadsheet named `Names` of 19 rows
and 13 columns. A Python 3 zipfile script writes `mimetype` (stored), `META-INF/manifest.xml`,
`content.xml` and `styles.xml` with a fixed 2026-12-16 00:00:00 timestamp, mode 0644 and Deflate.
Column A holds the date serial number; the rows are the seven days from Sunday 2026-03-01 and the
first day of each month of 2026. Columns B to M hold the same serial under twelve date styles, three
for each of `number:language` es, it, pt and nl (with the countries ES, IT, PT and NL): the
abbreviated weekday, day, abbreviated textual month and year; the full weekday, day, full textual
month and year; and a quarter, long quarter, week-of-year and era style. The expected texts in
`ods/numberstyles.swg` are the corresponding cells of LibreOffice 24.2.7.2
`--convert-to 'csv:Text - txt - csv (StarCalc):44,34,76,1,,1033,false,true,true,false,false,-1'`.
The quarter columns are only recorded to show that Scope leaves them unformatted: Calc writes
`T1 1er trimestre 9 d.C.` for Spanish and `T1 1o trimestre 9 dC` for Italian. It is covered by this
repository's licence.

- SHA-256: `96d3a363e0017ff4a4355ed61b2434962dd697e49d7291a52a1d06eadbe0fdfd`

`docx/poi-sample.docx`, `docx/poi-pictures.docx`, `xlsx/monthly-budget.xlsx`, and `pptx/poi-sample.pptx` are
unmodified, populated sample documents from Apache POI's test corpus at commit
[`47dcff769bb395034dddfd59c4609659b6dbc6a4`](https://github.com/apache/poi/tree/47dcff769bb395034dddfd59c4609659b6dbc6a4/test-data).
They exercise actual Word paragraphs, mixed embedded pictures, a monthly budget workbook with formulas, and a two-slide
PowerPoint presentation. They are openly licensed samples, not public-domain works.

| Local fixture | Upstream file | SHA-256 |
| --- | --- | --- |
| `docx/poi-sample.docx` | [`test-data/document/SampleDoc.docx`](https://github.com/apache/poi/blob/47dcff769bb395034dddfd59c4609659b6dbc6a4/test-data/document/SampleDoc.docx) | `ea2c517bd7be4628887eb97f630334b93b894f4522d2c0adae263e602d76df92` |
| `docx/poi-pictures.docx` | [`test-data/document/VariousPictures.docx`](https://github.com/apache/poi/blob/47dcff769bb395034dddfd59c4609659b6dbc6a4/test-data/document/VariousPictures.docx) | `c1eecbca7de9f99e21c677e1d5b045eaa1d5a442eff4c82f0cbe9af93726a070` |
| `xlsx/monthly-budget.xlsx` | [`test-data/spreadsheet/simple-monthly-budget.xlsx`](https://github.com/apache/poi/blob/47dcff769bb395034dddfd59c4609659b6dbc6a4/test-data/spreadsheet/simple-monthly-budget.xlsx) | `cae00c6894b95743017aeded4186f15a12c2d8382d71760029df490d58197db6` |
| `pptx/poi-sample.pptx` | [`test-data/slideshow/SampleShow.pptx`](https://github.com/apache/poi/blob/47dcff769bb395034dddfd59c4609659b6dbc6a4/test-data/slideshow/SampleShow.pptx) | `bfb4b2f07c9233afd2f32aa5781d849d0c7d225bf03721a10becf487b481d828` |

- License: [Apache License 2.0](https://github.com/apache/poi/blob/47dcff769bb395034dddfd59c4609659b6dbc6a4/legal/LICENSE).
  The complete license text is also reproduced for other Apache fixture copies in
  `std/modules/gui/tests/README.md`.

`pptx/cluster-analysis.pptx` is an unmodified 97-slide lecture presentation for Chapter 7,
“Cluster Analysis: Basic Concepts and Algorithms,” by Michael Hahsler. It includes the original
lecture diagrams, plots, images, and explanatory text. The source repository licenses its code and
documents under Creative Commons Attribution 4.0 International; retain the author attribution.

- Source: [`slides/chap7_basic_cluster_analysis.pptx`](https://github.com/mhahsler/Introduction_to_Data_Mining_R_Examples/blob/20c7552f3463b6f676e7e26af4824e7161c5e6c9/slides/chap7_basic_cluster_analysis.pptx)
- License: [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), as stated by the source repository.
- SHA-256: `ecc42f66a27aff603fb34d4e58707a5f39dee346486e8652a1a2ad5e0d668a58`

`pptx/chap2-data.pptx` is an unmodified 71-slide lecture presentation for Chapter 2,
“Data,” by Michael Hahsler. It contains 19 DrawingML tables and 8 embedded OLE frames; its source
repository licenses the documents under Creative Commons Attribution 4.0 International. Retain
the author attribution.

- Source: [`slides/chap2_data.pptx`](https://github.com/mhahsler/Introduction_to_Data_Mining_R_Examples/blob/20c7552f3463b6f676e7e26af4824e7161c5e6c9/slides/chap2_data.pptx)
- License: [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), as stated by the source repository.
- SHA-256: `c5c37fee416e27823754218da5aeae7807eb46ba13896992144b0f05969f412e`

`pdf/openmp-reference.pdf` is an unmodified 67-page LLVM OpenMP runtime reference manual
already present in the GUI test corpus. It exercises both the beginning and end of a real
technical document.

- Source: `std/modules/gui/tests/fixtures/pdf/llvm-openmp-reference.pdf`, originally
  [`openmp/runtime/doc/Reference.pdf`](https://github.com/swag-lang/swag/blob/7328b93084641fe1a86577aefc98c093b26133e5/llvm/openmp/runtime/doc/Reference.pdf).
- SHA-256: `bf61427504a7cc96c532c220c9f5ecc58e7c05374617e4e3de21ce987ba2b8e6`.
- License: the upstream LLVM project license; see the full provenance and license notice in
  `std/modules/gui/tests/README.md`.

## Other sources

`mp4/glint-aac-mjpeg.mp4` is the 10-frame synthetic MP4 fixture documented in std/video's test
corpus. Its picture is generated colour blocks and its sound is generated stereo sine waves.

- SHA-256: `3414695932df3598a24212796c46183a3cce46d7c81dba7b60eef6886047ab63`
- License: same as this repository; the glint AAC encoder used for the generated sound is MIT
  licensed and its notice is reproduced in std/audio.

`mp4/ffmpeg-h264-baseline.mp4` is one of the nine ffmpeg encodings of the synthetic clip documented in
std/video's test corpus: 64x48, 20 frames, Constrained Baseline. The video viewer needs an H.264
stream because that is the one codec whose decoder hands its pictures over as planes, and the
viewer takes a different path for those.

- SHA-256: `bd42f819cf870879a1e7152adb804feb0329969d094ef756a57ea9651081b6e2`
- License: same as this repository; the picture is generated, not a third-party recording.

`mkv/ffmpeg-h264-two-aac.mkv` is the Matroska fixture documented in std/video's test corpus. It
stream-copies the synthetic H.264 clip above and maps the generated AAC-LC track of
`mp4/glint-aac-mjpeg.mp4` twice, with the first copy marked as default. The video viewer uses it to
exercise the visible audio-track selector and its transport handoff.

- SHA-256: `36c7ad0fdee8156478589265ad51a3025d8c7822904fd504c82e7dd50bfd2c5d`
- License: same as this repository and its two generated source fixtures.

`pdf/sample.pdf` is an unmodified copy of Apache PDFBox's
`examples/src/test/resources/org/apache/pdfbox/examples/pdmodel/document.pdf` at commit
`d74ddf04c6a9d8e1fd58a42d90ab7ce2b62a9b8d`. It gives the PDF viewer a file produced outside the
Swag PDF writer and covers a PDF 1.4 classic cross-reference table with a Flate content stream.

- SHA-256: `a31f3b5fc79e6ae2703f9d2817af088f29aef4937e370b173512d820a9972c35`
- License: Apache License 2.0. The complete upstream provenance and license notice are reproduced
  in `std/modules/gui/tests/README.md`.

`pdf/object-stream.pdf`, `pdf/rotation.pdf`, and `pdf/jpeg.pdf` are unmodified copies
of the corresponding `pdfbox-*` files in `std/modules/gui/tests/fixtures/pdf`. They cover
cross-reference/object streams, rotated pages, and JPEG image objects respectively. That
corpus' `std/modules/gui/tests/README.md` records their exact upstream paths, SHA-256 hashes and Apache 2.0
licence. `pdf/ccitt.pdf` copies the repository-generated `synthetic-ccitt-cmyk.pdf` from
the same GUI corpus.

The SwagScope raster fixtures in this matrix are generated locally or have their source and licence
recorded individually. Its DDS, KTX2, PSD and EXR fixtures below contain no upstream image data.
Separately licensed POI presentation image assets are unchanged.

`dds/imageset-array.dds` and `ktx2/imageset-array.ktx2` are generated texture arrays. Each has two
layers and two mip levels with distinct synthetic colors. `psd/imageset-layers-0.psd` has three
original color layers measuring 4×4, 2×2 and 2×2, written with ImageMagick 7.1.1-43 Q16.
`exr/imageset-parts.exr` has two named 2×2 scanline parts with synthetic RGB float channels,
written with OpenEXR 3.5.4 and NumPy. The fixtures use no external
artwork or image data; these generated fixtures are covered by this repository's licence.

- `dds/imageset-array.dds` SHA-256
  `8cfca1b95229312860c6786a3a5c293378a4ccef529f87a532aa87017d803c0f`
- `ktx2/imageset-array.ktx2` SHA-256
  `cfe6197524baa6adb1b22e1b936e9181f63e9f3b95ab7ebb37d2ff8942a95217`
- `psd/imageset-layers-0.psd` SHA-256
  `d76ff457b41cfe93cfd3e565758c7c3c1fbc4148d9b7cd27eb47672c3f9628cc`
- `psd/layers-masks.psd` (procedural layers with masks, copied from the Pixel corpus) SHA-256
  `ac5e514a296da6bc4ab91551f95f916dca460e06067d90930977ff2086c0c8e4`
- `exr/imageset-parts.exr` SHA-256
  `d0c74f53fa0e890be2c3e44ae97c6fcd723dee9d1f3af8b4c10ad6c28096ebf7`

`png/sample.png`, `jpg/sample.jpg`, `bmp/sample.bmp`, `tga/sample.tga`, `jpg/cmyk.jpg`, and
`jpg/progressive.jpg` were drawn with Pillow 12.3.0 from original geometry. They depict a
fictional watershed. These generated images are covered by this repository's licence.
The format tests exercise `.jpeg` with a temporary copy of `jpg/sample.jpg`.
Copies appear in `docx/image.docx`, `odt/image.odt`, `odp/sample.odp`,
`rtf/pictures.rtf`, and `rtf/alternate-picture.rtf`.

| Generated file | Format properties | SHA-256 |
| --- | --- | --- |
| `png/sample.png` | RGB, 512×512 | `3304c4b972b9a80095f643b857cf352c6213bd36f4c0c71d1d392fcf6d1f43d8` |
| `jpg/sample.jpg` | baseline RGB JPEG, 1024×768 | `31efe8f0aac20ddd5783bd1e580421dcb0c65153ae3a3d0ef27c7edf53cb1a7e` |
| `bmp/sample.bmp` | 24-bit RGB BMP, 4×4 | `911f8622dd9f2eed1fc5d904539b85219917549441bbddf4119a6c1460f44679` |
| `tga/sample.tga` | 24-bit RLE RGB, 660×441 | `9d0565eea6f1dc93c0a6a373ccaa06aec0faa4d0911c3789dd5c8d3757d5afa2` |
| `jpg/cmyk.jpg` | four-component CMYK JPEG, 48×32 | `f730e8550ff124f4b06bf6f7f1c7077b0678c524a31e9763c3be86eb89375230` |
| `jpg/progressive.jpg` | progressive RGB JPEG, 660×441 | `75abcdd9469fb92d0cd5b8790f20dcc8bfab4d6ce0ad7840828c13007de999f4` |
| `docx/image.docx` | embeds generated JPEG | `cc8f6a260c9280fcd90b48bd87b0de5f77ea062ffb5d71e97c5e3b00ad6470f1` |
| `odt/image.odt` | embeds generated JPEG | `4f44eccacacf69ad8c668d37de94a43ed05db8d7621d8e55073615dae957e0e8` |
| `odp/sample.odp` | embeds generated JPEG | `66156cbef6bae6d81d01b9ec6affcd604b70f992ecbc21b61b9e24d9bdadba0a` |
| `rtf/pictures.rtf` | embeds generated JPEG | `261165494e460a7c571be8d79306c0ad49563700a73ad9af27030882c0aa7f50` |
| `rtf/alternate-picture.rtf` | embeds generated PNG fallback pair | `e1f95386de36dd469e7061e4c101bb86269df9d1fa20b54fbd2326eacd1fe48b` |

The synthetic image sequences, multi-resolution icon, and three-page TIFF were generated
with Pillow 12.3.0. The source is procedural
geometry only; it reads no external images, profiles, fonts, or random data. The APNG, GIF, and
WebP each contain three visibly distinct 320×240 watershed frames, durations 40/120/80 ms and a
finite loop count of 1. TIFF pages have different dimensions (320×220, 240×360, 400×260), and the
ICO has 16, 32 and 48 pixel variants. The format tests generate the `.tif` alias from the TIFF
fixture. All files are covered by this repository's licence.

| Generated file(s) | Format properties | SHA-256 |
| --- | --- | --- |
| `apng/imageset-animation.apng` | 3-frame APNG, finite loop | `763cea335c91a67fa3e5cc8480d91faa93ca6bdbe1aeb76f75907c98ca1ff24b` |
| `gif/imageset-animation.gif` | 3-frame GIF, finite loop | `ed479475b49a2818b30a4a576acf79d6668835ce329d8549e5f796dc07e60d72` |
| `webp/imageset-animation.webp` | 3-frame lossless animated WebP, finite loop | `b1538f8713ebd4a3012619c7f1a4312db6a027593a82e5f926e83479e88f78e3` |
| `ico/imageset-icons.ico` | ICO with 16×16, 32×32 and 48×48 images | `6cf63dcc6c5741436a6368bed1ca6cf6e93a647abbbf311edc1e0aa02b2c9ac5` |
| `icns/generated-icons.icns` | ICNS with eleven icons from 16×16 to 128×128, the Pixel fixture of the same name | `ad04fa648a00f16c2edca63871eeda33c1157998fec81f5bc600300e6ad67a40` |
| `tiff/imageset-pages-raw.tiff` | 3 raw RGB pages with varying dimensions | `91bce2e96af18248cf379e4bf8c3ba3535a9576a908192655cfe70ae2b768bf8` |

Audio and video `viewer.*` files likewise copy the corresponding fixtures in the standard Audio
and Video test corpora; their source names and format variants are listed in `README.md` here.

`png/title.png` and `png/qrcode.png` are unmodified copies of the two images of the InDesign layout sample
published for the iOSDC Japan 2025 pamphlet article. They give the explorer and reload tests real
images produced outside this repository.

- Source: `https://github.com/kotetuco/iOSDC-Japan-2025-Pamphlet-Sample/tree/main/AffinityPublisher`
  and `https://github.com/kotetuco/iOSDC-Japan-2025-Pamphlet-Sample/tree/main/images`
- Retrieved: 2026-09-03
- SHA-256: `2f3d5a98266f217c56e9d2c279274f5367e2f8d50201f1bd48a6a1e072cf408a` (title) and
  `a4e4ee6c8b36785bfcbcaf70c307ca8a7ffd0bb14eba0458623367f908e263a0` (QR graphic).
- License: MIT. The upstream repository carries the complete license notice.

`mkv/rv40-legacy-clock.mkv` is an unmodified copy of the synthetic 96x64, nine-frame RV40 fixture
in `std/modules/video/tests/fixtures/mkv`. Its provenance, encoder settings, and timestamp
mutation are documented in `std/modules/video/tests/README.md`. It contains only generated picture
samples and no audio. It verifies RV40 opening and seeking through Swag Scope's planar viewer.

- SHA-256: `3f0ae80c6a2a54412c938a7105ffc1c6a5df2eb580f90454d7ec85d43f31f01a`
- License: same as this repository.

`exe/console.exe` is a Windows console program built by this repository's compiler from a module
whose `#main` is empty (`swc build -bc release`). The binary viewer's report page is photographed
on it: a PE32+ image with its sections and its imports, small enough to keep in the tree.

- SHA-256: `3bde0ddc065ea3b2497607f7d615ea420dad2e96b3fcd18d8a02d6cc1d35a0c9`
- License: same as this repository.

`ods/monthly-budget.ods` is a LibreOffice Calc conversion of `xlsx/monthly-budget.xlsx`
listed above (Apache POI test corpus, Apache License 2.0). It retains that file's content and
licence; this derived package exercises genuine ODF saved strings, styles and geometry.

- Producer: LibreOfficeDev 26.8.0.0.alpha0, build 2c87e51eeaa2b413ff4ae097b2705eea1995d8e5;
  headless `--convert-to ods:calc8`.
- SHA-256: `b1c87161311b219b1e1e18d514e78d87e7a0b0612813095b13839a0b7819831e`
- License: Apache License 2.0, as for the source workbook above.

`odp/poi-sample.odp` is a LibreOffice Impress conversion of `pptx/poi-sample.pptx` listed
above (Apache POI test corpus, Apache License 2.0). It retains that presentation's slide and note
content under the source licence and exercises real Impress master/presentation styles.

- Producer: LibreOfficeDev 26.8.0.0.alpha0, build 2c87e51eeaa2b413ff4ae097b2705eea1995d8e5;
  headless `--convert-to odp:impress8`.
- SHA-256: `0ff4fc9ee286c9a642666de4ac3a30d30e40ea43ab4436e470c0e357fd09d49a`
- License: Apache License 2.0, as for the source presentation above.

`tar/field-kit.tar` is a USTAR archive of fictional text and CSV content. It contains no third-party material and is covered by this repository's licence.

- SHA-256: `c894b190c621cb1fee49319b034aec8d15991ac3aa448032e3de1e99df8e1765`
- License: same as this repository.

`tar/pax-field-kit.tar` is a POSIX PAX archive of fictional text. It contains no third-party
material and exercises an extended header containing a long member path.

- SHA-256: `51c304948a936659bf63ae4d13ae992f4ff3ddb4341b61f057f7ea60cfb3fcdb`
- License: same as this repository.

`ipynb/field-notes.ipynb` is a fictional repository-authored Jupyter field notebook. Its prose,
code, observations, error, and MIME examples are generated for tests; it contains no external assets
or copied text. It is covered by this repository's licence.

- SHA-256: `1eef6b5925196899ed019384754d90caf352b70b8ffee5e4625a74338a86089a`

`ipynb/field-display.ipynb` is generated CC0-1.0 JSON containing a fictional tabular field summary
as `text/plain`, with inert HTML and SVG sibling MIME values. It contains no external assets.

- SHA-256: `90958817efa3fde71da9f79e9bc2137163620016d5e19d6e1762d9d99abe54ce`
- License: CC0-1.0 (declared in the notebook metadata).

`bz2/`, `xz/`, `7z/`, `iso/`, `cab/` and `rar/` hold synthetic archives of the same fictional field kit as the
GZIP fixtures (`data/observations.csv` 45 bytes, `notes/README.txt` 29 bytes, `src/sensor.cpp` 28 bytes). A
deterministic Python 3 script wrote them with the standard `bz2`, `lzma`, `zlib` and `tarfile` modules (`.tar.bz2`,
`.tar.xz`, `.txt.bz2`, `.txt.xz`), py7zr 1.1.4 (`7z/`, whose member timestamps are the generation time), and hand-written container writers for the rest:
`iso/field-kit.iso` carries a primary tree with `;1` names plus a Joliet tree; `cab/field-kit.cab` is stored and
`cab/field-kit-mszip.cab` adds a 90,000-byte `data/big.txt` so the deflate window crosses 32 KiB blocks;
`rar/field-kit.rar` (RAR5) and `rar/field-kit-v4.rar` store every member, and `rar/field-kit-packed.rar` marks one RAR5
member as compressed (method 3, payload not decodable) to exercise malformed compressed data. All are covered by this
repository's licence and contain no third-party material.

- SHA-256 `7z/field-kit-bzip2.7z`: `299eab57474a15e8f586572700c9e59cef5108d23648878b55be805f04f222ff`
- SHA-256 `7z/field-kit-copy.7z`: `800599eccdd96cf184f5f017c7906562a0f31732b2bd0cd3402eec563dcc09c8`
- SHA-256 `7z/field-kit-deflate.7z`: `399a05c96e0da5bcd6d612c94a4e21234df762049d2e31963f6583aa88195a86`
- SHA-256 `7z/field-kit.7z`: `1fabeba48aecfd7eb0d974877bae5f8a66a8fdbe31b7b5efbf22f21682a9c3ea`
- SHA-256 `bz2/field-kit.tar.bz2`: `f9973bf07acf46ec8593a16da8a7732cc848727685802f045619a5f3f8e1d162`
- SHA-256 `bz2/field-notes.txt.bz2`: `d9b1e5737ec9ffa9cf374ba27bd66d1b289e3bac4170af32059774d5757afddb`
- SHA-256 `cab/field-kit-mszip.cab`: `15a8c7db98a6c0c2f54b99706e99ecd5a535f2cf3e8acc23f57dfad59f78e92f`
- SHA-256 `cab/field-kit.cab`: `58c4665f35468df27633e4ee04820b1f8419a0cbdd198351afe1d6240026eb55`
- SHA-256 `iso/field-kit.iso`: `5c9790b661aefad19f79af22739b5d87ad439aad41f836749d53b56a8f349bd4`
- SHA-256 `rar/field-kit-packed.rar`: `3a720232e97e20a6db90136918ae22d6780bd419c20f096418973806942fcaa6`
- SHA-256 `rar/field-kit.rar`: `4e0c696d0b81be184b855b24362b496f27ad0dd3539d200061e198017bf0243b`
- SHA-256 `xz/field-kit.tar.xz`: `c3b4764bc75df7a41e3cae47c8d744673b4ad1dea54d4dde03732a72deb2d062`
- SHA-256 `xz/field-notes.txt.xz`: `ed9db6133aa8134c186e206f166a26ecaea9a7d07f9ef5ea8ea9df8117ae8cc3`

RAR 7.01 wrote the synthetic `rar/repeated-notes.rar`, `rar/branch-code.rar` and `rar/delta-columns.rar`
fixtures with a 128 KiB dictionary and CRC-32. The first repeats a single 26-byte note 8,192 times,
the second reuses the 4,096-byte code below with forced x86 branch filtering (`-mce+`), and the third
stores three interleaved byte ramps with forced delta filtering (`-mc3d+`). UNRAR 6.21 extracted
all three members byte for byte. `rar/wrong-checksum.rar` flips the note's recorded member CRC and
recalculates the enclosing header CRC. `rar/solid.rar` and `rar/encrypted-member.rar` cover the unsupported
solid and password-protected cases. `rar/arm-blocks.rar` has one handwritten ARM filter block and one
block that reuses its Huffman codes. UNRAR confirms the four restored instructions and four trailing
bytes. All seven contain original synthetic content under this repository's licence.

- SHA-256 `rar/arm-blocks.rar`: `1f62c8073545602914c9f7f2e3224a26f205b9c0911708a9b9a717e6a5b5a7e2`
- SHA-256 `rar/repeated-notes.rar`: `68d4a3d65ddc295c9274ca0905ee111865dc36d4006f95f1accf89833d590e9e`
- SHA-256 `rar/branch-code.rar`: `677e17af7b2ca46d3950a5cdde8db2553669b776bee583ed365aa6ce19ced2b2`
- SHA-256 `rar/delta-columns.rar`: `ee7fd2a8bfe8f9f9f181dc35c6cdcb6a28d866d9f4a5ad6c9f6f31fed746a6d2`
- SHA-256 `rar/wrong-checksum.rar`: `e2d58c23d512608535ee15af58455b9b86061e29f522077782ec44d142f0ea9d`
- SHA-256 `rar/solid.rar`: `91c4521538feceaf65079a7b562a332467b92b8bc5a94e5142b49d7aa59f43ce`
- SHA-256 `rar/encrypted-member.rar`: `0ea563f0d0ed12c37216a08bafe18282f296e1e44a186a847a99c0dc31e23855`

Further fixtures extend the field kit. `7z/code-*.7z` and `xz/code-*.xz` hold 4,096 bytes of synthetic x86-like
code (256 blocks with CALL and JMP operands) behind BCJ, ARM and delta filters (py7zr 1.1.4 and Python `lzma`;
the xz files use SHA-256, CRC-64 and CRC-32 checks). `7z/field-kit-libarchive.7z`, `cpio/*.cpio` (newc and odc, with
a symbolic link) and `iso/field-kit-rockridge.iso` (Rock Ridge, no Joliet) were written by bsdtar 3.7 and
genisoimage. `cab/field-kit-lzx.cab` was written by a small LZX encoder (verbatim, aligned and uncompressed blocks, E8
translation, window 2^16) and extracted with cabextract 1.11 to confirm the encoder; the same tool confirmed the MSZIP
and stored cabinets. `rar/field-kit-v4.rar` and `rar/field-kit.rar` were read back by bsdtar. `zst/field-note.txt.zst` is
one Zstandard frame with a single raw block. The fixtures carry no third-party material.

- SHA-256 `7z/code-bcj.7z`: `464b8dc456e5d6a0bcf52ebabd77a7fe94c7ea8f40cc3a8e4d53c361a29c98d2`
- SHA-256 `7z/code-arm.7z`: `48fdcfa92781c9ae7acccdf02f9c01e091fb5eac4235691e941511bbd5eb1f2a`
- SHA-256 `7z/code-delta.7z`: `3204414deb761846902c743c8b317d3f62f7ad82a71bb9f62c583b98441db2c5`
- SHA-256 `7z/field-kit-libarchive.7z`: `50d8aca1af04102413eb7fde9eb7b5fa4f0fe7e0c3861e3c7699c7bd6b8fbf0b`
- SHA-256 `xz/code-bcj-sha256.xz`: `ece4cd98c84c8cf7960ce9620635345dc902dd03eb22c0658e0beca0a8fb1d13`
- SHA-256 `xz/code-delta-crc64.xz`: `202c6d55005981716b1eeadc78685fa0b051d4c2fdcd027c9a8556670adafecc`
- SHA-256 `xz/code-arm.xz`: `88ee55f2109672f5a46cb0c096ec2c9d3ddb7adbecb25087087f24ebae2f552c`
- SHA-256 `cab/field-kit-lzx.cab`: `6fd9c3cc15c1d310a2d98b1ec9fe1e20109c2ed4e8bb699e54744c2c904dab23`
- SHA-256 `cpio/field-kit-newc.cpio`: `2095bce1feaac6bf6fcbbab755c46b1b543501af706a14cecfe82a71a19dbfd9`
- SHA-256 `cpio/field-kit-odc.cpio`: `840d17ffa2f73c21eebce25371e194cccdc2718e5eb7110228f38b9a84ec453f`
- SHA-256 `iso/field-kit-rockridge.iso`: `881fb3cbae2206aa87eb66d8452684ffb28ddcb65ee7ddb9dba489844ad25fea`
- SHA-256 `zst/field-note.txt.zst`: `3323ac842caab53a5be3c54acdf41bc89b8b13a5eaebbcb5352eac3871b7d9b9`
- SHA-256 `rar/field-kit-v4.rar`: `9cd247b5786a31df4f7acf39bdee7ed52810cfb58ea60223fdcf25623775440a`

`gz/field-notes.txt.gz` and `gz/field-kit.tar.gz` are synthetic GZIP files.
They contain fictional text and CSV/source files only, with no third-party material, and are covered
by this repository's licence. Both exercise GZIP extra data, original names, comments and header CRC.

- SHA-256 `gz/field-notes.txt.gz`: `8a31a72d6f196f114d2042722881d37b79eac4355a44385f13e86c99df702b95`
- SHA-256 `gz/field-kit.tar.gz`: `b56c18a2c18d11bc5f648aa7548d12799a2fb312bff45a031d47ac6e21e04ed4`
- License: same as this repository.

`zip/zip64.zip`, `zip/zip-descriptor.zip`, `zip/zip-unicode-duplicates.zip`,
`zip/zipcrypto-encrypted.zip`, `zip/zip-damaged-directory.zip` and
`zip/zip-preview-limit.zip` are deterministic adversarial-regular ZIPs. All names and plaintext payloads are fictional and
repository-authored; the encryption fixture is a generated ZipCrypto member with password
`watershed`. The set covers ZIP64 end records, data descriptors, UTF-8 and duplicate paths,
encryption, a corrupt central directory and an advertised size above the preview limit. No
third-party content or inputs are used; all are covered by this repository's licence.

- SHA-256 `zip/zip64.zip`: `26f14dfa3ba50d79c7b85c27f3aa2bc5790a1ce1d77f438de9e790b66e7faeb4`
- SHA-256 `zip/zip-descriptor.zip`: `dc51acd4d7c16782c47860c29055c89866e66ef258c9f5e06d51742a62333568`
- SHA-256 `zip/zip-unicode-duplicates.zip`: `16e68c34fc56a15a153badbbb182816293e66f7e8358393b5256c0abb9c3c685`
- SHA-256 `zip/zipcrypto-encrypted.zip`: `cf578f4b960d088dd4babb37496e3d8d760c9dc0300bf29329976aa980af28be`
- SHA-256 `zip/zip-damaged-directory.zip`: `436f586a39a94449e282ffd3300923fe96b5093dfdfad27ed0099f8bc70899a3`
- SHA-256 `zip/zip-preview-limit.zip`: `3b9a7a01471a92addc8282d24956639b115e7fa39ce292905afdacc75bee68d5`
- License: same as this repository.

`zip/zip-stream-layouts.zip` contains four fictional text files written by Python `zipfile` to a
non-seekable output. It crosses stored and Deflate members with signed ZIP32 and ZIP64 data
descriptors, using `force_zip64` for the two wide records. `unzip -t` verifies all four members.

- SHA-256: `42cf0bfb64cad3212681466950b5ce9974f799fdadd493ebe2f934a084e9b7b0`
- License: same as this repository.

`ttc/arabic-partial.ttc` was assembled with FontTools 4.61.1 from the
repository's generated Noto Sans Arabic Regular and Regular/Bold collection. FontTools copies
three licensed faces, then invalidates only the middle face's scaler signature so it is rejected
before table allocation; the valid faces are unchanged in character data and remain subject to
the same SIL Open Font License 1.1 terms reproduced in [txt/noto-font-license.txt](fixtures/txt/noto-font-license.txt).

- SHA-256: `181fcb3b8e55e9fdeb577ab58e5b5ac0a900c61fb569da957779cf453b6851f7`
- License: SIL Open Font License 1.1; see [txt/noto-font-license.txt](fixtures/txt/noto-font-license.txt).


## Generated CUR, QOI, archive and nested-comic fixtures

`cur/sample.cur`, `qoi/sample.qoi`, `png/archive-icons.png`, `cbz/nested.cbz`, `zip/archive.zip`
are generated from original fixed geometry and fictional file contents. Pillow 12.3.0 draws the
PNG/JPEG pixels. The standard library writes CUR, QOI, ZIP and CBZ containers. The atlas has
folder, JSON and text sprites. The nested CBZ has two original comic pages under `chapter/`
and a notes member. The archive ZIP contains the fictional README and JSON entries. The fixtures
use original images and text.
All are covered by this repository's licence.

- `cur/sample.cur`: 4×4 and 2×2 cursor images, two hotspots; SHA-256 `07207b243eb2eeffd8ec2aed10ce81934faa738858df20073915b694ce1c16cb`.
- `qoi/sample.qoi`: 2×2 RGBA image; SHA-256 `6e5d9c092e34ce6434e655fbb3ce6bcb99aa32654936ebc50cb9bab73508eba1`.
- `png/archive-icons.png`: three 16×16 sprites; SHA-256 `6a20d810a4c0f8ae1619a8e1255560bfddd6bceddc33f7b3a573b6e1d246afe6`.
- `cbz/nested.cbz`: SHA-256 `e5e76e72fb6e27451390c69e0dc49f50e60b4053ba4b75bf7cb8a5ae1d7b7e94`.
- `zip/archive.zip`: SHA-256 `463d54db2723be3766e3bf1d2c44dd2543502e2f9b69b2c624a7b1ccfc95c018`.
- License: same as this repository.

## Small compatibility fixtures

These checked-in fixtures reproduce the format variants independently of any sample corpus.
They contain original test content and are covered by this repository's licence.

| Fixture | Test content |
| --- | --- |
| `avi/mpeg4-mp3.avi` | Twelve synthetic MPEG-4 Part 2 pictures with a 48 kHz stereo Layer III track. The channels carry 440 Hz and 660 Hz tones. Encoded with FFmpeg through PyAV 17.1.0. |
| `dts/huffman.dts` | Twelve synthetic 44.1 kHz stereo DTS Core frames with Huffman-coded allocation indices and three-level sample symbols. |
| `oga/flac.oga` | Byte-identical copy of the Audio suite's `flac-stereo-44100.oga`, a synthetic stereo signal remuxed into Ogg. |
| `jfif/alias.jfif` | Small, generated JFIF image. The format tests copy it to a `.jpe` filename as well. |
| `svg/dense-solid.svg` | An original compound path containing 528 small contours and a larger contour with a hole. |
| `odt/legacy-manifest.odt` | Minimal text package with a legacy external DOCTYPE in its manifest. |
| `ods/manifest-only.ods` | Minimal spreadsheet with a root media type in the manifest and no separate mimetype member. |
| `rtf/large-control.rtf` | One reading paragraph and a list identifier larger than one billion. |
| `csv/trailing-quote.csv` | A complete row followed by an orphan quote at end of file. |

## Swag Scope and standard-module fixtures

The following entries map Scope names and original standard-module names to the same bytes.
Each suite keeps its own copy under `tests/fixtures`. Temporary filename aliases reuse
those local bytes. The middle column gives the standard module and the file's path within its
`tests/fixtures` directory. The hash identifies the shared payload. Source provenance and licences
are recorded in `std/modules/audio/tests/README.md`,
`std/modules/video/tests/README.md`, and
`std/modules/gui/tests/README.md`. Audio/video sources are generated examples
under this repository's licence; PDFBox files retain Apache License 2.0 terms, and the LLVM manual
retains the LLVM project licence.

| Swag Scope fixture | Standard-module fixture path | SHA-256 |
| --- | --- | --- |
| `aac/sample.aac` | `audio/aac/aac-lc-stereo-44100.aac` | `e002c74b334f68808367d2a0881afa9928efed09f1433a6ead214e452d117b8f` |
| `ac3/sample.ac3` | `audio/ac3/ac3-5.1-48000.ac3` | `62398152fe980bbcb9dc149e4ad31aaceb13dd7bc0462c1ce3eeb48a8d54b685` |
| `avi/sample.avi` | `video/avi/ffmpeg-mjpeg-422.avi` | `716ed68c91694a3d47ef3e754489065a983ea0d4e71039ae2b3a435e92c6e030` |
| `pdf/ccitt.pdf` | `gui/pdf/synthetic-ccitt-cmyk.pdf` | `ce9ba7c58239a3673f1fc5743de795d84ad8e407e15d0af9d4be6d08e7922fb4` |
| `dts/sample.dts` | `audio/dts/dts-5.1-48000.dts` | `6de5bc7205bd12bb36948215f8bc61cc8230a183670e5389b6b532bb1a04754e` |
| `eac3/sample.eac3`, `viewer.ec3` | `audio/eac3/eac3-stereo-48000.eac3` | `4b5cfef8680e681e82745a30abe5166fbfc316908b504f13b8e487da8e78ef4c` |
| `flac/sample.flac` | `audio/flac/flac-stereo-44100.flac` | `079c942489f90df0093df3f80eae4dafdd796a536a21b1d50169d615c1c49f53` |
| `mp4/ffmpeg-h264-baseline.mp4`, `viewer.h264.mp4` | `video/mp4/ffmpeg-h264-baseline.mp4` | `bd42f819cf870879a1e7152adb804feb0329969d094ef756a57ea9651081b6e2` |
| `mp4/hevc.mp4` | `video/mp4/ffmpeg-hevc-main.mp4` | `4176a643fec7f415cba4a0d73129efba39f88a9e96929cccc05cfe1ae7b6fae5` |
| `mp4/hevc-pq.mp4` | `video/mp4/ffmpeg-hevc-pq.mp4` | `5133151daa8cfd3f3c15710ce8e9b655c64a4571e9c11dc8539a3173ab5f0297` |
| `opus/hybrid.opus` | `audio/opus/opus-stereo-hybrid.opus` | `46a38b2e33b943ad20f313d2cdc331c6026da67f49da537d90495c9a1c183cf1` |
| `pdf/jpeg.pdf` | `gui/pdf/pdfbox-jpeg-rgb.pdf` | `e4777c29ec90646d4e3c98f260926050badba2d19dc26f9cff565e47927f2565` |
| `mp4/glint-aac-mjpeg.mp4`, `viewer.m4v`, `viewer.mov` | `video/mp4/glint-aac-mjpeg.mp4` | `3414695932df3598a24212796c46183a3cce46d7c81dba7b60eef6886047ab63` |
| `mkv/pgs/generated-pgs.mkv` | `video/mkv/generated-pgs.mkv` | `e2003cf0de3b49da41ef455f8ad1398bd2ddbd2e27cd0378f5740dc28971f231` |
| `h264/ffmpeg-h264-annexb-resized.h264` | `video/h264/ffmpeg-h264-annexb-resized.h264` | `14daacb7d7ef5936572ecaa7254c788f693985a2c9a560763633d3387e0b19f6` |
| `mkv/ffmpeg-h264-two-aac.mkv`, `viewer.mkv` | `video/mkv/ffmpeg-h264-two-aac.mkv` | `36c7ad0fdee8156478589265ad51a3025d8c7822904fd504c82e7dd50bfd2c5d` |
| `mp3/sample.mp3` | `audio/mp3/mp3-mono-16000.mp3` | `a834631631d8e8cbeb9a548fe33651ac52f0f5b0febb96c3463fecf13a6510bf` |
| `pdf/object-stream.pdf` | `gui/pdf/pdfbox-object-stream.pdf` | `7fdc2c96c17d94cd12ee8372d1693c194cfb7f8e9aead0eed761c2e646234624` |
| `ogg/sample.ogg`, `viewer.oga` | `audio/ogg/vorbis-stereo-44100.ogg` | `a2c28fe27f60c5e899d269f6ff9641cb05f8d7b4e92c8f0201abd29463f9a63f` |
| `pdf/openmp-reference.pdf` | `gui/pdf/llvm-openmp-reference.pdf` | `bf61427504a7cc96c532c220c9f5ecc58e7c05374617e4e3de21ce987ba2b8e6` |
| `opus/sample.opus` | `audio/opus/opus-mono-silk.opus` | `1da049c423881c70df30ef93c5388429f951663d74640ec690f7b05fdbebd723` |
| `pdf/sample.pdf` | `gui/pdf/pdfbox-classic-flate.pdf` | `a31f3b5fc79e6ae2703f9d2817af088f29aef4937e370b173512d820a9972c35` |
| `avi/raw.avi` | `video/avi/ffmpeg-rawvideo-bgr24.avi` | `5d3cf82e69abd3ec2300ed944921370b1ccc63aba589003e37b10d9ffc3ec374` |
| `pdf/rotation.pdf` | `gui/pdf/pdfbox-rotation.pdf` | `5087c2afe763d145537d652bb3bc6c321ace3a267b2679ae2c178add3ba7f1d9` |
| `mkv/rv40-legacy-clock.mkv`, `viewer.rv40.mkv` | `video/mkv/rv40-legacy-clock.mkv` | `3f0ae80c6a2a54412c938a7105ffc1c6a5df2eb580f90454d7ec85d43f31f01a` |
| `eac3/surround.eac3` | `audio/eac3/eac3-5.1-48000.eac3` | `828691e88bdacef3ce7ea18147463a7dfb4b5b6f52b6a7234d4ca5aa6e7fe21d` |
| `flac/surround.flac` | `audio/flac/flac-5.1-48000.flac` | `c6bf538b517d18795cccd5317f44f1c0b996da783ce12f9ee93cde122a98d3a2` |
| `y4m/sample.y4m` | `video/y4m/ffmpeg-mono.y4m` | `beac95965686410a4198b6c1c3731e31a01c7db41e52e968c7237696b7b526de` |

Other explicitly licensed public documents and font/comic assets are listed individually above; all
other `viewer.*` files in the matrix are generated or repository-authored probes.


## Model viewer scenes

The model viewer integration cases use generated local scenes stored under this module's own
`tests/fixtures/` directory. They cover basic GLB/glTF import, external-buffer resolution,
material maps, an animated eight-joint skin, malformed documents, a procedural PBR gallery,
and six standalone transparency scenes. The public comparison models formerly mirrored here
were removed; viewer tests remain self-contained.

## Generated minimal office and EPUB package fixtures

The small EPUB, DOCX, XLSX, and PPTX probes below use fixed package timestamps and member order. Their
XML, RTF, labels, formulas and field-report prose are original fictional content written for Swag
Scope; the damaged variants intentionally contain only the malformed package parts their negative
cases need. The fixtures use original material and are covered by this repository's licence.

| Fixture | SHA-256 |
| --- | --- |
| `epub/sample.epub` | `3bee2fe451f03db9da05bbd8aa3d88c9f5eab2ad238c476434bf556308fc1169` |
| `epub/nested.epub` | `b5e7bc2e8ba4009171c1ddc3717671db3942ccbbe81c078520e517858375c030` |
| `epub/damaged.epub` | `fd359228310c2fdf9fc8f66588ecf1abe7964126c201e05fff711ddf97c9772f` |
| `docx/sample.docx` | `1b67c6c632fbee7f6604e055d71ed7c2319f41278bf413a1a58060ded4edd36a` |
| `docx/formatted.docx` | `5415b381427f00bda0b56edfd82c520c887498b0d2b7a74b5f6fe5444faecab7` |
| `docx/runs.docx` | `e9b5843d9a7c184a1e00a50ac58b4b0e9d32eb5fe8dfa6c9550a0d587007efee` |
| `docx/pagebreak.docx` | `204d2772c0898dd3fd41b02b841da58de73922c77411587d79a1a323b8d136c7` |
| `docx/damaged.docx` | `c13a77f6a1ccc9416824c2b8b8766457ae37e575ec45dea81fe115def51ffdaa` |
| `rtf/sample.rtf` | `fbccdb6249d8697e4d6694a5d65e7a99fc01babbfd240d4f08590c48391250e9` |
| `rtf/unicode.rtf` | `665c56a80f358707466b5d476799e1823fa546d089c0268b89a305b3a9e5656e` |
| `rtf/table.rtf` | `f2e702d761c8a0a9eeb74567893b8f26b6794857c68310ab49100c420611c3ed` |
| `rtf/destinations.rtf` | `8ad2493540aeff1e82e9099b4646f636265bb715de8a4ad9e7ec62410d088637` |
| `rtf/damaged.rtf` | `f221d74207244afd2609ec2da2631c5bb92deff72e35236992ef59195ee96945` |
| `xlsx/sample.xlsx` | `8a3af59a4cc48187c56b8eb9d45ff2cd6c822a7f967ba73df565b4d768f694b8` |
| `xlsx/inline.xlsx` | `4e268d435bb4738c8568a5b2b37be4a4aede32853aafa49211406680bb91b830` |
| `xlsx/empty-cells.xlsx` | `40f46e859ded912d0074e86eb020a294433bc48eef710cb905c39c30f21a6927` |
| `xlsx/formulas.xlsx` | `2ee78095872ddcd226471a106ecb4cc15e046510483ee4833361f1335fd4cd95` |
| `xlsx/sparse-rows.xlsx` | `7d17eea55a4346d8b0f0d078a58811e6766f643fe060a2e1ffbd5877b571a847` |
| `xlsx/wide-column.xlsx` | `0a4d6748dea6cbf171633a32049cce700785af3d7be4074ac1fee18a4e5f2cd0` |
| `xlsx/damaged.xlsx` | `653f802acc34fec7ee3a7ee2df45443788ee0a3cb668aabdab4f64ac472af354` |
| `pptx/sample.pptx` | `cc307770ca9f4e754337d29df02e1a2ecae2a0b26d24741221bc9f221c6f71ab` |
| `pptx/formatted.pptx` | `b40ebbc2f7404a137431505942bd579e73e0bf28154821dd08415011117bceab` |
| `pptx/slides.pptx` | `87b4911dfb04cf471f1133a5d94a555387836785724686b19df4b16bc1e590ea` |
| `pptx/damaged.pptx` | `100aa2e2c53f7358ba73c13423ea8abb8abcb48daf860b2b7f0b4fd41652f979` |

`xlsx/default-styles.xlsx` is a separate repository-authored OpenPyXL 3.1.5 output whose column,
row, and cell defaults are part of the reader test; it is intentionally preserved as produced by
OpenPyXL to retain those defaults. `docx/styles.docx`, the POI and
Gutenberg/LibreOffice documents, and the richer navigation, geometry, and picture packages retain
their individual sources, licences, and hashes in the sections above.

- License: same as this repository.


## Shortcut fixtures

The shortcuts below are original fictional content covered by this repository's licence. A script
writes the shell links field by field from the MS-SHLLINK layout and the property lists with
Python's `plistlib`; no link was made on a real computer. `lnk/field-notes.lnk` holds every
structure the viewer reads, `lnk/items.lnk` only shell items and ANSI text, `lnk/share.lnk` a network
location followed by 32 foreign bytes, `lnk/environment.lnk` only a path with variables, and
`lnk/control-panel.lnk` a target that is no file. `url/tide-tables.url` is written in Windows-1252.

| Fixture | SHA-256 |
| --- | --- |
| `lnk/field-notes.lnk` | `b664a7e7c9cd5a9c22c74498155dc16434454493b98f30016fe0eab3ad521d56` |
| `lnk/items.lnk` | `94639a091220da79c9f02a184cc781cf233a52bb31b18f84a205945150a13dbe` |
| `lnk/share.lnk` | `f3b444e487ed9d639752b018be234527093f31456a6c7c905cfac3b443851f4b` |
| `lnk/control-panel.lnk` | `64bd2251aa3be965148818116a1e06a8c2f8a75b31c28c8133faf0e7d74d0c68` |
| `lnk/environment.lnk` | `1ca5c3cb221755ae38c099b2b4d567c0f8751aaaa00ab4c3f728e6cb31235511` |
| `url/tide-tables.url` | `8ad62c1c500b8b2e1f2dd3c49de04b83ae334e66deb06b8782ed4cf925eee3c4` |
| `desktop/survey-reader.desktop` | `0e88bb0533b130a1620d3ea32aee5a7ebfcc8dd2d960b26a68a7cb73393ff965` |
| `webloc/tide-tables.webloc` | `cf182931c204947923edc7be48360f51a4271fcf4d7ba72b3d5f8be87c13dd50` |
| `webloc/binary.webloc` | `de5ff57fcaf1ac26c53bdb30884b7e0690c51f32df615e12ad2d4be2ff3147ab` |

## Additional repository-authored navigation and style fixtures

The source-level EPUB, workbook, style, and geometry cases below are written for Swag Scope tests and
contain no third-party prose, links, or embedded assets except the explicitly licensed POI image in
`pptx/geometry.pptx`. The ODS files listed below are headless LibreOffice exports of the local
XLSX inputs described in `README.md`; their source worksheets and values are original. All local
examples are covered by this repository's licence. `pptx/geometry.pptx` retains the Apache 2.0
photograph from `pptx/pictures.pptx` and therefore keeps the source fixture's licence.

| Fixture | Provenance | SHA-256 |
| --- | --- | --- |
| `epub/navigation.epub` | Repository-authored EPUB 3 with nested TOC and fragment links | `ee649bc18e379b33717328001543476a25de10695d11c7973ab267db415566b5` |
| `epub/navigation-ncx.epub` | Repository-authored EPUB 2 with NCX navigation | `a4b5d524f005ed15a1f57453b44b2be16d4d315671e77a9c2df1d9633bb710ba` |
| `xlsx/navigation.xlsx` | Repository-authored three-sheet workbook | `dc788b72c7b67c9ddd5224a24b8964c1b2ac9fffef7f18dfaa58c64536c3ce18` |
| `xlsx/geometry.xlsx` | Repository-authored numeric-format workbook with geometry cases | `f305f27105ee1e14e825b9dd71f7d5fedf2c16cb4590e726c49e3ce3e4841b98` |
| `xlsx/number-display.xlsx` | Repository-authored workbook of twelve display-format cases (accounting zero, digit masks, fractional seconds, German date, engineering notation) checked against LibreOffice 24.2 CSV export. Generated with Python `zipfile`: one sheet `Display`, column A 18 wide, row N holding one value formatted by custom format N. Parts are written in sorted name order, Deflate, timestamp 2026-12-16 00:00:00 | `f56143e3a7105e7e9423aac3efbaf45589fd57306dce99e50493eab6be45d874` |
| `xlsx/styles.xlsx` | Repository-authored theme and cell-style workbook | `141cec209082b4e2a10bdb418111803975cb76398d369400c0d9d3b17f8a6756` |
| `docx/styles.docx` | Repository-authored Word styles/theme package | `38c2fda16182ee68f4ad1b515fcb58d581edd5957cc5e4ea6f0d594af1c183a9` |
| `rtf/styles.rtf` | Repository-authored RTF font, color and paragraph sample | `24395c59fd31147eb64e258f63d8c46e598b57643aba66b5fb28cc5712f0f936` |
| `ods/sample.ods` | LibreOffice export of local `xlsx/styles.xlsx` | `ada4ce291a104e254ecc4ce45afbf16d27540420861f19dcfc8ea76503501812` |
| `ods/navigation.ods` | LibreOffice export of local `xlsx/navigation.xlsx` | `5c8737407d0d3fef04db0519e2c4159f4bd100adbedc9773307d7b26157d788b` |
| `pptx/geometry.pptx` | Repository-authored layout with an unchanged Apache POI photo | `6d2e43de5df5a82411d6f964a3652b66586921a98443ce4fe8e5e316fe3c634b` |
| `pptx/chart.pptx` | Repository-authored cached two-series chart package with direct series colors | `5a35aaac09ed716d0e3dca0d7ca54187ce5d767d3db3ca52ff6f09c68a465a0a` |
| `pptx/column-chart.pptx` | Repository-authored cached vertical chart with signed values and direct series colors | `3e4e6d308a22ad7b0bb12e45e751d8f9b2a8dad83c36ffbd58f47ece6449e78a` |
| `pptx/combo-chart.pptx` | Repository-authored cached bar and line combination chart with direct series colors | `b6ff9d23337f3a6526c50db8b4cdc392c24cfccc5a19afa3f4ad0f39bf12a8c4` |
| `pptx/table.pptx` | Repository-authored static table with a filled header, horizontal merge, and two-row vertical merge | `1bd7a2186d88a87f6e717174a894a32fd8d1b2de7bd6f0f827481731eacb222b` |
| `ppsx/sample.ppsx` | Repository-authored macro-free PowerPoint Slide Show package | `e312bad5b5668efb1e3b18a9c43146ab1d0d3c04496b29f40f66e70a93d734dc` |
| `pptm/macros.pptm` | Repository-authored macro-enabled package with inert placeholder VBA bytes | `cd3e781177d41bf65738b1cfd1dbcc6cfc1430b0bb2a50f04466ed5c4f6e2620` |
| `docm/macros.docm` | Repository-authored macro-enabled document with inert placeholder VBA bytes | `069c12fac502309537c7e541a490a01988c5a642fb1126892f9e1a67a78572bc` |
| `xlsm/macros.xlsm` | Repository-authored macro-enabled workbook with inert placeholder VBA bytes | `319c2bb7449c46ba44ad2793f29184b2ea1fbfbf393c7e78359e056995bc0b5a` |
| `pptx/line-chart.pptx` | Repository-authored cached two-series line chart with direct series colors | `8bc1bd3c8005695ea83f706093ee30a6e3957443eb14552fc60cc75136c689be` |
| `pptx/smooth-line-chart.pptx` | Repository-authored smoothed line chart for fallback coverage | `e7b2a42bb5586571b537c50ebd638dd27dc7114faa37ad011c90c70d0d5ea7f2` |
| `pptx/area-chart.pptx` | Repository-authored cached two-series area chart with direct series colors | `56c9d1db55823e72838a1f7d09394560268104f92aa34e058458a1642f7515af` |
| `pptx/stacked-area-chart.pptx` | Repository-authored stacked area chart for simplified fallback coverage | `0b421c9638555d2db646d9e35813a61891b922430093113c32689fb0fbbf6b7d` |
| `pptx/pie-chart.pptx` | Repository-authored cached positive single-series pie chart | `11fe90402c5468eb210e5999e1ebe75ac6e8a942bd2bc2376fc22b3348c6c1a6` |
| `pptx/pie-multiple-chart.pptx` | Repository-authored multiple-series pie chart for fallback coverage | `b8476fc4835939a63745b57c191c3c0452c085f04b5b5855f44ec4de3ae853c3` |
| `pptx/pie-negative-chart.pptx` | Repository-authored negative-value pie chart for fallback coverage | `97c3c0e88b99aa0f8698de70a424f5c8880617fee512fc7f27aa56f50a80e77d` |
| `pptx/pie-combo-chart.pptx` | Repository-authored mixed pie and bar chart for fallback coverage | `29dfcd99e86c0d68c9e439cbf9ef44823295d6c989b7cf14bd61bb48f4d47b04` |

The source XLSX files are retained for reproducible derivation of their ODS variants. The geometry
presentation's embedded photo provenance and full Apache License 2.0 notice remain in the Apache
POI entries above.

`pptx/chart.pptx`, `pptx/column-chart.pptx`, `pptx/combo-chart.pptx`, and `pptx/table.pptx` use fixed ZIP metadata that makes the packages reproducible; none has external data or assets. The fixtures
are covered by this repository's licence.

`pptx/line-chart.pptx`, `pptx/smooth-line-chart.pptx`, `pptx/area-chart.pptx`, and
`pptx/stacked-area-chart.pptx` use fixed ZIP metadata.
Their categories and signed series values are original test data; they have no external data or
assets and are covered by this repository's licence.

The four pie-chart fixtures use fixed ZIP metadata. Their categories and values are original test
data; they have no external data or assets and are covered by this repository's licence.

`heif/heif-j2k.heif` derives from Video's procedural RGBA16 fixture
`edited-heif-j2k-rgba16.heif`. Changing its single thumbnail-reference box from
`iref` to `free` removes the thumbnail association while preserving item offsets.
The JPEG 2000 primary picture and its declared rotation are unchanged. The Scope
test verifies the exact raster of the smaller native resolution level.
SHA-256 `9af3188f2adaabd12eccb41fbb4fb6ad400831cbd2a761723580ea6d8e804910`.

## xlsx/pivot-average.xlsx

- Source: Apache POI's [ExcelPivotTableSample.xlsx](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/test-data/spreadsheet/ExcelPivotTableSample.xlsx).
- Modified in LibreOffice Calc. Cell E3 of `Tabelle1` was changed to `x` to give the first row group two source records. The `Tabelle3` pivot measure was changed to Average, refreshed and saved as XLSX.
- License: [Apache License 2.0](https://github.com/apache/poi/blob/0d74b63842846bab98681fba664a9153bdd288ae/legal/LICENSE).

## Generated DOCX table-fidelity fixtures

`docx/table-style-banding.docx`, `docx/table-shading-patterns.docx`, `docx/table-row-heights.docx`,
`docx/table-style-regions.docx`, `docx/table-shared-borders.docx`, `docx/table-widths.docx`,
`docx/table-border-precedence.docx` and `docx/table-merge-edges.docx` are repository-authored WordprocessingML packages written for Swag Scope tests. A deterministic
Python 3 `zipfile` script emitted each package with a fixed 2020-01-01 member timestamp, Deflate
compression and the member order `[Content_Types].xml`, `_rels/.rels`, `word/_rels/document.xml.rels`,
`word/document.xml`, `word/styles.xml`. Their labels and table contents are original and carry no
third-party material. They are covered by this repository's licence. The same inputs were
converted with LibreOffice 24.2 (`soffice --headless --convert-to pdf`) as the reference rendering.

| Fixture | Content | SHA-256 |
| --- | --- | --- |
| `docx/table-style-banding.docx` | Table style with first-row, last-row, first-column and both band regions; two tables whose rows carry no `w:cnfStyle`, one with header and first-column switches and one with bands only | `5cbfc6ad8e46a0637ebb65537d1f2d12a791697267ed67f0937d74e4dbc9d4a6` |
| `docx/table-shading-patterns.docx` | `w:shd` patterns `clear`, `solid`, `pct5` through `pct75` and stripes over a coloured and an automatic fill | `1c691992b3a989bc218cf53e1b439fb1832e4792d5a01090b494a718b9918c36` |
| `docx/table-style-regions.docx` | Thirteen 9360-twip tables over three table styles: `Regions` defines first and last row, first and last column and the four corner cells with distinct fills, bold rows and a coloured last column; `NoCorners` omits the corners; `Bands` has a bold last row and horizontal and vertical band fills. The tables vary the `w:tblLook` switches, the row and cell counts (a single row, a single cell, a spanned last cell, a short row), row qualifiers that must not enable a region, and bands beside the last row and column | `761a0eff1bf837405c6c3b58d986018defbd61b85467c42c63e34073ef8fe51e` |
| `docx/table-shared-borders.docx` | Fourteen fixed-layout two-cell or two-row tables of 9360 twips whose adjacent cells declare single `w:tcBorders` edges of different and equal widths and colours (24, 12 and 4 eighth-points), a `nil` edge on either side, and a `w:tblBorders` `insideV` or `insideH` edge that is wider or narrower than the cell edges | `a39179c9977dd01291ca5b2af77ad2ed11090b3be6435023275cb5a0cfe8485e` |
| `docx/table-widths.docx` | Eight single-row tables of one to three cells with `w:tblBorders`, on a Letter page with one-inch margins (9360 twips of text): fixed 9360 dxa, autofit with an auto width and `w:tcW` totalling 9000, autofit 9360 dxa, autofit 50 percent and 100 percent with percentage cells, fixed 6000 dxa with a 720-twip `w:tblInd`, an auto-width table of auto cells over a 1000-twip grid, and a fixed 4000 dxa table over a 6000-twip grid. Its generation method matches the packages above plus a `w:sectPr` of `w:pgSz` 12240 x 15840 and `w:pgMar` 1440 on every side; each table follows a one-line caption paragraph | `3c3752e8a8a704d64c08dcf2654297669d8b77281d520b0c497aca3a8186f12c` |
| `docx/table-border-precedence.docx` | Nine single-row or two-row tables of 9360 twips with fixed layout, `w:tblBorders` and `w:tcBorders`: cell top and left borders on a table whose outer edges are thicker, `double` against `single` in both orders, `dashed` and `dotted` against `single`, lone `dashed`, `dotted` and `double` cells, `nil` edges beside table borders on the outer and the inner edge, and a declared right edge on the two cells before a vertical merge. Its generation method matches `docx/table-widths.docx` | `46df2562eff63f1df8faecc02d611b45f568316d8f20bc38f0a76ef2b0dbf2db` |
| `docx/table-merge-edges.docx` | Five three-column tables of two rows whose middle column is a vertical merge: a right edge declared on the cell before the continuation (12 and 24 eighth-points) against a left edge on the continuation, a `nil` left edge on the restart cell, no table borders, and a right edge on the restart cell against a left edge on the cell after the continuation. Its generation method matches `docx/table-widths.docx` | `9c5a40e5a6032d7539739bf5190317e7aa7debb7c22e35c6167c776b0239168e` |
| `docx/table-row-heights.docx` | `w:trHeight` rows with `atLeast`, `exact` and `auto` rules and a row whose text exceeds its minimum | `efa537d53bee07fa4be9caece22c82ab4b3ae2bc44cf8f8871f7a94fbd334604` |
| `docx/anchored-text-box.docx` | Two paragraphs that carry `wp:anchor` rectangles, each as DrawingML in an `mc:Choice` that requires `wps` with a VML `mc:Fallback` whose text box reads `FALLBACKTEXT`: a behind-text rectangle aligned to the left of the page at a paragraph offset of -175895 EMU, 600 x 96 px, 25 percent `#4472C4`, holding a table indented 4000 twips with two names and an empty paragraph, over a title of 16 pt bold text; and, 7 body lines later, an in-front rectangle at an offset of 457200 EMU from the margin, 288 x 67 px, solid `#FFC000` with a 1.5 pt `#C00000` outline, zero text insets and two paragraphs, beside a text line. Seven body lines precede and five follow. Its generation method matches `docx/table-widths.docx`, with the namespaces `mc`, `wp`, `a`, `wps`, `v` and `o` declared on `w:document` | `298fb5e05db054e714b8aa19688a90adc9469a67eef9ad0a636700e0a24f6308` |
| `docx/table-padding.docx` | Six two-cell fixed-layout tables of 9360 twips with borders on a Letter page with one-inch margins: no margins (Writer's 108-twip default), `w:tblCellMar` of 360 left and right and 120 above and below, a table margin with a `w:tcMar` that replaces three sides of the second cell, a `w:tblCellMar` carried by the table style `PadStyle` (240 left and right, 60 above and below) with a bottom `w:tcMar` on the second cell, a table with all four margins zero, and an autofit table of 3000 and 6000 twips with 360-twip side margins. Its generation method matches `docx/table-widths.docx`, with a `w:style` of type `table` in `word/styles.xml` | `46f5076a0df8deb6f1f79e5cd902b8354c4d0d050ce717b3de0b1bb133b3a352` |
| `docx/table-width-gaps.docx` | Thirteen single-row tables on a Letter page with one-inch margins whose `w:tcW`, `w:tblW`, layout and `w:tblGrid` disagree: percentage cells of 25, 25 and 50 percent over equal grid columns in a 100 percent table and cells of 40 and 60 percent in an auto-width table, a fixed 9360-twip table with cells of 2000 and 7360 twips over equal grid columns, a fixed auto-width table over a 6000-twip grid with 1000-twip cells, autofit auto-width tables of auto cells over equal and unequal grids, a 9360-twip table over a 6000-twip grid, a fixed table with auto cells over a 2000 and 7360-twip grid, percentage and fixed tables with an empty grid, and autofit auto-width and 9360-twip tables whose dxa cells (2000 and 7000 or 7360 twips) differ from an equal grid. Its generation method matches `docx/table-widths.docx` | `88088f6009edec77ff87303fa888599686e2fbd7c066fd9988d128fc0cf0654f` |

## docx/tab-stops.docx

`docx/tab-stops.docx` is a repository-authored WordprocessingML package written for Swag Scope tests
and covered by this repository's licence; its text is original. A deterministic Python 3 `zipfile`
script emitted it with a fixed 2020-01-01 member timestamp, Deflate compression, mode 0644 and the
member order `[Content_Types].xml`, `_rels/.rels`, `word/_rels/document.xml.rels`,
`word/document.xml`, `word/styles.xml`, with a `w:sectPr` of `w:pgSz` 12240 x 15840 and `w:pgMar`
1440 on every side. `word/styles.xml` sets Liberation Sans 11 pt, 6 pt after and single spacing, and
declares the paragraph style `Stops` with a left stop at 2000 twips. The body holds ten paragraphs of
`w:r` text runs and `w:tab` runs: a caption; four labelled lines whose value follows one tab to a left
stop at 3119 twips (`Jahrgang:`, `Betreuer/in:`) or two tabs to left stops at 3119 and 6000 twips
(`Ort:`, `Datum und Zeit:`); a line with a 720-twip left indent; a line that starts with a tab; a
line in the `Stops` style; a `Stops` line whose own `w:tab` clears 2000 and sets 4000; and a line
whose second tab lies past the only stop. LibreOffice 24.2 rendered the same input as the
reference: every value starts 208 px from the text margin at 96 dpi, the indented and the leading
tab reach the same stop, and the second value of a two-stop line is at 400 px. The past-the-stop value
is at 283.7 px: the first value ends after the 709-twip grid line at 236.3 px.
SHA-256 `2000d5cbcf3d9060d589c8831fd542311fe3f9f6a07e01dcd15bd9f258515570`.

## docx/tab-alignment.docx

`docx/tab-alignment.docx` is a repository-authored WordprocessingML package written for Swag Scope tests
and covered by this repository's licence; its text is original. A deterministic Python 3 `zipfile`
script emitted it with a fixed 2020-01-01 member timestamp, Deflate compression, mode 0644 and the
member order `[Content_Types].xml`, `_rels/.rels`, `word/_rels/document.xml.rels`, `word/document.xml`,
`word/styles.xml`, `word/settings.xml`, with the `w:sectPr` and default styles of `docx/tab-stops.docx`
(Liberation Sans 11 pt) and a settings part whose only element is `w:defaultTabStop` of 1000 twips. The
body holds sixteen paragraphs of `w:r` text runs and `w:tab` runs: a caption; a label wider than its only
left stop (1440 twips) and a label wider than the first of two left stops (1440 and 5000); right stops at
5000 twips (`Total`, `Sum`); a center stop at 4000 twips followed by a right stop at 8000; decimal stops
at 4000 twips for `58.5`, `7731.567` and `905`; two lines of tabs without any stop and a long first
label; a line with one left stop at 1440 twips and two tabs; a `w:ind` hanging of 1440 twips (left 1440)
with and without a left stop at 3000; and a 720-twip indented line with one left stop at 3000 twips and
one with stops at 1440 and 3000 twips whose label ends between the last stop and the next grid line.
LibreOffice 24.2 rendered the same input as the reference: a label that ends past its stop sends the
value to the next stop, then to the 1000-twip grid, which counts from the text margin whatever the
indent and starts past the last explicit stop (333.33 px for 5000 twips and 400 px for 6000 twips at
96 dpi, the grid line after a stop of 1440 twips is at 2000 twips); right stops end the text on the
stop, center stops center it, a decimal stop puts the separator on it and the text of a number without
separator ends on it; the first tab of a hanging indent stops at the indent (96 px) even when an
explicit stop lies further.
SHA-256 `06b6ad4480129f2b8c1adc4cf9fbb1eab296ed7f98f7b8a3d1e97ad3c6afa248`.

## docx/table-margins.docx

`docx/table-margins.docx` is a repository-authored WordprocessingML package written for Swag Scope tests
and covered by this repository's licence; its text is original. A deterministic Python 3 `zipfile`
script emitted it with the members, timestamp, page and default styles of `docx/tab-stops.docx`. The
body holds a caption and eleven captioned tables with single 1 pt borders and `w:tblGrid` columns of
3000 twips: autofit tables without a width, with `w:tblInd` 0 and 360, a fixed layout, a `w:tblCellMar`
left of 300 twips and right of 100, a first cell with a `w:tcMar` left of 250, a `w:tblW` of 6000 dxa,
a fixed 6000-twip table with `w:tblInd` 0 and a 100 percent `w:tblW`; a three-cell row whose cells have a
`w:tcMar` top of 0, 300 and 100 twips above a row without margins; and a first cell with a `w:tcMar`
top of 300 twips and bottom of 200. LibreOffice 24.2 rendered the same input as the reference: the first
text of every table starts 8 px from the text margin (24 px beyond a `w:tblInd` of 360, 20.8 px with a
300-twip margin), the three cells of the margin row start at the same height, 20 px below where a
row without margins starts, the next row keeps the normal height, and the last table is the only one
that moves 8 px left of the text margin.
SHA-256 `ba5a21e22ff1db612d9a8d07bec81261d76730e9bdcf95ff713fb9840f527e05`.

## docx/complex-runs.docx

`docx/complex-runs.docx` is a repository-authored WordprocessingML package written for Swag Scope tests
and covered by this repository's licence; its text is original (a Latin caption and one short Arabic and one
Hebrew greeting). A deterministic Python 3 `zipfile` script emitted it with a fixed 2020-01-01 member
timestamp, Deflate compression, mode 0644 and the member order `[Content_Types].xml`, `_rels/.rels`,
`word/_rels/document.xml.rels`, `word/document.xml`, `word/styles.xml`, `word/theme/theme1.xml`, with
the `w:sectPr` of `docx/tab-stops.docx`. `word/styles.xml` sets Liberation Sans 11 pt for the Latin and
complex-script slots (`w:rFonts` ascii, hAnsi and cs, `w:sz` and `w:szCs` 22). The theme (a minimal
`a:theme` with a `clrScheme`, a `fontScheme` and an empty `fmtScheme`) names Liberation Sans, an empty
`a:cs` and an `a:font` of script `Arab` (both sets) and `Hebr` (minor) with DejaVu Sans. The body holds
seven paragraphs: a caption; an Arabic word in a `w:rtl` run with `w:rFonts w:cs="DejaVu Sans"`, `w:bCs`,
`w:iCs`, `w:szCs` 40 and `w:lang w:bidi="ar-SA"` between Latin runs; an Arabic word in a `w:rtl` run whose
`w:csTheme` is `minorBidi`, `w:szCs` 36 and `w:bidi` `ar-SA`; a run without `w:rtl` that holds Latin
text, an Arabic word and more Latin text with `w:szCs` 40, `w:bCs` and `w:cs`; a Hebrew word in a `w:rtl`
run with `w:szCs` 32, `w:i` and `w:iCs`; a Latin run flagged `w:cs` with `w:szCs` 40; and a Latin run
with only `w:szCs` 60. LibreOffice 24.2 rendered the same input as the reference: the Arabic and Hebrew
words are 20, 18, 20 and 16 pt tall and use DejaVu Sans (bold only where `w:bCs` is set), the Latin
words around them, including those of the flagged run and of the run with `w:szCs` 60, stay 11 pt in
Liberation Sans.
SHA-256 `ddd1b5bc902605536f77d9e5639b6ab6b2683f827cd043e6e82d75fb05146f51`.

## docx/bidi-table.docx

`docx/bidi-table.docx` is a repository-authored WordprocessingML package written for Swag Scope tests
and covered by this repository's licence; its text is original and Latin only. A deterministic Python 3
`zipfile` script emitted it with a fixed 2020-01-01 member timestamp, Deflate compression, mode 0644
and the member order of `docx/tab-stops.docx`, with the same `w:sectPr` and default styles. The body
holds a caption and a two-row fixed-layout table of 1500, 3000 and 4860 twips with single borders and
`w:bidiVisual` (the first cells carry fills `D9E2F3` and `FBE4D5`); the same table without
`w:bidiVisual`; a `w:bidiVisual` table of the same grid whose first row has a two-column `w:gridSpan`
cell and whose first column has a `w:vMerge` restart over a continuation; and three paragraphs with
`w:bidi`: one without alignment, one with `w:jc` right and one with a `w:ind` left of 720 twips.
LibreOffice 24.2 rendered the same input as the reference: the 4860-twip column is at the left edge of
the first table, the spanning cell is at the right, the merged cell is the rightmost column, the
unmarked paragraph ends at the right edge, `w:jc` right moves the second to the left edge and the
indent of 720 twips is a margin on the right.
SHA-256 `9019a57afe7757531c3d177ab2819860b4ee8f85133bdabb5c435a038705ef16`.

## docx/fields.docx

`docx/fields.docx` is a repository-authored WordprocessingML package written for Swag Scope tests and
covered by this repository's licence; its text is original. A deterministic Python 3 `zipfile` script
emitted it with the members, timestamp, page and default styles of `docx/tab-stops.docx`. The body
holds thirteen paragraphs: a caption; a `w:fldSimple` `DATE` with a saved result; complex `PAGE`
and `NUMPAGES` fields (`w:fldChar` begin, `w:instrText`, separate, result, end); an `AUTHOR` field
with no separator and no result; a bookmarked paragraph and a `REF \h` field that points to it; a
`w:hyperlink` to the bookmark that holds a tab and a `PAGEREF \h` field; an `INCLUDETEXT` field whose
instruction names a file path; an `IF` field whose instruction holds a nested `PAGE` field; a
block `w:sdt` with `w:showingPlcHdr` and a text placeholder; an inline `w:sdt` drop-down list with a
saved value; an inline `w:sdt` with empty `w:sdtContent`; and a block `w:sdt` of the Table of Contents
gallery. LibreOffice 24.2 rendered the same input as the reference: it recomputes `DATE`, `PAGE`,
`NUMPAGES` and `PAGEREF`, shows the saved `REF` and `INCLUDETEXT` results, draws the placeholder as
ordinary text and leaves the nested `IF` paragraph empty, where Scope keeps every saved result.
SHA-256 `8b69057c0f99e5950643a88b5faef17401ae08449eccd20406860495f9345b92`.

## odt/table-columns.odt

`odt/table-columns.odt` is a repository-authored OpenDocument text package written for Swag Scope
tests. A deterministic Python 3 `zipfile` script emitted it with a fixed 2020-01-01 member timestamp,
a stored `mimetype` first and Deflate for the remaining parts. It holds a 12 cm table with
2 cm, 6 cm and 4 cm column styles, a header row, a horizontal and a vertical merge with covered
cells and a 1.5 cm minimum row height, followed by a table with one repeated column definition. The
text is original and the file is covered by this repository's licence. LibreOffice 24.2 rendered the
same input as the reference: the columns measure 2, 6 and 4 cm, the minimum-height row 1.5 cm, and
the repeated 3 x 2 cm columns stretch to the 12 cm table width.
SHA-256 `73c425d9577acce1642ef253e09bd52e6d6bf40fce6c2aa2c9ff9f5edc6e4e42`.

## odt/table-layout.odt

`odt/table-layout.odt` is a repository-authored OpenDocument text package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`,
`styles.xml` and `content.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00 and mode
0644. `styles.xml` declares one A4 page layout with 2 cm margins and a 10 pt default paragraph font.
`content.xml` holds five bordered tables (0.5 pt solid black, 0.1 cm cell padding). The first is
12 cm wide with three columns that carry only `style:rel-column-width` of `10922*`, `21845*` and
`32768*` (a 1:2:3 split of 65535). The second is 9 cm wide with 3 cm and 6 cm columns and three
rows: `style:row-height="0.9cm"` with `style:use-optimal-row-height="false"` (a fixed row), then
`style:min-row-height="0.9cm"`, then an ordinary row; the first cell of the first two rows holds a
four-line sentence. The third is 12 cm wide with 4 cm and 8 cm columns, a `table:table-header-rows`
group with one shaded header row and 60 body rows ("Entry N" and "Detail of entry N") that run over
two pages. The fourth uses `table:table-header-columns` (2 cm) beside `table:table-columns` (4 cm and
6 cm), the fifth a `table:table-column-group` holding the same three columns directly; each has one
shaded row of three cells. LibreOffice 24.2 rendered the same input as the reference: the first
table measures 2, 4 and 6 cm and the relative shares win over a conflicting `style:column-width`
(checked separately), the fixed row is 0.9 cm and clips its text after the second line, the minimum
row grows to its text, the header row repeats at the top of page 2, and both column arrangements
give 2, 4 and 6 cm. (Writer drops the columns of a `table:table-column-group` that nests
`table:table-header-columns`, so this file does not.)
SHA-256 `fd48ce166fff49db648e24de7ad9a00a3230d0d359d5fcb1697e4e2a88c91ea0`.

## odt/frames.odt

`odt/frames.odt` is a repository-authored OpenDocument text package written for Swag Scope tests and
covered by this repository's licence; its text and picture are original. A deterministic Python 3
`zipfile` script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`,
`styles.xml`, `content.xml` and `Pictures/swatch.png` (Deflate), each with the fixed timestamp
2020-01-01 00:00:00 and mode 0644. The picture is a 120 x 80 pixel RGB PNG (zlib level 9), solid
`#F4B183` with a 2 pixel `#7F3F10` frame. `styles.xml` declares an A4 page with 2 cm margins and a
10 pt default font. `content.xml` has a heading line and: a paragraph that anchors a 5 x 1.2 cm
text box ("Side note on the right") with `style:wrap="parallel"` and `style:horizontal-pos="right"`
before five repetitions of one sentence; a paragraph that anchors a 3 x 2 cm picture frame with
`style:wrap="parallel"` and `style:horizontal-pos="left"` before the same text; a paragraph that
anchors an 8 x 1 cm centered text box with `style:wrap="none"`; a paragraph ending page 1 that
anchors a 6 x 1 cm text box ("Anchored to page 2") with `text:anchor-type="page"`,
`text:anchor-page-number="2"`, `svg:x="9cm"` and `svg:y="3cm"`; and, after a paragraph with
`fo:break-before="page"`, two short paragraphs. The boxes use a 1 pt `#1F4E79` border, 0.15 cm
padding and a solid `#DEEAF6` (`#FFF2CC` for the page box) fill. LibreOffice 24.2 rendered the same
input as the reference: the sentence flows beside both floated frames, the centered box stands
alone between paragraphs, and the page-anchored box appears on page 2, 9 cm from the page edge.
SHA-256 `c46178a3a0eaf52d3eb92e7cf0462ceb2e8e7869cd3181130d542d6ffebafe1b`.

## odt/master-pages.odt

`odt/master-pages.odt` is a repository-authored OpenDocument text package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`,
`styles.xml` and `content.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00 and
mode 0644. `styles.xml` declares a 21 x 14 cm page layout with 2 cm side margins for the master
page Standard and a second layout with 1 cm margins and two columns separated by 1 cm for the master
page Pair. `content.xml` holds "Single column opening", a paragraph with
`style:master-page-name="Pair"` ("Pair first column"), a continuation, a paragraph with
`fo:break-before="column"` ("Pair second column") and a paragraph with
`style:master-page-name="Standard"` ("Single column closing"). LibreOffice 24.2 rendered three
pages: one column at 56.8 pt, two columns at 28.45 pt and 311.9 pt, one column again.
SHA-256 `641be60a07a5510a1f085379ef3bac1292f3d8b8a56e3790fa813f2c588b00a8`.

## odt/columns.odt

`odt/columns.odt` is a repository-authored OpenDocument text package written for Swag Scope tests and
covered by this repository's licence; its text is original. A deterministic Python 3 `zipfile`
script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`, `styles.xml` and
`content.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00 and mode 0644.
`styles.xml` declares one landscape page layout, 24 x 12 cm with 1 cm margins, a 12 pt Liberation
Serif default font and three text columns that carry `style:rel-width` of `32768*`, `16384*` and
`16383*` with 0, 0.5 and 0.25 cm indents (no `fo:column-gap`, which would make Writer ignore the
shares). `content.xml` holds, in order: a paragraph that stores a `text:anchor-type="page"` frame
(`text:anchor-page-number="2"`, `svg:x="12.5cm"`, 4 cm wide, wrap `none`) with the text "Opening line";
a paragraph "Heading one" that anchors a 4 cm run-through text box at `svg:x="0.5cm"` and
`svg:y="0.25cm"` from the paragraph; three "First column" lines; a paragraph "Heading two" with
`fo:break-before="column"` and three "Second column" lines; a "Heading three" paragraph with the same
break, two "Third column" lines, "Last line of page one" and "Flow 01" to "Flow 16"; then a
`text:soft-page-break` that opens the paragraph "Flow 17", followed by "Flow 18" to "Flow 44", each
a one-line paragraph with no spacing. LibreOffice 24.2 rendered the same input as the reference:
the three columns measure 11, 5.5 and 5.5 cm of the 22 cm text area, the three headings stand at
the top of page 1, the third column holds 20 lines up to "Flow 16", page 2 starts with "Flow 17" and
holds 20 lines in its first column, the text then overflows without any saved break into the
second column that starts with "Flow 37", and the page-anchored frame sits at the top of that
column.
SHA-256 `0b9b3e66d5a1cfcf3ed2f5f97f5960f8635c0a1bc5e049ff5aee516fd1d491a6`.

`xlsx/sparklines-tables.xlsx` is an original two-sheet workbook of fictional regional figures, covered by this repository's licence. GENERATION METHOD: a deterministic Python 3 script builds the base with openpyxl 3.1.5 (sheet `Trends`: header `Region`, `Q1` to `Q5`, `Line`, `Column`, `Win/Loss`, four rows of integers with negatives, row heights 28, table `Trend` over `A1:I5` styled `TableStyleMedium2` with row stripes; sheet `Light`: table `Supplies` over `A1:C5` styled `TableStyleLight9` with a first-column mark). openpyxl cannot write sparklines, so the script inserts by hand, before `</worksheet>` of the first sheet, an `extLst` with `x14:sparklineGroups` holding three groups over `Trends!B2:F5`: a line group in `G2:G5` (markers, high, low, line weight 1.5), a column group in `H2:H5` (negative points, x axis) and a `stacked` win-loss group in `I2:I5`. Members are re-zipped in sorted order with the fixed timestamp 2020-01-01 00:00:00 and mode 0644. LibreOffice 24.2 drew the column and win-loss sparklines like the viewer (blue positive, red negative); its PDF export draws line sparklines as bare markers and draws no table style, so the line and the table style have no Calc reference. SHA-256 `aea1abfcb0a3bcf66dee4acf2127d4412f4c7cb805d4631677e7b9479933c19a`.

`xlsx/split-panes.xlsx` is an original two-sheet workbook, `Both` and `Across`, covered by this repository's licence. GENERATION METHOD: a deterministic Python 3 script builds it with openpyxl 3.1.5. Both sheets hold `Col 1` to `Col 12` in row 1 and the number `row * 100 + column` in rows 2 to 40 of columns A to L. On `Both` the sheet view starts at B1 with a `pane` of `state="split"`, `xSplit` 4500, `ySplit` 3000 (300 and 200 pixels at 96 dpi), `topLeftCell` D12 and `activePane` `bottomRight`, with a selection per pane (F15 in the bottom-right one); an auto filter covers `A1:L40`, E3 carries the note `Checked against the ledger.` by `Reviewer` and F15 a list validation `Low,Medium,High`. On `Across` the view starts at A5 with `xSplit` 3750, `topLeftCell` E5 and `activePane` `topRight`, and G8 selected. The script fixes the workbook creation and modification dates to 2026-12-16T00:00:00Z and re-zips the members in sorted order with the fixed timestamp 2026-12-16 00:00:00 and mode 0644. LibreOffice 24.2 imports the origins as `PositionLeft` 1, `PositionRight` 3, `PositionTop` 0, `PositionBottom` 11 on `Both` and 0, 4, 4, 4 on `Across`; its bars land at 291 and 201 pixels (and 242 on `Across`), since Calc scales twips by its own pixel ratio where the viewer divides them by 15. SHA-256 `b190d1bcdbdad6121a0ce256485947b3ff3dde7a92b507fd1517228eb2207610`.

## odt/text-sections.odt

`odt/text-sections.odt` is a repository-authored OpenDocument text package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`,
`styles.xml` and `content.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00 and mode
0644. `styles.xml` declares one 21 x 29.7 cm page layout with 2 cm margins and a 12 pt Liberation
Serif default font. `content.xml` declares section styles of two columns (1 cm gap) and three
columns (0.5 cm gap) in `style:section-properties`, and holds "Before the sections"; a two-column
`text:section` of six paragraphs "Two-column line 01" to "06"; "Between the sections"; a
three-column section of seven paragraphs "Three-column line 01" to "07"; "Between again"; a
two-column section of five paragraphs "Broken line 01" to "05" whose third has
`fo:break-before="column"`; and "After the sections". LibreOffice 24.2 balanced the first section as
3 and 3 lines, the second as 3, 3 and 1, started the second column of the third at its break (2 and 3
lines) and continued the text after each section below its tallest column.
SHA-256 `3cfa2fcf34b942caa5a69aea9c3aeb104a5a561eec0493af8cf616fa1201a14c`.

## odt/column-flow.odt

`odt/column-flow.odt` is a repository-authored OpenDocument text package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`,
`styles.xml` and `content.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00 and mode
0644. `styles.xml` declares one 21 x 10 cm page layout with 1 cm margins, two columns separated by
1 cm and a 12 pt Liberation Serif default font. `content.xml` holds "Intro paragraph"; a table 8.5
cm wide of two 4.25 cm columns and three rows with 0.5 pt borders and 0.1 cm padding whose cells
hold NATO phonetic words (one to twelve of them); a paragraph of 60 consecutive words of the same
alphabet; and "Tail paragraph 1" to "8". LibreOffice 24.2 put the intro, the table and the first five
lines of the long paragraph in the first column and continued that paragraph at the top of the second
column, followed by the eight tail paragraphs.
SHA-256 `fc4e8b97c4fd1b96ff1005992103e79a769ee4bff37b4bb1d2120ebf39a81e8d`.

## odt/next-masters.odt

`odt/next-masters.odt` is a repository-authored OpenDocument text package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`,
`styles.xml` and `content.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00 and mode
0644. `styles.xml` declares a 12 pt Liberation Serif default font, a master page Standard (21 x 14
cm, margins 1 cm and 4 cm at the sides, one column) and a master page First (21 x 14 cm, 1 cm
margins, two columns separated by 1 cm) with `style:next-style-name="Standard"`. `content.xml`
holds 70 one-line paragraphs "Line 01" to "Line 70"; "Line 11" has a style with
`style:master-page-name="First"` and "Line 59" starts with a `text:soft-page-break`, as Writer
saves it. LibreOffice 24.2 rendered three pages: lines 1 to 10 on Standard, lines 11 to 34 and 35 to
58 in the two columns of First, and lines 59 to 70 on Standard again, which First's next master
gives with no authored break.
SHA-256 `bece05d407f4a71642d0685f66c6e6c5aede6f7b56b48f3a58b8219075fac4c5`.

## odt/frame-offsets.odt

`odt/frame-offsets.odt` is a repository-authored OpenDocument text package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `mimetype` (stored, first), `META-INF/manifest.xml`,
`styles.xml` and `content.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00 and mode
0644. `styles.xml` declares an A4 page with 2 cm margins and a 12 pt Liberation Serif default font.
`content.xml` holds, in order: "Frame offsets", whose paragraph anchors a 5 x 1 cm text box ("Run on
page") with `text:anchor-type="page"`, `style:wrap="run-through"`, `svg:x="9cm"` and `svg:y="12cm"`
from the page; a paragraph with a 5 x 1.2 cm text box ("Side note offset down", `style:wrap="parallel"`,
`style:horizontal-pos="right"`, `svg:y="1cm"` from the paragraph) before five repetitions of one
sentence; a paragraph "Character anchor" with a 4 x 0.8 cm run-through text box ("Run at character",
`text:anchor-type="char"`, `style:horizontal-rel="char"`, `svg:x="3cm"`, `svg:y="0.4cm"` from the
paragraph); and "Filler line 01" to "30". The boxes use a 1 pt `#1F4E79` border, 0.1 cm padding and a
solid fill. LibreOffice 24.2 rendered the same input as the reference: two full-width lines above
the side note before the text flows beside it, the character box 3 cm after the start of
"Character anchor " on the same line, and the page box 9 cm from the left edge and 12 cm from the
top of the page.
SHA-256 `87740065127d088ff754bea3c41004e48013c1c0f90d12fee20909d1318e7d80`.

## odp/objects/, odg/outlines/ and odt/marks/

Four repository-authored documents with fictional content, written by LibreOffice 24.2.7.2 and
compared with it.

- `odp/objects/objects.odp` holds a default table, a styled table with spans and borders, column and
  line charts, and a pie chart with a note.
  SHA-256: `8e48e8b2406b8d2c40014413edef61d68be1e101f0d42b836c6fe43d5ebfd8d2`
- `odp/objects/outline.odp` holds outline levels styled by the master, numbered lists and paragraph
  spacing. SHA-256: `4631fddfbc6346513c3fbb970624aecc1189389f7a63ef1aec4aa252190a8a02`
- `odg/outlines/shapes.fodg` holds 31 objects: custom shapes, connectors, Bézier and open paths, circle
  sections, and rotated and sheared boxes.
  SHA-256: `5fdb7c02a3c72195ba7fcc3294359dd3255bd63537bf5f503ab9147aedb7b30e`
- `odt/marks/marks.odt` holds picture bullets, wide labels and two wrapped frames anchored to a
  character. SHA-256: `f9f4e4fd9786aba1b78e6977372812e88f7574b89b3f037792f734fe7f6f0eb1`
- `odt/tables/complex.odt`, saved by LibreOffice 24.2, holds tables with vertical alignment, shared edges
  of every style, merges, nested tables, a shaded and a fixed row, turned text, separate borders, a
  right-to-left table and default cell styles.
  SHA-256: `a4c15ec4300e048087ddbfba87f37748aa82b7bd3df1a7c78c77b66ed06733b5`
- License: same as this repository.

## metafile/

Original drawings written record by record by a script, and five packages that embed them.

- `metafile/shapes.wmf` covers a placeable header, pens, hatch and bitmap brushes, polygons, text, a mask
  and paint pair, clipping and an inverting raster operation.
  SHA-256: `060fde4ec0023dc7b67a80597b4f57634854418b9ce6da455280c4a4298e45ae`
- `metafile/shapes.emf` covers paths, a world transform, a gradient, a clip region, UTF-16 text and
  translucent bitmaps. SHA-256: `28ace13e2caa98bd62f30fba03996ad3dd0834c7a9bd9a0efe1106461dc2e047`
- `metafile/metafiles.pptx` also embeds a cut copy and an EMF without a drawing.
  SHA-256: `f9b0e8e532a8f7e92f9e5bbe84f7aa4be013defc75f0b2b1261a9161c0b85a34`
- `metafile/metafiles.docx` embeds both drawings.
  SHA-256: `345d7be8495f13bd070b96966559f8baebda393108edf4f49ecae94de2be16e2`
- `metafile/metafiles.xlsx` embeds the same pictures as the presentation.
  SHA-256: `a57d5e64fe89ccf601af81c444d20e11ddf6a5b6976f029e9e6c3e4d8c8bbd93`
- `metafile/metafiles.odt` and `metafile/metafiles.odp` hold both drawings, without a replacement picture.
  SHA-256: `7cc333e230c60075dd8ad25609b2dee216037880c17aaa010743ab5adb6182db` and
  `9a3e281ef75e7e4f91639653f0cd22f782d073f99150afee160ba6bec6a3db5c`
- License: same as this repository.

## odt/lists.odt

`odt/lists.odt` is a repository-authored OpenDocument text package written for Swag Scope tests and
covered by this repository's licence; its text is original. A deterministic Python 3 `zipfile`
script emitted it with fixed member timestamps and a stored `mimetype` first. An outline style numbers
its headings on two levels (`1.` followed by a space, `1.1` followed by a tab). The first list counts
`1.`, `a)` and, with three display levels, `2.b.1.`; an item of two paragraphs, a list with
`text:continue-numbering` and one with `text:continue-list` belong to it. The other lists use `–` and
`✓` bullets, `Article IV :` with a start value of 4 and an item that sets 9, and the older
`text:space-before` and `text:min-label-width` placement with a `text:list-header`. The last paragraph
only names a list style, which shows no number without a `text:list`. LibreOffice 24.2 rendered the
same input as the reference for every label and margin. SHA-256
`b834fea5aae8d97187dba2718cf7c54e8cc47cffbb6656e5be7726dcaab03adf`.

## odt/review.odt

`odt/review.odt` is a repository-authored OpenDocument text package written for Swag Scope tests and
covered by this repository's licence; its text is original. A deterministic Python 3 `zipfile` script
emitted it: members `mimetype` (stored, first), `content.xml`, `styles.xml` and `META-INF/manifest.xml`
(Deflate), each with the fixed timestamp 2026-01-01 00:00:00. The page is A5 with 1.5 cm margins and the
default font is Liberation Serif 12 pt. It holds two footnotes, one of them in a table cell and with two
paragraphs, an endnote marked `i`, a commented range with a resolved answer, and five tracked changes by
Alice Author and Bob Reviewer: an insertion, a deletion inside a paragraph, a reformatted word, a deletion
that runs over two paragraph ends and an insertion over one. LibreOffice 24.2 exported the same input to PDF
as the reference: insertions underlined and deletions struck out in the author's colour (Alice `#C69200`,
Bob `#0646A2`), the reformatted word bold in it, the text after the long deletion in the style of the last
deleted paragraph, the footnotes under a short rule at the foot of the page and the endnote on its own page.
SHA-256 `7528b78c0946b011cbcf1bf3f9a8d8899520edde23ec28782253017b804e4dab`.

## docx/tab-leaders.docx

`docx/tab-leaders.docx` is a repository-authored WordprocessingML package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `[Content_Types].xml`, `_rels/.rels`, `word/document.xml`,
`word/_rels/document.xml.rels`, `word/styles.xml`, `word/numbering.xml`, `word/footnotes.xml`,
`word/header1.xml` and `word/footer1.xml` (Deflate), each with the fixed timestamp 2020-01-01 00:00:00
and mode 0644. The page is Letter with 1 inch margins and the default font is Liberation Serif 12 pt.
The body holds a `Heading1` paragraph whose style has a left stop at 3000 twips with a dot leader;
two lines with a right stop at 9000 twips and a dot leader (`Chapter one` and `Chapter two with a
longer title`, ending `p12` and `p128`); a left stop at 4000 twips with a hyphen leader (`Name`); a left
stop at 5000 twips with an underscore leader (`Signature`); a bar stop at 3000 twips and a left stop at
4000 (`Bar one`, `Bar two`); a bullet list item with a left stop at 4320 twips and a dot leader; and a
paragraph that references a footnote. The `Header` style has center and right stops at 4680 and 9360
twips, the `Footer` style a right stop at 9360 twips with an underscore leader and the `FootnoteText`
style a left stop at 2000 twips with a hyphen leader. LibreOffice 24.2 rendered the same input as the
reference: every leader fills its tab, the right-aligned values end at 9000 twips (`p12`, `p128`) and
9360 twips (the header's `Right`, the footer's `F7`), and it centers the header text on 4680 twips. It draws
no rule for the bar stop and puts `Bar two` at 3000 twips, as it does for a left stop; the Open XML
specification, which Scope follows, makes a bar a rule that is not a tab position.
SHA-256 `8c9a92f948c83e1c3e9ad4b717fb3a8d074ba61b78abf8dce8fffafbcd9a834a`.

## rtf/lists.rtf and rtf/pages.rtf

Both are repository-authored RTF documents, written by hand for Swag Scope tests; their text is original.

`rtf/lists.rtf` holds one list table with three levels (decimal from 3, `3.a)` and a Symbol bullet), an override
that starts at 7, a paragraph whose saved label differs from its list, and two Word 6 `\pn` paragraphs.
LibreOffice 24.2 renders `3.`, `3.a)`, `3.b)`, a bullet, `4.` and `4.a)` like Scope. It ignores the start of the
override, where Scope follows the RTF specification.
SHA-256 `820af51a710257b1d6c1e6e2f71d9d1d489243e0fc535096689fa07adf125ef2`.

`rtf/pages.rtf` holds three sheets in two sections, 10000 by 9000 and 6000 by 8000 twips, with a running header and
a `Page X of Y` footer; a table with a vertical and a horizontal merge, a red shared edge, a shaded cell and a nested
table; a footnote, a comment, a bookmark link, an address link, a boxed passage and a dotted tab leader.
LibreOffice 24.2 lays out the same three pages, merged cells and edges.
SHA-256 `3ab8bd0ca32c83f96c4af9347e04d82cc84760bf2bec6e0701b6c1fd666e6d12`.

- License: same as this repository.

## docx/equations/libreoffice-math.docx

`docx/equations/libreoffice-math.docx` is a repository-authored document of 12 formulas saved by
LibreOffice 24.2.7.2. It has a folder of its own because `viewer.docx.styles.encre` shows the number of
files beside its document.
SHA-256 `5aa20bc09b3e046a861bb7f41f346a7e73414cafaf5edd92f9e71f1544d17cee`.

- License: same as this repository.

## docx/layout/

Six repository-authored WordprocessingML packages generated by a Python script for Swag Scope tests,
with no third-party content and compared with LibreOffice 24.2.

| Fixture | SHA-256 |
| --- | --- |
| `chart.docx` | `5b13d4be34f836a486aacb8bba653a912d960df3d011262444930bfb08b66d29` |
| `comments.docx` | `a0a428482389490dacbf2e5d7ea185f77bb7390ed23c26047da4eb4acb6e617e` |
| `floating-pictures.docx` | `99bcf37f5473e2423ecd609db057c2f7990054d716199851f03b28e860dbb288` |
| `group.docx` | `d95b7712a198480c92eeb2d5f2229e38f4c7068f8fe0efb5607d04642e0accf7` |
| `runs-and-paragraphs.docx` | `cd07766160cdae6147ad7c4f82d99a0c741ea06d15f851dc77bc3b7c767cb096` |
| `shapes.docx` | `4765e59b0777f4451370c62b7ee9407a53746247139018268e1d6ba780d1816f` |

- License: same as this repository.

## docx/tracked-changes.docx

`docx/tracked-changes.docx` is a repository-authored WordprocessingML package written for Swag Scope
tests and covered by this repository's licence; its text is original. A deterministic Python 3
`zipfile` script emitted it: members `[Content_Types].xml`, `_rels/.rels`, `word/document.xml`,
`word/_rels/document.xml.rels` and `word/styles.xml` (Deflate), each with the fixed timestamp
2020-01-01 00:00:00 and mode 0644, from hand-written XML. The page is Letter with 1 inch margins and the
default font is Liberation Serif 12 pt. Three authors (Alice Author, Bob Reviewer, Carol Checker) record 16
changes: an insertion and a deletion in one paragraph, a `w:rPrChange`, a `w:pPrChange`, a `w:moveFrom` and
`w:moveTo` pair, an inserted and a deleted whole paragraph (mark and content), a deleted paragraph mark that
joins two paragraphs, a `w:tblPrChange` and a table row inserted with its content. LibreOffice 24.2 exported
the same input to PDF with the markup shown by default: insertions underlined and deletions struck out in
the author's colour (Alice `#C69200`, Bob `#0646A2`, Carol `#579D1C`), moved text in `#008000`, attribute
changes bold in the author's colour, the inserted row tinted `#E1F2FA` and a change bar in the margin. It draws
no mark for the deleted paragraph mark and none for property changes of paragraphs and tables. Scope shows the
markup by default as well and adds numbered markers for property changes, a pilcrow for paragraph marks and a
change list.
SHA-256 `bc7703b114547620f96fc5cc3172c030c17c8b4d335fa2ae95bcb6067c420f63`.

## External Unreal map integration test

Set `SWAGSCOPE_TEST_UNREAL_MAP` to an absolute path to a local editor `.umap` or `.uproject`.
Keep the project's Content, Config, plugins, external actors and bulk files together.
For engine references, set `SWAGSCOPE_UNREAL_ENGINE_CONTENT` to the engine Content directory.
Allow temporary disk space for losslessly encoded textures and static geometry.
Run the following command from the repository root.

```sh
python tools/tool.py apps test swagscope -bc release --test-file unrealmap.swg --test-tag integration.unreal
```

The test reports missing dependencies and checks scene references, file sizes and deferred
geometry decoding. Set `SWAGSCOPE_TEST_UNREAL_RENDER=1` to render a 320-pixel-wide view on
a Vulkan device. The test uses an authored camera if one is available and waits for three stable
visibility samples with drawable resources. Screenshots also wait for visible textures to settle
under the memory budget and report any images below the requested detail. Set
`SWAGSCOPE_TEST_UNREAL_CAPTURE` to an absolute
PNG path to save a 640-pixel-wide Low frame for checking geometry and material coverage. Set
`SWAGSCOPE_TEST_UNREAL_REPORT_ALL=1` to include approximations in the report. Once visible content
matches the reference, use `SWAGSCOPE_TEST_UNREAL_CAPTURE_QUALITY=high` for a 1280-pixel-wide High
frame with shadows and without diagnostic overlays. Set `SWAGSCOPE_TEST_UNREAL_CAPTURE_NEUTRAL_TONE`
to a separate PNG path to save an additional frame with Prism's neutral tone curve at the same
settings, including the imported LUT when available. `SWAGSCOPE_TEST_UNREAL_POSE` sets the camera for a reference
without a saved camera actor. Give eight space-separated numbers for the eye XYZ, target XYZ,
vertical field of view in degrees and aspect ratio. Lengths are in Prism's Y-up meters.
Keep the output
inside the test sandbox. To retain it outside the checkout, build with `--out-dir` pointing
to a scratch directory and run the test executable with the following arguments. Set the
capture path inside the explicit sandbox root.

```sh
/path/to/bin/swagscope.test swag.test swag.test-tag=integration.unreal swag.sandbox=/path/to/capture
```

The test returns immediately if the map variable is unset. No third-party project is distributed
with the test.
