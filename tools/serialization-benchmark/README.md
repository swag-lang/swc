# Serialization benchmarks

This suite compares TagBin v1 and v2 with external formats on shared fixtures. It separates
compiled native protocol paths from Python binding paths and labels the amount of work performed
by each decoder. The fixtures and runner are checked in; generated dependencies, binaries, and run
logs live outside the checkout.

## Static typed corpus

`static.corpus.json` and `static.expected.json` define 500 rows with signed IDs, names, active
flags, 24 signed scores, and 48 payload bytes per row. The TagBin and native competitor schemas
represent those same values. Protobuf and FlatBuffers schemas are out of band; TagBin v2 includes
its root type ID, schema version, stable field IDs, length framing, and CRC-32C in each document.

### Current Release measurements

Measurements below are the median of five independent process medians. Each process used seven
rounds of 80 operations, was pinned to CPU 2, and ran on the same host snapshot. Ranges show the
minimum and maximum of those five process medians. TagBin rows use the same compiled Swag runner
and corpus; native rows use generated C++ code, `-O3 -DNDEBUG -march=native`,
Protobuf 36.2, and FlatBuffers 25.12.19.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin v1 typed | 115,666 | 279 µs (277–285) | 751 µs (721–775) |
| TagBin2 typed API, end to end | 76,759 | 277 µs (269–288) | 487 µs (481–504) |
| TagBin2 direct Encoder/Decoder | 76,759 | 268 µs (264–278) | 480 µs (468–500) |
| TagBin2 generic `Value` tree, built outside timing | 76,759 | 843 µs (836–883) | 4,677 µs (4,335–5,298) |
| Swag JSON typed | 186,158 | 651 µs (649–665) | 2,250 µs (2,188–2,315) |
| Protobuf generated message, parse only | 60,554 | 42.093 µs (41.720–43.310) | 125.100 µs (118.516–130.407) |
| Protobuf parse + full field traversal/hash | 60,554 | same encoder as parse-only | 283.002 µs (279.953–288.919) |
| FlatBuffers trusted direct table traversal/hash | 102,072 | 29.950 µs (29.429–30.729) | 153.046 µs (151.982–153.647) |
| FlatBuffers trusted generated `UnPack` + traversal/hash | 102,072 | same FlatBuffers builder | 221.997 µs (220.683–224.694) |
| FlatBuffers verified direct table traversal/hash | 102,072 | same FlatBuffers builder | 160.183 µs (159.502–161.165) |
| FlatBuffers verified generated `UnPack` + traversal/hash | 102,072 | same FlatBuffers builder | 228.832 µs (226.785–231.142) |
| FlatBuffers verified generated `UnPack` only | 102,072 | same FlatBuffers builder | 67.541 µs (66.386–68.376) |

The trusted FlatBuffers rows operate on a buffer whose verifier ran before timing; their timed
decoders do not rerun verification. The verified rows run the verifier on every timed decode.
Direct-table profiles use a zero-copy view. `UnPack` profiles materialize owned objects; the
`UnPack only` profile does not hash/traverse fields after materialization, aligning its work with
TagBin2 typed decode and Protobuf parse-only. The `+ traversal/hash` rows do extra work and should
not be used for decode-only ratios. TagBin2 validates CRC-32C on decode and includes it on encode;
the external formats do not add an equivalent document checksum in this harness.

The native encode numbers are these concrete API paths, not protocol-only costs. Protobuf
`SerializeToString` serializes a prebuilt generated message. The FlatBuffers builder traverses that
protobuf source message and constructs strings, vectors, and tables on each encode. Rich Protobuf
also serializes a prebuilt `Corpus`, while the FlexBuffers builder recursively converts the
generic protobuf `Value` tree on each encode. Treat those conversion costs as part of the measured
integration path. The two static Protobuf decode profiles share one encoder; all FlatBuffers
decode profiles share one builder encoder, so their encode values are not distinct format paths.

The current five-process sample uses the latest synchronized compiler and includes the direct
`s32` packed-array path, bounded slice varint decode with one- and two-byte fast paths, direct 1-
and 2-byte scalar varint encoding, owned buffer transfer, per-instance schema plan caches, and
streaming field reads for records without custom serialization. Against the pre-change
five-process baseline, typed TagBin2 moved from 315/561 µs to
277/487 µs for encode/decode (about 12.1% and 13.2% faster); the direct API moved from 314/558 µs
to 268/480 µs (about 14.6% and 14.0% faster). TagBin2 typed encoding is still about 9.2 times
slower than the shared FlatBuffers builder encode measurement (277/29.950 µs); `UnPack` names a
decode profile, not a separate encoder. Against Protobuf's shared static encoder measurement
(42.093 µs), typed TagBin2
encoding is about 6.6 times slower. On decode-only work, typed TagBin2 is about 3.9 times slower
than Protobuf parse-only (487/125.100 µs) and 7.2 times slower than FlatBuffers verify + `UnPack`
without traversal (487/67.541 µs). The hash/traversal rows include additional work and are listed
separately. TagBin2 uses 24.8% fewer bytes than FlatBuffers here, but 26.8% more than Protobuf.
These ratios compare the measured integration paths described above; they do not isolate
protocol-only costs.
These are measurements of this corpus and implementation, not a claim that TagBin2 is faster than
those libraries.

