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
