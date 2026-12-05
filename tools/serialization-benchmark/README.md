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
| TagBin2 typed API, end to end | 76,759 | 199 µs (195–216) | 487 µs (468–507) |
| TagBin2 direct Encoder/Decoder | 76,759 | 203 µs (196–221) | 478 µs (469–485) |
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

The current TagBin2 rows were rebuilt against the direct planned-field writer. Six paired A/B
processes measured typed encoding at 276 → 209.5 µs/op (24.1% faster) and direct encoding at
269 → 207.5 µs/op (22.9% faster); the decoded bytes remained identical, and decode medians changed
by −1.1% typed and +1.3% direct. A separate five-process run of the accepted candidate produced
the table values above. Earlier plan-cache and streaming-reader work moved the typed API from
315/561 µs to 277/487 µs for encode/decode. The packed-varint reader fast path was tested and
removed because paired runs showed no stable gain; its malformed-varint regression tests remain.

At these static payload-only API paths, typed TagBin2 encoding is about 4.7 times slower than
Protobuf serialization (199/42.093 µs) and 6.6 times slower than the FlatBuffers builder
(199/29.950 µs). Decode is about 3.9 times slower than Protobuf parse-only (487/125.100 µs) and
7.2 times slower than FlatBuffers verified `UnPack` only (487/67.541 µs). The hash/traversal rows
include extra work. TagBin2 uses 24.8% fewer bytes than FlatBuffers here, but 26.8% more than
Protobuf. These ratios compare the measured API paths; the external payloads omit TagBin2's root
identity, version, checksum, and per-record type metadata. The envelope profiles below add those
costs separately.
These are measurements of this corpus and implementation, not a claim that TagBin2 is faster than
those libraries.

This static corpus does not benchmark schema evolution or unknown-field relay. Its Protobuf and
FlatBuffers documents also omit the TagBin2 root type ID, schema version, and checksum envelope;
the table compares the concrete encoding paths above, not equal envelope features. FlatBuffers'
verifier checks buffer structure but does not add a document checksum.

### Flat typed fast path

`encodeTyped`, `decodeTyped`, `Encoder.writeAll`, and `Decoder.readAll` for TagBin2 resolve a
plain record once into a flat plan (field order, offsets, kinds, pre-encoded field IDs) and then
run a loop over it, without serializer frames, per-field reflection, or per-byte array adds. The
bytes are identical to the general path, and the reader applies the same framing, canonical-varint,
ordering, UTF-8, and limit rules, including validation of unknown fields. The plan covers
scalars, `rune`, enums and enum arrays, `String`, borrowed `string` and `string?` (with their
owners in the unknown-field sidecar), byte arrays, packed numeric, boolean and string arrays,
static arrays, nested records, and the unknown-field sidecar, which is relayed byte-identically. A
tuple field is converted on its own through the generic `Value` code, so the rest of its record
stays on the plan; a record with a custom `ISerialize` keeps the general path.
`TagBin2.setFastPathEnabled(false)` selects the general path, and the differential tests in
`tagbin2fast.swg` compare both on every single-byte corruption and every truncation.

Measured on a different, shared Linux host from the tables above (one process, CPU 2, seven rounds
of 80 operations; the host was noisy, so treat the values as indicative), the static corpus gave:

| TagBin2 path | Encode | Decode |
| --- | ---: | ---: |
| Typed API before the fast path | 190–390 µs | 410–820 µs |
| Typed API with the fast path | 54–69 µs | 116–126 µs |
| `Encoder`/`Decoder` with the fast path | 60–74 µs | 130–148 µs |

The native harness was then built on the same host from the Ubuntu 24.04 packages (Protobuf 3.21.12
and FlatBuffers 2.0.8, GCC 14, `-O3 -march=native`) because the pinned release archives were not
reachable from that sandbox, and run on the same pinned CPU, interleaved with the Swag runs. Ranges
are the minimum and maximum of three to seven process medians; the host stayed noisy. The versions
differ from the pinned ones above, so these rows must not be mixed with them.

| Format and decode path (same host) | Encode | Decode |
| --- | ---: | ---: |
| TagBin2 typed API (CRC-32C and type checks included) | 55–85 µs | 118–192 µs |
| Protobuf 3.21 generated message, parse only | 35–70 µs | 152–290 µs |
| FlatBuffers 2.0.8 envelope, verified `UnPack` only | 44–72 µs | 57–122 µs |

On this host TagBin2 encodes in the same band as Protobuf and FlatBuffers and decodes in the band of
Protobuf, but is still about 1.5 to 2 times slower than FlatBuffers' verified `UnPack`.

A later decode pass (a bound-check-free window for one- and two-byte packed `s32` values, one-byte
lengths and field headers read without a varint call, an inlined value header, and an ASCII
shortcut before UTF-8 validation) cut the decode of the static corpus from 2.42 to 2.00 million
instructions per document under Callgrind; encode stays at 0.93 million. Five interleaved runs on
the same shared host then gave, in µs per operation:

