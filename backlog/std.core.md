# Core Backlog

This backlog covers `std/core`, measured against the standard libraries it competes with:
the Go standard library, the .NET base class library, Rust's `std` plus its de-facto crates, the
Python standard library, and Zig's `std`.

Compiler issues belong in [compiler.frontend.md](compiler.frontend.md), [compiler.build.md](compiler.build.md),
[compiler.codegen.md](compiler.codegen.md), or [compiler.optimization.md](compiler.optimization.md). Language changes belong in
[language.design.md](language.design.md). This file keeps the evidence, investigations, and intended outcomes
owned by `bin/std/modules/core` together. [README.md](README.md) has the whole layout.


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

### std.core.022 — No reusable ZIP reader and writer


- Evidence: Core exposes no ZIP container API. Swag Scope already owns a bounded reader in
  `bin/apps/modules/swagscope/src/viewers/archive/zip.swg`, including ZIP64 directory metadata, stored/Deflate
  extraction, CRC checks, and a 250,000-entry limit.
- Next: review and extract that reader into a reusable container boundary, migrate Scope to it,
  and add the missing writer with explicit supported formats and resource limits.
- Done when: owning round-trip and malformed-container tests cover the shared reader/writer
  and Scope uses that contract without a private ZIP parser.

### std.core.023 — No TAR container support

