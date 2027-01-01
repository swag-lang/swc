# BC4 and BC5 CPU encoding on Windows

Intel Core i7-13700H, native Release. Run
`python bench/bc45-benchmark/run.py --large` twice at fc42b24184
(reference) and b27c276435 (SIMD). The host encodes the Avocado maps
from memory to owned blocks. At 4096 the source repeats twice on each
axis. XYZ encodes BC5 and a separate BC4 plane for the blue channel.

Each timing cell gives two p50 times in microseconds, each
over twenty calls after one separate first call. The reduction uses
the mean of the two medians at each revision. Positive values mean
less time. The timings include any conversion inside the encoder.

| Side | Source | Output | Reference | SIMD | Time reduction |
| ---: | --- | --- | ---: | ---: | ---: |
| 4096 | RGBA8 | BC4 | 2758 / 2738 | 1919 / 1816 | 32.0% |
| 4096 | RGBA8 | BC5 | 4154 / 3977 | 2956 / 2887 | 28.1% |
| 4096 | RGB8 | BC4 | 4860 / 4790 | 1848 / 1703 | 63.2% |
| 4096 | RGB8 | BC5 | 6413 / 6278 | 3082 / 2875 | 53.1% |
| 2048 | RGBA8 | BC4 | 679 / 650 | 490 / 443 | 29.8% |
| 2048 | RGBA8 | BC5 | 1009 / 993 | 668 / 711 | 31.1% |
| 2048 | RGB8 | BC4 | 974 / 909 | 447 / 400 | 55.0% |
| 2048 | RGB8 | BC5 | 1302 / 1282 | 746 / 722 | 43.2% |
| 2048 | Gray8 | BC4 | 6063 / 5896 | 442 / 394 | 93.0% |
| 2048 | RGBA8 | XYZ | 1182 / 1138 | 928 / 839 | 23.8% |

Both revisions ran in the same Windows session on an otherwise idle
machine. All 28 output hashes matched across revisions, including the
smaller sizes. Every timed call also matched the first result byte for
byte within its run.

RGBA8 already went directly to the block encoder. The new path ranks
sixteen samples together and packs their selectors with two multiply-add
stages. When the reserved palette can improve the fit, it still compares
both squared errors. RGB8 and Gray8 additionally avoid converting the
whole image to RGBA8. The 14.3x Gray8 speedup includes this saving.

These results cover one CPU and two source maps. They measure encoding
only. They do not measure texture loading, mip generation or disk writes.

## Direct RGBA8 loads and SIMD palette search

This second Windows session uses the previous SIMD encoder as its
reference (bf529008d8). The same i7-13700H ran the same --large command
twice per revision. Compare within this series because the host and
CPU clocks can vary between sessions.

A (59ea0f4a32) loads four rows directly into SIMD registers for runs of
complete RGBA8 blocks. Red, green and optional blue share the loads.
Runs crossing row boundaries or partial edges keep the general loader.
Both paths use the same packed channel bytes for the reserved palette.

B (11d73b4771) adds a three-step binary search across the seven ordered
thresholds for wide spans. It also skips clearing the output before
writing every block. These two changes were measured together.

The cells show two p50 times in microseconds. The final column compares
the mean of B's two medians with the mean of the reference medians.

| Side | Source | Output | Reference | A | B | Time reduction |
| ---: | --- | --- | ---: | ---: | ---: | ---: |
| 4096 | RGBA8 | BC4 | 1917 / 1971 | 1703 / 1762 | 1360 / 1375 | 29.7% |
| 4096 | RGBA8 | BC5 | 3005 / 3073 | 2594 / 2678 | 1693 / 1703 | 44.1% |
| 4096 | RGB8 | BC4 | 1729 / 1868 | 1667 / 1801 | 1316 / 1318 | 26.8% |
| 4096 | RGB8 | BC5 | 2999 / 3255 | 2842 / 3072 | 2065 / 1994 | 35.1% |
| 2048 | RGBA8 | BC4 | 507 / 570 | 315 / 343 | 232 / 218 | 58.2% |
| 2048 | RGBA8 | BC5 | 774 / 759 | 587 / 576 | 427 / 336 | 50.2% |
| 2048 | RGB8 | BC4 | 442 / 462 | 450 / 441 | 345 / 341 | 24.1% |
| 2048 | RGB8 | BC5 | 732 / 773 | 721 / 722 | 568 / 515 | 28.0% |
| 2048 | Gray8 | BC4 | 451 / 461 | 433 / 436 | 326 / 314 | 29.8% |
| 2048 | RGBA8 | XYZ | 902 / 912 | 730 / 734 | 564 / 532 | 39.6% |

