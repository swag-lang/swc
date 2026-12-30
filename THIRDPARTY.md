# Third-party notices

Swag itself is distributed under the repository-level `LICENCE`. The Swag Vault application is
separately distributed under the GPL terms in `apps/modules/swagvault/LICENCE.md`; neither licence
is a third-party notice. Files derived from third-party work carry compact `@LICENCE`, `@ORIGIN`,
`@MODIFIED`, and `@NOTICE` metadata beside the code. This file preserves the corresponding
attribution and licence text in one place.

## Scoped notices and fixture licences

Some redistributions are documented closer to the files they cover:

- `apps/modules/swagscope/tests/README.md`: media viewer fixtures and provenance, including copies of Prism's scene fixtures.
- `apps/modules/swagvault/THIRDPARTY.md`: WinFsp and the other Swag Vault dependencies.
- `std/modules/audio/tests/README.md`: audio test fixtures.
- `std/modules/audio/src/codec/dts/THIRDPARTY.md`: FFmpeg's DTS ADPCM predictor and Huffman codebooks, and the DTS-HD tables of ETSI TS 102 114.
- `std/modules/audio/src/codec/opus/THIRDPARTY.md`: libopus SILK and CELT tables.
- `std/modules/audio/src/codec/vorbis/THIRDPARTY.md`: the libvorbis floor 1 inverse decibel table.
- `std/modules/core/tests/README.md`: peer-script fixtures.
- `std/modules/gui/src/theme/THIRDPARTY.md`: GUI theme fonts.
- `std/modules/gui/tests/README.md`: sourced HTML and font fixtures; the headless host uses the GUI theme face.
- `std/modules/pixel/tests/README.md`: SVG Web Platform Tests fixtures; the Bungee color font beside its `txt/bungee-color-regular-license.txt`.
- `std/modules/prism/src/debug/draw/fonts/THIRDPARTY.md`: the font of Prism debug text.
- `std/modules/prism/tests/README.md`: 3D scene fixtures.
- `std/modules/truetype/tests/README.md`: real-world font parser fixtures.
- `std/modules/video/tests/README.md`: video test fixtures.
- `std/modules/video/src/decode/realvideo/THIRDPARTY.md`: RealVideo decoder algorithms and tables.

## Go standard library

- Licence: BSD-3-Clause
- Copyright: Copyright 2009 The Go Authors.
- Origin: <https://github.com/golang/go>
- Used by: integer arithmetic, UTF-8 and Unicode tables, and string/float conversions in Core.

## Go x-image

- Licence: BSD-3-Clause
- Copyright: Copyright 2009 The Go Authors.
- Origin: <https://github.com/golang/image>
- Used by: the VP8 and VP8L WebP decoders.

## libvpx

- Licence: BSD-3-Clause
- Copyright: Copyright (c) 2010, The WebM Project authors. All rights reserved.
- Origin: <https://github.com/webmproject/libvpx/tree/v1.15.0>
- Used by: the VP8 inter-picture motion parser. The source directory includes
  the licence and the accompanying patent grant.

## Odin

- Licence: Zlib
- Copyright: Copyright (c) 2016-2025 Ginger Bill. All rights reserved.
- Origin: <https://github.com/odin-lang/Odin>
- Used by: the Zlib inflater and part of the PNG decoder.

## miniz

- Licence: MIT
- Copyright: Copyright 2013-2014 RAD Game Tools and Valve Software.
- Copyright: Copyright 2010-2014 Rich Geldreich and Tenacious Software LLC.
- Origin: <https://github.com/richgel999/miniz>
- Used by: the Deflate encoder.

## libdeflate

- Licence: MIT
- Copyright: Copyright 2016 Eric Biggers.
- Copyright: Copyright 2024 Google LLC.
- Origin: <https://github.com/ebiggers/libdeflate>
- Used by: the partial-block folding and Barrett reduction in Core CRC-32.

## Brotli

