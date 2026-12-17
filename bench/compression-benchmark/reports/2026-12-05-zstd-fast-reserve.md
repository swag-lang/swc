# Zstandard Fast raw-block reservation

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. The change is in Swag `Zstd.compress(.Fast)`: when sampled words indicate
that match search will be skipped, the encoder reserves the input size plus a safe upper bound
for the frame and block headers before writing. Other levels and the normal match-search path are
unchanged. The change does not alter frame bytes or add an external codec dependency.

## Measurements

The before/after builds encoded the same frames byte-for-byte. The updated Swag decoder decoded
all measured frames back to their inputs.

| Corpus | Before | Reserved | Change | Packed ratio |
| --- | ---: | ---: | ---: | ---: |
| Silesia, weighted over 12 files | 399.9 MiB/s | 406.1 MiB/s | +1.6% | 46.94% unchanged |
| Canterbury, weighted over 44 files | 217.2 MiB/s | 217.2 MiB/s | no measurable change | 52.61% unchanged |

Silesia used seven interleaved trials with at least three 64 MiB input batches per file.
Canterbury used five interleaved trials with about 2 MiB per file (at least one encode). On
Silesia `x-ray`, the high-entropy file, throughput rose from 4,119 to 9,102 MiB/s; `webster` rose
from 260 to 278 MiB/s. Files that use match search stayed within measurement noise.

Seven interleaved trials on repeated in-memory random inputs showed the allocation effect more
clearly:

| Input | Before | Reserved | Change | Encoded bytes |
| --- | ---: | ---: | ---: | ---: |
| 4 KiB | 5,833 MiB/s | 7,068 MiB/s | +21.2% | 4,110 |
| 64 KiB | 11,895 MiB/s | 14,407 MiB/s | +21.1% | 65,550 |
| 1 MiB | 11,170 MiB/s | 13,476 MiB/s | +20.6% | 1,048,614 |
| 16 MiB | 3,648 MiB/s | 7,369 MiB/s | +102.0% | 16,777,614 |

The large synthetic gain reflects repeated growth of nearly raw frames in this case. It does not
predict throughput on compressible data; the corpus measurements above show the practical range.

## Validation

`compress/zstd/frame.swg` passed 21/21 focused tests. Frame bytes matched before and after the change,
and Swag decoded the generated frames on the synthetic, Silesia, and Canterbury inputs. The API
doc audit found no broken anchors or internal references.
