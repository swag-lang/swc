# Serialization benchmarks

This suite compares TagBin with external formats on shared fixtures. It separates compiled native protocol
paths from Python binding paths, and labels the work each decoder does. The fixtures and runners are checked
in. Generated dependencies, binaries and logs live outside the checkout. The last results are in
[reports/results.md](reports/results.md), and [EXTERNAL-FORMATS.md](EXTERNAL-FORMATS.md) says what each format
offers.

## Fixtures

- `static.corpus.json` and `static.expected.json` define 500 rows with signed IDs, names, active flags, 24
  signed scores and 48 payload bytes per row. The TagBin, Protobuf and FlatBuffers schemas represent the same
  values.
- `corpus.json` and `corpus.expected.json` add string maps, opaque byte payloads and nested unknown values.
  `generate_tagbin_rich_fixture.py` writes `corpus.tagbin.bin` from them with the independent Python codec
  [tagbin.py](tagbin.py), which follows [the wire format](../../docs/design/tagbin.md). Its `--check` option
  compares the checked-in bytes.

## Swag runners

Build a runner, then run it pinned to one core. `tagbin` takes the two fixtures as arguments:

```sh
bench=/absolute/path/outside/the/checkout
tools/compiler/swc/.output/release/swc build --module bench/serialization-benchmark/modules/tagbin \
  --build-cfg release --out-dir "$bench/out" --work-dir "$bench/work"
taskset -c 2 "$bench/out/tagbin" \
  "$PWD/bench/serialization-benchmark/static.corpus.json" \
  "$PWD/bench/serialization-benchmark/corpus.tagbin.bin"
```

- `modules/tagbin` measures the typed API, the direct `Encoder` and `Decoder`, the generic `Value` tree and
  JSON. It checks round trips and byte parity before timing, and builds `Value` trees outside the timed loops.
- `modules/tagbin-maps` measures maps of 1,000 entries: text keys, mixed keys, and byte keys with a long
  common prefix. Pass `encode` or `decode` to measure one side.
- `modules/tagbin-packed-arrays` measures the encoding of 10,000 `bool`, `f32` and `f64` values.

## How to read the native rows

- A `trusted` FlatBuffers row decodes a buffer verified before timing. A `verified` row runs the verifier in
  every timed decode.
- A `direct` row reads the buffer in place. An `unpack` row builds owned objects. `unpack-only` does no more
  than that, which is the closest work to a typed TagBin decode or a Protobuf parse. A `walk` row also reads
  every field.
- An `envelope` row adds the 48-byte header and the CRC-32C that TagBin always has. A `nested-tags` row also
  gives each record its type ID and schema version.
- The FlexBuffers encoder converts a Protobuf `Value` tree on each call, while the TagBin `Value` tree is
  built before timing. Do not compare their encode times directly.

## Reproduce the compiled native runs

The build script verifies SHA-256 for the official Protobuf 36.2, Abseil 20250512.1, and
FlatBuffers 25.12.19 source archives, then builds the required libraries and code generators in
the directory that `SCRATCH` names. The source tags are available at the
[Protobuf releases](https://github.com/protocolbuffers/protobuf/releases) and
[FlatBuffers releases](https://github.com/google/flatbuffers/releases).

```sh
export SCRATCH=/absolute/path/outside/the/checkout
bench/serialization-benchmark/native/build_deps.sh
taskset -c 2 bench/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 bench/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 bench/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 bench/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 bench/serialization-benchmark/native/run_native.sh 7 80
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
python3 -m pip install -r bench/serialization-benchmark/requirements.txt
python3 bench/serialization-benchmark/bench.py
python3 bench/serialization-benchmark/bench_static.py
```

The Python runners measure binding and conversion overhead as well as each format. They are
useful for fixture coverage and encoded sizes, but must not be used to rank compiled Swag against
compiled Protobuf or FlatBuffers.
