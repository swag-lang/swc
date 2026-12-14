# Serialization benchmarks

This suite compares TagBin with external formats on shared fixtures. It separates
compiled native protocol paths from Python binding paths and labels the amount of work performed
by each decoder. The fixtures and runner are checked in; generated dependencies, binaries, and run
logs live outside the checkout.

## Static typed corpus

`static.corpus.json` and `static.expected.json` define 500 rows with signed IDs, names, active
flags, 24 signed scores, and 48 payload bytes per row. The TagBin and native competitor schemas
represent those same values. Protobuf and FlatBuffers schemas are out of band; TagBin includes
its root type ID, schema version, stable field IDs, length framing, and CRC-32C in each document.

### Pinned cross-format Release snapshot

Measurements below are medians of five paired process runs. The TagBin and native runners alternated
order between pairs; each used seven rounds of 80 operations pinned to CPU 2. Ranges show the
minimum and maximum process medians. TagBin rows use the synchronized Release compiler at
`98e1aeb6`; native rows use generated C++ code, `-O3 -DNDEBUG -march=native`, Protobuf 36.2, and
FlatBuffers 25.12.19.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin typed API, end to end | 76,759 | 100 µs (98–105) | 146 µs (145–148) |
| TagBin direct Encoder/Decoder | 76,759 | 104 µs (102–107) | 145 µs (144–148) |
| TagBin generic `Value` tree, built outside timing | 76,759 | 367 µs (362–372) | 1,030 µs (1,026–1,095) |
| Swag JSON typed | 186,158 | 797 µs (794–901) | 2,875 µs (2,828–2,982) |
| Protobuf generated message, parse only | 60,554 | 53.629 µs (51.834–54.703) | 159.318 µs (154.588–164.676) |
| Protobuf parse + full field traversal/hash | 60,554 | same encoder as parse-only | 343.867 µs (333.366–408.641) |
| FlatBuffers trusted direct table traversal/hash | 102,072 | 53.456 µs (51.886–57.446) | 176.768 µs (172.997–181.087) |
| FlatBuffers trusted generated `UnPack` + traversal/hash | 102,072 | same FlatBuffers builder | 260.604 µs (253.577–265.868) |
| FlatBuffers verified direct table traversal/hash | 102,072 | same FlatBuffers builder | 188.340 µs (185.642–194.639) |
| FlatBuffers verified generated `UnPack` + traversal/hash | 102,072 | same FlatBuffers builder | 272.559 µs (268.042–281.660) |
| FlatBuffers verified generated `UnPack` only | 102,072 | same FlatBuffers builder | 86.973 µs (83.648–89.483) |

The trusted FlatBuffers rows operate on a buffer whose verifier ran before timing; their timed
decoders do not rerun verification. The verified rows run the verifier on every timed decode.
Direct-table profiles use a zero-copy view. `UnPack` profiles materialize owned objects; the
`UnPack only` profile does not hash/traverse fields after materialization, aligning its work with
TagBin typed decode and Protobuf parse-only. The `+ traversal/hash` rows do extra work and should
not be used for decode-only ratios. TagBin validates CRC-32C on decode and includes it on encode;
the external formats do not add an equivalent document checksum in this harness.

The native encode numbers are these concrete API paths, not protocol-only costs. Protobuf
`SerializeToString` serializes a prebuilt generated message. The FlatBuffers builder traverses that
protobuf source message and constructs strings, vectors, and tables on each encode. Rich Protobuf
also serializes a prebuilt `Corpus`, while the FlexBuffers builder recursively converts the
generic protobuf `Value` tree on each encode. Treat those conversion costs as part of the measured
integration path. The two static Protobuf decode profiles share one encoder; all FlatBuffers
decode profiles share one builder encoder, so their encode values are not distinct format paths.

An earlier local A/B measured the direct planned-field writer at 24.1% faster for typed encoding
and 22.9% faster for direct encoding; the decoded bytes remained identical. Earlier plan-cache and
streaming-reader work moved the typed API from 315/561 µs to 277/487 µs for encode/decode. The
packed-varint reader fast path was tested and removed because paired runs showed no stable gain;
its malformed-varint regression tests remain. These historical A/B figures are separate from the
current paired cross-format rows above.