- Evidence: Scope owns a bounded ustar/PAX reader. Core has byte-source and compression APIs
  but no reusable TAR entry iterator or writer. [Apache Commons Compress format model](https://commons.apache.org/proper/commons-compress/)
- Next: add streaming TAR reading and writing, with the supported metadata and extension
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
- Related: std.core.042.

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

- Evidence: Core's gzip reader verifies concatenated members and Zstandard supports concatenated
  and skippable frames. Both public paths take a complete input slice and accumulate output.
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
  jobs according to its load (they complete before its successors start), pins a job to a
  `Swag.Executor`, sets its priority, reports the first failure, rejects cycles when jobs are
  released, and keeps its storage across `reset` so a rebuilt frame graph does not allocate nodes.
  `src/tests/cases/functional/thread/taskgraph.swg` and the stress case
  `src/tests/cases/stress/thread/taskgraph.swg` (20 frames of 2 000 random jobs) cover it. Jobs
  run as `Swag.Work` and a waiting thread helps through `Swag.helpUntil`. A job cannot wait for the
  completion of work outside the graph (a resource load running as another graph), nothing reports
  where the time of a frame went, and the spawn of a job takes the graph mutex.
  Resource loading does not need a graph edge to an external completion: `Core.Streaming.Loader`
  advances its requests on the threads that finish their stages and delivers them through
  `pump`, which a frame job calls, so a frame picks up a finished load the frame it completes
  without waiting (std.prism.024).
- Next: let a job depend on an external completion (a GPU submission or a `Swag.Task`) without
  blocking a worker, for a frame job that must start after such an event within the same frame;
  record per-job timing on demand; take node storage without the graph mutex.
- Done when: a frame graph consumes the result of a background loading graph the frame it
  completes, without waiting, and a profile of one frame lists its jobs with their threads and
  times.
- Related: language.parallelism.017, std.prism.009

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

### std.core.067 — Cook assets once, by content, into tiers shared between machines

- Decision: cooking is a core service, `Core.Cook` (`src/cook/`), beside `Core.Streaming`, whose
  pack is its result format and whose loader runs its asynchronous work; Prism, and later the
  game engine, audio and thumbnails, only declare cookers. A cooker is a name and a version
  (`Cook.Cooker`; the pack producer hashes both). A recipe (`Cook.Recipe`) lists its inputs (file
  byte ranges), its parameters (labelled bytes) and the assets it depends on.
  - Identity: the key is an MD5 over the cooker, the parameters, the MD5 of the content of each
    input and the keys of the dependencies (`Cook.KeyBuilder`, every field framed by its size and
    label). Results are content addressed, `<cooker>-<32 hex>.swagpack`: the same content under
    another path, on another machine, finds the same result; one byte changes the key; a key
    never names a path. MD5 is not a defence against an attacker who writes the cache, only an
    identity: a cache is trusted like the sources.
  - Sources: decisions use content hashes only. `Cook.SourceIndex` (`sources.cookindex` in the
    first writable local tier) maps (path, range, size, modification time, file identity: inode
    and device on Linux) to the MD5, so a warm start stats and does not read. A file changed
    within `racyWindow` (2 s) of its hash is not recorded, because file systems, network ones
    above all, keep coarse times (NFS, SMB: 1 to 2 s; FAT: 2 s): it is hashed again next time.
    A stamp is taken before and after hashing; a change between them does not record.
  - Tiers (`Cook.Tier`, `Cook.CacheOptions`): read, write or read-write; local tiers then shared
    ones. Publication writes a temporary file and renames it, so readers never see a partial
    file and concurrent publishers of one key are harmless (same content, last rename wins).
    A reader accepts a file only when its header, version, index, producer, key and size match;
    a shared file is also checked chunk by chunk before it is copied local (or read in place with
    `copyShared` off). Damage is a miss, never copied, and a damaged local file is removed. A
    shared tier is served by its own executor thread: a lookup waits at most `sharedTimeout`
    (2 s), then counts a timeout, skips the tier for `sharedRetry` (30 s) and cooks; writes to it
    are fire and forget. Nothing on the caller's thread touches a shared volume.
  - Asynchronous lookups: `Cache.requestLookup` is a loader request. Inputs the index knows are
    keyed on the caller's thread; the others are read through the loader's source and hashed on
    its decode workers, deduplicated by range; a final request computes the key and finds it.
    Loader keys deduplicate cooks of one key, priorities and cancellation are the loader's.
    The loader gained `RequestDesc.parameters` (bytes kept for the decode, since a closure
    captures at most 64 bytes of plain data).
  - Hierarchy (`Cook.Graph`, `ICooker`, `IAssetProvider`, `CookContext`): an asset's inputs can
    be other assets. The graph cooks dependencies first, in parallel on the pool, each key once
    across the graph (a child shared by two parents cooks once), fails a parent of a failed
    child with the chain (`scene -> material -> texture: the texture is broken`), and reports a
    cycle, declared or discovered, as an error naming it. A cooker may discover a dependency
    while cooking (`CookContext.dependency`): when it is not ready, the cook stops, the graph
    cooks it and starts the parent again.
  - Two-level key: a discovered dependency is known only after reading the source, so the key
    cannot be computed before cooking. The source key hashes what is known without cooking
    (cooker, parameters, inputs, declared dependencies); a manifest
    (`<cooker>-<source key>.cookmanifest`) records the inputs and the dependencies with their
    keys, discovered ones marked. The final key is the source key when nothing was discovered,
    else an MD5 of the source key and the discovered keys, so a change below a discovered
    dependency changes the parent. A warm lookup computes the source key, reads the manifest,
    resolves the discovered dependencies (recursively, from their own manifests) and finds the
    result without parsing the source again. Without manifests every lookup would have to cook
    or parse; with only a final key a parent would not see its children change.
  - Invalidation: `Cook.ReverseIndex` reverses the manifests (file to readers, asset to parents)
    and lists what a changed file or asset affects without cooking.
  - Maintenance: a local tier keeps under `localBudget` (4 GiB) by deleting the files used least
    recently (a hit touches its file), down to 90% of the budget, and deletes temporary files an
    hour old; shared tiers are never evicted by a client.
  - Availability (built): `ICooker.isAvailable` is a property of its own, separate from
    failure. An asset that no tier holds and whose cooker is unavailable on this machine (no
    shader compiler in a shipped build), or that a lookup-only graph (`GraphOptions.cook` off)
    meets, settles `AssetState.Missing`, never started; a parent of a missing child is missing,
    not failed, and `GraphStats.missing` counts them. Results any tier holds are still used:
    the key never depends on whether the cooker could run. `GraphOptions.concurrent` off runs the
    graph on the caller's thread, for a caller that must not help the pool with unrelated work
    (a frame thread, a cook thread of its own).
  - Shaders (built, std.prism.024 Stage 4b): `Shader.Cache` is a `Core.Cook` cache. A stage is an
    asset of the `shader` cooker: its key hashes the text, the dialect, the stage, the defines of
    the permutation, the target environment (`vulkan1.3 spirv1.6`), the compiler name and version
    (shaderc and its library version) and the device features that change the prelude
    (`Source.features`). Each `#include` is an asset of the `shader-include` cooker (its file,
    its include directories), discovered at cook time, so includes nest, a changed header recooks
    exactly the stages under it (the reverse index lists them first), and a warm lookup reads the
    manifests without parsing the text. A build without a compiler has no compiler identity to
    key with: each local tier lists in `shader-toolchains.txt` the compilers whose cooks it holds,
    and lookups try the machine's own compiler, then those. Need now, cook later: the device finds
    a pipeline's stages without cooking; when a tier holds the stages of the declared fallback it
    builds the pipeline from them at once, cooks the real stages and builds their pipeline on its
    cook thread, and swaps it in at a later submission under the same handle. A shader is never
    compiled on the frame when a fallback exists; without one it is compiled where it is needed,
    as before. The fallback is the neutral permutation of the pass (`ShaderKey.fallback`), baked
    with the program (`Renderer.bakeFallbacks`, `tools/bake-shaders.swgs`).
  - Pipelines next (design, not built): `VkPipelineCache` data is a cook layer above shaders,
    keyed by the device identity (`pipelineCacheUUID`, vendor, device and driver version) and by
    the keys of the shaders and the pipeline state it was built from. It belongs in the local
    tier only: its content is the driver's and valid only on the same driver, so publishing it
    to a shared tier helps only identical machines, and a baked one only the machine that baked
    it. The device keeps one cache file per identity today (`vulkan-*.cache` in its cache directory);
    as an asset it would become one pack per pipeline key, so that eviction and invalidation
    follow the shaders, and a warm start reads only what it draws. On lavapipe the file brings
    nothing measurable (the warm first frames below are within noise of the cold ones), so this
    waits for a driver where pipeline creation dominates.
- Evidence: `tests/cases/functional/cook/` covers identity (same content under another path,
  one byte, a touched file hashed once), the source index (racy window, reload), tiers (one
  machine publishes to a shared directory and another with an empty local tier finds it, copied
  or read in place; damaged, cut and foreign shared files are misses and not copied; a read-only
  shared tier is never written; eight concurrent publishers), LRU eviction, asynchronous lookups
  (hashed once, deduplicated, cancelled cooks not run) and the graph (a scene of two materials
  sharing a texture: six cooks cold, six hits warm through the manifests, a changed leaf cooks
  exactly its three ancestors as the reverse index predicts; declared, discovered and self
  cycles; a failing child; an unknown asset). Prism's texture, mesh and environment cookers use
  it (std.prism.024). MD5 runs at about 600 MB/s on one core; hashing FlightHelmet's 17 files
  (48.4 MB) takes 0.23 s and Sponza's 71 (52.7 MB) 0.29 s cold, and the warm check of the same
  files against the index 46 and 132 us (about 2 us a file).
- Evidence (availability and shaders): `cookgraph.swg` covers a lookup-only graph and an
  unavailable cooker (missing, not failed, a result found without its cooker, a changed leaf
  under an absent cooker missing with its parent). The shader module's tests cover a cache with
  no compiler (missing, `load` fails, toolchain lists read in order), CRLF text keyed as LF,
  dialect and features in the key, nested includes (a changed inner header recooks two stages and
  three include assets, exactly what the reverse index lists; a change to a header used by one
  stage recooks one), a missing include named in the error, and three machines sharing a tier,
  one without a compiler. Prism's `shaders.swg` covers the device (cold, warm with zero
  compiles, a compiler-less device on a baked set, a shared tier hit with an empty local tier),
  the fallback swap (no blocking compile, same handle, compiles unchanged on the swap frame) and
  the renderer (a baked set drawing a textured material without a compiler, then cooking and
  swapping it with one, then nothing on a warm start).
- Next: a batch command (cook a scene through `Cook.Graph` from a tool) and `Graph` keying
  through the loader rather than hashing on its workers; the pipeline layer above; the file
  identity on Windows (zero now: size and time alone); abandon rather than hold a decode worker
  while a shared tier answers; an index of the shared tier for statistics.
- Done when: a tool cooks a whole scene ahead of time. (A shader missing from the shipped set
  compiling through the cook cache while its fallback draws, and a second machine reading the
  shared tier and cooking nothing, are done.)
- Related: std.core.064, std.prism.019, std.prism.024

### std.core.068 — Slice a const array

- Evidence: `Array` and `StaticArray` reached through a `*const` cannot be sliced with
  `a[i until j]` ("not indexable"), so read-only callers go through `toSlice()`. Adding a
  `mtd const opSlice` beside the mutable one is refused as "already defined", although
  `opIndexPtr` and `opCast` accept the same const overload.
- Next: decide whether the compiler should accept a const `opSlice` overload as it does the other
  operators, or whether the single `opSlice` should serve both; then add the const form to both
  arrays and make the diagnostic name the receiver's constness.
- Done when: slicing a `*const Array` compiles and returns a const slice.