- Licence: MIT
- Copyright: Copyright (c) 2009, 2010, 2013-2016 by the Brotli Authors.
- Origin: <https://github.com/google/brotli>
- Used by: the static dictionary, `dictionary.bin`, and the word transforms of the Brotli decoder in Core.

## FastNoise

- Licence: MIT
- Copyright: Copyright (c) 2020 Jordan Peck and contributors.
- Origin: <https://github.com/Auburn/FastNoiseLite>
- Used by: the FastNoise Legacy and FastNoiseLite ports in Core.

## MT19937-64

- Licence: BSD-3-Clause
- Copyright: Copyright (C) 2004 Makoto Matsumoto and Takuji Nishimura.
- Origin: <https://github.com/mattgallagher/CwlUtils/blob/master/Sources/ReferenceRandomGenerators/mt19937-64.c>
- Used by: the 64-bit Mersenne Twister implementation in Core.

## CityHash

- Licence: MIT
- Copyright: Copyright (c) 2011 Google, Inc.
- Authors: Geoff Pike and Jyrki Alakuijala.
- Origin: <https://github.com/google/cityhash>
- Used by: CityHash32 in Core.

## Jenkins hash

- Licence: LicenseRef-Public-Domain
- Author: Bob Jenkins.
- Origin: <https://burtleburtle.net/bob/hash/integer.html>
- Upstream states that the integer hash is public domain.

## MurmurHash3

- Licence: LicenseRef-Public-Domain
- Author: Austin Appleby.
- Origin: <https://github.com/aappleby/smhasher/blob/master/src/MurmurHash3.cpp>
- Upstream places MurmurHash3 in the public domain and disclaims copyright.

## Natural sort

- Licence: Zlib
- Copyright: Copyright (C) 2000, 2004 Martin Pool.
- Origin: <https://github.com/sourcefrog/natsort>
- Used by: Latin-1 natural string comparison in Core.

## Poly2Tri

- Licence: BSD-3-Clause
- Copyright: Copyright (c) 2009-2018 Poly2Tri Contributors.
- Origin: <https://github.com/jhasse/poly2tri>

## Clipper

- Licence: BSL-1.0
- Author: Angus Johnson.
- Origin: Clipper 6.4.2, <https://sourceforge.net/projects/polyclipping/>
- Used by: polygon clipping and offsetting in Pixel.

## Geometric Tools

- Licence: BSL-1.0
- Copyright: Copyright (c) 1998-2022 David Eberly, Geometric Tools.
- Origin: <https://www.geometrictools.com/GTE/Mathematics/DistSegmentSegment.h>
- Used by: closest-point computation between two line segments in Core.

## libspng

- Licence: BSD-2-Clause
- Copyright: Copyright (c) 2018-2023 Randy. All rights reserved.
- Origin: <https://github.com/randy408/libspng>
- Used by: PNG filtering, sample conversion, scanline traversal, and encoding in Pixel.

## gifdec

- Licence: LicenseRef-Public-Domain
- Origin: <https://github.com/lecram/gifdec>
- Upstream releases all gifdec source code and documentation into the public domain without
  warranty.

## bcdec

- Licence: MIT
- Copyright: Copyright (c) 2022 Sergii Kudlai
- Origin: <https://github.com/iOrange/bcdec>
- Used by: partition and fix-up tables shared by the BC6H and BC7 decoders, and BC6H endpoint layout tables in Pixel.

## Basis Universal

- Licence: Apache-2.0
- Copyright: Copyright (C) 2019-2026 Binomial LLC. All Rights Reserved.
- Origin: <https://github.com/BinomialLLC/basis_universal>
- Used by: the BasisLZ (ETC1S) bit stream, Huffman table, codebook and slice decoders, and the
  UASTC to BC7, ASTC 4x4 and ETC2 transcoders, in `std/modules/pixel/src/image/decode/basisu/`.

"Basis Universal" is a trademark of Binomial LLC. The decoders are a port of the Basis Universal
transcoder, distributed under the Apache License, Version 2.0, whose text is in
`std/modules/pixel/src/image/decode/basisu/APACHE-LICENSE.txt`.