On this static payload-only corpus, typed TagBin encoding is about 1.9 times slower than Protobuf
serialization (100/53.629 µs) and the FlatBuffers builder (100/53.456 µs). Its decode is about 8%
faster than Protobuf parse-only (146/159.318 µs), while verified FlatBuffers `UnPack` only is about
1.7 times faster (146/86.973 µs). The hash/traversal rows include extra work. TagBin uses 24.8%
fewer bytes than FlatBuffers here, but 26.8% more than Protobuf. The external payloads omit TagBin's
root identity, version, checksum, and per-record type metadata; the envelope profiles below add
those costs separately. The generic `Value` path is about 3.7 times slower to encode and 7.1 times
slower to decode than typed TagBin on this corpus. These are measurements of this corpus and
implementation, not a claim that TagBin is faster than those libraries.

These current results supersede the earlier benchmark rows and use the same host, fixtures, and
process order for TagBin and native formats. They remain API-path comparisons, not protocol-only
costs: TagBin validates CRC-32C, while Protobuf and FlatBuffers use their native object models.

This static corpus does not benchmark schema evolution or unknown-field relay. Its Protobuf and
FlatBuffers documents also omit the TagBin root type ID, schema version, and checksum envelope;
the table compares the concrete encoding paths above, not equal envelope features. FlatBuffers'
verifier checks buffer structure but does not add a document checksum.

### Flat typed fast path

`encodeTyped`, `decodeTyped`, `Encoder.writeAll`, and `Decoder.readAll` for TagBin resolve a
plain record once into a flat plan (field order, offsets, kinds, pre-encoded field IDs) and then
run a loop over it, without serializer frames, per-field reflection, or per-byte array adds. The
bytes are identical to the general path, and the reader applies the same framing, canonical-varint,
ordering, UTF-8, and limit rules, including validation of unknown fields. The plan covers
scalars, `rune`, enums and enum arrays, `String`, borrowed `string` and `string?` (with their
owners in the unknown-field sidecar), byte arrays, packed numeric, boolean and string arrays,
static arrays, nested records, and the unknown-field sidecar, which is relayed byte-identically. A
tuple field is converted on its own through the generic `Value` code, so the rest of its record
stays on the plan; a record with a custom `ISerialize` keeps the general path.
`TagBin.setFastPathEnabled(false)` selects the general path, and the differential tests in
`tagbinfast.swg` compare both on every single-byte corruption and every truncation.

Measured on a different, shared Linux host from the tables above (one process, CPU 2, seven rounds
of 80 operations; the host was noisy, so treat the values as indicative), the static corpus gave:

| TagBin path | Encode | Decode |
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
| TagBin typed API (CRC-32C and type checks included) | 55–85 µs | 118–192 µs |
| Protobuf 3.21 generated message, parse only | 35–70 µs | 152–290 µs |
| FlatBuffers 2.0.8 envelope, verified `UnPack` only | 44–72 µs | 57–122 µs |

On this host TagBin encodes in the same band as Protobuf and FlatBuffers and decodes in the band of
Protobuf, but is still about 1.5 to 2 times slower than FlatBuffers' verified `UnPack`.

A later decode pass (a bound-check-free window for one- and two-byte packed `s32` values, one-byte
lengths and field headers read without a varint call, an inlined value header, and an ASCII
shortcut before UTF-8 validation) cut the decode of the static corpus from 2.42 to 2.00 million
instructions per document under Callgrind; encode stays at 0.93 million. Five interleaved runs on
the same shared host then gave, in µs per operation:

| Format and path (same host, five runs) | Encode | Decode |
| --- | ---: | ---: |
| TagBin typed API | 60–102 | 118–208 |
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

A later Release A/B pass removed retained wire copies for scalar floats, kept their exact IEEE-754
bits in the generic value node, replaced the per-node wire array with a legacy-array marker, cached
the homogeneous item kind so the writer no longer scans every array before encoding, and batched
capacity checks and byte-stream setup for packed float arrays. Five alternating, CPU-pinned process
runs per build used the same post-migration compiler and benchmark runner:

| Generic `Value` tree, Release A/B | Baseline encode | Candidate encode | Baseline decode | Candidate decode |
| --- | ---: | ---: | ---: | ---: |
| Static corpus, 500 rows | 447 (430–479) | 384 (379–404) | 1,646 (1,607–1,727) | 1,483 (1,457–1,540) |
| Rich corpus, 500 rows | 1,551 (1,524–1,577) | 1,491 (1,465–1,508) | 5,103 (5,052–5,321) | 4,372 (4,323–4,487) |

That earlier scalar-union snapshot reduced `Value` from 336 to 312 bytes (7.1%). Together with the
cached array kind and batched float writer, its paired A/B improved encode medians by 14.1% on the
static corpus and 3.9% on the rich corpus; decode improved by 9.9% and 14.3%. This is a local
before/after comparison, not a head-to-head measurement against Protobuf, FlatBuffers, CBOR,
MessagePack, or FlexBuffers.

