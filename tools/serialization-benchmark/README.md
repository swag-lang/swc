# Serialization benchmark

This standalone suite keeps dynamic-value coverage separate from a TagBin v1-compatible static subset. The rich corpus includes FlexBuffers as a schema-free arbitrary-value competitor. The static subset compares the real Swag encoders and decoders on the same typed object, and provides encoded-size references for Protobuf, FlatBuffers, MessagePack, and CBOR.

See [`EXTERNAL-FORMATS.md`](EXTERNAL-FORMATS.md) for the broader protocol comparison and official
references, including FlexBuffers, Cap’n Proto, Avro, and SBE.

## Run the Python format runners

Python 3.10 or later is required. Install the pinned runtime dependencies and run both suites:

```sh
python3 -m venv .venv
. .venv/bin/activate
python3 -m pip install -r tools/serialization-benchmark/requirements.txt
python3 tools/serialization-benchmark/bench.py
python3 tools/serialization-benchmark/bench_static.py
```

On Windows PowerShell, activate with `.venv\Scripts\Activate.ps1`. Both runners accept `--rounds`, `--iterations`, `--corpus`, and `--expected`. Defaults are seven rounds with 80 repetitions each; results report median time per operation, encoded bytes, and throughput. Keep the host idle and repeat the run before comparing small differences.

## Static subset and TagBin

`static.corpus.json` and `static.expected.json` are the canonical input/output fixture for all static runners. The 500 rows contain signed IDs, strings, booleans, 24 signed scores, and a 48-byte payload represented as a JSON array of `u8`. The Swag type maps these exact fields to `s64`, `String`, `bool`, `Array!{s32}`, and `Array!{u8}`. Binary competitors convert the payload to native byte vectors; each decoder restores the canonical JSON array before verifying the round trip. This shared subset intentionally omits maps and nested unknown fields so both TagBin versions can encode it.

The Swag runner reads the input JSON through `Serialization.Read.Json`, then encodes and decodes the same corpus through TagBin v1, TagBin2, and Swag JSON. The TagBin2 path constructs a generic `Serialization.Value` record graph and validates its root/row GUIDs, schema versions, stable field IDs, and every decoded field against `BenchCorpus`. The root GUID is `e75d4d11-2a54-4b6f-8e10-f1a8b7ce0d31` (version 1, rows field ID 1); the row GUID is `095eef32-48a1-4d7e-9dc1-ae8f644fc209` (version 1, field IDs 1–5 for id/name/active/scores/payload). It prints encoded bytes plus median encode/decode microseconds for each format, using seven rounds of 80 operations. TagBin v1 and Swag JSON timings share the typed object path. TagBin2 timings measure its generic value codec on a graph built once outside the timed loops; graph construction and equality verification are not included.

Build and launch the runner from a copy of its source so its outputs remain outside the checkout. Use an absolute fixture path because the executable's working directory is its output directory:

```sh
export SWAG_PATH="$PWD/bin"
bench=$(mktemp -d)
cp -a tools/serialization-benchmark/modules/tagbin "$bench/tagbin"
/absolute/path/to/swc run \
  --module "$bench/tagbin" \
  --build-cfg release \
  --out-dir "$bench/out" --work-dir "$bench/work" \
  --run-arg="$PWD/tools/serialization-benchmark/static.corpus.json"
```

The Python MessagePack, CBOR, Protobuf, FlatBuffers, and FlexBuffers runs provide external-format size references. Their reported timings include Python binding and object-conversion work and must not be used as protocol-speed rankings against compiled Swag. Protobuf and FlatBuffers are the prominent statically typed references; FlexBuffers provides the dynamic schema-free comparison.

Native C++ timing comparisons are not yet available in this checkout: the benchmark host has GCC, but not `protoc`, `flatc`, or the Protobuf and FlatBuffers development headers. The installed Protobuf runtime alone is insufficient to build an official generated-code runner. To add a fair native comparison, provision pinned official compiler/library versions, generate C++ bindings from `benchmark.proto` and `static.fbs`, then measure round-trip and direct-access modes separately on the same corpus and CPU as Swag. Do not treat the Python binding times below as substitutes for that comparison.

## External format schemas

`benchmark.proto` is the Protobuf contract for the rich and static suites. `bench.py` constructs its descriptors directly with the pinned `google.protobuf` APIs; it does not depend on `protoc`, generated files, or a code-generation tool.

`static.fbs` is the FlatBuffers schema. `bench_static.py` builds and reads the declared tables using the pinned `flatbuffers` Python runtime, without generated bindings or a `flatc` dependency. The explicit `FlatBuffers` builder and table access follow the schema's field order and scalar/vector types. This keeps the benchmark reproducible while measuring a Python binding implementation, not a production-tuned FlatBuffers library in another language.

## Rich corpus and any-value coverage

`corpus.json` and `corpus.expected.json` contain 500 rows with the same known fields plus eight string map entries, 48 opaque bytes, and a nested unknown-value object containing a bool, null, string, and float. Bytes use `{"$bytes":"<base64>"}` markers to preserve the same logical document in JSON. MessagePack, CBOR, and FlexBuffers convert those markers to native byte values during encoding and restore the canonical marker after decoding. FlexBuffers encodes the nested maps and arrays without a schema, making it a direct arbitrary-value competitor. The corpus highlights dynamic values that the static TagBin-compatible subset cannot express. Its results are not comparable to the TagBin timings.

