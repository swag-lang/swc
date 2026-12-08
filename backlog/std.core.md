# Core Backlog

This backlog covers `std/core`, measured against the standard libraries it competes with:
the Go standard library, the .NET base class library, Rust's `std` plus its de-facto crates, the
Python standard library, and Zig's `std`.

Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). This file keeps the evidence, investigations, and intended outcomes
owned by `bin/std/modules/core` together. [README.md](README.md) has the whole layout.


Read [design-swag-bin-modules](../.agents/skills/design-swag-bin-modules/SKILL.md) before
acting on an entry that proposes a boundary change. This file keeps the evidence and intended
outcomes owned by `core` together.

## Entries

### std.core.023 — No TAR container support

- Next: add streaming TAR reading and writing, with the supported metadata and extension
  variants stated.
- Done when: a streaming TAR reader and writer round-trip regular files, directories, and the
  declared metadata and extension variants, while malformed sizes and unsafe paths fail under
  explicit limits.
### std.core.024 — Time zones

- Evidence: `time` handles UTC and local. There is no IANA zone database, no historical
  offsets, and no DST rules for an arbitrary zone, so any application that schedules or displays
  times across regions is stuck at the boundary.
- Next: choose the zone-data source (platform database or embedded tzdata) and add a zone type
  that converts UTC to and from civil time for a named zone.
- Done when: a named IANA zone converts UTC and local civil times using historical offsets and
  daylight-saving rules, and tests cover transitions, ambiguous times, missing times, and
  unknown zones.

### std.core.019 — Unambiguous regular-expression captures replay the search

- Evidence: `src/text/regexp` finds the matching span with its automata, then uses the
  iterative backtracking engine for short-span capture recovery, with the Pike VM handling
  longer spans or exhausted backtracking budgets. Capture extraction therefore walks the
  pattern a second time.
- Next: identify patterns whose capture transitions are unambiguous and prototype capture
  extraction during one forward pass. Keep the bounded fallback for patterns outside that subset.
- Done when: the capture corpus returns identical groups and spans, ambiguous patterns retain
  the existing fallback, and interleaved measurements show the cost of the second walk removed.
- Related: std.core.020, std.core.030

### std.core.022 — No reusable ZIP reader and writer


- Evidence: Core exposes no ZIP container API. Swag Scope already owns a bounded reader in
  `bin/apps/modules/swagscope/src/viewers/archive/zip.swg`, including ZIP64 directory metadata, stored/Deflate
  extraction, CRC checks, and a 250,000-entry limit.
- Next: review and extract that reader into a reusable container boundary, migrate Scope to it,
  and add the missing writer with explicit supported formats and resource limits.
- Done when: owning round-trip and malformed-container tests cover the shared reader/writer
  and Scope uses that contract without a private ZIP parser.

### std.core.031 — Two atomic families, one of them Core's

- Evidence: `Core.Atomic` (`thread/atomic.swg`) is a namespace of `#[Swag.Inline]` wrappers
  over the `Swag.atom*` intrinsics, with about 220 uses in 26 files under `bin/`.
  `Swag.AtomicValue!{T}` (`bin/runtime/atomic.swg`) owns atomic storage and exposes the same
  operations as methods. The concurrency contract says one owner for each concurrency type
  family; there are two, and the runtime one is named `AtomicValue` because `Atomic` is already
  taken by the Core namespace in every file that writes `using Threading`.
- Next: decide which one the language keeps. Storage that only its own operations reach is the
  stronger contract, since it makes "no ordinary access beside an atomic one" checkable, so the
  likely answer is the runtime type, with `Core.Atomic` migrating to it and the runtime type
  taking the name `Atomic` once the namespace is gone. Count the call sites that atomically
  access a field of a larger structure, because those need the field itself to become an
  `AtomicValue` rather than a wrapper call on its address.
- Done when: one atomic family remains, its name is not a workaround, and no consumer reaches
  atomic storage through an ordinary pointer.
- Related: language.parallelism.001, language.parallelism.015

### std.core.025 — A dependency graph of tasks is written by hand

