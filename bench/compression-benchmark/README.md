# Compression benchmark

This Swag CLI measures Snappy, LZ4 blocks and frames, Zlib, every Zstandard compression level,
and their allocating and caller-buffer decoders without adding any native codec to Swag. Native
implementations used for comparison are external benchmark references only.

Build it from the repository root with the compiler from the active Swag checkout:

```sh
bench=/absolute/path/outside/the/checkout
tools/compiler/swc/.output/release/swc build --module bench/compression-benchmark --build-cfg release \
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
`run.py` measures every preset on the twelve files of the Silesia corpus, which it downloads once from a
pinned commit, and checks each decoded file against its input. It prints the table of
[reports/results.md](reports/results.md):

```sh
python3 bench/compression-benchmark/run.py --exe "$bench/bin/compression-benchmark" \
  --work-dir "$bench/data" --cpu 2
```

Check output bytes outside the timed run when you compare with another library. Such a library is an
external reference only, not a dependency of Swag.