FlexBuffers uses the pinned `flatbuffers` Python runtime's `flatbuffers.flexbuffers` API. `Dumps` and `Loads` operate on the generic Python map/list graph; the benchmark does not define or require a schema for this rich dataset. Its byte conversion uses the same canonical `$bytes` marker helpers as MessagePack and CBOR and verifies exact equality against `corpus.expected.json`.

One full Python 3.12.14 rich-corpus run (seven rounds, 80 operations each) produced:

| Format | Encoded bytes | Encode median | Decode median |
| --- | ---: | ---: | ---: |
| FlexBuffers 25.12.19, schema-free | 211,454 | 114.569 ms | 126.573 ms |
| Protobuf 7.36.2, typed row + `Struct` | 221,535 | 6.981 ms | 5.752 ms |
| MessagePack 1.2.1 | 154,096 | 3.917 ms | 5.544 ms |
| CBOR 6.3.0 | 153,671 | 5.416 ms | 6.536 ms |
| JSON | 236,089 | 1.424 ms | 2.009 ms |

These are Python binding measurements, including conversion to/from the common Python object graph; they do not rank the underlying protocols or other-language implementations. FlexBuffers preserves the arbitrary nested map/list values and byte payload, but this Python runtime path is much slower and larger than MessagePack and CBOR on this corpus.

## Earlier static-subset sample: direct-output encoder only

A Release run used the externally copied Swag source, pinned the compiler and executable to the same logical CPU, and measured seven rounds of 80 operations for each format in the same process:

| Swag format | Encoded bytes | Encode median | Decode median |
| --- | ---: | ---: | ---: |
| TagBin v1 | 115,666 | 349 µs | 1,120 µs |
| TagBin2 generic `Value` | 100,259 | 2,173 µs | 6,691 µs |
| JSON | 186,158 | 752 µs | 2,767 µs |

These rows are the median of three pinned process medians using the direct-output TagBin2 encoder, owned payload arrays, and move-based child insertion. Across the three runs, TagBin2 encode ranged from 2,119–2,236 µs and decode from 6,363–6,750 µs. Compared with the preceding owned-payload builder sample (3,304 µs encode / 6,558 µs decode), direct output reduced encode time by about 34%; decode time is about 2% slower. TagBin2 uses 13% fewer bytes than v1 on this fixture. Timings exclude construction of the `Value` tree and field-by-field verification, so they are not an end-to-end typed-object comparison. TagBin2 is about 6.2x slower to encode and 6.0x slower to decode than v1; optimization work remains.

## Latest static-subset sample: optimized decoder

A later Release sample used compiler 0.1.1183 and pinned each runner process and its executable to logical CPU 0. It includes the direct-output encoder, reserved decoded collection storage, and borrowed payload/record-field slices during decode. Each row is the median of three process medians; each process used seven rounds of 80 operations:

| Swag format | Encoded bytes | Encode median | Decode median |
| --- | ---: | ---: | ---: |
| TagBin v1 | 115,666 | 378 µs | 1,156 µs |
| TagBin2 generic `Value` | 100,259 | 2,075 µs | 4,520 µs |
| JSON | 186,158 | 739 µs | 2,827 µs |

Across those runs, TagBin2 decode ranged from 4,407–4,776 µs, TagBin v1 decode from 1,131–1,180 µs, and JSON decode from 2,709–3,155 µs. TagBin2 decode is about 3.9x the TagBin v1 median on this fixture. The TagBin2 decode median is about 32% below the earlier 6,691 µs sample, an indicative comparison because that earlier run used a different compiler/source snapshot. The current three-process medians compare all three formats in the same runner processes. Construction of the `Value` graph and field-by-field verification remain outside the timed regions.

The Python 3.12.14 runners produced these external-format sizes:

| External format | Encoded bytes |
| --- | ---: |
| FlatBuffers 25.12.19 (Python runtime) | 102,072 |
| Protocol Buffers 7.36.2 (Python runtime) | 133,995 |
| MessagePack 1.2.1 (Python binding) | 85,620 |
| CBOR 6.3.0 (Python binding) | 85,195 |

On this fixture, FlatBuffers uses 12% fewer bytes than TagBin v1, while this Protobuf schema uses 16% more. MessagePack and CBOR use about 26% fewer bytes. These figures compare encodings of the same logical values; they do not establish a general ranking across schemas or workloads.

The Protobuf and FlatBuffers schema definitions are out of band and are not counted in these
single-document sizes. TagBin v1's shape directory and readable field keys are in band. A deployed
schema-based format can amortize its schema across many documents; compare that deployment model
separately before drawing conclusions about total storage or transfer cost.

For reference, the Python binding medians were 24.134 ms encode / 9.550 ms decode for the hand-written FlatBuffers runtime path and 1.076 ms / 1.522 ms for Protobuf. These include Python object conversion and binding costs. Treat them as observations about these Python runners only; use the same-process TagBin versus Swag JSON results for speed comparison. Re-run the measurements on the target machine before treating these sample timings as representative.
