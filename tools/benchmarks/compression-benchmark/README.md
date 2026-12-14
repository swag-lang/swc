# Compression benchmark

This Swag CLI measures Snappy, LZ4 blocks and frames, Zlib, every Zstandard compression level,
and their allocating and caller-buffer decoders without adding any native codec to Swag. Native
implementations used for comparison are external benchmark references only.

Build it from the repository root with the compiler from the active Swag checkout:

```sh
bench=/absolute/path/outside/the/checkout
SWAG_PATH="$PWD/bin" /path/to/swc build --module tools/benchmarks/compression-benchmark --build-cfg release \
  --out-dir "$bench/bin" --work-dir "$bench/work"
```

The executable accepts an operation, preset, input file, output file, decoded size, and iteration
count. It prints elapsed nanoseconds and writes the final encoded or decoded bytes to the output
file. Use `decode` for a caller-provided output buffer and `decode-owned` for allocating APIs:

```sh
"$bench/bin/compression-benchmark" encode snappy-fastest input.bin packed.bin 0 100
"$bench/bin/compression-benchmark" decode snappy-fastest packed.bin decoded.bin 1048576 100
"$bench/bin/compression-benchmark" decode-owned lz4-fast packed.lz4 decoded.bin 1048576 100
"$bench/bin/compression-benchmark" encode lz4-frame input.bin packed.lz4f 0 100
"$bench/bin/compression-benchmark" decode-owned lz4-frame packed.lz4f decoded.bin 1048576 100
"$bench/bin/compression-benchmark" encode lz4-fastest input.bin packed.lz4 0 100
"$bench/bin/compression-benchmark" decode-owned lz4-fastest packed.lz4 decoded.bin 1048576 100
"$bench/bin/compression-benchmark" decode-owned zstd-fast packed.zst decoded.bin 1048576 100
"$bench/bin/compression-benchmark" encode zstd-fast input.bin packed.zst 0 100
"$bench/bin/compression-benchmark" encode zstd-balanced input.bin packed.zst 0 100
"$bench/bin/compression-benchmark" encode zstd-compact input.bin packed.zst 0 100
"$bench/bin/compression-benchmark" encode zstd-best input.bin packed.zst 0 100
"$bench/bin/compression-benchmark" decode zstd-fast packed.zst decoded.bin 1048576 100
"$bench/bin/compression-benchmark" encode zlib input.bin packed.zlib 0 100
"$bench/bin/compression-benchmark" decode zlib packed.zlib decoded.bin 1048576 100
"$bench/bin/compression-benchmark" decode-owned zlib packed.zlib decoded.bin 1048576 100
"$bench/bin/compression-benchmark" encode zlib-fixed input.bin packed-fixed.zlib 0 100
"$bench/bin/compression-benchmark" encode zlib-store input.bin packed-store.zlib 0 1
```

The `encode` size argument is ignored. The decode size must be the exact decoded byte count.
Check output bytes outside the timed run when comparing implementations. Swag-only results are in
the [Snappy Fastest](../../../docs/reports/compression/2026-12-05-snappy-fastest.md), [LZ4 preset](../../../docs/reports/compression/2026-12-05-lz4-presets.md),
[LZ4 Fastest](../../../docs/reports/compression/2026-12-06-lz4-fastest.md), and [Snappy throughput](../../../docs/reports/compression/2026-12-06-snappy-fastest.md)
reports. External libraries appear only as comparison references in the [LZ4 decode](../../../docs/reports/compression/2026-12-05-lz4-decode-comparison.md),
[LZ4 compression reference](../../../docs/reports/compression/2026-12-05-lz4-native-compression.md),
[Zstandard Fast decode](../../../docs/reports/compression/2026-12-05-zstd-fast-decode-comparison.md),
[Zstandard levels](../../../docs/reports/compression/2026-12-05-zstd-levels.md),
[Zstandard compression reference](../../../docs/reports/compression/2026-12-05-zstd-native-compression.md), [Zlib decode](../../../docs/reports/compression/2026-12-05-zlib-decode-comparison.md), and
[Zstandard owned-output reserve](../../../docs/reports/compression/2026-12-05-zstd-owned-decode-reserve.md) reports; they are not Swag dependencies.
Recent Swag-only algorithm optimizations are measured in the [Zstandard sequence fast paths](../../../docs/reports/compression/2026-12-06-zstd-sequence-fast-paths.md) report.
The [Zstandard FSE sequence lookahead](../../../docs/reports/compression/2026-12-06-zstd-fse-lookahead.md) report measures overlapping FSE table lookups with sequence output copies.
The shared [hybrid SIMD match-length scan](../../../docs/reports/compression/2026-12-06-lzmatch-hybrid.md) is measured across LZ4, Snappy, and Zstandard.
The [LZ4 Frame owned-output reserve](../../../docs/reports/compression/2026-12-06-lz4frame-owned-reserve.md) report measures the bounded preallocation path.
The [Snappy literal direct write](../../../docs/reports/compression/2026-12-06-snappy-literal-direct-write.md) report measures reduced per-literal append overhead.
The [compression optimization campaign](../../../docs/reports/compression/2026-12-06-compression-optimization-campaign.md) report records the retained Zstandard gain and rejected probes.