The next layout stores scalar and owned payloads in one tagged union and uses its tag as the sole
value kind. This removes the per-kind fields that made every node carry space for text, bytes,
collections, records, extensions, and opaque data. Five alternating, CPU 2-pinned Release process
runs on the same host measured:

The generic decoder now validates incoming text once before copying it into `Value`, and the writer
skips the same scan because every stored text has already passed that validation. Public
`Value.fromText` still rejects invalid UTF-8, decode still checks it at the wire boundary, and both
encode paths still enforce the string-size limit.

| Generic `Value` tree | Baseline encode | Candidate encode | Baseline decode | Candidate decode |
| --- | ---: | ---: | ---: | ---: |
| Static corpus, 500 rows | 378 (369–399) | 370 (368–372) | 1,543 (1,514–1,586) | 1,023 (1,012–1,042) |
| Rich corpus, 500 rows | 1,452 (1,439–1,507) | 1,361 (1,336–1,379) | 4,774 (4,616–5,021) | 2,529 (2,495–2,540) |

`sizeof(Value)` falls from 336 to 88 bytes (73.8%). Decode medians improve by 33.7% on the static
corpus and 47.0% on the rich corpus, with non-overlapping ranges. Rich encoding improves 6.3%;
static encode ranges overlap. The generic static path remains slower than typed TagBin, while rich
decoding now takes about 2.5 ms instead of 4.8 ms for 500 rows. These runs were pinned to CPU 2
and are intended as a local before/after result, not a new library comparison.

An earlier post-sync check after rebuilding the Release compiler at `a101e292` measured the
generic static corpus at 379/1,031 µs encode/decode (ranges 377–442/1,014–1,066) and the generic
rich corpus at 1,296/2,573 µs (ranges 1,277–1,327/2,533–2,638). This is a post-sync check, not a
competitor ranking.

The generic reader reuses TagBin's existing short-ASCII UTF-8 check for text nodes up to 64 bytes;
longer or non-ASCII text still uses the full validator. Five alternating, CPU 2-pinned process pairs
on the synchronized Release compiler measured:

| Generic `Value` tree decode | Baseline median (range) | Short-ASCII check (range) |
| --- | ---: | ---: |
| Static corpus, 500 rows | 1,055 µs (1,024–1,063) | 1,032 µs (1,021–1,034) |
| Rich corpus, 500 rows | 2,614 µs (2,521–2,725) | 2,520 µs (2,479–2,753) |

The candidate was faster in all five static pairs and four of five rich pairs. The ranges overlap;
these are small local gains of 2.2% and 3.6%, not a cross-format result. Typed and direct paths had
overlapping ranges and showed no stable change.

Five alternating, CPU 2-pinned A/B pairs compared the current Release map encoder before and after
reserving the known array counts. On the rich corpus, generic encoding improved from 1,360 µs
(1,332–1,452) to 1,263 µs (1,245–1,320); the candidate was faster in all five pairs, with the
document size unchanged at 154,226 bytes. This is a 7.1% local encode improvement on this corpus.
The static typed API did not regress: candidate medians were 94/150 µs encode/decode versus 97/155 µs
before, faster in four of five pairs for both paths. These are same-compiler local A/B measurements
and must not be mixed with the external-library rows above.

A separate packed-float microbenchmark decoded 10,000 binary32 values per document. Ten alternating,
CPU 2-pinned process pairs reduced the median from 238 to 225 µs per document (5.5%); every paired
in-place candidate run was faster. The benchmark compares direct placement into the reserved `Value`
array with constructing and moving a temporary `Value`; it is specific to packed binary32 arrays.

A packed-text microbenchmark decoded 5,000 strings per document (140,060 wire bytes). Ten alternating,
CPU 2-pinned process pairs reduced the median from 592 to 494 µs per document (16.6%); every paired
in-place candidate run was faster. This compares direct placement of validated strings into the
reserved `Value` array with constructing and moving a temporary `Value`.

### Packed array encoding

Run the focused packed-array encoder profile:

```sh
bench=$(mktemp -d /workspace/scratch/tagbin-packed-arrays.XXXXXX)
env SWAG_PATH="$PWD/bin" swc build --module tools/benchmarks/serialization-benchmark/modules/tagbin-packed-arrays \
  --build-cfg release --out-dir "$bench/out" --work-dir "$bench/work"
taskset -c 2 "$bench/out/tagbin-packed-arrays"
```