This static corpus does not benchmark schema evolution or unknown-field relay. Its Protobuf and
FlatBuffers documents also omit the TagBin2 root type ID, schema version, and checksum envelope;
the table compares the concrete encoding paths above, not equal envelope features. FlatBuffers'
verifier checks buffer structure but does not add a document checksum.

Build the Swag runner from a scratch copy of its module, then run the native executable with both
fixtures. `SWAG_PATH` points it at this checkout's standard modules:

```sh
bench=$(mktemp -d /workspace/scratch/tagbin-benchmark.XXXXXX)
cp -a tools/serialization-benchmark/modules/tagbin "$bench/tagbin"
env SWAG_PATH="$PWD/bin" swc build --module "$bench/tagbin" --build-cfg release \
  --out-dir "$bench/out" --work-dir "$bench/work"
taskset -c 2 "$bench/out/tagbin" \
  "$PWD/tools/serialization-benchmark/static.corpus.json" \
  "$PWD/tools/serialization-benchmark/corpus.tagbin2.bin"
```

Run the executable five times and record the median from each process for the table above. The
runner validates round trips and byte parity before timing; the generic `Value` corpus is built
outside its encode/decode timing loops.

### Rich any-value corpus

`corpus.json` and `corpus.expected.json` contain the same 500 rows plus string maps, opaque byte
payloads, and nested unknown values. `corpus.tagbin2.bin` is generated by
`generate_tagbin2_rich_fixture.py` from that canonical input and checked against the independent
Python reference implementation.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin2 generic `Value` tree | 154,226 | 2,161 µs (2,035–2,314) | 14,247 µs (14,057–15,800) |
| Protobuf typed rows + `Struct`, exact envelope, parse only | 148,516 | 200.615 µs (199.142–207.696) | 737.775 µs (731.599–768.237) |
| FlexBuffers generic tree traversal | 188,622 | 1,559.257 µs (1,547.804–1,576.887) | 152.965 µs (152.694–155.949) |

The rich Protobuf model includes the root `format`, `version`, and `rows` envelope, maps opaque
bytes to native bytes, and retains `unknown` as `google.protobuf.Struct`. Its timed decode parses
the generated message but does not walk every field; full equality is checked before timing.
FlexBuffers traverses and hashes a generic tree without a schema. Its decode path is a direct
view, while TagBin2 builds an owned generic `Value` graph, so their decode timings do different
work. The FlexBuffers encode timing also includes converting the protobuf `Value` tree, including
base64 byte decoding and key sorting. TagBin2's generic tree is already built before timing. These
are integration profiles with different conversion work, not an apples-to-apples builder-only
comparison. TagBin2 is smaller than FlexBuffers on this fixture, but its generic-value decode
remains substantially slower.

## Reproduce the compiled native runs

The build script verifies SHA-256 for the official Protobuf 36.2, Abseil 20250512.1, and
FlatBuffers 25.12.19 source archives, then builds the required libraries and code generators in
`/workspace/scratch` (override with `SCRATCH`). The source tags are available at the
[Protobuf releases](https://github.com/protocolbuffers/protobuf/releases) and
[FlatBuffers releases](https://github.com/google/flatbuffers/releases).

```sh
tools/serialization-benchmark/native/build_deps.sh
taskset -c 2 tools/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/serialization-benchmark/native/run_native.sh 7 80
```

The harness generates bindings from `benchmark.proto` and `static.fbs`, verifies round trips
before timing, and prints encoded bytes and median time per operation. It reports Protobuf
parse-only and parse + traversal separately, and FlatBuffers direct-table and `UnPack` paths
separately. For comparisons, retain the corpus, compiler/library versions, CPU pin, rounds, and
decode work label with the result.

## Python runners

Python 3.10 or later is required. Install the pinned dependencies and run:

```sh
python3 -m venv .venv
. .venv/bin/activate
python3 -m pip install -r tools/serialization-benchmark/requirements.txt
python3 tools/serialization-benchmark/bench.py
python3 tools/serialization-benchmark/bench_static.py
```

The Python runners measure binding and conversion overhead as well as each format. They are
useful for fixture coverage and encoded sizes, but must not be used to rank compiled Swag against
compiled Protobuf or FlatBuffers.