## Draco

- Licence: Apache-2.0
- Copyright: Copyright 2016 The Draco Authors.
- Origin: <https://github.com/google/draco>
- Used by: the Draco mesh decoder (bitstream 2.2: rANS entropy coding, sequential and edgebreaker
  connectivity, attribute decoders and prediction schemes) in `std/modules/prism/src/import/gltf/draco/`.

The decoder is a port of the Draco decoder, distributed under the Apache License, Version 2.0,
whose text is in `std/modules/prism/src/import/gltf/draco/APACHE-LICENSE.txt`.

## MikkTSpace

- Licence: Zlib
- Copyright: Copyright (C) 2011 by Morten S. Mikkelsen
- Origin: <https://github.com/mmikk/MikkTSpace>
- Used by: tangent generation for primitives without tangents in
  `std/modules/prism/src/scene/geometry/mikktspace.swg`.

## MPEG-4 Part 2 normative tables

- Licence: MIT
- Copyright: Copyright (c) 2026 Karpeles Lab Inc.
- Origin: <https://github.com/OxideAV/oxideav-mpeg4video>
- Used by: the Part 2 tables in `std/modules/video/src/decode/mpeg4/tables.swg`.

The tables themselves are the normative content of ISO/IEC 14496-2 - the macroblock type, coded
block pattern, motion vector, direct-current size and coefficient code tables of Annex B, the scan
orders, and the default quantiser matrices - and are facts of the format rather than that project's
expression of them. They were recovered from its transcription of the standard and rewritten in the
form this decoder reads. Every one was then re-checked here: each is prefix-free, no Kraft sum
exceeds one, each coefficient table names 102 distinct events, the motion vector table covers minus
thirty-two to thirty-two without a hole, and each scan order is a permutation of the sixty-four
positions. `mpeg4.tables.swg` re-checks all of that inside this repository. No source line of
that project is reproduced here.

## E-AC-3 hybrid transform vector tables

- Licence: MIT
- Copyright: Copyright (c) 2026 Karpelès Lab Inc.
- Origin: crate `oxideav-ac3` 0.0.13, <https://github.com/OxideAV/oxideav-ac3>
- Used by: the vector quantizer tables in `std/modules/audio/src/codec/eac3/hybrid.swg`.

The values are those of Tables E4.1 to E4.7 of ATSC A/52, taken from that project's transcription and
written as one array. They were compared with FFmpeg's tables and agree except in quantizer 4, whose
first vector FFmpeg does not have. They have not been checked against the standard itself. The
decoder around them was written for Swag.

## HE-AAC band replication and parametric stereo tables

- Licence: MIT
- Copyright: Copyright (c) 2026 Karpelès Lab Inc.
- Origin: crate `oxideav-aac` 0.2.0, <https://github.com/OxideAV/oxideav-aac>
- Used by: `sbr.tables.swg` and `ps.tables.swg` in `std/modules/audio/src/codec/aac/`.

The values are those of ISO/IEC 14496-3, clauses 4.6.18 and 8.6.4: the Huffman codes, the noise
table, the prototype filters and the band maps. They were taken from that project's transcription
and rewritten in the form this decoder reads. Every Huffman code is a complete prefix code, and
decodes of conformance streams agree with FFmpeg within one PCM16 step. They have not been
checked against the standard itself. The decoder around them was written for Swag.

## MP3 normative tables

- Licence: CC0-1.0 (minimp3) and the Unlicence (PDMP3)
- Copyright: both projects are dedicated to the public domain by their authors.
- Origin: <https://github.com/lieff/minimp3> and <https://github.com/technosaurus/PDMP3>
- Used by: the Layer III tables in `std/modules/audio/src/codec/mp3/tables.swg`.