Each document contains 10,000 homogeneous values. The timed loop encodes 20 documents in each of
seven rounds; setup decodes and re-encodes once to check byte identity. Ten alternating
CPU-pinned Release process pairs on the compiler rebuilt at `f214c1d7` measured:

| Packed array | Bytes | Baseline median (range) | Direct-store median (range) | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| `bool`, 10,000 values | 1,308 | 32.5 µs (27–39) | 20 µs (16–26) | 10/10 |
| `f32`, 10,000 values | 40,060 | 23 µs (22–28) | 23 µs (22–30) | 3/10 |
| `f64`, 10,000 values | 80,060 | 29 µs (27–38) | 28.5 µs (27–38) | 4/10 |

The writer reserves each final packed payload once. Bool encoding writes eight preclassified
values per output byte and handles the final partial byte separately. That focused path improves
38.5% at the median with all ten candidate pairs faster. For floats, direct little-endian stores
were much faster with the previous compiler, but the latest compiler optimizes the old ByteStream
path to the same range; keep the code without a current float speedup claim. Static and rich corpus
A/B runs showed no stable overall encode change.

### Generic maps with mixed key types

Run:

```sh
bench=$(mktemp -d /workspace/scratch/tagbin-maps.XXXXXX)
env SWAG_PATH="$PWD/bin" swc build --module tools/benchmarks/serialization-benchmark/modules/tagbin-maps \
  --build-cfg release --out-dir "$bench/out" --work-dir "$bench/work"
taskset -c 2 "$bench/out/tagbin-maps" encode
taskset -c 2 "$bench/out/tagbin-maps" decode
```

This measures a 1,000-entry text-only map, a 1,000-entry mixed map with text, unsigned, byte
string, and array keys, and a long-prefix byte-key map. The last case has 1,000 keys of 32 bytes
with the same 30-byte prefix, inserted in descending order so canonical sorting compares the
shared prefix. Each process takes the median of seven rounds of 20 operations. Ten
alternating, CPU 2-pinned process pairs compared a temporary buffer per key with shared storage for
the encoded keys. Pass `encode` or `decode` to measure one operation family; the document is
prepared once outside the timed loops:

| Map encoder with mixed key types | Bytes | Encode median (range) |
| --- | ---: | ---: |
| Per-key temporary buffer | 9,853 | 378 µs (373–395) |
| Shared encoded-key buffer | 9,853 | 238 µs (233–256) |

The candidate was faster in every pair, improving encoding 37.0% while keeping the encoded document
byte-identical. That earlier harness timed encoding before decoding, so decoder timing was excluded
because encoder allocations could affect it. The current harness can run each operation family in a
separate process. This focused profile is separate from the rich corpus above and does not rank TagBin
against another library.

The long-prefix case isolates key comparison cost. Ten alternating, CPU 2-pinned Release processes
using the latest compiler measured encode at 458.5 → 199 µs for 37,931-byte documents (56.6%
faster, candidate faster in all ten). Separate decode processes measured 193.5 → 187 µs (3.4%
faster, candidate faster in seven of ten; ranges overlap). Ordinary 1,000-entry mixed-map encode
measured 237.5 → 224.5 µs (5.5% faster, candidate faster in seven of ten); mixed-map decode was
unchanged within noise. The text-only map path uses its own comparator, so keep the strongest claim
scoped to long keys with common prefixes.

A same-compiler check at `a101e292` reserved the known map-entry and sort-index counts before
filling the encoder's order arrays, and reserved the mixed-key buffer's two-byte-per-key minimum.
Twenty alternating, CPU 2-pinned process pairs kept the same output byte counts. The median paired
encode delta was −3 µs for text maps and −6 µs for mixed maps; the candidate was faster in 17/20
and 18/20 pairs respectively. Timing ranges overlap, so this is a small local allocation improvement,
not a 37% rerun of the shared-buffer result above. Decode timings remain excluded for the same
allocator-state reason.

The map harness was rebuilt with the synchronized Release compiler at `98e1aeb6` and run in ten
CPU 2-pinned processes. The text-map encode median was 199 µs (194–222) for 13,819 bytes; the
mixed-map encode median was 231 µs (226–239) for 9,853 bytes. Each process took the median of
seven rounds of 20 operations. Decode timings are excluded because encoding runs first in each
process and can affect allocator state seen by the decoder.