| Format and path (same host, five runs) | Encode | Decode |
| --- | ---: | ---: |
| TagBin2 typed API | 60–102 | 118–208 |
| Protobuf 3.21 envelope, parse only | 43–72 | 158–283 |
| FlatBuffers 2.0.8 envelope, verified `UnPack` only | 51–65 | 73–103 |

The generic `Value` tree pass then stopped the decoder from deep-copying each subtree into its
parent: record fields and map entries are moved into place, preserved wire bytes are attached
through a pointer, and packed scalar items are built in place. The writer also reads a node's
payload directly once its kind is known instead of going through an error-checked accessor per
item. Three runs on the same shared host, pinned to one CPU, gave in µs per operation:

| Generic `Value` tree (same host, three runs) | Encode | Decode |
| --- | ---: | ---: |
| Static corpus, before | 744–898 | 5,273–5,331 |
| Static corpus, after | 519–597 | 1,243–1,452 |
| Rich corpus, before | 1,825–2,206 | 13,780–14,663 |
| Rich corpus, after | 1,602–2,014 | 3,991–4,567 |

### Static corpus with a TagBin2-like envelope

The additional profiles wrap the existing Protobuf and FlatBuffers payloads in a 48-byte
document header before timing. It uses the same field widths as TagBin2: 8-byte magic, major and
minor version, flags, 16-byte root type ID, 32-bit schema version, 64-bit payload length, and
CRC-32C over the payload. Its magic is `SWAGEX2\0`; the root type ID is
`e75d4d11-2a54-4b6f-8e10-f1a8b7ce0d31` and the schema version is 1. Encoding includes producing
the native payload, copying it into the envelope, and calculating CRC-32C. Decoding validates the
header and CRC before invoking the native decoder. The static row type and fields remain defined by
the generated Protobuf or FlatBuffers schema; this profile does not add a repeated row type ID or
version to each row. It matches root identity, version, framing, and checksum while keeping each
format's normal static type model.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin2 typed API, latest candidate | 76,759 | 199 µs (195–216) | 487 µs (468–507) |
| Protobuf envelope, parse into message | 60,602 | 46.448 µs (46.441–48.363) | 127.734 µs (126.340–134.352) |
| Protobuf envelope, parse + field traversal/hash | 60,602 | same Protobuf encoder | 292.483 µs (288.290–297.835) |
| FlatBuffers envelope, verified `UnPack` only | 102,120 | 43.799 µs (42.418–65.638) | 80.070 µs (77.226–114.006) |
| FlatBuffers envelope, verified `UnPack` + traversal/hash | 102,120 | same FlatBuffers builder | 240.759 µs (237.870–283.187) |
| FlatBuffers envelope, verified direct table traversal/hash | 102,120 | same FlatBuffers builder | 172.417 µs (170.830–176.880) |

These are medians of five pinned process runs, each with seven rounds of 80 operations. The
Protobuf and FlatBuffers `parse`/`UnPack only` rows include envelope validation and CRC-32C, and
are the closest owned-object decode paths to TagBin2 typed decode. The FlatBuffers direct-table
row is a zero-copy view and does not materialize an object. The `+ traversal/hash` rows do extra
work and are reported separately. Compared with the current TagBin2 typed runner, the enveloped
Protobuf path is about 4.3 times faster to encode and 3.8 times faster to parse; the enveloped
FlatBuffers path is about 4.5 times faster to encode and 6.1 times faster to verified `UnPack`.
The direct FlatBuffers read is about 2.8 times faster than TagBin2 decode, with its
different zero-copy output model.

The first five-process envelope run had timing outliers: Protobuf decode ranged up to 241.493 µs
and FlatBuffers verified `UnPack` decode up to 113.988 µs. After adding the direct-table profile,
the final pinned series is reported in the table; two slower FlatBuffers processes remain visible
in the `UnPack` ranges. TagBin2's candidate measurement uses five CPU-pinned Release runs after the
accepted writer optimization; the native envelope numbers are from the preceding five-process
series. These envelope profiles do not benchmark read-edit-write preservation of unknown fields or
arbitrary dynamic values.

### Static corpus with nested type/version tags