Both A and B matched all 28 reference hashes. B was faster than A in
both runs of every case listed. The 2048 RGBA8 BC5 samples varied
from 336 to 427 microseconds, so the percentage is an estimate.
The separate Linux sweep also matched RGB8 and RGBA8 outputs for
both formats at all nine sizes from 2048 through 4096.

## SIMD scoring of the reserved palette

The reference in this series is 402648d62a on the same Windows
i7-13700H. Each timing cell shows two p50 values in microseconds from
separate runs. Lower is better. Use comparisons within this series.

- C (65ef7aada4) loaded adjacent RGBA8 blocks into the two halves of
  a 256-bit register. It slowed BC5 at 2048 and was discarded.
- D (2345c1aefe) restored the single-block loader and replaced the
  scalar score tables with SIMD selection and squared-error sums.
- E (eaff65dff8) separates the comparison of the two palettes from
  the common path and inlines selector lookup and packing.

### Avocado maps

The --large benchmark uses the original maps at 2048 and repeats
them at 4096. The last column compares E against the reference using
the mean of each pair of medians. Negative reductions indicate a slowdown.

| Side | Source | Output | Reference | C | D | E | Time reduction |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: |
| 4096 | RGBA8 | BC4 | 1302 / 1390 | 1364 / 1343 | 1334 / 1376 | 1339 / 1384 | -1.2% |
| 4096 | RGBA8 | BC5 | 1757 / 1672 | 1721 / 1713 | 1728 / 1729 | 1726 / 1723 | -0.6% |
| 4096 | RGB8 | BC4 | 1383 / 1355 | 1334 / 1334 | 1338 / 1432 | 1307 / 1330 | 3.7% |
| 4096 | RGB8 | BC5 | 2025 / 2141 | 2096 / 2034 | 2052 / 2111 | 1972 / 2025 | 4.1% |
| 2048 | RGBA8 | BC4 | 237 / 222 | 251 / 229 | 245 / 245 | 222 / 254 | -3.7% |
| 2048 | RGBA8 | BC5 | 383 / 376 | 452 / 441 | 402 / 439 | 315 / 393 | 6.7% |
| 2048 | RGB8 | BC4 | 368 / 348 | 370 / 362 | 415 / 365 | 348 / 373 | -0.7% |
| 2048 | RGB8 | BC5 | 586 / 559 | 563 / 583 | 568 / 563 | 552 / 566 | 2.4% |
| 2048 | Gray8 | BC4 | 333 / 324 | 323 / 342 | 349 / 332 | 339 / 343 | -3.8% |
| 2048 | RGBA8 | XYZ | 543 / 551 | 664 / 651 | 543 / 585 | 524 / 548 | 2.0% |

### Blocks containing both extremes

The --extremes benchmark from 61813521a1 injects 0 and 255 into two
texels per channel in every block before encoding. The reserved palette
can represent these exactly. This synthetic input deliberately exercises
the second fit more often than the original images. The reference
uses the same benchmark with the earlier encoder.

| Side | RGBA8 output | Reference | D | E | Time reduction |
| ---: | --- | ---: | ---: | ---: | ---: |
| 4096 | BC4 | 3840 / 3603 | 2277 / 2223 | 2323 / 2328 | 37.5% |
| 4096 | BC5 | 6987 / 6842 | 4476 / 4300 | 4436 / 4348 | 36.5% |
| 2048 | BC4 | 982 / 939 | 612 / 575 | 613 / 585 | 37.6% |
| 2048 | BC5 | 1807 / 1711 | 1155 / 1132 | 1140 / 1133 | 35.4% |

E reduced encoding time by 35 to 38% on the synthetic inputs. On the
original maps, the 4096 RGBA8 timings stayed within 1.2% of the
reference. At 2048 the BC5 medians varied from 315 to 393 microseconds.
Two runs do not establish a general speedup on those maps.

All 28 original hashes matched the reference for C, D and E. All four
synthetic hashes matched for D and E. E was retained for its improvement
on blocks with extremes and its elimination of the runtime score tables.