After the final runtime refresh from `master` at `8c067485` (with compiler sources unchanged since
`72f3e441`), five CPU 2-pinned processes measured 196 µs (194–203) for the text map and 229 µs
(225–236) for the mixed map. Each process took the median of seven rounds of 20 operations. These
are standalone medians, not an A/B comparison with the earlier compiler.

Five paired runs on the existing text-key static and rich corpora had overlapping ranges and no
stable change: static encode/decode medians were 373/1,046 µs before and 377/1,066 µs after; rich
medians were 1,398/2,588 µs before and 1,436/2,614 µs after. Those corpora use the text-key fast
path and do not exercise shared key storage.

### Static corpus with a TagBin-like envelope

The additional profiles wrap the existing Protobuf and FlatBuffers payloads in a 48-byte
document header before timing. It uses the same field widths as TagBin: 8-byte magic, major and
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
| TagBin typed API | 76,759 | 100 µs (98–105) | 146 µs (145–148) |
| Protobuf envelope, parse into message | 60,602 | 62.662 µs (61.428–66.592) | 163.694 µs (159.281–173.670) |
| Protobuf envelope, parse + field traversal/hash | 60,602 | same Protobuf encoder | 345.941 µs (342.173–358.538) |
| FlatBuffers envelope, verified `UnPack` only | 102,120 | 68.745 µs (67.203–68.890) | 96.955 µs (96.016–99.116) |
| FlatBuffers envelope, verified `UnPack` + traversal/hash | 102,120 | same FlatBuffers builder | 282.967 µs (277.456–289.103) |
| FlatBuffers envelope, verified direct table traversal/hash | 102,120 | same FlatBuffers builder | 198.518 µs (195.696–225.474) |

These are medians of five pinned process runs, each with seven rounds of 80 operations. The
Protobuf and FlatBuffers `parse`/`UnPack only` rows include envelope validation and CRC-32C, and
are the closest owned-object decode paths to TagBin typed decode. The FlatBuffers direct-table
row is a zero-copy view and does not materialize an object. The `+ traversal/hash` rows do extra
work and are reported separately. In this paired series, the enveloped Protobuf path encodes about
1.6 times faster, while TagBin decodes about 11% faster. The enveloped FlatBuffers path encodes
about 1.5 times faster and verified `UnPack` is about 1.5 times faster; the direct view is faster
still but returns references into the input buffer.

These are five alternating CPU-pinned Release runs of the synchronized TagBin compiler and the
pinned native libraries. The profiles do not benchmark read-edit-write preservation of unknown
fields or arbitrary dynamic values.

### Static corpus with nested type/version tags

This separate profile adds TagBin's nested `Row` identity and version to every payload record.
`static.schema.json` is the fixture mapping for the root UUID/version and row UUID/version. Each
Protobuf `TaggedStaticRow` stores the row UUID in a 16-byte `bytes type_id` field and its version in
a `uint32` field. Each FlatBuffers `TaggedStaticRow` stores them as a 16-element `ubyte` vector and
a `uint` field. These tags are ordinary payload fields in those formats; they are not built-in
record headers. The root UUID/version remain in the 48-byte envelope. The previous static profiles
are unchanged. Protobuf `TaggedStaticCorpus` is built once outside the timed encode loop; the
FlatBuffers builder constructs each table and type-ID vector during every encode.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin typed API | 76,759 | 100 µs (98–105) | 146 µs (145–148) |
| Protobuf nested tags, envelope + parse + tag checks | 71,092 | 71.199 µs (69.936–74.747) | 214.098 µs (211.611–217.948) |
| Protobuf nested tags, parse + field traversal/hash | 71,092 | same Protobuf encoder | 415.303 µs (411.804–427.060) |
| FlatBuffers nested tags, envelope + verify + `UnPack` + tag checks | 117,568 | 79.143 µs (78.443–84.673) | 123.220 µs (122.650–134.036) |
| FlatBuffers nested tags, verify + `UnPack` + traversal/hash | 117,568 | same FlatBuffers builder | 327.413 µs (322.954–365.991) |
| FlatBuffers nested tags, verify + direct table traversal/hash | 117,568 | same FlatBuffers builder | 221.773 µs (220.673–228.414) |

