# Pixel test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Real-world fixtures retain their upstream source and license notes here or in the adjacent `*-license.txt` files.


# SVG Web Platform Test fixture sources and licence

These files are unmodified snapshots from public
[web-platform-tests revision 54f8f933629e7c010ae98a246729af01f8abcda5](https://github.com/web-platform-tests/wpt/tree/54f8f933629e7c010ae98a246729af01f8abcda5)
and remain under its BSD 3-Clause license:

- `line-dasharray.svg` from `svg/shapes/line-dasharray.svg`
- `radialgradient-basic-002.svg` from `svg/pservers/reftests/radialgradient-basic-002.svg`
- `circle-01.svg` from `svg/shapes/circle-01.svg`
- `render-until-error.svg` from `svg/path/error-handling/render-until-error.svg`

The Pixel tests use them as a small real-world parsing corpus. They intentionally
retain WPT metadata and unsupported elements so the parser also exercises safe
subtree skipping.

## BSD 3-Clause licence

Copyright © web-platform-tests contributors

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

### JPEG XL independent modular stills

Libjxl 0.11.1 produced these files from procedural inputs. The three wide
sample inputs use `(737*x*x + 9979*y + 11*x*y + 1717*c + 3921*c*c) &
((1 << depth) - 1)` in top-down coordinate order. The C encoder receives
packed `JXL_TYPE_UINT16` samples with `JXL_BIT_DEPTH_FROM_CODESTREAM`, the
same declared color and alpha depths, the sRGB color encoding, and lossless
mode. The RGB12 file uses effort 3 and the others use effort 1.

The 521×13 palette input uses `t = ((x//3) ^ (9*y + x//37)) & 15` and
`(17*t, (47*t + 18) & 255, (59*t + 3) & 255)`. Libjxl encodes packed
`JXL_TYPE_UINT8` RGB with the sRGB color encoding and lossless effort 1.

| Fixture | Layout and dimensions | Bytes | SHA-256 |
| --- | --- | ---: | --- |
| `libjxl-gray-alpha10.jxl` | GrayAlpha10 41×13 | 1728 | `f5d4f0093c891fe15cf95863aaf685389dadcf7bac9cc75a13fc5f7bcb8a0ac9` |
| `libjxl-rgb12.jxl` | RGB12 19×7 | 632 | `7f7097679fedefd29fcdb33eaa718db701b5e544cf47522c9b677fae2d5b8a46` |
| `libjxl-rgba16.jxl` | RGBA16 17×9 | 1362 | `7435765953d201b345ec79d278acd0576b1d9e714ae3e695bdae5e22a27c5420` |
| `libjxl-tiled-palette.jxl` | RGB8 521×13 | 2524 | `cace6b7ff809ea3382209e647de7930bf5d3ec53aeca28bb8ad05a155db5248a` |

These synthetic fixtures use the same license as this repository.

`libjxl-rgba12-orientation6.jxl` uses the same procedural wide pattern,
RGBA12 at 7×5 with `JxlBasicInfo.orientation = JXL_ORIENT_ROTATE_90_CW` and
lossless effort 1. Its upright size is 5×7. The file is 434 bytes with
SHA-256 `d8f526a76fd21e76be0125326660639197eb370f83c2beb65a8655ace4ada4e3`.

`libjxl-rgb8-icc.jxl` was encoded with libjxl 0.11.1 at lossless effort 1 from
procedural 37 × 23 RGB8 samples. `libjxl-rgb8-icc.icc` is the input profile
created with Little CMS 2 using sRGB primaries, D65 and per-channel gamma curves.
The encoded samples and complete profile bytes are verified independently.
The ICC fixture has no external image source.

`libjxl-indexed-rct.jxl` was encoded with libjxl 0.11.1 at lossless effort 9
from procedural 513 × 87 RGB8 samples. It applies a shared single-channel
palette followed by a reversible color transform across three groups.

- `libjxl-rgb8-icc.jxl` SHA-256 `f73db675bcda20835f4d3087565186e5014bd4ea0a7b884650784ce734af0920`
- `libjxl-rgb8-icc.icc` SHA-256 `a48f3d9d83cc3bfc93b9fe2db78c95aa746f13fa486e915bbd90a93c62014cbb`
- `libjxl-indexed-rct.jxl` SHA-256 `43ef07485053dc722a0bb91eb04331ba4d89eacecd1898e770f144afc35166a8`

`libjxl-rgb8-literal-runs.jxl` was encoded with libjxl 0.11.1 at lossless effort 1 from
procedural 263 × 97 RGB8 samples. It uses gradient prediction and a prefix
alphabet with a copy token at 224 and two modular groups.
SHA-256 `762f15ece4eeece8e0c2073246f79df393627ed7adc1f56bb17422857d6e36e8`.

The following libjxl 0.11.1 modular files use default squeeze transforms on
procedural integer rasters. They were encoded at effort 4 and distance 1,
with the restoration filter and Gaborish disabled. The checksums cover the
bottom-up raster rendered independently by FFmpeg and libjxl.

- `libjxl-squeeze-rgb23.jxl` SHA-256 `333eefa0029047f05aefcd819633564e9e51100defdeba97728594c86a639154`
- `libjxl-squeeze-gray-alpha.jxl` SHA-256 `3dd161eceacfb4a2d0b95c315661e09ef8f652034d373144325019171d460198`

The procedural 71 × 67 RGB8 controls below were encoded with libjxl 0.11.1
using lossless efforts 2 and 3. Their prediction trees depend on the
unbounded gradient and weighted error respectively. Both use rANS coding
and match the known source raster.

- libjxl-spatial-e2.jxl SHA-256 ce711dbef022023195acce56dfd82688d8afe60677a81c1ae684c039dcf6f1ab
- libjxl-spatial-e3.jxl SHA-256 9f36de1571eb3f780fe97ab06bc6f7a5b2a47c98417cfb1afc788413550c3e3b

libjxl-predicted-palette.jxl was generated with libjxl 0.11.1 at effort 7
with the modular lossy palette option on 23 × 13 procedural RGB8 samples.
Its group has a local prediction tree, 31 stored colors, 128 delta entries
and the Average4 predictor. FFmpeg and libjxl agree on the decoded raster.
SHA-256 d9056186e1f821cc5fccf9ffe0c5894de09f35397d2d8b51d18d4d9b73362845.

### JPEG files repacked as JPEG XL

Synthetic JPEG files and the JPEG XL files that libjxl 0.13.0 made from them without loss, which
libjxl turns back into the same bytes. The two gray files were assembled by a script to hold what
a plain encoder does not write: padding bits that are not all ones, bytes between two segments and
after the end, superfluous runs of zeros, and one end-of-block code for each block. The color ones
were written by Pillow from a procedural picture. The ICC profile is the sRGB profile that Little
CMS builds. The fixtures use this repository's license.

| Fixture | Content | Bytes | SHA-256 |
| --- | --- | ---: | --- |
| `jpeg-baseline-gray.jpg` | Baseline 40×40, one restart interval of three blocks | 525 | `78fa8913648b59eeac4164eacc21d35cbc517f7d9c4d6c6088d8109b2da44a71` |
| `jpeg-baseline-gray.jxl` | The same, repacked | 364 | `c877075ea5595e5b4f3b6cf8368f752d54847394b161f32a740bce3905b6264c` |
| `jpeg-progressive-gray.jpg` | Progressive 16×16, runs of zeros and separate end-of-block codes | 190 | `8126c2d706b01b26ee010ed6f17b534b231418c3439b4d2aff0d37818e492858` |
| `jpeg-progressive-gray.jxl` | The same, repacked | 335 | `a7e3194d53273fd4f6366f067c2b442e798da473102edb6cbaaa0061b6d76928` |
| `jpeg-progressive-color.jpg` | Progressive 64×48 without subsampling | 884 | `492bf3079a84c23a8299e1c1c3bd877527bf02eb809dde9af240f4d7ead77e15` |
| `jpeg-progressive-color.jxl` | The same, repacked | 786 | `e251763a9afd3b824be77de92503eaf1d4c0e0e2a86bfcbc058ecb186002cd75` |
| `jpeg-metadata.jpg` | Baseline 17×9, 4:2:0, with EXIF, XMP, ICC and a comment | 1450 | `494ada210c54954ccd1bd23fb04813671dc5d27b308259a29dcc739fa814f88c` |
| `jpeg-metadata.jxl` | The same, repacked | 1163 | `d8b53e52e32b009d50f0d9f32c4d121e6fdb41939810f451ba7f58d2d74292c7` |

### JPEG vertical-only chroma sampling

`jpeg-440-odd.jpg` is a synthetic 37×29 RGB8 image encoded with libjpeg-turbo
3.2.1 at quality 89. The Y component uses sampling factor 1×2 while Cb and Cr
use 1×1, exercising JPEG 4:4:0 decoding on odd image edges. Source channels
are generated in top-down order with `v = (x*(31 + 7*c) + y*(17 + 13*c) +
x*y*(3 + 2*c) + 71*c) & 255`, then XORed with `(x/5 + y/4 + c)*29`.
`jpeg-440-odd.ppm` is the libjpeg-turbo RGB decode with fancy upsampling
disabled. Both fixtures are synthetic and use this repository's license.

| Fixture | Layout and dimensions | Bytes | SHA-256 |
| --- | --- | ---: | --- |
| `jpeg-440-odd.jpg` | RGB, Y 1×2 / CbCr 1×1, 37×29 | 1608 | `3cc568755f32c2b6675f9a6763252ba16555b053190514ab7acfaab8c97121c0` |
| `jpeg-440-odd.ppm` | RGB reference, 37×29 | 3232 | `811f4983516f3b3e69f8d81f25623f0bbf4f75a4458fe49c2c14ee63254c9544` |

### JPEG progressive refinement restart

`progressive-refinement-restart-run.jpg` is a synthetic 129×49 RGB8 image encoded with Pillow
12.3.0 at quality 86. Textured columns 4, 11, and 16 use `(47*x + 23*y + x*y) % 256`; every
other source sample is 96. A restart marker follows every seven MCUs, crossing the 17-MCU rows.
The fixture uses this repository's license. SHA-256 `55de23636fa6b725e6ffe667c051d27682e19d51b6962a3ffeecf3a32c8b4f14`.

### JPEG progressive asymmetric sampling

`sampling-thirds-progressive.jpg` was encoded with ImageMagick at quality 86 using
progressive scans from the repository's synthetic `sampling-thirds.jpg`. The 43×35
image uses Y 1×1, Cb 3×1, and Cr 1×3 sampling, exercising asymmetric component
layouts and padded MCU blocks. It uses this repository's license. SHA-256
`5dfabebdb6edd837291c67e5d4c2fa3296ba51234ff18147b25f20491625c460`.

### XWD Filesamples fixture

`filesamples-sample.xwd` is `files/sample.xwd` from the
[image-extension-dataset](https://github.com/Shin-Aska/image-extension-dataset)
at revision `501d37367cceafbeaa0aff739ec29cc1d8c1dd2f`. The dataset is licensed
under the MIT License, copyright © 2025 Richard Orilla. The image is a 640 × 426
X11 XWD TrueColor ZPixmap with a 24-bit RGB raster. SHA-256:
`65acebfb931c524f06573bb2a49ee3cee8e43335970910fd466a7da279b5feda`.

The upstream MIT license is available at
https://github.com/Shin-Aska/image-extension-dataset/blob/501d37367cceafbeaa0aff739ec29cc1d8c1dd2f/LICENSE.

```text
MIT License

Copyright (c) 2025 Richard Orilla

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### ORF FileSamples fixture and reference raster

`filesamples-sample.orf` is `files/sample.orf` from the
[image-extension-dataset](https://github.com/Shin-Aska/image-extension-dataset)
at revision `501d37367cceafbeaa0aff739ec29cc1d8c1dd2f`. The dataset is licensed
under the MIT License, copyright © 2025 Richard Orilla (see the license above).
The 14,127,616-byte fixture has SHA-256
`38ce618311387cd081be3ea74e338043f86a3327082b7b802e239aec8e40c6bf`.

The decoder selects the 160 × 120 JPEG preview at offset 12,896, which is 10,689
bytes through its JPEG EOI marker. That JPEG was extracted from the fixture and
decoded with ImageMagick 7.1.1-43 to an independent 57,600-byte RGB8 raster. The
rows were flipped to match Pixel's bottom-up storage. `filesamples-sample.orf.rgb`
has SHA-256 `c0271f9ee9d53b62247509a933fc6208bbf5fb0c4865ee634f6b99c56f025ea9`.
The test allows a per-channel error up to 32 for JPEG IDCT rounding and caps mean
absolute error at 2. ImageMagick is used only to generate the committed oracle,
not as a runtime dependency.

### TIFF FileSamples-derived multi-strip LZW fixture

`filesamples-sample-multistrip-lzw.tif` is a 320 × 300 crop of
`files/sample.tiff` from the [image-extension-dataset](https://github.com/Shin-Aska/image-extension-dataset)
at revision `501d37367cceafbeaa0aff739ec29cc1d8c1dd2f`. The dataset is licensed
under the MIT License, copyright © 2025 Richard Orilla (see the license above).
The 207,216-byte derivative uses LZW, horizontal Predictor=2 and four strips of
75 rows. The source TIFF SHA-256 is `099732f6173b5e0e3466067d2c914e8e27ffb3f6a349aea2ac5233172ee3b8f4`;
the fixture SHA-256 is `869cd7e9159f8e4526195fa5508b3f563a72b79f6e502ba6b1f51a788f48d10d`.
Its independent ImageMagick/LibTIFF raster is bottom-up RGB8 and has CRC64
`12727689610835356241`. ImageMagick and LibTIFF are used only for fixture and
oracle generation, not as runtime dependencies.

### KTX2 UASTC FlightHelmet crop

`ktx2/uastc-leather-normal.ktx2` and `png/uastc-leather-normal-reference.png` are derived from
the Khronos glTF-Sample-Assets `FlightHelmet` model by Gary Hsu (CC0 1.0), at commit
`e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea`. The KTX2 file holds the 16x16 UASTC blocks at block
column 19, block row 0 of level 0 of
`Models/FlightHelmet/glTF-KTX-BasisU/FlightHelmet_Materials_LeatherPartsMat_Normal.ktx2`: the
64x64 tile with the most distinct UASTC modes. The blocks were Zstandard-decompressed and
compressed again with `Core.Compress.Zstd`, then wrapped by a Python 3 script kept outside the
repository in a one-level KTX2 file with a UASTC data format descriptor. The PNG holds the same
64x64 texels, as 8-bit RGB, of `Models/FlightHelmet/glTF/FlightHelmet_Materials_LeatherPartsMat_Normal.png`,
the source the UASTC texture was encoded from.

| File | SHA-256 |
| --- | --- |
| `ktx2/uastc-leather-normal.ktx2` | `de1b0c28ee08d0e0ef6de3662f297d5b335ce4af394c926dfbd7fcb83108e3f2` |
| `png/uastc-leather-normal-reference.png` | `1b4f5c7fb508f057c4335a1086410153fd7f25b6643338c177a81e6d323af7af` |

### BasisLZ (ETC1S) KTX2 textures

`ktx2/flighthelmet-<material>-basecolor.ktx2` keep the 64x64-and-smaller mip levels of the five
ETC1S base color textures of the Khronos
[FlightHelmet glTF-KTX-BasisU](https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/FlightHelmet/glTF-KTX-BasisU)
sample, for the materials `glassplastic`, `leatherparts`, `lenses`, `metalparts` and
`rubberwood`. The level data and the BasisLZ codebooks are copied byte for byte; only the KTX2
header, the level index and the image descriptors of the dropped levels were rewritten.
`png/flighthelmet-<material>-basecolor.png` are the matching source PNGs of the sample's `glTF`
folder, reduced to 64x64 with a box filter. FlightHelmet is CC0-1.0 (Gary Hsu, 2018).

`ktx2/ktxsoftware-alpha-simple-basislz.ktx2` is `tests/resources/ktx2/alpha_simple_blze.ktx2` of
[KTX-Software](https://github.com/KhronosGroup/KTX-Software), unmodified, and
`png/ktxsoftware-alpha-simple.png` is its source `tests/resources/input/png/alpha_simple.png`.
They are Apache-2.0, Copyright The Khronos Group Inc.

### Fujifilm X-Trans mosaic

`raf/xtrans-lossless.raf` is a synthetic RAF without an embedded JPEG. A separate encoder wrote its
792x12 mosaic of 14 bits with the lossless strip compression of Fujifilm cameras. The sample at
column `x` and row `y` is `(1024 + 7*x + 31*y + ((13*x*x + 97*y) & 63) + s) & 16383`, where `s` is 9000
when the remainder of `x*y` by 211 is 17, and zero otherwise. The file is 14,680 bytes with SHA-256
`6ca433fa1d276b84bade822b8c5844cceb8052ee4eca2da9f30d5812e88b8e28`.
It uses the same license as this repository.

### Apple icon container

`icns/generated-icons.icns` holds procedural icons that a separate Python program wrote: one- and
four-bit icons, eight-bit ones in the system palette, 24-bit planes with and without runs, an ARGB
icon, a PNG written by Pillow and a JPEG 2000 file written by OpenJPEG. The masks are a diamond of
one bit and diagonal ramps of eight. A table of contents and a property list must be skipped. The
file is 36,164 bytes with SHA-256 `ad04fa648a00f16c2edca63871eeda33c1157998fec81f5bc600300e6ad67a40`.
It uses the same license as this repository.

### ICC profiles

A separate Python program wrote these pictures of eight flat patches through Pillow, with profiles that it
made up: sampled and parametric curves, a lut16 table to Lab, a lutAToB transform to XYZ, and gray curves to
XYZ and Lab. The CMYK pictures reuse the press profiles of the Photoshop documents. The expected colors come from
Little CMS through Pillow, with the relative colorimetric intent and without optimized tables. They use the same
license as this repository.

- `tif/icc-cmyk-jpeg.tif` SHA-256
  `051346811d5527e331f045a447b54d2c23c82d82e01654fec5fc683cfbebdc26`
- `tif/icc-cmyk.tif` SHA-256
  `9f734f8136f45058aa9030bfc6a60e067c462ccec2f53a447743688106ae01cc`
- `tif/icc-gray.tif` SHA-256
  `b360bc49a9be79cbeac5eb53a953b1663a09cbcb8f12d713228228f168d0c71c`
- `tif/icc-graylab.tif` SHA-256
  `8dd76d234b963db3c2cbaba096c55b4f6e06d6867d63db43678e2bbf9e94b439`
- `tif/icc-rgb-lut.tif` SHA-256
  `f1c98b927959e044c931d9d003d3a620c7687e93a864915cded5fa9e964cae4b`
- `tif/icc-rgb-param.tif` SHA-256
  `5ca3a70a58542d91c4d48c6888313c8addc5ac090c259ea2c3b7e9397e4e7339`
- `tif/icc-rgb-param4.tif` SHA-256
  `3c31abe2768677cee7308f89c1f02d3d968903cc59716bc0a4e223b5e7a56309`
- `tif/icc-rgb-sampled.tif` SHA-256
  `45ee4d319a5b236e6122451f1bb34ec2fdcc20286dd694ee8ab974bef54789bc`
- `tif/icc-rgb-stages.tif` SHA-256
  `6932807576d4ac9d1e081bc36e3ca53ce84a5dd30cdb13cff84eceaf28ab27fa`
- `jpg/icc-cmyk.jpg` SHA-256
  `c35bd1b023ffa30d0cae4ba86fbe63b5778b66f8faaf54bd20d2e6f6434ebcde`

Four more hold patches of Display P3, or of sRGB, with matrix profiles of the same origin. The two frames of the
animation have their patches in a different order.

- `tif/icc-p3.tif` SHA-256
  `6bb0768cd9075167b7a05b7995b83ceddb2948d5bf5cf4d0fa73fad96023a40b`
- `tif/icc-srgb.tif` SHA-256
  `c1e5068a99ed60e00a0162a63752cbb44060babe5f0827158df7c994314e0ab2`
- `jpg/icc-p3.jpg` SHA-256
  `9c5a59b4fb69b54a53233738ea952eb34a370c0c5403145a9b6fb710860b5c83`
- `webp/icc-p3-animated.webp` SHA-256
  `77ecd99af458cd98cf6261e0b04f1c80b72e161667453749eb0152eae65c730a`

### Windows metafiles

A script wrote these original drawings record by record. `wmf/shapes.wmf` covers a placeable header, pens,
hatch and bitmap brushes, polygons, text, a mask and paint pair, clipping and an inverting raster
operation. `emf/shapes.emf` covers paths, a world transform, a gradient, a clip region, UTF-16 text and
translucent bitmaps. They use the same license as this repository.

- `wmf/shapes.wmf` SHA-256 `060fde4ec0023dc7b67a80597b4f57634854418b9ce6da455280c4a4298e45ae`
- `emf/shapes.emf` SHA-256 `28ace13e2caa98bd62f30fba03996ad3dd0834c7a9bd9a0efe1106461dc2e047`

### Block fonts

A script built these fonts with fontTools. Their letters are plain rectangles, and the height of the
rectangle names the face. `svg/embedded-faces.svg` holds five of them in `@font-face` rules. They use the
same license as this repository.

- `ttf/blocks.ttf` SHA-256 `7aa0aed071d1fcdbe3c65e447457a0297f0ba1b57d9c2b081cb3e8ffd2083e00`
- `svg/embedded-faces.svg` SHA-256
  `d2280c44bb40b9989028f1dad953ed4c00a4ffc4a295eea49ed33309009cb3bd`

### Procedural Photoshop documents

A separate Python program wrote four procedural Photoshop documents. `psd/layers-masks.psd` has layers
with every kind of mask record, checked with psd-tools. The `psd/composite-cmyk-*.psd` files embed small
made-up press profiles, one for each lookup table encoding. Their expected colors come from Little CMS
through Pillow, with the relative colorimetric intent and without optimized tables. They use the same
license as this repository.

- `psd/layers-masks.psd` SHA-256
  `ac5e514a296da6bc4ab91551f95f916dca460e06067d90930977ff2086c0c8e4`
- `psd/composite-cmyk-lut8.psd` SHA-256
  `78b0b1e2b8d281977acc1ca931073883f10256687ed0a5e99887939488e275cb`
- `psd/composite-cmyk-lut16.psd` SHA-256
  `bf5b51b82c2c18203daf91283dd710170e84b642c859b2c274c7db4c0640cd17`
- `psd/composite-cmyk-lutab.psd` SHA-256
  `cceae0a105399e81d5435f63fce4fd036ced0cd8da044059d901e45956052aca`
