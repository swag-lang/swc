# Snappy Fastest throughput

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-06. The Swag `Snappy.compressFastest` preset now uses a more sparse match search.
The raw block format and decoder are unchanged. This optional preset prioritizes encoding
throughput and can produce substantially larger blocks.

## Silesia comparison

The 12 Silesia files total 210,806,959 input bytes. Swag Release and libsnappy used five
interleaved timing trials per file, with three encodes per trial. Every packed block was decoded
by Swag and matched its source. Rates aggregate median per-file time.

| Encoder | Packed ratio | Encode MiB/s |
| --- | ---: | ---: |
| Swag `Snappy.compressFast` | 48.40% | 530.5 |
| Swag `Snappy.compressFastest` | 66.31% | 1,031.5 |
| libsnappy | 47.93% | 732.2 |

`compressFastest` is 40.9% faster than libsnappy on this corpus, at a cost of 18.38 percentage
points in packed ratio. Compared with Swag `compressFast`, it nearly doubles encoding throughput
and increases the packed ratio by 17.91 points. Choose it when throughput matters more than block
size.

The three encoders produced 36 verified blocks. libsnappy is only a comparison reference; Swag's
encoder and decoder remain implemented in Swag.