These are five process medians pinned to CPU 2, each using seven rounds of 80 operations. The
Protobuf record is prebuilt with all tags before encoding is timed. Decode timing includes wrapper
validation and CRC-32C, then Protobuf parsing plus checking every nested UUID/version or FlatBuffers
verification plus `UnPack` and the same tag checks. The extra hash rows traverse the decoded fields
and are labeled separately. FlatBuffers direct access verifies the document and hashes fields in
place without allocating owned rows. Parity and all field values are compared outside the timer.
In this paired series, Protobuf encodes about 1.4 times faster, while TagBin decodes about 1.5
times faster than Protobuf with nested tag checks. FlatBuffers encodes about 1.3 times faster and
verified `UnPack` is about 1.2 times faster. TagBin's document is about 8.0% larger than the tagged
Protobuf document and 34.7% smaller than the tagged FlatBuffers document in this corpus.
This profile measures
the cost of representing nested identity and version as payload fields in the external formats, not
a byte-for-byte match of their internal record framing.

Build the Swag runner from a scratch copy of its module, then run the native executable with both
fixtures. `SWAG_PATH` points it at this checkout's standard modules:

```sh
bench=$(mktemp -d /workspace/scratch/tagbin-benchmark.XXXXXX)
cp -a tools/benchmarks/serialization-benchmark/modules/tagbin "$bench/tagbin"
env SWAG_PATH="$PWD/bin" swc build --module "$bench/tagbin" --build-cfg release \
  --out-dir "$bench/out" --work-dir "$bench/work"
taskset -c 2 "$bench/out/tagbin" \
  "$PWD/tools/benchmarks/serialization-benchmark/static.corpus.json" \
  "$PWD/tools/benchmarks/serialization-benchmark/corpus.tagbin.bin"
```

Run the executable five times and record the median from each process for the table above. The
runner validates round trips and byte parity before timing; the generic `Value` corpus is built
outside its encode/decode timing loops.

### Rich any-value corpus

`corpus.json` and `corpus.expected.json` contain the same 500 rows plus string maps, opaque byte
payloads, and nested unknown values. `corpus.tagbin.bin` is generated by
`generate_tagbin_rich_fixture.py` from that canonical input and checked against the independent
Python reference implementation.

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin generic `Value` tree | 154,226 | 1,271 µs (1,250–1,397) | 2,547 µs (2,523–2,707) |
| Protobuf typed rows + `Struct`, exact envelope, parse only | 148,516 | 297.307 µs (288.867–313.748) | 1,027.300 µs (1,008.120–1,057.370) |
| FlexBuffers generic tree traversal | 188,622 | 2,090.592 µs (2,028.046–2,189.463) | 202.495 µs (194.866–205.759) |

The rich Protobuf model includes the root `format`, `version`, and `rows` envelope, maps opaque
bytes to native bytes, and retains `unknown` as `google.protobuf.Struct`. Its timed decode parses
the generated message but does not walk every field; full equality is checked before timing.
FlexBuffers traverses and hashes a generic tree without a schema. Its decode path is a direct
view, while TagBin builds an owned generic `Value` graph, so their decode timings do different
work. The FlexBuffers encode timing also includes converting the protobuf `Value` tree, including
base64 byte decoding and key sorting. TagBin's generic tree is already built before timing. These
are integration profiles with different conversion work, not an apples-to-apples builder-only
comparison. This paired series measures TagBin generic encoding about 4.3 times slower than the
Protobuf integration path; its decoder is about 2.5 times slower, while Protobuf's timed decoder
does not walk every field. TagBin uses 18.3% fewer bytes than FlexBuffers here. The FlexBuffers
builder includes protobuf-Value conversion while TagBin's `Value` tree is prebuilt, so their encode
times are not directly comparable. TagBin's owned-tree decode is about 12.6 times slower than
FlexBuffers' view traversal, which does not materialize an owned tree; a shared-arena `Value`
representation remains the next major optimization.

### Python binding size reference

`bench.py` and `bench_static.py` also measure the same fixtures through Python bindings. These runs
used Python 3.12.14, five rounds of 30 operations, `cbor2` 6.3.0, MessagePack 1.2.1, Protobuf 7.36.2,
and FlatBuffers 25.12.19. Each competitor call converts between the canonical JSON-compatible graph
and its native representation. Those Python timings are integration costs, not protocol or native-
language rankings. TagBin's native Swag timings are included for context only.

| Static 500-row payload | Bytes | Encode (ms/op) | Decode (ms/op) |
| --- | ---: | ---: | ---: |
| TagBin typed | 76,759 | 0.100 | 0.146 |
| MessagePack | 85,620 | 0.781 | 0.881 |
| CBOR | 85,195 | 2.099 | 1.519 |
| Protobuf static schema | 60,554 | 1.315 | 1.667 |
| FlatBuffers static schema | 102,072 | 31.531 | 12.531 |
| JSON | 186,158 | 2.330 | 2.905 |