- Evidence: the runtime joins a group whose children can fail (the first error asks the others to
  stop), and waits for all or any of several typed tasks (`Swag.whenAll`, `Swag.whenAny`);
  H.264 reconstruction bands use such a group. What remains hand-made is a dependency between
  tasks: HEVC wavefront rows each wait for the row above to be two coding tree blocks ahead,
  through an array of `Sync.Event`s, a progress array and a shared failure flag. Nothing bounds
  how many children a group runs at once either.
- Next: decide whether a row that waits on its neighbour's progress is a task-graph edge, with
  cycle rejection, or a progress counter a task can wait on without occupying its worker; settle
  it against the dependency-graph workload in language.parallelism.001.
- Done when: HEVC wavefront decoding has no hand-made event array or failure flag, and its
  speed is measured against what it does today.
- Related: language.parallelism.002, language.parallelism.011, std.core.028

### std.core.028 — No asynchronous I/O contract

- Evidence: there is no shared asynchronous I/O contract for completion, cancellation, borrowed
  buffers, or scheduler integration.
- Next: implement awaitable I/O against language.parallelism.002's completion and task-lifetime rules,
  using runtime-owned operation, completion, and cancellation types. Keep the common operation
  contract independent of its first socket or file backend. Model
  immediate completion, failed registration, cancellation racing completion, partial transfer,
  late callbacks, and shutdown. A stop request or expired deadline is not native completion.
- Done when: a fake backend and one real backend demonstrate exactly one terminal completion
  and retain buffers, request records, and callbacks until the backend is finished with them;
  owning I/O consumers use the common runtime without private task or cancellation machinery.
- Related: language.parallelism.002, std.core.025, std.net.004

### std.core.030 — Compiling a regular expression makes many separate allocations

- Evidence: after byte-set accounting and lazy automaton construction, the remaining cost of
  compiling a small pattern is suspected to be allocation count, but it has not been isolated
  from parsing and program construction in a current profile.
- Next: count allocations and bytes per compiled pattern, then test whether co-locating the
  immutable program data improves compilation without retaining unused automata or excess memory.
- Done when: that attribution is reproducible and the allocation design is either improved
  with equal matching behavior or retained for a measured reason.
- Related: std.core.019

### std.core.020 — Unicode scripts and most derived properties are missing

- Intent: `\p{...}` should name the scripts and the common derived properties, not only the
  handful of general categories the Unicode tables in `core` happen to carry.
- Where it stands: `\p{L}`, `\p{Ll}`, `\p{Lu}`, `\p{Lt}`, `\p{N}`, `\p{Nd}`, `\p{S}`,
  `\p{Sm}` and `\p{Z}` work, negated by `\P`. `\p{Greek}`, `\p{Han}`, `\p{Alphabetic}` and
  the rest fail to compile; `White_Space` is already supported. The engine itself needs nothing new: a property is a set of scalar
  intervals, and the compiler already turns any such set into a UTF-8 automaton.
- Next: the interval tables. `Unicode` ships general-category tables ported from Go;
  scripts would be another table of the same shape, generated the same way, and the property
  lookup in `RuneClass.unicodeProperty` is one more `switch` arm per table.
- Done when: the script names of UAX #24 resolve, a test matches text in two scripts, and the
  tables are generated rather than hand-written.
- Related: std.core.019
### std.core.036 — Move the regex program and syntax nodes to tagged unions after measuring

- Evidence: `Regex.Inst` ([program.swg](../bin/std/modules/core/src/text/regexp/program.swg))
  shares `next` across kinds and keeps `lo`, `hi`, `assertion`, `alt` and `slot` meaningful for one
  kind each; `Regex.Node` and `Regex.Prefilter` are wide structs commented form by form. They sit
  on the hot paths of every regex engine.
- Next: prototype `Inst` as `next` beside a union tagged by `InstKind`, compare the generated
  loops in the existing regex engine on representative search inputs. Check instruction
  counts and data layout before migrating.
- Done when: the regex types state their forms as tagged unions and paired measurements
  preserve search performance, or the measurement rejects the change and this entry is
  removed.
- Related: language.design.055.

### std.core.037 — Format.toString ignores arguments its format does not use

