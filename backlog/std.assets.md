# Assets Backlog

This backlog covers the asset pipeline, which lives in `std/prism` under `src/assets/`: streaming
(`Prism.Streaming`), the pack format (`Prism.Streaming.Pack`) and cooking (`Prism.Cook`). It began
as the `std/assets` module; the owner merged it into Prism, because any engine that cooks or
streams assets depends on Prism, so a later cooker finds the pipeline wherever Prism is, and a
module of its own only made Vulkan depend on it. The shader cache moved with it
(`Prism.ShaderCache`), so Vulkan depends on core alone again. Vulkan and SoftGpu have since joined Prism too. The entries below keep their
identifiers and describe the pipeline as it was decided. Renderer residency and Prism's cookers
stay in [Prism streaming](std.prism.streaming.md#stdprismstreaming001--stream-resources-by-priority-with-mipmaps-and-levels-of-detail); the task graph a frame runs on stays in
[std.core.md](std.core.md). [README.md](README.md) has the whole layout.

Read [design-swag-bin-modules](../.agents/skills/design-swag-bin-modules/SKILL.md) before
acting on an entry that proposes a boundary change.

## Entries

### std.assets.001 — Cook assets once, by content, into tiers shared between machines

- Tags: #feature #optim #design #gpu #build #3d #streaming
- Decision: cooking is an engine service, `Prism.Cook` in `std/prism` (`src/assets/cook/`), beside
  `Prism.Streaming`, whose pack is its result format and whose loader runs its asynchronous
  work; Prism, and later the game engine, audio and thumbnails, only declare cookers. It lived in
  core first; the owner moved streaming, packs and cooking out of both core and Prism into the
  `assets` module, which depends on core alone: they serve audio, physics, gameplay data, tools
  and servers without a GPU, so they do not belong to the renderer, and they are too large and
  too specialised for the foundation library. A cooker is a name and a version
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
  - Shaders (built, std.prism.streaming.001 Stage 4b): `Prism.ShaderCache` is a `Prism.Cook` cache. A stage is an
    asset of the `shader` cooker: its key hashes the text, the dialect, the stage, the defines of
    the permutation, the target environment (`vulkan1.3 spirv1.6`), the compiler name and version
    and the device features that change the prelude
    (`Source.features`). Each `#include` is an asset of the `shader-include` cooker (its file,
    its include directories), discovered at cook time, so includes nest, a changed header recooks
    exactly the stages under it (the reverse index lists them first), and a warm lookup reads the
    manifests without parsing the text. A device that does not compile has no compiler identity to
    key with: each local tier lists in `shader-toolchains.txt` the compilers whose cooks it holds,
    and lookups try the compiler of the program, then those. Need now, cook later: the device finds
    a pipeline's stages without cooking; when a tier holds the stages of the declared fallback it
    builds the pipeline from them at once, cooks the real stages and builds their pipeline on its
    cook thread, and swaps it in at a later submission under the same handle. A shader is never
    compiled on the frame when a fallback exists; without one it is compiled where it is needed,
    as before. The fallback is the neutral permutation of the pass (`ShaderKey.fallback`), baked
    with the program (`Renderer.bakeFallbacks`, `tools/std/prism/shaders/bake-shaders.swgs`).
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
- Evidence: `assets` `tests/cases/functional/cook/` covers identity (same content under
  another path, one byte, a touched file hashed once), the source index (racy window, reload), tiers (one
  machine publishes to a shared directory and another with an empty local tier finds it, copied
  or read in place; damaged, cut and foreign shared files are misses and not copied; a read-only
  shared tier is never written; eight concurrent publishers), LRU eviction, asynchronous lookups
  (hashed once, deduplicated, cancelled cooks not run) and the graph (a scene of two materials
  sharing a texture: six cooks cold, six hits warm through the manifests, a changed leaf cooks
  exactly its three ancestors as the reverse index predicts; declared, discovered and self
  cycles; a failing child; an unknown asset). Prism's texture, mesh and environment cookers use
  it (std.prism.streaming.001). MD5 runs at about 600 MB/s on one core; hashing FlightHelmet's 17 files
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
- Related: std.assets.002, std.core.064, std.prism.materials.001, std.prism.streaming.001

### std.assets.002 — Batch OS reads on every platform

- Tags: #optim #validate #windows #streaming
- Evidence: `Prism.Streaming.FileSource` submits batches to an `io_uring` ring on Linux
  (`src/assets/streaming/filesource.linux.swg`) and to I/O threads of its own elsewhere; the loader and
  the pack source above it do not change with the backend (std.prism.streaming.001, Stage 6). What
  remains, measured or designed there:
  - Windows: the Windows 11 I/O ring (`ioringapi.h`) behind the same `FileRing` contract in
    `filesource.win32.swg`, which today only reports that it has none (so `Automatic` uses the
    threads). Bindings in `std/win32` (a new `ioringapi.swg`, `KernelBase.dll`):
    `QueryIoRingCapabilities`, `CreateIoRing` (version `IORING_VERSION_3`, flags
    `{IORING_CREATE_REQUIRED_FLAGS_NONE, IORING_CREATE_ADVISORY_FLAGS_NONE}`, submission queue of
    `queueDepth`, completion queue twice that), `BuildIoRingReadFile` (an `IORING_HANDLE_REF` of
    kind `IORING_REF_RAW` holding the file `HANDLE`, an `IORING_BUFFER_REF` of kind `IORING_REF_RAW`
    holding the destination pointer, the byte count capped at `maxReadBytes`, the 64-bit offset,
    the slot index plus one as `userData`, `IOSQE_FLAGS_NONE`), `SubmitIoRing`,
    `PopIoRingCompletion` (an `IORING_CQE`: `UserData`, `ResultCode` as an `HRESULT`,
    `Information` the bytes read), `SetIoRingCompletionEvent`, `CloseIoRing`; both reference
    structs are 16 bytes passed by value, so the Win64 call passes them by hidden pointer, which
    the Swag foreign call must be checked to do before anything runs. The thread owns two
    auto-reset events, the ring's completion event and a wake event that `post` sets, and waits
    on both with `WaitForMultipleObjects`; each pass takes the posted reads, opens files
    (`CreateFileW` with `FILE_FLAG_OVERLAPPED`, shared read, kept like the Linux ones), builds
    one entry per read up to the free slots, calls `SubmitIoRing(ring, 0, 0, null)`, pops every
    completion, continues short reads, fails `HRESULT_FROM_WIN32(ERROR_HANDLE_EOF)` and zero-byte
    results as outside the file, and pushes one batch per queue. `QueryIoRingCapabilities`
    failing (Windows 10) or `IORING_OP_READ` missing from `IsIoRingOpSupported` makes
    `FileRing.create` fail, so `Automatic` keeps the threads. It could only be type-checked here
    (types only), so it waits for a Windows host to run the same tests on both backends.
  - Fixed buffers: the staging arenas are not registered with the ring (`IORING_REGISTER_BUFFERS`,
    `IORING_OP_READ_FIXED`). A read through the page cache pins nothing, so registration only
    saves the per-read page pinning of direct reads, which already cost 4 to 5 times less CPU than
    cached ones (std.prism.streaming.001, Measured, stage 6 staging). Registering needs a contract between
    the memory owner and the source (a sparse table updated with
    `IORING_REGISTER_BUFFERS_UPDATE` as blocks are allocated and before they are freed, since a
    registration keeps the old pages); measure it on a real NVMe device with direct reads on
    before adding it.
  - Direct reads by default: `FileSourceOptions.direct` is off everywhere, Prism included, because
    on this VM's virtio disk direct reads of 64 KiB and more take 1.4 to 2.1 times the wall time
    of cold cached reads and every warm read goes to the device. Measure the cooked pack streamed
    with it on a real NVMe device, cold, before turning it on for packs.
  - Decodes: each decode is a task of its own on the runtime pool, about 5 us of CPU and up to a
    context switch per small read (4 KiB reads with a trivial decode: 7 us per read against 2 us
    without one); batching the decodes of small ranges into one task would remove most of it.
  - Large cached reads are copied on the ring thread alone (std.prism.streaming.001, Measured); a second
    ring per source, or `IOSQE_ASYNC` above a size measured on a real NVMe device, spreads them.
  - GPU-targeted platform sources are tracked in std.assets.013.
- Next: the Windows I/O ring on a Windows host, run through the same `functional/streaming`
  tests on both backends; then measure direct reads and fixed buffers on a real NVMe device.
- Done when: every desktop target reads through a batched kernel queue, and direct reads are on
  for packs wherever they measure faster.
- Related: std.assets.001, std.prism.streaming.001

### std.assets.003 — Repair unreadable packs in writable shared cook tiers

- Tags: #bug #optim #robustness #streaming
- Evidence: a shared lookup rejects an incomplete pack and
  a recook can publish a valid local replacement. The shared
  write job skips the existing path without checking the pack,
  so each machine with a cold local tier repeats the cook.
- Next: replace a rejected result atomically in a writable
  shared tier. Test a truncated pack, publish a valid replacement
  and open the same tier from a second cold local cache.
- Done when: the second cache gets a verified shared hit and
  read-only tiers preserve their current behavior.
- Related: std.assets.001, std.prism.streaming.044

### std.assets.004 — Preserve a shared cache hit when the local copy cannot be kept

- Tags: #bug #robustness #streaming
- Result: Prism's renderer, environment and HLOD readers can use compressed packs by range
  without installing a local copy. New compressed publications index their block offsets and
  readers still accept the original envelope. Native range I/O uses a cancellable supervisor.
  A whole download needs memory admission before accumulating its blocks. Standard local packs
  keep the direct-read path.
- Validation: the official cook-tier tests exercise standard, LZ4 and Zstandard ranges,
  including a range crossing two blocks, a full local tier and a closing cache.
  A 10-million-triangle pack on SSHFS closes while its range reply is still held.
- Related: std.assets.001, std.assets.003

### std.assets.005 — Skip shared cache lookups abandoned before they start

- Tags: #bug #optim #concurrency #streaming
- Evidence: a shared lookup can time out while waiting behind
  another NAS request. The tier worker runs each queued job
  before checking if the caller abandoned it. Whole-pack reads
  and verification can therefore delay new lookups even after
  the share is responsive again.
- Next: block the first shared read until several queued
  lookups expire, then release it and submit an active lookup.
  Retire abandoned jobs at admission and let an already
  submitted read finish under the existing ownership rules.
- Done when: the queued expired jobs cause no I/O and the
  next active lookup reaches the share without waiting on them.
- Related: std.assets.001, std.assets.003

### std.assets.006 — Keep the local cook budget accurate during concurrent eviction

- Tags: #bug #memory #concurrency #streaming
- Evidence: concurrent publications can trigger overlapping
  eviction scans. Each scan replaces the tier's used-byte
  counter from its own disk snapshot. An older scan can
  overwrite the tally after a newer publication and scan,
  letting another addition exceed the budget without eviction.
- Next: pause a purge after it removes an old pack and before
  its tally is stored. Publish and tally a second pack, resume
  the older purge, then publish a third pack that only exceeds
  the budget when the newer bytes are counted.
- Done when: the tier records its actual pack bytes after
  concurrent publications and keeps the configured budget
  without serializing the codec work.
- Related: std.assets.001, std.assets.004

### std.assets.010 — Bound loader bookkeeping for highly shared source ranges

- Tags: #optim #3d #streaming
- Evidence: attaching a ticket or decode dependency to a
  keyed read rescans all current tickets to recompute its
  priority, even for equal priorities. Retiring dependents
  searches and removes their links and repeats the priority
  scan. Many primitives sharing one range can therefore
  perform quadratic work under the loader mutex.
- Next: measure held time with increasing counts of distinct
  mesh decodes sharing one source range. Avoid full rescans
  on equal-priority joins and keep efficient reverse links
  for retirement while preserving accurate priority changes.
- Done when: attachment and retirement no longer scale
  quadratically, and a priority change reaches every queued
  dependency that needs it.
- Related: std.prism.streaming.050

### std.assets.011 — Skip cancelled file-lane reads that have not started

- Tags: #optim #concurrency #3d #streaming
- Evidence: the loader checks cancellation before submitting
  a group to the source. A threaded file lane queues that
  group and performs its reads without another check. When a
  camera turn abandons ranges already in the lane's FIFO,
  those reads still consume I/O and loader slots before a
  newly visible mesh can proceed.
- Next: hold the first read in a one-lane batch, cancel the
  later reads and request a different visible mesh. Let the
  source skip cancelled work before the physical read and
  publish a completion that frees each reserved slot once.
- Done when: the newly visible base can advance without the
  cancelled reads reaching storage, and a read that already
  started retains its destination until I/O finishes.
- Related: std.prism.streaming.147

### std.assets.012 — Keep recently read files in the streaming handle cache

- Tags: #optim #streaming
- Evidence: threaded file lanes return an open-file hit
  without promoting it and evict from the oldest opening.
  The Linux ring cache similarly closes the first idle file
  in opening order. A frequently read scene file can be
  closed and reopened while less recently read packs stay
  open.
- Next: fill one lane's cache, read the first file again,
  open one more and read the first file a third time. Compare
  opens and latency in a mixed scene and pack workload.
  Update recency without changing reopening semantics or
  closing handles with I/O in flight.
- Done when: the recently read file survives bounded handle
  pressure and stale or replaced files are still reopened.
- Related: std.prism.streaming.047

### std.assets.013 — Deliver cooked pack ranges into GPU buffers

- Tags: #feature #optim #gpu #api #3d #streaming
- Next: use a fake batch source to exercise reads into an opaque GPU buffer and byte offset.
  Extend the loader and pack source to forward the destination, stored file range, codec and
  output size, and to report completion without returning a CPU byte slice. Make source and
  destination capabilities explicit so callers can select the existing host upload path
  when a range or codec cannot be delivered to the GPU.
- Define how the pack writer and cook keys select platform codecs and chunk alignment
  while retaining a readable fallback. Preserve pack integrity checks and define where
  verification occurs for payloads that land in device memory.
- Done when: tests cover batched delivery to reserved ranges, unsupported codecs, failed
  reads and cancellation in flight, with one completion and no early release of a destination.
  The same asset remains loadable through the host path.
- Evidence: `Streaming.Read` already defines a device target, but the loader and pack
  source currently assemble reads around host byte slices and unpack chunks on the CPU.
- Related: std.assets.002, std.prism.streaming.154

### std.assets.014 — Reuse confirmed shared availability across cache sessions

- Tags: #feature #robustness #streaming
- Evidence: adaptive local eviction prefers recent, verified packs on a
  reachable share. Those confirmations live in the cache instance. The next
  process can compact a cold result without knowing that it could retrieve the
  same result from the share.
- Next: carry per-key confirmations across cache sessions with a bounded lifetime.
  Keep the share's retention and reachability in the decision, and validate both
  representations when a key can be served by range. Compare the resulting
  eviction order on a mixed scene whose share becomes unavailable and returns.
- Done when: an eviction pass can prefer recoverable results after reopening a
  cache while preserving independent local copies if the evidence expires.
- Related: std.assets.004, std.assets.013

### std.assets.015 — Coordinate cold cooks across a shared tier

- Tags: #optim #robustness #streaming
- Evidence: two processes on an empty share may both build the same result. Atomic publication
  protects readers but allows the extra CPU work and peak memory of both cooks.
- Next: add a renewable per-key claim that is atomic across clients and can be abandoned on
  shutdown or recovered after a crash. Coalesce only on shares that support the claim reliably.
  Keep a bounded fallback when the share stops responding or the producer cannot finish.
- Done when: tests run separate producers against the same key, kill the chosen producer,
  and verify that the replacement publishes exactly one complete pack without blocking shutdown.

### std.assets.016 — Bound import and index work across formats

- Tags: #feature #robustness #streaming
- Evidence: source digests are now incremental for deferred files and world-pack ranges.
  The coarse fallback is available for deferred, uncompressed glTF triangles. Eager importers
  and whole-buffer codecs can still allocate substantial memory before a cook starts.
  The source index now merges concurrent writers and bounds its retained metadata by recency.
- Next: put eager importer buffers under admission and add block-based input paths for imported
  geometry currently decoded as a whole.
- Done when: loading raw data on a small machine reaches a visible result and recovers full
  detail after relief, with coverage for each supported import class.

### std.assets.017 — Keep startup lighting available under cook pressure

- Tags: #robustness #streaming
- Evidence: a cold renderer with a 64 KiB cook budget refuses even an 8 × 8 BRDF table and
  fails before upload. The default studio and the transient solar sky can also propagate a cook
  memory refusal out of frame preparation when their filter workspace is unavailable.
- Next: use a bounded lighting fallback for the first frame and keep the last usable lighting
  after a later refusal. Retry the full table and environment at a subsequent load, and expose
  the temporary fallback in the cook activity.
- Done when: tests cover cold startup, rendering under a competing reservation and automatic
  recovery after the reservation is released.