The tables themselves are the normative content of ISO/IEC 11172-3 and 13818-3 — Huffman code
tables, scalefactor band widths, and the synthesis window — and are facts of the format rather
than either project's expression of them. Both projects store them in their own packed decoding
structures; those were unpacked, compared code by code against each other, and written out in the
form the standard prints. The 1,298 Huffman code words agree between the two sources, every table
is a complete prefix code, and `mp3.tables.swg` re-checks that inside this repository. No
source line of either project is reproduced here.

## Pacman example

- Licence: BSD-3-Clause
- Copyright: Copyright (c) 2017 Alex Macpherson. All rights reserved.
- Origin: <https://github.com/alexjamesmacpherson/pacman>
- The Swag port and its redistributed data files are modified from the upstream project.

## Invaders example audio

The example code and vector artwork were written for Swag. Its game structure acknowledges the
Clear Code [Space Invaders tutorial](https://github.com/clear-code-projects/Space-invaders);
no source code, graphics, or fonts from that repository are redistributed.

- `music.wav`: CC-BY-SA-3.0, by wyver9, from
  <https://opengameart.org/content/arcade-boss-tracks-8-bitchiptune>.
- `explosion.wav` and `laser.wav`: CC0-1.0, by SubspaceAudio, from
  <https://opengameart.org/content/512-sound-effects-8-bit-style>.

## Adobe Glyph List

- Licence: BSD-3-Clause
- Copyright: Copyright 2002-2019 Adobe (http://www.adobe.com/).
- Origin: <https://github.com/adobe-type-tools/agl-aglfn>
- Used by: the characters that glyph names stand for in TrueType.

## Khronos Vulkan registry

- Licence: Apache-2.0 OR MIT; used here under MIT.
- Copyright: Copyright 2015-2025 The Khronos Group Inc.
- Origin: <https://github.com/KhronosGroup/Vulkan-Docs/blob/v1.4.309/xml/vk.xml>
- Used by: the Vulkan bindings in `std/modules/prism/src/device/vulkan/api`, generated from `vk.xml` by
  `tools/std/vulkan/generate-bindings.py`.

## Licence texts

### BSD-3-Clause

Redistribution and use in source and binary forms, with or without modification, are permitted
provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of
   conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of
   conditions and the following disclaimer in the documentation and/or other materials provided
   with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to
   endorse or promote products derived from this software without specific prior written
   permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER
IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT
OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

### BSD-2-Clause

Redistribution and use in source and binary forms, with or without modification, are permitted
provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of
   conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of
   conditions and the following disclaimer in the documentation and/or other materials provided
   with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER
IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT
OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

### MIT

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
associated documentation files (the "Software"), to deal in the Software without restriction,
including without limitation the rights to use, copy, modify, merge, publish, distribute,
sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or
substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT
OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

### Zlib

This software is provided 'as-is', without any express or implied warranty. In no event will the
authors be held liable for any damages arising from the use of this software.

Permission is granted to anyone to use this software for any purpose, including commercial
applications, and to alter it and redistribute it freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not claim that you wrote the
   original software. If you use this software in a product, an acknowledgment in the product
   documentation would be appreciated but is not required.
2. Altered source versions must be plainly marked as such, and must not be misrepresented as being
   the original software.
3. This notice may not be removed or altered from any source distribution.

### BSL-1.0

Permission is hereby granted, free of charge, to any person or organization obtaining a copy of
the software and accompanying documentation covered by this license (the "Software") to use,
reproduce, display, distribute, execute, and transmit the Software, and to prepare derivative
works of the Software, and to permit third parties to whom the Software is furnished to do so,
all subject to the following:

The copyright notices in the Software and this entire statement, including the above license
grant, this restriction and the following disclaimer, must be included in all copies of the
Software, in whole or in part, and all derivative works of the Software, unless such copies or
derivative works are solely in the form of machine-executable object code generated by a source
language processor.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, TITLE AND
NON-INFRINGEMENT. IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR ANYONE DISTRIBUTING THE SOFTWARE BE
LIABLE FOR ANY DAMAGES OR OTHER LIABILITY, WHETHER IN CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