- Evidence: `Format.append` asserts when a placeholder has no value but silently ignores unused
  values. `Format.checkFormat` is not called and counts every non-escaped percent sign as a separate
  value, which would reject supported indexed or repeated placeholders such as
  `%{#0} and %{#0} again`. The formatter already supports zero-padded fields: `"%{04}"` with `7`
  writes `"0007"` in its functional test.
- Next: define argument-use rules for sequential, indexed, reordered, and repeated placeholders,
  then validate literal formats at compile time and dynamic formats with an assertion without
  rejecting supported indexed reuse.
- Done when: mismatched placeholder and value use is reported, indexed and repeated references
  remain valid, and tests cover both format paths.

### std.core.038 — TagBin stores an enum by its rank, which ties stored data to declaration order

- Evidence: `serialization/tagbin/typed.swg` identifies an enum by its underlying type and writes its
  value, which for an ordinary enum is the rank of its case. Inserting, reordering or removing a
  case changes the meaning of every stored value: Swag Capture had to put
  `LibraryContentFilter.Animations` last instead of where the filter menu shows it, and
  `EditorLanguage` warns that "the order is the stored one". Application states, capture documents
  (`CaptureMedia`, `CaptureSourceKind`, `FormSubKind`) and options all store enums this way.
- Next: give TagBin a policy for enums: write a stable identity of the case, such as a CRC of its
  name (overridable by an attribute for a renamed case), read it back to the matching case, and
  keep reading the value written by earlier versions; `#[Swag.EnumFlags]` and enums with explicit
  values that are a wire format (`TagBin` flags) keep their value.
- Done when: inserting or reordering cases of a stored enum reads earlier files back to the same
  cases, a renamed case can keep its identity, and unknown identities are reported rather than
  mapped to a wrong case, with tests at the serializer boundary.

### std.core.041 — Make file transfer roles and replacement explicit

- Evidence: [`File.move` and `File.duplicate`](../bin/std/modules/core/src/filesystem/file.swg)
  take two strings in destination-first order and replace an existing destination. Swapping
  paths still type-checks. `duplicate` reads the source and writes directly to the destination.
- Next: define explicit source and destination roles and an explicit replacement policy.
  Specify same-file and cross-filesystem behavior, and how copying publishes a complete
  replacement. Migrate callers by the role each argument already plays. Evaluate a request
  record with named, required fields if the language keeps named arguments optional.
- Done when: callers express both roles and the collision policy. Tests on Linux and Windows
  cover refusing to replace an existing or concurrently created destination, preserving the
  old destination on a failed replacement copy, same-file calls, and cross-filesystem moves.
- Related: compiler.query.003. The `#[Swag.Named]` parameter attribute now exists for the source and destination roles.

---

### std.core.042 — Packed numeric lane conversion is incomplete

- Next: complete signed and unsigned integer-to-float, the float-to-integer directions beyond
  the existing four-lane `f32` to `s32` truncation, and widening/narrowing numeric conversions
  distinct from bit reinterpretation and saturating pack.
- Cost of the gap: the JPEG encoder converts colour with packed 16.16 arithmetic but its forward
  transform reads floats, and with no `s32` to `f32` lane conversion the samples have to land in a
  `s16` staging array that the transform then converts one lane at a time.
- Done when: every legal 128-bit conversion has specified overflow/NaN behavior, constant and
  runtime coverage, idiomatic hardware lowering, and wider equivalents where the target supports
  them.
- Related: std.pixel.042, std.pixel.image.054, std.pixel.043.

### std.core.043 — Vector tails require scalar cleanup

- Next: add masked load/store and partial load/store operations with an explicit valid-lane mask,
  defined non-faulting behavior, and efficient baseline lowering when native masks are unavailable.
  `Core.Math.Simd` also ships `storeLow4` and `storeLow8` with no load counterpart, so 4x4 and 8x8 block kernels need padded storage for a full load or explicit scalar partial
  loads. A masked or partial API must make those preconditions explicit.
- Done when: arbitrary byte counts can be processed without reading or writing outside the
  slice, sanitizer-style guard-page tests cover both ends, and AVX-512 uses native masks.
- Related: compiler.codegen.020, std.core.048, std.video.019, std.pixel.040.

