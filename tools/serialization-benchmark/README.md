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
| TagBin v1 typed | 115,666 | 354 µs (345–383) | 1,132 µs (1,090–1,226) |
| TagBin2 typed API, end to end | 76,759 | 369 µs (362–374) | 945 µs (891–974) |
| TagBin2 direct Encoder/Decoder | 76,759 | 376 µs (361–397) | 956 µs (887–1,029) |
| TagBin2 generic `Value` tree, built outside timing | 76,759 | 1,410 µs (1,371–1,462) | 5,396 µs (5,319–5,464) |
| Swag JSON typed | 186,158 | 722 µs (703–736) | 2,687 µs (2,623–2,725) |
| Protobuf generated message, parse only | 60,554 | 39.546 µs (38.483–40.283) | 121.280 µs (118.835–123.732) |
| Protobuf parse + full field traversal/hash | 60,554 | same encoder as parse-only | 293.546 µs (279.887–297.892) |
| FlatBuffers trusted direct table traversal/hash | 102,072 | 30.846 µs (29.710–33.155) | 159.211 µs (152.676–171.350) |
| FlatBuffers trusted generated `UnPack` + traversal/hash | 102,072 | same FlatBuffers builder | 226.876 µs (223.897–236.584) |
| FlatBuffers verified direct table traversal/hash | 102,072 | same FlatBuffers builder | 159.237 µs (158.142–170.933) |
| FlatBuffers verified generated `UnPack` + traversal/hash | 102,072 | same FlatBuffers builder | 229.814 µs (224.209–258.190) |

The trusted FlatBuffers rows operate on a buffer whose verifier ran before timing; the timed direct
reader uses its zero-copy table view, and the timed `UnPack` reader materializes owned objects.
Their timed decoders do not rerun FlatBuffers verification. The verified FlatBuffers rows run the
verifier on every timed decode before traversing the buffer or unpacking it. Protobuf parse-only
materializes a generated message and validates its wire framing on every decode without walking the
fields; parse + field traversal/hash validates and consumes all fields, making it a closer decode
comparison for a typed consumer. These trusted and verified modes answer different questions:
direct access to known-good buffers versus decode of untrusted input. TagBin2 validates CRC-32C on
decode and includes it on encode; the external formats do not add an equivalent document checksum
in this harness.

The native encode numbers are these concrete API paths, not protocol-only costs. Protobuf
`SerializeToString` serializes a prebuilt generated message. The FlatBuffers builder traverses that
protobuf source message and constructs strings, vectors, and tables on each encode. Rich Protobuf
also serializes a prebuilt `Corpus`, while the FlexBuffers builder recursively converts the
generic protobuf `Value` tree on each encode. Treat those conversion costs as part of the measured
integration path. The two static Protobuf decode profiles share one encoder; all FlatBuffers
decode profiles share one builder encoder, so their encode values are not distinct format paths.

The current five-process sample uses the latest synchronized compiler and includes the direct
`s32` packed-array path improvements, writer plan reuse, bounded slice varint decode, owned buffer
transfer, and linear append of sorted generic record fields. In the existing sample, TagBin2 typed
encoding is about 12.0 times slower than the shared FlatBuffers builder encode measurement
(369/30.846 µs); `UnPack` names a decode profile, not a separate encoder. Against Protobuf's shared
static encoder measurement (39.546 µs), typed TagBin2 encoding is about 9.3 times slower. Typed
TagBin2 decode is about 3.2 times slower than Protobuf parse + traversal/hash and 4.1 times slower
than FlatBuffers verify + `UnPack`/traversal. TagBin2 uses 24.8% fewer bytes than FlatBuffers here,
but 26.8% more than Protobuf. These ratios compare the measured integration paths described above;
they do not isolate protocol-only costs.
These are measurements of this corpus and implementation, not a claim that TagBin2 is faster than
those libraries.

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
| TagBin2 generic `Value` tree | 154,226 | 3,616 µs (3,517–3,740) | 16,660 µs (15,412–17,234) |
| Protobuf typed rows + `Struct`, exact envelope, parse only | 148,516 | 203.458 µs (197.104–223.681) | 751.592 µs (733.896–757.660) |
| FlexBuffers generic tree traversal | 188,622 | 1,537.394 µs (1,506.473–1,709.901) | 143.619 µs (141.435–154.516) |

The rich Protobuf model includes the root `format`, `version`, and `rows` envelope, maps opaque
bytes to native bytes, and retains `unknown` as `google.protobuf.Struct`. Its timed decode parses
the generated message but does not walk every field; full equality is checked before timing.
FlexBuffers traverses and hashes a generic tree without a schema. Its decode path is a direct
view, while TagBin2 builds an owned generic `Value` graph, so their decode timings do different
work. TagBin2 is smaller than FlexBuffers on this fixture, but its generic-value decode remains
substantially slower.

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