The TagBin timing rows use the synchronized Release compiler at `98e1aeb6`; every other timing is
Python from the earlier binding run. Do not combine them into timing ratios. The size comparison is
useful: the tested CBOR and MessagePack encodings are about 11% larger than TagBin; Protobuf is
21% smaller and FlatBuffers is 33% larger.

| Rich 500-row any-value payload | Bytes | Encode (ms/op) | Decode (ms/op) |
| --- | ---: | ---: | ---: |
| TagBin generic `Value` tree | 154,226 | 1.271 | 2.547 |
| MessagePack | 154,096 | 4.832 | 6.816 |
| CBOR | 153,671 | 6.599 | 8.082 |
| Protobuf rows + `Struct` | 148,516 | 9.456 | 7.564 |
| FlexBuffers | 211,454 | 148.755 | 166.697 |
| JSON | 236,089 | 1.758 | 2.453 |

TagBin uses the synchronized Release compiler at `98e1aeb6`; the other timings in this table are
Python binding measurements. Python MessagePack and CBOR are within 0.4% of TagBin's encoded size on this fixture,
Protobuf is 3.7% smaller, and the Python FlexBuffers path is 37% larger. The FlexBuffers row includes recursive
conversion from the shared graph; do not compare its timing with TagBin's prebuilt `Value` tree.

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
| TagBin generic `Value` tree | 154,226 | 1,271 µs (1,250–1,397) | 2,547 µs (2,523–2,707) |
| FlatBuffers recursive union, envelope + verified `UnPack` only | 472,048 | 1,082.246 µs (1,071.548–1,110.003) | 1,439.620 µs (1,427.190–1,472.170) |
| FlatBuffers recursive union, verified `UnPack` + traversal/hash | 472,048 | same FlatBuffers object packer | 1,901.250 µs (1,834.840–1,934.020) |
| FlatBuffers recursive union, verified direct view + traversal/hash | 472,048 | same FlatBuffers object packer | 625.928 µs (623.087–667.344) |

These are medians of five paired CPU-pinned process runs, each with seven rounds of 80 operations.
On this fixture, TagBin's generic encode is about 1.2 times slower than FlatBuffers object packing,
while its document is about 67% smaller. The closest owned-result decode path is FlatBuffers
verified `UnPack only`, about 1.8 times faster than TagBin generic graph construction. With the
extra full-field traversal and hash, FlatBuffers is about 1.3 times faster. The direct view is about
4.1 times faster, but returns references into the input buffer instead of an owned dynamic graph.
Those measurements show that TagBin's generic decoder still has a substantial performance gap even
when FlatBuffers is given a recursive union. The profiles are still not identical: TagBin retains
arbitrary field IDs and unknown values in its wire representation, whereas the FlatBuffers union
and row layout are declared ahead of time. The fixture exercises null, boolean, floating-point,
string, array, map, and typed bytes; the schema additionally defines signed, unsigned, and dynamic
byte union arms.

After syncing to `72f3e441` and rebuilding the Release compiler, five CPU 2-pinned TagBin-only
process runs measured the current code paths. Each process used seven rounds of 80 operations; these
standalone medians are not paired with the native rows above:

| TagBin path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| Typed API, static corpus | 76,759 | 93 µs (92–100) | 154 µs (153–158) |
| Generic `Value`, static corpus | 76,759 | 370 µs (367–392) | 1,059 µs (1,021–1,101) |
| Generic `Value`, rich corpus | 154,226 | 1,303 µs (1,251–1,395) | 2,555 µs (2,466–2,624) |
| Direct `Encoder`/`Decoder`, static corpus | 76,759 | 99 µs (97–100) | 154 µs (152–159) |

Five additional alternating process pairs ran the TagBin Release compiler against the native
Protobuf and FlatBuffers runners on CPU 2. Both used seven rounds of 80 operations. The compiler
binary is from `72f3e441` and its runtime sources were refreshed from the final pushed `master`.
The native decode rows retain their work labels:

