# Core Backlog

This backlog covers `std/core`, measured against the standard libraries it competes with:
the Go standard library, the .NET base class library, Rust's `std` plus its de-facto crates, the
Python standard library, and Zig's `std`.

Compiler issues belong in [std.compiler.md](std.compiler.md). Language changes belong in
[language.design.md](language.design.md). This file keeps the evidence, investigations, and intended outcomes
owned by `std/modules/core` together. [README.md](README.md) has the whole layout.


Read [design-swag-bin-modules](../.agents/skills/design-swag-bin-modules/SKILL.md) before
acting on an entry that proposes a boundary change.

## Entries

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

### std.core.022 — No ZIP writer

- Evidence: `Core.Compress.Zip` reads ZIP and ZIP64 archives but writes none. `Usd.writePackage`
  in Prism writes its own stored-only records.
- Next: add a writer over the same records, with its supported formats and resource limits stated,
  and give USDZ its aligned stored layout through it.
- Done when: owning round-trip tests cover the writer and reader together, and Prism keeps no
  private ZIP record encoder.

### std.core.023 — No streaming TAR reader and no TAR writer

- Evidence: `Core.Compress.Tar.Reader` walks a whole archive held in memory, so a large compressed
  TAR must be decompressed first. Core writes no TAR.
  [Apache Commons Compress format model](https://commons.apache.org/proper/commons-compress/)
- Next: add reading over a byte source and writing, with the supported metadata and extension
  variants stated. Keep filters such as gzip and zstd independent of TAR entry traversal.
- Done when: a streaming TAR reader and writer round-trip regular files, directories, and the
  declared metadata and extension variants, while malformed sizes and unsafe paths fail under
  explicit limits.
- Related: app.scope.archive.001, app.scope.archive.003, std.core.062

### std.core.024 — Time zones

- Evidence: `time` handles UTC and local. There is no IANA zone database, no historical
  offsets, and no DST rules for an arbitrary zone, so any application that schedules or displays
  times across regions is stuck at the boundary.
- Next: choose the zone-data source (platform database or embedded tzdata) and add a zone type
  that converts UTC to and from civil time for a named zone.
- Done when: a named IANA zone converts UTC and local civil times using historical offsets and
  daylight-saving rules, and tests cover transitions, ambiguous times, missing times, and
  unknown zones.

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

### std.core.031 — Two atomic families, one of them Core's

- Evidence: `Core.Atomic` (`thread/atomic.swg`) is a namespace of `#[Swag.Inline]` wrappers
  over the `Swag.atom*` intrinsics, with about 220 uses in 26 files in the Swag workspaces.
  `Swag.AtomicValue!{T}` (`runtime/atomic.swg`) owns atomic storage and exposes the same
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

### std.core.036 — Move the regex program and syntax nodes to tagged unions after measuring

- Evidence: `Regex.Inst` ([program.swg](../std/modules/core/src/text/regexp/program.swg))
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

- Evidence: [`File.move` and `File.duplicate`](../std/modules/core/src/filesystem/file.swg)
  take two strings in destination-first order and replace an existing destination. Swapping
  paths still type-checks. `duplicate` reads the source and writes directly to the destination.
- Next: define explicit source and destination roles and an explicit replacement policy.
  Specify same-file and cross-filesystem behavior, and how copying publishes a complete
  replacement. Migrate callers by the role each argument already plays. Evaluate a request
  record with named, required fields if the language keeps named arguments optional.
- Done when: callers express both roles and the collision policy. Tests on Linux and Windows
  cover refusing to replace an existing or concurrently created destination, preserving the
  old destination on a failed replacement copy, same-file calls, and cross-filesystem moves.
- Related: std.compiler.057. The `#[Swag.Named]` parameter attribute now exists for the source and destination roles.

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
- Related: std.compiler.082, std.core.048, std.video.019, std.pixel.040.

### std.core.044 — Gather supports one shape; scatter, compress and expand are absent

- Evidence: `Swag.vecGather` / `Math.Simd.gather` support only `s32` lanes with `u32x4`
  indices, lowered to AVX2 `vpgatherdd`. Scatter, compress and expand have no surface. The
  earlier gather timings were taken while the SIMD wrappers were still cross-module calls,
  so they do not establish the operation's cost. They are not evidence behind the
  gather-driven rejections in std.pixel.image.054 either.
- Next: time the inlined `vpgatherdd` against scalar lane loads on a hot-LUT
  microbenchmark and in one consumer, then specify bounds and aliasing semantics for
  indexed loads/stores and mask compaction/expansion, with a cost model allowed to pick
  scalar lane operations.
- Done when: bounds and aliasing semantics are explicit, AVX2 gather and AVX-512 scatter/
  compress/expand are encoded, and the fallback never performs an invalid masked access.
- Related: std.compiler.082, std.pixel.image.053, std.pixel.image.056, std.gui.pdf.044.

### std.core.045 — Packed memory access has no alignment or cache policy

- Next: add aligned load/store assertions or hints, broadcast loads, and non-temporal stores.
  `Swag.prefetch` already hints a read into every cache level (`prefetcht0`), never faults and is
  a no-op where a target has no such instruction; a locality or write-intent variant belongs here
  once a consumer measures a need for it.
- Done when: alignment violations are diagnosed or guarded as declared, large copy/fill and
  image-row benchmarks establish thresholds for streaming access, and ordinary unaligned access
  remains the default portable operation.
- Related: platform.portability.103, std.pixel.040, std.pixel.043.

### std.core.047 — Complete packed reciprocal and transcendental operations

- Evidence: `math/simd.swg` already exposes packed `round` for `F32x4` and `F64x2`, alongside
  sqrt, floor, ceil and truncation.
- Next: specify packed reciprocal and reciprocal square root, then implement exp, log, pow and
  the trigonometric family in the shapes that consumers can use, with documented accuracy tiers.
- Done when: error bounds, exceptional values, determinism policy, and scalar/vector parity are
  tested, and benchmarks justify the chosen polynomial/table implementations.
- Related: std.pixel.042, std.truetype.022, std.gui.pdf.044.

### std.core.048 — UTF-8 validation still lacks a profitable packed fast path

- Next: improve `isValid` beyond its current 8-byte scalar ASCII scan; a direct U8x16 bitmask
  path measured 20.76 to 20.42 GiB/s and was rejected.
- Done when: malformed boundaries and arbitrary tails match the scalar implementation and an
  ASCII-heavy benchmark improves rather than only replacing the load width.
- Related: std.core.043, std.compiler.080.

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
- Related: std.core.042.

### std.core.054 — SHA-1, SHA-256, and MD5 have no multi-buffer kernels

- Next: add batch APIs or internal batching that process independent message blocks across lanes,
  instead of attempting to vectorize one recurrence-dependent stream.
- Done when: one- through lane-width batches preserve streaming/finalization semantics, fall
  back for a single stream, and improve aggregate hashing throughput.

### std.core.055 — Use one contract for a normal lookup miss

- Evidence: [`HashTable.find`](../std/modules/core/src/collections/hashtable.swg#L811)
  asserts on a missing key, while [`Regexp.find`](../std/modules/core/src/text/regexp/regexp.swg#L231)
  returns a flag and span and changes capture state. UTF-8 index searches can return
  `Swag.U64.Max`. A caller guessing from the names can mishandle absence or mutate state.
- Next: normalize the Core collection, regex and text search families. Make normal absence
  explicit in the result, name required-presence operations separately, and expose when a
  search updates capture state. Choose a representation that cannot expose an unchecked
  span or index for a miss. Test empty input and an empty successful match separately.
- Done when: the same operation vocabulary predicts the miss, ownership and mutation
  contract across the audited families, and a miss cannot be consumed as a valid result.
- Related: language.design.053, language.design.055.

### std.core.056 — Reduce owned TagBin decode cost and settle extension policies

- Evidence: FlexBuffers traverses the rich corpus in about 202 µs through a borrowed view;
  TagBin took about 2,547 µs to construct an owned tree. These benchmarks measure different work.
- Next: prototype shared storage for generic text, bytes, and children, and measure a borrowed
  generic view separately. One-byte compound-length reservations showed no stable gain. Decide
  compression and type/field registries and whether adapters need numeric equality beside exact
  float width-and-bit identity.
- Done when: compact, nested, large-binary and evolving-schema benchmarks report size and
  throughput; independent golden and unknown-value round trips, malformed lengths and limits,
  and SCC unfamiliar-chunk preservation remain covered.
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

### std.core.060 — Expose Unicode normalization and text boundaries

- Evidence: `Core.Utf8` searches by byte, rune or simple case folding. It has no normalization
  or general grapheme, word and sentence boundary iterator. [ICU boundary analysis](https://unicode-org.github.io/icu/userguide/boundaryanalysis/), [Unicode normalization](https://www.unicode.org/reports/tr15/)
- Next: generate versioned Unicode data and expose explicit normalization and boundary iterators
  over UTF-8. Define the byte-index and invalid-input rules and keep byte-exact search available.
- Done when: official normalization and segmentation test data pass, and callers can map
  boundaries to original byte offsets across combining marks, emoji sequences and line breaks.
- Related: std.core.020

### std.core.061 — Read dynamic JSON from bounded streams with source positions

- Evidence: `Serialization.Read.Json.startRead` requires a contiguous input slice and populates
  object-member ranges for typed reads. Scope's JSON and JSON Lines plan needs a reusable token
  or event reader carrying byte ranges and per-record diagnostics. [Serde JSON streaming deserializer](https://docs.rs/serde_json/latest/serde_json/struct.StreamDeserializer.html)
- Next: define an incremental reader over `ByteSource` with bounded nesting, token and record
  sizes, source offsets, and an explicit duplicate-key and numeric-lexeme policy for inspection.
- Done when: documents and JSON Lines can be traversed without retaining the whole source,
  boundaries inside strings and numbers survive chunking, and an invalid record has a precise
  position and a documented continuation rule.
- Related: app.scope.json.001

### std.core.062 — Stream gzip and Zstandard between bounded byte sources and sinks

- Evidence: Core's gzip reader verifies concatenated members and exposes each member's encoded
  boundaries and checksum. Zstandard supports concatenated and skippable frames. Both readers
  take an input slice and accumulate output. The underlying raw Deflate decoder can read and write
  bounded chunks for ZIP verification.
  [Zstandard streaming API](https://github.com/facebook/zstd/blob/dev/lib/zstd.h)
- Next: expose incremental input and output with member/frame boundaries, sizes, checksum
  results, output/window ceilings and cancellation. Reuse the same decoder state in the slice APIs.
- Done when: small chunks split headers, trailers and compressed blocks without changing
  results. Multi-member streams reach a sink using bounded memory and report the first failed
  member without retaining an unbounded allocation.
- Related: app.scope.archive.001, app.scope.archive.003, std.core.023

### std.core.063 — Resolve preset compression dictionaries explicitly

- Evidence: `Zlib`, `Lz4` and `Zstd` reject frames that declare a required preset dictionary.
  Zstandard's reference API can attach a dictionary to a decode context and states its
  ownership rules. [Zstandard dictionary API](https://github.com/facebook/zstd/blob/dev/lib/zstd.h)
- Next: define an optional caller-provided dictionary and its lifetime, then implement a tested
  decode path for one format. Require positive identity checks where the frame identifies it.
- Done when: the same fixture distinguishes an absent dictionary, an incorrect dictionary
  and successful decoding, with fixed memory and decoded-output limits. Dictionary-free
  decoding continues to work with no dictionary configuration.
- Related: std.core.062

### std.core.064 — Complete the task graph for frame and streaming work

- Evidence: `Core.Threading.TaskGraph` builds a graph of jobs with edges, lets a running job spawn
  jobs according to its load (they complete before its successors start), for the pool or for
  the thread that started the graph (`spawnCaller`), pins a job to a
  `Swag.Executor`, sets its priority, reports the first failure, rejects cycles when jobs are
  released, and keeps its storage across `reset` so a rebuilt frame graph does not allocate nodes.
  `tests/cases/functional/thread/taskgraph.swg` and the stress case
  `tests/cases/stress/thread/taskgraph.swg` (20 frames of 2 000 random jobs) cover it. Jobs
  run as `Swag.Work` and a waiting thread helps through `Swag.helpUntil`. A job cannot wait for the
  completion of work outside the graph (a resource load running as another graph), nothing reports
  where the time of a frame went, and the spawn of a job takes the graph mutex.
  Resource loading does not need a graph edge to an external completion: `Prism.Streaming.Loader`
  advances its requests on the threads that finish their stages and delivers them through
  `pump`, which a frame job calls, so a frame picks up a finished load the frame it completes
  without waiting (std.prism.streaming.001).
- Next: let a job depend on an external completion (a GPU submission or a `Swag.Task`) without
  blocking a worker, for a frame job that must start after such an event within the same frame;
  record per-job timing on demand; take node storage without the graph mutex.
- Done when: a frame graph consumes the result of a background loading graph the frame it
  completes, without waiting, and a profile of one frame lists its jobs with their threads and
  times.
- Related: language.parallelism.017

### std.core.065 — Decode typed JSON close to the speed of the input

- Evidence: `Serialization.Read.Json` validates the outermost object once and records every
  container, string and property range of the document; nested objects reuse those ranges instead
  of scanning again. A property is found by a linear search up to 16 properties and through a hash
  table above, and `Decoder!{Read.Json}` resolves the properties of an object against the field
  table of its plan in one pass (`matchPlanFields`, `beginPlanField`), so the happy path pushes no
  error frame per value and hashes no field name. The reader reads its input slice directly, a
  decoder keeps its recent plans without the shared lock, and errors, their messages and their
  positions are unchanged: a differential harness over 51 053 mutated documents (a probe document
  and a glTF document) printed the same values and errors before and after, and
  `tests/cases/functional/serialization/json.swg` covers nested index reuse, escaped keys and
  duplicate properties in small and large objects. Decoding the 12.4 MB JSON chunk of
  NodePerformanceTest into the Prism glTF document takes 1.02 G instructions under callgrind
  instead of 2.86 G, and 144 - 162 ms instead of 267 - 318 ms in Release (about 86 MB/s instead of
  42). What remains: the validation scan of the outermost object (a third of the instructions),
  dynamic arrays grown element by element through `Core.Reflection` (9%), matching properties to
  plan fields (8%), generic inline helpers of the reader that a consumer module does not inline,
  and the error handlers kept around struct and sequence reads.
- Next: reserve a dynamic array from the element count the scan recorded; fold the matching of
  properties into the scan for objects decoded by a plan; specialize scalar reads of a sequence
  of one primitive type.
- Done when: a document of the NodePerformanceTest shape decodes at 150 MB/s or more in Release,
  with error messages and positions unchanged.
- Related: std.core.061, std.prism.006

### std.core.069 — Carry the caller's cancellation into task graph jobs

- Evidence: `Swag.isCancelled()` answers for the task that runs the code, but the jobs of a
  `Core.Threading.TaskGraph` do not inherit the cancellation scope of the task that created the
  graph. A cancelled glTF import (std.prism.006) is therefore only seen at its own checkpoints:
  its image decode jobs keep running until they finish, and `join` waits for them.
- Next: give a graph the cancellation scope of the task that creates it (or an explicit one),
  make `Swag.isCancelled()` inside its jobs answer for that scope, and skip jobs not yet started
  once it is cancelled.
- Done when: a cancelled import whose image jobs are still decoding returns within one job's
  duration, and a test shows a job observing its creator's cancellation.
- Related: std.core.064, std.prism.006

### std.core.070 — Hash fixed arrays of four or eight bytes

- Evidence: using a pair of vertex indices as a key in Prism's cluster cooker
  (std.prism.geometry.001) made `HashTable!{[2] u32, u32}.findOrAdd` fail with
  `sema_err_bit_cast_invalid_type` in `Hash.hash32`. The eight-byte fallback bit-casts an
  array to a scalar. Prism uses a struct with named endpoints.
- Next: handle fixed arrays before the scalar bit casts in `crypto/hash32.swg` and check
  the equivalent four-byte case.
- Done when: tests insert and retrieve distinct `[2] u32` and `[2] u16` keys by value.

### std.core.071 — Share Array allocation code across element types

- Evidence: Scope's Linux Release runtime symbols attribute 1,432,438 code bytes
  to `array.swg`, including 363,714 bytes in 614 `Array.realloc` bodies and
  234,689 bytes in 740 `Array.free` bodies. These are size totals, not savings.
- A Release trial sharing the allocator's release request and removing the zero
  reallocation branch saves 252,872 bytes. Twelve pinned alternating pairs have a
  median +23.21% append time with capacity available. The caller and fast path
  have the same instructions and different call target addresses. Removing
  only the zero branch still gives +6.86% in that control.
- Next: prototype a shared non-generic helper for buffer growth and release, with
  typed wrappers for element lifecycle and byte counts. Start with growth on
  capacity misses and keep the append path for spare capacity independent of it.
- Done when: both executable formats shrink, allocator and lifecycle tests keep
  their observable behavior, and append, growth and teardown timings show no
  regression across trivial and managed element types.
- Related: std.compiler.078

### std.core.072 — Compute sin, exp, log and pow on several values at once

- Evidence: the scalar functions of `runtime/math*.swg` are as fast as the C library, so only packed ones
  can go further. A polynomial prototype, not kept, was 6 to 9 times faster than the scalar functions on
  arrays of `F32x8` (`sin`, `cos`, `exp2`, `log2`: about 1 ULP; `pow`: up to 12 ULP).
- Software GPU, measured on Linux with an AVX2 processor: not worth it. The interpreter runs at most the four
  pixels of a quad together, and each keeps its own memory. Gathering, computing and scattering four values
  is 2 to 4 times faster than four scalar calls, but program counter samples of
  `tests/cases/integration/cpuexplore.swg` in Prism put the math functions at 1 to 3.5% of the processor
  time. The frame would gain 1 to 2.5% at best, and lose the bits its goldens record.
- Other callers found: the gamma of 16-bit, grayscale and ICC images in Pixel (`filter/gamma.swg`, `icc.swg`,
  `decode/jxl/output.swg`), three to six `pow` for each pixel; and the overdrive of the MIDI synthesizer, one
  `tanh` for each sample. The codecs fill tables once and would gain nothing.
- Next: measure the share of `pow` in a 16-bit gamma of Pixel, the only caller left that works on long runs.
- Open decision: whether a packed result must have the bits of the scalar one. That needs `f64` lanes, so half as
  many values at once.
- Done when: a measured consumer uses a packed function, or the measure shows that none is worth it.

### std.core.073 — Write an `f32` with its own shortest digits

- Evidence: on 2026-12-24, `Console.printf("%", 20.992_f32)` writes `20.992000579833984`, the digits of the value
  widened to `f64`, with `swc`. `Commands.arguments` writes `0.1` for `0.1_f32`.
- Evidence: `Svg.Document` therefore writes paths about twice as long. `swc run -f tools/help/brand.swgs` turns
  `site/favicon.svg` from 471 to 984 bytes, so the committed files were kept.
- Next: find whether `%` ever used the digits of the `f32`, then give it the shortest digits that read back as the same `f32`.
- Done when: `20.992_f32` is written `20.992`, and the brand generator reproduces its two SVG files.

### std.core.074 — Accept an empty range at the end of an array

- Evidence: `values[first until first]` with `first == values.count` gives an empty slice for a slice, and panics for an
  `Array`: `opSlice` checks `lower < .count` ("lower bound out of range"). Only the configurations with the tests see it, so
  two functions of the compiler stopped in `devmode` and not in `release` until they went through `toSlice()`.
- Next: accept `lower == .count` for an empty range in `Array.opSlice` and in `StaticArray.opSlice`, as slices do.
- Done when: a test takes the empty range at the end of both, in `devmode`.

### std.core.075 — Decode the legacy encodings of the web

- Evidence: `Text.Encoding` has UTF-8, UTF-16, UTF-32 and Windows-1252. A web page or file in
  another Windows code page, ISO 8859, KOI8, Shift-JIS, GB18030, Big5 or EUC-KR cannot be read.
- Next: add the single-byte encodings of the [WHATWG encoding standard](https://encoding.spec.whatwg.org/),
  with its label table, then the East Asian ones.
- Done when: the published index of each encoding decodes, its labels resolve, and `HtmlView` reads
  a page that declares it.
- Related: app.scope.text.004, std.gui.html.044
