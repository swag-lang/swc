# Video test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Real-world fixtures retain their upstream source and license notes here or in the adjacent `*-license.txt` files.


# Video fixture sources and licences

Every decoding test of this module reads a file from this directory. None of them is produced by
this module's own encoders: a codec that only reads back what it wrote proves nothing about the
files people actually have.

The corpus has three origins, and each file states which one it has.

## Written by someone else

| Local file | Origin | What it exercises | Size | SHA-256 |
| --- | --- | --- | --- | --- |
| `cogliati-turning-pages.avi` | [Josh Cogliati](http://jjc.freeshell.org/turning_pages.html), unmodified | A Canon camera recording: 160x120 4:2:2 Motion JPEG, 233 frames, 15 s, restart intervals, frames with no Huffman table of their own, an interleaved PCM audio stream, an `IDIT` chunk in the header list, and a rate stated as `1000000/66666` | 1 798 620 | `1948b50bb9195bdd2007e3362d77f2c5f39df09dc314dc8b7c9d126621581f06` |
| `rav1e-c420jpeg.y4m` | [rav1e `tests/small_input.y4m`](https://github.com/xiph/rav1e/blob/6a8dbbe966744a98090337fc642839234a315fbe/tests/small_input.y4m), unmodified | 64x64 8-bit `C420jpeg`, progressive, 5 frames | 30 807 | `c21278d4d829764b3bb4d1b3285ce660d1b0d0abc19c6f174a6d52ef5b853a70` |
| `xiph-claire-qcif.y4m` | [`claire_qcif-5.994Hz.y4m`](https://media.xiph.org/video/derf/y4m/claire_qcif-5.994Hz.y4m), unmodified | 176x144, 30 frames, no chroma tag so the implicit 4:2:0 default applies, `F6000:1001`, non-square pixel aspect | 1 140 703 | `c60601ce09c8470921d1a217f4f1326c6d40efb08c3cce6c9b71209a42c149c6` |
| `xiph-bus-qcif-15fps.y4m` | [`bus_qcif_15fps.y4m`](https://media.xiph.org/video/derf/y4m/bus_qcif_15fps.y4m), unmodified | 176x144, 75 frames, 5 s, same implicit default, read from its last frame backwards | 2 851 688 | `868fc3446d37d0c6959a48b68906486bd64788b2e795f0e29613cbb1fa73480e` |
| `hevc-ipred-a-docomo-2.bit` | JCT-VC `IPRED_A_docomo_2`, unmodified | Every H.265 intra prediction mode at every transform size, 20 pictures | 335 377 | `db440d8ce43ba3706a42b7c42095464dace247dbc4651d37c9787e5eb4aa3875` |
| `hevc-merge-a-ti-3.bit` | JCT-VC `MERGE_A_TI_3`, unmodified | Merge candidate derivation at every permitted candidate count, 8 pictures | 16 374 | `0a84103e548cf8944851cc33c7826ea5213245fd94517fd1071895740abce749` |
| `hevc-tmvp-a-ms-3.bit` | JCT-VC `TMVP_A_MS_3`, unmodified | Temporal motion vector prediction, which reads motion a reference picture exported, 17 pictures | 17 238 | `33556aa42355ba43575a6e6f1b579420a9217f576fc0ae07ee57fa2750a38d52` |
| `hevc-sao-a-mediatek-4.bit` | JCT-VC `SAO_A_MediaTek_4`, unmodified | Sample adaptive offset with random merge decisions, over intra and predicted pictures, 60 pictures | 52 606 | `88f693ac4aec4dea03cb4bc0cb9d8c98a4023a015905369bb62688064fb58944` |
| `hevc-wpp-a-ericsson-main10-2.bit` | JCT-VC `WPP_A_ericsson_MAIN10_2`, unmodified | Ten-bit samples through wavefront parallel processing, with independent and dependent slice segments, 48 pictures | 67 071 | `3b0d7323bf81d64d3c1443c9cebb8df6a42e0719ed422e64125e03971999b956` |
| `hevc-ipcm-a-nec-3.bit` | JCT-VC `ipcm_A_NEC_3`, unmodified | PCM coding units of 8x8 to 32x32 samples between arithmetic-coded ones, 1 picture | 5 153 | `f345fa066789908f6d2995a9d4fc7cee48a466c705857c75378e1d650feae30b` |
| `hevc-ipcm-b-nec-3.bit` | JCT-VC `ipcm_B_NEC_3`, unmodified | PCM coding units whose stored depth is lower than the picture depth, 1 picture | 5 643 | `cf1a824624d1cc26aca3d12656e30716b039e5edb48e41c3dd1c74538157f428` |
| `hevc-wpp-d-ericsson-main-2.bit` | JCT-VC `WPP_D_ericsson_MAIN_2`, unmodified | Wavefront rows with two slices in each row, 48 pictures | 22 474 | `30eec63f2324aa982fb91bd4c1c551c833c253ba711ee131aa9cc4d322398caf` |
| `hevc-wpp-f-ericsson-main-2.bit` | JCT-VC `WPP_F_ericsson_MAIN_2`, unmodified | Wavefront rows where slices and dependent segments both end mid-row, 48 pictures | 31 461 | `e8566e0e48509592dfaf7d314b7e292f51cede045559e3c32b447a9822a8b949` |
| `hevc-vpsid-a-vidyo-2.bit` | JCT-VC `VPSID_A_VIDYO_2`, unmodified | A video parameter set identifier other than zero, 33 pictures | 22 787 | `d86bb746dadb63bdf561615a1de7860b2336c7616462507453e0fcec3ddf27f3` |
| `hevc-ps-a-vidyo-3.bit` | JCT-VC `PS_A_VIDYO_3`, unmodified | Parameter sets carrying every optional field, 25 pictures | 17 058 | `6ab5194e7d9931e8618661f19f474ebb9f332705debdc7a85da900e22d8f2e13` |
| `hevc-tskip-a-ms-3.bit` | JCT-VC `TSKIP_A_MS_3`, unmodified | Transform-skip blocks, with sign hiding and large coefficients, 17 pictures | 86 128 | `8407a07198b8db84e2fb2aef5c06d2d73f32bd0e4ddf08c5a9455481dcd73141` |
| `hevc-rap-b-bossen-1.bit` | JCT-VC `RAP_B_Bossen_1`, unmodified | Clean random access pictures behind end-of-sequence units, with skipped leading pictures, 80 pictures shown of 90 | 120 616 | `f8718a7b9a58a40845601879a167566fea4a842e4919be63569836974518224a` |
| `hevc-nooutprior-a-qualcomm-1.bit` | JCT-VC `NoOutPrior_A_Qualcomm_1`, unmodified | An IDR picture that discards the pictures not yet shown, 50 pictures | 139 771 | `cd01eedf3929a1ca4d917e933dfa5011ce7a5cc6ea46b23cb78a6e638fa50d2e` |
| `hevc-pps-a-qualcomm-7.bit` | JCT-VC `PPS_A_qualcomm_7`, unmodified | Picture parameter sets that change between pictures, with their own chroma quantizer offsets, 81 pictures | 407 074 | `2382b56a09bc9bff001cc4b1e90826219c17324de944acce5dde490032322128` |
| `hevc-rps-c-ericsson-5.bit` | JCT-VC `RPS_C_ericsson_5`, unmodified | Missing reference pictures, and a picture parameter set sent before its sequence, 40 pictures | 354 259 | `b0aa060407b3ad9a558a1212645a1bf137187f2dce8bf47f312efa1bd19ded6e` |
| `hevc-wpp-high-tp-444-8bit-rext-apple-2.bit` | JCT-VC `WPP_HIGH_TP_444_8BIT_RExt_Apple_2`, unmodified | The 4:4:4 range extensions: cross-component prediction, residual DPCM, persistent Rice adaptation, 3 pictures | 49 108 | `2b7110f868bfb62da8282a0a6300408d7abad70a5a940a6a0ba1fbc69536f870` |
| `hevc-general-16b-400-rext-sony-1-start.bit` | JCT-VC `GENERAL_16b_400_RExt_Sony_1`, first picture | Sixteen-bit monochrome samples in every stage of an intra picture, 1 picture | 76 789 | `cd4b8cc6e528849a7884825dd09247b0aa8b84ba392ce545f5cf3fbdc2c0518d` |
| `hevc-extprec-main-444-16-intra-8bit-rext-sony-1-end.bit` | JCT-VC `EXTPREC_MAIN_444_16_INTRA_8BIT_RExt_Sony_1`, second sequence | Extended precision: coefficients past sixteen bits and their limited binarization, 1 picture | 92 766 | `fce492b3cc19818008d4b694ce0bc301ab3e9113ba0f354137e40290e326b79b` |
| `hevc-wavetiles-rext-sony-2-start.bit` | JCT-VC `WAVETILES_RExt_Sony_2`, first sequence | Sixteen-bit 4:4:4 samples in wavefront rows inside tiles, 1 picture | 119 036 | `9b3293f80257d7be553ce5a8a57383cb90f8bf35ba8d690f4fcecb5a76ffd00d` |
| `hevc-wpp-and-tile-ext-prec-rext-apple-2.bit` | JCT-VC `WPP_AND_TILE_AND_CABAC_EXT_PREC_1_HIGH_TP_444_14BIT_RExt_Apple_2`, unmodified | Extended precision in predicted pictures, with wavefront rows inside tiles, 3 pictures | 49 523 | `be5be06a8dd2c873e8b386b4e4eab2f45713277f1d6f2e6bde5c96e6d7426af4` |
| `hevc-adjust-ipred-angle-a-rext-mitsubishi-1.bit` | JCT-VC `ADJUST_IPRED_ANGLE_A_RExt_Mitsubishi_1`, unmodified | Intra 4:2:2 chroma angle adjustment, ten bits, 3 pictures | 180 029 | `6063fb81c57d8596af226960f17b8dea06eb0661f97d76509ce331fa99e1ba46` |
| `hevc-qmatrix-a-rext-sony-1.bit` | JCT-VC `QMATRIX_A_RExt_Sony_1`, unmodified | Scaling lists over 4:4:4 transforms, 32x32 chroma included, 20 pictures | 236 915 | `74847e07f3298923da0e9b68b1f861930d227bd5ad83a834a8280cf042a7e78f` |
| `hevc-ext-a-ericsson-4.bit` | JCT-VC `EXT_A_ericsson_4`, unmodified | Extension data and flags a decoder has to skip, 3 pictures | 27 554 | `1322c36a7c283f258fed90fc15f6f8dfe40bd621b090716dde9cce5c06f71e05` |
| `hevc-tsuneqbd-a-main10-technicolor-2.bit` | JCT-VC `TSUNEQBD_A_MAIN10_Technicolor_2`, unmodified | Ten-bit luma beside nine-bit chroma, 8 pictures | 209 282 | `a0b12cc3b180a410614931c94a693852c34aa89587a934aa5af9dbaa10cd7dfc` |

`hevc-rap-b-bossen-1.sha256`, 2,560 bytes, SHA-256 `142d87aa9b5b11dd697446fa74db5cb27cec777e22e89a1fad69d0a3b54b3695`, holds one SHA-256 per
picture that FFmpeg 6.1 shows of that stream, over its three planes.

The `hevc-*.bit` files listed above are H.265 conformance bitstreams of the Joint Collaborative Team on
Video Coding, distributed from the JCT-VC bitstream exchange under
`https://www.itu.int/wftp3/av-arch/jctvc-site/bitstream_exchange/draft_conformance/` and published
there for the express purpose of testing decoders against Rec. ITU-T H.265. Each carries the digest
of every picture it decodes to inside the stream, so it is its own reference and no separate
expectation is stored for it. They are redistributed under their name in that
collection, and are used here for exactly what they were published for.
They are unmodified, except that a name ending in `-start` or `-end` holds only the pictures its row states.

`cogliati-turning-pages.avi` is granted to the public domain by its author, on the page linked
above. `rav1e-c420jpeg.y4m` is BSD 2-Clause; see the BSD 2-Clause text below. The two `xiph-`
sequences come from the Xiph.org video test media collection, which states that its sequences
"were available at one time on publicly accessible servers or were given to us explicitly to host
here, and are believed to be freely redistributable".

## Written by ffmpeg

One clip, encoded nine ways by ffmpeg 7.1. Its picture is synthetic and generated for this
repository: three quadrants of fixed colour, which prove a frame was not turned over or
transposed, and a fourth neutral quadrant whose level is `20 + 20 * index`, which identifies the
frame so that a seek landing on the wrong one cannot pass. The `.avi` clips are 64x48 for the
compressed variants and 32x24 for the uncompressed ones; the `.y4m` clips are 32x24.

| Local file | ffmpeg arguments | What it exercises |
| --- | --- | --- |
| `ffmpeg-mjpeg-420.avi` | `-c:v mjpeg -pix_fmt yuvj420p -q:v 3` | Motion JPEG, 10 frames, `MJPG` in both the stream and bitmap headers |
| `ffmpeg-mjpeg-422.avi` | `-c:v mjpeg -pix_fmt yuvj422p -q:v 3` | Two chroma blocks per minimum coded unit, which the Pixel JPEG decoder does not read yet |
| `ffmpeg-mjpeg-444.avi` | `-c:v mjpeg -pix_fmt yuvj444p -q:v 3` | The same, at full chroma resolution |
| `ffmpeg-mjpeg-ntsc.avi` | `-c:v mjpeg -pix_fmt yuvj420p -q:v 3 -r 30000/1001` | A broadcast rate the stream header carries as a ratio |
| `ffmpeg-mjpeg.mp4` | `-i ffmpeg-mjpeg-420.avi -map 0:v:0 -c:v copy -an -movflags +faststart` | ISO-BMFF with `moov` before `mdat`, one chunk holding ten samples, and an `mp4v` entry whose `esds` descriptor names JPEG object type `0x6c` |
| `ffmpeg-rawvideo-bgr24.avi` | `-c:v rawvideo -pix_fmt bgr24` | Uncompressed 24-bit frames, `biCompression` zero, negative bitmap height, `00dc` chunks |
| `ffmpeg-rawvideo-bgra.avi` | `-c:v rawvideo -pix_fmt bgra` | Uncompressed 32-bit frames, whose alpha byte is dropped |
| `ffmpeg-rawvideo-odd.avi` | `-c:v rawvideo -pix_fmt bgr24`, 33x25 | A row of 99 bytes padded to 100, which is the bitmap rule |
| `synthetic-rgb555-padding-bottom-up.avi` | Built in-repository; 5x2, two bottom-up RGB555 frames | BI_RGB 16-bit pixels, DWORD-padded rows, row direction, and frame seeking; no external media |
| `ffmpeg-c422.y4m` | `-pix_fmt yuv422p` | 4:2:2 planes |
| `ffmpeg-c444.y4m` | `-pix_fmt yuv444p` | 4:4:4 planes |
| `ffmpeg-mono.y4m` | `-pix_fmt gray` | Luma alone, with the `XCOLORRANGE=FULL` tag |
| `ffmpeg-ntsc-c420.y4m` | `-pix_fmt yuv420p -r 30000/1001` | 4:2:0 planes at a broadcast rate |

`ffmpeg-mpeg4-motion-4k.avi` contains six synthetic MPEG-4 Part 2 frames at 3840x2160,
including bidirectional frames. FFmpeg 7.1.5 produced it with these arguments:

```sh
ffmpeg -f lavfi -i color=c=gray:size=3840x2160:rate=12 \
  -f lavfi -i color=c=red:size=96x96:rate=12 \
  -filter_complex "[0:v][1:v]overlay=x=100+t*109:y=201+t*57" \
  -frames:v 6 -an -c:v mpeg4 -vtag XVID -g 6 -bf 1 -q:v 4 -threads 1 \
  ffmpeg-mpeg4-motion-4k.avi
```

The luma and chroma probes come from FFmpeg's planar decode of the file.

- Size: 110,536 bytes.
- SHA-256: `5f4bb5cdb27a012a42b1656e596132aa487648601a879b625a316f73464ac0dc`.
- License: same as this repository.


`ffmpeg-h264-annexb.h264` contains twelve synthetic 80×50 pictures at 30000/1001.
The stream has three slices per picture, two IDR groups and reordered B pictures.
FFmpeg 7.1.5 generated it without access unit delimiters.

```sh
ffmpeg -f lavfi -i 'testsrc2=size=80x50:rate=30000/1001' -frames:v 12 -an \
  -c:v libx264 -threads 1 -profile:v high -pix_fmt yuv420p \
  -x264-params 'keyint=6:min-keyint=6:scenecut=0:open-gop=0:bframes=2:b-adapt=0:slices=3:aud=0' \
  source.mp4
ffmpeg -i source.mp4 -map 0:v:0 -an -c:v copy -bsf:v h264_mp4toannexb \
  -f h264 ffmpeg-h264-annexb.h264
```

In `ffmpeg-h264-annexb-no-vui.h264`, the two copies of the SPS have
`vui_parameters_present_flag` cleared, with a new RBSP stop bit and emulation
prevention where needed. The slice bytes are unchanged. FFmpeg 9.1's AVC parser
and decoder read both raw streams to the same 72,000-byte 4:2:0 picture sequence
in display order, recorded as `ffmpeg-h264-annexb.yuv`.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-h264-annexb.h264` | 3,642 | `24cf670e0317288791335e765077b95c86524e5946b4d30f307032f6a6c6ab4f` |
| `ffmpeg-h264-annexb-no-vui.h264` | 3,614 | `afc266478de75e0a101533bb33a1043dfc52c0f354fd753010c8faa4ba54b61e` |
| `ffmpeg-h264-annexb.yuv` | 72,000 | `07c10342ee781be3aca4b55630dfcb228b56a0f3008cc629f70af3e35f045a19` |

`ffmpeg-h264-annexb-renewed-pps.h264` contains 18 synthetic 80×50 pictures at 24 fps.
Use `nullsrc=size=80x50:rate=24,format=yuv420p` and apply `geq` with
`lum=16+mod(5*X+7*Y+11*N+phase,220)`, `cb=16+mod(3*X+9*Y+19*N+phase,224)` and
`cr=16+mod(11*X+5*Y+17*N+phase,224)`. Encode six pictures with phase 0 and `weightp=0`,
then 12 with phase 66 and `weightp=1`. FFmpeg 7.1.5 uses libx264 with `-threads 1`,
`-preset medium` and `-profile:v high`, and parameters
`threads=1:sliced-threads=0:slices=2:open-gop=0:scenecut=0:keyint=6:min-keyint=6:bframes=2:b-adapt=0:b-pyramid=none:weightb=0:repeat-headers=1:aud=1:force-cfr=1:qp=23`.
Concatenate the streams with four-byte start codes and omit the PPS ahead of the third IDR.
The SPS bytes stay identical, and both PPS definitions have ID zero. Only
`weighted_pred_flag` changes. The first GOP ends at byte 6,164 and can be appended again
at the end to restore the original PPS. FFmpeg 9.1 decodes this restoration exactly.
It also decodes the final B picture of the first GOP unchanged when the new PPS precedes it,
since that picture does not use weighted P prediction. The per-picture SHA-256 hashes
cover Y, Cb and Cr in display order. Independent FFmpeg starts at IDR ranks 6 and 12 match
continuous decode when supplied with the effective PPS. These fixtures use the same license as the repository.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-h264-annexb-renewed-pps.h264` | 18,000 | `a2b4350f8631b27cd336ca3718ee799c9993be1d117fe0d9bee8350fa5a80ab0` |
| `ffmpeg-h264-annexb-renewed-pps.sha256` | 576 | `2d059e98211c1a61bd0ead1e4c211f1ccc82a5384c2288db0014d83b6f5aabc9` |

`ffmpeg-h264-annexb-pps-ids.h264` uses the same procedural sources, slice setup,
and closed GOPs, with `sps-id=1` and `weightp=0` throughout. The SPS carries ID 1.
The first GOP uses PPS ID 1. In the twelve following pictures, change the
`pic_parameter_set_id` Exp-Golomb value from `010` to `011` in each PPS and VCL
header, leaving every other RBSP bit intact, then apply emulation prevention.
Omit the repeated PPS at the last IDR, so it inherits PPS 2. FFmpeg 9.1 decodes
all 18 pictures identically to the original x264 streams. The three closed GOPs
use two slices per picture. The first GOP ends at byte 6,168 and its PPS occupies
bytes 35–44, including the start code. Appending this GOP with or without its PPS
restores ID 1 and reproduces the first six planes exactly. Independent FFmpeg
starts at the second and third IDRs reproduce 12 and six exact pictures, with
the PPS for ID 2 supplied for each cut. The per-picture SHA-256 hashes cover
Y, Cb and Cr in display order. These fixtures use the same license as the repository.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-h264-annexb-pps-ids.h264` | 17,907 | `6e21f86d04b934f3ffdf95865e14ff2ad5b098525d3918dc0010e58876f4c028` |
| `ffmpeg-h264-annexb-pps-ids.sha256` | 576 | `e90f2a666c0fd146f1696a4a8306186ef3e235b78bdd3211437716631b47ccdf` |

`ffmpeg-h264-annexb-mmco5-poc2.h264` contains twelve synthetic 80×50 pictures at
24 fps. Each sample is `16 + mod(a*X + b*Y + c*N, m)`, using `(a,b,c,m)`
values `(5,7,11,220)` for Y, `(3,9,19,224)` for Cb and `(11,5,17,224)` for Cr.
X and Y are coordinates on the component's grid and N is the frame number.
FFmpeg 7.1.5 with libx264 `0.164.3108+git31e19f9` encodes the sequence as
`yuv420p` using the Baseline profile and medium preset. Use one encoding thread
and `threads=1:slices=1:ref=1:open-gop=0:scenecut=0:keyint=6:min-keyint=6:bframes=0:weightp=0:repeat-headers=1:aud=1:qp=23`.
The bitstream uses CAVLC and POC type 2. In picture ranks 2, 4 and 9 (zero-based),
set `adaptive_ref_pic_marking_mode_flag` and insert operations `ue(5), ue(0)`.
Set the four-bit `frame_num` fields to `0,1,2,1,2,1` and `0,1,2,3,1,2` in the
first and second GOPs, respectively. Realign the RBSP and apply emulation
prevention, preserving the CAVLC payload bits. The second IDR GOP begins at byte
6,811 with an AUD followed by SPS and PPS. FFmpeg 9.1 with `-xerror -err_detect
explode` decodes all twelve pictures identically before and after the edit, and
decodes the same final six pictures from the independent IDR cut. The per-picture
SHA-256 hashes cover Y, Cb and Cr in display order. These fixtures use the same
license as the repository.

`ffmpeg-h264-annexb-mmco5-poc1.h264` is the same twelve-picture sequence with
both repeated SPS units changed to POC type 1, a one-entry `[+2]` POC cycle and
`delta_pic_order_always_zero_flag`. The PPS, slices, MMCO 5 operations and
picture payloads are unchanged. FFmpeg 7.1.5 decodes all twelve pictures to the
same hashes and decodes the final six from the second IDR cut. The second GOP
starts at byte 6,812. Its displayed ranks remain 0 through 11.

`ffmpeg-h264-annexb-mmco5-poc0.h264` changes the same two SPS units to POC type 0
with five-bit POC LSBs. Both PPS units indicate a bottom-field delta. Insert
LSBs `0,2,6,8,12,14` and `0,2,4,6,8,10` in the two GOPs. The bottom-field
delta is `−2` at rank 2 and zero elsewhere. The three reset operations and
CAVLC payload bits stay unchanged. FFmpeg 9.1 strict decoding confirms the
same twelve hashes and six exact images from the second GOP at byte 6,816.

`ffmpeg-h264-annexb-mmco5-temporal.h264` uses twelve `testsrc2` pictures at
80×50 and 24 fps. FFmpeg 7.1.5 with the same libx264 uses Main profile,
slow preset, `yuv420p` and
`threads=1:slices=1:ref=3:open-gop=0:scenecut=0:keyint=6:min-keyint=6:bframes=2:b-adapt=0:b-pyramid=none:weightp=0:weightb=0:direct=temporal:repeat-headers=1:aud=1:cabac=0:qp=23`.
In the last decoded B slice of the first GOP, make the slice a reference,
change its five-bit POC LSB from 8 to 12 and add MMCO 5 before `slice_qp_delta`.
Signal list modifications to preserve L0 `[P frame_num 1, IDR]` and L1
`[P frame_num 2]` after the POC change. The CAVLC payload bits stay unchanged.
The B picture becomes display rank 5. FFmpeg 9.1 strict and JM 19.0 with
concealment disabled agree on all twelve picture hashes. A start at the
second GOP (byte 2,543) gives the final six hashes in FFmpeg.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-h264-annexb-mmco5-poc2.h264` | 13,077 | `35260db91183c59e1ed88bdf679e8fd0cbe42648feea514e189d09c3699209f1` |
| `ffmpeg-h264-annexb-mmco5-poc2.sha256` | 384 | `a63e70016dbf7b46e98e0c4ebf5ada723e58a222cb9869acaf4445b23afca616` |
| `ffmpeg-h264-annexb-mmco5-poc1.h264` | 13,079 | `191071e0c0820016fde33c65d6f9ead735f80c38c9c2650c4b3b53b493652e1d` |
| `ffmpeg-h264-annexb-mmco5-poc0.h264` | 13,087 | `e59d173c6aad9f161aa2baab8ad3941e50831110e18a491159f90330de23453c` |
| `ffmpeg-h264-annexb-mmco5-temporal.h264` | 4,409 | `aabede62c32fca7bf3b9bab5ceb91c6b09794632b5f3905e1a240af95d1be510` |
| `ffmpeg-h264-annexb-mmco5-temporal.sha256` | 384 | `1f6e0c1a75641e430eda82d32f0acf226c4e2c6d94608711c9b91bab04c2b8a6` |

### H.264 transform bypass

The transform-bypass streams are generated from `h264-transform-bypass.nv12`, a synthetic
50×34, eight-bit 4:2:0 sequence with ten pictures. For picture `index`, the horizontal shift
`phase` is `[0, 0, 1, 2, 4, 5, 5, 7, 9, 8][index]`. Generate each component on its own
sample grid with `column = x + phase` and `shift = component * 11` for Y, Cb, and Cr in that
order. The cases of `(column // 16 + y // 16) % 3` choose `value` as follows.

- 0 uses `2 * column + 40 + shift`.
- 1 uses `3 * y + 34 + shift`.
- 2 uses `12 * (column // 3) + 17 * (y // 5) + phase + shift`.

The stored sample is `16 + value % 220`. Write the luma of each frame first, then its interleaved
Cb and Cr. FFmpeg 7.1.5 with libx264 makes two IDR groups and eight P pictures. For the CAVLC
version, set `cabac=0` and name the output `ffmpeg-h264-bypass-cavlc.h264`.

```sh
ffmpeg -v error -f rawvideo -pix_fmt nv12 -s 50x34 -r 25 -i h264-transform-bypass.nv12 \
  -c:v libx264 -profile:v high444 -preset medium -qp 0 -pix_fmt yuv420p -threads:v 1 \
  -x264-params cabac=1:keyint=5:min-keyint=5:scenecut=0:bframes=0:8x8dct=1 \
  -fflags +bitexact -f h264 ffmpeg-h264-bypass-cabac.h264
ffmpeg -v error -f h264 -framerate 25 -i ffmpeg-h264-bypass-cabac.h264 \
  -c:v copy -movflags +faststart ffmpeg-h264-bypass-cabac.mp4
```

The source and all coded variants use the repository license. The decoded YUV420p matches
all 25,500 input samples, with SHA-256
`98b961bbe27e78b56fb4c9bc13bcdc3371e02f93c4663d7bf620a63aa10dca78` using FFmpeg 9.1
on MP4 or FFmpeg 7.1.5 on raw Annex B.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `h264-transform-bypass.nv12` | 25,500 | `f03f71ac969a1a9a1705c1285b514012a66fbd165a2075fcde563525a65bb92d` |
| `ffmpeg-h264-bypass-cabac.h264` | 6,091 | `a700ccd7d28bd13f899f7336d2545f0e2090945bad3baf85841ad1ab6ab880c7` |
| `ffmpeg-h264-bypass-cabac.mp4` | 6,977 | `92b56f4d378208eabcccdd794cb59adfee1db51a0d0194ba505c07be5ae6f261` |
| `ffmpeg-h264-bypass-cavlc.h264` | 7,104 | `322a8e876f0fb273e6fd8bbb4d3c62e380b8aaaa077895cc682c5e04fcd30d5f` |

### H.264 transform bypass with other chroma layouts

FFmpeg 7.1.5 with libx264 encodes eight progressive pictures per layout. Monochrome
and 4:4:4 are 53 × 37. The 4:2:2 sequence is 54 × 37. The generator writes one
byte per sample, plane by plane within each picture, in Y, Cb and Cr order.

For successive pictures use `phase = [0, 0, 1, 3, 5, 5, 7, 9]`. On each plane's
grid set `column = x + phase` and use `(column // 16 + y // 16 + plane) % 4`
to select `value` from the following expressions.

- `2 * column`
- `3 * y`
- `13 * (column // 4) + 17 * (y // 5) + phase`
- `8 * (column // 8) - 5 * (y // 4)`

Store `16 + (value + 108 + plane * 29) % 220`. Number Y, Cb and Cr from zero.
Apply the formula only to Y for monochrome. The 4:2:2 chroma planes are 27 × 37.

For each layout use `gray` for 400, `yuv422p` for 422 and `yuv444p` for 444.
Encode the Annex B fixture with `cabac=1` and the MP4 fixture with `cabac=0`.
The commands use the corresponding `size`, `format`, `cabac` and output `stem`.

```sh
ffmpeg -v error -f rawvideo -pix_fmt "$format" -s "$size" -r 25 -i source.yuv \
  -c:v libx264 -profile:v high444 -preset medium -qp 0 -pix_fmt "$format" -threads:v 1 \
  -x264-params "cabac=$cabac:keyint=4:min-keyint=4:scenecut=0:bframes=0:8x8dct=1" \
  -fflags +bitexact -f h264 "$stem.h264"
ffmpeg -v error -f h264 -framerate 25 -i "$stem.h264" -c:v copy -movflags +faststart "$stem.mp4"
```

The synthetic source and encoded fixtures use the repository license. Native
FFmpeg 9.1 reproduces the source bytes in both containers. The source-plane
SHA-256 digests are listed here in layout order.

| Layout | Bytes | SHA-256 |
| --- | ---: | --- |
| Monochrome | 15,688 | `9b3f1e5b8847a503019167616c7e6d84fdf3c644d65a60fbfd33b042dcac17bf` |
| 4:2:2 | 31,968 | `f1f8041cab1f0ee220d4622915a928e3fdd60842580c514dc240335a49751f43` |
| 4:4:4 | 47,064 | `4ef01c0a3b4bbd8b7f0b49afffc92127f3f5fb76c4be35c8ff45580d6b04e309` |

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-h264-bypass-400-cabac.h264` | 2,768 | `df33f99637083c7685d7e25b0bf0abd144d8f585f396111f51f10e9401399520` |
| `ffmpeg-h264-bypass-400-cavlc.mp4` | 4,334 | `7f0a7df7332e79dd75aad911cea5f40a438edc5dc73e3797dc09f63bbb15e276` |
| `ffmpeg-h264-bypass-422-cabac.h264` | 8,926 | `f41561f28cb3a052ac7468fca6f768e7984397f2dd5d83946ed2840372ff3cd3` |
| `ffmpeg-h264-bypass-422-cavlc.mp4` | 12,231 | `f01e95e67e736a7dceb72e27d7332317fe171af96bcd364e9b1b0cfb9486e1cb` |
| `ffmpeg-h264-bypass-444-cabac.h264` | 8,595 | `93da9389559e9c4592d6933b4ecb2236923591b6cb809295beba09d7b054f262` |
| `ffmpeg-h264-bypass-444-cavlc.mp4` | 11,721 | `57fbdf7ef9758615ddf7b169e62ca947277123ae4924aa682a438f93ffa2f102` |


The fixture and reference use the same license as this repository.

## H.264 separate colour planes

The fixture `jm19-separate-planes-idr-cavlc.h264` and its `goldens/jm19-separate-planes-idr-cavlc.yuv`
reference use only procedurally generated samples. No third-party footage is used. JM 19.0
encodes four 48×32 progressive 8-bit 4:4:4 pictures at 25 fps using High 4:4:4 Predictive,
`SeparateColourPlane=1`, CAVLC, luma QP 28, one IDR per picture and one slice per plane.
JM 19.0 reconstructs all 18,432 samples identically in its encoder and decoder.

The fixture `jm19-separate-planes-idr-p-cavlc.h264` and its `goldens/jm19-separate-planes-idr-p-cavlc.yuv`
reference use the same procedural source formula and only generated samples. JM 19.0 encodes
four 48×32 progressive 8-bit 4:4:4 pictures at 25 fps using High 4:4:4 Predictive,
`SeparateColourPlane=1`, CAVLC, one reference picture, QP 28, one IDR followed by three P
pictures, and one slice per plane per picture. `HMEEnable=0` and `EPZSUseHMEPredictors=0`
avoid the small-frame HME crash in this encoder. JM `ldecod` reproduces all 18,432 reference
samples exactly. The source mirror is pinned to GitHub commit
`465438ab744787403f00b27c6d17e41b9a749ceb` (`cyining/JM`, import of JM 19.0, 2015-06-19).
The official HHI JM 19.0 tag points to `ef2362d1`; that GitLab remote was unavailable during
fixture generation. The stream is 3,367 bytes (SHA-256
`3387f4448d797ef9b6150a73a7021d2763f90825b8fb9c853a35c3a9e453bd51`) and the YUV reference is
18,432 bytes (SHA-256 `ee767c04efe8c86187e8f2e2200cf7c906a22483bc50aca3e481b592574c7dc9`).

The fixture `jm19-separate-planes-idr-p-multislice-cavlc.h264` and its
`goldens/jm19-separate-planes-idr-p-multislice-cavlc.yuv` reference use the same procedural source formula. JM 19.0
encodes four 48×32 progressive 8-bit 4:4:4 pictures at 25 fps using High 4:4:4
Predictive, `SeparateColourPlane=1`, CAVLC, one reference picture, QP 28, one IDR followed by
three P pictures, and two full-coverage slices per plane per picture. `SliceMode=1` and
`SliceArgument=3` split each six-macroblock plane into slices starting at macroblocks 0 and 3.
`HMEEnable=0` and `EPZSUseHMEPredictors=0` avoid the small-frame HME crash in this encoder. JM
`ldecod` reproduces all 18,432 reference samples exactly. The source mirror is pinned to GitHub
commit `465438ab744787403f00b27c6d17e41b9a749ceb` (`cyining/JM`, import of JM 19.0, 2015-06-19).
The stream is 3,537 bytes (SHA-256
`24e53566e4022a4a864542e7bc73a4cbc3093b94aa72c3d4433a71fbe0e2c20b`) and the YUV reference is
18,432 bytes (SHA-256 `c350db37d44552f74ed5220f5704f5fcf83756b650d92579eb99e5e717e221a1`).

The fixture `jm19-separate-planes-idr-p-multislice-cabac.h264` and its
`goldens/jm19-separate-planes-idr-p-multislice-cabac.yuv` reference use the same procedural source formula. JM 19.0
encodes four 48×32 progressive 8-bit 4:4:4 pictures at 25 fps using High 4:4:4
Predictive, `SeparateColourPlane=1`, CABAC, one reference picture, QP 28, one IDR followed by
three P pictures, and two full-coverage slices per plane per picture. `SliceMode=1` and
`SliceArgument=3` split each six-macroblock plane into slices starting at macroblocks 0 and 3.
`HMEEnable=0` and `EPZSUseHMEPredictors=0` avoid the small-frame HME crash in this encoder. JM
`ldecod` reproduces all 18,432 reference samples exactly. The source mirror is pinned to GitHub
commit `465438ab744787403f00b27c6d17e41b9a749ceb` (`cyining/JM`, import of JM 19.0, 2015-06-19).
The stream is 3,336 bytes (SHA-256
`85170b958d56289b3651c4788a41f32dcacd9dfdfe2796fc11f685d56f965eae`) and the YUV reference is
18,432 bytes (SHA-256 `633451f56156b2ea98dde39745cece1de64c151185fbcd91ca9919cf08f8b0fa`).

The fixture `jm19-separate-planes-idr-p-cabac.h264` and its
`goldens/jm19-separate-planes-idr-p-cabac.yuv` reference use the same procedural source formula.
JM 19.0 encodes four 48×32 progressive 8-bit 4:4:4 pictures at 25 fps using High 4:4:4
Predictive, `SeparateColourPlane=1`, CABAC, one reference picture, QP 28, one IDR followed by
three P pictures, and one slice per plane per picture. `HMEEnable=0` and
`EPZSUseHMEPredictors=0` avoid the small-frame HME crash in this encoder. JM `ldecod` reproduces
all 18,432 reference samples exactly. The source mirror is pinned to GitHub commit
`465438ab744787403f00b27c6d17e41b9a749ceb` (`cyining/JM`, import of JM 19.0, 2015-06-19).
The stream is 3,041 bytes (SHA-256
`cab6d14394c47dfc04906f7ecc307758ab8d228de40ff84ce680013c9ae7941c`) and the YUV reference is
18,432 bytes (SHA-256 `e5def8b50f9ef78239792759cf53554b5d4cf71b1cb9ee486f70497f3ebf3755`).

For each frame `f`, plane `p` and sample `(x,y)`, form a byte from `22 + 15*p + t + 34*b + s`.
`t = (x*(p+1) + y*(4-p) + 13*f) % 70`. `b` is the low bit of `((x+2*f)//8) XOR ((y-f)//6)`
with floor division. `s` is 36 for `6+3*f <= x < 20+3*f` and `7 <= y < 22`, otherwise zero.
Write the samples in frame, plane, row and column order. Use the resulting planar 8-bit YUV as
JM input, with `ProfileIDC=244`, `LevelIDC=30`, `YUVFormat=3`, `SymbolMode=0`, `SliceMode=0`,
`NumberBFrames=0`, `HierarchicalCoding=0`, `NumberReferenceFrames=1`, `IntraPeriod=1`,
`IDRPeriod=1`, `AdaptiveIntraPeriod=0`, `AdaptiveIDRPeriod=0`, `GenerateMultiplePPS=0`, `QPISlice=28` and `OutFileMode=0`.
Decode with JM `ldecod`, with `FileFormat=0` and `ConcealMode=0`.

The H.264 SHA-256 is `c7137dfda42338959642784e04fdfc32cc96905cbe1e823813775f30206d5263`.
The planar SHA-256 is `a00b6806e75b18d773dc8db477a929d4a11e09ebd2767fabed48cf7f15275bf1`.
[JM reference software](https://iphome.hhi.de/suehring/tml/)

## H.264 High monochrome

`x264-high-gray-cabac` and `x264-high-gray-cavlc` use a procedural monochrome
51×35 source of eight progressive 8-bit pictures at 25 frames per second. The
CABAC stream has full-range luma, weighted P prediction and four B pictures.
The CAVLC stream has studio-range luma. Both contain two IDR pictures and two
slices per picture. MP4 and Annex B are remuxes of the same access units.

For frame `f` and pixel `(x,y)`, let `m = x + 2*f`. In row order, write a byte
`16 + texture + square + 9*f` where `texture = ((3*m XOR 5*y) + 31*((m//9) XOR (y//7))) % 75`.
`square` is 64 when `7 <= m%35 < 21` and `7 <= y < 25`, and zero otherwise.
FFmpeg 7.1.5 with libx264 consumes the bytes as `gray` at 51×35 and 25 fps.
Encode as High at CRF 20, preset medium, `threads=1:slices=2:ref=2:keyint=4:min-keyint=4:scenecut=0:aud=1`.
Append `cabac=1:bframes=2:b-adapt=0:weightp=2:weightb=1` for CABAC or
`cabac=0:bframes=0:weightp=0` for CAVLC. Encode with `-color_range pc` in both
cases. Change the CAVLC range flag to zero using
`-c copy -bsf:v h264_metadata=video_full_range_flag=0`. Remux each MP4 using
`-c copy -bsf:v h264_mp4toannexb -f h264` to produce the Annex B version.

FFmpeg 9.1 decodes both containers into the same planar bytes. Each reference
in `goldens/` stores 51×35 luma samples and two neutral 26×18 chroma planes
per displayed picture. The fixtures and references use the same license as
this repository.

| Local file | Bytes | SHA-256 |
| --- | ---: | --- |
| `x264-high-gray-cabac.h264` | 2,863 | `5d3b4fd7375b3513934942e48faeef51b9147e182cb7b9b5e8d5c8e6afad2212` |
| `x264-high-gray-cabac.mp4` | 3,744 | `7d359c0ad3a3602bbbc60f66ecc16a32e85fd4033a88413ed7a00a5f626df007` |
| `x264-high-gray-cavlc.h264` | 3,294 | `e6eb644c531b42a71d89aab9a703da4e84e0231c0876a03a57102d5ee49fb63a` |
| `x264-high-gray-cavlc.mp4` | 4,112 | `17dcc16b4870262e3ce8f895f8e1c949cff84c124c9a015e6260ca5279654a88` |
| `goldens/x264-high-gray-cabac.yuv` | 21,768 | `fe21f39b91411ca49342f530f7f44f3c7419149ca16974aef71d1780b7461163` |
| `goldens/x264-high-gray-cavlc.yuv` | 21,768 | `2f18ddec469b306f415e484845fb08ef8f7589626b3f3e71f1ef3b9f52b4f41a` |

### AV1 monochrome still in AVIF

`generated-avif-libaom-monochrome-palette.avif` is a synthetic 64x64 image.
The source is generated by Python using `random.Random(420261202)` and
one `randrange(colors)` per sample. For each of these `(width, height,
colors)` cases, consume `width * height` values from the same generator:
`(1,1,1), (1,17,2), (7,65,3), (8,8,2), (8,9,4), (9,8,5), (15,23,6),
(17,15,7), (63,64,8), (64,63,3), (64,64,8)`. Save only the last case,
mapping each value to `value * 255 // 7` and storing rows top-down.

FFmpeg 7.1.5 with libaom 3.12.1 encoded the raw samples with:

```sh
ffmpeg -v error -threads 1 -f rawvideo -video_size 64x64 -pixel_format gray \
    -i source.gray -frames:v 1 -threads 1 -c:v libaom-av1 -cpu-used 6 \
    -still-picture 1 \
    -aom-params 'lossless=1:tune-content=screen:min-partition-size=8:max-partition-size=8:enable-filter-intra=0:enable-intra-edge-filter=0:cdf-update-mode=0:enable-intrabc=0' \
    -color_range pc -color_trc iec61966-2-1 -colorspace bt709 -color_primaries bt709 \
    generated-avif-libaom-monochrome-palette.avif
```

The fixture is 2,231 bytes with SHA-256
`29d3d7f148c236c4248a7c61dcf8051a925a449d40eaa9382f8cb382a2a19826`.
The luma bytes decode exactly to the source with dav1d and libaom. Their
CRC32 in Pixel's bottom-up storage order is `1c0bc27d`.
The fixture uses the same license as this repository.

### Display P3 by code points

`generated-heic-p3-nclx.heic` and `generated-avif-p3-nclx.avif` hold the same row of eight flat 16×16 patches,
whose Display P3 colors only their `nclx` property declares. Pillow with pillow-heif and x265 wrote the lossless 4:4:4 HEIC
picture, and FFmpeg with libaom the AVIF one. The expected sRGB values come from Little CMS with an equivalent
matrix profile. They use the same license as this repository.

- `generated-heic-p3-nclx.heic`: 3,457 bytes, SHA-256 `519168ae7d65ae158b258adefdc5436553adb2205e9f0c1f4065f2e7d2b5573c`.
- `generated-avif-p3-nclx.avif`: 390 bytes, SHA-256 `ac971009954433dbe05ce033bd74aae6fc94c1b4a5d418f88817a9f00fa8f44c`.

### AV1 RGB still in AVIF

`generated-avif-libaom-rgb-identity-palette.avif` is a synthetic 64×64 RGB
image. For each pixel, consume `i = rng.randrange(8)` and `j = rng.randrange(8)`
from Python `random.Random((64 << 24) + (64 << 8) + 8)`. Its red, green, and
blue values are `43 + i * 165 // 7`, `13 + j * 218 // 7`, and
`13 + i * 221 // 7`. Write the planes in G, B, R order with rows top-down.

FFmpeg 7.1.5 with libaom 3.12.1 encoded the raw channels with:

```sh
ffmpeg -v error -threads 1 -f rawvideo -video_size 64x64 -pixel_format gbrp \
    -i source.gbr -frames:v 1 -threads 1 -c:v libaom-av1 -profile:v high \
    -cpu-used 6 -still-picture 1 \
    -aom-params 'lossless=1:tune-content=screen:min-partition-size=8:max-partition-size=8:enable-filter-intra=0:enable-intra-edge-filter=0:cdf-update-mode=0:enable-intrabc=0:sb-size=64' \
    -color_range pc -color_trc iec61966-2-1 -colorspace rgb -color_primaries bt709 \
    generated-avif-libaom-rgb-identity-palette.avif
```

The fixture is 4,631 bytes with SHA-256
`e3e317fcbb4095f87b3077c4563cf2ad10c5d12613e3d95c778559093d14d232`.
The RGB bytes decode exactly to the source with dav1d and libaom. Their
CRC32 in Pixel's packed bottom-up order is `167a8657`. The fixture uses
this repository's license.

`generated-avif-libaom-rgb-adaptive-palette.avif` uses the same source and
command with `cdf-update-mode=1`. It has 4,043 bytes and SHA-256
`cbf702dff8d447c31e16185f91187830a1b75f32d6490be1c7031df6711a6e50`.
The decoded RGB pixels and the fixture license are the same.

`generated-avif-libaom-gray10-adaptive.avif` is a synthetic 64×64
monochrome image. Index the code values `[0, 5, 129, 251, 1023]` with
`numpy.random.default_rng(42).integers(5, size=(64, 64))` and write the
selected words in little-endian, top-down row order. FFmpeg 7.1.5 with
libaom 3.12.1 encoded it with the lossless screen command above, using
`-pixel_format gray10le -color_range pc` for the raw input,
`-profile:v main`, `-colorspace bt709` and `cdf-update-mode=1`.

The AVIF is 1,585 bytes with SHA-256
`8255ff02c7703a31e5a797a6b601718dc37ff37e5567d893c30c70f72b76334b`.
Its 10-bit luma is exact in dav1d and libaom. Its normalized 16-bit
little-endian Pixel buffer has CRC32 `ef878343`. The fixture
uses the same license as this repository.

`generated-avif-libaom-gray12-adaptive.avif` uses the same dimensions, generator,
and encoding settings as the 10-bit fixture. Its input code values are
`[0, 13, 257, 1027, 4095]`, with `-pixel_format gray12le` and
`-profile:v professional`. The AVIF contains 1,582 bytes and has SHA-256
`c9606d56824b339a6351acdf544a47b58a071e347b0f14d65f4ced6ff7456018`. It decodes to the original 12-bit
luma in dav1d and libaom. Its normalized 16-bit little-endian Pixel buffer
has CRC32 `7a1706f1`. The fixture uses this repository's license.

### AV1 transform-coded stills in AVIF

Seven stills of a synthetic picture of waves, a checkered pattern and a disc. Pillow 13.0.0 encoded
its files with libavif 1.4.2 and libaom at `speed=3` with one thread.

| Local file | Content and encoder | Bytes | SHA-256 |
| --- | --- | --- | --- |
| `avif-libaom-lossless-rgb.avif` | 80×48 RGB with the identity matrix. FFmpeg 6.1.1, `-pix_fmt gbrp -c:v libaom-av1 -still-picture 1 -cpu-used 2 -aom-params lossless=1 -colorspace rgb -color_range pc` | 4,431 | `2fdbd9301a4555a0a8c3e4f7292bea080015983a9f0c5bf97fcfea422f3914ef` |
| `avif-libaom-444-photo.avif` | 200×150 YUV 4:4:4 in the High profile. Pillow, `quality=70, subsampling="4:4:4"` | 6,284 | `afbd3fd11ddfa37e829ca3e3a99716a665269013cd9ca22109251318ba857794` |
| `avif-libaom-420-odd.avif` | 131×77 YUV 4:2:0. Pillow, `quality=60, subsampling="4:2:0"` | 1,910 | `ad2fb6391034495cf9689bf0e6ddd2c5dbcb4faca861c1028ae2e522c8630368` |
| `avif-libaom-transposed.avif` | 96×48 YUV 4:2:0 with EXIF orientation 7, which libavif writes as rotation and mirror properties. Pillow, `quality=60, subsampling="4:2:0"` | 1,083 | `bca08f58db93c569f94c457f1045c30fa0b0da6af6022e721ec380bb3f7ad89f` |
| `avif-libaom-alpha.avif` | 96×64 YUV 4:2:2 with a monochrome alpha item. Pillow, `quality=75, subsampling="4:2:2"` | 2,134 | `f3672796e1b8615f5ffe01b03d1fc601c6194782c969b6231e0c3e0665465a26` |
| `avif-libaom-422-10bit.avif` | 160×120 ten-bit YUV 4:2:2 in the Professional profile, limited range, BT.709. FFmpeg 6.1.1, `-vf format=yuv422p10le -c:v libaom-av1 -still-picture 1 -cpu-used 2 -crf 28` | 2,247 | `c8db0f3d2aa198e16d8f568e76abdb2cb5d47b1074668680e14cc8ab67c7834e` |
| `avif-aomenc-grid.avif` | 116×100 grid of four 64×64 items from `aomenc --obu --passes=1 --end-usage=q --cq-level=20 --cpu-used=2 --limit=1`, laid out by a small deterministic box writer | 3,068 | `ebefb8626d0caf86f53e0dc369fd10c46ce4daa8bb2c49fd708f1890b0b351d2` |

`stills.swg` compares six of them with the PNG of the same name in `fixtures/png`, the upright
picture libavif 1.4.2 returns, or 1.0.4 for the one of odd sizes. That one and the ten-bit one are
compared with the planes dav1d 1.4.1 decodes too, in `fixtures/yuv`; ten-bit samples are rounded to
eight.

| Reference | Bytes | SHA-256 |
| --- | --- | --- |
| `avif-libaom-lossless-rgb.png` | 3,737 | `6ae78e2e57f36008ee322c510e57f1e80dc810da3f1ef587f0a48166c8df4400` |
| `avif-libaom-444-photo.png` | 41,583 | `4e3fe28b12dac1cd42510fbdba14f4cda4e7a7769a0ac6f6cd9ed5c0e81b1ac9` |
| `avif-libaom-420-odd.png` | 15,515 | `8a586cd5aa6f7fe8a262957492a176a45b9cca12f4287e298a0b5a41ac4a7ef9` |
| `avif-libaom-420-odd.yuv` | 15,235 | `15259cbfcc0d868bc98fae2dafd469941b155131d139242d05ff64e8be37d126` |
| `avif-libaom-transposed.png` | 7,481 | `784527174e038a79e51df85240416b1e89ad7276d42b1a1df32ef122fe8cee49` |
| `avif-libaom-alpha.png` | 11,921 | `70622e7f7b89a87ffe72532b15b5432415f83c0eeda0caa2fb9e631c4f2e2ef3` |
| `avif-libaom-422-10bit.yuv` | 38,400 | `90eea99d382a319a284243f49045e7c99d2fcd9588d781f9e05ceeba4ed22182` |
| `avif-aomenc-grid.png` | 15,008 | `be9118e230a8c5e1efe6f50d7ba146072edb5d1713fc88b759bba128b5c3b654` |

The files are covered by this repository's licence.

### AV1 image sequences in AVIF

| Local file | Content and encoder | Bytes | SHA-256 |
| --- | --- | --- | --- |
| `avif-libaom-sequence.avifs` | Five 66×42 pictures of moving ramps, YUV 4:2:0 with an alpha track, shown for 100, 40, 250, 100 and 30 ms. Pillow 13.0.0 with libavif 1.4.2, `quality=80, max_threads=1` | 2,542 | `d4a53523811affadc7ed144667c24c1e333e26eead6d72a9f40766cf3b34a205` |
| `avif-libaom-sequence-pq.avif` | Four 56×24 pictures of the color bars of FFmpeg, ten-bit YUV 4:4:4 with the PQ transfer and the BT.2020 primaries, played twice. FFmpeg 6.1.1, `-c:v libaom-av1 -cpu-used 4 -threads 1 -crf 10 -loop 2` | 1,675 | `71af5164aa8289a08ce8c8e8758af6bfa6a861fe95a3691d8b05edfc0665bac0` |
| `avif-libaom-sequence-studio-alpha.avif` | Three 64×32 test pictures with a horizontal alpha ramp of limited range, from 16 to 235. FFmpeg 6.1.1, `-pix_fmt:0 yuv420p -pix_fmt:1 gray -color_range tv -c:v libaom-av1 -cpu-used 4 -threads 1 -crf 10` | 2,443 | `15b9baf4f474b0d9a6d7928da47aa238020b3fbad9b7e03f76ac5c9c71ffe16b` |
| `avif-libaom-sequence.png` | The five pictures libavif 1.4.2 returns for the first file, one below the other | 10,718 | `f0031486bac6ef47b5b241183fee9fb016edf481a20167162a409e9015bbaf31` |

The files are covered by this repository's licence.

## Written by ffmpeg, then edited

`edited-two-pcm-record-group.avi` uses two frames of synthetic grey video and two synthetic tones.
FFmpeg 7.1.5 produced the source with these arguments:

```sh
ffmpeg -f lavfi -i color=c=gray:size=8x8:rate=10:duration=0.2 \
  -f lavfi -i sine=frequency=400:sample_rate=8000:duration=0.2 \
  -f lavfi -i sine=frequency=1000:sample_rate=16000:duration=0.2 \
  -map 0:v -map 1:a -map 2:a -c:v rawvideo -pix_fmt bgr24 \
  -c:a pcm_s16le -threads 1 two-pcm.avi
```

The chunks in `movi` were wrapped in a single `LIST rec ` group. The optional `idx1` table
was removed, its main-header flag cleared, and the RIFF and movie-list sizes updated. Each track
is checked against the PCM bytes FFmpeg reads from the grouped file.

- Size: 24,270 bytes.
- SHA-256: `06ae0b09fc689c71eee6139e94bf4a0b8f24c049daa0a9557bd4b50b01bab3cf`.
- License: same as this repository.


`ffmpeg-h264-baseline.packets` extracts the AVC decoder configuration and the first three
length-prefixed access units of `ffmpeg-h264-baseline.mp4` with `ffprobe -show_data`. Each item
is preceded by its 32-bit big-endian byte length. It exercises packet submission to the
fragmented MP4 writer without making a test depend on `ffprobe`.

- SHA-256: `b3e87542fd01f592ddd70e3345e24263e777eee7e986a6ab9ed034f2b0a8d3d0`.
- License: same as `ffmpeg-h264-baseline.mp4`.

`ffmpeg-h264-mp3.mp4` combines the H.264 video of `ffmpeg-h264-baseline.mp4` with the synthetic
mono 48 kHz Layer III stream in std/audio's `mp3-mono-48000.mp3`, using FFmpeg 7.1.5 with
`-map 0:v:0 -map 1:a:0 -c copy -shortest -movflags +faststart`. Both streams are copied without
re-encoding. `mp3-mono-48000.pcm` is the FFmpeg decode of the multiplexed
track as signed 16-bit little-endian PCM, also copied into the Audio test data.

- `ffmpeg-h264-mp3.mp4`: 5,797 bytes, SHA-256:
  `2813c5c7486ab14df9006f70684ab76b72545877922b52e9fed6f5229543158e`.
- `mp3-mono-48000.pcm`: 32,256 bytes, SHA-256:
  `deff7b2483049b80e4eba31d5ad4fe49375351c04d211e991d75f9416c73d364`.
- License: same as this repository and the std/audio MP3 fixture.

`ffmpeg-mjpeg-mp3.avi` remuxes the synthetic pictures from `ffmpeg-mjpeg-420.avi` and all
14 Layer III packets from `ffmpeg-h264-mp3.mp4` with PyAV 17.1.0 and libavformat 62.12.101.
Neither stream is re-encoded. The source fixtures and their licences are described above.

`ffmpeg-h264-ac3.mp4` combines `ffmpeg-h264-baseline.mp4` with std/audio's synthetic 5.1 AC-3
stream, `ac3-5.1-48000.ac3`, using FFmpeg 7.1.5 with
`-map 0:v:0 -map 1:a:0 -c copy -shortest -movflags +faststart`. Both streams are copied without
re-encoding. `ffmpeg-h264-ac3.pcm` is the multiplexed audio decoded by FFmpeg as signed 16-bit
little-endian PCM.

- `ffmpeg-h264-ac3.mp4`: 27,787 bytes, SHA-256:
  `72a6f64cca5af4dfa7127700180d91b1f98db9d6959d74a38bdf5c30dd563754`.
- `ffmpeg-h264-ac3.pcm`: 294,912 bytes, SHA-256:
  `4da797a01c01ec38e92fef33a285ec0fb942e84cc909381307f01a62d4ec998a`.
- License: same as this repository and the std/audio AC-3 fixture.

`glint-aac-lc-stereo.packets` holds the first three AAC-LC access units of
`std/audio`'s `aac-lc-stereo-44100.aac` fixture, with ADTS headers removed. Each unit is preceded
by its 32-bit big-endian byte length. The source contains generated 440 Hz and 660 Hz tones.

- SHA-256: `749b3bfe1d526ff3dcc9099716ddd29e74f8a4a2b838c9135bb08174d0cf2000`.
- License: same as this repository.

The AVI container carries shapes no single writer produces. Each of these is
`ffmpeg-rawvideo-bgr24.avi` with one shape injected into it, so that the file under test differs
from a real one in exactly that respect and in nothing else. Every one of them still decodes to
the same six pictures.

| Local file | Edit |
| --- | --- |
| `edited-bottom-up.avi` | The bitmap height is negated and the rows reversed, so the frames are stored bottom-up, as most writers other than ffmpeg store them |
| `edited-no-index.avi` | The `idx1` table is removed and `AVIF_HASINDEX` cleared, as in a recording interrupted before its index was written |
| `edited-absolute-index.avi` | The index offsets are counted from the start of the file rather than from the frame list, which some writers do and nothing in the format distinguishes |
| `edited-record-groups.avi` | Every frame is wrapped in a `rec ` list and the index removed, as an OpenDML file groups its frames |
| `edited-dropped-frames.avi` | The payloads of frames 3 and 4 are emptied and the index updated, which is how the container says a frame repeats the picture before it |

`synthetic-opendml.avi` remuxes the six synthetic `ffmpeg-rawvideo-bgr24.avi` pictures
with their original payloads and timeline. The first `RIFF AVI ` holds three pictures
and an `idx1` for those pictures. A `RIFF AVIX` continuation holds the last three in a
`rec ` list. The video `indx` refers to one `ix00` standard index in each RIFF and
`dmlh` declares the complete picture count. A separately generated mono 8,000 Hz
signed 16-bit PCM track holds samples −1,000 through −985 in the first RIFF and
1,000 through 1,015 in the continuation. The fixture is distributed under the
repository's licence. Its 14,812 bytes have SHA-256
`9a993c84e1f8cd0dbd96340993ae139d6186c3ac9ba2e1400c2ce4b2df4566f9`.

`audio-only-flac.mka` is a generated 0.6-second 44.1 kHz stereo 440 Hz sine, FLAC in a Matroska file with no
picture track, written by FFmpeg with bit-exact flags and no metadata. It is covered by this
repository's licence.

- SHA-256: `e087753d7ee12a4ec41894308de9da5bfdf4a05167fa790900afc8568dc788e3`

`unsupported-opus-audio-fallback.webm` and `unsupported-opus-late-tracks.webm` are synthetic
32 × 32 VP9 clips with mono 48 kHz Opus tracks carrying 440 Hz and 660 Hz sine waves for 0.4
seconds. FFmpeg 7.1.5 encoded them with `libvpx-vp9` and `libopus` at 24 kb/s, one encoder thread
per type, and bit-exact flags. Their picture codec identifier was then replaced by the unregistered
`V_TST`, so the picture track names a codec no reader decodes. The late-track fixture adds a title
of 5000 `x` characters, so its Tracks element starts at byte 5251 and the seek table can reach it
past a 4096-byte probe. The files are covered by this repository's licence.

- `unsupported-opus-audio-fallback.webm` SHA-256: `cc121c9798969187de413d28229efb43e3785d2361b0c95cc2a930324a44be67`
- `unsupported-opus-late-tracks.webm` SHA-256: `0cc735a0ae6b89ab584dd57c41021431c89808ac4569e21d41ba322491fca883`

`edited-truncated-tail.mkv` is `ffmpeg-h264-two-aac.mkv` with everything from its second cluster
onward replaced by zeros, which is what a write that stopped part way leaves behind, and what two
files of a real library turned out to hold. The first cluster and every element before it are
untouched, so the pictures it did write still decode; the cue table it never wrote does not.

- SHA-256: `88964b22b9d771197b8ca4493f32230d13cf0f72c5bebb39da1368c70d6252c4`
- License: same as `ffmpeg-h264-two-aac.mkv`.

`edited-header-stripped.mkv` is `ffmpeg-h264-two-aac.mkv` rewritten with the leading zero byte
taken off every video frame and stated once in a ContentEncoding, which is what mkvmerge does by
default to several codecs and what one file of a real library carries. Its seek head and cue table
are dropped because every offset in them moves; nothing else about the file changes.

- SHA-256: `292b613741335cbced6daca10ec62bdc3fe7283840380db2f3f8445dddbd5b22`
- License: same as `ffmpeg-h264-two-aac.mkv`.

`edited-open-group-start.mkv` is the first twenty-six access units of `ffmpeg-hevc-main.mp4`
dropped and the rest copied into Matroska, so it begins at a clean random access point whose four
leading pictures predict from what came before it. `edited-open-group-start.yuv` is FFmpeg's decode
of it, thirty pictures rather than thirty-four: the four the standard says not to show are absent.

- SHA-256: `c3b58963cc5f276b63c7d2b28388e7788e914e799d765397b95e28f6e138b485` and
  `6865d4101605c287efb2a14eae6eca0379c6488ab607d25cfd91cab9db17e49e`.
- License: same as `ffmpeg-hevc-main.mp4`.

`edited-mid-group-start.mkv` is the first five access units of `ffmpeg-h264-pyramid.mp4` dropped and
the rest copied into Matroska, which cuts away the picture its next slices refer back to. A file
clipped that way begins in the middle of a group: nothing before its first marked sample can be
reconstructed, and one file of a real library begins exactly so. `edited-mid-group-start.yuv` is
FFmpeg's decode of it, forty-four pictures rather than fifty-five.

- SHA-256: `b8dd76e9e4ae6dfdd09baddbb524662d9bf8fbc8ef2af0c5dbee931a58af395d` and
  `1822c0be6c417f5710cc636d7d0fb4b7d28b1c60d024a932ea2b765998f89942`.
- License: same as `ffmpeg-h264-pyramid.mp4`.

`glint-aac-drift.mp4` is `glint-aac-mjpeg.mp4` with the sound track's time-to-sample table rewritten
from one entry of nineteen samples at 1024 into three entries of 1023, 1024 and 1025. The total is
unchanged and so is every byte of media; only the table stops stating one number, which is what
several real files carry. The movie box sits after the media data there, so growing it left every
chunk offset where it was.

- SHA-256: `85418e5dae5ad937490fc6def9b091c47655ec49ec7747766b7f8adac140eeea`
- License: same as `glint-aac-mjpeg.mp4`.

## Generated for this repository

`synthetic-rgb565-bitfields-odd-bottom-up.avi` contains three 17x9 uncompressed RGB565 frames.
FFmpeg 7.1.5 generates the synthetic RGB24 source with `testsrc=size=17x9:rate=5`; a small
fixture writer quantizes its channels to 5:6:5, stores each bottom-up row in a 36-byte padded
stride, and wraps the pixels in an AVI `BI_BITFIELDS` header with masks `0xF800`, `0x07E0`, and
`0x001F`. The companion `.rgb` file is FFmpeg's RGB24 decode of that AVI, with each frame's rows
reversed to match `Pixel.Image` storage order. The source and decoded references differ by at most
four channel levels. Both files are synthetic and contain no third-party media.

`synthetic-rgb565-bitfields-v2-odd-bottom-up.avi` changes only the bitmap header size to 52 bytes,
so the same three masks form the extension of a `BITMAPV2INFOHEADER`; its frame payloads are
unchanged. FFmpeg 7.1.5 decodes it to the same RGB24 bytes as the 40-byte-header fixture, so the
test reuses `synthetic-rgb565-bitfields-odd-bottom-up.rgb` as the full-frame oracle.

`synthetic-rgb555-bitfields-odd-bottom-up.avi` uses the same source, geometry, row stride, and
frame timing with 5:5:5 pixels and `BI_BITFIELDS` masks `0x7C00`, `0x03E0`, and `0x001F`. FFmpeg
7.1.5 reports this AVI as `rgb565le`, so its RGB24 oracle decodes the same packed RGB555 pixels
through the rawvideo input with `-pixel_format rgb555le`, then reverses each frame's rows to match
`Pixel.Image` storage order. `synthetic-rgb555-bitfields-odd-bottom-up.rgb555le` is the tight-packed,
top-down 17x9x3 RGB555 stream used by that decode. Recreate it from FFmpeg's RGB24 `testsrc` output
by rounding each component with `(component * 31 + 127) // 255`, packing each pixel as
`(r5 << 10) | (g5 << 5) | b5` in little-endian order, and writing rows top-down without padding.
It is also exactly the AVI's pixel payload after reversing its nine bottom-up rows and removing
each row's two padding bytes. Generate the RGB24 oracle with:

```sh
ffmpeg -f rawvideo -pixel_format rgb555le -video_size 17x9 -framerate 5 \
  -i synthetic-rgb555-bitfields-odd-bottom-up.rgb555le -fps_mode passthrough \
  -pix_fmt rgb24 -f rawvideo decoded.rgb
```

Reverse each frame's nine rows in `decoded.rgb` to match `Pixel.Image` storage order. The source
and decoded references differ by at most four channel levels. These files are synthetic and
contain no third-party media.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `synthetic-rgb565-bitfields-odd-bottom-up.avi` | 1232 | `67a3f0ab8c00deea9470d7620eea34b1ab7968557436e1bed7fd12ae8f711817` |
| `synthetic-rgb565-bitfields-v2-odd-bottom-up.avi` | 1232 | `4bde799aee14ebb15582366524e296f9a6b03b63ba65d7fd89f19158aaebaec0` |
| `synthetic-rgb565-bitfields-odd-bottom-up.rgb` | 1377 | `78438501b078c9e16975602d0c9af407f5bf9f102ca75d0c6f4eeadf6baa360a` |
| `synthetic-rgb555-bitfields-odd-bottom-up.avi` | 1232 | `9aeb33429b7f7de635c2bf242e9ceb8752eae1a4216e2412000381f63dcae1cc` |
| `synthetic-rgb555-bitfields-odd-bottom-up.rgb555le` | 918 | `d765188a4cbb46e98351f833d2e6df8ae02a4a8164289acf79486ba804963ef1` |
| `synthetic-rgb555-bitfields-odd-bottom-up.rgb` | 1377 | `da58caa84b1e947b81174945e4ffe80da2cbec76211db4aaac4ce150811d9a1c` |

`matroska-video-laced-{xiph,fixed,ebml}.mkv` contain two synthetic MPEG-4 Part 2 intra pictures
generated from FFmpeg's `testsrc2` pattern and packaged as one video block with the named
Matroska lacing mode. They exercise per-lace indexing, timestamps, and picture decode. The
`matroska-video-laced-no-duration.mkv` variant removes the track's `DefaultDuration` to verify
that ambiguous laced timing is refused. The fixed-lacing file repeats its first packet in the
second lace, so it does not demonstrate two distinct decoded pictures. These files contain no
third-party recordings.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `matroska-video-laced-xiph.mkv` | 4534 | `78597b554979245dc11f69ca9b6ab17096722d74723c8c45b529a568d2184056` |
| `matroska-video-laced-fixed.mkv` | 4541 | `82071e2df5d3e51cf0c85906e6250e3832d76ebdd159e3c1cad87054b37f81dd` |
| `matroska-video-laced-ebml.mkv` | 4528 | `5ebcb38bc5a3adbb115722d7c12008d7cd257aa424be4c96f90d52fe86dbe8a8` |
| `matroska-video-laced-no-duration.mkv` | 4520 | `7f7879ef47cb6b732e6e77681d71c46f0b0899e4781886f68e37df3b3fd5a598` |

- FFmpeg: 7.1.5; source: `testsrc2=size=96x64:rate=25`, MPEG-4 Part 2, two intra pictures.
- License: same as this repository.

`matroska-video-laced-xiph-ebml.yuv` is the shared two-frame `yuv420p` reference for the Xiph
and EBML fixtures. FFmpeg 7.1.5 decodes both containers to the same bytes. This command
regenerates the reference from the Xiph fixture.

```sh
ffmpeg -i matroska-video-laced-xiph.mkv -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt yuv420p matroska-video-laced-xiph-ebml.yuv
```

Use the fixed-lacing input and output filenames to regenerate its reference. It contains the
first decoded image twice to match its repeated packet.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `matroska-video-laced-xiph-ebml.yuv` | 18432 | `26d003ddcfd2cf7cdf4d6487b0071401b5d65dfa3554d5c1783f82432944d43e` |
| `matroska-video-laced-fixed.yuv` | 18432 | `122d81b7162807d6bddc6d7677630da51ebffc2f503f8f55cc6ae99931ff35a9` |

`ffmpeg-mjpeg-odd-{422,444}.avi` contain three synthetic 37x29 Motion JPEG pictures with
4:2:2 or 4:4:4 chroma. Pillow 12.3 encodes a smooth synthetic RGB gradient as JPEG at quality 90,
using subsampling 1 for 4:2:2 and 0 for 4:4:4. For pixel `(x, y)` in frame `n`, with
`luma = 34 + 2*x + 2*y + 12*n`, its RGB source is
`(round(luma + 10 + 0.12*x + 0.08*y), round(luma + 0.03*x - 0.02*y),`
`round(luma - 10 - 0.09*x - 0.06*y))`. The continuous low-slope chroma avoids introducing
subsampling seams while keeping distinct channel planes. FFmpeg 7.1.5 muxes the unchanged JPEG
packets into AVI at 5 fps; the odd last row and column exercise coded MCU edges. The `.rgb` files
are FFmpeg 7.1.5 `rgb24` decodes of the matching AVIs, vertically flipped to match the JPEG
decoder's output orientation, and cover all three pictures and every output channel. The JPEG
packets are muxed with `ffmpeg -framerate 5 -i frame-%02d.jpg -c:v copy -vtag MJPG -an`; the
corresponding 4:4:4 inputs use `frame-%02d-444.jpg`. These synthetic files contain no third-party
media.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-mjpeg-odd-422.avi` | 8162 | `a55745bc801f93ed7577540104332dfabc8be1696fadf835aa5427e74c159ac4` |
| `ffmpeg-mjpeg-odd-422.rgb` | 9657 | `a5abc94b4f7722eb524f43b80fe7787e76f51a1d6329ca3ff3d9c85344ad1407` |
| `ffmpeg-mjpeg-odd-444.avi` | 8180 | `c2adf4daa7d7fbeaee4ced7db93242f53ba60c1386e4b4c93309740adafc7951` |
| `ffmpeg-mjpeg-odd-444.rgb` | 9657 | `12295231a05842e6c1a4a303c0170c08a641e71a7dccc6d79347ba47d074d7eb` |

- License: same as this repository.

`matroska-vfr.mkv` is a five-picture H.264 sequence generated from FFmpeg `testsrc` at 25 fps.
Its presentation timestamps are `0`, `0.04`, `0.20`, `0.24`, and `0.28` seconds, leaving a
deliberate gap after the second picture to test frame lookup against variable-rate timing.

- FFmpeg 7.1.5: `-f lavfi -i testsrc=size=64x48:rate=25:duration=0.4 -vf "setpts='if(eq(N,0),0,if(eq(N,1),1,if(eq(N,2),5,if(eq(N,3),6,7))))'" -fps_mode vfr -c:v libx264 -x264-params bframes=0:keyint=1:scenecut=0 -an`.
- Bytes: 7077; SHA-256: `5f2f5c3184dec09590f6fe1566a9de2aefce374f9f04330403327fc1271690be`.
- License: same as this repository.

`matroska-vfr-seek.mkv` is a 2400-picture H.264 testsrc sequence with a two-second timestamp gap
after picture 49. It keeps regular 40 ms timestamps afterward, so the first two clusters yield a
different average rate from the rest of the file and exercise rank preservation during random seek.

- FFmpeg 7.1.5: `-f lavfi -i testsrc=size=64x48:rate=25:duration=96 -vf "setpts='N+if(gte(N,50),50,0)'" -fps_mode vfr -c:v libx264 -x264-params keyint=25:min-keyint=25:scenecut=0:bframes=0 -an`.
- Bytes: 257 540; SHA-256: `892da7bdb0a691cddc3efeee244fcd6a178d601157f00dbe58e761b06d101ac5`.
- License: same as this repository.

`ffmpeg-h264-subtitle.mkv` stream-copies `ffmpeg-h264-baseline.mp4` and muxes the repository's
`subtitle-sample.srt` as a default French SubRip track through FFmpeg 7.1. It exercises Matroska
subtitle discovery, metadata, packet timestamps, durations, and cue decoding without introducing
new third-party content.

- FFmpeg arguments: `-map 0:v:0 -map 1:0 -c:v copy -c:s srt -metadata:s:s:0 language=fra -metadata:s:s:0 title=French -disposition:s:0 default`
- SHA-256: `c0f84c38da71f22199cc783aa3195ab05f701dc05f89646b723b7b5a9d67763a`
- License: same as this repository and `ffmpeg-h264-baseline.mp4`.

`ffmpeg-vp8-webvtt.webm` carries three WebVTT cues, two of them with a name and one with settings,
which WebM stores in front of the text. `generated-vp8-webvtt.mkv` holds the same pictures and cues with
the `S_TEXT/WEBVTT` codec of Matroska, which FFmpeg does not write: the names and settings lie in block
additions beside the text. A script rewrote the EBML elements of FFmpeg's file.

- Pictures: FFmpeg 6.1.1 `-f lavfi -i testsrc2=s=32x32:r=10:d=2 -c:v libvpx -b:v 20k -c:s copy -bitexact`.
- `ffmpeg-vp8-webvtt.webm`: 3,330 bytes, SHA-256 `6e36cad7fd9ddc9edd45441c914c0243559f7eae119a7538df0cafc9be6c7c2b`.
- `generated-vp8-webvtt.mkv`: 3,106 bytes, SHA-256 `bf018cf26392df03e4ef051782c389f5c0661edabb01441c71e89747c5bf1db0`.
- License: same as this repository.

`ffmpeg-h264-two-aac.mkv` stream-copies `ffmpeg-h264-baseline.mp4` and the AAC-LC track of
`glint-aac-mjpeg.mp4` through FFmpeg 9.0.1. The sound stream is mapped twice, with the first copy
marked as the default track, so one small file exercises Matroska AVC blocks, AAC packet indexing,
multiple-track ordering, and independent sound cursors without introducing new encoded content.

- FFmpeg arguments: `-map 0:v:0 -map 1:a:0 -map 1:a:0 -c copy -disposition:a:0 default -disposition:a:1 0`
- SHA-256: `36c7ad0fdee8156478589265ad51a3025d8c7822904fd504c82e7dd50bfd2c5d`
- License: same as this repository and its two generated source fixtures.

`ffmpeg-h264-two-aac-10min.mkv` repeats that complete Matroska fixture 750 times through FFmpeg
9.0.1. Its 15,000 pictures and 28,500 audio packets exercise accumulated timestamps, compact index
growth, and random seeks near the end of a file without adding different encoded content.

- FFmpeg arguments: `-stream_loop 749 -i ffmpeg-h264-two-aac.mkv -t 600 -map 0:v:0 -map 0:a:0 -map 0:a:1 -c copy`
- SHA-256: `03c0948040a70ce37684557ea355d6b15b722171135692d65f534c9c893d61e6`
- License: same as this repository and `ffmpeg-h264-two-aac.mkv`.

`glint-aac-mjpeg.mp4` combines the ten synthetic pictures from `ffmpeg-mjpeg.mp4` with the
mathematically generated stereo sine stream documented by std/audio's
`aac-lc-stereo-44100.aac`. The tracks were stream-copied into MP4 through PyAV 17.1; no
third-party recording is present. It exercises a version-0 `mp4a` entry, `esds`
AudioSpecificConfig, independent audio chunking, and concurrent file cursors.

- SHA-256: `3414695932df3598a24212796c46183a3cce46d7c81dba7b60eef6886047ab63`
- License: same as this repository; the glint encoder is MIT licensed.

`bars-scroll-c420.y4m` is the long stream the streaming tests read: 400 frames of 128x72 at 25
frames per second, 8-bit `C420jpeg`, progressive.

- Eight BT.601 limited-range colour bars, 16 pixels wide — white, yellow, cyan, green, magenta,
  red, blue, black — scrolling by exactly one bar per frame, so the bar covering a given column
  is a known function of the frame index. Bar edges fall on even coordinates, so 4:2:0 chroma
  carries them exactly.
- A 16 by 16 block in the top-left corner whose luma is `16 + index % 220` and whose chroma is
  neutral. It identifies the frame: a seek that lands on the wrong frame, or a stream walked from
  the wrong offset, cannot produce the expected value.

- SHA-256: `ee715b25c78937abe7c9b66a45260fdfbeff3b0951e5e72c224cd768a59a2570`
- License: same as this repository, as for every generated and edited file above.

`ffmpeg-h264-pyramid.mp4` and `ffmpeg-h264-temporal.mp4` are 96x64, 60-frame clips of moving
blocks over a scrolling gradient with one noise band, generated for this repository and encoded
with libx264 through PyAV. They exist because a codec bug that only shows on real encoder output
needs real encoder output to be caught:

- `ffmpeg-h264-pyramid.mp4`: `preset=medium g=30` — High profile at x264 defaults: CABAC, intra
  8x8 prediction modes, a reference-B pyramid, weighted P prediction, and multi-partition B
  macroblocks whose motion feeds the entropy contexts across partitions.
- `ffmpeg-h264-temporal.mp4`: `profile=main preset=slow g=30` plus
  `x264-params=direct=temporal:slices=3` — temporal direct modes, several references, and three
  CABAC slices per picture, so contexts restart and neighbor availability stops at slice
  boundaries.

The matching `.yuv` files are the same streams decoded by FFmpeg, which is what the tests demand
byte for byte.

`ffmpeg-h264-c444.mp4` and `ffmpeg-h264-c444-cavlc.mp4` are 96x64, 20-frame clips carrying a
chroma sample per pixel, generated for this repository and encoded with libx264 through PyAV 17.1
in the High 4:4:4 Predictive profile. A picture whose colour detail survives subsampling would not
tell a correct 4:4:4 decode from a 4:2:0 one, so this one is built to keep detail no 4:2:0 picture
can hold:

- Four colours of strongly different chroma in seven-pixel vertical bars, scrolling one column per
  frame, so a bar edge falls on an odd column in half the frames.
- A noise band eight rows deep whose luma and both chroma planes are independently pseudo-random,
  which no prediction mode guesses and which therefore forces a residual in all three planes.
- An eleven by eleven block on an odd path, whose edges fall between the chroma samples of a
  4:2:0 picture.
- An 8 by 8 block in the top-left corner whose luma is `16 + 8 * index`, identifying the frame.

- `ffmpeg-h264-c444.mp4`: `preset=medium g=10` with
  `bframes=3:b-pyramid=normal:8x8dct=1:cabac=1:crf=20` — CABAC, B pyramid, and the 8x8 transform
  over three full-resolution planes. SHA-256:
  `7d6101e8453e3f87532a650d2cadb2a8b66ddb200ceb2c6a2975ea4ade2a1c6e`.
- `ffmpeg-h264-c444-cavlc.mp4`: `preset=slow g=10` with `cabac=0:8x8dct=0:bframes=2:crf=18` —
  CAVLC, whose nonzero-count prediction runs once per colour plane, with the 8x8 transform off so
  every plane goes through 4x4 blocks. SHA-256:
  `a2b697ca6bc77b5105f6281e613ffb22c8652f8c1e2634c8089da294f9affd9e`.

Their `.yuv` files are the same streams decoded by FFmpeg into `yuv444p`, one plane after another
at the full picture size.

`ffmpeg-h264-c422-cabac.mp4` and `ffmpeg-h264-c422-cavlc.mp4` are original synthetic,
progressive 8-bit High 4:2:2 streams of eight 50x35 pictures at 25 fps. They carry independently
varying chroma rows, motion in both axes with fractional positions, and two closed GOPs. The
CABAC clip has two slices per picture and I, P, and B pictures. The CAVLC clip has one slice per
picture and I and P pictures. On the first picture, deblocking changes 620 Y, 132 Cb, and 33 Cr
samples in CABAC and 589 Y, 131 Cb, and 38 Cr samples in CAVLC.

Generate the source using this Python 3 code. The planes are written top-down in Y, Cb, Cr order.

```python
width, height, frames = 50, 35, 8

def level(x, y, channel):
    base = x * (3 + channel) + y * (2 + channel) + ((x // 7 + y // 5) % 3) * 24
    return 48 + (base + channel * 33) % 144

with open("source.yuv", "wb") as raw:
    for frame in range(frames):
        for channel, columns in enumerate((width, width // 2, width // 2)):
            for y in range(height):
                for x in range(columns):
                    sx, fx = divmod(x * 8 - frame * (13 if channel == 0 else 7), 8)
                    sy, fy = divmod(y * 4 + frame * 5, 4)
                    a, b = level(sx, sy, channel), level(sx + 1, sy, channel)
                    c, d = level(sx, sy + 1, channel), level(sx + 1, sy + 1, channel)
                    top, bottom = a * (8 - fx) + b * fx, c * (8 - fx) + d * fx
                    sample = (top * (4 - fy) + bottom * fy + 16) // 32
                    raw.write(bytes((sample + frame * (channel - 1),)))
```

Use FFmpeg 9.1 with libx264 core 164 for both encoding and reference decode.

```sh
for mode in cabac cavlc; do
    if [ "$mode" = cabac ]; then
        options='cabac=1:slices=2:bframes=2:8x8dct=1:ref=3'
    else
        options='cabac=0:slices=1:bframes=0:8x8dct=0:ref=2'
    fi
    name="ffmpeg-h264-c422-$mode"
    ffmpeg -threads 1 -filter_threads 1 -f rawvideo -video_size 50x35 \
        -pixel_format yuv422p -framerate 25 -i source.yuv -an -c:v libx264 \
        -threads 1 -profile:v high422 -preset medium -qp 25 -pix_fmt yuv422p \
        -x264-params "$options:keyint=4:min-keyint=4:scenecut=0:deblock=2,2" \
        -fflags +bitexact "$name.mp4"
    ffmpeg -threads 1 -filter_threads 1 -i "$name.mp4" -an -c:v rawvideo \
        -threads 1 -pix_fmt yuv422p -f rawvideo "../goldens/$name.yuv"
done
```

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-h264-c422-cabac.mp4` | 7371 | `c7078dd37c7c2a627ec5c8b38dcf94a24e257bb5fea47073441c49a909fba860` |
| `ffmpeg-h264-c422-cavlc.mp4` | 7980 | `f5011295fd8116951d90ca5bba142bf0adf6a7268dac09a62a21e33c9d434022` |
| `../goldens/ffmpeg-h264-c422-cabac.yuv` | 28000 | `5ba5279b406fdc8871e246d0e5db6fbc92c9429c14d33f0fb7a9824b8628a65b` |
| `../goldens/ffmpeg-h264-c422-cavlc.yuv` | 28000 | `8ec0597136727fcb70bbad54625894ce559afa2948910d4836ae2790c7d71c21` |

`ffmpeg-h264-avc3.mp4` is an eight-frame 64x48 High-profile 4:2:0 stream generated from
FFmpeg's synthetic `testsrc2` pattern at 25 fps. libx264 writes an `avc3` MP4 sample entry,
two closed GOPs, B pictures, and repeats the SPS and PPS in each IDR access unit. FFprobe 7.1.5
reports presentation timestamps 0.00 through 0.28 seconds in 0.04-second steps. The test checks
that both IDR samples contain those parameter sets and compares every decoded Y, Cb and Cr plane
with FFmpeg's output, including backward seeks.

Generate the MP4 and planar reference with FFmpeg 7.1.5 and libx264 core 164:

```sh
ffmpeg -threads 1 -filter_threads 1 -f lavfi \
  -i 'testsrc2=size=64x48:rate=25:duration=0.32' -frames:v 8 -an \
  -c:v libx264 -threads 1 -profile:v high -preset medium -qp 25 -pix_fmt yuv420p \
  -x264-params 'repeat-headers=1:keyint=4:min-keyint=4:scenecut=0:bframes=2:ref=2' \
  -tag:v avc3 -movflags +faststart -fflags +bitexact ffmpeg-h264-avc3.mp4
ffmpeg -threads 1 -i ffmpeg-h264-avc3.mp4 -an -c:v rawvideo -threads 1 \
  -pix_fmt yuv420p -f rawvideo ../goldens/ffmpeg-h264-avc3.yuv
```

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-h264-avc3.mp4` | 4617 | `c95286ad998dde913526f119e5820b184c030ff37f2b82ab9222c0a9d961cab4` |
| `../goldens/ffmpeg-h264-avc3.yuv` | 36864 | `02f416af97b6edf3e9ad36f93845b4ccc3a80ba6d66b9b072dac1a7aa3ee8c9a` |

The synthetic fixture and reference use the same license as this repository.

`ffmpeg-h264-c444-lowqp.mp4` is a 160x128, 12-frame clip generated for this repository and
encoded with libx264 through PyAV 17.1 in the same profile, at a quality that keeps the
quantizer low, with the largest chroma quantizer offset the syntax allows. That pair straddles
the level at which the loop filter starts: most macroblocks leave luma below it while the colour
planes sit above it, so an edge the luma filter declines still has to be filtered in Cb and Cr.
Over the clip the filter changes 878 luma samples and 180 223 chroma ones, which is the whole
point of it. Nothing else in the corpus reaches that band, and the picture is built so the
difference shows in the samples:

- Two chroma planes that vary slowly and independently across the picture and drift a few columns
  per frame, so the coarse chroma quantizer leaves steps at block boundaries that are small enough
  for the filter's own thresholds to accept.
- A luma gradient with fixed per-pixel noise scrolling over it and one block on a diagonal path,
  so motion and coded blocks give the edges a nonzero filtering strength while luma itself stays
  finely quantized.
- An 8 by 8 square in the top-left corner whose luma is `16 + 8 * index`, identifying the frame.

- FFmpeg arguments: `-c:v libx264 -profile:v high444 -preset medium -crf 10 -g 6 -chromaoffset 12
  -x264-params bframes=2:cabac=1:8x8dct=1`
- SHA-256: `3e47fe3140d0ce4dd3253b63e64d2dfa5817c228a76f8483ebdfbc987b4d008c`
- Its `.yuv` file is the same stream decoded by FFmpeg into `yuv444p`.

- License: same as this repository, as for every generated file above.

`vp8-keyframes.webm` is a synthetic WebM with eight 79×53 VP8 key pictures at 25 fps,
multiple clusters and a 733 Hz mono Opus tone at 48 kHz. The odd picture size exercises
partial macroblocks and the final chroma row and column. For each YUV420p plane `p`
with rank `r` and coordinate `x,y`, its input sample is
`16 + (x*(3+2*p) + y*(2+p) + (((x+2*r)//5) XOR (y//7))*31 + 7*r + 33*p) % 220`.
The packaged FFmpeg 7.1.5 built it with libvpx (`-c:v libvpx -deadline good -cpu-used 0
-threads:v 1 -g 1 -keyint_min 1 -b:v 180k -crf 25 -lag-in-frames 0 -auto-alt-ref 0`),
libopus (`-c:a libopus -b:a 24k -threads:a 1`), and `-cluster_time_limit 80
-write_crc32 0 -fflags +bitexact -flags:v +bitexact -flags:a +bitexact`.
The sample source and encoded file use the repository's licence. The file is 17,777
bytes, SHA-256 `71c7118cc7bffc465360df4f7f4c5068bc723e623dcc868c4d596e6913266e0a`.
Native FFmpeg 9.1 decodes 50,776 bytes of visible YUV420p planes with SHA-256
`6092666cc704a943bb0bcc1990b4c98409da76c40a67009eef94b1d8880c475c`.

`vp8-inter.webm` uses the same procedural source and encoder as `vp8-keyframes.webm`
with `-g 4 -keyint_min 4`. Two GOPs each hold one key picture and three visible
predicted pictures. The inter blocks select LAST and include fractional motion and
three split geometries. Its 12,113 bytes have SHA-256
`5cbefd964907560de8a80e45f8031d9aac0e32ed37e6f1f0367c12c04eac946e`.
FFmpeg 9.1 decodes 50,776 visible YUV420p bytes with SHA-256
`86e5fb5b53bc18b9cf4aca5b18bd1f033603774c0d377d436d9a21e0a77f46fb`.

`ffmpeg-vp8-testsrc2-640x360.webm` adds a larger deterministic VP8 sequence
without third-party media. FFmpeg 7.1.5 generates twelve frames from
`testsrc2=size=640x360:rate=25`, encoding with libvpx (`-deadline good
-cpu-used 2 -crf 20 -b:v 0 -g 6 -lag-in-frames 4 -auto-alt-ref 1
-threads 1`). FFmpeg remuxes the stream with `-c copy -cluster_time_limit
80 -write_crc32 0 -fflags +bitexact`. Two GOPs include undisplayed
alternate-reference pictures. The 21,712-byte WebM SHA-256 is
`068289984b7c62c68a27c51321d322f1d3f21f6912cddb759c87908231f94241`.
FFmpeg 9.1 decodes twelve visible YUV420p frames, 4,147,200 bytes in total,
with SHA-256 `3c96a62a867cea104ba51e18c9514e2df5d62c0b930275c4fdefa1cea09e127b`.
The sample source and encoded file use the repository's licence.

`vp8-references.webm` uses the same sample formula for two five-picture GOPs.
The last picture of each GOP repeats the first two macroblocks of the previous
picture and replaces the upper-right blocks with a constant. A libvpx 1.15.0
encoder with one worker, no lookahead, and a 180 kbps target writes IVF, then
FFmpeg 7.1.5 stream-copies it to WebM using `-fflags +bitexact
-cluster_time_limit 80 -write_crc32 0`. The encoder assigns region
`(x + 2*y) % 3` per macroblock, with quantizer deltas `[0,-3,4]` and
loop filter deltas `[0,4,-2]`. Per GOP it forces a key, refreshes GOLDEN
while holding LAST and ALT, predicts from GOLDEN while refreshing ALT and
holding LAST, predicts from ALT with transient probabilities, and then
uses the previous probability state. The stream covers all four motion
split geometries, intra and zero-motion blocks inside P pictures, and all
three reference slots. Its 11,787 bytes have SHA-256
`b754aa2409e9cf87890c6c02d9a9bc3f9b315ab6e04b9275f06d5c2d0885f0ce`.
FFmpeg 9.1 decodes 63,470 visible YUV420p bytes with SHA-256
`ce971973c19c585f7ccd14e26eb8f4d16271cadbb06bbdfaa26b37f7236d069c`.

`vp8-intra-neighbor.webm` holds the first three packets of a single-threaded
libvpx 1.15.0 encode of FFmpeg 7.1.5 `testsrc2=size=1280x720:rate=30`.
Encode 180 frames with `-c:v libvpx -threads 1 -deadline good -cpu-used 4
-lag-in-frames 0 -auto-alt-ref 0 -g 16 -keyint_min 16 -crf 30 -b:v 800k`,
then stream-copy the first three with `-map 0:v:0 -c copy -frames:v 3
-fflags +bitexact -write_crc32 0`. The first P picture uses intra 4×4 after
an inter block at column 50, row 1. The next picture uses chroma true motion
after an inter block. Its 28,893 bytes have SHA-256
`453f0b7991c5f7aed920e0b03d168089f794d1f668134d35d09c76f47481955f`.
FFmpeg 9.1 decodes 4,147,200 visible YUV420p bytes with SHA-256
`dc6369e5c9a4ac90f48bebb640ae10490623bb70ecd55a86836fed5694fc8d95`.

`vp8-filter-deltas.webm` reuses the first keyframe of `vp8-inter.webm`.
The two generated P pictures copy LAST with zero motion and skip all residuals.
The first P picture uses loop-filter level 17, a LAST reference delta of +16,
and a zero-motion mode delta of +14. The second uses level 1 and updates only
the GOLDEN reference delta to +4. The previous LAST and zero-motion deltas
remain active when filtering the second P picture. The three packets were
written to IVF at 25 fps and stream-copied to WebM by FFmpeg 7.1.5 using
`-fflags +bitexact -write_crc32 0`. Its 3,297 bytes have SHA-256
`0f1f5fe53e6a3291bdb4abb8a0c4d1a983757f28ab759520e9b3afff46d54498`.
FFmpeg 9.1 decodes 19,041 visible YUV420p bytes with SHA-256
`0a736664980e931d096786a261bc3fb06060d635aa23dbf8a35049edd0ece14f`.

`vp8-version-1.webm`, `vp8-version-2.webm`, and `vp8-version-3.webm` use
`vp8-references.webm`'s sample formula, ROI map, and two-GOP reference
schedule with libvpx 1.15.0's `g_profile` set to 1, 2, and 3. FFmpeg 7.1.5
stream-copies the ten IVF packets per version to WebM using `-fflags
+bitexact -cluster_time_limit 80 -write_crc32 0`. Versions 1 and 2 have
fractional luma and chroma motion. Version 1 exercises the simple loop
filter. Versions 2 and 3 have a loop-filter level of zero, as emitted by
libvpx. Version 3 has 61 inter macroblocks with a chroma phase that the
decoder must discard before sampling.

- Version 1, 11,700 WebM bytes with SHA-256
  `26ce94f5aad0d40b6472ad533d55168ff0c84ddd818289f9bca8573d1cf0be53`.
  FFmpeg 9.1 decodes 63,470 YUV420p bytes with SHA-256
  `62333aca42ac312efe7434d39bfc6f461eeb5032c9ac5323a8f0988d9309e69c`.
- Version 2, 11,783 WebM bytes with SHA-256
  `505de740f05a20754363d26b37f941ad363dd7fcfae32344321352fc2f27a1a3`.
  FFmpeg 9.1 decodes 63,470 YUV420p bytes with SHA-256
  `cb9b424205bd5c6f0227a3f80f6890856a1050a54063b09e0904f6827472c708`.
- Version 3, 11,765 WebM bytes with SHA-256
  `8ccc2ccdde75e0b41859920eacfbc9f96b29092f12e1508533691b1636c7eb53`.
  FFmpeg 9.1 decodes 63,470 YUV420p bytes with SHA-256
  `265da2223913b6e203d2cf3353b6728e78585ff4ebea0194ac4560f48820d563`.

`vp8-hidden.webm` uses the ten VP8 packets from `vp8-references.webm` with the
show bit cleared in coded packets 2 and 7, counted from zero. Both packets refresh
ALTREF, and later displayed pictures depend on those references. FFmpeg 7.1.5
stream-copies the packets from IVF and encodes a 0.4-second 733 Hz mono tone at
48 kHz using `-c:a libopus -b:a 24k -threads:a 1 -fflags +bitexact -flags:a
+bitexact -cluster_time_limit 80 -write_crc32 0`. Its 13,218 bytes have SHA-256
`2fbc4cc92766d2a6bcae68db7295e93b6b84afe2764dfdcd17b108a150e5c31b`.
FFmpeg 9.1 decodes eight visible pictures at 0, 40, 120, 160, 200, 240, 320,
and 360 milliseconds. The 50,776 packed YUV420p bytes have SHA-256
`365e9c51348d4cbca9d24f393e15cdde3842da778eaf23c5086e04743c66777f`.

`vp8-hidden-keys.webm` uses the same VP8 and Opus source and muxing settings as
`vp8-hidden.webm`. The display bit is also cleared on the two key pictures in
coded packets 0 and 5, counted from zero. The first displayed picture of each
group requires that undisplayed key. The 13,218-byte fixture has SHA-256
`a8a321434ef5db938b44e1db341adf7cfeb6713e47e7e473ca46c5840d277e22`.
FFmpeg 9.1 decodes six visible pictures at 40, 120, 160, 240, 320, and 360
milliseconds. The 38,082 packed YUV420p bytes have SHA-256
`c99701e66b2608413b15e016fa64a48e5ab8d9dacfa22e74a0ee52a92face035`.

`vp9-keyframes.webm` holds eight 79×53 Profile 0 key pictures at 25 fps and a 0.32-second
mono 48 kHz Opus sine at 733 Hz. FFmpeg 6.1.1 generated the pictures with its `geq` filter and
encoded them with `libvpx-vp9 -g 1 -threads 1 -deadline good -cpu-used 0 -b:v 0 -crf 50` and
`libopus -b:a 24k`, with bit-exact flags and an 80-millisecond cluster limit. Plane `p` of
picture `N` starts from the sample formula below, applied to a black `gbrp` source before
conversion to `yuv420p`. Its 13,219 bytes have SHA-256
`3cfb19a1defd14249845f045431ea5aa886d43aee951d9d76a4bf5cf3eb1230d`.

```text
16 + (X*(3+2*p) + Y*(2+p) + (floor((X+2*N)/5) xor floor(Y/7))*31 + 7*N + 33*p) mod 220
```

`vp9-keyframes.mp4` holds the same pictures, copied by FFmpeg 6.1.1 with
`-map 0:v -c copy -movflags +faststart` and bit-exact flags.
Its 12,353 bytes have SHA-256
`c628f785689c04373503193fd3eb58879a4f17476bd9a69f379cc1cdcb188e15`.

The next four files were written by a small deterministic EBML writer from existing packets. FFmpeg
6.1.1 opens each of them.

`vp9-hidden.webm` lays the packets of `vp9-keyframes.webm` out in nine blocks, two to a cluster.
The display bit is cleared on pictures 1, 3, 5 and 6. Picture 1 precedes picture 2 in a
superframe, picture 3 is shown by the one-byte packet of the next block, picture 5 is never
shown, picture 6 is shown by the second frame of its superframe, and the last block shows picture 7
again. The track declares BT.709 and the WebM features Profile 0, level 1, 8-bit samples and
4:2:0. FFmpeg decodes seven pictures at 0, 40, 120, 160, 240, 280 and 320 milliseconds.
Its 12,323 bytes have SHA-256
`47afc44e44c00a73e968a910eeb61aba02cb9238e1f1cde828de45b0f447a780`.

`vp9-stripped.webm` holds the first four of those packets with the four bytes they all begin with
moved to a header-stripping track encoding. Its 6,468 bytes have SHA-256
`30189ba7d69dd9a7869cab915ebedc5576f6576fbbe2764eef82ede1b1687c82`.

`vp9-stationary.webm` joins the packets of `vp9-profile0-stationary-adaptation.ivf` and
`vp9-profile0-stationary-switchable.ivf`, 18 pictures of 24×24 in two groups and six clusters.
Its 2,548 bytes have SHA-256
`3a9d53b4d4a11335da536890ac68a8e3e2daa1d92672f87522f6ad916913ccd3`.

`vp9-intra-only.webm` holds the six packets of `vp9-profile0-intra-only.ivf` in three clusters. Its
track declares 96×64, the size of the first key. Its 4,086 bytes have SHA-256
`ab05e5aafe9d3c563469beb5e3af2b6cd93a5bf21ce33a4b3895e365cd98de78`.

The CRC-32 values in `vp9.container.swg` are those of the planes FFmpeg 6.1.1 decodes. Those of
`vp9-intra-only.webm` come from the libvpx 1.14.0 interface, since FFmpeg scales pictures to one size.
All six files are covered by this repository's licence.

`vp9-inter.webm` holds 48 displayed 96×64 Profile 0 pictures at 25 fps in groups of 16. Each group
hides two alternate references in superframes, before its second and ninth pictures. FFmpeg 6.1.1
encoded `testsrc2=size=96x64:rate=25:duration=1.92` as `yuv420p` in two passes with
`libvpx-vp9 -threads 1 -deadline good -cpu-used 0 -g 16 -keyint_min 16 -b:v 60k -lag-in-frames 25
-auto-alt-ref 1`, bit-exact flags and a 400-millisecond cluster limit.
Its 14,437 bytes have SHA-256
`936b01d2969ef564e8ea2d83d937b54e581c37fdda76265a704b197e46687e1f`.

`vp9-inter.mp4` holds the same packets, copied by FFmpeg 6.1.1 with `-c copy -movflags +faststart`
and bit-exact flags. Its 14,608 bytes have SHA-256
`8cb518f7cfa49d3358afa54c80a70551554354251e2285cc9a3889621e3107db`.

Two copies made the same way hold one movie fragment per group. `vp9-inter-fragmented.mp4`, with
`-movflags frag_keyframe+empty_moov`, counts sample offsets from an explicit origin. Its 15,013 bytes
have SHA-256 `b7a0c8ee79065690fa88321430f72164e1af69b6cf95d56c7d13fd1a5b657811`. `vp9-inter-dash.mp4`,
with `-movflags dash+frag_keyframe`, counts them from each fragment and starts with segment indexes.
Its 15,141 bytes have SHA-256
`627339f1ccf971d9dcaa3ae32c73ba715409acf8bc4e2a940310475316658d12`.

`vp9-inter-hidden-blocks.webm` splits every superframe, so each hidden picture has a block of its
own at the time of the displayed picture after it. The EBML writer described above laid out
the 54 blocks, seven to a cluster. Its 14,837 bytes have SHA-256
`f49dedbdd164ea9e58cf007910ff83000164aeec16d3006cdc6452e5e166c540`.

FFmpeg 6.1.1 decodes identical planes from the five files; `vp9.inter.swg` holds their CRC-32
values. The files are covered by this repository's licence.

`vp9-profile0.ivf` is one lossless 96×64 profile-zero VP9 key picture generated
from FFmpeg 7.1.5 `testsrc2=size=96x64:rate=1` with libvpx-vp9, one frame,
one worker, no lookahead, and alternate references disabled. Its 2,549 bytes
have SHA-256 `d9b6f6f2ec5719843ed76592ad740000e09604c45063fb35f28d453facbc2185`.
FFmpeg identifies VP9 Profile 0, 8-bit `yuv420p`, at 96×64. A strict FFmpeg decode
produces 9,216 visible Y, Cb and Cr samples with MD5
`c6ed0146cbd6e0b0dbc525af6b76e407`. The generated source and file use the repository's
licence.

The following lossless one-frame 96×64 VP9 IVF files use the same test pattern
and FFmpeg 7.1.5/libvpx-vp9 settings as the Profile 0 fixture, selecting the
listed pixel format and codec profile. FFprobe confirms each reported profile,
depth, and chroma layout; YUV fixtures signal studio range, while `gbrp` RGB
fixtures signal full range. The YUV pictures are compared with the native samples that
libvpx 1.14.0 decodes; the RGB ones check headers and their refusal.

- `vp9-profile1-422.ivf`: 3,648 bytes, `yuv422p`, SHA-256
  `46427dd4c2b922a7b20d6777232ebcd9b1f95e91aa379c096a10eef93a2c8c18`.
- `vp9-profile1-444.ivf`: 5,658 bytes, `yuv444p`, SHA-256
  `af13afd66a525feb1f737f9549d5140e891b6541103de5faf68072b0795b4970`.
- `vp9-profile1-rgb.ivf`: 3,494 bytes, `gbrp`, SHA-256
  `9f1d9c52ff97a579116e19d7e365195002707afa67b6682788fa536f556851d5`.
- `vp9-profile2-420-10.ivf`: 3,283 bytes, `yuv420p10le`, SHA-256
  `c4ee44be85b131e0abd9357c38d95c5727dc65fbe2d4bf4a2f978abe2569c0c1`.
- `vp9-profile2-420-12.ivf`: 4,232 bytes, `yuv420p12le`, SHA-256
  `c9a80cbae7e6626957d23d9dc2c37bfd049c5bd144ee29c05760caa2dc471096`.
- `vp9-profile3-422-10.ivf`: 4,855 bytes, `yuv422p10le`, SHA-256
  `b62624314bf018f8f9cb8673f043ac89e96ba195dd1ca5fc47a44f9620b36ff4`.
- `vp9-profile3-444-10.ivf`: 8,001 bytes, `yuv444p10le`, SHA-256
  `4a3d01c64c6d73af3f3f1f66e337ed023328c511e2a7f937c6acbe6b48426533`.
- `vp9-profile3-422-12.ivf`: 6,426 bytes, `yuv422p12le`, SHA-256
  `7abfaec94a23ce85cdf38eb5c4b3bbf90ca782591170fa7acb1d752ebc390523`.
- `vp9-profile3-444-12.ivf`: 10,897 bytes, `yuv444p12le`, SHA-256
  `b3ce1d5229a82f233a5b3c825038d651545e81d7270266faf3e430f161086b72`.
- `vp9-profile3-rgb-10.ivf`: 10,964 bytes, `gbrp10le`, SHA-256
  `278ee449de3bfc01ea971dd381d35d66112816d6dd489969473d73c1487ba7e0`.
- `vp9-profile3-rgb-12.ivf`: 14,974 bytes, `gbrp12le`, SHA-256
  `0254770ff1410006fb8484389b47c89be06713e531bd5fd44731aa1cf1945b10`.

These files and their procedural source use the repository's licence.

`vp9-profile0-altref.ivf` is a synthetic 96×64 Profile 0 sequence generated by FFmpeg
7.1.5-0+deb13u1 with libvpx-vp9 from `testsrc2=size=96x64:rate=25`, 24 frames, and
`yuv420p`. The two-pass encode uses `-deadline good -cpu-used 0 -threads 1 -lag-in-frames 16
-auto-alt-ref 1 -g 24 -b:v 100k`. IVF packets at PTS 1 and 13 are superframes with a hidden
inter picture followed by a displayed inter picture. FFprobe reports Profile 0, 96×64,
`yuv420p`, and 24 frames. FFmpeg framemd5 records its 24 displayed outputs in
`goldens/vp9-profile0-altref.framemd5` (SHA-256
`907340e5622d2c2f07dc68f8cac827226c70eea4451c53263dcb2dfd3b1d8b0e`). The IVF is 9,398
bytes, SHA-256 `5b0cb8ea9f37fae6b9dba76fa1c25ec11d77e11649d49c200ce2c359ae6e0c12`.

`vp9-show-existing-synthetic.ivf` keeps the first keyframe packet from that libvpx sequence,
then adds a one-byte Profile 0 `show_existing_frame` header (`0x88`, slot 0) as PTS 1. FFprobe
7.1.5 accepts the two-packet stream as VP9 Profile 0, 96×64, `yuv420p`. Its framemd5 in
`goldens/vp9-show-existing-synthetic.framemd5` (SHA-256
`74b6fc1ba505bfac4972c21f7ef08e135a8a960690a8690cdb74ae28e16df33f`) records the same
frame twice, each with MD5 `d59b3d3dd408a399353dcc4886ddbdaa`. The IVF is 1,920 bytes, SHA-256
`ff724a4bf352138d095d312ca3058e74e303a61081c9a4b7699419c07ac47dec`.

`vp9-profile0-intra-only.ivf` combines three generated Profile 0 fixtures. Its first
packet is the key picture from `vp9-profile0.ivf`. The next packet is a two-frame
superframe. Its hidden intra-only frame uses the compressed header and tile of
`vp9-profile0-lossy-tx8-texture.ivf` with the Profile 0 intra-only uncompressed
header, context reset 3 and refresh mask `0x24`. The second frame replays slot 2.
The following packets replay slots 0 and 5, replace the reference map using the
key picture from `vp9-profile0-lossy-tx4.ivf`, and replay slot 2 again. FFmpeg 9.1
with strict error handling and libvpx 1.15.0 agree on all 20,928 visible YUV
samples across six presentations at 96×64, 32×24, 96×64, 32×24, 8×8 and 8×8.
Their concatenated visible-plane MD5 is `c0f27f77d31e6066fdcd9fc585ef8e11`.
The 3,646-byte IVF has SHA-256
`3d2099b02d27d1e9f21b452db6dada40c3d9c2a06a6c028ad6633345e338dafd`.

The sequence test consumes each borrowed presentation before submitting the next
coded frame and verifies that slots 2 and 5 share one luma surface. A separate
superframe test truncates the second coded frame and checks that the first
frame's successful refresh remains visible.

`vp9-profile0-stationary.ivf` repeats the first frame from FFmpeg's
`testsrc2=size=128x96:rate=1` four times as `yuv420p`. FFmpeg 7.1.5 with libvpx-vp9
encodes the repeated raw frames with `-lossless 1 -threads 1 -deadline good
-error-resilient default -cpu-used 2 -g 60 -lag-in-frames 0 -tile-columns 0
-tile-rows 0`. Its three inter packets have only skipped single LAST blocks, with
zero motion predicted from the available neighbors. FFmpeg 9.1 strict and
libvpx 1.15.0 agree on all 73,728 samples, each picture with raw YUV MD5
`f9db7bbaf792b693d4c88d3039a68d75`. The 3,652-byte IVF has SHA-256
`f78a1083573d401021d46f09b1d70d10c09c2f637a106b112f1089193d9c4b80`.

`vp9-profile0-stationary-modes.ivf` starts with the 16×8 profile-zero key packet
used by the transform-size neighbor test. An independently coded stationary
inter packet refreshes slots 2 and 5, followed by one show-existing packet for
each slot. The first 8×8 leaf uses four 4×4 prediction modes in raster order
ZEROMV, NEARMV, NEARESTMV and ZEROMV. That last mode selects the next block's
motion probability context. The compressed header updates skip context zero
from 192 to 196 and the second 8×8 partition probability for context zero from
122 to 118. FFmpeg 9.1 strict and libvpx 1.15.0 agree on all 768 visible samples,
with all four pictures giving raw YUV MD5 `13522cc92f793cdd3c273ca78b4c88bd`.
The 130-byte IVF has SHA-256
`b01af1dd36cbab06550562a4dd74a7586c279f798f20df69d06417e91ecb387f`.

`vp9-profile0-stationary-parallel.ivf` repeats the same 128×96 source as
`vp9-profile0-stationary.ivf`, with `-error-resilient 0 -frame-parallel 1`.
Three ordinary inter packets refresh entropy context zero and have 21 skipped
NEARESTMV blocks using LAST. FFmpeg 9.1 strict and libvpx 1.15.0 agree on all
73,728 visible YUV samples, raw MD5 `3e450e7e08953612eee6f85c52660b61`.
The 3,643-byte IVF has SHA-256
`37ff3c77ba3c9e67e57c9c8ed7cdc2bb9b210cf8a4c3e379bf4de625213a068f`.

`vp9-profile0-stationary-contexts.ivf` is an independently range-coded 16×8
conformance clip. The ordinary key refreshes context zero with a skip probability
of 230 instead of 192. Inter pictures publish skip and inter probability changes
to context two, use an update without publishing it, select an unchanged
context three, and reset all contexts on an error-resilient frame. A separately
truncated inter packet tries to replace context two and all eight references.
The eight valid pictures match all 1,536 visible YUV samples in FFmpeg 9.1
strict and libvpx 1.15.0, raw MD5 `b8a24b9e33b5b90ed627a72133cb9d74`.
The 289-byte IVF has SHA-256
`07214f486304bc7692cdf1820e43c02470fa2589024d1a9ef8e3f65deb04f9bc`.

`vp9-profile0-stationary-switchable.ivf` starts with a conventional
24×24 lossless libvpx key encoded from FFmpeg's `testsrc2=size=24x24:rate=1`.
Eight independently range-coded stationary P packets follow. Their
filters exercise all four contexts and all three choices, before motion
on 4×4 subblocks and after motion on 8×8 blocks. The sequence publishes
filter changes in context two, reuses them after a fixed-filter frame,
applies a local update without refreshing, selects context three, and
resets every context on an error-resilient frame. One P frame is lossy
with no residual and another uses high-precision motion syntax with a
two-byte lossless header. FFmpeg 9.1 strict and libvpx 1.15.0 software
agree on all 7,776 visible samples, raw YUV MD5
`f9160d5ffd0e43d84b19d5135fa5d866`. The 1,024-byte IVF has SHA-256
`254f1de94250ee02ed8bd3549b9a400f706b48a005ad6605b8f5e3b935a36845`.

`vp9-profile0-stationary-multitile.ivf` repeats a 513×193 crop of FFmpeg's
`testsrc2=size=514x194:rate=1` four times. FFmpeg 7.1.5 with libvpx-vp9
uses `-lossless 1 -threads 1 -deadline good -error-resilient 0
-frame-parallel 1 -cpu-used 2 -g 60 -lag-in-frames 0 -tile-columns 1
-tile-rows 1`. Every picture contains four tiles with clipped right and
bottom superblocks. Each P picture has 37 skipped NEARESTMV blocks
using LAST. The first P picture updates three probabilities, including
skip context one from 128 to 7, and the next two P pictures use two-byte
compressed headers. FFmpeg 9.1 strict and libvpx 1.15.0 agree on all
595,468 visible samples, raw YUV MD5 `05e4cabbef03f4fc4c6e9538d3e7ffff`.
The 11,962-byte IVF has SHA-256
`0ea5a8dca73045e8fbbf5b573616a588c3e401b599dae160a4c87877eb59a18c`.
Tests omit the last tile or declare an empty earlier tile and check that
the decoder still presents the previously retained surface. A separate
test changes active color range with a hidden intra picture and checks
that the next P picture takes the new range while the older surface keeps its own.

`vp9-profile0-stationary-nonparallel.ivf` and
`vp9-profile0-stationary-nonparallel-multitile.ivf` repeat the same
128×96 and 513×193 sources as the corresponding frame-parallel fixtures
with `-frame-parallel 0`. Their P frames refresh a context with backward
entropy adaptation. The four-tile clip aggregates counts at clipped
right and bottom superblocks, including implied split partition symbols.
FFmpeg 9.1 strict and libvpx 1.15.0 agree on all 73,728 and 595,468 visible
samples, raw YUV MD5 `3e450e7e08953612eee6f85c52660b61` and
`05e4cabbef03f4fc4c6e9538d3e7ffff` respectively. The 3,643-byte and
11,963-byte IVFs have SHA-256
`4829cd5431acf1dbca592b7f56f63f6a8ad68837e724295770b3a7fea86f0b57` and
`058747cd1754963a64458f2c380f5b05c33d484ec6c31775d2714792bfce43e8`.

`vp9-profile0-stationary-adaptation.ivf` reuses the 24×24 libvpx key
from the switchable fixture with independently coded P packets. These
pictures exercise forward probability changes followed by backward
adaptation from the saved context, fixed and switchable interpolation,
multiple sub-8×8 motion modes, refreshing and nonrefreshing frames, and
an error-resilient reset. A separate truncated P tries to change the
entropy context and all eight references. The valid pictures agree
between both independent decoders on all 7,776 bytes, raw YUV MD5
`f9160d5ffd0e43d84b19d5135fa5d866`. The 1,034-byte IVF has SHA-256
`933fcad1de79666911ec7a6c9351892c99a210e03e9cf444e9b273c59687e773`.

`vp9-profile0-lossless-inter-one.ivf` and
`vp9-profile0-lossless-inter-planes.ivf` use the 128×96 testsrc2 source
from the stationary fixture. Five input pictures alternate edits and
repeated samples. FFmpeg 7.1.5 with libvpx-vp9 uses
`-lossless 1 -threads 1 -deadline good -error-resilient default -cpu-used 2
-g 60 -lag-in-frames 0 -aq-mode 0 -tile-columns 0 -tile-rows 0`.
Both edited P pictures use only zero-motion NEARESTMV and LAST. The
first fixture changes luma, while the second changes all three planes
and reaches a nonempty transform neighbor context. FFmpeg 9.1 strict
and libvpx 1.15.0 software reproduce all 92,160 visible samples in each
file, raw YUV MD5 `2a4c1fc2eda90d3e193e09426eed4b59` and
`1b8cef3fa93ff357a56c630101e605e5`. The 3,700- and 3,734-byte IVFs
have SHA-256
`a6226bb5bd25b8938782cfca8f2c1751ee5f691cec2b19e23991c1b7217d12b8` and
`15412c34136cee459a3de1a42760bf2f6c45c37a15f5997fe2c37511b3e17a53`.

`vp9-profile0-lossless-inter-directed-empty.ivf` uses the 24×24 libvpx
key from the stationary switchable fixture with independently coded
lossless P packets. The edits update the first inter coefficient
probability of each plane type and then code signed DC on all planes.
The first repeat signals a nonskip block whose transforms all have
zero EOB. Both reference decoders agree on all 4,320 visible samples,
raw YUV MD5 `019eb2488a118327e511f2d29d0d954a`. The 849-byte IVF has
SHA-256 `3d2a368d7a66082a5f088a422f4939a9df94e7b113740b866160ebd8ddcf0bb0`.

`vp9-profile0-lossless-inter-ordinary.ivf` encodes the same 128×96
edited and repeated pictures as the resilient separate-plane fixture. The
encoder uses `-error-resilient 0 -frame-parallel 1` with the other settings
above. All four P pictures use ordinary frame-parallel context refresh
with a two-zero-byte compressed header. Each edited picture has four
nonempty 4×4 transforms across the three planes. FFmpeg 9.1 strict and
libvpx 1.15.0 software agree on the 92,160 source samples with raw YUV MD5
`1b8cef3fa93ff357a56c630101e605e5`. The 3,722-byte IVF has SHA-256
`492cfdf1511c0e5ef819472a6b2ad541c9cd069eadc4152880b048569a4213f3`.

`vp9-profile0-lossless-inter-contexts.ivf` updates the inter coefficient
probabilities in the 24×24 libvpx key from the switchable fixture, keeping
the original key tile. Its independently authored inter pictures exercise
parallel refresh, local forward updates, backward adaptation of an all-skip
picture, lossy all-skip forward updates for the 4×4 model, and resilient
reset. A truncated packet and one with backward adaptation derive from the same syntax.
FFmpeg 9.1 strict and libvpx 1.15.0 software agree on 10,368 visible
samples, raw YUV MD5 `e2a45aa15833eea6802644481a423ca4`. The 1,115-byte
IVF has SHA-256
`88ae0e67ac262da024b5e022680a5b60443069624e97d3f7a7957812171f6d2c`.

`vp9-profile0-lossless-inter-crop.ivf` uses the same stock encoder
settings on a 129×97 crop of `testsrc2=size=130x98:rate=1`. Its first P
uses a clipped intra block at the edited corner. The two references
agree on the decoded stream, whose five picture digests the test checks. The 3,970-byte IVF has SHA-256
`32ac0842dee8f7477faecab8fe9932eeeb9f0852c1bb5f2f8a19326b8ce7ba85`.

The `vp9-profile0-inter-*.ivf` clips cover general motion. FFmpeg 6.1.1 with libvpx 1.14.0 encodes all
but the resized one from `testsrc2` with a growing `rotate` and temporal `noise`. Libvpx decodes the
expected samples, of which the test keeps one MD5 of all displayed pictures.

| Fixture | Pictures | Coverage and distinct settings | SHA-256 |
| --- | --- | --- | --- |
| `inter-odd` | 21 of 99×75 | `-crf 34`; subsample motion past clipped edges | `96504794a3096bbd1bafed706920a7f600bcb263dce578640b73d9731fba35b7` |
| `inter-compound` | 30 of 96×80 | two passes, `-crf 36 -auto-alt-ref 1 -lag-in-frames 16`; hidden references and averaged predictions | `0e9a3cfd2fb3203baf938738ba378e2bf61a90dcf0401fe29f553660823b83dc` |
| `inter-multitile` | 6 of 520×200 | `-crf 50 -tile-columns 1 -tile-rows 1 -aq-mode 1` | `4c17ed397435adb747b8b0cbb3311e84f903646c9b4c7dcf74d9b21b27f777cf` |
| `inter-segmented` | 21 of 96×64 | `-deadline realtime -cpu-used 6 -b:v 60k -aq-mode 3`; predicted segment maps | `4e9c686830bcda2e9877912b61f4cf2534afda4c9380a7c8d65f0a0bd2097f1a` |
| `inter-resize` | 20 | one key and four size changes without another, 175×143, 96×80, 161×97, 88×72 and 128×96, through the libvpx encoder interface on a procedural texture | `a351511f21ad12b73a8676dc32aa583fa5ce523db5fe7babdcd9824927ef2f62` |

The other profiles have clips of eight 98×74 pictures. FFmpeg 6.1.1 with libvpx 1.14.0 encodes each
from `testsrc2=s=99x75:r=25:d=0.32,rotate=0.03*n,noise=alls=5:allf=t:all_seed=7` with
`-threads 1 -deadline good -cpu-used 1 -b:v 0` and bit-exact flags. Libvpx decodes the expected native
samples, and FFmpeg's own decoder agrees.

| Fixture | Format and quality | Bytes | SHA-256 |
| --- | --- | --- | --- |
| `vp9-profile1-inter-422.ivf` | `yuv422p`, `-crf 40` | 6,747 | `35b05be4d382e9f2bbcf236e864ecb9dd08ba3aabc7ebed26becbb546c0abc13` |
| `vp9-profile1-inter-440.ivf` | `yuv440p`, `-crf 40` | 6,680 | `d552b18dc4742c69b62998f9d1646e731351f713ebeaf7a6f959d216572ff1af` |
| `vp9-profile1-inter-444.ivf` | `yuv444p`, `-crf 40` | 7,978 | `5fee7d6df93c753e00be70a0d6228f310f4115a2b968b2fdfec01819361dd719` |
| `vp9-profile2-inter-10.ivf` | `yuv420p10le`, `-crf 30` | 10,399 | `496f26b93e5e1c5ebd696174023dd1bfd9f9aa2a04ccadc110e54af7df91cf06` |
| `vp9-profile2-inter-12.ivf` | `yuv420p12le`, `-crf 12` | 27,275 | `68535e1f0c5d7a47e75cd9d617a8f1d0ce89ddc5504ebe47e99a1de8fc8eac8e` |
| `vp9-profile3-inter-422-10.ivf` | `yuv422p10le`, `-crf 40` | 6,662 | `13b0d5191c92013f00199c36602ff0a3c1eb83b8ba37713869f8f7fbc4f84a34` |
| `vp9-profile3-inter-440-10.ivf` | `yuv440p10le`, `-crf 40` | 6,725 | `7201fcd58a4b7f26e763b83897afbf8f80653067e652b59ec370d50f87bd948c` |
| `vp9-profile3-inter-444-12.ivf` | `yuv444p12le`, `-crf 40` | 8,049 | `a75421b4dd51d2c3fb74764be80d8780d4351a91f3f4387f0f131281dc4c7509` |

`vp9-deep.webm` (10,736 bytes, SHA-256
`65caf728bfd661ea92904d3419d8e507a4e48e49b47b8dc844fcddfc03289f73`) holds the packets of
`vp9-profile2-inter-10.ivf`, and `vp9-422.mp4` (7,419 bytes, SHA-256
`864c3d46a07900fa8a8e2d9695a19438801f6296bab93676e1c1c035972a02d6`) those of
`vp9-profile1-inter-422.ivf`. FFmpeg 6.1.1 copied both with `-c copy -fflags +bitexact`.

`vp9-profile3-inter-resize.ivf` resizes 10-bit 4:2:2 pictures like `vp9-profile0-inter-resize.ivf`,
with two pictures per size at 220 kbit/s. Libvpx decodes the expected samples; FFmpeg's own decoder
differs from it on scaled references. Its 26,253 bytes have SHA-256
`42cefff14814b4e27ab11cb3f468c6e6230c68ee7556443a462cf0914df24562`.

`vp9-profile0-lossless-segmented.ivf` is `vp9-profile0.ivf` with a header that adds one segment whose
absolute quantizer index is 30 to its lossless base, which keeps the lossless transform but scales its
coefficients. Libvpx and FFmpeg agree on the picture. Its 2,554 bytes have SHA-256
`af5f51fbec7e5705f0c8f073da6d880887f2238764e058fbe25aa1eb49620e57`.

These files and their procedural sources use the repository's licence.

`vp9-profile0-key-multitile-lossless.ivf` is a 512×193 lossless key with two
tile columns and two tile rows. Its source is FFmpeg's
`testsrc2=size=512x194:rate=1` cropped by one luma row. FFmpeg 7.1.5 with
libvpx-vp9 encodes it with `-lossless 1 -threads 1 -deadline good -cpu-used 2
-g 1 -tile-columns 1 -tile-rows 1 -aq-mode 0`. FFmpeg 9.1 strict and
libvpx 1.15.0 agree on all 148,480 visible samples, raw YUV MD5
`befc6d19f6130a7153cd42ff8c113d19`. The 10,919-byte IVF has SHA-256
`cfaf1d3d26f926bd54d686b8de75a2ca3565c0a926b7ddada48a19ec12908d9e`.

`vp9-profile0-key-multitile-lossy.ivf` uses a procedural 513×193
`yuv420p` texture and the same two-column, two-row libvpx layout with
`-b:v 0 -crf 17` in place of lossless. The encoded loop filter level is
zero and the test also decodes the key with a level of 24. Both references
agree on all 148,867 visible samples per picture. Their YUV MD5 values
are `41f6a5d5324fc9153e18800341361627` and
`27e5b88d2da213786565d6f9d9ce17bf` respectively. Filtering changes
8,055 samples, including luma and chroma immediately adjoining both tile
seams. The 92,417-byte IVF has SHA-256
`bda32f516aca6a4ce3db428fee4a103c51927e185e8c0ee4d10890e561fa5738`.

`vp9-profile0-four-tiles.ivf` is a synthetic 512×192 Profile 0 key picture from FFmpeg
7.1.5-0+deb13u1 with libvpx-vp9 and `testsrc2=size=512x192:rate=1`. The encode uses
`-pix_fmt yuv420p -threads 1 -deadline good -cpu-used 2 -g 1 -crf 34 -b:v 0 -aq-mode 1
-tile-columns 1 -tile-rows 1`. FFmpeg `trace_headers` reports base quantizer 43, segmentation,
a 161-byte compressed header and two rows of two tiles. A strict FFmpeg decode yields raw YUV
MD5 `5e2c805fe22660b3c3d54df792c4f2a2`. The IVF is 5,982 bytes, SHA-256
`31dbc13e248f8daa7cff643c83311da13d44a6cd68cecb77f412db3d7eecf49d`.

`vp9-profile0-neutral-8x8.ivf` is a synthetic 8×8 `yuv420p` picture with every sample
set to 128. FFmpeg 7.1.5-0+deb13u1 with libvpx-vp9 encodes it using `-lossless 1
-deadline best -g 1 -threads 1`. The key picture's single skipped DC block reconstructs
all 96 samples with FFmpeg YUV MD5 `817dbf600caced6f1556c6690595f08f`. The IVF is
66 bytes, SHA-256 `1e77e0e4758f47f271d13c15c0a28be2e780bf095a3e2d6174842ac98660d55c`.

`vp9-profile0-neutral-crop.ivf` uses the same encoder command and sample value with
odd 137×73 dimensions. The picture spans three by two superblocks. The decoder compares
all 15,107 visible luma and chroma samples to FFmpeg YUV MD5
`b2a90a0a8965d89388f8bfb527926082`. The IVF is 72 bytes, SHA-256
`8bb71f7b56c3347016e89dad06b913cfb56e70eb2cde93f9281f322afe27977d`.

`vp9-profile0-lossless-odd.ivf` uses the same lossless command as the neutral fixtures
on odd 137×73 `yuv420p` input. The source values, reduced modulo 256, are
`11*x + 7*y + 3*(x xor y) + x*y` for Y, `19 + 11*x + 31*y + (x*y mod 97)` for Cb,
and `211 + 13*x - 17*y + (x*y mod 67)` for Cr. A strict FFmpeg 7.1.5 decode reproduces
all 15,107 source samples with MD5 `dc1cb4b959f404a2fef1446ce2410345`.
The IVF is 15,979 bytes, SHA-256
`d0abc618c703bb25c663a5f58dea16c0289cf63cb6f90e104ee8ca1e1ccb0d71`.

`vp9-profile0-lossless-640.ivf` uses FFmpeg 7.1.5-0+deb13u1 with libvpx-vp9 and
`testsrc2=size=640x360:rate=1`. The encode uses one frame, `-pix_fmt yuv420p -lossless 1
-row-mt 0 -tile-columns 0 -tile-rows 0 -deadline good -g 1 -threads 1`. FFmpeg 9.1
produces 345,600 visible YUV samples, MD5 `4a00a383b2f92d153fe427660c80baea`.
The 17,870-byte IVF has SHA-256
`bf96c96d2d78cc0d166c3b4c0d4fba49438b4ec1cac75d691d861874cd92ece9`.

`vp9-profile0-lossy-tx4.ivf` and `vp9-profile0-lossy-tx4-texture.ivf` are single
Profile 0 key pictures from the libvpx 1.15.0 software encoder. Both use `VPX_Q`
with minimum, maximum and CQ quantizers set to 7, one worker, no lag, `cpu-used=0`,
`VPX_DL_GOOD_QUALITY`, and a forced key picture. Adaptive quantization is disabled
and `VP9E_SET_DISABLE_LOOPFILTER` is set to 2. FFmpeg identifies base quantizer
index 28, one tile and filter level zero for both files.

The 8×8 source uses four 4×4 luma cells with DC levels `[141,88,188,155]` and
multipliers `[6,3,2,4]`, in raster order. Each luma sample is
`(cellDc + ((3*x) xor (5*y))*cellMultiplier) mod 256`. The 96×64 source uses the
same formula, with all DC levels sampled from `[20,230]` and then all multipliers
from `[1,7]` using Python `random.Random(12)`. For both sources, the same random
stream supplies the Cb then Cr samples from `[32,223]` after those luma cell
parameters. Both use planar `yuv420p`.

- `vp9-profile0-lossy-tx4.ivf` is 163 bytes, SHA-256
  `6c9ab43904098a087533c459cbfb0046a112fd2374a8054906a9896847120bfe`.
  The four 4×4 luma blocks use all four combinations of DCT and ADST. Strict
  FFmpeg raw YUV MD5 is `20d8bef1967a3b622cacc08908975996` for all 96 samples.
- `vp9-profile0-lossy-tx4-texture.ivf` is 6,669 bytes, SHA-256
  `99a7bd052ccaaf9f24cfb133242aa4cb7732b6e18e5d71c557225babee08eb89`.
  The picture selects only 4×4 transforms and uses a 161-byte compressed header.
  Strict FFmpeg raw YUV MD5 is `cb9c5450a7fb61df3e8b8d75a9744551` for all 9,216 samples.

`vp9-profile0-lossy-tx8.ivf` uses the same encoder controls with quantizers set to
8. The 8×8 input uses the Y, Cb and Cr formulas of the lossless odd fixture. Its
luma block selects an 8×8 transform. FFmpeg 9.1 decodes all 96 visible samples
with MD5 `649390048b4c5dc0f8d57126e5e0a40c`. The IVF is 108 bytes, SHA-256
`411001898b973d6125b291be51856d97bba28bb206f2464e3fc9d9ac3484a769`.

The 32×24 and 97×65 input patterns use the same seeded luma cell and chroma
sample generation as `vp9-profile0-lossy-tx4-texture.ivf`. The encoder controls
are unchanged except for the quantizer, set to 7 and 2, respectively. Their
single unfiltered tiles use both 4×4 and 8×8 transforms. The odd dimensions
exercise clipped prediction and chroma edges.

- `vp9-profile0-lossy-tx8-texture.ivf`, 951 bytes, SHA-256
  `d7223f259abafc5383c13dc92be70b53627e2a4d3aa9ad4bf45bf3719d85a3d6`.
  The 1,152 visible samples have MD5 `61ccc2c47e34630e11851986a15402de`.
- `vp9-profile0-lossy-tx8-odd.ivf`, 8,566 bytes, SHA-256
  `66b96a757843de727014c6ebb7bdf7542f1d69b081aed36681626395a349ae50`.
  The 9,539 visible samples have MD5 `a1589748a7a4e8ba2057177b77905aac`.

The loop-filter tests reuse `vp9-profile0-lossy-tx4-texture.ivf` and set only the
six uncompressed loop filter level bits to 24 and 32. Strict FFmpeg 9.1 decodes
change 157 and 335 visible samples from the original unfiltered picture and
produce raw YUV MD5 `14069ea97677eaa528995e2e397b70f0` and
`f774ab4f102f7374e2c9169695f3495d`, respectively.

`vp9-profile0-lossy-tx8-chroma-clip.ivf` is a synthetic 65×24 Profile 0 key
picture with two skipped DC prediction blocks. It retains the compressed header
from `vp9-profile0-lossy-tx8.ivf`, changes the dimensions and replaces the tile
with the four bytes `0d9b0000`. The 64×32 left block crosses the bottom edge.
The 16×32 right block crosses both the right and bottom edges, and its 8×8
chroma transforms span a clipped 1×3 grid of four-sample cells. Strict FFmpeg
9.1 decodes all 2,352 visible samples to 128, raw YUV MD5
`f3857106089bf142600fca58ab114eee`. The IVF is 68 bytes, SHA-256
`cbf5d48121bc69aa3755a55de2280a0bf2ddb712c7aec8bd106caa98eab0aa44`.

`vp9-profile0-lossy-tx8-bench-512.ivf` and `vp9-profile0-lossy-tx8-bench-odd.ivf`
are procedural textures encoded as single-tile Profile 0 keys by libvpx 1.15.0.
Both use one thread, quantizer 17, zero encoder lag and loop filter level zero.
The 512×288 picture uses random low-frequency cosine bases in adjacent 8×8 cells
with seed 7 and encoder speed 0. The 319×193 picture uses diagonal cosine bands
and offsets with seed 109 and encoder speed 3. They exercise 3,456 and 1,375 AC
8×8 DCTs, including coefficients outside the packed path's range. FFmpeg 9.1
produces 221,184 and 92,607 visible samples with MD5 `3d35652873084c13871ef260f4c0554c`
and `861ea39cd50d9ca8304e201a7ad9ec50`. SHA-256 values are
`8975aafb7cfd39ffbde319100ad70958ce62e24ac8095625d15ac0783788fa45` and
`7c8bd26d043f795662c53c7c896e81cc510d359fc89f71e2cfbd2fd072b30363`.

`vp9-profile0-segmented-absolute-skip.ivf` is a synthetic 64×64 Profile 0 key
with 32×64 vertical partitions and fixed 16×16 transforms. Segment zero sets
absolute quantizer 147 over the picture's base 43. Segment one codes its skip
flag in the segment data. FFmpeg 9.1 and libvpx 1.15.0 agree on all 6,144 samples,
MD5 `796165c405665d92d1d86222d7e61fce`. Its SHA-256 is
`c0314d5d6f33ec074791e86cabe437246603d84f01c9169818ff39ac2624197d`.
`vp9-profile0-segmented-absolute-filter.ivf` adds a segment filter level of 17
while the picture filter level stays zero. Both references produce the same
unfiltered samples. SHA-256
`ec23bb25a81757fc7622a414804dd3073cbb5e32eb085f2f0f2b71ffba9d50da`.

Three synthetic 65×24 Profile 0 keys exercise segment loop filter levels on a
clipped chroma edge. They use 4×4 transforms and DC prediction. A skipped
64×32 left block uses segment zero. A 16×32 right block uses segment one and
codes only the first Cb transform's DC coefficient. FFmpeg 9.1 and libvpx
1.15.0 agree byte for byte on all 2,352 visible samples.

- `vp9-profile0-segmented-filter-absolute-odd.ivf` sets absolute levels zero
  and 24 at picture level 24. It changes 44 Cb samples from the unfiltered
  picture. Its raw YUV MD5 is `0760e82331589a7826ee8d82076e0bb8` and its
  85-byte IVF SHA-256 is `0cbf0307a6e86e1f4bed344461d7841219c7e68c000109045a5602d5e615fab4`.
- `vp9-profile0-segmented-filter-absolute-zero-edge.ivf` swaps the absolute
  levels so the positive-side segment suppresses the filter. Its raw MD5 is
  `bc8a12c9e591fe7a43b58b2be43fd161`, the same as clearing the picture level
  in the first fixture. Its 85-byte IVF SHA-256 is
  `5755a6c91da54e646d28a71a13aea09ff6de0016fe11b88973433c4684257ccf`.
- `vp9-profile0-segmented-filter-delta-odd.ivf` sets picture level 31, segment
  deltas −31 and 12, and intra reference delta 1. The effective levels are 1
  and 44. Its raw MD5 is `0760e82331589a7826ee8d82076e0bb8` and its 86-byte
  IVF SHA-256 is `23af36d495ed2abcedb574dbd160c5914b7d0feaf51c6e89b27c8bde02243e0e`.

`vp9-profile0-segmented-filter-multitile.ivf` reuses the 513×193, four-tile
lossy picture with a picture level of 24. Seven aligned bytes add absolute
segment filter levels 44, 9 and 17 without changing the tile payload. The
unchanged segment map selects segment zero throughout. FFmpeg 9.1 and libvpx
1.15.0 agree on all 148,867 samples. Its raw MD5 is
`37dfa652b614d32caef538e674d839d5`, with 43,631 samples changed from
using picture level 24 without segmentation. The 92,424-byte IVF SHA-256 is
`1ce2df00ed58f854f69f8d0d9c546aed378f25ce7ace4e3d9ba2ce0c0f606e79`.

`vp9-profile0-segmented-filter-multitile-map.ivf` reuses the adaptive
quantization map and tile payload of `vp9-profile0-four-tiles.ivf`, crops the
visible size to 511×191 without changing the 64×24 coded MI grid, and adds
seven bytes of segment filter data. The picture loop level is 24. Across the
existing coded map, the new segment levels are 0, 12, 24, 32, 40, 48, 0 and 60
before the intra reference delta. FFmpeg 9.1 and libvpx 1.15.0 agree byte for
byte on all 146,753 visible samples, raw YUV MD5
`069c6b93d5ce2e0b8aa64bcc5c18018e`. Substituting any of the seven individual
strengths for the entire map while preserving quantization changes at least
2,252 visible samples. The 5,989-byte IVF SHA-256 is
`fa6574d8836b4a5f6aadc39082153328503a8a9162d4590bf0b66a5262cc069a`.

`vp9-profile0-lossy-dc-grid16.ivf` is a procedural 448×320 Profile 0 key. Python
`random.Random(74163)` chooses constant values from 48 through 207 for 16×16
cells in each plane. libvpx 1.15.0 encodes it with one thread, one tile, quantizer
12, no lag and filter level zero. Its 831 DC-only DCT blocks decode to 215,040
samples matching FFmpeg 9.1 and libvpx 1.15.0, MD5 `3cbe3af4b988be4f5934ad3267a7a368`.
The 1,142-byte IVF has SHA-256 `103bbdca394d6600fb8880e9a8dd4a5ba5400b45b7ccd7a9e450dc9e1cb394ab`.

`vp9-profile0-lossy-tx16-sparse.ivf` and `vp9-profile0-lossy-tx16-dense.ivf`
are 448×320 procedural Profile 0 keys. Adjacent 16×16 cells use random offsets
and separable cosine modes. The sparse input uses seed 234 and the first two
modes. The dense input uses seed 736, six modes, crossed cosine texture and a
small periodic term. libvpx 1.15.0 encodes both with speed 0, quantizer 12, one
thread, one tile, no lag and filter level zero. Each has 840 AC 16×16 DCTs.
FFmpeg 9.1 and libvpx 1.15.0 agree on all 215,040 visible samples per fixture.
The packed MD5 values are `fe113a10e6627ec0703285beb3c41b7b` and
`da0a209708881b2ebe72f7581cae39c8`. The IVF SHA-256 values are
`ae3b7d9d7f8dc6bd8eb2b727f17f28dbb103f85bbda0618c10f68365da03d65a` and
`1e7d8adf0d6636e758984d682c622c5adf5796cae9573777f4e3f4db2d21bba5`.

`vp9-profile0-lossy-tx16-modes.ivf` and `vp9-profile0-lossy-tx16-odd.ivf` are
synthetic profile-zero key pictures. They use VP9 boolean coding with one unfiltered
tile, quantizer index 255, zero quantizer deltas and no segmentation. Their residuals
use signed quantized values from -2 through 2. FFmpeg 9.1 (`AV_EF_EXPLODE`) and
libvpx 1.15.0 software decoders agree on every visible sample.

- `vp9-profile0-lossy-tx16-modes.ivf` places DC, vertical, horizontal and true-motion
  modes in four 32×32 coding blocks on a 49×49 picture. It exercises all four luma
  transform pairs, all three 16×16 scans, DC-only and AC residuals, and a compressed
  update of the 16×16 luma end-of-block probability. Its 3,651 visible samples have
  MD5 `0a9bc0d73a5eef4c71ac639d801a35b6`. The IVF is 236 bytes, SHA-256
  `e2ccfdf4e937b35f72de56be392099409abc00ee1860c3848f876cf4a766e5e9`.
- `vp9-profile0-lossy-tx16-odd.ivf` places two 64×32 coding blocks on a 33×33 picture.
  The last visible row and column of 16×16 chroma transforms extend into padded
  storage. Its 1,667 visible samples have MD5 `58207fcaea706d2dfbcdb010e2178d1a`.
  The IVF is 165 bytes, SHA-256
  `4aae04738c01fc5c736912e9318ab4b3884ea66532e95c4a09967084773e09c1`.
- `vp9-profile0-lossy-tx32.ivf` is a skipped 64×64 coding block with DC prediction
  and 32×32 luma transforms on a 33×33 picture. FFmpeg produces neutral samples in
  all three planes, with raw MD5 `c67b40cf211af9669d773da9f40dcbc1`. The IVF has
  SHA-256 `d6c9ac9fb8422d7ae15fddd3a4206503aa31a8d686aba73148628da91086f5cf`.

`vp9-profile0-lossy-tx32-odd.ivf` places a 64×64 coding block on a 33×49 picture.
It uses true-motion luma and diagonal chroma prediction with 32×32 DCT in all three
planes. Signed coefficients reach scan index 1000 and odd quantizers exercise
prescaling. FFmpeg 9.1 and libvpx 1.15.0 agree on all 2,467 visible samples, MD5
`a1afa1c2ab3204dd7a0a8ba5dec419a0`. The 210-byte IVF has SHA-256
`e14afac377eecc58a51e60c6d0725cce1f9d900eb3936b390ecd8c9078c97d34`.

`vp9-profile0-lossy-tx32-filtered-tile.ivf` stores four clipped 64×64 blocks in a
97×97 picture. 32×32 transforms use DC prediction and alternating signed DC
residuals. The level-24 filter changes 6,726 visible samples, including 2,892
beyond the write span of an eight-sample filter. FFmpeg 9.1 and libvpx 1.15.0
agree on all 14,211 visible samples. The active and level-zero MD5 values are
`f72540093b1e165a21830d0042af324e` and `9766f955fa90ec86a1e8513f5cd8446a`.
The 88-byte IVF has SHA-256 `3b37db09e841261055c5311c0939a81a743d298c66b62f0c9478fce19aaa9d82`.

`vp9-profile0-lossy-tx4-filtered-odd.ivf` is a synthetic 65×24 Profile 0 key
picture with only 4×4 transforms and loop filter level 24. A 64×32 left block
skips all residuals. The clipped 16×32 right block uses DC prediction and codes
only the first Cb transform's DC coefficient. FFmpeg 9.1 and libvpx 1.15.0
produce identical values for all 2,352 visible samples, with raw YUV MD5
`0760e82331589a7826ee8d82076e0bb8`. Clearing the same six loop-level bits yields
`bc8a12c9e591fe7a43b58b2be43fd161`. The input activates filtering on 44 visible
samples while preserving the clipped group's internal horizontal edge. The IVF is
72 bytes, SHA-256
`87a36ba6072fdda0feed9e4b20db78b4d7d5b306862e95f9ac84170ecb4651ed`.

`vp9-profile0-lossy-dc-grid4.ivf` and `vp9-profile0-lossy-dc-grid8.ivf` are
procedural 320×192 Profile 0 keys. The luma samples are constant within 4×4 or
8×8 cells and each chroma plane uses 4×4 cells. For each picture, Python
`random.Random(147 + cell_size)` chooses one value from 40 through 215 per cell,
starting with luma and continuing through Cb and Cr in raster order. libvpx
1.15.0 encodes each picture with one thread, `VPX_Q` at 9, `cpu-used=0`, and no
lag, loop filter or segmentation. Strict FFmpeg 9.1 software decode yields
92,160 visible samples in each case.

- The 4×4 grid IVF is 6,828 bytes, SHA-256
  `b2f9ebc1d32939eb244c1a96501a71a26ffa87ae2928d2fbf02a1ff5a74a9e0f`.
  Its packed YUV MD5 is `7e8a2201f8895a981c0122c5c4400d64`.
- The 8×8 grid IVF is 3,643 bytes, SHA-256
  `1ca0d33f829e75b0914e9bb8bfbe011d4d5c5a8a4d682ec21b1f3e1b5cac93dc`.
  Its packed YUV MD5 is `e8137847159f7a79fcd5400a4a9405b3`.

The mixed-transform filter test sets level 24 in the existing
`vp9-profile0-lossy-tx8-texture.ivf` and `vp9-profile0-lossy-tx8-odd.ivf` packets.
The 32×24 control allows 8×8 transforms but selects 4×4 throughout luma.
The 97×65 picture uses both transform sizes in luma and exercises the clipped
chroma mask. FFmpeg 9.1 and libvpx 1.15.0 agree byte for byte, with raw YUV MD5
`72d5707fbf253af727bcbdf7bb67fc48` and `0f5866f1e5701f25589d30f4f59a04b4`.
Filtering changes 6 and 177 visible samples from the original packets,
respectively.

The 16×16 filter tests set levels 24 and 32 in the existing
`vp9-profile0-lossy-tx16-modes.ivf` and `vp9-profile0-lossy-tx16-odd.ivf` packets.
The 33×33 picture leaves only four coded chroma samples on the far side of the
last horizontal and vertical filter edges. FFmpeg 9.1 and libvpx 1.15.0 agree
byte for byte at both levels.

- The 49×49 picture has raw YUV MD5 `9a231355ee3f10e1a6eea73049380c7c`
  and `1b0689140cd7b202dfc61696aa7c3b74`. Filtering changes 688 and 706
  visible samples from level zero, respectively.
- The 33×33 picture has raw YUV MD5 `6502743cb63dfd75ca6108e676fdb4fa`
  and `e677f65f1fb28aa164bfa18d42f3717f`. Filtering changes 114 and 143
  visible samples from level zero, respectively.

These fixtures exercise VP9 headers, probability updates, partition bounds and key block
modes. The show-existing fixture is a valid FFmpeg-accepted stream assembled from one libvpx packet
and a synthetic VP9 header. The generated fixtures and their source use the repository licence.

`ffmpeg-h264-aac-5.1.mkv`, `ffmpeg-h264-ac3-5.1.mkv`, and
`ffmpeg-h264-eac3-5.1.mkv` combine the repository's synthetic H.264 fixture with the corresponding
six-tone audio fixtures documented by std/audio. FFmpeg `N-126262-g1019f8f036-20260824`
stream-copied the H.264 access units and muxed each audio stream into Matroska; it is a fixture
generator, not a build or runtime dependency.

- `ffmpeg-h264-aac-5.1.mkv` SHA-256: `c31573d33584b7e9b10efd651570eb67f148a0020dfd261c7a8a8ca69a11e854`
- `ffmpeg-h264-ac3-5.1.mkv` SHA-256: `84b5a44e6e0962d51f4dcd18fe1b5088c44dd3a31f2632099c8915f52748d861`
- `ffmpeg-h264-eac3-5.1.mkv` SHA-256: `6b5fcb7458b0b234165164d3b36f81862e6bc4ef3e087743f364e2c811842f0a`
- License: same as this repository.

`mkv-aac-codec-delay.mkv` is `ffmpeg-h264-two-aac.mkv` with track 1's Matroska `CodecDelay` set
to 23,219,954 ns by MKVToolNix. At 44.1 kHz this removes exactly 1,024 decoded AAC priming frames.

- SHA-256: `f015d034f3226285f969b6c3f15bd0f79b7985494f07ecb56c6c810940b3f560`
- License: same as `ffmpeg-h264-two-aac.mkv`.

The `ffmpeg-hevc-annexb-*` fixtures are synthetic 96×64 elementary streams made with FFmpeg
7.1.5 and libx265. The common encoder options are `-c:v libx265 -threads 1 -preset fast` and
`frame-threads=1:log-level=error:keyint=6:min-keyint=6:scenecut=0:repeat-headers=1:info=0`
in `-x265-params`. For each stream, use `-an -f hevc` and the following settings.

| Stream suffix | Input, profile and duration | Additional x265 parameters |
| --- | --- | --- |
| `main10` | `testsrc2=size=96x64:rate=30000/1001,format=yuv420p10le`, Main 10, 12 pictures | `pools=none:open-gop=0:bframes=2:b-adapt=0:aud=0` |
| `main` | `testsrc2=size=96x64:rate=24`, Main, 5 pictures | `pools=1:ctu=32:wpp=1:slices=2:open-gop=0:bframes=0:aud=1:vui-timing-info=0:sao=0` |
| `open-gop` | `testsrc2=size=96x64:rate=24`, Main, 72 pictures | `pools=none:open-gop=1:bframes=2:b-adapt=0:aud=0:log2-max-poc-lsb=4` |
| `radl` | `testsrc2=size=96x64:rate=24`, Main, 14 pictures | `pools=none:open-gop=0:bframes=2:b-adapt=0:aud=0:radl=2` |

The Main 10 stream contains two IDR groups and reordered B pictures. The Main stream uses
two slices per picture, disables SAO, and carries no VUI timing. FFmpeg 9.1's HEVC parser
and decoder read each stream to the reference 4:2:0 YUV planes in display order. The Main 10
reference keeps the original ten-bit samples in little-endian words. Reader tests compare
after rounding those samples to the eight bits the planar API returns.

The open-GOP stream has internal CRAs and leading RASL pictures and wraps the POC at 64.
The RADL stream has two IDR_W_RADL pictures. The `.sha256` references contain one 32-byte
SHA-256 per displayed picture, hashing Y, Cb and Cr in that order. FFmpeg's standalone
decodes starting at byte 1,636, 15,894, and 25,311 of `open-gop` match the full
stream's output from display ranks 6, 42, and 66. Starting at byte 1,633 of `radl`
matches its full
output from rank 4, including the two RADL pictures displayed before the IDR.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-annexb-main10.hevc` | 3,755 | `a7249e53dd6f1e136934af593da00acc3830c43b49759454e59c535a0eb4da60` |
| `ffmpeg-hevc-annexb-main10.yuv` | 221,184 | `9b2fd1324b1a59aa2c2e3bd7529e5fbf2b7ed7763a29e7b59599f351a1b578ce` |
| `ffmpeg-hevc-annexb-main.hevc` | 1,993 | `e949cc955e856578df36bf3d46b9cd27d36362189499a1dc128c8e7ae9455e81` |
| `ffmpeg-hevc-annexb-main.yuv` | 46,080 | `f65b6b8692e2f82b2d58def341d582674d7609fb7256beb1c8238a18ca8aa749` |
| `ffmpeg-hevc-annexb-open-gop.hevc` | 27,828 | `febc22cdfc36aa4a9e91514eb6d50e36893326fa8b92870877834c724fa4a759` |
| `ffmpeg-hevc-annexb-open-gop.sha256` | 2,304 | `e3419031c82036d018102bf76c4b6c6674f94dacfc22c4d8d7e8039626abf16c` |
| `ffmpeg-hevc-annexb-radl.hevc` | 5,409 | `9f143d69426c538d2e5beeadb7fc1005d20e13e0e412356a3de416c7e9eb73fe` |
| `ffmpeg-hevc-annexb-radl.sha256` | 448 | `d6437763c131c2a999be22b84159191e573b3b7b5fb105105db542611cda43bb` |


`ffmpeg-hevc-annexb-renewed-pps.hevc` combines three closed GOPs of six I/P/B pictures
with byte-identical VPS and SPS. Use `nullsrc=size=96x64:rate=24,format=yuv420p` and apply
`geq` with `lum=16+mod(5*X+7*Y+11*N+phase,220)`,
`cb=16+mod(3*X+9*Y+19*N+phase,224)` and `cr=16+mod(11*X+5*Y+17*N+phase,224)`.
Use phase 0 for six pictures and phase 66 for twelve pictures. Encode with the common
Main options above and `pools=none:wpp=0:open-gop=0:bframes=2:b-adapt=0:aud=1:qp=23`.
Set `weightp=0` for the first six pictures and `weightp=1` for the following twelve.
Concatenate the streams, normalizing each start code to four bytes. Remove the PPS before
the third IDR so it inherits the second GOP's PPS. Only `weighted_pred_flag` changes in PPS
ID zero. The first GOP ends at byte 7,089. FFmpeg 9.1's standalone start at the third IDR
with the active PPS gives the same six pictures as in the full stream. It also reproduces
the original hashes for a fourth GOP that restores the first PPS and for the first GOP
with the second PPS directly before its last B slice.
These fixtures use the same license as this repository.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-annexb-renewed-pps.hevc` | 20,787 | `873049b580c53c68b9675ab920daddd2526fbc7ab3e00069d90bf4ab7c845116` |
| `ffmpeg-hevc-annexb-renewed-pps.sha256` | 576 | `b93fb7434c620dcedc8cb0c09f450839f50672b206154c1b257917977c6b2a6d` |

`ffmpeg-hevc-annexb-cra-pps-tail.hevc` starts at byte 15,894 of the synthetic open-GOP
stream above. In each following PPS, the output-flag presence bit changes to one.
FFmpeg's `trace_headers` identifies the end of `slice_type` and the byte-alignment
marker in each slice. The new `pic_output_flag` equals one. Slice data stays intact
and the new headers are byte-aligned before applying emulation prevention. The PPS
before the last CRA (original byte 25,311) is omitted so that CRA inherits the new PPS.
The VPS and SPS are unchanged. The tail alone decodes to the original ranks 42–71.
Preceding the tail by the original bytes 0–15,893 and an EOS gives the same 68 FFmpeg
9.1 picture hashes as the unchanged PPS with EOS. The retained ranks are 0–37 and
42–71. Opening at the last CRA with the effective PPS gives the same final six hashes.
The tail uses the same license as the source fixture and reuses its SHA-256 reference.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-annexb-cra-pps-tail.hevc` | 11,934 | `f25c9eb43ef2ba879e5b2456ecbdc9d7393e73feb18ee645d7303dff87ea465d` |

A BLA with PPS renewal is derived from the same tail by changing the first CRA NAL
header byte (offset 88) from `0x2a` to `0x20`, giving BLA_W_LP. With the original prefix
and EOS, FFmpeg 9.1 preserves ranks 0–39 when `no_output_of_prior_pics_flag` is clear and
ranks 0–37 when it is set. Both cases retain ranks 42–71 and match a cut at the BLA.

The BLA tests reuse the FFmpeg 9.1 reference hashes above. Changing byte 25,398 of
`ffmpeg-hevc-annexb-open-gop.hevc` from `0x2a` to `0x20` makes the CRA at displayed
rank 66 a BLA_W_LP. The reference keeps control ranks 0–63 and 66–71. Opening
from byte 25,311 yields the same final six pictures. The original slice's
`no_output_of_prior_pics_flag` is zero.

The `bla-w-radl` and `bla-n-lp` streams derive from `ffmpeg-hevc-annexb-radl.hevc`.
The IDR_W_RADL header at byte 1,719 is changed to BLA. It adds POC LSB 16, an
explicit short-term set with one unused delta −4, and disabled temporal MVP.
The following five slices up to the next IDR shift their POC LSB by 16, respecting
byte alignment and emulation prevention. Their CABAC data stays the same.
`bla-n-lp` also removes the two RADL units of that group. FFmpeg 9.1 decodes the
14 original planes for `bla-w-radl`, and skips the original ranks 4 and 5 for
`bla-n-lp`. Seeking to byte 1,633 yields respectively 10 and eight exact pictures.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-annexb-bla-w-radl.hevc` | 5,411 | `2b52b1b4dd02e59c172bb5f13d2657ed9250d8f1aa64eaeae29eb5ddb1adf32d` |
| `ffmpeg-hevc-annexb-bla-n-lp.hevc` | 5,178 | `7a8b588e57ca5bdd4f1c704865ad21c3abe1d6719c0e79730d38c86955fea880` |

These fixtures use the same license as this repository.

The `ffmpeg-hevc-main444-*` fixtures contain nine synthetic Main 4:4:4 or Main 4:4:4 10
pictures with two closed IDR groups and interleaved I, P, and B pictures. The 8-bit
stream crops to 107x73 and independently varies Y, Cb, and Cr over space and time.
The 10-bit stream uses the default quantization matrices. FFmpeg 7.1.5 encoded both
clips with libx265 and remuxed each from MP4 to Annex B without re-encoding. It also
remuxed the 10-bit stream to Matroska, which FFmpeg 9.1 decodes to the same planes.

```sh
params='pools=none:frame-threads=1:log-level=error:keyint=6:min-keyint=6:scenecut=0:open-gop=0:bframes=2:b-adapt=0:repeat-headers=0:info=0:weightp=1:weightb=1:tu-intra-depth=3:tu-inter-depth=3:rect=1'
source8="nullsrc=size=107x73:rate=24,format=yuv444p,geq=lum='16+mod(5*X+7*Y+11*N,220)':cb='16+mod(3*X+9*Y+19*N,224)':cr='16+mod(11*X+5*Y+17*N,224)'"
source10='testsrc2=size=96x64:rate=30000/1001,format=yuv444p10le'
for depth in 8 10; do
  if [ "$depth" = 8 ]; then
    source="$source8"
    format=yuv444p
    options="$params"
  else
    source="$source10"
    format=yuv444p10le
    options="$params:scaling-list=default"
  fi
  name="ffmpeg-hevc-main444-$depth"
  ffmpeg -filter_threads 1 -f lavfi -i "$source" -frames:v 9 -an \
    -c:v libx265 -threads 1 -preset fast -profile:v "main444-$depth" \
    -pix_fmt "$format" -x265-params "$options" -tag:v hvc1 "$name.mp4"
  ffmpeg -i "$name.mp4" -map 0:v:0 -c copy \
    -bsf:v hevc_mp4toannexb -f hevc "$name.hevc"
  ffmpeg-9.1 -threads 1 -i "$name.mp4" -map 0:v:0 \
    -c:v rawvideo -threads 1 -pix_fmt "$format" -f rawvideo "$name.yuv"
done
ffmpeg -i ffmpeg-hevc-main444-10.mp4 -map 0:v:0 -c copy ffmpeg-hevc-main444-10.mkv
```

The reference files store full-size Y, Cb, and Cr planes in display order. Samples
use one byte at 8 bits and little-endian words at 10 bits. FFmpeg 7.1.5 gives identical
planes when decoding each raw stream directly.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-main444-10.hevc` | 3,202 | `90c316b1f9f5dd0bce1825fcae21831b40868a01a57190345d8192290cb036e8` |
| `ffmpeg-hevc-main444-10.mkv` | 3,952 | `13f282d08ad0ca2ee526c3afb2205b069a34da39401516c96c832ae908318e59` |
| `ffmpeg-hevc-main444-10.mp4` | 4,112 | `0fd5992d286faf5510005881b3eeda37f984eb3eed9c162bac51f3d4cc1b8012` |
| `ffmpeg-hevc-main444-10.yuv` | 331,776 | `a29d020d126c8f9cd43309f253921491e25d9d5c3968f1f1d4657d58e9d0ba98` |
| `ffmpeg-hevc-main444-8.hevc` | 10,227 | `d0c23e6655de1426587129531becb83e24780de8f3d715eb9a283e0690b2ad18` |
| `ffmpeg-hevc-main444-8.mp4` | 11,134 | `aff5773367cdecfa74b0366f4534e4ad9e9f3348e957402835ac43c5e201b4ae` |
| `ffmpeg-hevc-main444-8.yuv` | 210,897 | `aeb7f24a9bff12f8f3a187422e8b82f546b372a4609a75e6f0623580b5ac59ed` |

These fixtures use the same license as this repository.

The `ffmpeg-hevc-main422-*` fixtures contain nine synthetic Main 4:2:2 10 pictures each.
They use two closed IDR groups and interleaved I, P, and B pictures, with weighted
prediction enabled. The 10-bit fixture uses independent chroma values on every row and
the conformance window crops its decoded height to 71. FFmpeg 7.1.5 encoded both clips
with libx265 and remuxed each from MP4 to Annex B without re-encoding. It also
remuxed the 10-bit stream to Matroska, which FFmpeg 9.1 decodes to the same planes.

```sh
params='pools=none:frame-threads=1:log-level=error:keyint=6:min-keyint=6:scenecut=0:open-gop=0:bframes=2:b-adapt=0:repeat-headers=0:info=0:weightp=1:weightb=1'
source8='testsrc2=size=96x64:rate=24,format=yuv422p'
source10="nullsrc=size=110x71:rate=30000/1001,format=yuv422p10le,geq=lum='64+mod(7*X+11*Y+19*N,832)':cb='64+mod(21*X+13*Y+17*N,896)':cr='64+mod(5*X+27*Y+31*N,896)'"
for depth in 8 10; do
  if [ "$depth" = 8 ]; then
    source="$source8"
    format=yuv422p
  else
    source="$source10"
    format=yuv422p10le
  fi
  name="ffmpeg-hevc-main422-$depth"
  ffmpeg -filter_threads 1 -f lavfi -i "$source" -frames:v 9 -an \
    -c:v libx265 -threads 1 -preset fast -profile:v main422-10 \
    -pix_fmt "$format" -x265-params "$params" -tag:v hvc1 "$name.mp4"
  ffmpeg -i "$name.mp4" -map 0:v:0 -c copy \
    -bsf:v hevc_mp4toannexb -f hevc "$name.hevc"
  ffmpeg-9.1 -threads 1 -i "$name.mp4" -map 0:v:0 \
    -c:v rawvideo -threads 1 -pix_fmt "$format" -f rawvideo "$name.yuv"
done
ffmpeg -i ffmpeg-hevc-main422-10.mp4 -map 0:v:0 -c copy ffmpeg-hevc-main422-10.mkv
```

The reference files store Y, Cb and Cr in display order, using one byte per sample for
the 8-bit clip and a little-endian word for the 10-bit clip. FFmpeg 7.1.5 gives identical
planes when decoding each raw stream directly.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-main422-10.hevc` | 6,022 | `da2277c82eae17b2318d8665b77c048b4c2a56f707b5430a22469c0f676cd17f` |
| `ffmpeg-hevc-main422-10.mkv` | 6,778 | `43c78dca9749bf504810750e6f7d53426c9110e96e4af3c18f8d9c97ff0b1bc9` |
| `ffmpeg-hevc-main422-10.mp4` | 6,933 | `e0e5f501e1caa64bd6a4748a12cf3d82bdc206461eb311c6ae06d0ba3d5eff96` |
| `ffmpeg-hevc-main422-10.yuv` | 281,160 | `37dc08bfa4d3ca587f1ec9b80b69565cc7764ec13634aacba8173a8f96dac6fe` |
| `ffmpeg-hevc-main422-8.hevc` | 4,280 | `e127f17b714de1afe8d1ccdc34ae624ffe60d02f8d5128167d82661dc901d4c4` |
| `ffmpeg-hevc-main422-8.mp4` | 5,192 | `a26ee41c829206f234ea4510aea69dbd1c8084ea259a69347b8ce9289dc28764` |
| `ffmpeg-hevc-main422-8.yuv` | 110,592 | `0f4e5661698e40d32989f57eaffb1ee275baf3349c3b54421e0e969d47cd3bfc` |
| `ffmpeg-hevc-main422-intra.hevc` | 2,298 | `802fb7ef43c92a50442d4f6dc99ea5e8a2ace6c8a773f54a8a7fa5417ad60f17` |

These fixtures use the same license as this repository.

The `ffmpeg-hevc-sao-boundary-*` fixtures have five synthetic 96×64 pictures
with two independent 32-pixel CTB rows, sample adaptive offset, and a forbidden
cross-slice filter boundary. FFmpeg 7.1.5 encoded the raw streams with libx265
and copied their coded data to MP4. FFmpeg 9.1 decoded the elementary streams
to the displayed YUV planes.

```sh
params='pools=1:frame-threads=1:log-level=error:ctu=32:wpp=1:slices=2:keyint=6:min-keyint=6:scenecut=0:open-gop=0:bframes=0:repeat-headers=1:aud=1:vui-timing-info=0:info=0'
ffmpeg -f lavfi -i 'testsrc2=size=96x64:rate=24' -frames:v 5 -an \
  -c:v libx265 -threads 1 -preset fast -profile:v main -pix_fmt yuv420p \
  -x265-params "$params" -f hevc ffmpeg-hevc-sao-boundary-main.hevc
ffmpeg -f lavfi -i 'testsrc2=size=96x64:rate=24,format=yuv420p10le' -frames:v 5 -an \
  -c:v libx265 -threads 1 -preset fast -profile:v main10 -pix_fmt yuv420p10le \
  -x265-params "$params" -f hevc ffmpeg-hevc-sao-boundary-main10.hevc
for case in main main10; do
  ffmpeg -f hevc -framerate 24 -i "ffmpeg-hevc-sao-boundary-$case.hevc" \
    -map 0:v -c copy -tag:v hvc1 "ffmpeg-hevc-sao-boundary-$case.mp4"
done
```

The eight-bit reference has one byte per sample. The ten-bit reference preserves
little-endian sixteen-bit words. The reader tests round this reference to its
eight-bit planar output and the decoder test also compares the native samples.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-sao-boundary-main.hevc` | 2,029 | `608e75b3cfd7aa87cdb2de7da849d1f5e29ed39996ae846256c4086ff4864c71` |
| `ffmpeg-hevc-sao-boundary-main.mp4` | 2,997 | `b626df498b5a63e9c12c1bb0bbc7d87c9100f61d53179e4cd4f687054ede5cc4` |
| `ffmpeg-hevc-sao-boundary-main.yuv` | 46,080 | `bcc1b3d2541ccfa6e4de6c4389fe6814aea8cea251caf9bb56f296ed258e7a6c` |
| `ffmpeg-hevc-sao-boundary-main10.hevc` | 2,018 | `c83ff32bf46592af34d06d5d7a7a5bf0b4358c3aecdae0e4c5fb00d569ddf7ab` |
| `ffmpeg-hevc-sao-boundary-main10.mp4` | 2,987 | `20f9e878671389521336121ac69a35d3b55118bbe34844e56bbd28732121a1ee` |
| `ffmpeg-hevc-sao-boundary-main10.yuv` | 92,160 | `d40cd2dfc9e1f201ebab96c31c100b3f62d4ae163c055ed65be56bc7d759b42b` |

These fixtures use the same license as this repository.

`ffmpeg-hevc-main.mp4`, `ffmpeg-hevc-inband.mp4`, and `ffmpeg-hevc-main.mkv` re-encode the source
pictures of `ffmpeg-h264-pyramid.yuv` with x265 through PyAV 17.1, so the H.264 and H.265 fixtures
carry the same 96x64, 60-frame content and a difference between them is the codec alone.

- `ffmpeg-hevc-main.mp4`: `preset=medium keyint=30 bframes=4 b-pyramid=1`, written with an `hvc1`
  sample entry, whose parameter sets live only in the sample description. SHA-256:
  `4176a643fec7f415cba4a0d73129efba39f88a9e96929cccc05cfe1ae7b6fae5`.
- `ffmpeg-hevc-inband.mp4`: `preset=slow keyint=30 bframes=3 b-pyramid=1 slices=3 repeat-headers=1`,
  written with an `hev1` sample entry, so every access unit repeats the parameter sets and three
  slices divide each picture. `preset=slow` is what turns on rectangular prediction partitions, and
  those are what the transform tree of an inter unit reads differently. SHA-256:
  `8562b02e9736fdc377e44317f3f29f43bf1a97a5d0d39d67b80567a6b16780c2`.
- `ffmpeg-hevc-main.mkv` is a stream copy of the first into Matroska, so the two decode to the same
  pictures and only the container reader differs. SHA-256:
  `6a2bcffbac7d879dd3a7051e367abeec4278eee4af51fc4c6563d33a6d1a5670`.
- `ffmpeg-hevc-main.yuv` and `ffmpeg-hevc-inband.yuv` are those streams decoded by FFmpeg, which is
  what the tests demand byte for byte. SHA-256:
  `2ffedc6334a2514efed9367ba8b699317849b7152f5ea4b1ff362d7a1e33b021` and
  `c62100124f47f6ce646d22e1c6c710c231281d36a5525a1a865ae9594592cfb6`.
- License: same as this repository.

`ffmpeg-h264-flac-5.1.mkv` stream-copies the H.264 access units of `ffmpeg-h264-baseline.mp4` and
the FLAC track documented by std/audio's `flac-5.1-48000.flac` into Matroska through PyAV 17.1. Its
audio frames carry 4,608 samples each, which is what a FLAC frame states in its own header rather
than something the container knows.

- SHA-256: `dd3b3c5d0eb5a0c72e4f3cadf4023d40a0002f8880e2c39e8b0f6e55dccefab8`
- License: same as this repository.

`ffmpeg-mpeg4-simple.mkv` and `ffmpeg-mpeg4-bvop.mkv` re-encode the source pictures of
`ffmpeg-h264-pyramid.yuv` with FFmpeg's MPEG-4 Part 2 encoder through PyAV 17.1, so they carry the
same 96x64, 60-frame content as the H.264 and H.265 fixtures and a difference is the codec alone.

- `ffmpeg-mpeg4-simple.mkv`: no bidirectional planes, the H.263 quantiser, and four motion vectors
  where the encoder chose them, which is Simple Profile as an encoder of that era wrote it. SHA-256:
  `d007e84e10e1593aa91f33444c481e8abde596dd9643e5dc9032334977c0d4f5`.
- `ffmpeg-mpeg4-bvop.mkv`: `max_b_frames=2 mpeg_quant=1`, so bidirectional planes and the MPEG
  quantiser are both exercised and the display order is not the decoding order. SHA-256:
  `8f5f712d015d24729495365cdfd6f853937ff2c9d02a1e2821498e20b36ced32`.
- `ffmpeg-mpeg4-custom-matrix.mkv`: the first eight source pictures, encoded with `-c:v mpeg4
  -bf 2 -g 8 -q:v 3 -mpeg_quant 1` and both custom matrix flags. In raster order, the input
  matrices use `intra[i] = 8 + floor(7*i/8)` and `inter[i] = 12 + floor(9*i/8)` for indices
  0 through 63. Its VOL sets `load_intra_quant_mat` and `load_non_intra_quant_mat`; parsing the
  extradata confirms all 64 nonzero entries in both matrices. The FFmpeg-decoded `yuv420p`
  reference covers every sample in all eight pictures. SHA-256:
  `0e11f80a0ebf1b8893362f49e0f337a517ab34fc949945995e2fe4c8d567a795`.
- `ffmpeg-mpeg4-custom-matrix.yuv`: FFmpeg 7.1.5 `yuv420p` decode of the custom-matrix Matroska
  stream. SHA-256:
  `0f059c2ce62a330f47ce411327985b98d241b28ce986eebdc8ac1fe0346f07fd`.
- `ffmpeg-mpeg4-packed.avi`: the same 60 pictures with `max_b_frames=2`, muxed into AVI, which is
  the container this codec mostly lived in. AVI states no decoding order, so the stream carries its
  own setup headers, a bidirectional plane is stored behind the plane it refers forward to, and a
  plane that codes nothing pads the frame it would have taken. SHA-256:
  `4db4b1ccb5aaa544fe4f6333fba6798a76896eeb551fbf5cfd224a21d6c3f537`.
- `ffmpeg-mpeg4-simple.yuv`, `ffmpeg-mpeg4-bvop.yuv`, and `ffmpeg-mpeg4-packed.yuv` are those
  streams decoded by FFmpeg, which is what the tests measure against. SHA-256:
  `5a5ace6350c62eafc6bb2d38e823b1f489d1c28184a2301733a188b9b55382e5`,
  `75cdee3b18cb7b056be4265a91fcc9defbd0b45c59ac1620786549a0455c56f5`, and
  `d099ba62af714cff4f93034a03a0ff8887853616091cccfe3182e3195d19b9e1`.
- License: same as this repository.

The streams below cover the tools of the MPEG-4 Part 2 Advanced Simple and Core profiles. They are
synthetic: `testsrc2` turning slowly about its centre, at 25 pictures or 50 fields a second. The
MD5 of each test is that of the planes FFmpeg 6.1.1 decodes with
`-threads 1 -cpuflags 0 -idct simple`: with several threads it predicts direct field macroblocks
from fields that are not decoded yet, and its x86 transform departs from the portable one by one
level on extreme values.

```sh
P="-f lavfi -i testsrc2=s=128x96:r=25 -vf rotate=0.02*n:c=gray"
I="-f lavfi -i testsrc2=s=128x64:r=50 -vf rotate=0.02*n:c=gray,tinterlace=merge"
E="-threads 1 -qscale:v 6 -map_metadata -1 -fflags +bitexact"
ffmpeg $P -frames:v 9 -c:v mpeg4 -bf 2 -flags +qpel+mv4 $E ffmpeg-mpeg4-quarter-sample.avi
ffmpeg $I -frames:v 9 -c:v mpeg4 -bf 2 -flags +ildct+ilme+mv4 -top 1 $E ffmpeg-mpeg4-interlaced.avi
ffmpeg $I -frames:v 9 -c:v mpeg4 -bf 1 -flags +ildct+ilme -alternate_scan 1 -top 0 \
  -mpeg_quant 1 $E ffmpeg-mpeg4-interlaced-alternate.avi
ffmpeg $I -frames:v 9 -c:v mpeg4 -bf 2 -flags +ildct+ilme+qpel -top 1 $E \
  ffmpeg-mpeg4-interlaced-quarter-sample.avi
ffmpeg $P -frames:v 6 -c:v mpeg4 -data_partitioning 1 -flags +mv4+aic -ps 300 -g 4 $E \
  ffmpeg-mpeg4-partitioned.avi
ffmpeg $P -frames:v 9 -c:v libxvid -gmc 1 -bf 2 $E -bsf:v mpeg4_unpack_bframes gmc.m4v
ffmpeg -r 25 -i gmc.m4v -c copy -map_metadata -1 -fflags +bitexact ffmpeg-libxvid-global-motion.avi
```

- `ffmpeg-mpeg4-quarter-sample.avi`: quarter-sample motion with four vectors and direct planes.
  20,132 bytes, SHA-256: `821319ed81317c7f0374f131d32543aebb16be4dc8889a8ac5c0653e5050e36d`.
- `ffmpeg-mpeg4.mp4` and `ffmpeg-mpeg4.mov`: the same command writing the files MP4 and QuickTime
  players made of this codec, with the setup headers in the sample description.
  15,104 bytes, SHA-256:
  `341f181cbd0ad2aa23d84332bca3d5626d6a33143752bc127a5814a446db1f37` and
  15,059 bytes, SHA-256:
  `b85a7383dac7419a69339a13c6127ede0812d836d840684ec22ed699fc47832e`.
- `ffmpeg-mpeg4-interlaced.avi`: field transforms and field motion, first field on top.
  28,182 bytes, SHA-256: `edd650b2bbb0bbe3ccadfeae6d171a795123952e6632cd229e97f306b8cdee45`.
- `ffmpeg-mpeg4-interlaced-alternate.avi`: the bottom field first, the alternate vertical scan and
  the MPEG quantiser.
  25,198 bytes, SHA-256: `60f6a97cb98aaa8ced83a315c18aa22ebebf78bd2a53c5266f1770b0c7b9aaf8`.
- `ffmpeg-mpeg4-interlaced-quarter-sample.avi`: field motion in quarter samples, predicted as
  libavcodec splits its fields.
  28,696 bytes, SHA-256: `cdb7eb1ebbc45f73c3484bed2d2b1bc30529765cf8a75dd1f7696c0ff35a6550`.
- `ffmpeg-mpeg4-partitioned.avi`: video packets whose motion, texture headers and coefficients are
  separate partitions.
  16,770 bytes, SHA-256: `a4b8301810324069b7bb78328190bb5215c2d11e314e812b6fc3c2c9855d4c9c`.
- `edited-mpeg4-reversible-codes.avi`: the partitioned stream with its coefficients rewritten in
  reversible codes, which no available encoder writes. Every event of its last partition was
  written again with the codes of tables B.23 and B.24, 121 of them with escapes, and the volume header says
  so. FFmpeg decodes both files to the same samples.
  17,164 bytes, SHA-256: `c954ebbf2dd63297634d53f1c0ee144bc2fd8cf77aa27b62ca99041af72c0727`.
- `ffmpeg-mpeg4-group-times.avi`: `testsrc2=s=64x48:r=25`, 34 pictures with `-bf 2 -g 7`, so that a
  group of planes opens the second its pictures belong to and only its header says so.
  14,396 bytes, SHA-256: `9a84bbbcaf5714421fe1684808a3459a53832468efeeb3d13d9527f8e6b36ff6`.
- `ffmpeg-mpeg4-stream.m4v`: the pictures of the previous file as a bare stream, `-c copy -f m4v`.
  7,837 bytes, SHA-256: `838f5adb6f8aa9c240f19fd3d1e0fd33b45f0c491a2237a6174f60b5eb99dfa4`.
- `ffmpeg-mpeg4-interlaced-groups.m4v`: 13 synthetic pictures of 80x64 at 25 fps, a checker of random
  colors that moves between the two fields. The `mpeg4` encoder of libavcodec 63.24.100 wrote them with
  `-b:v 150000 -bf 2 -g 6 -mbd 2 -flags +mv4+ildct+ilme+bitexact`, so that two B-planes are stored
  after each I-plane and shown before it.
  21,179 bytes, SHA-256: `aa1f6757372c743488bc609da76102f7bf8850aef9014ebae6c94b23cbbb279b`.
- `ffmpeg-libxvid-packed.m4e`: `ffmpeg-libxvid-packed.avi` copied the same way, with the empty planes
  that pad its packed pictures.
  21,058 bytes, SHA-256: `df3ef3d3d9d9fb7030e43007c80b086e93a8d4a7c620cc5e7483752794521947`.
- `ffmpeg-libxvid-global-motion.avi`: Xvid 1.3.7 with global motion of three warping points.
  17,330 bytes, SHA-256: `69baaad98f5fbbb4684a82a10376983ef34af49dd1ab5190bd6f2b43ac169191`.
- `ffmpeg-libxvid-global-motion-quarter-sample.avi`: the same with `-flags +qpel+mv4`, where the
  global vector of a macroblock is averaged in quarter samples.
  16,998 bytes, SHA-256: `70e60a9ebcced68ec66dea8855bfbaeb55a37e097bf12691d971e7dcfa01ff37`.
- License: same as this repository.

The digests of the streams that a test signs with another encoder's name come from the same FFmpeg
with `-bug autodetect+direct_blocksize`: DivX predicts a direct macroblock in quarter samples as
one block, and FFmpeg only follows it when told to.

`ffmpeg-libxvid-packed.avi` uses FFmpeg's libxvid encoder to pack P- and B-pictures together.
The file has 24 AVI slots at 25 fps, including two empty slots after the first anchor. FFmpeg
emits 22 pictures when decoded to `yuv420p`, supplying the luma probes used for seeking.

```sh
ffmpeg -f lavfi -i 'testsrc2=s=96x64:r=25' -frames:v 24 \
  -c:v libxvid -bf 2 -g 10 -q:v 5 ffmpeg-libxvid-packed.avi
```

- SHA-256: `e6f260a05e380a9366226731421ef7bbbc2749677f3208c103c8e7d74805aae9`
- License: same as this repository.

`ffmpeg-mpeg4-b-packets.avi` is nine 352x256 pictures at 12 fps. It uses two encoder threads to
produce two video packets per picture. The first two B-pictures omit implicit macroblocks at the
packet boundary. Decode it with FFmpeg in `yuv420p` to reproduce the luma CRC in the test.

```sh
ffmpeg -f lavfi -i 'color=blue:s=352x256:r=12:d=0.75' \
  -vf 'drawbox=x=8:y=8:w=120:h=180:c=red:t=fill:enable=gte(n\,4)' \
  -c:v mpeg4 -threads 2 -bf 2 -g 12 -q:v 4 ffmpeg-mpeg4-b-packets.avi
```

- SHA-256: `30db55abc4ff5c01a0c6236df007f60b45076d69e8a2ba4eef5b0ac6f5e97338`
- License: same as this repository.

`edited-mpeg4-avi-clock.avi` contains ten synthetic 32x32 low-delay MPEG-4 Part 2 pictures at
8 fps, encoded with FFmpeg through PyAV 17.1.0. Each picture has a distinct luma level. The fifth
picture's VOP time increment was set to zero to reproduce an AVI whose codec clock steps back.
SHA-256: `b023376d18bd5cae8b75386d40608218c5dea9f554fde695c7186c7ef2e5f9bd`.

`ffmpeg-mpeg4-mp3-dropped.avi` muxes six synthetic 32x32 MPEG-4 Part 2 pictures and a 48 kHz
mono MP3 tone with the same FFmpeg build. A gap in the input video timestamps makes the AVI
muxer write three empty video slots immediately after the first picture.
SHA-256: `74eb423c6b862b672f45d8e87684a93a1bd07d777de6b85332d182e0322446d4`.
Both fixtures are licensed under the same terms as this repository.

### Synthetic raw Motion JPEG

`synthetic-concatenated.mjpeg` contains five independently encoded, synthetic 37×29 JPEGs.
Pillow 12.3.0 with libjpeg-turbo 3.1.4.1 encodes them at quality 89 with 4:4:4 sampling.
Frame two in display order is progressive, and frames one and two use restart markers every
second block, with frame numbering starting at zero. Frame zero inserts `FF D8`, `FF D9`,
`FF DA`, and `FF 00` byte pairs inside an APP9 payload. The real entropy streams also contain
stuffed `FF 00` bytes.

For frame `n` and top-down pixel coordinates `(x, y)`, the RGB channels before encoding are
`(19*x + 7*y + 37*n) % 256`, `(5*x + 13*y + 59*n) % 256`, and
`(13*x + 3*y + 23*n) % 256`. The frames are joined directly without separators or a clock.
FFmpeg 9.1 supplies 25 frames per second by default and generated the bottom-up RGB reference:

```sh
ffmpeg -threads 1 -f mjpeg -i synthetic-concatenated.mjpeg -vf vflip -pix_fmt rgb24 \
  -c:v rawvideo -threads 1 -fps_mode passthrough -f rawvideo ../goldens/synthetic-concatenated.rgb
```

- `synthetic-concatenated.mjpeg`: 10,838 bytes, SHA-256
  `296b507ed6f7d0acc139d6624839819426c8acd722fa0d5fe0a264ddeae00e7f`.
- `../goldens/synthetic-concatenated.rgb`: 16,095 bytes, SHA-256
  `c815b1212177003929bed2ea3b67b6d766ec10f685e6f812cfa5f4955bea46b9`.

The fixture and decoded reference were generated for this suite and are redistributable under
this repository's licence. No source picture was obtained from a third party.

### Synthetic progressive Motion JPEG in AVI

`swag-candidate-progressive-mjpeg.avi` contains five synthetic 48x32 progressive JPEG pictures at
5 fps, encoded as 8-bit 4:2:0. Pillow 12.3.0 with libjpeg-turbo 3.1.4.1 encoded each RGB picture
at quality 90 with progressive coding and 4:2:0 sampling. FFmpeg 7.1.5 muxed the unchanged JPEG
packets into AVI using `-c:v copy -vtag MJPG -an`. Each packet is a progressive SOF2 picture with
ten SOS scans. Extracting the AVI packets with `ffmpeg -c:v copy -f image2pipe` produces the exact
concatenation of the five source JPEG packets.

For pixel `(x, y)` in frame `n`, let `base = 32 + 3*x + 2*y + 11*n` and
`region = (x//12 + 2*(y//8) + n) % 4`. The RGB source offsets for regions 0 through 3 are
`R = [0, 24, -18, 8]`, `G = [22, -12, 8, -20]`, and `B = [-16, 10, 26, -4]`; each channel is
clamped to 0..255 after adding its offset to `base`. The RGB reference is FFmpeg 7.1.5's `rgb24`
decode of the AVI with `-vf vflip -fps_mode passthrough`, which matches the JPEG decoder's output
orientation. The files are synthetic and contain no third-party media.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `swag-candidate-progressive-mjpeg.avi` | 9698 | `8d8009b9eae36ca788001146ecf83c1bf46df27e2244a8e50f946cdcb9620a10` |
| `swag-candidate-progressive-mjpeg.rgb` | 23040 | `156118cbb653e4302ea5719b692e12e22ded189c9a7f2cc6230f6232d157e364` |

### AV1 pixel kernels

The tests of `cases/functional/av1` that check transforms, predictions, blends, loop filters,
restoration, super-resolution and film grain read no file. `helpers/av1.pixels.swg` draws their
input with a fixed generator, and each table of expected values holds CRC-32 sums of what libaom
3.8.2 gives for the same draws at 8, 10 and 12 bits. The sums come from its portable C functions,
built without assembly from the release archive (SHA-256
`08be381e014c3cf508293f9127c8e24cc35262c6e9c805b0a8313cebf99cbcda`) and called one by one. No libaom
source is part of this repository.

Transform input stays where conforming streams keep the sums between two steps: 11-bit coefficients
at 8 and 10 bits per sample, 16-bit ones at 12. Beyond it decoders may differ, so `av1.limits.swg`
only requires valid samples and untouched neighbours there. The grain of a picture of odd width has
no reference sum either: it has to match that of the even picture that repeats the last column.

## Expected values

The colours the tests assert were read by decoding the same file with ffmpeg, not with this
module. A change here therefore cannot move an expectation along with it.

## rav1e BSD 2-Clause licence

BSD 2-Clause License

Copyright (c) 2017-2020, the rav1e contributors
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

* Redistributions of source code must retain the above copyright notice, this
  list of conditions and the following disclaimer.

* Redistributions in binary form must reproduce the above copyright notice,
  this list of conditions and the following disclaimer in the documentation
  and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.


`ffmpeg-h264-opus.mkv` and `ffmpeg-h264-vorbis.mkv` stream-copy the H.264 access units of
`ffmpeg-h264-baseline.mp4` and, respectively, the Opus track of std/audio's
`opus-stereo-48000.opus` and the Vorbis track of `vorbis-stereo-44100.ogg` into Matroska through
PyAV 17.1. The muxer states the Opus pre-skip as the track's codec delay and trims the final
block with a discard padding; the Vorbis headers travel Xiph-laced in the codec private data.
The Video and Audio test suites each carry copies of the reference decodes
`opus-stereo-48000.pcm` and `vorbis-stereo-44100.pcm`.

- `ffmpeg-h264-opus.mkv` SHA-256: `25ebe972d6bdf54aedb315c408775b78bade1f20f181c9aab552f4549202960e`
- `ffmpeg-h264-vorbis.mkv` SHA-256: `c2c591838668e4aab3376c2f2890887c68b90fd33606105a143893cd5d8224e5`
- License: same as this repository.

## AV1 pictures

`fixtures/md5/<file>.md5` holds one MD5 per displayed picture of each AV1 file below: the packed
planes in their native depth, 16-bit little-endian above eight bits. A monochrome picture gets the
constant chroma its reference decoder writes. `av1.decoder.swg` compares every picture with them.

The libaom project publishes these streams for testing decoders, each with its own digests. They
are part of its BSD 2-Clause test data, copyright (c) 2016, Alliance for Open Media.

| Local file | Name in the libaom test vectors | Bytes | SHA-256 |
| --- | --- | --- | --- |
| `av1-aom-size-16x18.ivf` | `av1-1-b8-01-size-16x18.ivf` | 350 | `b857b0a4b0d54bb0df6b237164217beb6027d6ec685b12f6f88cf5fd5d544394` |
| `av1-aom-size-34x64.ivf` | `av1-1-b8-01-size-34x64.ivf` | 441 | `fc90ac981bd0909dd516dae592853373084e0eb63865c8634d2f2e422cb25d3e` |
| `av1-aom-size-66x66.ivf` | `av1-1-b8-01-size-66x66.ivf` | 466 | `5f9285cbc417b0457c806df9154a1898f0f9ca09066abfdfd828cb3b2ba0371b` |
| `av1-aom-cdf-update.ivf` | `av1-1-b8-04-cdfupdate.ivf` | 36,088 | `14a3dbf537b6bf15efc003182d9916d61438c93624a8bd26e6e3ae7eaf33ea82` |
| `av1-aom-motion-field.ivf` | `av1-1-b8-06-mfmv.ivf` | 44,964 | `b59bf9586d8546dfda81dfec4ee4e32ceb502c9d22412ab0b63a2abb534a1f14` |
| `av1-aom-spatial-layers.ivf` | `av1-1-b8-22-svc-L2T1.ivf`, its first two packets | 78,837 | `790538d9fa57484c33a0de566264b5aac9aa30274f959bfba3c4001c1cb60a01` |
| `av1-aom-temporal-layers.ivf` | `av1-1-b8-22-svc-L1T2.ivf` | 48,883 | `eade696ab60415d476e1d2a489ec2cccd24d5eaaadfa4559c6488b7932274c5e` |
| `av1-aom-film-grain-8bit.ivf` | `av1-1-b8-23-film_grain-50.ivf` | 28,634 | `ba3edd82a58414f009e1c821b947ec8de4e0420f33803ca7bfea39af6aeea155` |
| `av1-aom-film-grain-10bit.ivf` | `av1-1-b10-23-film_grain-50.ivf` | 28,906 | `c36cf5ab6a2e9e27c212c06863759b60791e3fa681a0800b5d57fd4192ef29cb` |
| `av1-aom-monochrome-10bit.ivf` | `av1-1-b10-24-monochrome.ivf` | 16,044 | `6a1b0729305a167f10737a5375f0570139f055bcd7916df260b653ab2210adc1` |
| `av1-aom-sizeup.mkv` | `av1-1-b8-03-sizeup.mkv` | 35,794 | `919bc6e93d1127a6bd98d413dd6c3a227bd2f4f6149ea32a2b455eec380b2b9f` |

The next files are 176×144 and were encoded for this repository by aomenc 3.8.2 with `--ivf
--cpu-used=2 --threads=1 --passes=1 --end-usage=q` and the arguments listed. FFmpeg 6.1.1 made their
source from its `mandelbrot` and `testsrc2` generators, moved, turned and with light noise. aomdec
3.8.2 gives the digests and dav1d 1.4.1 decodes the same samples, except for `av1-resize.ivf`, whose
changing size its Y4M output does not hold.

| Local file | Source | aomenc arguments | Bytes | SHA-256 |
| --- | --- | --- | --- | --- |
| `av1-screen-444.ivf` | yuv444p, 6 pictures | `--profile=1 --tune-content=screen --cq-level=44` | 5,204 | `b161bf822ff08a43946a8ca9d929d9a5c10ba8b909c08265551a2f22de735895` |
| `av1-422-12bit.ivf` | yuv422p12le, 6 pictures | `--profile=2 --bit-depth=12 --cq-level=40 --film-grain-test=7` | 5,000 | `4098eb53bf278f917563af89b45723f52c9e5ca7fd7eb436d7b94f877d865b91` |
| `av1-444-10bit.ivf` | yuv444p10le, 6 pictures | `--profile=1 --bit-depth=10 --cq-level=40 --enable-qm=1 --qm-min=0 --qm-max=8` | 5,744 | `4e54b47721052bd809f5dfbf8704296068b6403d6594acd1e3cda6fbef0fc11f` |
| `av1-lossless.ivf` | yuv420p, 3 pictures | `--lossless=1` | 61,126 | `0805ffaed28bb0cc7298bb2accde12bcc8656eda2d90e299d7271529709e0491` |
| `av1-superres.ivf` | yuv420p, 8 pictures | `--cq-level=40 --superres-mode=1 --superres-denominator=13 --superres-kf-denominator=11` | 6,811 | `fae9c6deda27e0509a40435a8f94fcf89878e97b1100370550d181c3a2a52d14` |
| `av1-resize.ivf` | yuv420p10le, 10 pictures | `--bit-depth=10 --cq-level=40 --resize-mode=2` | 6,359 | `92308c8ac0f6c6cd5c663a0609b3b1fa021ad38cde29d66ae7b7737914c982e5` |
| `av1-tiles.ivf` | yuv420p, 6 pictures | `--cq-level=40 --tile-columns=1 --tile-rows=1 --num-tile-groups=2 --sb-size=64 --error-resilient=1` | 6,525 | `5b972c51703cb0e11f24b9c96193421103b8abd1bb121096636e83bcdee7ae3d` |
| `av1-segments.ivf` | yuv420p, 8 pictures | `--cq-level=40 --aq-mode=1 --deltaq-mode=0` | 6,770 | `df4c106dcad9a29b6f5df806c9f06221a26aea3a9b0ceee92dba706762d102e8` |
| `av1-cyclic.ivf` | yuv420p, 4 (without noise) pictures | `--rt --cpu-used=7 --lag-in-frames=0 --end-usage=cbr --target-bitrate=60 --aq-mode=3` | 11,317 | `3bdf8eb17628575b5769522db5fbc1098398241601740aa070d374d47dc2b9ac` |
| `av1-deltas.ivf` | yuv420p, 8 pictures | `--cq-level=40 --deltaq-mode=1 --delta-lf-mode=1` | 6,459 | `5b00a627eefb452f6fc215bb64f0f84d2c542053002b2fab11b6945094dcbd8f` |

`av1-screen-420.ivf` holds six pictures of synthetic glyphs with a moving rectangle, encoded with
`--cpu-used=1 --cq-level=30 --tune-content=screen --enable-intrabc=1`; its key picture copies blocks
within itself. Its 3,617 bytes have SHA-256
`8e127bc74eeb5bd7e2a57797a383e33e19cdf3764c29d91ec4c2b7233ddc668e`.

`av1-switch.ivf` holds 24 pictures with two switch frames. SVT-AV1 1.7.0 encoded them through FFmpeg
6.1.1 with `-preset 8 -crf 40 -svtav1-params
sframe-dist=8:sframe-mode=2:hierarchical-levels=3:pred-struct=1`. aomdec 3.8.2 refuses the stream, so
its digests are those of dav1d. Its 35,299 bytes have SHA-256
`f35dd6f254f85055c5653ac1bffc8b995f1712f6fc3e9b83dd7b4bfbdeb80ffa`.

Four files test containers, with the same synthetic source at 25 fps. Their digests are those of
8-bit planes FFmpeg 6.1.1 decodes through dav1d, ten-bit samples being rounded.

- `av1-libaom-hidden.webm`: 48 pictures in groups of 16 with hidden references, `libaom-av1
  -cpu-used 4 -crf 38 -b:v 0 -g 16 -lag-in-frames 16`, and 1.92 seconds of a mono 660 Hz sine in Opus.
  Its 54,970 bytes have SHA-256
  `929a85fd40329495cb0ce2f81df167f478b7bcce1c4efcdf79900d4c7468007a`.
- `av1-svt-main10.mp4`: 36 ten-bit pictures in groups of 13, `libsvtav1 -preset 5 -crf 38 -g 13`.
  Its 39,845 bytes have SHA-256
  `f6d96e640df13cff45c9f6b84eecd2217b5d9f56a5a47706b3f69c7159fe90fe`.
- `av1-rav1e-fragments.mp4`: 40 pictures in groups of 12, `librav1e -speed 6 -qp 120 -g 12`, with
  one movie fragment per group from `-movflags frag_keyframe+empty_moov+default_base_moof`.
  Its 53,815 bytes have SHA-256
  `fb04b3a2e1929799be07e9ae23324b05afed87642d9c890de70dd8f65f961fb5`.
- `av1-libaom-fragments-sound.mp4`: the packets of `av1-libaom-hidden.webm` at exact 25 fps times and 0.5
  seconds of a mono 733 Hz sine in AAC-LC at 64 kbps, in 12 fragments from `-movflags
  frag_keyframe+delay_moov+default_base_moof -frag_duration 200000`. The first ones hold both tracks.
  Its 53,208 bytes have SHA-256
  `665a2412a8eca967888471e48dddddac89a1c27b109431892d4396e10e2556b8`.

Two files hold six RGB pictures of 98×66 from FFmpeg 6.1.1 `testsrc2` through `libaom-av1 -crf 20 -b:v 0
-cpu-used 4 -threads 1 -bitexact`. `rgb.swg` holds the digest that both dav1d and libaom give.

- `av1-rgb.ivf`, `gbrp`: its 3,406 bytes have SHA-256
  `3458dad16a88bc1b015c30a43897f8121141072231494aa589f629eebe822d71`.
- `av1-rgb-10bit.ivf`, `gbrp10le`: its 3,498 bytes have SHA-256
  `29998174d831bc6c939bfe3dd4c00104aa44748370249c01e4bb74401f6d0635`.

The encoded files are covered by this repository's licence.

## Synthetic RealVideo 4 sequences

The `rv40-*.mkv` inputs contain pictures generated for this repository, with no third-party
photography, film footage, or sound. They are distributed under the repository's licence.
The encoder was [NihAV](https://github.com/Pheo/nihav) at commit
`635e417065c8dee4e7cab8dc51ab597ae57f9345`.
No NihAV source or binary is distributed with this module; it was used only to encode fixtures.

The source is sixteen 96x64 YUV420 frames at 25 fps. For frame `n`, the luma sample `(x,y)`
is `16 + ((3*x + 5*y + 7*n) % 220)`. Chroma plane `c` (1 for U, 2 for V), at 48x32,
is `64 + ((2*x + 3*y + n*(c+1)) % 128)`. The RV40 encoder tests were given this source,
and their output was saved without changing the encoder. Encoding options were:

- `rv40-intra`: `frame_order=I`, `loop_filt=false`, `quant=17`, `me_mode=diamond`, 11 frames.
- `rv40-ipb`: `frame_order=IBPB`, `loop_filt=true`, `quant=17`, `me_mode=hexagon`, 9 frames.
- `rv40-adaptive`: `frame_order=dynamic`, `loop_filt=true`, `me_mode=umh`, 9 frames.
- `rv40-slices`: `frame_order=IBBBPBBB`, `loop_filt=true`, `quant=12`, `me_mode=hexagon`,
  `slice_size=4096`, `coding_set=2`, 13 frames, up to four slices per picture.

PyAV 17.1.0 remuxed the RealMedia packets into Matroska without re-encoding, with the 26-byte
`VIDO/RV40` header prepended to the eight codec-private bytes. `rv40-legacy-clock.mkv` contains
the same packets as `rv40-ipb.mkv`, but stamps each B picture one millisecond after its preceding
stored reference. It exercises the RV40 clock correction required by legacy Matroska muxers.

`rv40-cluster-wrap.mkv` derives from `rv40-slices.mkv` under the same licence. It keeps
its picture payloads and presentation times, except for adding 8,120 milliseconds modulo
8,192 to the codec clock of every slice. It remuxes the 13 blocks in decoding order into
six clusters holding 2, 3, 1, 3, 1, and 3 blocks, at timestamps 0, 80, 200, 240, 360,
and 400 milliseconds. The cluster boundaries separate the future references from their
B pictures. FFmpeg 9.1 decodes the fixture to the exact `rv40-slices.yuv` samples.

The `.yuv` expectations in `../goldens/` were decoded independently by FFmpeg through PyAV,
in presentation order, with tightly packed Y, U, then V planes. They are exact sample references.
The legacy-clock fixture uses `rv40-ipb.yuv`.

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `rv40-intra.mkv` | 16380 | `3af36d05b064964728c20e7629c8828880323f4ad61e6a94ac845a0a372a35f0` |
| `rv40-ipb.mkv` | 7264 | `0ef4c5e11db32a8d00475e81fc339112805f2e38381d1037b3bafff8aa64277d` |
| `rv40-adaptive.mkv` | 14626 | `f22405aedca2e28350698f838ac59a9f483bf0233a73e50cc32dfb00db8880a5` |
| `rv40-legacy-clock.mkv` | 7264 | `3f0ae80c6a2a54412c938a7105ffc1c6a5df2eb580f90454d7ec85d43f31f01a` |
| `rv40-slices.mkv` | 11480 | `dc302d9e5a7fbb393a248fa6f14ccd2822353842e44c4019d422bb194b4bae36` |
| `rv40-cluster-wrap.mkv` | 11193 | `03987af157225ef8934b9a9986369115ba8878f452f29d973867018f2e5d5756` |
| `../goldens/rv40-intra.yuv` | 101376 | `e47cac82c2655dd85976bb5fd802b48fcf839c0a7fb071749e622098d767eb8d` |
| `../goldens/rv40-ipb.yuv` | 82944 | `1017f69a52657dcf75e9fc8a9d6662b87f624a28a8676a2cb045a7375f523485` |
| `../goldens/rv40-adaptive.yuv` | 82944 | `24ca1301f039a0db96a0295c70413c70446a7ac5cf1507372efd4f96f8be59fe` |
| `../goldens/rv40-slices.yuv` | 119808 | `99925cc1a90074afa3fc7e9616e0ba6bfa56c4429dfbc198adc577b50e9f821d` |

## Repacked HEIF stills

`edited-hevc-main10-orient.heic` carries the first access unit of the synthetic
`ffmpeg-hevc-sao-boundary-main10.mp4` as one HEVC Main 10 item. Its `irot` and `imir`
properties exercise ordered rotation and mirroring, and a linked EXIF record contains
an Orientation field and a camera make. Its `thmb` points to a separate 32x32
blue picture produced from `color=c=blue:s=32x32:r=1` by FFmpeg and libx265 with
`-frames:v 1 -pix_fmt yuv420p -tag:v hvc1 -x265-params pools=none:frame-threads=1:log-level=error`.
The thumbnail repeats the HEVC parameter sets before its first coded slice. A second thumbnail
points at the same coded picture with inconsistent 64x64 spatial extents. A third thumbnail is
16x16 red, generated by FFmpeg from `color=c=red:s=16x16:r=1` with
`-frames:v 1 -c:v mjpeg -threads 1 -pix_fmt yuvj420p`.

`edited-hevc-grid.hif` places the first access units of the synthetic `ffmpeg-hevc-main.mp4`
and `ffmpeg-hevc-sao-boundary-main.mp4` side by side, clipping the last column and row of
tiles to 184x60. Its grid descriptor is stored in `idat`. The directory uses 32-bit item
identifiers and 16-bit property associations.

The oriented and grid files store the first coded item in two noncontiguous extents. The `hvcC` boxes carry
the source streams' parameter sets.

- `edited-hevc-main10-orient.heic`: 9,312 bytes, SHA-256 `82434a6f87c415d4c82d4507f29cd9cbc10c4362768921e0332abb915189175e`.
- `edited-hevc-grid.hif`: 4,762 bytes, SHA-256 `ce11b2cee2668bffeae99ab0a0f086230ada46aef6eecddbb65336d63a13bbed`.
- License: same as this repository.

`edited-hevc-clean-aperture.heic` remuxes the first access unit of the same Main 10
clip. The item rotates the coded picture a quarter-turn counterclockwise, extracts a
32x24 clean aperture from offset (8,24) in the rotated picture, and mirrors it horizontally.
It contains 1,458 bytes and has SHA-256
`d513bb356785d97c93a0960abb05bfcf18cf88638eae9de88d33012ea6b7e6ea` under the same license.

## HEVC 4:2:2 intra still

`ffmpeg-hevc-main422-intra.hevc` is a synthetic 128x80, 10-bit 4:2:2 picture generated by FFmpeg
7.1.5 with libx265. It exercises paired chroma transform flags, chroma intra prediction, and
in-loop filtering of chroma planes at full luma height.

```sh
ffmpeg -f lavfi -i 'testsrc2=s=128x80:r=1' -frames:v 1 -filter_threads 1 \
  -c:v libx265 -pix_fmt yuv422p10le -profile:v main422-10 \
  -x265-params 'keyint=1:pools=none:frame-threads=1:info=0:log-level=error' \
  -f hevc ffmpeg-hevc-main422-intra.hevc
```

- Size: 2,298 bytes.
- SHA-256: `802fb7ef43c92a50442d4f6dc99ea5e8a2ace6c8a773f54a8a7fa5417ad60f17`.
- FFmpeg `-pix_fmt yuv422p10le -f framemd5`: `bfa28338f5cacdc7410ff40cc231df39`.
- License: same as this repository.

`edited-hevc-422-grid.hif` remuxes four copies of `ffmpeg-hevc-main422-intra.hevc` from
its MP4 sample form into a two-by-two HEIF grid. The grid clips the right and bottom edges to
248x156, and the first tile uses split extents. Its RGB8 test checksum is computed from the
FFmpeg 10-bit planes, rounded to eight bits, interpolated horizontally and converted with the
studio-range BT.601 matrix. The fixture is 9,907 bytes and has SHA-256
`31dd270a5cf79bbf0b5938bf91925577ea68ff526283a948fd4d96f20331b89f` under the same license.

## Repacked HEIF identity-derived stills

`edited-hevc-identity.heic` stores the first coded picture of `ffmpeg-hevc-main.mp4` with a
rotation. Two `iden` items reference it in order, first cropping and mirroring the rotated
source and then rotating the result. The outer identity inherits its source extent.

`edited-hevc-identity-grid.heic` stores the first coded picture of that same MP4 and the
first picture of `ffmpeg-hevc-sao-boundary-main.mp4`. The left tile derives through two
successive aligned crops and the right tile through one crop. The grid clips both tiles
at its bottom edge and the right tile at its right edge. Neither fixture assigns a coded
data extent to its identity items.

- `edited-hevc-identity.heic`: 3,560 bytes, SHA-256 `ef0e2ff2a605f7898253b05d3918e65b430fe5c0d21ccea4b838f5bebafbf65d`.
- `edited-hevc-identity-grid.heic`: 4,954 bytes, SHA-256 `9e143f7dfe24321dd46e5227bfd3e2ac872c0ccbd6b6c65ab07eef38d188bb43`.
- License: same as this repository.

## HEIF stills with auxiliary alpha

The color item is a synthetic 40x32 `testsrc2` picture. Its auxiliary image holds
the opacity ramp `3*X+4*Y` in the reconstructed luma plane. The fixtures cover legacy
HEVC and MIAF alpha type URNs, eight- and ten-bit monochrome HEVC, a YCbCr 4:2:0
auxiliary item, and alpha inherited through a rotated identity. The premultiplied
example contains a `prem` reference and applies the same rotation to both items.
The ten-bit source ramp `12*X+16*Y+2` has the same eight-bit result after removing
its two low bits.

The source clips were generated with FFmpeg 7.1.5 and libx265 from one frame of
`testsrc2=s=40x32:r=1` or `nullsrc=s=40x32:r=1` with FFmpeg's `format` and `geq`
filters. The ramp uses neutral chroma for the 4:2:0 variant. All clips use
`-frames:v 1 -filter_threads 1 -tag:v hvc1 -c:v libx265` with
`-x265-params lossless=1:pools=none:frame-threads=1:info=0:log-level=error`.
The pixel formats and profile options are `yuv420p` / `main`, `gray` / `main444-8`,
and `gray10le` / `main444-10`. The HEIF files store the first MP4 sample and its
`hvcC` parameters.

- `edited-hevc-alpha-monochrome.heic`: 2,593 bytes, SHA-256 `b5872621e9babf4fcc631ae728df6ae3e7e84830b123055f0346d2fa10aef589`.
- `edited-hevc-alpha-premultiplied.heic`: 3,030 bytes, SHA-256 `c980c1720bbccc614537e510015bc130e3b9569f0e580be2534f6fdf785ca124`.
- `edited-hevc-alpha-identity.heic`: 2,693 bytes, SHA-256 `b0092a55820ef195c037a385b40b9dea383346221b57f92c21a1a0a6728cb83c`.
- `edited-hevc-alpha-grid.heic`: 5,187 bytes, SHA-256 `799d37a479871ef7918b631902a859025f687d66ae501e1374715dfbf5a484f3`. Two grids of 40x32 tiles produce a 77x29 raster. The second alpha tile uses the inverted ramp `255-3*X-4*Y`.
- License: same as this repository.

## HEIF grid of transformed tiles

Two grids of two 64x64 tiles hold a synthetic color gradient and its opacity ramp. Every tile uses
the same `clap` property, which keeps the whole tile, and the same `irot` property with angle zero.
The tests change these properties to turn and crop the tiles. libheif 1.23.7 with x265 4.3 encoded
the 8-bit HEVC pictures, in 4:4:4 for the color and monochrome for the opacity.

- `generated-hevc-transformed-tiles.heic`: 1,784 bytes, SHA-256 `98efece2ff58f2ea1bf62d37f2a5c540bc57568d92cd33a054f382c7a54c8d3e`.
- License: same as this repository.

## HEIF stills cut from a video

FFmpeg 7.1.5 and libx265 encoded four black 64x64 pictures followed by two of
`testsrc2=s=64x64:r=1,format=yuv444p`, with `-force_key_frames 4` and
`-x265-params bframes=0:min-keyint=20:keyint=250:open-gop=0:scenecut=0:rc-lookahead=5`.
Each file stores one of the last two pictures, which both use the `TRAIL_R` NAL unit type. The first
holds intra slices only, and the second predicts from the picture that its file omits.

- `generated-hevc-trailing-intra.heic`: 2,353 bytes, SHA-256 `f28439c3d589233c53ceb250be26c4995687480e055d33c6270a66efcb181e2c`.
- `generated-hevc-trailing-predicted.heic`: 1,737 bytes, SHA-256 `2788606897f8c4c55da999ab0468d10164ad31dc0eeb6041c454095474011e2a`.
- License: same as this repository.

## HEIF 4:4:4 stills and grids

These files remux the first 4:4:4 frames of the synthetic 8- and 10-bit HEVC videos documented above.
The still stores the 107x73 eight-bit frame as its primary picture and the 96x64 ten-bit frame as a thumbnail.
The grid stores two copies of the eight-bit frame with centered, 105x71 clean apertures.
The odd crop offset and tile width exercise full-resolution chroma. The grid cuts the second tile
and both bottom edges to give a 207x69 picture.

- `edited-hevc-444-still.heic`: 3,883 bytes, SHA-256 `88701b479fc41aff27a891361d0df3cfc157a6595a344ac6610cce7071d7da34`.
- `edited-hevc-444-grid.heic`: 5,213 bytes, SHA-256 `380bd6bcb40c9b7cd254bd4002917d549f26013cd1ca740dc77d61f75368de49`.
- License: same as this repository.

## Monochrome HEIF stills and grids

These files remux the same synthetic monochrome HEVC sources as the alpha fixtures above.
The still stores the full-range eight-bit ramp as its primary picture and the studio-range
ten-bit ramp as its thumbnail. The grid stores the ramp and its inverse in two full-range
tiles. Each tile has a clean aperture at (1,1) with an odd width of 37 samples. The right
and bottom grid edges clip the output to 73x29.

- `edited-hevc-monochrome-still.heic`: 2,215 bytes, SHA-256 `931c3d16f25e7a6d273eefda7d5cf780656c14d1bcf0283b3a7d003be36415ba`.
- `edited-hevc-monochrome-grid.heic`: 1,978 bytes, SHA-256 `ae029e42a912ea6ba153e09a1b15b7e8f8438c80ceffbec5ed5951ce85e28788`.
- License: same as this repository.

## JPEG items in HEIF

Both HEIF containers store the same JPEG frame generated by FFmpeg 7.1.5 from
`testsrc2=s=40x32:r=1` with `-frames:v 1 -filter_threads 1 -c:v mjpeg -threads 1 -pix_fmt yuvj420p`.
The first stores the complete JPEG as its primary item. The second keeps the first 272 bytes,
up to the start-of-scan marker, in a `jpgC` property. It stores the remainder in the item and
rotates the output a quarter-turn counterclockwise.

- `edited-heif-jpeg-still.heif`: 1,305 bytes, SHA-256 `3bb05c634927c40873b382014c6d495322403ed8416a44a2ce57ac3018a40e3d`.
- `edited-heif-jpeg-split.heif`: 1,324 bytes, SHA-256 `6db72219575b0b99ef96afec43c525918a82e35a58e05db4a193da5461168585`.
- License: same as this repository.


### HEVC Main12 4:2:0 inter video

`ffmpeg-hevc-main12.hevc` and `ffmpeg-hevc-main12.mp4` share one twelve-picture
96×64 I/P/B sequence generated from synthetic 12-bit YCbCr. The `.yuv` file
contains the native little-endian 12-bit planes decoded by FFmpeg 9.1, in
presentation order. The source generator uses integer arithmetic.

```python
import struct

with open("main12-source.yuv", "wb") as output:
    for frame in range(12):
        for component in range(3):
            width, height = (96, 64) if component == 0 else (48, 32)
            for y in range(height):
                for x in range(width):
                    shift = 3 * frame // (1 if component == 0 else 2)
                    moving = (x + shift) % width
                    fine = (x * 13 + y * 7 + frame * 11 + component * 17) % 47
                    if component == 0:
                        inside = 14 <= moving < 54 and 13 <= y < 43
                        shade = (41 * moving + 73 * y if inside else 11 * moving + 17 * y) + fine
                        sample = 1810 + shade % 2100 if inside else 384 + shade % 1000
                    else:
                        phase = ((moving // 7 + y // 5 + component) & 1) * 490
                        sample = 1200 + (51 * moving + 31 * y + component * 321 + phase + fine) % 1800
                    output.write(struct.pack("<H", sample))
```

The encoder was libx265 from FFmpeg 7.1.5. `ffmpeg9` denotes the FFmpeg 9.1
reference executable.

```sh
ffmpeg -f rawvideo -pix_fmt yuv420p12le -video_size 96x64 -framerate 24 \
  -i main12-source.yuv -map 0:v:0 -frames:v 12 -an -c:v libx265 \
  -profile:v main12 -pix_fmt yuv420p12le -color_range pc -colorspace bt709 \
  -color_primaries bt709 -color_trc bt709 -tag:v hvc1 -preset medium \
  -x265-params 'pools=none:frame-threads=1:wpp=0:open-gop=0:scenecut=0:keyint=12:min-keyint=12:bframes=2:b-adapt=0:qp=23:aud=1:log-level=error' \
  ffmpeg-hevc-main12.mp4
ffmpeg -threads 1 -i ffmpeg-hevc-main12.mp4 -map 0:v:0 -c copy \
  -bsf:v hevc_mp4toannexb -f hevc ffmpeg-hevc-main12.hevc
ffmpeg9 -threads 1 -i ffmpeg-hevc-main12.mp4 -map 0:v:0 -fps_mode passthrough \
  -c:v rawvideo -threads 1 -pix_fmt yuv420p12le -f rawvideo ffmpeg-hevc-main12.yuv
```

| Fixture | Bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-main12.hevc` | 11,371 | `ca56bc7ba69f4e395efdd7eedb2c13da763976ac1f3e11e3e89a3c70dbcaaedc` |
| `ffmpeg-hevc-main12.mp4` | 12,384 | `6cff4644ec42b7a5ff3d6aa74c54b6f7b3d2bd91fe6f33a355f89d602e838bd2` |
| `ffmpeg-hevc-main12.yuv` | 221,184 | `430763964b9c2febe61f0e2a91623711363c01a4e1aa8911bfc4a53cc00262cc` |

### H.265 Main 12 with scaled sample-adaptive offsets

The scaled fixtures are derived from the twelve-picture Main 12 sequence above.
Its PPS has transform skip disabled. Set the PPS extension-present and range
extension flags, leave the other extension flags, cross-component prediction,
and chroma QP offset list clear, and set the log2 SAO offset scales to 2 for
luma and 1 for chroma. Preserve the RBSP trailing bit and escape the resulting
PPS as an ordinary NAL unit.

The Annex B copy replaces the PPS before its slices. The MP4 copy replaces that
same PPS in the existing hvcC decoder configuration and adjusts the enclosing
box lengths. Its media data precedes the movie box, so coded pictures, chunk
offsets and presentation timestamps are shared with the original MP4.

FFmpeg 9.1 decodes all twelve pictures in both containers to identical native
YUV420p12le. The scaled output differs from the original in 52,000 luma, 2,186
Cb and 1,257 Cr samples. The original source license applies to these derivatives.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-main12-sao-scale.hevc` | 11,373 | `8efccb15b2f78dcbf8db85f0ce048b28d15c1d0647363db07e723d6d0ec3d14e` |
| `ffmpeg-hevc-main12-sao-scale.mp4` | 12,386 | `40853498d925825c4ef8343a7ec7713656ede8eb65356a0a1d23a148f1775fdc` |
| `ffmpeg-hevc-main12-sao-scale.yuv` | 221,184 | `7173fc990623f3591bde49048e427ff51973c2a1a64c1bcbb692aea98d7d89d6` |

## Identity-matrix HEIF color planes

The source clips have one 40x32 frame. FFmpeg 7.1.5 and libx265 encoded
`testsrc=s=40x32:r=1` with `-frames:v 1 -filter_threads 1 -colorspace rgb -color_range pc -tag:v hvc1`
and `-x265-params lossless=1:pools=none:frame-threads=1:info=0:log-level=error`. The two
pixel formats and profiles are `gbrp` / `main444-8` and `gbrp10le` / `main444-10`.
The still's eight-bit primary carries an NCLX identity matrix. Its ten-bit thumbnail
signals the matrix in the HEVC SPS. Both tests compare to the RGB samples of the FFmpeg
decoded planes, with the ten-bit samples rounded to eight bits. The bottom-up RGB8 MD5
is `600595e651a5c538b967caf23fe5b154`.

The grid uses two 37x30 clean apertures from the eight-bit frame. It declares its identity
matrix on the grid item and clips the right and bottom edges to give a 73x29 raster.

- `edited-hevc-gbr-still.heic`: 3,877 bytes, SHA-256 `44969dfcabad57b3d862297176e9ac67f9e90a08c6695621832ec57c4dcd94e7`.
- `edited-hevc-gbr-grid.heic`: 4,183 bytes, SHA-256 `3eb0e054bcd8b4c33d786ffb83e2c25e618c4fc3ed681fb94989333695bba24b`.
- License: same as this repository.

### HEVC 12-bit 4:2:2 and 4:4:4 inter video

The `ffmpeg-hevc-main422-12` and `ffmpeg-hevc-main444-12` fixtures
exercise progressive YCbCr video at a shared 12-bit depth with base
transform precision and unscaled SAO. The flats, gradients, and wrap
points in Y, Cb, and Cr vary independently. Each clip has nine displayed
pictures (IBBPBPIBP) in two closed IDR groups. The conformance windows
crop to 110×71 in 4:2:2 and 107×73 in 4:4:4.

FFmpeg 7.1.5 encoded the clips with libx265 and remuxed each from MP4 to
Matroska and Annex B. FFmpeg 9.1 decodes the MP4 and Matroska files into
the same planes. FFmpeg 7.1.5 also gives identical planes when decoding
each Annex B stream directly. The oracle files store Y, Cb, and Cr in
display order with little-endian 16-bit words.

```sh
params='pools=none:frame-threads=1:wpp=0:log-level=error:keyint=6:min-keyint=6:scenecut=0:open-gop=0:bframes=2:b-adapt=0:repeat-headers=0:info=0:weightp=1:weightb=1:tu-intra-depth=3:tu-inter-depth=3:rect=1'
for sampling in 422 444; do
    if [ "$sampling" = 422 ]; then
        size=110x71
    else
        size=107x73
    fi
    format="yuv${sampling}p12le"
    stem="ffmpeg-hevc-main${sampling}-12"
    source="nullsrc=size=$size:rate=24,format=$format,geq=lum='mod(109*X+233*Y+119*N,4096)':cb='mod(357*X+61*Y+211*N,4096)':cr='mod(57*X+325*Y+137*N,4096)'"
    ffmpeg -f lavfi -filter_threads 1 -i "$source" -frames:v 9 -map 0:v:0 -an \
        -c:v libx265 -threads 1 -preset fast -qp 25 -profile:v "main${sampling}-12" \
        -pix_fmt "$format" -color_range pc -colorspace bt470bg -x265-params "$params" -tag:v hvc1 "$stem.mp4"
    ffmpeg -i "$stem.mp4" -map 0:v:0 -c copy -bsf:v hevc_mp4toannexb -f hevc "$stem.hevc"
    ffmpeg -i "$stem.mp4" -map 0:v:0 -c copy "$stem.mkv"
    ffmpeg-9.1 -threads 1 -i "$stem.mp4" -map 0:v:0 -fps_mode passthrough \
        -c:v rawvideo -threads 1 -pix_fmt "$format" -f rawvideo "$stem.yuv"
done
```

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-main422-12.hevc` | 23966 | `56c052c220bb4b66dc4d1451665ba9d1b4570e6c03646cc03a761085e9e05d96` |
| `ffmpeg-hevc-main444-12.hevc` | 33575 | `6be25f1fe92cb268d9208fb4283a7ae5d19888d093a73135094184534aeb7790` |
| `ffmpeg-hevc-main422-12.mkv` | 24735 | `9b6ea9e42ac8aa255d6e6180e08d1514ab2b9cec637cb1899358f4a1ae8ffa30` |
| `ffmpeg-hevc-main444-12.mkv` | 34342 | `8d3b0558ff4e89aa28139576025f233180f728f1bae198095d44511f9821408f` |
| `ffmpeg-hevc-main422-12.mp4` | 24872 | `3ec28aa0bb4b70894bb71cf8ccfbecb39ac495b5034cbabcbf26eaf1e58a65f3` |
| `ffmpeg-hevc-main444-12.mp4` | 34478 | `adebfa022edb4da60a97d2a46846e3d4eb0318d1e788db4a2a22ab0be667fadd` |
| `ffmpeg-hevc-main422-12.yuv` | 281160 | `e2f80740f235b2e692d562b42280b12d2ff02f623aa953a111fb27f9006f88bc` |
| `ffmpeg-hevc-main444-12.yuv` | 421794 | `e10343fae6e77e0ace6e7cbf42d53c18970676e28ffe60f6276e96e094e783f1` |

These fixtures use the same license as this repository.

### HEVC 12-bit 4:4:4 with 8×8 transform skip

The synthetic clip has two 64×64 `yuv444p12le` pictures. Each 8×8 block
contains a positive impulse of 1280 and a negative one of 640 around
`800 + 384 * component + 32 * frame`. For block coordinates `(bx, by)`, the
positive impulse sits at `((5*bx + 3*by + 7*component + 3*frame) % 8,
(3*bx + 5*by + 5*component + 7*frame) % 8)`. The negative impulse is offset
by `(3, 5)` modulo 8.

[HM 16.8](https://github.com/listenlink/HM/tree/382e0a040c7f0189670c4aad9716d45db977b319)
encodes the source with the high-bit-depth build, `encoder_intra_main_rext.cfg`,
profile `main_444_12`, Main tier level 3.1, two frames at 24 fps and QP 16.
The input, internal and output depths are 12 bits. The maximum partition
depth is 3 and both transform-size logarithms are 3. Transform skip is
enabled with `TransformSkipFast=0` and `TransformSkipLog2MaxSize=3`.
Implicit and explicit residual DPCM, residual rotation, single significance
map context, Golomb–Rice parameter adaptation, high-precision prediction
weighting, cross-component prediction and extended precision are disabled.
The VUI signals full-range BT.709.

HM's decoder reports 126 signaled 8×8 transform skips per plane. FFmpeg
7.1.5 remuxes the Annex B stream to an `hvc1` MP4 at 24 fps. FFmpeg 9.1
decodes both containers to identical native sample planes and agrees
byte for byte with the HM reconstruction. The files are licensed under
the same terms as the repository.

- `hm-hevc-main444-12-transform-skip8.hevc`, 2,332 bytes, SHA-256 `115b1138819cc24b566ac0a4a59b733152d863ed5af611540aa19705047a19dc`.
- `hm-hevc-main444-12-transform-skip8.mp4`, 3,263 bytes, SHA-256 `a20d8772ec77628e5d4b6f54f469bab2778f5e1caa7b5c2844d7862b0ae2a9ba`.
- `hm-hevc-main444-12-transform-skip8.yuv`, 49,152 bytes, SHA-256 `665fff9e6574cd3ca3d177011268461b9486ce6c758c5e0173ca2807c8dcc1b2`.

### IVF streams

The `vp80-00-comprehensive-*.ivf` files are the VP8 test vectors of the WebM Project,
[`vp8-test-vectors`](https://chromium.googlesource.com/webm/vp8-test-vectors), unmodified. They are
published under the BSD license of that project for testing decoders. `ffmpeg-vp8-sign-bias.ivf` is
`vp8/sintel-signbias.ivf` of the FFmpeg FATE collection, a clip of *Sintel*, (c) copyright Blender
Foundation, durian.blender.org, under Creative Commons Attribution 3.0. FFmpeg 6.1 and libvpx 1.14
wrote the last one, which is under the terms of the repository:

```sh
ffmpeg -f lavfi -i testsrc2=size=96x64:rate=24 -frames:v 14 -c:v libvpx-vp9 -auto-alt-ref 1 \
    -lag-in-frames 12 -g 8 -f ivf ffmpeg-vp9-hidden.ivf
```

The digests in `cases/functional/ivf.swg` are those `vpxdec --i420 --md5` of libvpx 1.14 prints.

| Local file | Codec | Picture | Shown | Size | SHA-256 |
| --- | --- | --- | ---: | ---: | --- |
| `ffmpeg-vp8-sign-bias.ivf` | VP8 | 854x480 | 9 | 126,063 | `4d008fe41fbd14b3adc57b1ee48d0da25aab370717df07524c57bf13fd2e2104` |
| `ffmpeg-vp9-hidden.ivf` | VP9 | 96x64 | 14 | 7,003 | `a5cc745c8bf30297a1af2e35f0b99fd916d58191559aa4ab9f12c672650a3310` |
| `vp80-00-comprehensive-001.ivf` | VP8 | 176x144 | 29 | 15,850 | `e01278ada71e61d4b6f7b7d6ec1ebf8317d12501400b0ceff639e02d3ce7ccb5` |
| `vp80-00-comprehensive-002.ivf` | VP8 | 176x144 | 49 | 18,055 | `348b9d4dc50d888997c96001cc936ec15e15e31eddeec6c72d1659671ac24de4` |
| `vp80-00-comprehensive-003.ivf` | VP8 | 176x144 | 49 | 17,569 | `d5123023dfa81c94b5c9cda86a183f0dd11e70c09344642ef0e8b7b06df5c80c` |
| `vp80-00-comprehensive-004.ivf` | VP8 | 176x144 | 29 | 8,582 | `0550a581cf2c85e0bf82cdbed7c40ab1db9a7edd8e93ba79b7ec7685c3b94e73` |
| `vp80-00-comprehensive-005.ivf` | VP8 | 176x144 | 49 | 17,980 | `698f865dfdd150cbd0c8010e0c483f84ddcf1bd4450c8233ac31c4c7518bbc83` |
| `vp80-00-comprehensive-006.ivf` | VP8 | 175x143 | 48 | 76,262 | `46a74dbaa7ad895c11ed7699b1de1a050e55333a3a14d4eebed71f0e99fd6d76` |
| `vp80-00-comprehensive-007.ivf` | VP8 | 176x144 | 29 | 13,103 | `7c8191908d724f446ddd3d415e4a487fa7c11eb94f69190bf2cab938c8b52ece` |
| `vp80-00-comprehensive-008.ivf` | VP8 | 1432x888 | 2 | 47,323 | `553fb67d473c8b21c06d144fae05e647190dafa8fb54a790c9cf085bee74bac0` |
| `vp80-00-comprehensive-009.ivf` | VP8 | 176x144 | 49 | 34,072 | `52d7e373bbecefdfb8e80522e628ea15c3ac3c1dfe18822baa8ed2ac1394589b` |
| `vp80-00-comprehensive-010.ivf` | VP8 | 320x240 | 57 | 58,448 | `df220c09c1553c39b6e6c6eb42d220427065e57cc54ebcd33254f05725f8fc6f` |
| `vp80-00-comprehensive-011.ivf` | VP8 | 176x144 | 29 | 16,130 | `8826d37f4fb2332f8c694382ebb1a53c209b903feebead08af5cdcfe1703db53` |
| `vp80-00-comprehensive-012.ivf` | VP8 | 176x144 | 29 | 22,131 | `504d6d942bb665a48750c0bcda4e7b148723422807adb58411845833c1299f81` |
| `vp80-00-comprehensive-013.ivf` | VP8 | 176x144 | 29 | 15,858 | `d721d4b2c91f48a200220f02fd356fcf9777099988fc8c703d8924d2039901f2` |
| `vp80-00-comprehensive-014.ivf` | VP8 | 175x143 | 49 | 196,808 | `f2848f9f098c12f1179edb477b16a87fe1b4dbda1df253997300fdc0b0effd9a` |
| `vp80-00-comprehensive-015.ivf` | VP8 | 320x240 | 260 | 152,288 | `bed192ee30432b30f43cf0f8cc9931f42f596413f801d8d91cac22d2e8d8bd0c` |
| `vp80-00-comprehensive-016.ivf` | VP8 | 176x144 | 29 | 4,952 | `f1864da217b83dda5d31cf6bce15b0e1ec58138825f461c0d5aa2b66b2c53320` |
| `vp80-00-comprehensive-017.ivf` | VP8 | 176x144 | 29 | 2,582 | `1377f7be0851664f227d362b4aa09a05aff7320eda09cac75b4f1e8f573c1b53` |

### Video coded in RGB

FFmpeg 6.1 wrote these 98 by 66 streams, which are under the terms of the repository. Their planes
hold green, blue and red, matrix coefficients zero of H.273.

```sh
SOURCE='-f lavfi -i testsrc2=size=98x66:rate=24'
ffmpeg $SOURCE -frames:v 6 -vf format=gbrp -c:v libx264rgb -bsf:v filter_units=remove_types=6 \
    -crf 18 -bf 2 -threads 1 x264-rgb.mp4
X265='crf=16:bframes=2:info=0:pools=1:frame-threads=1'
ffmpeg $SOURCE -frames:v 6 -vf format=gbrp -c:v libx265 -x265-params $X265 -tag:v hvc1 x265-gbr.mp4
ffmpeg $SOURCE -frames:v 4 -vf format=gbrp10 -c:v libx265 -x265-params $X265 -tag:v hvc1 x265-gbr-10.mp4
```

The digests in `cases/functional/rgb.swg` cover the pictures FFmpeg decodes to `gbrp`, interleaved
as RGB. Deeper samples are first rounded to eight bits.

| Local file | Stream | Size | SHA-256 |
| --- | --- | ---: | --- |
| `x264-rgb.mp4` | H.264 High 4:4:4 Predictive, 8-bit, six pictures | 9,108 | `a0549b4ad9241127c01cbd78ad28e960ccf813428534682e85f46b9f950d0506` |
| `x265-gbr.mp4` | H.265 Main 4:4:4, six pictures | 7,803 | `eee9d6a644c4014e1c5e9f149bcc069d40c4f69abc1fbf9e2d6fa7554aa57c3c` |
| `x265-gbr-10.mp4` | H.265 Main 4:4:4 10, four pictures | 6,172 | `d11456fa441380fa6a8ce6f483662d1d89055cdeaa2a963c8744c7fba98461bc` |

### HEVC lossless coding units

FFmpeg 6.1 and libx265 encode eight 96x64 pictures of `testsrc2=size=96x64:rate=24` in 4:2:0. The
encoder chooses between lossless and quantized coding units, so both loop filters meet the two
kinds side by side. The stream carries the MD5 of every picture, which the test checks.

```sh
ffmpeg -f lavfi -i testsrc2=size=96x64:rate=24 -frames:v 8 -pix_fmt yuv420p -c:v libx265 \
    -x265-params frame-threads=1:pools=none:info=0:hash=1:keyint=4:cu-lossless=1:crf=14:bframes=2:rd=5 \
    x265-cu-lossless.hevc
```

- `x265-cu-lossless.hevc`, 8,137 bytes, SHA-256 `be7c557c587ac8d2144531a6dd1a7f71e30e648eece1a87b54e8590901a1403f`.
- Licensed under the same terms as the repository.

### HEVC 4:4:4 inter residual DPCM

Two synthetic clips have five 128×128 pictures at 24 fps. Each native
sample starts from `100 + 16 * component + texture`, where `texture` is
`((37*x + 23*y + 11*x*y + 17*component) % 35) - 17`. The five picture
strengths are `0, 20, -17, 26, -21`.

For the 8-bit clip, use `coordinate = y` on the left half and `x` on the
right. Add the picture strength when `(coordinate // 2 + component) % 2`
is one and subtract it otherwise. For the 12-bit clip, split `(x, y)` into
8×8 block coordinates `(bx, by)` and local coordinates `(sx, sy)`. Swap
`sx` and `sy` on odd `bx + by + component`. Set the step position to
`1 + ((3*bx + 5*by + 7*sy + 2*component) % 7)` and the step level to
`((7*bx + 3*by + 5*sy + component) % 9) - 4`. Add the floor of
`level * strength / 4` before the step and its negative after it. Shift the
final sample left by four bits.

[HM 16.8](https://github.com/listenlink/HM/tree/382e0a040c7f0189670c4aad9716d45db977b319)
encodes them with its high-bit-depth build, `encoder_lowdelay_P_main.cfg`,
Main tier level 3.1, maximum partition depth 3, 8×8 transform blocks and
explicit residual DPCM. Implicit residual DPCM, SAO and deblocking are
disabled, and the VUI signals full-range BT.709. The `main_444_12` clip uses
base QP 8, `TransformSkip=1`, `TransformSkipFast=0`,
`TransformSkipLog2MaxSize=3`, PPS sign hiding and WPP. The `main_444` clip
uses lossless cost mode at QP 0 with forced transquant bypass.

The HM decoder reads 1,129 horizontal and 1,125 vertical RDPCM blocks
in the first clip. It reads 1,109 on the second WPP row and consumes all
coefficient signs in 8,702 RDPCM groups despite the PPS sign-hiding flag.
The bypass clip has 1,536 blocks in each direction and reconstructs its
source exactly. FFmpeg 7.1.5 remuxes each Annex B stream to an `hvc1` MP4.
FFmpeg 9.1 native planar decode agrees with HM and gives identical samples
from both containers. The files are licensed under the same terms as the
repository.

- `hm-hevc-main444-12-rdpcm-skip.hevc`, 93,910 bytes, SHA-256 `7ddc194fa2feaa524737bde9030151a801a2b2089fa4a815d643f8ad3e54d46a`.
- `hm-hevc-main444-12-rdpcm-skip.mp4`, 94,873 bytes, SHA-256 `51c0e9de7b509a2a9ff91bcb015ed86f33528ba575465ec3f7450653587a56b3`.
- `hm-hevc-main444-12-rdpcm-skip.yuv`, 491,520 bytes, SHA-256 `6e6eac7863a2f21700446df2e75d5ec90b16a5ea38c6737e48a92a06ee9541a7`.
- `hm-hevc-main444-8-rdpcm-bypass.hevc`, 61,838 bytes, SHA-256 `cf649c1c428783d6375b82ecbedc9f4e2101d07eeaf1c61c2fcf6aeaaa4bd058`.
- `hm-hevc-main444-8-rdpcm-bypass.mp4`, 62,799 bytes, SHA-256 `4a04c4de8b4fecde2a427b51d6b4afb1fd2ed47d6dbd387b754cd03de6c6a3f6`.
- `hm-hevc-main444-8-rdpcm-bypass.yuv`, 245,760 bytes, SHA-256 `62fac4df457d4cd0c7ae05b6d2ed8ab0322f38f2b2bbe0be6bd1e4a7b9a5223b`.

## HEVC Main12 stills in HEIF

The primary, thumbnail and grid use the first access unit of the
`ffmpeg-hevc-main12.mp4` fixture above, with full-range BT.709 color. The thumbnail
crops it to 48x32. The grid assembles four copies with separate item identifiers and
clips the outer edges to 190x126. The RGB tests use the independently reconstructed
12-bit samples in `ffmpeg-hevc-main12.yuv`, with rounding and 4:2:0 chroma interpolation.

The alpha fixture attaches a 96x64 full-range opacity ramp encoded by FFmpeg 7.1.5
and libx265 from `nullsrc=s=96x64:r=1,format=yuv420p12le`. The `geq` expression
`min(4095,32*X+19*Y+7)` supplies luma. The two chroma planes vary as
`mod(73*X+297*Y+101,4096)` and `mod(321*X+59*Y+2301,4096)`, respectively,
so an opacity-only decoder must traverse their coded residuals.
The encoder uses `-profile:v main12 -pix_fmt yuv420p12le -tag:v hvc1` and
`-x265-params lossless=1:pools=none:frame-threads=1:info=0:log-level=error`.

The HLG fixture encodes one frame of `testsrc2=s=32x32:r=1,format=yuv420p12le`
with the same Main12 format and lossy defaults. FFmpeg's `hevc_metadata` filter
sets SPS color primaries and matrix coefficients to BT.2020 and the transfer
characteristics to 18. The container leaves the transfer signal in the SPS.

- `edited-hevc-main12-still.heic`: 9,456 bytes, SHA-256 `62eacafb9bcf9ca77f48a5be7c48a6f86b905cda24648671f64777f59194303a`.
- `edited-hevc-main12-grid.heic`: 18,767 bytes, SHA-256 `8d1b19876d1490571a27e0a614b26fc1e57ef21b1f88ef3834949b7772d4a488`.
- `edited-hevc-main12-alpha.heic`: 16,181 bytes, SHA-256 `30d70eba8a7778451f77ea1f17363d3b6ad98755bac5f3c61e3347a4b23d808b`.
- `edited-hevc-main12-hlg.heic`: 797 bytes, SHA-256 `a7a878afd81b53c84c353c56fb83d96ae3e5ae1ce40715a64e896231c7ef0364`.
- License: same as this repository.

### HEVC 12-bit 4:2:2 and 4:4:4 stills in HEIF

The 4:2:2 still and its thumbnail use the first access unit of
`ffmpeg-hevc-main422-12.mp4` above. The thumbnail has a 56×35 centered
clean aperture. The 4:4:4 grid uses the first access unit of
`ffmpeg-hevc-main444-12.mp4` four times with distinct item identifiers,
cropping the last row and column of tiles from 214×146 to 213×145.
Both containers signal full-range BT.601. The expected pixels come from
the corresponding FFmpeg raw video fixtures.

The 4:4:4 identity-matrix still uses FFmpeg 7.1.5 and libx265 with a
40×32 `nullsrc` at 1 frame per second, formatted as `gbrp12le`. The
`geq` filter sets R to `mod(67*X+293*Y+1020,4096)`, G to
`mod(173*X+19*Y+12,4096)`, and B to `mod(219*X+53*Y+105,4096)`.
The encoder uses `-profile:v main444-12 -pix_fmt gbrp12le -tag:v hvc1
-color_range pc -colorspace rgb` and
`-x265-params lossless=1:pools=none:frame-threads=1:info=0:log-level=error`.
The range and matrix come from the SPS. FFmpeg decoded the reference,
which was rounded to 8 bits and packed in bottom-up RGB order.

- `edited-hevc-main422-12-still.heic`: 10,256 bytes, SHA-256 `6229ad30a9088dc5510be24a7bd2564f2272acd4156f4547968f4fd891a54bc6`.
- `edited-hevc-main444-12-grid.heic`: 25,615 bytes, SHA-256 `00ce8dd547113d768482bcdb9a158321e690b4ca1e7870a3cd6257d333ff4d55`.
- `edited-hevc-main444-12-gbr.heic`: 6,951 bytes, SHA-256 `084f3ec1543a07d8e9823ec56a9932689a9ffdea02453ec0e9f7a7da62001254`.
- License: same as this repository.

### HEIF image overlays

The two fixtures compose 32×32 lossless HEVC tiles. FFmpeg 7.1.5 and libx265
encode constant `gbrp` planes from a `nullsrc` at 1 frame per second with
`geq=r=60:g=40:b=30` and `geq=r=200:g=100:b=50`. The opacity item has
`format=yuv420p,geq=lum=128:cb=128:cr=128,setrange=full`. The encoder uses
`-tag:v hvc1 -color_range pc` and
`-x265-params lossless=1:pools=none:frame-threads=1:info=0:log-level=error`.
The RGB items use profile `main444-8` and `-colorspace rgb`. The opacity
item uses profile `main`.

An `iovl` item places the first tile at (−10, 5) and the second tile with
the auxiliary opacity at (16, −7), on a 36×27 translucent canvas. The
nested fixture places that same image at (1, 1) on an opaque 38×29 canvas.
The inner item uses signed 16-bit offsets and the outer item uses 32-bit
fields.

- `edited-hevc-overlay-alpha.heic`: 1,146 bytes, SHA-256 `8accebeca34cda7eb6f8e3b8e218795181f2c66880c225a9fab42df505eb0b2b`.
- `edited-hevc-overlay-nested.heic`: 1,247 bytes, SHA-256 `071d12353dc0814ac777ab75be3b10df77a13db6a3919abc6dbd45ff9fc1e86f`.
- License: same as this repository.

### Packed uncompressed HEIF

Each fixture stores a 9×7 image under the `unci` item type. At coordinates
`x,y`, the low eight bits of `29*x+17*y`, `13*x+39*y`,
`7*x+41*y`, and `91+19*x+23*y` give R, G, B, and A.

The `rgb3`, `rgba`, and `abgr` profiles use version 1 `uncC`. The
aligned `unci` fixture uses version 0 `uncC`, a `cmpd` table,
G-B-R byte order, 16-byte row alignment, and 64-byte tile alignment.
The padding is 0x51 for rows and 0x49 at the end of the tile.

- `edited-unci-rgb3.heif`: 445 bytes, SHA-256 `89871eb2f24b22891235d2302361bc2f8f0aa310001e036764c949a8c4f089b0`.
- `edited-unci-rgba.heif`: 509 bytes, SHA-256 `95c2967e2879d68c865deb615692cf9d9813016159fd7980c068b24066ab872b`.
- `edited-unci-abgr.heif`: 509 bytes, SHA-256 `8e182373c585dffc0394d54aa158a44ee441fe0a278cc85d9cbd7c1f7c867c0c`.
- `edited-unci-aligned.heif`: 574 bytes, SHA-256 `4d9cf260b1f70a0f7c332ec0363ba767445e7625fdce6fcc4b827988d0f21e64`.
- License: same as this repository.

### HEVC progressive monochrome video

The `ffmpeg-hevc-main400-8` and `ffmpeg-hevc-main400-10` fixtures
exercise progressive monochrome HEVC video in MP4, Matroska and Annex B.
Each clip uses nine procedural 107×73 luma pictures with two closed IDR
groups and I/P/B playback. The eight-bit clip signals studio range and
the ten-bit clip signals full range.

The reproducer uses FFmpeg 7.1.5 with libx265 at QP 21 and preset fast.
It selects `main444-8` for `gray` and `main444-10` for `gray10le`.
The actual SPS signals `chroma_format_idc = 0` for both formats.
The input is `nullsrc=size=107x73:rate=24` with luma
`16+mod(13*X+17*Y+11*N,220)` for the eight-bit sequence and
`mod(13*X+17*Y+11*N,1024)` for the ten-bit sequence. This is the x265
parameter set, with `range=limited` and `range=full` appended respectively.

```text
pools=none:frame-threads=1:wpp=0:open-gop=0:scenecut=0:keyint=6:min-keyint=6:bframes=2:b-adapt=0:qp=21:aud=1:weightp=1:weightb=1:info=0:log-level=error
```

FFmpeg copies the coded MP4 data to the Matroska container and
uses `hevc_mp4toannexb` for the elementary stream. FFmpeg 9.1
reconstructs identical luma in all three containers. The `.gray`
references store the visible luma in display order, using bytes
for 8-bit and little-endian words for 10-bit samples.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-main400-10.hevc` | 2988 | `d05c5b6dfb525c2d5cf5992acebd266b70d49c4c9ed7ebab59bbbe99f3b7d9e1` |
| `ffmpeg-hevc-main400-8.hevc` | 11024 | `2c636f648ac1081c7c09d8b62538a0a282fe8f9d869443d8af93c0eddde6edbe` |
| `ffmpeg-hevc-main400-10.mkv` | 3739 | `3e684d0590a3941b9d9e4d7f70e904260f153e69302b73c1428030751bffd686` |
| `ffmpeg-hevc-main400-8.mkv` | 11792 | `45d200598f5bc01d371991859b04ee447bf566a6d0399e1b9e24b8e534688cde` |
| `ffmpeg-hevc-main400-10.mp4` | 3899 | `135fe4bd98ecc902c458203d32fca94f3dd9f4d546852defab7f754a8f1915c6` |
| `ffmpeg-hevc-main400-8.mp4` | 11934 | `3899390ab56c6d2a48b3aa57fb70b31957bcfcd21998fb93b9743b2ab86eac51` |
| `ffmpeg-hevc-main400-10.gray` | 140598 | `2a09ec0fe36e2def115a331c58e8fd92eb2868ea5fc1eb30c035535350d2b0f9` |
| `ffmpeg-hevc-main400-8.gray` | 70299 | `126ce77861a1951cddc1295bdf26e845b1cdfe2ee458923f081cdaa13351af58` |

These fixtures use the same license as this repository.

### Tiled uncompressed HEIF

These fixtures use the same coordinate formula as the packed uncompressed
fixtures above. Each 34×10 image comprises four 17×5 tiles. Explicit
version 0 `uncC` signals 19-byte row alignment and 29-byte tile alignment.
The pixel- and row-interleaved fixtures store B-R-G. The component- and
tile-component-interleaved fixtures store A-B-G-R. Unused padding
contains 0xF0 after component or pixel rows and 0xD0 at tile boundaries.

- `edited-unci-packed-tiles.heif`: 1,478 bytes, SHA-256 `5cef4811b47f5e4876e26ba41eede11454a0330dc948b2c8ab39225cd7bde87e`.
- `edited-unci-planar-tiles.heif`: 1,950 bytes, SHA-256 `1077d71c1b131bc1e98b0141430c02962b08bbb8526543b6b52018216880981d`.
- `edited-unci-row-tiles.heif`: 1,478 bytes, SHA-256 `30a8dc894a9c92fd47e73f03bffad90ef184241e5bce9490edd37c9ac6de61f3`.
- `edited-unci-component-tiles.heif`: 2,182 bytes, SHA-256 `d6d3702b225cf34406ba229fb5fb7a9aa3c8c78227ceaf29cd695001b4b52f0c`.
- License: same as this repository.

### 16-bit uncompressed HEIF

The two 18×6 fixtures use a 2×2 tile grid, 32-byte row alignment, and
37-byte tile alignment. At coordinate `x,y`, the low 16 bits of
`19013*x+577*y+73`, `911*x+13979*y+11`, `3359*x+3311*y+523`, and
`1187*x+997*y+137` give R, G, B, and A.

The RGB16 item stores big-endian R-G-B pixel-interleaved samples. Its
thumbnail overlays the item at (−2, −1) on an opaque 10×4 canvas. The
RGBA16 item stores little-endian A-B-G-R component-interleaved samples.
Padding is 0xF5 after rows and 0xD5 at tile boundaries.

- `edited-unci-rgb16.heif`: 1,313 bytes, SHA-256 `8de62504c297d9b585151b6c8897a2d229ffb870bba8d8ae78f08ec343179f31`.
- `edited-unci-rgba16.heif`: 1,954 bytes, SHA-256 `fc104fc2d2d16e6fb56b63d879ad2f459f0e6bd286f2a1dd85e8ca792868694b`.
- License: same as this repository.

### HEVC 12-bit progressive monochrome video

The `ffmpeg-hevc-main400-12` fixtures exercise progressive 12-bit
monochrome video in MP4, Matroska and Annex B. The nine 107×73
procedural luma pictures use I/P/B prediction in two closed IDR
groups and signal full range. FFmpeg 7.1.5 with libx265 encoded them
with this recipe.

```sh
params='pools=none:frame-threads=1:wpp=0:open-gop=0:scenecut=0:bframes=2:b-adapt=0:qp=21:aud=1:weightp=1:weightb=1:range=full:info=0:log-level=error:keyint=6:min-keyint=6'
stem=ffmpeg-hevc-main400-12
ffmpeg -filter_threads 1 -f lavfi \
    -i "nullsrc=size=107x73:rate=24,format=gray12le,geq=lum='mod(109*X+233*Y+119*N,4096)'" \
    -frames:v 9 -map 0:v:0 -an -c:v libx265 -threads 1 -preset fast -profile:v main444-12 \
    -pix_fmt gray12le -color_range pc -colorspace bt470bg -x265-params "$params" -tag:v hvc1 "$stem.mp4"
ffmpeg -i "$stem.mp4" -map 0:v:0 -c copy "$stem.mkv"
ffmpeg -i "$stem.mp4" -map 0:v:0 -c copy -bsf:v hevc_mp4toannexb -f hevc "$stem.hevc"
ffmpeg-9.1 -threads 1 -i "$stem.mp4" -map 0:v:0 -fps_mode passthrough \
    -c:v rawvideo -threads 1 -pix_fmt gray12le -f rawvideo "$stem.gray"
```

FFmpeg 9.1 reconstructs identical visible luma from the three
containers. The oracle stores the values in display order as
little-endian 16-bit words.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-main400-12.hevc` | 7331 | `09c044043a5c5a4c47650389d90aa6887fb943e692e9005aafe6900c4e9a9f77` |
| `ffmpeg-hevc-main400-12.mkv` | 8084 | `81d92156f2fb81856ad5250c8d3be1c8f2554ce18aaca1e66d518b1ef1fbab77` |
| `ffmpeg-hevc-main400-12.mp4` | 8240 | `b3f56743730d6fe13162204e90e16d4e50683d6af5dcff0de99004182cfc532e` |
| `ffmpeg-hevc-main400-12.gray` | 140598 | `77f54e490573711c3b6b6f2bf3c644ea54c4dd54bd8d2dd277966878cdd4e338` |

These fixtures use the same license as this repository.

### Compressed uncompressed HEIF items

The two fixtures preserve the 9×7 coordinate pattern described above.
Python's zlib module encodes the RGB `rgb3` data as raw Deflate at
level 6 with `wbits=-15`, and the ABGR data as a level-6 zlib stream.
The Deflate item has a legacy zero-entry `icbr` property. The zlib
item has one `icef` range starting five bytes into the item data.

- `edited-unci-deflate.heif`: 485 bytes, SHA-256 `55086263cbfdce02db2e00cfaacadf7d11747ec25138667af58719141c6b3791`.
- `edited-unci-zlib.heif`: 565 bytes, SHA-256 `a5bd4c5d556a0e749fc05456466628eb16c6c1a97f0ad23ea9c7f29c700ef719`.
- License: same as this repository.

The `ffmpeg-hevc-annexb-hidden-reference` fixture exercises an explicit
`pic_output_flag` on a reference picture. The elementary stream contains
nine 96×64 progressive YUV420 pictures in two closed IDR groups. The
first group's P picture at POC 3 is decoded and retained, and the
next visible P picture announces it in the active reference set.

The source is synthesized with FFmpeg 7.1.5 and libx265.

```sh
source="nullsrc=size=96x64:rate=24,format=yuv420p,geq=lum='16+mod(5*X+7*Y+11*N,220)':cb='16+mod(3*X+9*Y+19*N,224)':cr='16+mod(11*X+5*Y+17*N,224)'"
params='pools=none:frame-threads=1:wpp=0:open-gop=0:scenecut=0:keyint=6:min-keyint=6:bframes=2:b-adapt=0:repeat-headers=1:aud=1:info=0:qp=23:log-level=error'
ffmpeg -f lavfi -filter_threads 1 -i "$source" -frames:v 9 -an \
    -c:v libx265 -threads 1 -preset fast -profile:v main -pix_fmt yuv420p \
    -x265-params "$params" -f hevc explicit-output-source.hevc
ffmpeg -i explicit-output-source.hevc -map 0:v:0 -c copy \
    -bsf:v trace_headers -f null -
```

Using the unescaped RBSP positions reported by `trace_headers`, the
edit sets PPS `output_flag_present_flag` to 1 and inserts
`pic_output_flag` after `slice_type` in each independent slice. The
inserted flag is 0 for decoding sample 1 and 1 for the other samples.
The slice byte alignment and NAL emulation prevention are regenerated.
The encoded residual and motion data retain their bytes.

FFmpeg 9.1 decodes the original and the explicit all-output control to
the same nine frames. The masked stream returns the original display
ranks 0, 1, 2, 4, 5, 6, 7 and 8 exactly. Its second IDR can also start
a standalone decode of the last three displayed frames. The oracle
contains one binary SHA-256 per frame over its tightly packed Y, Cb and
Cr planes in display order.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-annexb-hidden-reference.hevc` | 11,855 | `e9fd85bc25be3462c7017c47b35847fdde3f52b3d1eccf3f208400fa56de208e` |
| `ffmpeg-hevc-annexb-hidden-reference.sha256` | 256 | `e829ddf33eab01be5a7de35efb2b0a15fb90a849a49153fbf07c59bc80fcb296` |

These fixtures use the same license as this repository.

### Separately compressed HEIF tiles and rows

The 34×10 tile fixtures use the same coordinate formula and 2×2 tile order
as `edited-unci-packed-tiles.heif`. Python's zlib module compresses each tile
at level 6 with `wbits=-15`. The modern `icef` index stores adjacent lengths.
The draft `icbr` index stores absolute file offsets and lengths.
The 9×7 row fixture uses the same RGB formula and one level-6 zlib stream
per row. Its `icef` index points to the streams in display order while the
file stores them in reverse order.

- `edited-unci-deflate-tiles.heif`: 1,498 bytes, SHA-256 `20ece4706b79573b859a8e0e31a26969052ed14a765b5975c180aa83842fa70d`.
- `edited-unci-deflate-legacy-tiles.heif`: 1,521 bytes, SHA-256 `354f4130b3dc347cea82a4a0e81a38740faf89a57af038cc769f98c08986da67`.
- `edited-unci-zlib-rows.heif`: 576 bytes, SHA-256 `475438a4032983500bd9eb8fcba47441e0bf678e0b48b9a986ab548b5e3ffe23`.
- License: same as this repository.

### JPEG 2000 still images in HEIF

The three HEIF fixtures have a `j2ki` brand and contain one lossless JPEG
2000 Part 1 codestream per `j2k1` item. FFmpeg 7.1.5 with OpenJPEG 2.5.3
encodes the test pixels using `-c:v libopenjpeg -format j2k -numresolution 3`.
The following samples are procedure-generated.

- `edited-heif-j2k-rgba16.heif`: The 17×13 RGBA16 samples follow the
  coordinate formulas in the 16-bit uncompressed HEIF fixtures. The primary
  rotates the picture 90° counterclockwise. Its unrotated thumbnail reuses
  the same codestream. The `cdef` box identifies straight alpha.
  1,695 bytes, SHA-256 `7810658bfc3e9942415f381f44f446f156c69b2d7e302dc08002255c61cd5550`.
- `edited-heif-j2k-gray8.hej2k`: The 17×13 luma sample at `x,y` is
  `(13*x+23*y+1) mod 256`. 533 bytes, SHA-256
  `017b801ff7aa07385953666bd8eee6b52232f717572f5ad6b4fb4d956b838311`.
- `edited-heif-j2k-sycc420.hej2k`: The 16×14 full-range BT.601 image
  uses luma `16+(15*x+7*y) mod 224`. The half-resolution planes are
  `85+(9*x+14*y) mod 80` for Cr and `90+(11*x+17*y) mod 75` for Cb.
  The codestream puts Cr before Cb and `cdef` restores the displayed order.
  704 bytes, SHA-256 `c0a4222f62d45c5289be77a9bb177d4ddf635907c62015e10ca44bbf58b67b73`.
- License: same as this repository.

### HEVC 12-bit monochrome HEIF still

The primary and thumbnail of `edited-hevc-main400-12-still.heic`
contain the first IDR picture and `hvcC` from the procedural
`ffmpeg-hevc-main400-12.mp4` fixture above. The whole-pixel aperture
on the thumbnail selects the central 49×37 pixels of the 107×73 picture.
The first frame in `ffmpeg-hevc-main400-12.gray` is the canonical luma.

- `edited-hevc-main400-12-still.heic`: 5,560 bytes, SHA-256 `dcc5f03a42317fae40242188c369d90473c63261366bf93f057a87840d8ba0e6`.
- License: same as this repository.

### Uncompressed monochrome HEIF items

The 18×10 Gray8 item stores `(17*x+23*y+11) mod 256` in six tiles in
row order. Each tile has 16-byte rows padded with 0xA7 and a 128-byte
extent padded with 0xB9. The 17×13 Gray16 item stores
`(19013*x+577*y+73) mod 65536` as little-endian words in one tile. It identifies its only channel as Y.

- `edited-unci-gray8-tiles.heif`, 1,070 bytes, SHA-256 `273d89bf0a9284233d148eca435121a2292955f71bab506190886603b39f2b92`.
- `edited-unci-gray16.heif`, 744 bytes, SHA-256 `7952ff5b05146bbf0fa5fabd9a7a180d639dabce83bececfd187d2ed115802f1`.
- Licensed under the same terms as the repository.

### Uncompressed HEIF YCbCr 4:4:4

Both 22×14 images store unsigned, full-range BT.601 samples.
Y uses `(17*x+23*y+11) mod 256`, Cb uses `90+(13*x+7*y) mod 75`,
and Cr uses `85+(7*x+11*y) mod 80`. Both place Cr before Y and Cb.
The explicit item puts each component's 2×2 tiles together, with
16-byte rows padded by 0xA7 and 128-byte tile extents padded by 0xB9.
The `v308` item stores the same samples in Cr–Y–Cb pixel order.

- `edited-unci-yuv444-tiles.heif`, 1,854 bytes, SHA-256 `148c0bcc00d039fb5af35618a761081a396c2e7ccad74b8ac296822db7f5d0a5`.
- `edited-unci-v308.heif`, 1,180 bytes, SHA-256 `bdc560deed40f894a9f513fce53fa83f92f88ec9a37996b0d802b6955ba1674f`.
- Licensed under the same terms as the repository.

### Uncompressed HEIF with subsampled chroma

The 34×22 images reuse the unsigned BT.601 coordinate formulas from the
4:4:4 fixtures. Here each Cb and Cr coordinate is in the chroma grid.
The 4:2:0 `nv21` item follows luma with interleaved Cr–Cb bytes.
The 4:2:2 item stores Cr, Y, and Cb planes with 16-byte row alignment
and a 128-byte tile alignment. Padding uses 0xA7 and 0xB9 respectively.

- `edited-unci-nv21.heif`, 1,378 bytes, SHA-256 `5376097264a8d65a9e7d226ad321d133bc6a774457ce1e6ec0afbf06d89b241e`.
- `edited-unci-yuv422-aligned.heif`, 2,878 bytes, SHA-256 `fe44997d1ff21a92b44d93e4b28b46d97a1f8096e41f75300a42721f5216c7fb`.
- Licensed under the same terms as the repository.

### Uncompressed HEIF with packed 4:2:2

The 34×22 `2vuy` item uses the subsampled chroma fixture's unsigned BT.601
coordinate formulas. Each group stores Cb, Y0, Cr, and Y1 in that order.

- `edited-unci-2vuy.heif`, 1,752 bytes, SHA-256 `a9a1beb52a069001057c87fab8440082356219133186036389bfacb60e04c550`.
- Licensed under the same terms as the repository.

### Sixteen-bit uncompressed HEIF with subsampled chroma

The 34×22 unsigned YCbCr samples use `Y = (777 + 909X + 1131Y) mod 65536`,
`Cb = 8192 + (3867X + 509Y) mod 49152`, and `Cr = 9000 + (293X + 1331Y) mod 48128`.
Here X and Y are coordinates in each component plane. The 4:2:0 image has
three big-endian planes. The 4:2:2 image stores interleaved Cr–Cb followed
by Y as little-endian words. Both use full-range BT.601.

- `edited-unci-yuv16-420.heif`, 2,562 bytes, SHA-256 `b60c33edea83a878c28e360c3b0ac7d49e344cd18467b51fe62ed83336bc05fc`.
- `edited-unci-yuv16-422.heif`, 3,310 bytes, SHA-256 `057fafcda352236cabfebf289b2d4d2e7c58cfff48e715b4b38e841c9e9d9b0f`.
- Licensed under the same terms as the repository.

### Sixteen-bit uncompressed HEIF with 4:4:4 chroma

The 34×22 image uses the same component coordinate formulas as the 16-bit
subsampled fixtures, with a value at every coordinate of each component.
It stores little-endian Cr, Y, Cb words per pixel and signals studio BT.709.

- `edited-unci-yuv16-444.heif`, 4,826 bytes, SHA-256 `6449ba8d3aeaa88632e270244d2ab5b909d039246344ff257348a2b2b9d33ee9`.
- Licensed under the same terms as the repository.

### Uncompressed HEIF with YCbCr 4:4:4 and opacity

The 34×22 images reuse the unsigned BT.601 coordinate formulas from the
4:4:4 fixtures. Alpha is `(43X + 21Y) mod 256`. The `v408` image stores
Cb, Y, Cr, A per pixel and the other image stores individual components
across each of four tiles in A, Cr, Y, Cb order.

- `edited-unci-v408.heif`, 3,249 bytes, SHA-256 `ee6a73bf618b6cb2684c6e999b8d7d2bca0e16de9363caef536f17cd922e7614`.
- `edited-unci-yuva444-tiles.heif`, 3,318 bytes, SHA-256 `f417d5d480240f11e01e0ecf83bea9c51e4099495fbbe6c54f8120c033b9571c`.
- Licensed under the same terms as the repository.

### Uncompressed HEIF with an auxiliary opacity item

Each 34×22 primary image pairs with a grayscale auxiliary image through
`auxl` and the MIAF alpha type in `auxC`. The RGB8 samples use
`(11 + 17X + 23Y) mod 256`, `(89 + 13X + 7Y) mod 256`, and
`(137 + 7X + 11Y) mod 256`. The Gray16 samples use
`(777 + 909X + 1131Y) mod 65536`. The opacity uses
`(43X + 21Y) mod 256` for 8 bits or `(388X + 2099Y) mod 65536`
for 16 bits. The RGB8 image with 16-bit opacity rotates both items by a quarter turn.

- `edited-unci-rgb8-alpha8.heif`, 3,522 bytes, SHA-256 `8a917de179a2651d1cb7f022c1e1efce7e0e317822fdf33d226a7f815275e473`.
- `edited-unci-rgb8-alpha16.heif`, 4,290 bytes, SHA-256 `1e5162ccc8be0625afae4833db2c1aef0a2395c9d5e6283f05063b740cdea9a6`.
- `edited-unci-gray16-alpha8.heif`, 2,758 bytes, SHA-256 `150ca9b52f7288790ab4e49f6b4449e6fc4ac22bcfa43f800e7680b43f9f0a1f`.
- Licensed under the same terms as the repository.

### Ten-bit uncompressed HEIF with compact YCbCr packing

The 34×22 sample coordinates in each plane use `Y = (53 + 59X + 37Y) mod 1024`,
`Cb = (177 + 31X + 43Y) mod 1024`, and `Cr = (327 + 41X + 29Y) mod 1024`.
FFmpeg packs the data as raw `y210le`, `v210`, and `v410` respectively.
The v210 item stores the occupied 32-bit words of each row and has samples
clamped to 4–1019. The 4:2:2 items signal studio BT.709 and the 4:4:4 item
signals full-range BT.709.

- `edited-unci-y210.heif`, 3,268 bytes, SHA-256 `f08a564e7f4d9ce390f6f19cc7fc6f81fb7da8aaf24dfb613bc725b2d130ed29`.
- `edited-unci-v210.heif`, 2,300 bytes, SHA-256 `1a86044db9d41e40a274c269492e48e9a702ce11416daa84eff7f915156e568b`.
- `edited-unci-v410.heif`, 3,268 bytes, SHA-256 `8baae25bd7ad8447353698ff30e5387f3607d17279d09fdcf5a9254cc3eea0c4`.
- Licensed under the same terms as the repository.

### Uncompressed HEIF with monochrome and embedded opacity

The 34×22 images reuse the grayscale and opacity formulas from the auxiliary
opacity fixtures. The 8-bit image stores opacity then Y per pixel, with rows
aligned to 16 bytes and padded with 0xAE. The 16-bit image stores little-endian
monochrome and opacity words in four tiles grouped by component.

- `edited-unci-gray-alpha8.heif`, 2,070 bytes, SHA-256 `bb775949d097cae438fd0e1c4c8bb97ab96364c38299d901c88a46650718b8fc`.
- `edited-unci-gray-alpha16.heif`, 3,302 bytes, SHA-256 `113765914a9db5609443cea008aba9f1b579183ec108d4e9ee76ffdab4df7ba3`.
- Licensed under the same terms as the repository.

### Sixteen-bit uncompressed HEIF with YCbCr and embedded opacity

The 34×22 images reuse the 16-bit 4:4:4 sample formulas, with opacity
`(388X + 2099Y) mod 65536`. Both store components in A, Cr, Y, Cb order.
The packed image uses little-endian words and studio BT.2020. The image
with four component-grouped tiles uses big-endian words and full-range BT.2020.

- `edited-unci-yuva16-packed.heif`, 6,330 bytes, SHA-256 `bbe47e30a3892ed4055c00eeea036d1c10747ad0b60586749e9d53f56033f3a4`.
- `edited-unci-yuva16-tiled.heif`, 6,330 bytes, SHA-256 `9a45bfe18af4bb5b42ddde264d1a5d953ccc92c0fd1d615260c27556a7207e38`.
- Licensed under the same terms as the repository.

### HEIF sequence with a reference-only first picture

FFmpeg generates four 96×64 frames with `testsrc2=size=96x64:rate=3` and
encodes them as lossless `yuv420p` HEVC using `libx265`, four-frame GOPs,
no B frames, one frame thread, and the `hvc1` sample entry. The HEIF
wrapper signals `msf1`, `hevc`, and `iso8` brands with a `pict` handler.
A version 1 `ctts` box gives the first picture offset −2147483648 and
the remaining three offset zero. The first picture supplies a reference
to the decoder and the next three appear in the display sequence.

- `edited-heif-sequence.heics`, 13,876 bytes, SHA-256 `93ed878ad29565f91d735777a4019e03214f5f8a6fe18e067a22d121f832c709`.
- Licensed under the same terms as the repository.

### HEIF sequence with repeated pictures and an initial delay

This version uses the same samples as `edited-heif-sequence.heics`. Its
`elst` has a 200 ms empty segment, a 500 ms segment starting at media tick
4096, and a 1000 ms segment at the same tick. The media clock is 12,288 Hz.
The two nonempty segments show two and three pictures, respectively.

- `edited-heif-sequence-edits.heics`, 13,900 bytes, SHA-256 `253581bbc3dfedb747eb251aa884ca2d6cc711b976f7cc215801315f902fc1a3`.
- Licensed under the same terms as the repository.

`vp9-profile0-key-four-columns.ivf` is a 1025×193 Profile 0 4:2:0 key
picture with four tile columns and two tile rows. Its procedural source
uses an independent Python `random.Random(729145 + 8*plane + column)`
texture for each plane and column, with low-amplitude strips at the
tile seams. FFmpeg 7.1.5 encodes the raw YUV through libvpx-vp9 with
`-threads 1 -deadline good -cpu-used 2 -b:v 0 -crf 44 -g 1 -aq-mode 0
-tile-columns 2 -tile-rows 1`. Its original loop filter level is three.
FFmpeg 9.1 software decode and libvpx 1.15.0 agree byte for byte on
all 297,347 visible samples, raw YUV MD5
`46a9dd55a0544342222b580ddc4f6190`. Changing only the picture filter
level to zero changes 146, 149 and 64 samples near the three column
seams and 1,789 near the row seam. The 139,009-byte IVF has SHA-256
`555a871be47e150aa3f77892c155447b48b68f5519fabf0f4cfe085472596c25`.

### H.264 component-specific chroma deblocking

`h264-c420-chroma-qp-offsets.h264` and `h264-c444-chroma-qp-offsets.h264`
are synthetic Annex B streams generated for this repository. Each contains
two 32×32 CAVLC IDRs with four I_PCM macroblocks. Luma samples are 128.
Both chroma planes use `96 + 3 * floor(x / 4) + 2 * floor(y / 4)` in
component coordinates. The slice QP is zero and both loop-filter offsets
are +12. The first PPS uses chroma QP offsets 0 for Cb and +12 for Cr.
The second PPS reverses the offsets. Each IDR repeats the SPS and PPS.

FFmpeg 9.1 produced the matching packed planar eight-bit expectations in
`goldens/` by decoding each stream at its native chroma sampling.

| Stream | Input SHA-256 | Decoded YUV SHA-256 |
| --- | --- | --- |
| 4:2:0 | `16647383f5b3d0ff1da2e54ebac14a52f7b5ffae1c5ad4620efa8c8ff804753b` | `a939d1be3410a1dcb3d6258a37baa2428b61e23ff827b39082eb582667a7f7c2` |
| 4:4:4 | `c402765c401239ce5e4053248d7c9f9adb9c5f142dbd55b18a077cfb3df96f30` | `a5007efdb445408e200ebace1f590dcc58c46cf4f36931c9d574df10f0eea83e` |

### H.264 PCM deblocking QP

`h264-pcm-deblock-qp.h264` is a synthetic 32×32 CAVLC IDR generated for this
repository. Three PCM macroblocks use the same component ramps as the chroma-offset
streams. The fourth macroblock uses Intra_16x16 DC prediction, one positive luma DC
coefficient, and the slice QP of 40. The PPS chroma offsets and filter offsets are
zero. FFmpeg 9.1 decodes the center of the fourth luma macroblock to 132. The
otherwise identical stream at slice QP zero decodes that sample to 128.

- `h264-pcm-deblock-qp.h264`, 1190 bytes, SHA-256 `16b1aa9117caf525e66f27273ced631471c756ca24ceb7acf6e164194c646cbd`.
- `h264-pcm-deblock-qp.yuv`, 1536 bytes, SHA-256 `dd4fa30f75903e3f9a2463992ac2a3aadeb32b0cb7150fa6b6a5dac806fc9187`.

### H.264 conformance streams

The `jvt-*.h264` files are H.264 conformance bitstreams of the Joint Video Team, published for
testing decoders against Rec. ITU-T H.264 and redistributed unmodified, except that those named
`-start` stop after their first NAL units. They were fetched from the
copy ChromiumOS keeps under `chromiumos-test-assets-public/tast/cros/video/test_vectors/h264/`.
`conformance.swg` states the SHA-256 of all pictures of each stream, in display order, as planar
eight-bit samples written by FFmpeg 6.1.1 (`ffmpeg -i <stream> -f rawvideo -`).

| Local file | Conformance name | What it exercises | Size | SHA-256 |
| --- | --- | --- | --- | --- |
| `jvt-sl1-sva-b.h264` | `SL1_SVA_B` | Direct quadrants beside smaller B partitions, 33 pictures | 11 373 | `47cdb0ded4dab7f41d8fdda4e76d7d01d38a5b58d8ac57e44e93b389bf107158` |
| `jvt-hcafr1-hhi.h264` | `HCAFR1_HHI` | High profile intra with fall-back scaling lists, 10 pictures | 19 672 | `bc6b6fe1d3860c88eb6564125c20c3cd272240bf6a22b4fb93876c64cb1b6e83` |
| `jvt-hcaff1-hhi.h264` | `HCAFF1_HHI` | Field pairs among frame-coded pictures with CABAC, 10 frames | 19 850 | `752efafeb176bbf622565e5b3853c82e35bb50143e7175239802576b18e9f22c` |
| `jvt-hcamff1-hhi.h264` | `HCAMFF1_HHI` | Macroblock-adaptive frames with CABAC, 10 frames | 19 978 | `329608bd31d8f56a8250e69b17d2add59faeff86815d135761e227d491d774fc` |
| `jvt-hpcvfl-brcm-a-start.h264` | `HPCVFL_BRCM_A` | Field pairs with CAVLC, first 3 frames | 29 319 | `a4e81e345d6f39e04006678c09da55fca76f01ba8c867d0692b2eaa49b56de8c` |
| `jvt-capama3-sand-f-start.h264` | `CAPAMA3_Sand_F` | A field pair among adaptive frames, first 3 frames | 42 016 | `2374b2e61633ae10876b08990bebc6dd93b8d50394a3be55f2e4f3fe7eb30471` |
| `jvt-mr4-tandberg-c-start.h264` | `MR4_TANDBERG_C` | Skipped frame numbers among reordered and long-term references, first 32 pictures | 29,050 | `87083b12d584de321553f84bc63de30a2f11f93238d1cadf105679f1dafb39b4` |
| `jvt-ts-hcaff1-hhi.ts` | `HCAFF1_HHI` | The pictures of `jvt-hcaff1-hhi.h264` in a transport stream | 22,184 | `47b87cc00d9a023b856a0a0b87d5514786bc055f94470b55bc7409dfb5450906` |
| `jvt-ts-capama3-sand-f-start.ts` | `CAPAMA3_Sand_F` | The pictures of `jvt-capama3-sand-f-start.h264` in a transport stream | 43,804 | `f5c41a179cd1fd19400cafdf387893b89574999a93a416787c78e363a4d42e46` |
| `jvt-fields-hcaff1-hhi.mp4` | `HCAFF1_HHI` | Each field of `jvt-hcaff1-hhi.h264` as an MP4 sample of its own | 20,801 | `c446077eac982d98a876d7c73845842714fa61856d69ef0febf31cd6eab646e8` |
| `jvt-fields-hcaff1-hhi-fragmented.mp4` | `HCAFF1_HHI` | The same in MP4 fragments of five samples | 20,996 | `e0d51bc28f4d9d1c66305bb43caebd0a16299e8b5258e92551e1642cf8d257a6` |
| `jvt-fields-hcaff1-hhi-twice.mkv` | `HCAFF1_HHI` | The stream twice in Matroska, with clusters that start on a second field | 40,893 | `03672ca0d04919f4f5059dcdfbb03fd3c855420aa0fb7eb9d33db1dc2e23ef5d` |
| `jvt-fields-hcaff1-hhi-lone.mp4` | `HCAFF1_HHI` | Each field as an MP4 sample, without the second fields of pictures 1 and 5 | 19,537 | `06ad7b3724d814e6b32c0383dd2037624bb4318bc7b521c17ea98e4f98d8ca58` |

The two transport streams were written by a script for this repository. Each field or frame has its
own PES packet, which starts with an access unit delimiter and states its time.

The fragmented and the lone-field `jvt-fields-` files were written by a script for this repository, which takes the times
of the pictures from their order counts. FFmpeg 6.1.1 remuxed files of that script into the other
two with `-c copy`, and `-cluster_time_limit 90` for Matroska.

`conformance.swg` checks one generated stream the same way. `ffmpeg-h264-default-scaling.h264` (1 692
bytes, SHA-256 `c5f7f21fe93d8d7137444a48b1d976ccd51d007f2c7785fbf15fbeaa68db4565`) states its
matrices in the picture set alone, whose absent lists then stand for the default ones:

```bash
ffmpeg -f lavfi -i testsrc2=s=64x48:r=10 -frames:v 4 -pix_fmt yuv420p -c:v libx264 \
    -x264-params threads=1:cqm=jvt:bframes=0 ffmpeg-h264-default-scaling.h264
```

`jvt-mr4-tandberg-c-start.h264` and the `fate-*.h264` files come from the FFmpeg test suite, served
at `https://fate-suite.ffmpeg.org/`. Those named `-start` stop after their first pictures, without
re-encoding.

| Local file | Source | What it exercises | Size | SHA-256 |
| --- | --- | --- | --- | --- |
| `fate-sps-reorder-transition.h264` | `h264/sps-reorder-transition.h264` | Sequences with different sets under one identifier, 60 pictures | 2,287 | `c627d756ab0f1463dbf6dfaa1d1a68cf575c78331feec9d5976fd3bbed476e7d` |
| `fate-slice2-field-aurora4.h264` | `h264-conformance/slice2_field_aurora4.264` | Field pairs whose slices end the loop filter, 50 pictures | 6,806 | `e38d4b7812401babc5f413dda83bc666cfeac9501d07f586eb950d2fbd7f2777` |
| `fate-444-legacy-flags-start.h264` | `mov/empty_edit_5s.mp4`, as Annex B | 4:4:4 coded flags of an older encoder, first 12 pictures | 10,746 | `bdf30a60274702e3a31d6633ff2098fdbc91c1909362fab7b5c07f36114d3244` |

FFmpeg 6.1.1 filters the edges of `fate-slice2-field-aurora4.h264` wrongly, so its digest comes from
the libavcodec 63.24 of PyAV 19.1.0. FFmpeg decodes `fate-444-legacy-flags-start.h264` only when the
stream names an older x264: the digest is that of the same stream after a user data message
`x264 - core 148`.

The streams below come from libx264 164 through FFmpeg 6.1.1. In
`ffmpeg-h264-annexb-resized.h264` the first of three streams is repeated after the third, and its
digest is that of the four parts decoded on their own. The `4:4:4` sources mix smooth areas with
noise, which gives 8x8 intra blocks beside raw macroblocks. `ffmpeg-h264-bypass-old-x264.h264`
has `core 164` replaced with `core 148`, which makes FFmpeg predict its lossless 8x8 blocks the way
that build did.

```bash
ffmpeg -f lavfi -i testsrc2=s=96x64:r=25 -frames:v 9 -pix_fmt yuv420p -c:v libx264 \
    -x264-params threads=1:bframes=2:ref=2:keyint=6 a.h264
ffmpeg -f lavfi -i testsrc2=s=64x80:r=25 -frames:v 8 -pix_fmt yuv420p -c:v libx264 \
    -x264-params threads=1:bframes=2:ref=3:keyint=5:cabac=0 b.h264
ffmpeg -f lavfi -i testsrc2=s=66x50:r=25 -frames:v 4 -pix_fmt yuv444p -c:v libx264 \
    -x264-params threads=1:bframes=0 c.h264
cat a.h264 b.h264 c.h264 a.h264 > ffmpeg-h264-annexb-resized.h264

ffmpeg -f lavfi -i "nullsrc=s=64x64:r=25,format=yuv444p,geq=lum='if(gt(X+Y*0.5\,56)\,random(1)*255\,128+90*sin(X/7)*cos(Y/9)+N)':cb='if(gt(X+Y*0.5\,56)\,random(1)*255\,128+60*sin(X/11))':cr='if(gt(X+Y*0.5\,56)\,random(1)*255\,128+60*cos(Y/8))'" \
    -frames:v 2 -pix_fmt yuv444p -c:v libx264 \
    -x264-params threads=1:bframes=0:qp=0:cabac=1:8x8dct=1:partitions=all ffmpeg-h264-bypass-444-pcm-8x8.h264
ffmpeg -f lavfi -i "nullsrc=s=64x64:r=25,format=yuv444p,geq=lum='if(gt(X+Y*0.5\,56)\,90+random(1)*60\,128+50*sin(X/7)*cos(Y/9)+N)':cb='128+60*sin(X/11)':cr='128+60*cos(Y/8)'" \
    -frames:v 2 -pix_fmt yuv444p -c:v libx264 \
    -x264-params threads=1:bframes=0:qp=0:cabac=0:8x8dct=1:partitions=all lossless.h264
sed 's/x264 - core 164/x264 - core 148/' lossless.h264 > ffmpeg-h264-bypass-old-x264.h264

ffmpeg -f lavfi -i testsrc2=s=64x48:r=25 -frames:v 14 -pix_fmt yuv420p -c:v libx264 \
    -x264-params threads=1:bframes=0:keyint=6:scenecut=0 whole.mp4
ffmpeg -i whole.mp4 -c copy -bsf:v "noise=drop=lt(n\,2)" cut.mp4
```

`ffmpeg-h264-marked-nonkey-start.mp4` is that `cut.mp4` with its sync sample table changed from
samples 5 and 11 to samples 1 and 5, so its first sample claims to start a decode and cannot. The
expected pictures come from `whole.mp4`.

| Local file | Size | SHA-256 |
| --- | --- | --- |
| `ffmpeg-h264-annexb-resized.h264` | 16,326 | `14daacb7d7ef5936572ecaa7254c788f693985a2c9a560763633d3387e0b19f6` |
| `ffmpeg-h264-bypass-444-pcm-8x8.h264` | 14,337 | `080084e347b921bc7cb4a728c8ec471dd16f53b37cd03abc33a0c604401e6de1` |
| `ffmpeg-h264-bypass-old-x264.h264` | 9,134 | `706b950560b5879f033d3763bd1a92f0472c148d7baf7949d2d9b135b28526f2` |
| `ffmpeg-h264-marked-nonkey-start.mp4` | 2,940 | `b8d65c569b3b6af916195e4d2688c77cc2dc0be673cf81c49bec8f9ccf178514` |

The streams below have samples of nine and ten bits. `conformance.swg` states the digest of the
pictures rounded to eight bits, `min((sample + (1 << (depth - 9))) >> (depth - 8), 255)`, from the
samples FFmpeg 6.1.1 writes with `-cpuflags 0`: its vector code rounds some weighted samples wrongly.
The two `jvt-hi422*` files are whole streams of the professional profiles suite that the FFmpeg test
suite serves as `h264-conformance/FRext/Hi422FR13_SONY_B.264` and `Hi422FR6_SONY_A.jsv.264`.
`fate-9bit-cabac-start.h264` is the first four pictures of its `h264-high-depth/normal-9.h264`.
`jvt-10bit-hcaff1-hhi.h264` is `jvt-hcaff1-hhi.h264` with a sequence set that states High 10 and ten
bits: the slices keep their meaning, at a quarter of the residual amplitude.

| Local file | What it exercises | Size | SHA-256 |
| --- | --- | --- | --- |
| `jvt-hi422fr13-sony-b.h264` | 10-bit 4:2:2 intra pictures with CABAC, 5 pictures | 6,905 | `aa55f7064732a83c86fe228ba3cf8ab065b3129cf0f107c9fba469e57dd59881` |
| `jvt-hi422fr6-sony-a.h264` | 10-bit 4:2:2 intra pictures with CAVLC, 5 pictures | 17,648 | `2ba847a7f9756eebd6a1204f9eecbb85628ebc6b424d5af2493bccb4fd0e2e61` |
| `fate-9bit-cabac-start.h264` | 9-bit 4:2:0 with CABAC and B pictures, 4 pictures | 28,088 | `f74f8dcb58be6a1be4333d901cb9457765d395a8c715a82fc68b167f8e966b7e` |
| `jvt-10bit-hcaff1-hhi.h264` | 10-bit field pairs among frames with CABAC, 10 frames | 19,851 | `e2271c17feede57e652d64cd406913d82db8b301a05f8102002f34c8818aa178` |
| `ffmpeg-h264-10bit-444-cavlc.h264` | 10-bit 4:4:4 with CAVLC and B pictures, 6 pictures | 35,465 | `28f190a49fd7f97c21e759ac0de55285a90001393702c5c835707bcfbc1679ac` |
| `ffmpeg-h264-10bit-444-bypass.h264` | 10-bit lossless 4:4:4, 3 pictures | 30,579 | `75381ab79d9862fd54477b506ff106094719eb0a6ad6712c39cc6f2f351a3920` |
| `ffmpeg-h264-10bit-pcm-cabac.h264` | 10-bit raw macroblocks between CABAC ones, 2 pictures | 4,567 | `7cca713576291bee81c3a0972222c78640720b0922da2b4cbcbd00c94a1208f7` |
| `ffmpeg-h264-10bit-pcm-cavlc.h264` | 10-bit raw macroblocks between CAVLC ones, 2 pictures | 4,592 | `e538228a4aecc63676718cb005b4ab98484aa821c4a6d063710f2c6d2bde42f5` |
| `ffmpeg-h264-10bit-mbaff-cabac.h264` | 10-bit adaptive frames with weighted P and B pictures, 10 pictures | 46,641 | `a2f97cddbcb73abf99d332ab9c5fdbae5d9489b0f91b12eec63273f2043d6e05` |
| `ffmpeg-h264-10bit-mbaff-cabac.mp4` | The same pictures in MP4 | 47,511 | `68123c4f000facbc2f4db320e62e201d81923446ed881159a66edd6dce05c483` |
| `ffmpeg-h264-10bit-mbaff-cabac.mkv` | The same pictures in Matroska | 47,293 | `755a5b3701207ad0ae786fcb70341d36f43b236962beb0526c294e486b87c3bc` |
| `ffmpeg-h264-10bit-mbaff-cabac.ts` | The same pictures in a transport stream | 50,948 | `82bab712fdcecedd0364ab700baaa9326a6ca6fd6b7802a661afe55df904b8fc` |

```bash
encode() {
    ffmpeg -f lavfi -i "$4" -frames:v $3 -pix_fmt $2 -c:v libx264 $6 -x264-params "threads=1:$5" ffmpeg-h264-10bit-$1
}
moving="testsrc2=s=96x80:r=25,noise=alls=20:allf=t:all_seed=5,fade=in:0:10"
noise="nullsrc=s=48x32:r=25,format=yuv420p10le,geq=lum='if(gt(X,15),random(1)*1023,(X+Y+N)*4)':cb='if(gt(X,7),random(2)*1023,512)':cr='if(gt(X,7),random(3)*1023,512)'"
encode 444-cavlc.h264 yuv444p10le 6 "$moving" cabac=0:bframes=2:qp=20:keyint=30 "-preset slow"
encode 444-bypass.h264 yuv444p10le 3 "$moving" bframes=1:qp=0 "-preset slow"
encode pcm-cabac.h264 yuv420p10le 2 "$noise" cabac=1:qp=1:subme=7:psy=0:bframes=0
encode pcm-cavlc.h264 yuv420p10le 2 "$noise" cabac=0:qp=1:subme=7:psy=0:bframes=0
for file in h264 mp4 mkv ts; do
    encode mbaff-cabac.$file yuv420p10le 10 "$moving" interlaced=1:bframes=3:weightp=2:keyint=5:qp=26:ref=3 "-preset slow"
done
```

The streams below exercise the tools of the Baseline and Extended profiles, base views, and separate
colour planes. FFmpeg 6.1.1 reads neither slice groups nor data partitions nor separate planes, and
decodes SP slices as P slices, so the digests in `conformance.swg` come from elsewhere:

- `fate-data-partitioning*.h264` and `fate-mvc-2view*.h264` are whole files that the FFmpeg test suite
  serves in its `h264` folder. Their digests are of the pictures of libavcodec 63.24 (PyAV 19.1.0).
- `ffmpeg-h264-slice-groups.h264` is one libx264 stream, repeated once for each map type. A script
  wrote slice groups into its picture set, added the growth cycle to the slice headers of types 3 to
  5, and shuffled the slices of each picture. No slice has a second macroblock, so the pictures stay
  those of the libx264 stream, whose decode by FFmpeg gives the digest.
- `h264-raw-slice-groups.h264` has two intra pictures for each map type, 3 by 4 raw macroblocks of a
  ramp each. The script that wrote it places the macroblocks with its own maps, and the digest is of
  the samples it stored.
- `ffmpeg-h264-separate-planes-*.h264` join three monochrome libx264 streams of equal settings, one for
  each plane of the source. A script put them under one High 4:4:4 Predictive sequence set and wrote
  the plane number into each slice header. The digest is of the three streams as libavcodec 63.24
  decodes them alone.
- `jvt-fm2-sva-b.h264` and `jvt-fm2-sva-c.h264` are `FM2_SVA_B` and `FM2_SVA_C` of the JVT conformance
  suite, as the FFmpeg test suite serves them. The pictures of the second one have the MD5 digest of
  the official ones, `2ca2331ff02689d0cc036935a7f0d4bf`. No official picture of the first one, which
  the suite replaced, is at hand: its digest is this decoder's own.
- `jvt-sp1-bt-a-start.h264` and `jvt-sp2-bt-b-start.h264` are the first pictures of `SP1_BT_A` and
  `sp2_bt_b` of the same suite. The 400 pictures of each whole stream have the MD5 digest of the
  official ones, `ca0b3580f448cc1e07f81a4756273b59` and `77fef826070d3d17174529b16765bb24`.
- `h264-raw-slice-groups-fields.h264` and `h264-raw-slice-groups-pairs.h264` do for interlaced streams
  what `h264-raw-slice-groups.h264` does, with 3 by 8 macroblocks in a frame.
  `ffmpeg-h264-slice-groups-pairs.h264` is a libx264 stream of adaptive frames whose slices hold one
  macroblock pair each. Its slices were shuffled like those of `ffmpeg-h264-slice-groups.h264`.
- `ffmpeg-h264-separate-planes-pairs-*.h264` join monochrome streams like the progressive ones above.
- A script wrote `h264-raw-partitions.h264`, `h264-separate-planes-fields.h264` and
  `h264-sp-secondary.h264` bit by bit. The digests are of the pictures it computed from the samples,
  whole-sample vectors and single level it stored.

| Local file | What it exercises | Size | SHA-256 |
| --- | --- | --- | --- |
| `ffmpeg-h264-slice-groups.h264` | The seven map types over the same 3 pictures, slices of one macroblock in random order, 21 pictures | 8,517 | `bc1c67b0d2a8fc9b438e551225ff24642e8a7879ed7fb643c8084d197e4b2707` |
| `h264-raw-slice-groups.h264` | The seven map types over raw macroblocks, one slice for each group in random order, 14 pictures | 65,291 | `3f04e867202e7e4619e1135d092f57a38010d6a86be867d2d56e703c619515f0` |
| `jvt-fm2-sva-b.h264` | Three dispersed slice groups and 5 references, 17 pictures | 10,722 | `1695c27d34ce6723a16ce1606b56db235c942876d65b61b724a864229122d031` |
| `jvt-fm2-sva-c.h264` | Three interleaved slice groups and 5 references, 17 pictures | 10,145 | `f36f1435af82ac64cb5ba27f48da05b9878ca1d2aac4725712216255ae824220` |
| `fate-data-partitioning.h264` | Slices in three partitions, 10 pictures | 26,915 | `10f35736d2049b5bcd86b980aaa59fb419b2cde2c0d6dae1337983cedadf37dc` |
| `fate-data-partitioning-ab.h264` | Slices without their inter residual, 10 pictures | 46,808 | `4d3214ec0eff8675d216f39014f1f743d128fcf6063ff48a0482e8aa639c8ae3` |
| `fate-data-partitioning-cip.h264` | Slices in three partitions with constrained intra prediction, 10 pictures | 28,552 | `8a013431ef64040b22e74a384fa0ff1bddb9129675b395289048b82d4b2a69b8` |
| `fate-mvc-2view.h264` | Two views, 16 pictures in the base one | 18,628 | `2ccee749bbaa6dfec965212c21184897c3f52963fb6c85c7fac0b8311200c23e` |
| `fate-mvc-2view-field.h264` | Two views in field pictures, 8 frames in the base one | 12,668 | `44e8a7f4ddcb370837c03d15d21a9b99cefe440f9df055f8d4a72e6c3a76eac3` |
| `ffmpeg-h264-separate-planes-cavlc-b.h264` | Separate colour planes with CAVLC, B pictures and spatial direct prediction, 9 pictures | 6,885 | `55959d16ca1e4e8ef1b5d6ee24ff1e538e6e7588dbde7ebefc9cf4a0e681eb46` |
| `ffmpeg-h264-separate-planes-cabac-b.h264` | Separate colour planes with CABAC, two slices, weights, reference B pictures and temporal direct prediction, 12 pictures | 11,732 | `287722f450b2a20a0c61ad83c31eb3bb736f32cc329539e777ea159928b13e5c` |
| `h264-raw-slice-groups-fields.h264` | The seven map types over the raw macroblocks of field pairs, and two of them over frames, 9 pictures | 83,822 | `a4dc096e2288b9b5d25cc612364c0fa24697a22bcbdadc39e361639519dbd8f9` |
| `h264-raw-slice-groups-pairs.h264` | Four map types over raw macroblock pairs, some coded as fields, 4 pictures | 37,240 | `8c934679f8dcd8f0abcd0fe49e8e9d97b3dbe95ed5366b90c4853a679375995a` |
| `ffmpeg-h264-slice-groups-pairs.h264` | Four map types over predicted adaptive frames, 5 pictures | 2,288 | `3e5180b67d33b22b26630f58a40ffd1a66960f58a420d43f1fb49c10f1a29e14` |
| `h264-raw-partitions.h264` | Raw macroblocks in data partitions, 2 pictures | 3,150 | `e1e3aceeb0b53d98ced98af744372588f86c6c5152b877e1b76024bf274e60fd` |
| `ffmpeg-h264-separate-planes-pairs-cabac.h264` | Separate colour planes in adaptive frames, CABAC and temporal direct prediction, 8 pictures | 3,662 | `6c1dea19fba5a41dd758bdf80eea907ff36b4a739e099330cdd6182f7871fa5d` |
| `ffmpeg-h264-separate-planes-pairs-cavlc.h264` | The same with CAVLC and spatial direct prediction, 8 pictures | 3,762 | `d82d67eb3d29d52ff618c82c21893c050cf03fdfea91a916ec8c13faa3d2f6d5` |
| `h264-separate-planes-fields.h264` | Separate colour planes in I, P and B field pairs, 3 pictures | 6,615 | `5923f6a7eca516b0c8f2fdb90459ef2c9d0eaab5c6c017ec35297ed24d1a4666` |
| `jvt-sp1-bt-a-start.h264` | SP slices, 40 pictures | 22,276 | `b7ab701422f6e69e4c810ff422af72e31d238735bff4d1d09e10da4c812664fa` |
| `jvt-sp2-bt-b-start.h264` | SP slices with several quantizers, 60 pictures | 21,789 | `b4ef1f4a21aea1db5c941d5923a2983b89e4a8ac07b3797fcab6472580b0ca4c` |
| `h264-sp-secondary.h264` | One secondary SP slice and one primary, 4 pictures | 830 | `e88bafbfed80a692e385fe8de820b015251d7282204fcc64336a6fb70437f7c6` |

```bash
source="testsrc2=s=64x48:r=25,noise=alls=12:allf=t:all_seed=3"
ffmpeg -f lavfi -i "$source" -frames:v 3 -pix_fmt yuv420p -c:v libx264 \
    -x264-params threads=1:cabac=0:bframes=0:8x8dct=0:weightp=0:crf=26:slice-max-mbs=1:scenecut=0 groups.h264
plane() {     # size, frames, settings, plane
    ffmpeg -f lavfi -i "testsrc2=s=$1:r=25,noise=alls=12:allf=t:all_seed=3,fade=in:0:8,format=yuv444p,extractplanes=$4" \
        -frames:v $2 -pix_fmt gray -c:v libx264 -x264-params "threads=1:scenecut=0:b-adapt=0:rc-lookahead=0:mbtree=0:$3" $4.h264
}
plane 64x48 9 cabac=0:bframes=3:weightp=0:keyint=12:direct=spatial y      # and u, v
plane 64x64 12 cabac=1:bframes=3:weightp=2:keyint=12:direct=temporal:ref=3:slices=2:b-pyramid=normal y
ffmpeg -f lavfi -i "testsrc2=s=64x64:r=25,noise=alls=12:allf=t:all_seed=3" -frames:v 5 -pix_fmt yuv420p -c:v libx264 \
    -x264-params threads=1:cabac=0:bframes=0:8x8dct=0:weightp=0:crf=26:slice-max-mbs=2:scenecut=0:tff=1 pairs.h264
pair_plane() {     # source, settings, file
    ffmpeg -f lavfi -i "$1,tinterlace=interleave_top,fieldorder=tff" -frames:v 8 -pix_fmt gray -c:v libx264 \
        -x264-params "tff=1:bframes=2:b-adapt=0:b-pyramid=0:weightb=0:$2:threads=1:weightp=0:crf=24:scenecut=0:keyint=50:ref=2" $3
}
for settings in cabac=1:8x8dct=1:direct=temporal cabac=0:8x8dct=0:direct=spatial; do
    pair_plane "testsrc2=s=64x64:r=25" $settings y.h264
    pair_plane "testsrc=s=64x64:r=25,hue=s=0" $settings u.h264
    pair_plane "mandelbrot=s=64x64:r=25:start_scale=0.4" $settings v.h264
done
```

`ffmpeg-h264-lost-first-slice.h264` (2,387 bytes, SHA-256
`18a1755949f5614dc052d8e40c045db8c4cba4aa9c61c5ed683c005161369922`) has 4 pictures of two
slices. The first slice of the third picture was removed from it.

```bash
ffmpeg -f lavfi -i testsrc2=s=64x64:r=25 -frames:v 4 -pix_fmt yuv420p -c:v libx264 \
    -x264-params threads=1:bframes=0:slices=2:keyint=4:scenecut=0 two.h264
```

Four more are the adaptive interlaced frames x264 writes, in the formats and with the tools the
conformance streams above leave out. The last one codes noise as raw macroblocks:

| Local file | Size | SHA-256 |
| --- | --- | --- |
| `ffmpeg-h264-mbaff-cavlc.h264` | 10 386 | `43c5bba8b60b87bf19e6df9afb9fa0ea88462b0ff9c36588ae7d1321ca11a06c` |
| `ffmpeg-h264-mbaff-cabac-422.h264` | 12 178 | `a12adfde8cde5b9cc0b36099e69beb867cc14afae46c9419cc6a4facbf1e77c2` |
| `ffmpeg-h264-mbaff-cabac-444.h264` | 8 602 | `2a725d444c8a651e71480648c6f138d0f1de9ba384d0755e8b7990a6fa0d2171` |
| `ffmpeg-h264-mbaff-cabac-pcm.h264` | 5 399 | `9c2d088bb2c51a19b5e06883b78b8056e15ef68d92b7c5c758ee4fd87746cd61` |

```bash
encode() {
    ffmpeg -f lavfi -i "$4" -frames:v $3 -pix_fmt $2 -c:v libx264 -x264-params "threads=1:$5" ffmpeg-h264-mbaff-$1.h264
}
moving="testsrc2=s=80x64:r=50,rotate=0.05*n:c=gray,tinterlace=interleave_top"
noise="nullsrc=s=48x32:r=25,geq=lum='if(gt(X,15),random(1)*255,X+Y+N)':cb='if(gt(X,7),random(2)*255,128)':cr='if(gt(X,7),random(3)*255,128)'"
encode cavlc yuv420p 8 "$moving" interlaced=1:cabac=0:direct=temporal:bframes=4:b-adapt=0:b-pyramid=normal:ref=4:slices=2:qp=28
encode cabac-422 yuv422p 8 "$moving" interlaced=1:direct=spatial:bframes=3:b-adapt=0:ref=4:weightp=2:qp=28:constrained-intra=1
encode cabac-444 yuv444p 6 "$moving" bff=1:direct=temporal:bframes=2:b-adapt=0:ref=3:qp=28
encode cabac-pcm yuv420p 3 "$noise" interlaced=1:qp=1:subme=7:psy=0:bframes=0
```

### Sound that a disc stores without naming it

FFmpeg 6.1.1 wrote a tone as AC-3 and as TrueHD, and a short film with AAC in the transport stream of a
disc. A script then cut the two sounds into the PES packets of one track, as a disc does: those of AC-3
have the stream identifier extension 0x76, and the others 0x72.

```sh
ffmpeg -f lavfi -i "sine=440:r=48000:d=0.25" -c:a ac3 -b:a 64k -flags +bitexact ffmpeg-ac3-sine.ac3
ffmpeg -f lavfi -i "sine=440:r=48000:d=0.25" -c:a truehd -strict -2 -flags +bitexact sine.thd
ffmpeg -f lavfi -i testsrc2=s=64x48:r=25:d=0.4 -f lavfi -i sine=440:d=0.4 \
  -c:v libx264 -preset veryfast -c:a aac -b:a 64k -flags +bitexact -fflags +bitexact ffmpeg-m2ts-private-aac.m2ts
```

- `ffmpeg-ac3-sine.ac3`: 2,048 bytes, SHA-256: `f0fffca01dfacbf4c18f6ad1480498dadc144a7955fbb283ffebf8cad44cf9ed`.
- `synthetic-ts-truehd-ac3.ts`: 15,792 bytes, SHA-256: `10d97d44a6a6a174f9d5e25f9b081578094f892bbf1cf97836194f69d21f09d0`.
- `ffmpeg-m2ts-private-aac.m2ts`: 12,288 bytes, SHA-256: `7af01211e138a9f2de56062b9b874db838cf1c42908ed1d37c483b4c57951197`.
- License: same as this repository.

### MPEG transport streams

FFmpeg 6.1.1 generated the `ffmpeg-ts-*` streams from its own synthetic sources. The `.sha256`
files hold one SHA-256 per displayed picture, over the planar 4:2:0 output of FFmpeg's decoder;
the ones of `two-programs` cover program 10. All commands use `-bitexact`, `-pix_fmt yuv420p`,
`-threads 1`, and `-f mpegts`.

```sh
ffmpeg -f lavfi -i testsrc2=s=128x96:r=25:d=1.6 -f lavfi -i sine=440:d=1.6:r=48000 \
  -c:v libx264 -preset veryfast -crf 36 -bf 2 -b_strategy 0 \
  -x264-params open-gop=1:keyint=10:min-keyint=10:scenecut=0:aud=1 \
  -c:a aac -b:a 32k -ac 1 -metadata:s:a language=fra -output_ts_offset 95441.9 \
  ffmpeg-ts-avc-open-gop-wrap.ts
ffmpeg -f lavfi -i testsrc2=s=128x96:r=24:d=1 -f lavfi -i sine=440:d=1:r=48000 \
  -c:v libx265 -preset fast -crf 38 \
  -x265-params keyint=8:open-gop=1:bframes=3:pools=1:frame-threads=1 \
  -c:a ac3 -b:a 64k -ac 1 ffmpeg-ts-hevc-cra.ts
ffmpeg -f lavfi -i testsrc2=s=96x64:r=25:d=0.4 -f lavfi -i smptebars=s=64x64:r=25:d=0.4 \
  -f lavfi -i sine=300:d=0.4 -map 0 -map 1 -map 2 \
  -c:v libx264 -preset veryfast -crf 36 -g 5 -c:a libmp3lame -b:a 32k \
  -program program_num=10:st=0:st=2 -program program_num=20:st=1 ffmpeg-ts-two-programs.ts
```

The offset of the first stream makes its 33-bit clock wrap between two pictures. These fixtures use
the same license as this repository.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-ts-avc-open-gop-wrap.ts` | 32,524 | `f6777bddca085d6380b4fff95a58065fce5f36131c347fb5a8c9a4d1d26b62ce` |
| `ffmpeg-ts-avc-open-gop-wrap.sha256` | 1,280 | `8c87011664b368324326d731e4aa6ccf9fc6543cc187567ae2fe6cf810f45047` |
| `ffmpeg-ts-hevc-cra.ts` | 28,200 | `82d72d797738f7facd44e5382c1183e9819128eec3bb3177d5e053888f9170f3` |
| `ffmpeg-ts-hevc-cra.sha256` | 768 | `9df9f99b59a9da6c15fea9cae9b6a515c288915224c03ffa8b143188588c2e0e` |
| `ffmpeg-ts-two-programs.ts` | 13,160 | `94f7e215a95c1f0f3d64b01929540fa524059d1d789e60fa35e8794dc1da739a` |
| `ffmpeg-ts-two-programs.sha256` | 320 | `3cf479e4c0c608f931b3b8c5457e511cc11555b81b1d45ca5fdd98a8a4c16c9a` |

`ffmpeg-ts-hevc-main10.ts` holds the pictures of `ffmpeg-hevc-annexb-main10.hevc`, for a test that joins
two recordings of different sizes:

```sh
ffmpeg -fflags +genpts -r 25 -i ffmpeg-hevc-annexb-main10.hevc -c copy \
  -bsf:v setts=pts=N*3600:dts=N*3600:time_base=1/90000 -f mpegts ffmpeg-ts-hevc-main10.ts
```

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-ts-hevc-main10.ts` | 6,956 | `ac3bb14d90641220e4a29678d92d7d854a2594d7dba4afb74f2d6e79c8f980e1` |

`ffmpeg-ts-avc-latm.ts` carries its AAC sound in LATM elements, one out of twenty of which states the
configuration. FFmpeg 6.1.1 generated it:

```sh
ffmpeg -f lavfi -i testsrc2=s=96x64:r=25:d=2 \
  -f lavfi -i "aevalsrc='0.4*sin(2*PI*(200+900*t)*t)':s=32000:d=2" \
  -c:v libx264 -preset veryslow -crf 38 -g 12 -bf 0 -pix_fmt yuv420p -threads 1 \
  -c:a aac -aac_pns 0 -b:a 32k -ac 1 -bitexact -mpegts_flags latm -f mpegts ffmpeg-ts-avc-latm.ts
```

`fate-ts-latm-stereo-to-5.1.ts` is a cut of `aac/latm_stereo_to_51.ts` from the FFmpeg FATE suite,
<https://fate-suite.ffmpeg.org/aac/>: its first two packets, which hold the tables, and packets
100 to 378. The broadcast turns from stereo to 5.1 sound after 75 frames. The `.pcm` files hold
2,048 sample frames of FFmpeg's decode, from frame 30,000 and from frame 74,752.

| Local file | Size in bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-ts-avc-latm.ts` | 32,336 | `ef9a6bf100f106d12ced1d4965b1d53d37cb68d41240896666381e5008837ad9` |
| `ffmpeg-ts-avc-latm.pcm` | 4,096 | `1a893006126a3a2dbaf9760fb38850d49c2849cc679fbdaaf8e09cdc7620e600` |
| `fate-ts-latm-stereo-to-5.1.ts` | 52,828 | `68aa68a6b53649c2c4e759b87bb3630e6be463071d4b6a77ef4c3551572c5bf3` |
| `fate-ts-latm-stereo-to-5.1.pcm` | 8,192 | `9f1dcbc35c350d6027f98be0f5c8b43b42ca52b7604459c0c42be3aa88913d47` |

`progressive.swg` makes files longer than 32 MiB by repeating `ffmpeg-ts-avc-open-gop-wrap.ts`,
`ffmpeg-mpeg2-ac3.vob` and `generated-mpeg2-frames.m2v` in the temporary directory.

### MP4 fragments with several tracks

FFmpeg 6.1.1 encoded 40 pictures of `testsrc2=size=96x64:rate=25:duration=1.6` beside the mono
sweep `aevalsrc='0.4*sin(2*PI*(200+900*t)*t)':s=32000:d=1.6` into a classic MP4, with
`-threads 1 -pix_fmt yuv420p` and bit-exact flags, then copied it with `-c copy -movflags` and the
flags below. Every movie fragment holds the samples of all its tracks.

`fate-frag-recording-negative-cts.mov` is `mov/frag-recording-negative-cts.mov` of the FFmpeg FATE
suite, <https://fate-suite.ffmpeg.org/mov/>, unchanged: 20 H.264 pictures of 64x64 as QuickTime
records them. Ten are in classic sample tables and ten in a fragment that comes after its media data.

Each `.sha256` file holds the digest of the three planes of every picture as FFmpeg decodes them,
and each `.pcm` file 2,048 samples of FFmpeg's decode of the sound, from sample 30,000 after the
first picture on.

| Local file | What it holds | Size | SHA-256 |
| --- | --- | --- | --- |
| `ffmpeg-fragments-h264-aac-text.mp4` | `-c:v libx264 -preset veryslow -crf 36 -g 12 -bf 2 -c:a aac -aac_pns 0 -b:a 32k -c:s mov_text`, fragmented with `frag_keyframe+delay_moov+default_base_moof+global_sidx` | 19,017 | `b98aa4ad55505e0ff7497c516a5bda36a68ecaf8954440b589be8da9f1b006d8` |
| `ffmpeg-fragments-h264-aac-text.sha256` | Its pictures | 1,280 | `f8184b60c1136d7fbb8926947238223deaf65f048bd5be4bf234a86f7fb8a8fb` |
| `ffmpeg-fragments-h264-aac-text.pcm` | Its sound | 4,096 | `86646d056df74864805e33d60b387c84201ca40945181b0be1241f13275df257` |
| `ffmpeg-fragments-hevc-ac3.mp4` | `-c:v libx265 -preset veryslow -crf 36 -x265-params keyint=12:min-keyint=12 -tag:v hvc1 -c:a ac3 -b:a 48k`, fragmented with `dash+delay_moov -frag_duration 300000`; its groups are open | 18,916 | `58a1d3ddb0951a2adebafe3a66262ece78b52053f65f2255c80a09fb31039793` |
| `ffmpeg-fragments-hevc-ac3.sha256` | Its pictures | 1,280 | `a30f28a01e990730f9151bc0b388614e210b376216b2cd801c1df16e2305bf94` |
| `ffmpeg-fragments-hevc-ac3.pcm` | Its sound | 4,096 | `83357ee28d970b8cd74616d163cdb418cb46f8d1bf9adef4f61e97797b975d64` |
| `ffmpeg-fragments-vp9-mp3.mp4` | `-c:v libvpx-vp9 -deadline good -cpu-used 0 -crf 50 -b:v 0 -g 12 -c:a libmp3lame -b:a 32k`, fragmented with `frag_keyframe+delay_moov+omit_tfhd_offset` | 17,784 | `3e5c390eac3f71a11e1e217febf0072772e330268a2515310c00df5ce1c3ed02` |
| `ffmpeg-fragments-vp9-mp3.sha256` | Its pictures | 1,280 | `fc19936443cb7dc5ccabf96ffd601ccffd2bb567242007e050ddaea4153f912f` |
| `ffmpeg-fragments-vp9-mp3.pcm` | Its sound | 4,096 | `a5c61b94354d598dd702d12f88f515457d51114518701e1fd3421fcf9863deff` |
| `ffmpeg-fragments-mpeg2-mp2.mp4` | `-c:v mpeg2video -qscale:v 20 -g 12 -bf 2 -c:a mp2 -b:a 48k`, fragmented with `frag_keyframe+empty_moov+delay_moov` | 24,684 | `cc559fa555b1c12820a7eca38987ede268dfbd342feca86feed37e68b76bdbe3` |
| `ffmpeg-fragments-mpeg2-mp2.sha256` | Its pictures | 1,280 | `438d32bc38379059ab455418420fef5b3969fc08911bae85facd58bcd3aaa26a` |
| `ffmpeg-fragments-mpeg2-mp2.pcm` | Its sound | 4,096 | `7b63136839aed9d85ee62c7e2c0bcf9b8d36d1453e93cbc5849e14ab7c89b5a6` |
| `fate-frag-recording-negative-cts.mov` | The FATE file | 7,945 | `f984fb26b9345276912b599959e2cba7061e06f2374a1c0aa616ae417dda306e` |
| `fate-frag-recording-negative-cts.sha256` | Its pictures | 640 | `e62799f93a0c5e7f37095b077ede91861152293d4bc3d592e1eb7bbe5716f791` |

The `ffmpeg-fragments-` files are synthetic and use the license of this repository.

## MPEG-1 and MPEG-2 video

The `generated-mpeg2-*.m2v` streams come from a random bitstream writer: it draws macroblock types,
motion vectors, matrices, tables and coefficients within what ISO/IEC 13818-2 allows. No available
encoder writes field pictures, dual-prime or 16x8 prediction, or concealment vectors. The
`ffmpeg-*` files are FFmpeg 6.1.1 encodings of its `testsrc2` picture at 64x48 and 25 fps, with a
440 Hz `sine` tone where they carry sound. Each `.sha256` file holds one digest a picture, of its
three planes as `ffmpeg -flags bitexact -idct simple` decodes them.

| Local file | What it exercises | Size | SHA-256 |
| --- | --- | --- | --- |
| `generated-mpeg2-fields.m2v` | Field pictures alone, 4:2:0, with an open group | 3,841 | `5605427a57768d19c3a4fe0cb2b51b1a4f12aff5ac6a3a384e8cbd871f72e888` |
| `generated-mpeg2-frames.m2v` | Interlaced frame pictures alone, 4:2:0 | 3,770 | `bfc5368f3ac5aee82ff4a0d7856ad3677a4101bb46cfe5eb42b35932c5bf0f2f` |
| `generated-mpeg2-422.m2v` | Frame and field pictures mixed, 4:2:2 | 5,625 | `6b3d35b16bd10e4e0d7eb8d805a292b50a821fd48f9332ac37c2337e4f6c2177` |
| `generated-mpeg2-film.m2v` | A cadence of three and two fields | 2,494 | `a584ffd6c22e7250a26f2036354c71d113630d072cffac401b6bbe3320c34846` |
| `ffmpeg-mpeg1.m1v` | `-c:v mpeg1video -g 9 -bf 2 -q:v 6` | 5,250 | `95d1f038534d502c702bd871fc7a812be5cc9a858f7f6291e24330982d39f12c` |
| `ffmpeg-mpeg2.mkv` | `-c:v mpeg2video -g 9 -bf 2 -q:v 6` | 6,280 | `b9baed1ca5a75c4327512a86566b047f7408f43fdb549fa481a8abb552418918` |
| `ffmpeg-mpeg2.mp4` | The pictures of `ffmpeg-mpeg2.mkv`, copied | 6,706 | `45d0d08a3f5d93942ca57ad70eabad3ef77c9c0c74ab79293ca45bd7d192a5fd` |
| `ffmpeg-mpeg2-ac3.vob` | `-c:v mpeg2video -g 9 -bf 2 -q:v 8 -c:a ac3 -b:a 96k -f vob` | 18,432 | `ad899e3d69d0c3d8f60ed7a0be2c7c6a4fdf9d3436540a6a952bc22a042f62c7` |
| `ffmpeg-mpeg1-mp3.mpg` | `-c:v mpeg1video -g 9 -bf 2 -q:v 8 -c:a libmp3lame -b:a 64k -f mpeg` | 14,336 | `1f356fc6e4474b8667d5803452521a657b1c7d49b5badf32b6fce52079642fa9` |
| `ffmpeg-ts-mpeg2-ac3.ts` | The packets of `ffmpeg-mpeg2-ac3.vob`, `-map 0:v -map 0:a -c copy -bitexact -f mpegts` | 23,876 | `74f0a248ffbe3a30ad6705e050570de198528ee0c2207f4131b8eb09d4b1ebd3` |
| `generated-ts-mpeg2-fields.ts` | `-fflags +genpts -r 25 -i generated-mpeg2-fields.m2v -c copy -f mpegts` | 7,520 | `0b14acdd9ff82a102003de861f97925f25ffe21b9ac6d56429f4d8400399107c` |
| `ffmpeg-mpeg2-mp2.mkv` | The pictures of `ffmpeg-mpeg2.mkv` with `-f lavfi -i sine=440:r=48000:d=0.48 -c:v copy -c:a mp2 -b:a 64k -ac 1` | 10,481 | `1e61b2a1551e2362ba6ed86b60f7bd26e8fc584e8d134c81e614a9039612b507` |
| `ffmpeg-mpeg2-mp2.ts` | The packets of `ffmpeg-mpeg2-mp2.mkv`, `-c copy` | 16,356 | `e8a2d33937b053d8f19383c560f3345831795840f067f8480404f87f177e78cf` |
| `ffmpeg-mpeg2-mp2.vob` | The packets of `ffmpeg-mpeg2-mp2.mkv`, `-c copy` | 12,288 | `f72c4ac5d16bad224bcb2110f3c879d79f6a959d1012dd924ffb0f66ecfaaaa3` |
| `ffmpeg-mpeg2-mp2.mpg` | The packets of `ffmpeg-mpeg2-mp2.mkv`, `-c copy` | 10,240 | `743f9a3b591c142357d2cd151dbf2f784b5788bf1579edd170ee6539e4873cba` |
| `ffmpeg-sine-mp2.ts` | Sound alone: `-f lavfi -i sine=440:r=48000:d=2 -ac 2 -frames:a 40 -c:a mp2 -b:a 384k` | 51,888 | `a6ce4a82bf462de0e1c2d50745e5995a771d14f4dd798d92950ab5294845edbe` |
| `ffmpeg-sine-mp2.mpg` | The same sound | 47,104 | `cc7680a4b8e1eb335452f298b96994385f5bed0d1e1859c81ba899cf61721d37` |
| `ffmpeg-mpeg2-mp2.mp4` | The packets of `ffmpeg-mpeg2-mp2.mkv`, `-c copy` | 11,263 | `303263ec51dfe9a56b3d859a005adbd4b7b8d87c258fcd24903a95499f46dcb0` |
| `ffmpeg-mjpeg-mp2.avi` | Its sound with `testsrc2=s=64x48:r=25 -t 0.48 -c:v mjpeg -q:v 20` | 23,010 | `033c81106297a39f9255681c146c8e040a02603826e42f3280df9bf456122a77` |
| `ffmpeg-mpeg2-mp2.pcm` | FFmpeg's decode of that sound, PCM16 | 46,080 | `1b63353e1df4d1b773bf8d4b51099ed0a3ac5f0f230f7addf386186670118985` |
| `ffmpeg-mpeg2-pcm16-stereo.vob` | Six pictures of `ffmpeg-mpeg2.mkv` with 0.12 s of sines, `-c:a pcm_dvd -sample_fmt s16`, stereo | 26,624 | `a7256e25bce6d3d63baaa7bc061b71781e4bd8734a6e7486f99fdb573fff4d5d` |
| `ffmpeg-mpeg2-pcm16-stereo.pcm` | FFmpeg's decode of that sound, PCM16 | 23,040 | `656e6454b7f0b94fa5d51e582b40de8a46d761c060d786fd4500bcee14521786` |
| `ffmpeg-mpeg2-pcm24-stereo.vob` | Six pictures of `ffmpeg-mpeg2.mkv` with 0.12 s of sines, `-c:a pcm_dvd -sample_fmt s32`, stereo | 38,912 | `da3ec1c01e74846bbc5dbf1a7a83ce9efdae3083627e11ed1770a2cbbe7f65a0` |
| `ffmpeg-mpeg2-pcm24-stereo.pcm` | FFmpeg's decode of that sound, PCM16 | 23,040 | `bc5162cc7e7ff5fb9745ca25b96ec8b02afb5bc13fd4d7128f15bac304366a13` |
| `ffmpeg-mpeg2-pcm16-5.1.vob` | Six pictures of `ffmpeg-mpeg2.mkv` with 0.12 s of sines, `-c:a pcm_dvd -sample_fmt s16`, 5.1 | 73,728 | `532fd619e522d41e274a2d6ba31f61aa8f286b02e3bfeb3f0faa9f72a9240b64` |
| `ffmpeg-mpeg2-pcm16-5.1.pcm` | FFmpeg's decode of that sound, PCM16 | 69,120 | `b2624abca831296e55f68e431c4491784e7f6cbb41d9baa67ea9d259039523c4` |
| `ffmpeg-h264-late-picture.mkv` | libx264 `testsrc` 64x48 delayed by 0.48 s, beside FLAC sound, SubRip text and two chapters that start at zero | 19,047 | `3ce81e64c7aba930c15fbd8080804ebb3a6f062e551647fe1814fd3e105859b3` |
| `ffmpeg-h264-late-picture.pcm` | FFmpeg's decode of that sound from 0.48 s on, PCM16 | 30,720 | `b30f4f0e44de4e96546810be57ee976753a03a0fad3811370c01fcd6d854ce56` |

All of them are synthetic and use the license of this repository.

## Apple ProRes video

The `generated-prores-*.mov` streams come from a random bitstream writer: it draws coefficients,
quantisation matrices, quantisers, slice widths, slice header forms and alpha runs, with every
coefficient sum inside the range of the transform. Their frames are progressive, top field first and
bottom field first in turn. The `ffmpeg-prores-*` files are FFmpeg 6.1.1 encodings of its `testsrc2`
picture at 25 fps.

Each `.sha256` file holds one digest a picture, of its three planes as FFmpeg decodes them:
little-endian 16-bit samples of 10 bits for 4:2:2 and 12 bits for 4:4:4. The frame without chroma has
its chroma at 512 rather than at the 511 of FFmpeg. The `-alpha.sha256` files hold one digest a
picture of the alpha the stream was made from, rounded to 8 bits.

| Local file | What it holds | Size | SHA-256 |
| --- | --- | --- | --- |
| `ffmpeg-prores-422.mov` | `-c:v prores_ks -profile:v 2 -vendor apl0 -pix_fmt yuv422p10le`, 66x34, 4 frames | 7,586 | `cc611474a58b96e5a78d9d41d6cc4752895cdccf94311d31dff103e490672604` |
| `ffmpeg-prores-422.mkv` | The same frames, copied: no atom header, and the profile in the private data | 7,386 | `ff066a4ee9a96c881b9736c4468eef800ea75b7e68ac5a2f56920f9d288c65fa` |
| `ffmpeg-prores-pcm-96khz.mov` | The same frames, copied beside `sine=r=96000` in `pcm_s24le`: a version 2 sound description | 13,899 | `eb68ad07613046c856fcdba93d825c4bd40ae610aa0866ffbdc1a4c777e80760` |
| `ffmpeg-prores-interlaced.mov` | `-vf setfield=bff -c:v prores_ks -flags:v +ildct -profile:v 3 -pix_fmt yuv422p10le`, 66x34, 3 frames | 9,283 | `96fd5c1a7d6fdb848114bab864b99b9b6f07ea656b87b327e4e9653e7ad091fe` |
| `ffmpeg-prores-4444.mov` | `-c:v prores_ks -profile:v 4 -alpha_bits 16 -pix_fmt yuva444p10le`, 50x34, 3 frames whose alpha is a moving ramp | 29,791 | `6bce05826da267fe732748e92f4883839c8e4f132300c5bc56fc0a64aeac6871` |
| `generated-prores-422.mov` | 54x37, 6 frames, one of them without chroma | 5,073 | `dda72ee7f8f77b41cfe7ddaa0381e849bcedab8fc4a72fa926260889cdc3449a` |
| `generated-prores-4444.mov` | 41x30, 6 frames with 8-bit alpha | 3,830 | `894d4713b0f43eb6007dc5de29e42e29283cacba634832e9f26fd914e2ec0518` |

All of them are synthetic and use the license of this repository.

### Matroska discard padding

FFmpeg 6.1.1 encoded the sound and its small picture track:

```sh
A="aevalsrc=0.4*sin(2*PI*(200+600*t)*t)+0.1*sin(2*PI*900*t):s=16000:d=0.8"
ffmpeg -f lavfi -i testsrc2=s=32x32:r=5:d=0.8 -f lavfi -i "$A" -c:v mpeg4 -q:v 25 \
  -c:a flac -frame_size 320 -sample_fmt s16 -bitexact flac.mkv
ffmpeg -f lavfi -i testsrc2=s=32x32:r=5:d=0.8 -f lavfi -i "$A" -c:v mpeg4 -q:v 25 \
  -c:a aac -aac_pns 0 -b:a 48k -bitexact aac.mkv
```

A script then stored the unchanged sound packets again, one or three (`-laced`, Xiph lacing) to a
block group, and added a `DiscardPadding` to the groups the test names. The `.pcm` files are
FFmpeg's decode of `flac.mkv` and `aac.mkv`, without padding. FFmpeg's decode of the two padded files
with one packet to a block drops the same samples and keeps the times of the others. It applies the
padding of a laced block to every packet of it, where the Matroska specification pads the block.

| File | Bytes | SHA-256 |
|---|---:|---|
| `ffmpeg-flac-padding.mkv` | 9866 | `0857d5c3ea9e74c12f8c5077697243abd3189155eb348f780f284896a08d2698` |
| `ffmpeg-flac-padding-laced.mkv` | 9624 | `fd119f38aa91b1f97a6afd2c2d54089a97bab34ce1b9c58142a6d8360dbb2032` |
| `ffmpeg-aac-padding.mkv` | 5701 | `ef5c8a06df4bbd55a0a383d0820f9d61657bbde35382605c9c8e15e280a4ec82` |
| `ffmpeg-flac-padding.pcm` | 25600 | `958f8d35ed9bcff6ec8de241d1cbefd4cb50565880183664798837d112fc3d2e` |
| `ffmpeg-aac-padding.pcm` | 28672 | `ede17d895a39db5ab91c512775a069dd48a10eb9befb05b3b8f95b8fd91a3ea4` |

### Subtitles stored as pictures

The `fate-` files hold subtitles of the FFmpeg FATE suite, <https://fate-suite.ffmpeg.org/sub/>. FFmpeg
6.1.1 copied them (`-c:s copy`) beside `testsrc2=s=32x32` encoded with `-c:v mpeg2video -q:v 20`. A script wrote the DVD units of the
`generated-vobsub` files as `.idx` and `.sub`, which FFmpeg copied into both containers. It then
compressed the Matroska packets with zlib, stated it in `ContentEncodings` and cut one unit into two
packets. The checksums of these units come from the colors the script drew.

A script wrote the display sets of the `generated-` PGS files as a `.sup` stream, which FFmpeg
copied into both containers. They use a palette change alone, an object in three segments, forced
objects and an acquisition point. Another one wrote the DVB pages into the packets of a copied Matroska
file: pixel strings of 2, 4 and 8 bits with and without map tables, the default color tables, short
and full color entries, a color that keeps the background, and a display definition with a window.

The tests hold the presentation times and, for each cue, the CRC-32 of the canvas with the rectangles
of `avcodec_decode_subtitle2` of FFmpeg 6.1.1 drawn on it (`compute_clut=0` for DVB). FFmpeg
does not advance over a run of the color that keeps the background, so the generated runs of it come
last in their rows.

| File | Content | Bytes | SHA-256 |
|---|---|---:|---|
| `fate-pgs.mkv` | `sub/pgs_sub.sup`: one display set of 1920x1080, and a second one that lost its end | 50,256 | `18d3f3ffc5242506dd5ecf34a8045a8edcbd0670eea1f037599877317cbafdf9` |
| `generated-pgs.mkv` | Six display sets of 320x200 beside `testsrc2` | 7,854 | `e2003cf0de3b49da41ef455f8ad1398bd2ddbd2e27cd0378f5740dc28971f231` |
| `generated-ts-pgs.m2ts` | The same sets, copied with `-mpegts_m2ts_mode 1 -f mpegts` | 24,576 | `55a15b88af9ca77b5a6d6d3b330e67e970c914c2f49868b4b39f3d20a752e99f` |
| `generated-vobsub-zlib.mkv` | Five DVD units of 720x480 beside `testsrc2=s=32x32:r=1:d=9`, compressed with zlib | 4,709 | `43c173858630072c06fe2e9a0a8e42c78f179d474e9161f15d00d39bb942cccf` |
| `generated-subpictures.vob` | The five units beside `color=c=0x406080:size=720x480:rate=25:duration=8`, with `-f vob` | 102,400 | `295e44bce20240f86c4631ab521a121eec46b4060aa70a101af55292a032a3b2` |
| `generated-vobsub.mp4` | The same units, copied by FFmpeg from the same `.idx` and `.sub` files | 12,244 | `f6b81b450496b905c39328629e1246e4fc8eca5f04d2172591207fb20eb5a183` |
| `fate-dvb-subtitles.mkv` | `sub/dvbsubtest_filter.ts`: its subtitles up to 17.6 s | 6,953 | `71bf64d16a63a6c4852b92c1f2035f5e8e6939f105c25052b52ba2f7f5d83136` |
| `fate-ts-dvb-subtitles.ts` | The same subtitles in a transport stream | 24,628 | `303f744ce8bdc9ca02a2fbe7e0e227455527e7543a56809c498ca26a3d33c3b6` |
| `generated-dvb-subtitles.mkv` | Six pages with regions of 2, 4 and 8 bits | 8,630 | `5cfc63c43191bbb8a9438283f2de3448b1eb57a56da9bba2b7d8d40a2d0d28c4` |

### Ordered Matroska edition

FFmpeg 6.1.1 wrote the media: eight seconds of pictures, 8.6 seconds of a sound of rising frequency in FLAC
and AAC, four SubRip cues, and DVD subpictures that a script drew.

```sh
A="aevalsrc=0.1*sin(2*PI*(200+90*t)*t):s=8000:d=8.6"
ffmpeg -f lavfi -i testsrc2=s=64x48:r=25:d=8 -f lavfi -i "$A" -i sub.srt -i dvd.idx \
  -map 0:v -map 1:a -map 1:a -map 2:s -map 3:s -c:v libx264 -preset slow -pix_fmt yuv420p \
  -x264-params keyint=60:min-keyint=60:scenecut=0:bframes=2 -crf 40 -c:a:0 flac -c:a:1 aac -b:a:1 12k \
  -c:s:0 srt -c:s:1 copy -flags:v +bitexact -flags:a +bitexact -reserve_index_space 1500 \
  -cluster_time_limit 1000 base.mkv
```

A script then wrote two chapter lists into the space reserved for the index. The first one is the default
and is ordered: parts that repeat, overlap, skip and end past the pictures, a disabled one, one that names
this file, and one that names another file. It also compressed the frames of the AAC track with zlib.

| File | Bytes | SHA-256 |
|---|---:|---|
| `ordered-edition.mkv` | 106,020 | `ea4ce33e4222be7e997b2abf2081edf2dca8260d9a1f63b6d0d7d0fd7c4f2526` |

License: same as this repository.

### TTML documents in MP4

FFmpeg 6.1.1 stored three SubRip cues, two of which overlap, as one document:

```sh
ffmpeg -f lavfi -i testsrc2=s=64x48:r=5:d=5 -i cues.srt -map 0:v -map 1:s -c:v libx264 -preset slow -crf 45 \
  -pix_fmt yuv420p -c:s ttml -tag:s stpp -metadata:s:s:0 language=fra -fflags +bitexact -flags:v +bitexact \
  ffmpeg-ttml.mp4
```

A script made the second file from the first one. It has four documents, the way a segmented stream holds
them: the first two share a cue, the third one is empty, and a span of the last one has its own times.

| File | Bytes | SHA-256 |
|---|---:|---|
| `ffmpeg-ttml.mp4` | 4,180 | `fdf3b3496dff3b8d7a29ea2ced7d4e886330fb54f666b760c05956e2e17ec5db` |
| `generated-ttml.mp4` | 5,877 | `5a313df9f4e4c918d06e491b1c5b0705f3d67fbc1f13bf924561c8f0983e587a` |

License: same as this repository.

### Closed captions

FFmpeg 6.1.1 encoded `testsrc2=size=64x64:rate=30000/1001:duration=3.3` three times, with `-pix_fmt yuv420p`:

- `-c:v libx264 -threads 1 -g 40 -bf 2 -b_strategy 0 -crf 40 -x264-params scenecut=0`
- `-c:v libx265 -crf 40 -x265-params pools=1:frame-threads=1:keyint=40:bframes=2:b-adapt=0:info=0`
- `-c:v mpeg2video -threads 1 -g 40 -bf 2 -q:v 20`

A script then gave every picture an ATSC A/53 `cc_data` structure, in an SEI message or in the user data
of the picture, and wrote the transport streams. The first field holds pop-on captions, the second one a
roll-up of two rows, and the digital channel two services, whose windows appear, scroll and hide. The VC-1 stream
gives the captions of the MPEG-2 pictures to the first picture of `generated-vc1-progressive-1.mkv` and to 98
skipped ones. The
decode of the first field by FFmpeg has the same text at the same times. The bare streams are FFmpeg copies
of the pictures of the transport streams, with `-bsf:v filter_units=remove_types=9` and `=35`. The
`ffmpeg-captions-*` files are copies with `-bitexact -map 0:v -c copy`. The captions of `ffmpeg-c608.mov`
lie in a track of their own, that FFmpeg wrote with the first field alone:

```sh
ffmpeg -bitexact -f lavfi -i "movie=generated-ts-captions-avc.ts[out+subcc]" -map 0:v -map 0:s \
  -c:v libx264 -preset veryfast -bf 0 -qp 40 -a53cc 0 -c:s copy ffmpeg-c608.mov
```

| File | Bytes | SHA-256 |
|---|---:|---|
| `generated-ts-captions-avc.ts` | 22,560 | `f80bd6a283224f18e3b52f849730a72986d7314499cbee861874bcccff3c76f2` |
| `generated-ts-captions-hevc.ts` | 20,680 | `5e9d983949ac4981b97edc1e68f81c05838eaf1c9069522f9ac0799166f6e1f3` |
| `generated-ts-captions-mpeg2.ts` | 33,464 | `ab5afb98bbd48e3923587291f72f8626e09ecf719c5621871890ac6b23e5ea7a` |
| `generated-ts-captions-vc1.ts` | 33,088 | `14cbb5614e845c7af3c6d3f71df70734ce13f20733aa2abc34e1de2e5fd5727f` |
| `generated-captions.h264` | 9,946 | `1c481469965154df2ebd9c7bf45e1528a5c1dadac89a1fe5ca17629b73ff4402` |
| `generated-captions.hevc` | 7,337 | `5a01adda444bdeb7f7d1e1e3c888d282f527f99dff82fa68e6910809eb8f1777` |
| `generated-captions.m2v` | 21,082 | `975dbf827b0ec012cd3ad3cbb2a9ba2b40570997199a12c2cc1e6ee6268859b6` |
| `ffmpeg-captions-avc.mp4` | 12,456 | `2de1685a49c2377212146e86a0b810a1050eb11c2a173e52c43613df82b77d22` |
| `ffmpeg-captions-hevc.mp4` | 10,360 | `dd08502ce110db0452c02c638b10892fb6cc7dd9ae71d6874558659d632301dd` |
| `ffmpeg-captions-mpeg2.mp4` | 22,920 | `435622c8d682fed64cf1dab2045a617a32411293edf993010479a2b7df1d4d01` |
| `ffmpeg-captions-avc.mkv` | 11,926 | `255c04df231f2c8b6c56d150645b3cb6d0be33d173ce47d719cc8cb2f434fdc0` |
| `ffmpeg-captions-hevc.mkv` | 9,546 | `2b482494b3c1fb669b56bcc56c189abbc8f1024fed5b46380a3f4ae5dd6a5f7d` |
| `ffmpeg-captions-mpeg2.mkv` | 22,407 | `7ad178a6b426f3cff455929ce2d2c0e4e7fe10e4bfc512ed58e6e70ba327387c` |
| `ffmpeg-c608.mov` | 10,002 | `2a71790b29604526b58a6f645fceb4d6acc8b1dce2fac530e5dc2f69c3f39396` |

License: same as this repository.

### Teletext subtitles

A script wrote two subtitle pages beside gray pictures, which FFmpeg 6.1.1 encoded with
`-f lavfi -i color=gray:s=64x64:r=25:d=7 -c:v mpeg2video -threads 1 -bf 0 -g 200 -q:v 31 -flags +bitexact`.
The pages use national, Polish and Greek character sets, accents and symbols of enhancement packets, a row
of double height, mosaics, a page sent twice, one that does not erase the last, a corrected bit and a lost
line. The libzvbi decoder of FFmpeg reads the same text.

| File | Bytes | SHA-256 |
|---|---:|---|
| `generated-ts-teletext.ts` | 36,284 | `95b590052e5eca8d143a6b358a291022ef63d4fae640a5d18b2df2fd24cd6f6c` |
| `generated-ts-teletext-right.ts` | 36,284 | `4e98c1ee66575369170f6c7be0b663514e281327cd455d0ec62552853faf2670` |

The second file has pages of Hebrew and Arabic in place of some of those pages, with their characters from
the left of the screen. python-bidi made the Hebrew rows from the text of the test, and the decoder of FFmpeg shows the same
rows. The Arabic ones use the codes of table 44 of ETSI EN 300 706.

License: same as this repository.

### Tracks without a decoder

QuickTime Animation pictures beside two AAC tracks, and H.264 beside Vorbis and AAC, all from FFmpeg
6.1.1:

```bash
in="-f lavfi -i testsrc2=s=32x32:r=5:d=1.5 -f lavfi -i sine=440:r=16000:d=1.5 -f lavfi -i sine=700:r=16000:d=1.5"
tags="-metadata:s:a:0 language=eng -metadata:s:a:1 language=fra -bitexact"
rle="-map 0 -map 1 -map 2 -c:v qtrle -pix_fmt rgb24 -c:a aac -aac_pns 0 -b:a 24k $tags"
ffmpeg $in $rle ffmpeg-animation-aac.mov
ffmpeg $in $rle -movflags +frag_keyframe+empty_moov+default_base_moof -frag_duration 500000 \
  ffmpeg-fragments-animation-aac.mov
ffmpeg $in -map 0 -map 1 -map 2 -c:v libx264 -c:a:0 libvorbis -c:a:1 aac -b:a 24k $tags \
  ffmpeg-h264-vorbis-aac.mp4
```

The `.pcm` file holds the first 24,000 samples of FFmpeg's decode of the second sound track of
`ffmpeg-animation-aac.mov`.

| File | Bytes | SHA-256 |
|---|---:|---|
| `ffmpeg-animation-aac.mov` | 14,606 | `0c420c8fdfbeaed3fe7252c12ac4bb47719b6770435e7633be47493b5a0636a0` |
| `ffmpeg-fragments-animation-aac.mov` | 15,427 | `619eaac3b002811303cf3b4c5321200678b96f5926b0a75f2deb8336b107a2c0` |
| `ffmpeg-h264-vorbis-aac.mp4` | 13,584 | `199b3e30b9363f4ea36f2582379c8a08c250ee2d34fdcbf0c393d7ff0c06b267` |
| `ffmpeg-animation-aac.pcm` | 48,000 | `ceebaadc3a01e5c26cedb867d9eca88ebd680247fdf1fe266ffd15c3fed9666b` |

## HE-AAC sound alone

The `he-aac-v2-32000` files hold the 24 packets of `he-aac-v2-20-32000.aac` from the audio tests, whose
`README.md` describes them. FFmpeg 6.1.1 remuxed them with `-c copy`, and wrote the `-edit` file with
`-ss 0.1` from the MP4 file. The first `.pcm` file
is the one of the audio tests, and the other holds sample frames 13,184 to 17,279 of FFmpeg's decode of
the `-edit` file.

| File | Bytes | SHA-256 |
|---|---:|---|
| `he-aac-v2-32000.mp4` | 7,556 | `b8de1e7303c237dc3ec3b79d9552f57e01ebece753ed86a3d48b67f4d0efb065` |
| `he-aac-v2-32000-edit.mp4` | 7,176 | `39f816a6c00f94ae364d0645f8fe0e15b430055bd1df2d6e32edd2e975a5e219` |
| `he-aac-v2-32000.mka` | 7,663 | `6995ab640001353d199abdb8e2db5b5be225c08d74f33229457488db630b15f3` |
| `he-aac-v2-32000.ts` | 9,212 | `34897974fb892ce219523ad584496edc5a3d97fea2dffa6b8d2038c022e48173` |
| `he-aac-v2-32000.pcm` | 32,768 | `01daac0b87c4a7512b2745acd588995fbba7b7d8d695507c7e56319283228fc3` |
| `he-aac-v2-32000-edit.pcm` | 16,384 | `809207bcf97dcd6196c281acf712b3f6ed96437686fe8a6eff7be5e2cd0660ee` |

## Start-code-delimited pictures in AVI

Generated for this repository from the synthetic FFmpeg source `testsrc2=s=64x48:r=25`, 15 pictures each:

```
T="-f lavfi -i testsrc2=s=64x48:r=25"; E="-map_metadata -1 -fflags +bitexact -flags:v +bitexact"
ffmpeg $T -f lavfi -i "sine=440:r=48000" -t 0.6 -c:v libx264 -bf 0 -g 8 -preset medium -crf 30 -c:a libmp3lame -b:a 64k $E ffmpeg-h264-mp3-empty-slot.avi
ffmpeg $T -t 0.6 -c:v libx264 -bf 2 -g 8 -crf 30 -flags:v +ildct+ilme -x264-params interlaced=1 $E ffmpeg-h264-interlaced.avi
ffmpeg $T -t 0.6 -c:v libx265 -crf 34 -tag:v HEVC -x265-params "log-level=error:keyint=8:info=0" $E ffmpeg-hevc.avi
ffmpeg $T -t 0.6 -c:v mpeg2video -bf 2 -g 8 -qscale:v 12 $E ffmpeg-mpeg2.avi
ffmpeg $T -t 0.6 -c:v mpeg1video -bf 2 -g 8 -qscale:v 12 $E ffmpeg-mpeg1.avi
```

- `ffmpeg-h264-mp3-empty-slot.avi`: H.264 with MP3 sound. The muxer left the second slot empty, so its first picture
  lasts two slots.
  18,260 bytes, SHA-256: `60b5b2c41fc4c1552f7a6f10e71c8486941569042a991e30ec63f2c81c0e44cb`.
- `ffmpeg-h264-interlaced.avi`: H.264 pictures coded as macroblock-adaptive frames and shown out of order.
  8,658 bytes, SHA-256: `824de6cb5b20632c2e68401cfdd67db0e3a5b51da2a8ad09d863d7a5d99ffabe`.
- `ffmpeg-hevc.avi`: H.265 under the code `HEVC`.
  7,648 bytes, SHA-256: `2c5dfba7ed7c53825bbfbc8f3ace26be5a1b543635047ac7a8f2a8a63c9df0cd`.
- `ffmpeg-mpeg2.avi`: MPEG-2 under the code `mpg2`, which the muxer replaces by a stream type.
  8,558 bytes, SHA-256: `7d60e9a9b4e11004db25ce883c6fe2ee8e0fbfb8ec7b5a068c1f47cab19f98dc`.
- `ffmpeg-mpeg1.avi`: MPEG-1.
  8,466 bytes, SHA-256: `5f2c570ff1ae201d1a4774063de608a4954785d589b853ad4e959a8f6243f25d`.
- License: same as this repository.

The digests in the tests come from FFmpeg with `-cpuflags 0 -idct simple`.

## A film cut by its edit list

Generated for this repository. FFmpeg 6.1.1 codes three seconds, and a script then replaces the two edit lists:

```
ffmpeg -f lavfi -i testsrc2=s=64x48:r=10 -f lavfi -i sine=440:r=16000 -t 3 -c:v libx264 -bf 2 -g 8 -crf 30 \
  -c:a aac -aac_pns 0 -b:a 24k -map_metadata -1 -bitexact long.mp4
```

- `ffmpeg-h264-cut-edits.mp4`: the picture edits are 700 ticks from media tick 7,168, 200 empty ticks, and 300
  ticks from media tick 22,528. The sound edit is 700 ticks from media tick 9,024. The movie clock has
  1,000 ticks per second.
  16,768 bytes, SHA-256: `131b93015677262cf3f616fc472bcd82ad7a46d8e564229d041367c8cc3ade00`.
- License: same as this repository.

The digest in the test comes from FFmpeg, which shows the same ten pictures.
## Films with two sample entries

Generated for this repository. FFmpeg 6.1.1 codes two films, and a script then joins their samples in one track:
three pictures of the first film, three of the second, and the last three of the first.

```
ffmpeg -f lavfi -i testsrc2=s=64x48:r=25 -frames:v 6 -pix_fmt yuv420p -c:v libx264 \
  -x264-params keyint=3:min-keyint=3:scenecut=0:bframes=0:cabac=1 -bitexact a.mp4
ffmpeg -f lavfi -i testsrc=s=96x64:r=25 -frames:v 3 -pix_fmt yuv420p -c:v libx264 \
  -x264-params keyint=3:min-keyint=3:scenecut=0:bframes=0:cabac=1 -crf 20 -bitexact b.mp4
```

- `ffmpeg-h264-two-entries.mp4`: H.264 pictures of 64 by 48 and of 96 by 64.
  4,843 bytes, SHA-256: `ce76e7c9c6d7e0d2f8f8ab5b689fba1e124fc3c158562ee3eabb1963c237c16d`.
- `ffmpeg-hevc-two-entries.mp4`: the same films coded by `libx265` with the same parameters, without `cabac`.
  8,177 bytes, SHA-256: `ddd3b209e6390fdea0edb8f2cd034e22bab3a2117d16a86a22ab960b5a52c6de`.
- License: same as this repository.

The digests in the test come from FFmpeg with `-autoscale 0`.
## H.265 fields

FFmpeg 6.1.1 encoded the fields of an interlaced picture one by one:

```sh
ffmpeg -f lavfi -i "testsrc2=s=64x96:r=50:d=0.44,tinterlace=interleave_top,separatefields" \
  -c:v libx265 -pix_fmt yuv420p -crf 30 \
  -x265-params pools=1:frame-threads=1:interlace=tff:keyint=12:bframes=3:info=0 \
  -f hevc ffmpeg-hevc-fields.hevc
```

A script made `generated-hevc-fields-bottom.hevc` from it. The picture timing messages say that the bottom
field comes first and that each field goes with the next or the previous one, and one second field that
nothing predicts from is gone. The same command with another output name and `-flags +bitexact
-fflags +bitexact` in place of `-f hevc` gave the Matroska, MP4 and transport stream files, where each
field is a sample of its own. Each `.sha256` file holds one digest a frame, of its three planes: the
fields that FFmpeg decodes, on alternate rows, and both times the same one where the other is gone.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `ffmpeg-hevc-fields.hevc` | 3,224 | `1123f9434f971d9db03754b42a0744e94c86c3e222c7ce9b5b24a549d680affd` |
| `generated-hevc-fields-bottom.hevc` | 3,121 | `0778736fb9305d6674d36e97d5614de436db69f9e7745b34c94d02e9d85979ca` |
| `ffmpeg-hevc-fields.mkv` | 3,837 | `98782f12c6073503596c8e8a47416f57ecbddd4bcc347d6c3a8015bba6468062` |
| `ffmpeg-hevc-fields.mp4` | 4,284 | `afc29c6b7913a42109f87f2f0e2bcce8e5b4b5240e480df7556ce0758bb8d9eb` |
| `ffmpeg-hevc-fields.ts` | 8,084 | `5cbeafa8ca70ece1a0d7d5991a526281ba06be530db8b4b0d8c951096435d417` |

License: same as this repository.

## Matroska pictures compressed with zlib

Generated for this repository. FFmpeg 6.1.1 codes six pictures, and a script then writes them in two clusters,
each block compressed with zlib:

```
ffmpeg -f lavfi -i testsrc2=s=64x48:r=25 -frames:v 6 -pix_fmt yuv420p -c:v libx264 \
  -x264-params keyint=3:min-keyint=3:scenecut=0:bframes=0:cabac=1 -bitexact a.mp4
ffmpeg -f lavfi -i testsrc2=s=64x48:r=25 -frames:v 6 -pix_fmt yuv420p -c:v libvpx-vp9 -g 3 \
  -lag-in-frames 0 -bitexact v.mp4
```

- `ffmpeg-h264-zlib.mkv`: H.264. 2,544 bytes, SHA-256:
  `98c56a6963f626a51b23e80d40bbaba1480a223b5eecfa6f7e78bff23c993d1f`.
- `ffmpeg-vp9-zlib.mkv`: VP9. 2,595 bytes, SHA-256:
  `6984b37ff185f0fa9312a667090bfc788a95cfd2d5bb041a90fb3cc54afc526b`.
- License: same as this repository.

The digests in the test come from FFmpeg.
## VP8, VP9 and AV1 in AVI

Generated for this repository by FFmpeg 6.1.1:

```
ffmpeg -f lavfi -i testsrc2=s=64x48:r=25 -frames:v 15 -pix_fmt yuv420p <codec> -g 6 -bitexact <file>
```

- `ffmpeg-vp8.avi`: `-c:v libvpx -auto-alt-ref 1 -lag-in-frames 8 -b:v 200k`.
  11,906 bytes, SHA-256: `fbed9a4b2b0c00fe69769ab830836db8e2f5bac292de68df6c90e1a49d78638a`.
- `ffmpeg-vp9.avi`: `-c:v libvpx-vp9`.
  9,786 bytes, SHA-256: `fc9c9fd6edac49fc4f7b67428ed30d9e9bda24b3d41bab0fcecd107f3ba78591`.
- `ffmpeg-av1.avi`: `-c:v libaom-av1 -cpu-used 6`.
  7,702 bytes, SHA-256: `c7bc9253b3ed102e0c2909491d271f1ddf3655e2192475bcdfa0f833188893aa`.
- License: same as this repository.

The digests in the test come from FFmpeg.

## H.264 recovery points

Generated for this repository by FFmpeg 6.1.1. Each command is run once for each container; the pictures are the
same in all three:

```
ffmpeg -f lavfi -i testsrc2=s=96x64:r=25:d=3 -pix_fmt yuv420p -c:v libx264 -g 20 -x264-params \
  intra-refresh=1:bframes=2:b-pyramid=normal:slices=1:threads=1 ffmpeg-h264-gradual-refresh.<extension>
ffmpeg -f lavfi -i testsrc2=s=96x64:r=25:d=3 -pix_fmt yuv420p -c:v libx264 -g 20 -x264-params \
  open-gop=1:keyint=10:min-keyint=1:bframes=3:b-pyramid=normal:scenecut=0:threads=1 ffmpeg-h264-open-gop.<extension>
ffmpeg -f lavfi -i testsrc2=s=32x32:r=25:d=40 -pix_fmt yuv420p -c:v libx264 -crf 45 -g 50 -x264-params \
  intra-refresh=1:bframes=2:threads=1 -cluster_time_limit 1000 ffmpeg-h264-gradual-refresh-long.mkv
```

The first command also writes `ffmpeg-ts-h264-gradual-refresh.ts`. `cut.ts` is what follows the first twenty packets
of 188 bytes of that file, which leaves the end of a refresh in front of a whole one:

```
ffmpeg -i cut.ts -c copy -copyinkf ffmpeg-h264-cut-refresh.<extension>
```

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `ffmpeg-h264-gradual-refresh.h264` | 31,871 | `565cbc677d3208935cec8e6c803f4309c9b08e2a5b64dd53b45c4db0164f6168` |
| `ffmpeg-h264-gradual-refresh.mp4` | 33,372 | `cc1c44d851e600761d939d4fb95f3097e712be767444514040d6be075eebdf4c` |
| `ffmpeg-h264-gradual-refresh.mkv` | 32,978 | `88a709627ef0669b6330b22f4a4b3c4fe624bc80c376db897f238e01377c3f5e` |
| `ffmpeg-h264-open-gop.h264` | 32,365 | `bee59d3da38fd0a2f178433beba5b0fb455e6ab31af2a840f6725f0272f37bf1` |
| `ffmpeg-h264-open-gop.mp4` | 33,815 | `fe5cfabac3cb24161c5bf26b0968a4dea1d3fe024e99ca0b22577875b24722b3` |
| `ffmpeg-h264-open-gop.mkv` | 33,446 | `859bb46ad353237e1566e8b135f715291f1e11ae4c53eb826c9b913561ec6ae8` |
| `ffmpeg-h264-gradual-refresh-long.mkv` | 24,331 | `418154d18d50bd839d6e4ac2766dda1df9986e61411a729b8b4a5078627bd501` |
| `ffmpeg-ts-h264-gradual-refresh.ts` | 53,768 | `67a137ac49925850f56037e3e2f8707854198e9c46b75f3e5b6815c0c8e54029` |
| `ffmpeg-h264-cut-refresh.mp4` | 31,124 | `10e5da0e1b06f67c45839e147584513a7139d4bfd73929b0945069c0f60158bf` |
| `ffmpeg-h264-cut-refresh.mkv` | 30,697 | `35f5cc38edcc744f88e7546355496623389e67f9f222da34493153c527f6f047` |

License: same as this repository. FFmpeg decodes the same pictures from the whole streams and from the streams the
test cuts out of them. The tests of `damaged.swg` damage copies of these files in memory.

## Streams that change size or start without a key picture

Generated for this repository. FFmpeg 6.1.1 codes the pictures, and a script joins their packets:

```
ffmpeg -f lavfi -i testsrc2=s=<size>:r=10 -frames:v 3 -pix_fmt yuv420p -c:v libvpx -g 9 -b:v 100k <file>
ffmpeg -f lavfi -i testsrc2=s=64x48:r=10 -frames:v 5 -pix_fmt yuv420p -c:v libvpx-vp9 -g 9 -b:v 100k \
  -error-resilient 1 -frame-parallel 1 -auto-alt-ref 0 -lag-in-frames 0 v9.ivf
```

- `ffmpeg-vp8-resized.ivf`: three VP8 pictures of 64x48, three of 98x82, and the first one again.
  9,080 bytes, SHA-256: `1a97b902ccfec600abb593fdeafe848f160a93d40f7621cadac9a56f02415db5`.
- `ffmpeg-vp9-intra-only-start.ivf`: the header of the VP9 key picture is rewritten as a hidden intra-only picture
  that refreshes the eight references, in one packet with the next picture. 1,507 bytes, SHA-256:
  `b9283794aae680b0e87d163b46e26a0e9c9b13523b0b702caca2cdaf34627777`.
- License: same as this repository.

The digests in the test come from FFmpeg, with `-autoscale 0` for the first file.

## Flash Video

Generated for this repository by FFmpeg 6.1.1:

```
ffmpeg -f lavfi -i testsrc2=s=96x64:r=25:d=2 -f lavfi -i sine=440:r=44100:d=2 -pix_fmt yuv420p -c:v libx264 \
  -g 20 -bf 2 -x264-params threads=1 -c:a aac -b:a 32k ffmpeg-flv-h264-aac.flv
ffmpeg -f lavfi -i testsrc2=s=64x64:r=25:d=1 -f lavfi -i sine=440:r=44100:d=1 -pix_fmt yuv420p -c:v libx265 \
  -x265-params pools=1:frame-threads=1:keyint=10 -c:a libmp3lame -b:a 32k ffmpeg-flv-hevc-mp3.flv
ffmpeg -f lavfi -i testsrc2=s=64x64:r=25:d=1 -pix_fmt yuv420p -c:v libsvtav1 -g 10 -crf 40 ffmpeg-flv-av1.flv
```

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `ffmpeg-flv-h264-aac.flv` | 29,896 | `0fb038e63124959152dd5cc762d26a1eafbbb79268ad27343f1914c5eda83f3b` |
| `ffmpeg-flv-hevc-mp3.flv` | 13,497 | `dfb9bd34f6daa059062d49bea145812a82f6ad8e9f5698ebd44c5bd325e44364` |
| `ffmpeg-flv-av1.flv` | 7,092 | `137c7d1bbe7657824feff602339c57b0149aff857e4c50841d1ef51fa45b7fbf` |

License: same as this repository. The digests in `fixtures/sha256` are those of the pictures FFmpeg decodes.

## Avid DNxHD and DNxHR

Generated for this repository by FFmpeg 6.1.1, with `-fflags +bitexact -flags +bitexact` in each command. The
DNxHD files hold one picture each. The format pads its frames with zeros, so `gzip -9n` compresses the files:

```
ffmpeg -f lavfi -i testsrc2=s=256x144:r=<rate>:d=0.04,pad=<size>:200:80:gray -frames:v 1 -pix_fmt <format> \
  -c:v dnxhd -b:v <bits> ffmpeg-dnxhd-<identifier>.mov
ffmpeg -f lavfi -i testsrc2=s=256x120:r=25:d=0.08 -pix_fmt <format> -c:v dnxhd -profile:v dnxhr_<profile> \
  ffmpeg-dnxhr-<profile>-<format>.mov
```

| Identifier | Size | Rate | Format | Bits |
| --- | --- | --- | --- | --- |
| 1235 | 1920:1080 | 24000/1001 | `yuv422p10le` | 175M |
| 1241 | 1920:1080 | 25, with `-flags +ildct` | `yuv422p10le` | 185M |
| 1242 | 1920:1080 | 25, with `-flags +ildct` | `yuv422p` | 120M |
| 1250 | 1280:720 | 24000/1001 | `yuv422p10le` | 90M |
| 1252 | 1280:720 | 24000/1001 | `yuv422p` | 60M |
| 1258 | 960:720 | 60000/1001 | `yuv422p` | 42M |

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `ffmpeg-dnxhd-1235.mov.gz` | 21,190 | `c5d7845cead62df9841de1279155d65543bf0d22b5b2102a93f3abc1199cac25` |
| `ffmpeg-dnxhd-1241.mov.gz` | 32,346 | `ec13085ab0d4b44da711e7ef2013bc4c7f04e2820ca67dfc9f23c2a85b7855ac` |
| `ffmpeg-dnxhd-1242.mov.gz` | 31,075 | `8f9c5093d1a444ee66a3e88ca0425cb0a816512d7538be299dff65e823646c4d` |
| `ffmpeg-dnxhd-1250.mov.gz` | 20,594 | `f479b286f6ac603db12966f266c91749f142a79a236ce710493f6f21b305cfdc` |
| `ffmpeg-dnxhd-1252.mov.gz` | 18,535 | `c9ba0aa36cf266458770da4f444f3cc86e42a60c254f55bca98486f0bea75d31` |
| `ffmpeg-dnxhd-1258.mov.gz` | 18,241 | `6cd7a347c318eac20356e7fae63d34cd40dc89534369482298cbc4a08ce2d4b7` |
| `ffmpeg-dnxhr-lb-yuv422p.mov` | 17,143 | `137a9c9adc98cfe14e09f0d3e89586d34349c6b9ce23d62192738deba207e11e` |
| `ffmpeg-dnxhr-hqx-yuv422p10le.mov` | 33,527 | `9909590b50eb57caa74c25e840c56c09acd416d61d7149592c1baef59cdb0add` |
| `ffmpeg-dnxhr-444-yuv444p10le.mov` | 58,103 | `ca2bd858c6da2e8b653c9cb85ce57ba32d05fdce306fe99fc0aa569182642361` |
| `ffmpeg-dnxhr-444-gbrp10le.mov` | 58,103 | `50666ae4b0281813d15c3140a487d8903e69f7af8bfafaf55cc8dd5f18e49e9c` |

License: same as this repository. The digests in `fixtures/sha256` are those of this decoder, reduced to 8 bits. It
reconstructs a coefficient at the middle of its interval as SMPTE ST 2019-1 states, where FFmpeg takes another point,
so FFmpeg differs in some samples. With the reconstruction point of FFmpeg, no sample differed by more than one.

## Material Exchange Format

Generated for this repository by FFmpeg 6.1.1, with `-fflags +bitexact -flags +bitexact` in each command. The
source of the last one is the stream of the H.264 fixtures:

```
ffmpeg -f lavfi -i testsrc2=s=96x64:r=25:d=0.4 -f lavfi -i sine=440:r=48000:d=0.4 -pix_fmt yuv422p \
  -c:v mpeg2video -g 5 -bf 2 -c:a pcm_s16le ffmpeg-mxf-mpeg2.mxf
ffmpeg -f lavfi -i testsrc2=s=128x96:r=25:d=0.12 -f lavfi -i sine=440:r=48000:d=0.12 -c:v prores_ks \
  -c:a pcm_s24le ffmpeg-mxf-prores.mxf
ffmpeg -f lavfi -i testsrc2=s=256x120:r=25:d=0.12 -pix_fmt yuv422p -c:v dnxhd -profile:v dnxhr_lb \
  -f mxf_opatom ffmpeg-mxf-opatom-dnxhr.mxf
ffmpeg -r 25 -i fate-slice2-field-aurora4.h264 -c copy -frames:v 4 -bsf:v setts=pts=N:dts=N:time_base=1/25 \
  ffmpeg-mxf-h264-field-slices.mxf
ffmpeg -f lavfi -i testsrc=size=64x48:rate=50:d=0.1 -f lavfi -i "aevalsrc=0.5*sin(440*2*PI*t):s=48000:d=0.2" \
  -f lavfi -i "aevalsrc=0.5*sin(880*2*PI*t):s=48000:d=0.2" -map 0 -map 1 -map 2 -c:v mpeg2video -g 5 -bf 0 \
  -pix_fmt yuv420p -c:a pcm_s24le ffmpeg-mxf-mono-pair.mxf
ffmpeg -f lavfi -i testsrc=size=64x48:rate=50:d=0.04 -f lavfi -i sine=440:r=48000:d=0.1 \
  -f lavfi -i sine=880:r=48000:d=0.1 -f lavfi -i sine=1320:r=48000:d=0.1 -map 0 -map 1 -map 2 -map 3 \
  -c:v mpeg2video -g 5 -bf 0 -pix_fmt yuv420p -c:a pcm_s16le ffmpeg-mxf-mono-three.mxf
```

A script made the `generated-` files from the metadata of `ffmpeg-mxf-mpeg2.mxf`. The first one keeps four of its
pictures, 4:3 now, states an area of 48 lines from line 16 on by the heights of a field, and has four tones in 8-channel AES3
elements of SMPTE ST 331. The second one holds the pictures of `generated-vc1-groups.mkv` under the labels of SMPTE
ST 2037. The third one, `generated-mxf-mpeg4.mxf`, holds twelve pictures of FFmpeg's `mpeg4` encoder (`testsrc2`, 96x64,
`-g 6 -bf 2 -q:v 4`) in two custom wrapped elements of SMPTE ST 381-2 clause 7.3. Their setup headers are a property of
the picture descriptor alone, and a tone of 8000 samples a second is in two elements as well. FFmpeg reads the same
pictures and samples from all of them. `generated-mxf-sound.mxf` has a tone of 440 Hz in the content packages of
`ffmpeg-mxf-mpeg2.mxf`, without its pictures and every set that describes them. `generated-mxf-h264-fields.mxf` has the
metadata of `ffmpeg-mxf-h264-field-slices.mxf`, and wraps each of the 100 fields of `fate-slice2-field-aurora4.h264` on
its own as SMPTE ST 381-3 clause 7.3 describes, with an index table that counts them. FFmpeg decodes the same pictures
from it and from the stream. The two `generated-mxf-wmv9` files hold the pictures of
`generated-wmv9-groups.mkv` in the picture descriptor and the essence elements of SMPTE ST 2037, one by frame and
one as a clip with an index table. FFmpeg 6.1.1 reads no such descriptor, so the digests are those of the Matroska file.

`generated-mxf-groups.mxf` and `generated-mxf-labels.mxf` are files of FFmpeg with the channel labels of SMPTE ST 377-4
added to their sound descriptors, and the tags of these in the primer packs. The first one has three MPEG-2 pictures and
eight tracks of one channel, tones of 250 to 2000 Hz, labeled L, C, R, Ls, Rs and LFE of one group in English, then R
and L of another one in French. The second one has two pictures and one track of six channels, tones
of 500, 750, 250, 1000, 1250 and 1500 Hz, labeled L, C, R, Ls, Rs and LFE in German. FFmpeg reads the same positions and languages from the first one.

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `ffmpeg-mxf-mpeg2.mxf` | 77,369 | `7b155dc9ae32641b89b0a34d1a54772f8975fa117e554dbf6b99d1e56ba63397` |
| `ffmpeg-mxf-prores.mxf` | 53,817 | `2759b2ddb4f19c9e112c054aef5adbe31280d8b1841815ffdd950d151c3c99e8` |
| `ffmpeg-mxf-opatom-dnxhr.mxf` | 31,801 | `1ef85f1277c0d6c2e870e5e6319ca4858038157d63dc23e5c92de1203e8897cd` |
| `ffmpeg-mxf-h264-field-slices.mxf` | 11,321 | `cbba6d93acba7cc3a15b7078b1841f0a2c4fdfe875d6d3c499c8c6f1eb016fe5` |
| `ffmpeg-mxf-mono-pair.mxf` | 46,137 | `bb817e0afad0cc9a5bd06c4cefe2a03d4a38a38ea101bad74030803ecbe31b33` |
| `ffmpeg-mxf-mono-three.mxf` | 25,145 | `d0701935c46cf0463222e74a74043d4cccb362f2317cc6e6dd6ebb7d69ed11c6` |
| `generated-mxf-d10.mxf` | 58,013 | `ad1b3feec93d00c8c2aaf6ae62695fa502b84830467e80a39580317e3351aefd` |
| `generated-mxf-groups.mxf` | 118,946 | `887c8f3cccaca3c892e00e2275085bac89b1eab679e05d5837d07a81663dfec7` |
| `generated-mxf-h264-fields.mxf` | 15,779 | `47f681849ad9af28152d107085193d5144d3d761515df6c6a30773bb9ba3b1b9` |
| `generated-mxf-labels.mxf` | 59,978 | `7b1fb3c6ddd53088086a09d8d5d8da47f2cb662782ee9055a9d3a6f2f16920bb` |
| `generated-mxf-mpeg4.mxf` | 29,699 | `018ec2c23764e0dd14e8702e3fd606faa388eb6a30730dd1e77a5c0752a7e471` |
| `generated-mxf-sound.mxf` | 50,516 | `1e582292e7ac036488a3733aec55c1a7561080ccb101d9d212ce3291c4e55304` |
| `generated-mxf-vc1.mxf` | 15,443 | `a440efbd8d7acac238da67920aa1fcc4e4e6dcd924188fe965273c2d7180258d` |
| `generated-mxf-wmv9-clip.mxf` | 8,127 | `1ecb5ba7355f20398a1b8c4a02be6ec569e4d38f73f2c1484308fdd6af319cb2` |
| `generated-mxf-wmv9.mxf` | 14,237 | `ff2fc8c82a5402b6f460282c526aeff0281432d026d4e775e8507afb26ab7994` |

License: same as this repository. FFmpeg decodes the MPEG-2 pictures of `fixtures/sha256`, which show the stated
area alone for the D-10 file. The digests of the two other files are those of the decoders of this module.

## VC-1 and Windows Media Video 9

FFmpeg has no encoder of this format. The `generated-` streams come from a random bitstream writer: it writes the
headers of SMPTE ST 421 with every tool on or off, then random bits, and keeps the pictures that are a valid whole.
Each file holds four pictures or fewer: intra, predicted, bidirectional and skipped ones. The digests in
`fixtures/sha256` are those of the pictures `ffmpeg -cpuflags 0 -flags bitexact` decodes. The writer leaves out what
FFmpeg 6.1.1 decodes against the standard: two quantizers with `DQUANT` 2, range reduction in predicted pictures,
`FASTUVMC` in bidirectional ones, the vectors that figure 68 pulls back, direct vectors that mix fields and frames,
predicted coefficients that section 8.1.3.9 limits to 12 bits, escape codes of a null level, and the
loop filter exceptions of the main profile.

The `groups` files hold a file three times, as three groups of pictures. FFmpeg 6.1.1 copied the `.mkv` file into the
other containers with `-fflags +bitexact -c copy`, and with these times for the first two:

```
-bsf:v "setts=time_base=1/1000:dts=N*40:pts=(N+if(eq(mod(N\,4)\,1)\,2\,if(mod(N\,4)\,-1\,0)))*40"
```

The `narrow`, `short` and `halved` files state pictures of half the width, half the height and both. Their coded
pictures are those of `generated-vc1-main-1.mkv` to `-3`, which FFmpeg shows at the coded size. A script then enlarged
its pictures as SMPTE ST 421 places the samples, figure 160.

The transport streams add 80 to `pts`; one of them holds `generated-vc1-fields-1.mkv`. The AVI
file takes `-r 25 -bsf:v "setts=time_base=1/25:ts=N"`.

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `generated-vc1-fields-1.mkv` | 825 | `1cb7583ad8424d0cbee6d4b84cb8e17d5cc6da97b4a2efa416f7e75f39033793` |
| `generated-vc1-fields-1.ts` | 2,068 | `c1988c09e1747f56980958c77a9b74b537270529055f0f359ab91fa85d5c035c` |
| `generated-vc1-fields-2.mkv` | 623 | `6d9a8dacbc491ef37eb763f5634d4b57d9fc856d11411ebc0e3c621c0a43f4b3` |
| `generated-vc1-fields-3.mkv` | 598 | `76fd7321f326905482e8293c09f70e6e30f8bc0c7f9953ac1c77603104de8b5d` |
| `generated-vc1-fields-4.mkv` | 733 | `895d621b59978ef66e29c80ab4eb5ff4ef8971a206f0b1d816dd813caf1a51a3` |
| `generated-vc1-frames-1.mkv` | 853 | `4a29023900c0e3fe82eef7e8d56bcd66b59ac290f81f31e81477e2ae03381ab2` |
| `generated-vc1-frames-2.mkv` | 859 | `f0ac1d26432b774fea0176c84afe9239c8e65ddde78a011ddf8c8123be39bd5c` |
| `generated-vc1-frames-3.mkv` | 804 | `a4747f516c009a8c4d7af25a5e294c852b9afd4e1e96d57f35550d7b99a60a69` |
| `generated-vc1-frames-4.mkv` | 974 | `3e4c13efa19207bf41637419af0ed5e4ba1c0ca7cc52739b33ef2f1401874fcf` |
| `generated-vc1-groups.mkv` | 2,526 | `164df89c5ff210a607ba6df0848bc0ccaac5d06d527af116fca31c89bd7daea3` |
| `generated-vc1-groups.mp4` | 3,308 | `08fc020cabdd8b3b8fc2823d1f3323f736ce7a47baa460cbe70bb5f6a2dfeb30` |
| `generated-vc1-groups.ts` | 5,076 | `af60043287e77c2922f74188ed19d371e31ff0cdf4b6f493f584d9fdf4adc568` |
| `generated-vc1-main-1.mkv` | 877 | `5be7b97a37ce4b7fa70049292e0d0880ab16c285d90b4538dcd71f443a48c3ef` |
| `generated-vc1-main-2.mkv` | 555 | `0393381668749c3c9baed23972834403af277c8c09e06f6273c62a9b12c3610c` |
| `generated-vc1-main-3.mkv` | 740 | `95c3e008388ff7911cf3e08c959393466af0596d3a036fb476055547cab119d7` |
| `generated-vc1-progressive-1.mkv` | 861 | `133163ae5c550740088cdfe198f8a925b59d46e27897c5e35ce38359d4d57148` |
| `generated-vc1-progressive-2.mkv` | 901 | `ceaaf354f0935dafd6fe8314cbcdc82183152daa0e8a1ccaab1eb698e250cf88` |
| `generated-vc1-progressive-3.mkv` | 956 | `8ea9c288b77ef0e42bee4bb88c8c10c2e469647edae2aebe510a5f8a42ff7b96` |
| `generated-vc1-progressive-4.mkv` | 703 | `33ba933e069ce823afb1859466ba037fb9ac4fbe84343c27c07971245fa596a2` |
| `generated-vc1-simple.mkv` | 305 | `1e71a85431d36c40c435133ae05e48bebe70785089ab2f913099451f5697034c` |
| `generated-wmv9-groups.avi` | 7,064 | `74a2593c9dac1a9e0dfd1bb01f55600551851bb98e39bd39dfc7f5505c87fe29` |
| `generated-wmv9-groups.mkv` | 1,299 | `17d4971ece09980e6f2cd51498ba959d1c21f8fda422ecfb6e9046f71cca83c8` |
| `generated-wmv9-halved.mkv` | 742 | `357d5d4018aac5254ef9962f2a93e4da6730b879218e0475c522b0b8e402478b` |
| `generated-wmv9-narrow.mkv` | 880 | `50c96f9eeae50f96e6a2a7e6398aef8c16193df94234135b8c8c198a2a8fd650` |
| `generated-wmv9-short.mkv` | 557 | `572f461deb88abaaea2be6888c4987545968df77827fb87b4e870e821313957f` |

License: same as this repository.

## Windows Media files

FFmpeg 6.1.1 made these with `-fflags +bitexact -flags +bitexact`, from the streams of the previous section:

```
ffmpeg -i generated-vc1-groups.mkv -f lavfi -i sine=440:r=44100:d=0.48 -map 0:v -map 1:a -c:v copy \
  -bsf:v "setts=time_base=1/1000:dts=N*40:pts=N*40" -c:a libmp3lame -b:a 64k generated-vc1-groups-mp3.wmv
ffmpeg -i generated-wmv9-groups.mkv -f lavfi -i sine=440:r=44100:d=0.48 -map 0:v -map 1:a -c:v copy \
  -bsf:v "setts=time_base=1/1000:dts=N*40:pts=N*40" -c:a wmav2 -b:a 48k generated-wmv9-groups-wma.wmv
ffmpeg -f lavfi -i testsrc2=s=64x48:r=25:d=0.08 -f lavfi -i sine=440:r=44100:d=0.1 -c:v wmv2 -c:a ac3 \
  -b:a 64k ffmpeg-wmv8-ac3.wmv
```

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `ffmpeg-wmv8-ac3.wmv` | 7,247 | `330953c7ff16ae8df2a4200e13693ff1e6b5e4831c505745bf31767692231ab4` |
| `generated-vc1-groups-mp3.wmv` | 10,593 | `205597d61ab7ccbf2337c3026a137fc2f5815f5912f475a700dd2cfa422871f6` |
| `generated-wmv9-groups-wma.wmv` | 7,416 | `77db7cb0be1f05548897d5d63cfd54a6a1dcf6f800a274a49a63e3138760a10d` |

License: same as this repository.

## Sound that a container carries alone

Generated for this repository with FFmpeg 6.1.1. The ALAC files hold 9,000 stereo frames of sines at 440 Hz, and at
660 and 5,000 Hz, whose samples are in the `.pcm` file. The transport stream holds `eac3-7.1-48000.eac3` of std/audio.

```
ffmpeg -f lavfi -i "aevalsrc=0.3*sin(2*PI*440*t)|0.2*sin(2*PI*660*t)+0.1*sin(2*PI*5000*t):s=48000" \
  -af atrim=end_sample=9000 -c:a pcm_s16le -bitexact -f s16le audio-only-alac.pcm
ffmpeg -f s16le -ar 48000 -ac 2 -i audio-only-alac.pcm -c:a alac -bitexact audio-only-alac.m4a
ffmpeg -f s16le -ar 48000 -ac 2 -i audio-only-alac.pcm -c:a alac -bitexact audio-only-alac.mov
ffmpeg -i eac3-7.1-48000.eac3 -c copy -bitexact -f mpegts ffmpeg-ts-eac3-7.1.ts
```

- `audio-only-alac.m4a`: 14,784 bytes, SHA-256
  `09a7873e3fced4548e7f79e8483c9af8c980eaea74e4ae0e6d3b19aa6a07e4c5`.
- `audio-only-alac.mov`: 14,827 bytes, SHA-256
  `c0ea199608bb510daa960344a848c08d26c9c177ecffb35926201d01e46ff011`.
- `audio-only-alac-v2.mov`: the `.mov` file with its sound description rewritten in version 2 and its configuration alone in the
  `wave` box, as Apple encoders write them, 14,847 bytes, SHA-256
  `08c84110c358b7d40d5d005f56e84d903926274684ed845f37c21996e2b63647`.
- `audio-only-alac.pcm`: 36,000 bytes, SHA-256
  `e8bd1fd0243f4c60e04233bb253f44bce1d297ba7ebbdcad7895b9f9c46814c5`.
- `ffmpeg-ts-eac3-7.1.ts`: 7,896 bytes, SHA-256
  `dc1347b1192f0a52d7b257fb8445e4f70098c0b8a002d06c5744a896adb87731`.
- License: same as this repository.

The other transport stream holds `dts-hd-stereo-192000.dts` of std/audio, whose `.pcm` file is a copy of the one there.

```
ffmpeg -f dts -i dts-hd-stereo-192000.dts -c copy -bitexact ffmpeg-ts-dts-hd-stereo-192000.ts
```

- `ffmpeg-ts-dts-hd-stereo-192000.ts`: SHA-256
  `222da8616799356e83f2e1842072c896c3e95c31181ccaa2683224cac7aed233`.
- `dts-hd-stereo-192000.pcm`: SHA-256
  `7882cdf9ef7301457a5bcd797d02b4d1fe99ee78f4ce3b42add1e2bc3e62b4bc`.
- License: same as this repository.

## High dynamic range pictures

FFmpeg 6.1.1, with libx265, libx264, SVT-AV1 1.7.0 and libvpx, made five pictures of 70x66 in each stream. Every group has three.

```sh
source="nullsrc=s=70x66:r=25,format=yuv420p10le,geq=lum='64+mod(X*13+Y*3+N*29,877)'\
:cb='512+mod(X*7+N*11,300)-150':cr='512+mod(Y*9+N*5,300)-150'"
display='G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50)'
color='-pix_fmt yuv420p10le -color_primaries bt2020 -colorspace bt2020nc -color_range tv'
make() { ffmpeg -f lavfi -i "$source" -frames:v 5 -threads 1 $color "$@"; }
make -color_trc smpte2084 -c:v libx265 -preset fast -tag:v hvc1 -x265-params "pools=none:frame-threads=1:wpp=0:\
bframes=2:b-adapt=0:keyint=3:min-keyint=3:open-gop=0:scenecut=0:qp=12:info=0:log-level=error:hdr10=1:\
repeat-headers=1:chromaloc=2:master-display=$display:max-cll=1000,400" ffmpeg-hevc-pq.mp4
make -color_trc smpte2084 -c:v libx264 -preset fast -x264-params "keyint=3:min-keyint=3:scenecut=0:bframes=2:\
b-adapt=0:qp=12:chromaloc=2:mastering-display=$display:cll=1000,400" ffmpeg-h264-pq.mp4
make -color_trc smpte2084 -c:v libsvtav1 -preset 8 -g 3 -crf 10 -svtav1-params "lp=1:mastering-display=\
G(0.265,0.690)B(0.150,0.060)R(0.680,0.320)WP(0.3127,0.3290)L(1000,0.005):content-light=1000,400:\
chroma-sample-position=topleft" ffmpeg-av1-pq.mp4
make -color_trc arib-std-b67 -c:v libvpx-vp9 -profile:v 2 -g 3 -crf 12 -b:v 0 vp9-hlg.webm
ffmpeg -i ffmpeg-hevc-pq.mp4 -c copy ffmpeg-hevc-pq.mkv
ffmpeg -i ffmpeg-hevc-pq.mp4 -c copy -bsf:v hevc_mp4toannexb ffmpeg-hevc-pq.hevc
ffmpeg -i ffmpeg-hevc-pq.mp4 -c copy -bsf:v hevc_mp4toannexb ffmpeg-hevc-pq.ts
ffmpeg -i ffmpeg-av1-pq.mp4 -frames:v 1 -c copy -f avif ffmpeg-av1-pq.avif
ffmpeg -i edited-vp9-hlg.webm -c copy -strict unofficial ffmpeg-vp9-hlg.mp4
```

`edited-vp9-hlg.webm` is `vp9-hlg.webm` with the same display and light levels added to its Colour element, and without
its index. FFmpeg reads them back, and writes them as `mdcv` and `clli` boxes in the MP4 file.
`edited-hevc-main12-hlg.hevc` holds the parameter sets and the picture of `edited-hevc-main12-hlg.heic`, with start codes.

| File | Bytes | SHA-256 |
| --- | --- | --- |
| `ffmpeg-av1-pq.avif` | 927 | `b34ca35b49e8ebbda2e4065ab2e12db8521c2ce9f4d5ba35fe22b9323cb40636` |
| `edited-hevc-main12-hlg.hevc` | 523 | `f5dd08dc628ee31154a33ed41e2409154512badd1988f8f41a607f467765831f` |
| `ffmpeg-hevc-pq.hevc` | 2,592 | `248df4ecb8d4ab23292e04d6697bc030b8cf93faa1f375b1a697e7c9cde3a4b9` |
| `ffmpeg-hevc-pq.mkv` | 3,289 | `2cff2437c54b678735fe9c2541f51b6bef28bad5c5416988e6cc5ae415fa721f` |
| `ffmpeg-av1-pq.mp4` | 2,605 | `0cd30be9d905e95c13f41c05c40f1a69a8e5f08d493d47b1ae205d2eb2334b3d` |
| `ffmpeg-h264-pq.mp4` | 5,404 | `165f4138de9820e8a7fe54add2e1adcdb69e1b1dfde32a75bc7c1cd4782b453e` |
| `ffmpeg-hevc-pq.mp4` | 3,408 | `5133151daa8cfd3f3c15710ce8e9b655c64a4571e9c11dc8539a3173ab5f0297` |
| `ffmpeg-vp9-hlg.mp4` | 2,243 | `cc2fa514969cf8089ff5536d867e06278318553b295049142f9645defe48d721` |
| `ffmpeg-hevc-pq.ts` | 4,136 | `90dd923d111dd00aebb0858ebc85e208a4948cd5a9b84b6f2295044ce3ada28a` |
| `edited-vp9-hlg.webm` | 1,858 | `5c669785e36168fa225939488c8ce3a4a91afe97ca4ebbdc92e2bb7ad7c705b1` |

License: same as this repository.