This separate profile adds TagBin2's nested `Row` identity and version to every payload record.
`static.schema.json` is the fixture mapping for the root UUID/version and row UUID/version. Each
Protobuf `TaggedStaticRow` stores the row UUID in a 16-byte `bytes type_id` field and its version in
a `uint32` field. Each FlatBuffers `TaggedStaticRow` stores them as a 16-element `ubyte` vector and
a `uint` field. These tags are ordinary payload fields in those formats; they are not built-in
record headers. The root UUID/version remain in the 48-byte envelope. The previous static profiles
are unchanged. Protobuf `TaggedStaticCorpus` is built once outside the timed encode loop; the
FlatBuffers builder constructs each table and type-ID vector during every encode.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin2 typed API, latest candidate | 76,759 | 199 µs (195–216) | 487 µs (468–507) |
| Protobuf nested tags, envelope + parse + tag checks | 71,092 | 49.869 µs (48.237–50.701) | 169.827 µs (163.772–170.876) |
| Protobuf nested tags, parse + field traversal/hash | 71,092 | same Protobuf encoder | 345.702 µs (337.768–379.788) |
| FlatBuffers nested tags, envelope + verify + `UnPack` + tag checks | 117,568 | 61.950 µs (58.622–78.947) | 104.122 µs (98.629–141.384) |
| FlatBuffers nested tags, verify + `UnPack` + traversal/hash | 117,568 | same FlatBuffers builder | 281.158 µs (273.973–286.365) |
| FlatBuffers nested tags, verify + direct table traversal/hash | 117,568 | same FlatBuffers builder | 190.646 µs (185.498–201.441) |

These are five process medians pinned to CPU 2, each using seven rounds of 80 operations. The
Protobuf record is prebuilt with all tags before encoding is timed. Decode timing includes wrapper
validation and CRC-32C, then Protobuf parsing plus checking every nested UUID/version or FlatBuffers
verification plus `UnPack` and the same tag checks. The extra hash rows traverse the decoded fields
and are labeled separately. FlatBuffers direct access verifies the document and hashes fields in
place without allocating owned rows. Parity and all field values are compared outside the timer.
Against the current TagBin2 row, Protobuf is about 4.0 times faster to encode and 2.9 times
faster to parse with nested tag checks; FlatBuffers is about 3.2 times faster to encode and 4.7
times faster to verify and unpack. TagBin2's document is about 8.0% larger than the tagged
Protobuf document and 34.7% smaller than the tagged FlatBuffers document in this corpus.
The first un-interleaved series showed a broad range for FlatBuffers tag encoding and `UnPack`
validation; the complete range is shown rather than dropping the slower run. This profile measures
the cost of representing nested identity and version as payload fields in the external formats, not
a byte-for-byte match of their internal record framing.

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

### Rich values in a FlatBuffers recursive union

`rich.fbs` adds a generated FlatBuffers model for the same rich corpus. Its recursive union has
explicit arms for null, boolean, signed and unsigned integers, binary64, string, bytes, array, and
map values. The root UUID and schema version use the shared 48-byte envelope; each nested row
carries its UUID and version as table fields. The table schema also declares the statically typed
row fields, attributes, payload, and unknown-value map. This measures a schema-defined recursive
union: it can carry the fixture's values, but it does not make FlatBuffers schema-free. Adding a
new union arm or changing typed row fields still requires updating and distributing the schema.

The runner constructs the generated object graph outside the timed encode path, then times
FlatBuffers object packing, envelope copy, and CRC-32C. Before timing, it verifies the envelope,
FlatBuffers buffer, nested row tags, and every value through an independent recursive hash. Decode
timings include envelope/CRC validation and the FlatBuffers verifier. `UnPack only` materializes an
owned generated object graph and checks nested tags; the `+ traversal/hash` row also visits all
fields. The direct-view row traverses the verified buffer without allocating the object graph.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin2 generic `Value` tree | 154,226 | 2,161 µs (2,035–2,314) | 14,247 µs (14,057–15,800) |
| FlatBuffers recursive union, envelope + verified `UnPack` only | 472,048 | 783.255 µs (763.238–879.937) | 1,159.900 µs (1,124.510–1,233.140) |
| FlatBuffers recursive union, verified `UnPack` + traversal/hash | 472,048 | same FlatBuffers object packer | 1,489.790 µs (1,468.180–1,641.320) |
| FlatBuffers recursive union, verified direct view + traversal/hash | 472,048 | same FlatBuffers object packer | 523.798 µs (513.439–549.587) |

These are medians of five CPU-pinned process runs, each with seven rounds of 80 operations. On this
fixture, TagBin2's generic encode is about 2.8 times slower than FlatBuffers object packing, while
its document is about 67% smaller. The closest owned-result decode path is FlatBuffers verified
`UnPack only`, about 12.3 times faster than TagBin2 generic graph construction. With the extra
full-field traversal and hash, FlatBuffers is about 9.6 times faster. The direct view is about 27
times faster, but returns references into the input buffer instead of an owned dynamic graph.
Those measurements confirm that TagBin2's generic decoder has a substantial performance gap even
when FlatBuffers is given a recursive union. The profiles are still not identical: TagBin2 retains
arbitrary field IDs and unknown values in its wire representation, whereas the FlatBuffers union
and row layout are declared ahead of time. The fixture exercises null, boolean, floating-point,
string, array, map, and typed bytes; the schema additionally defines signed, unsigned, and dynamic
byte union arms.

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