| Format and decode path | Bytes | Encode median (range) | Decode median (range) |
| --- | ---: | ---: | ---: |
| TagBin typed API, static corpus | 76,759 | 94 µs (93–104) | 162 µs (155–170) |
| Protobuf static generated message, parse only | 60,554 | 51.830 µs (51.555–53.227) | 156.557 µs (154.844–159.738) |
| FlatBuffers static builder, verified `UnPack` only | 102,072 | 51.925 µs (51.608–52.066) | 85.666 µs (83.789–93.455) |
| TagBin generic `Value`, rich corpus | 154,226 | 1,291 µs (1,270–1,324) | 2,562 µs (2,498–2,631) |
| Protobuf rows + `Struct`, parse only | 148,516 | 293.184 µs (286.338–296.970) | 994.877 µs (988.737–1,016.330) |
| FlexBuffers generic direct view | 188,622 | 2,038.780 µs (2,017.726–2,125.757) | 197.656 µs (196.475–200.657) |
| FlatBuffers recursive union, verified `UnPack` only | 472,048 | 1,105.755 µs (1,065.546–1,126.127) | 1,441.960 µs (1,421.990–1,499.650) |
| FlatBuffers recursive union, verified direct view | 472,048 | same FlatBuffers object packer | 628.685 µs (621.362–653.402) |

On the current static profile, TagBin typed encoding is about 1.8 times slower than both native
builders; its decode is within 4% of Protobuf parse-only and about 1.9 times slower than verified
FlatBuffers `UnPack`. On the rich profile, generic TagBin is about 4.4 times slower to encode than
Protobuf's integration path and about 1.2 times slower than FlatBuffers union packing. Its owned-tree
decode is about 2.6 times slower than Protobuf parse-only and 1.8 times slower than FlatBuffers
`UnPack`; the borrowed direct view is about 4.1 times faster. The direct view does not
materialize an owned graph, and FlatBuffers' declared recursive union is not schema-free.

### Generic scalar framing A/B

The generic writer now emits scalar payload lengths directly when it can know them before writing.
It no longer reserves ten bytes for the length varint and shifts each scalar payload afterward;
compound values still use backpatching. Five alternating CPU 2-pinned process pairs used the same
Release compiler binary and runner, with seven rounds of 80 operations per process. Encoded sizes
and round-trip checks were unchanged:

| Generic `Value` path | Baseline median (range) | Direct scalar header (range) | Pairs faster |
| --- | ---: | ---: | ---: |
| Static corpus, encode | 422 µs (413–460) | 400 µs (389–412) | 5/5 |
| Rich corpus, encode | 1,511 µs (1,403–1,593) | 1,355 µs (1,296–1,401) | 5/5 |

The encode medians improved by 5.2% on the static corpus and 10.3% on the rich corpus. These are
same-host local A/B measurements, not comparisons with other serializers. Scalar decode is
unchanged by this writer-only path.

### Generic varint decode A/B

TagBin's generic reader now handles one-byte varints directly and reads longer values from a
contiguous slice, while retaining the canonical-encoding and overflow checks. Five alternating CPU
2-pinned process pairs used the same Release compiler binary and runner, with seven rounds of 80
operations per process. Round-trip and byte-parity checks passed:

| Generic `Value` path | Baseline median (range) | Direct slice reader (range) | Pairs faster |
| --- | ---: | ---: | ---: |
| Static corpus, decode | 1,403 µs (1,330–1,823) | 1,087 µs (914–1,097) | 5/5 |
| Rich corpus, decode | 3,223 µs (2,858–3,685) | 2,752 µs (2,528–3,150) | 5/5 |

The decode medians improved by 22.5% and 14.6%. The rich-corpus ranges overlap; the candidate was
faster in every pair. These are local same-host measurements, not cross-format comparisons.

## Reproduce the compiled native runs

The build script verifies SHA-256 for the official Protobuf 36.2, Abseil 20250512.1, and
FlatBuffers 25.12.19 source archives, then builds the required libraries and code generators in
`/workspace/scratch` (override with `SCRATCH`). The source tags are available at the
[Protobuf releases](https://github.com/protocolbuffers/protobuf/releases) and
[FlatBuffers releases](https://github.com/google/flatbuffers/releases).

```sh
tools/benchmarks/serialization-benchmark/native/build_deps.sh
taskset -c 2 tools/benchmarks/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/benchmarks/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/benchmarks/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/benchmarks/serialization-benchmark/native/run_native.sh 7 80
taskset -c 2 tools/benchmarks/serialization-benchmark/native/run_native.sh 7 80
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
python3 -m pip install -r tools/benchmarks/serialization-benchmark/requirements.txt
python3 tools/benchmarks/serialization-benchmark/bench.py
python3 tools/benchmarks/serialization-benchmark/bench_static.py
```

The Python runners measure binding and conversion overhead as well as each format. They are
useful for fixture coverage and encoded sizes, but must not be used to rank compiled Swag against
compiled Protobuf or FlatBuffers.