### std.core.044 — Gather supports one shape; scatter, compress and expand are absent

- Evidence: `Swag.vecGather` / `Math.Simd.gather` support only `s32` lanes with `u32x4`
  indices, lowered to AVX2 `vpgatherdd`. Scatter, compress and expand have no surface. The
  earlier gather timings were taken while the SIMD wrappers were still cross-module calls,
  so they do not establish the operation's cost. They are not evidence behind the
  gather-driven rejections in std.pixel.image.054 and std.video.018 either.
- Next: time the inlined `vpgatherdd` against scalar lane loads on a hot-LUT
  microbenchmark and in one consumer, then specify bounds and aliasing semantics for
  indexed loads/stores and mask compaction/expansion, with a cost model allowed to pick
  scalar lane operations.
- Done when: bounds and aliasing semantics are explicit, AVX2 gather and AVX-512 scatter/
  compress/expand are encoded, and the fallback never performs an invalid masked access.
- Related: compiler.codegen.020, std.pixel.image.053, std.pixel.image.056, std.gui.pdf.044.

### std.core.045 — Packed memory access has no alignment or cache policy

- Next: add aligned load/store assertions or hints, broadcast loads, and non-temporal stores.
  `Swag.prefetch` already hints a read into every cache level (`prefetcht0`), never faults and is
  a no-op where a target has no such instruction; a locality or write-intent variant belongs here
  once a consumer measures a need for it.
- Done when: alignment violations are diagnosed or guarded as declared, large copy/fill and
  image-row benchmarks establish thresholds for streaming access, and ordinary unaligned access
  remains the default portable operation.
- Related: platform.portability.103, std.pixel.040, std.pixel.043.

### std.core.047 — Vector rounding and transcendental families remain incomplete

- Evidence: vector sqrt, floor, ceil, trunc, abs, min/max, mul-add, sign, copysign, saturate and
  lerp already have public wrappers in `math/simd.swg`.
- Next: add vector `round`, reciprocal/reciprocal-square-root policy, exp, log, pow, and the
  trigonometric family with documented accuracy tiers instead of treating absent machine
  instructions as a permanent reason to keep callers scalar.
- Done when: error bounds, exceptional values, determinism policy, and scalar/vector parity are
  tested, and benchmarks justify the chosen polynomial/table implementations.
- Related: std.pixel.042, std.truetype.022, std.gui.pdf.044.

### std.core.048 — UTF-8 validation still lacks a profitable packed fast path

- Next: improve `isValid` beyond its current 8-byte scalar ASCII scan; a direct U8x16 bitmask
  path measured 20.76 to 20.42 GiB/s and was rejected.
- Done when: malformed boundaries and arbitrary tails match the scalar implementation and an
  ASCII-heavy benchmark improves rather than only replacing the load width.
- Related: std.core.043, compiler.optimization.138.

### std.core.049 — Vector4 and Pixel.Color do not use their native packed shape

- Next: implement component arithmetic, min/max, abs, floor/ceil, lerp, clamp, dot/length support,
  and reusable color arithmetic through `F32x4`/packed bytes without changing floating semantics;
  do not wrap the current scalar operators directly, which measured 321 to 637 ms in a Release
  array-arithmetic benchmark because the backend already vectorizes their contiguous form better.
- Done when: public math/color tests cover NaN, signed zero, normalization thresholds, rounding,
  and aliasing, and renderer/filter consumers measure a gain rather than only fewer source lines.
- Related: std.core.042, std.core.047, std.pixel.043.

### std.core.050 — NumericArray cannot specialize legal packed geometries

- Next: specialize generic equality, arithmetic, fill, copy, and mul-add when the instantiated
  element/count/operator combination has supported packed semantics.
- Done when: specialization is compile-time selected, unsupported shapes remain scalar, and
  generated-code tests prove no hidden conversion or temporary array.
- Related: compiler.codegen.019, std.core.042.

### std.core.054 — SHA-1, SHA-256, and MD5 have no multi-buffer kernels

- Next: add batch APIs or internal batching that process independent message blocks across lanes,
  instead of attempting to vectorize one recurrence-dependent stream.
