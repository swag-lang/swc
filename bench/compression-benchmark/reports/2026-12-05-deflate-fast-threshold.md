# Deflate fast-mode threshold probe

Produced by [`bench/compression-benchmark`](../README.md).

Date: 2026-12-05. This probe compared the current 2 KiB activation threshold with a 512-byte
candidate for `CompressionStrategy.FastMatches`. Encoded streams were decoded by the system
zlib implementation only to verify bytes; it was not used by Swag.

The seven-trial, interleaved probe covered deterministic random data and periods of 3 and 128
bytes at 512 B, 1, 2, 4, 8, and 16 KiB. Lowering the threshold did not produce a consistent
throughput gain. It was slower on 512-byte inputs (-5.5% random, -42.7% period 3, -24.3% period
128), and on 1 KiB periodic inputs (-24.8% period 3, -13.2% period 128). It also made those
periodic blocks larger by 2–5 bytes. From 2 KiB upward, throughput was essentially unchanged,
with small input-dependent fluctuations.

No source change was made; the existing 2 KiB threshold remains the better boundary for this
probe. These synthetic cases are a targeted threshold check, not a general corpus comparison.