- Done when: one- through lane-width batches preserve streaming/finalization semantics, fall
  back for a single stream, and improve aggregate hashing throughput.

### std.core.055 — Use one contract for a normal lookup miss

- Evidence: [`HashTable.find`](../bin/std/modules/core/src/collections/hashtable.swg#L811)
  asserts on a missing key, while [`Regexp.find`](../bin/std/modules/core/src/text/regexp/regexp.swg#L231)
  returns a flag and span and changes capture state. UTF-8 index searches can return
  `Swag.U64.Max`. A caller guessing from the names can mishandle absence or mutate state.
- Next: normalize the Core collection, regex and text search families. Make normal absence
  explicit in the result, name required-presence operations separately, and expose when a
  search updates capture state. Choose a representation that cannot expose an unchecked
  span or index for a miss. Test empty input and an empty successful match separately.
- Done when: the same operation vocabulary predicts the miss, ownership and mutation
  contract across the audited families, and a miss cannot be consumed as a valid result.
- Related: language.design.053, language.design.055.

### std.core.056 — Evolve TagBin into a portable, extensible value format

- Evidence: the independent Python reference and the Core TagBin codec share golden vectors
  for the portable envelope, stable IDs, length-delimited values, resource limits, and
  unknown-value relay. Capture documents and application state use SCC around TagBin metadata,
  with large pixel payloads in separate SCC blocks. The wire major remains 2. A five-process,
  same-compiler benchmark on the 500-row static corpus measures the optimized generic `Value`
  path at 384/1,483 µs encode/decode versus 91/151 µs for the typed API; the generic rich corpus
  is 1,491/4,372 µs. A newer tagged payload union uses 88 bytes per `Value`, down from 336, and
  keeps the generic rich corpus at 1,361/2,529 µs. In five CPU-pinned alternating runs, decode
  improves 33.7% on the static corpus and 47.0% on the rich corpus; rich encoding improves 6.3%.
  Direct placement improves focused decoder medians 5.5% for 10,000 packed binary32 values and
  16.6% for 5,000 packed text values.
  Core tests exercise opaque relay for every unassigned value-kind tag from 13 through 255,
  excluding the assigned packed-array tag. Core and Python reference tests cover canonical ordering
  for heterogeneous map keys, including every Value kind.
- The map profile with mixed key types measures 37.0% faster encoding after moving key encodings
  from temporary buffers per key into shared storage; wire bytes are unchanged.
- Reusing the existing short-ASCII UTF-8 check in the generic reader improved the static and rich
  generic decode medians by 2.2% and 3.6% in five alternating CPU-pinned pairs. Typed and direct
  paths showed no stable change; the benchmark ranges overlap.
- After syncing and rebuilding the Release compiler at `98e1aeb6`, five CPU 2-pinned processes
  alternated TagBin and native-library benchmarks on the same host. The five-run medians are
  367/1,030 µs for generic static, 1,271/2,547 µs for generic rich, and 100/146 µs for typed
  static encode/decode. A fresh ten-process map run measured 199 µs for text keys and 231 µs for
  mixed keys. On the typed static corpus, TagBin encodes about 1.9 times slower than Protobuf
  and FlatBuffers, but decodes about 8% faster than Protobuf parse-only; verified FlatBuffers
  `UnPack` is about 1.7 times faster than TagBin. Generic rich decode is about 2.5 times slower
  than the Protobuf parse path and 1.8 times slower than FlatBuffers `UnPack`, though those paths
  use different output models. Shared Python/Swag golden coverage checks
  map-key identity for signed zero and distinct NaN payload bits; duplicate encoded NaN keys fail
  in the encoder and decoder in both references.
- After syncing to `72f3e441` and rebuilding Release, five TagBin-only CPU-pinned runs measured
  93/154 µs typed static, 370/1,059 µs generic static, and 1,303/2,555 µs generic rich encode/decode.
  These are standalone current-code medians and are not paired with the native-library comparison.
- Five alternating native pairs with the Release compiler and the final refreshed runtime measured
  94/162 µs typed static and 1,291/2,562 µs generic rich encode/decode. Typed encoding is about 1.8
  times slower than the native builders; generic rich encoding and owned-tree decode are about 4.4
  and 2.6 times slower than the Protobuf integration path, while a FlexBuffers borrowed-view decoder
  is about 13 times faster. The comparison profiles materialize different output models.
- After refreshing the compiler's runtime from the final pushed `master`, five CPU-pinned map runs
  measured 196 µs for 1,000 text keys and 229 µs for 1,000 mixed keys.
- Reserving the known map sort-array counts and the mixed-key buffer minimum improved the median
  paired encode time by 3 µs for text maps and 6 µs for mixed maps under the synchronized compiler;
  the candidate was faster in 17/20 and 18/20 CPU-pinned pairs. The microprofile ranges overlap, so
  this remains a small allocation reduction, not a broad throughput claim.
- Five same-compiler A/B pairs of the full rich corpus measured generic encoding at 1,360 → 1,263 µs
  (7.1% faster, candidate faster in all pairs); the output size remained 154,226 bytes. The typed
  static path's encode/decode medians moved from 97/155 to 94/150 µs and were faster in four of five
  pairs. This suggests the reserve also helps real nested maps without harming the typed path.
- After syncing and rebuilding Release at `e62eb1ad`, packed-array decode seeds the known homogeneous
  item kind once before filling its reserved `Value` array. Ten CPU-pinned alternating runs decoding
  a record with 10,000 packed signed values measured a 358.5 µs baseline median (321–389) and a
  333.5 µs candidate median (305–397); the candidate was faster in eight of ten pairs. Five earlier
  full-corpus pairs were inconclusive. Ten fresh alternating corpus runs then measured generic
  static decode at 994 → 936 µs (5.8% faster, candidate faster in eight of ten pairs); rich decode
  measured 2,694 → 2,753.5 µs with overlapping ranges. Treat the gain as concentrated on packed
  arrays, not a broad improvement to every generic decode workload.
- Packed signed and unsigned array varints now read from one borrowed payload slice through a local
  cursor, avoiding a `ByteStream` view/position update for every item. After the same compiler sync,
  ten CPU-pinned pairs on 10,000 packed signed values measured 313.5 → 225.5 µs (28.0% faster,
  candidate faster in all pairs). Five full-corpus pairs measured static generic decode at 963 →
  876 µs (9.0% faster, candidate faster in four of five) and rich decode at 2,863 → 2,772 µs
  (3.2% faster, candidate faster in four of five). The focused Core TagBin suite passes with
  malformed truncated, noncanonical, and overflowing packed varints covered.
- Reuse that slice-cursor varint path for standalone signed and unsigned generic values too, so the
  decoder avoids opening a one-use `ByteStream` for each integer node. Ten alternating runs on a
  record with 10,000 mixed signed/unsigned scalar pairs measured 3,341.5 → 2,798 µs decode (16.3%
  faster, candidate faster in all ten pairs). Five full-corpus pairs showed overlapping static and
  rich decode ranges; keep the claim scoped to scalar-heavy values.
- Text-only map encoding now detects keys that are already in canonical wire order and writes them
  directly, avoiding the temporary order array and sort. Ten CPU-pinned map runs with 1,000 sorted
  text keys measured 176.5 → 102.5 µs encode (42% faster, candidate faster in all ten); mixed-map
  medians remained within measurement noise. Five full-corpus pairs measured rich generic encoding
  at 1,485 → 1,342 µs (9.6% faster, candidate faster in all five), with identical document bytes.
- Legacy generic arrays now track homogeneous item kind in the decoder and emplace decoded values
  into their reserved buffer without per-item initialization or public append checks. Ten
  CPU-pinned same-compiler Release pairs against the previous master measured generic static
  decode at 813 → 794.5 µs (2.3% faster, candidate faster in six of ten) and rich decode at
  2,569 → 2,451 µs (4.6% faster, candidate faster in seven of ten). Rich encode moved 3.8% faster
  at the median but candidate wins were split five to five; static encode was unchanged within
  noise. The benchmark round-trips the document and focused TagBin tests pass.
- Generic map key sorting now delegates the common prefix comparison to `Memory.compare`. The
  tracked long-prefix case uses 1,000 32-byte binary keys with a shared 30-byte prefix in reverse
  order. Ten CPU-pinned same-compiler Release pairs after the latest compiler sync measured
  458.5 → 199 µs encode (56.6% faster, candidate faster in all ten) and 193.5 → 187 µs decode
  (3.4% faster, candidate faster in seven of ten) for 37,931-byte documents. The standard
  1,000-entry mixed-key map measured 237.5 → 224.5 µs encode (5.5% faster, candidate faster in
  seven of ten); mixed-map decode was unchanged within noise. Keep the strongest claim scoped to
  long keys with shared prefixes. The post-sync codec suite passes.
- Packed float and bool writers reserve the complete payload and store it directly. The checked-in
  `tagbin-packed-arrays` profile checks exact decode/re-encode bytes and times arrays of 10,000
  values. With the compiler at `f214c1d7`, ten alternating CPU-pinned Release pairs measured bool
  encoding at 32.5 → 20 µs for 1,308 bytes (38.5% lower, candidate faster in all ten). Packed
  floats showed 23 → 23 µs for `f32` and 29 → 28.5 µs for `f64`, with overlapping ranges; the
  compiler now optimizes the earlier ByteStream path to the same level. On the previous compiler,
  direct float stores had reduced `f32` and `f64` medians by 56% and 52%. Keep the measurable claim
  scoped to large homogeneous bool arrays, and the float profile as a compiler-sensitive check.
  The focused TagBin codec, fast-path, schema, interop, and interface-array test files pass. The
  codec tests also check bool counts 1, 7, 8, 9, 15, 16, and 17 around the byte and tail boundary.
- Next: prototype a shared arena for generic text, bytes, and child storage. FlexBuffers traverses
  the rich corpus in about 202 µs through a borrowed view, while TagBin takes about 2,547 µs to
  construct an owned tree; these paths do different work, and a borrowed generic view is a separate
  capability gap. Scalar writes now use their known payload lengths directly, and generic varints
  use a direct slice reader. Five CPU-pinned A/B pairs replacing ten-byte compound-length
  reservations with one-byte reservations showed no stable end-to-end gain, so retain that path
  while prioritizing the arena. Then define compression and type/field registry policies and decide
  whether adapters need numeric equality in addition to TagBin's exact width-and-bit float identity.
- Done when: independent implementations pass the same golden and unknown-value round-trip
  corpus, malformed lengths and resource limits are covered, SCC readers can inspect and
  preserve unfamiliar payload chunks, and benchmarks report size and throughput for compact,
  nested, large-binary, and evolving-schema corpora.
- Related: std.core.038, app.capture, app.scope.binary

### std.core.057 — Clear keyed BLAKE3 batch state

- Evidence: `blake3BatchCvs` accepts the key by value and builds vector `cv` and `message` locals
  without clearing them before return. The keyed `pushLeafBatch` and `blake3HashBatches` callers
  pass `Blake3.key`; Release codegen for the four-lane helper has a 2,584-byte frame containing
  key-derived state and no wipe. `computeKeyed` also keeps parsed key words in a local.
- Next: keep keyed batch state in explicit scratch whose full extent is cleared, remove unnecessary
  by-value key copies, then audit generated frames and spills for every keyed batch caller.
- Done when: keyed BLAKE3 leaves no key or key-derived state outside proven wipes, exact known-vector
  and keyed streaming tests pass in JIT and native modes, and the keyed bulk path has no material
  performance regression.

### std.core.058 — Let the zero-timeout `waitFor` test wait on time, not on a yield count

- Evidence: the third test of `tests/cases/functional/thread/thread.waitfor.swg` polls
  `thread.waitFor` with a zero timeout at most 10,000 times, with a `Thread.yield` between polls,
  and requires the empty thread to have finished by then. On a 4 vCPU Linux host busy with two
  compiler builds, one `tools/linux-tests.py std --build-cfg release` run failed there
  ("finished", line 75); the next run of the same compiler passed 11/11 stages.
- Next: bound the polling loop by elapsed time (a few seconds) instead of a yield count, keeping the
  zero-timeout call as the one under test.
- Done when: the test keeps checking that a zero-timeout `waitFor` reports a finished thread, and
  it no longer depends on how many yields the scheduler grants under load.
