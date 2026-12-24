# Compiler Code Generation Backlog

This file owns lowering, ABI handling, the Micro backend, register allocation, instruction selection, and emitted-code shape. Program transformations belong in [compiler.optimization.md](compiler.optimization.md); compilation speed and workspace orchestration belong in [compiler.build.md](compiler.build.md).

### compiler.codegen.001 — Reduce the PDF spill-slot regression to a standalone language test

- Evidence: `sinkFrameStoreIntoBranchTarget` once compared raw stack displacements across
  outgoing-call stack adjustments and erased a live spill store in `Pdf.parseContent`.
  Comparing entry-relative addresses fixed it, and the C++ Micro test
  `PostRAPeephole_SpillStoreSinkingTracksStackDepth` fails without that fix. No source under
  `bin/unittests` does: Core-only and two-loop reductions change register allocation and no
  longer place the two loops' spills at the conflicting adjusted displacements.
- Evidence: a standalone arithmetic probe with ten live accumulators and calls with eight
  and twelve arguments retains equal raw spill displacements at two stack depths. With equal
  call areas, or with a second arity that uses only existing alignment padding, stack
  normalization removes that shape. The unequal-area probe still overwrites the saved register
  before the first branch and targets consecutive labels, so the old sinking rule would reject it.
- Next: retain the unequal call areas while reducing the path to one eligible branch target.
  Check that the old pass deletes a live store before adding the case to the native suite.
- Done when: `bin/unittests/native` reproduces this stack-depth aliasing independently of
  GUI, alongside the existing C++ regression and PDF consumer tests.

### compiler.codegen.002 — Reduce the longest Pixel DevMode code-generation job

- Evidence: last-call inlining once expanded `vp8ReconstructMacroblock` and unrolled two
  4x4 loops. The current local helpers keep the WebP reconstruction bodies out of automatic
  inlining. All 73 native Release WebP cases pass.
- Evidence: a fresh 16-worker DevMode trace on the four-CPU host completed all 217 WebP jobs
  in a 68-second Pixel build. The macroblock job took 85 ms (0.13% of module time), and the
  largest WebP job (`vp8ParseResiduals`) took 3.376 s (4.96%). The longest Pixel slice was
  lossless JPEG `LosslessFrame.reconstructCanonSmall` at 22.864 s (33.62%). In the four-worker
  control the largest WebP job took 1.455 s and the largest Pixel job took 6.257 s.
- Evidence: outlining the first Canon sRAW sample group reduces the body to 8.722 s across
  two slices in the matched 16-worker build. Its helper takes 3.017 s. The job trace covers
  all 12,096 jobs over 64 s of Pixel module time. The real EOS 40D sample and RGB output match
  exactly, with no resolved difference in paired Release timing.
- Evidence: splitting the Canon Bayer row start reduces the longest body from 152,338
  to 77,687 bytes and isolated one-worker DevMode emission CPU from 2,693 to 859 ms.
  The helper takes up to 557 ms. EOS 350D and 5D Mark II samples match the independent
  decoder, and the paired Release timings overlap the repeated controls.
- Evidence: splitting the Sony Bayer row start reduces the longest body from 148,914
  to 75,297 bytes and isolated one-worker DevMode emission CPU from 2,592 to 797 ms.
  The helper takes 595 ms. The 140 Sony A7 IV tiles match an independent decoder,
  and the distinct-table fixture verifies the other specialization.
- Evidence: the combined 16-worker trace closes all 12,099 Pixel jobs and 15,934 worker
  slices in 61 s of displayed module time. The longest job drops from 18.792 to 9.871 s.
  The longest Canon and Sony Bayer bodies take 5.930 and 6.095 s. Total active slices for
  their bodies and new helpers fall from 48.352 to 19.902 s and from 35.192 to 15.878 s,
  respectively. Jobs exceeding one tenth of module time fall from sixteen to nine.
  Both runs use the same four-CPU quota and have no new memory limit events.
- Evidence: a static row-filter guard retains the shared sampling path only for rectangles
  and simple triangles. Release JIT and native tests preserve all 73 checked surfaces across
  the two clients. Across the tested bodies, callers of `filterTextureRow` fall from 37 to 12,
  calls from 74 to 24, and cumulative body size from 480,656 to 350,278 bytes. The 16-worker
  Pixel trace remains to be measured.
- Evidence: on the exact current Pixel source, outlining the tiled EXR chunk loop reduces the
  four-worker `Part.decodeData` code-generation job from 1,949.191 to 624.192 ms. The caller
  and helper bodies together use 41.8% less active compile time; the OpenEXR Release suite
  passes 43 JIT and 43 native cases on stock and candidate. The idiomatic local-helper form
  keeps the same `.text` size and Micro counts. The 16-worker trace and decoded-runtime speed
  remain unmeasured.
- Evidence: extracting DNG's first RGB triplet reduces its Micro family by 23.7% and passes
  the two-row LinearTile oracle in JIT and native, but the existing synthetic fixture takes
  8.3% longer per row in 12 native A/A/B triplets. No real-DNG timing has been collected, so
  keep the extra call out of the default path until a representative workload or lower-overhead
  form changes that result.
- Evidence: a real CC0 iPhone 12 Pro DNG (29,195,592 bytes, SHA-256
  `e91e77a4533ed7cce551d83330676ea5c47dd5e55fb38adda7819366afdbdfc2`) passes two native
  `Raw.loadPreview` cases. The original selects its JPEG preview; a copy with only the two
  IFD0 preview references removed decodes all 64 12-bit LinearRaw RGB tiles into a 2016×1512
  RGB8 image with pixel SHA-256 `d8975f1f700d78d7bf43dae5e4074aee60bcb09b608e33108d5bd3f99821b6f1`.
  This profile uses `ColorMatrix1/2` and Bradford D50 adaptation, with no `ForwardMatrix`; it
  validates a real LinearRaw path but does not cover the `.025` forward-matrix issue.
- Next: profile the row-filter guard at 16 workers when its memory working set fits safely;
  benchmark the DNG row-generation candidate on the available real LinearRaw sample if it
  exercises the same path, and retain it only if the per-row slowdown disappears.
- Done when: at 16 workers no individual `bin/std` code-generation job takes more than a tenth
  of its module wall time, and the affected codec fixtures show no measurable slowdown.
- Related: compiler.build.069

### compiler.codegen.005 — Reduce measured frame traffic in video interpolation

- Evidence: on Release 1080p streams, `H264.mcChroma` and `Hevc.Decoder.filterLumaEdge`
  use the frame for integer argument staging and spills. Their frame references account for
  14.2% and 15.7% of their executed instructions, respectively. Their direct frame accesses
  do not move SIMD values.
- Evidence: `interpolateChroma` now stores both row widths from the packed value. On the
  paired H.264 CABAC and CAVLC streams this removes the measured SIMD frame references and
  reduces its own executed instruction count by 4.24% and 4.38%. The decoded planes match.
- Evidence: HEVC's SIMD frame accesses in `interpolateLumaWindow` and
  `interpolateLumaBothCentered` are mainly tap staging around parity calls.
  `filterLumaVerticalQuad` also uses an explicit transposition buffer.
- Evidence: the HEVC signed luma filter loads one set of taps for both row parities of an
  eight-column strip. In the 1080p Main stream its caller and kernel execute 1.76% fewer
  instructions and make 2,156,480 fewer stack accesses including register saves. The
  5,486,112 SIMD frame references fall to zero, and four high-depth streams also use fewer
  instructions and stack accesses. Six decoded plane digests match. A paired kernel benchmark
  improves 8x8 and 16x8 blocks, with comparable 64x64 timings across 27 pairs per bias.
- Evidence: the HEVC luma edge now inlines its strong-filter decision and loads far samples
  after the first threshold. The two decision calls had 24,812,816 stack argument accesses
  across the caller and callee on 1080p Main. The combined path executes 18.74% fewer
  instructions and makes 55.03% fewer explicit scalar frame accesses. Register saves and
  transposition work are unchanged. Four high-depth profiles also improve and six decoded
  plane digests match.
- Evidence: outlining the clamped-window path in `H264.mcChroma` keeps the fractional
  phases in registers on the padded direct path. The CABAC 1080p and CAVLC B-frame controls
  use 13.47% fewer instructions and 40% fewer explicit frame accesses in the wrapper. Its
  six remaining explicit accesses per direct call are incoming and outgoing ABI arguments.
  The decoded planes match for both streams and the original CAVLC and HEVC controls.
- Evidence: HEVC `filterFlaggedEdge` shares the rounded average QP with the luma and chroma
  filters before component offsets and threshold mapping. On 1080p Main, the caller and
  direct filters execute 5.84% fewer instructions, make 15,291,400 fewer explicit scalar
  frame accesses, and save or restore registers 13,415,216 fewer times. Five other profiles
  improve and six decoded plane digests match.
- Evidence: on 1080p Main8, four input values account for 5,611,024 of
  `filterFlaggedEdge`'s 7,791,984 explicit frame accesses: stores of flags, x, index Q and SPS,
  then their required reloads. A local variant constructs the neighbor address only when the
  edge crosses a CTB boundary. It removes 438,656 same-CTB calls and executes 0.522% fewer
  whole-decode instructions; 4:2:2 10-bit and 4:4:4 12-bit controls execute 0.466% and 0.299%
  fewer instructions. Its two bodies shrink by 26 bytes, and nine JIT plus nine native tests and
  13 plane digests match. Two 12-triplet A/A/B runs show no repeatable CPU gain on Main8 or the
  noisy 1080p stream, so keep this variant out of the default path.
- Evidence: HEVC reuses the two four-sample block indices for boundary strength, motion
  and QP. The 1080p Main control executes 20.14 million fewer instructions and removes
  3.05 million direct frame accesses and 3.24 million register saves and restores across
  the two affected functions. With both variants built at the same path, simulated L1
  instruction misses decrease on the 8-, 10- and 12-bit controls. The decoded planes match
  across all checked profiles, and paired CPU timings overlap the repeated control.
- Evidence: H.264 inlines chroma motion compensation into the list prediction path.
  The caller and wrapper execute 16.37% fewer instructions on the CABAC and CAVLC B-frame
  controls. Whole-decode instructions fall by 0.24% and 0.59%, respectively. Both chroma
  layouts decode to the same planes on four streams. The affected bodies grow by 496 bytes.
  In CAVLC B, simulated L1 instruction misses rise 0.51% and last-level misses are stable.
- Evidence: a narrower `mcChromaList2` signature removes the fixed destination and stride
  arguments from three internal sites. Five H.264 tests and five stream-plane digests match
  in JIT and native. The callers and lists together shrink by 72 bytes and whole-decode
  instructions fall 0.068% on CABAC and 0.158% on CAVLC B. Two independent 12-triplet
  A/A/B runs show
  no repeatable CPU gain on either stream; the CAVLC no-B control also adds stack references
  in the caller, so keep the candidate unretained.
- Evidence: a local `motionDiffers` variant replaced two `[2]s32` arrays with prediction masks
  and scalar POCs. It removes 3,311,376 explicit stack accesses on Main8 and shrinks the body
  from 671 to 615 bytes; nine JIT and nine native cases pass, with 13 plane digests matching.
  Whole-decode instructions fall 0.082% on Main8, 0.052% on 4:2:2 10-bit and 0.026% on
  4:4:4 12-bit. Eight paired Main8 trials show a 3.0% decode-time regression (95% CI
  +1.46% to +5.77%); the noisy stream is inconclusive, so keep the variant out of the default
  path. Evidence and patch: `/var/tmp/swc-hevc-motion-poc005.06Hi0h4f/`.
- Next: inspect the remaining luma/chroma staging accesses after the crossing decision for
  unnecessary reloads without increasing spills. Keep the H.264 and HEVC transfer candidates
  out of the default path without a stable consumer gain.
- Done when: each retained change reduces executed work with byte-exact decoder output,
  or the remaining frame references are attributed to required storage or register pressure.
- Related: compiler.codegen.023, compiler.codegen.033.

### compiler.codegen.006 — Extend carried-slot promotion beyond private 64-bit spills

- Evidence: mixed-width spills and source-object slots are outside the carried-slot proof.
  The zstd sequence loop has call-bearing exits and its `ReverseBits` frame address escapes.
  Emulating promotion saved only 2.2% of decoded instructions there. Revisit that loop only
  with per-object escape extents and stronger gain.
- Evidence: when Zstandard Huffman blocks contain fewer than 2,048 literals, keeping the first
  `ReverseBits.remaining` dword in a local scalar removes about 1.1 million instructions on each
  of two byte-exact 1 MiB short-block inputs. The default 128 KiB path is unchanged. Extending
  the existing call-free loop promotion to exact frame dwords leaves `decodeFour` unchanged.
  The indexed output and refill pointers lack disjoint provenance after reader initialization.
- Evidence: Zstd’s refill guard now reuses its loaded dword on the no-refill path. The refill
  still reads the slot after possible writes. On two byte-exact 1 MiB short-block inputs,
  `decodeFour` executes about 1.35 million fewer instructions and makes 1.92–1.93 million
  fewer frame accesses at the same code size. The default 128 KiB path and `decodePairs`
  retain their measured instruction counts.
- Evidence: post-allocation folding turns adjacent dword loads, subtracts and stores into a
  single update to a known local slot when the result register is dead. On the two short-block
  inputs this removes 4.17–4.19 million decoder instructions with exact output and identical
  `decodePairs` counts. Five real-data short-block inputs also execute fewer instructions.
  Native timings, including the immediate reload control, overlap the repeated baseline.
- Evidence: a uniform-table specialization uses 67% of
  baseline CPU time on the 32-symbol control, but none of 4,341 `decodeFour` calls across
  30 real-data short-block controls qualify. Grouping variable-width lookups reduces
  frame traffic and slows the weighted control.
- Evidence: the current borrow summary treats the real initializer as opaque and marks its
  indexed frame address escaped. The shared loop exit also has an outside predecessor.
- Evidence: a local Huffman length-repair variant batches consecutive depth-10 corrections.
  Stock and candidate each pass 22 JIT and 22 native tests, including seven direct Huffman
  byte comparisons. Fast, Balanced and Best produce 24 byte-exact frame pairs across seven
  fixtures and the 1 MiB Rustdoc input; Swag and libzstd decode every frame exactly. No
  performance measurement was run, so the patch remains in scratch pending measured benefit.
- Next: prove per-object initialization and width disjointness for the carried dword, then
  establish a unique write-back edge for one inner loop while preserving that outside path.
- Done when: current codec dumps and measured workloads justify any extension and tests cover
  aliases, exit paths and frame references.
- Related: std.video.005, compiler.codegen.005, compiler.optimization.020.

### compiler.codegen.007 — Improve spill choices after register and memory promotion

- Evidence: after removing the permanent integer legalization reserve,
  `Slice.parsePlaneResidualCabac` gained one memory operation and
  `Slice.parsePlaneResidualCavlc` gained six plus thirteen instructions.
  The full register pool remains available.
- Evidence: whole-copy promotion removes frame traffic in ChaCha and H.264. In the
  recovered CSV setup, the promoted string's pointer and length stay in registers across
  eleven multiplies using RAX/RDX. Moving the immutable lookup later eliminates 800,000
  frame accesses to the output position over 400,000 rows. The timed CSV scan and the
  setup instruction count are stable within the measurements.
- Evidence: a current Linux A/B artificially reserves R15 only in the two residual walkers.
  Keeping R15 available reduces CABAC from 274.6 to 268.4 million executed instructions and frame
  accesses from 47.6 to 42.2 million. In CAVLC it reduces direct frame accesses from 32.5 to
  31.1 million but raises instructions from 141.3 to 142.9 million. The extra save and restore
  run 399,448 times each in CAVLC. Both streams decode to identical planes. The walkers mainly
  pressure call-carried values and have no implicit RAX/RDX multiplication in the sampled code.
- Evidence: in the Windows Video DLL, keeping the full pool reduces static frame operands
  from 46 to 43 in CABAC and from 54 to 47 in CAVLC. It keeps the CAVLC scale pointer in R15
  across two calls. The two builds decode both streams to the Linux reference bytes under
  Wine. Seven native timing pairs per stream vary too much to distinguish the builds.
- Evidence: Linux CABAC parks a neighbor count across `Slice.blockNz` 341,596 times.
  All five saved registers still have assigned values when the allocator places this
  spill. RBX and R15 become available after argument-copy resolution. The guarded
  allocation trial emits identical CABAC and CAVLC bodies and the decoded planes match.
- Next: retain the full pool and track the compiler-owned spill through copy resolution
  before trying a late register substitution. Preserve packed promotion when adjusting
  local costs.
- Done when: these local increases are removed or explained by a necessary tradeoff.

### compiler.codegen.009 — General value-web normalization still extends live ranges too far

- Intent: give independent def-use webs separate virtual registers so LICM, value numbering
  and memory forwarding can distinguish computations that lowering gave the same name.
  Live phi joins and destructive updates must retain a common name. Dead phi cycles must not
  glue otherwise independent values together.
- Existing boundary: the unroller already renames independent temporaries in straight-line
  copies, but leaves carried values and bodies with internal labels unchanged. A flattened
  nested loop can therefore still contain independent values sharing a register.
- Evidence: reconstructing value groups from SSA phi nodes and read-modify-write operations
  lengthened live ranges and increased frame traffic in floating-point code. Splitting a reused
  register at a specific store-to-load use enabled forwarding with a smaller change to liveness.
- Evidence: a matching straight-line store and reload now gate the existing SSA lookup.
  A one-worker Release Core build drops from 9,938 to 29 SSA builds attributed to this pass
  and from 788 to 72 ms in the pass. The optimizer suite retains its one rewrite and four
  floating-point kernels emit identical machine code.
- Next: attribute the extra floating interference and improve residency before expanding
  eligibility beyond a concrete store-to-load forwarding opportunity. Recheck deblocking
  and another floating-point consumer under any broader rule, including instruction counts
  and frame traffic.
- Done when: independent webs expose the intended hoisting and forwarding without
  worsening the affected hot paths through additional transfers or spill traffic.
- Related: compiler.codegen.006.

### compiler.codegen.012 — Reuse one relocation base for indexed constant arrays

- Evidence: MSVC can materialize `__ImageBase` once and read several immutable arrays
  through indexed operands. Swag's `LoadRegPtrReloc` materializes a separate pointer for
  each allocation. Sharing a base would remove repeated address work where the target's
  relocation model can describe the indexed displacement.
- A post-allocation rewrite that keeps the first array pointer and adds source-address differences to later loads is invalid for native artifacts: `NativeRDataCollector` emits only reachable allocations and may compact the gaps between them. JIT constants are resolved from shard and offset at patch time. Each indexed consumer therefore needs a relocation relative to a reusable segment or image base, or an equivalent layout contract that survives both backends. The existing emitter binds only RIP-relative scalar accesses, not indexed displacements.
- The native linker already understands `IMAGE_REL_AMD64_ADDR32NB` as an image-relative `Rva32` relocation, but code emission has no base-relative indexed relocation form, and the internal linker does not expose `__ImageBase` as a code symbol. The JIT's 2 GiB proximity arena can host code and constant shards together; its exhaustion fallback needs an explicit range or copy strategy for any base-relative displacement. An intervening call can clobber a transient base register. Keeping the base across the call requires an allocation and callee-save decision.
- Folding a scalar indexed load into each floating operation is not an independent instruction saving here. A load and three-register AVX operation take two instructions, as do a copy and a destructive memory-form SSE operation. The existing post-RA fold requires the destination to hold the left operand because the memory-form SSE instruction overwrites it. Adding a copy to force that fold would leave the instruction count unchanged and add a copy dependency.
- Evidence: a function-entry anchor was exercised with separate indexed allocations in static,
  PIE and shared ELF, rebased PE and a W^X JIT model. The link relocation offsets are stable
  within the function and the JIT model copies out-of-range constant tables locally.
- Evidence: pooling the three H.264 threshold tables in one immutable allocation reduces
  `deblockMb` from 14 to 3 address materializations, yet adds 75 stack reads and 84 stack
  writes on the measured Linux CABAC and CAVLC inputs. Leaving the chroma QP table separate
  still adds frame references. Both native platform controls reproduce the complete table
  content and decode the fixture planes exactly.
- Evidence: the Zstandard Fast encoder reads four immutable tables in a straight-line group.
  On the 1 MiB Rustdoc control it visits that group 125,918 times. After folding index
  calculations in both controls, a single anchor reduces the group from 13 instructions and
  68 bytes to 10 instructions and 64 bytes, saving 377,754 executed instructions with the
  same frame accesses and compressed bytes. The ELF, rebased PE and near/far JIT models each
  pass 9,540 table combinations. The compiler still emits four addresses when the source
  groups the four arrays in a constant struct, including through an explicit reference.
- Evidence: guarded folding uses direct indexed operands even when one independent
  instruction separates the address and read. The Rustdoc control executes 377,754 fewer
  Fast instructions and 125,918 fewer Balanced instructions with the same stack traffic
  and compressed bytes. The four bases remain distinct. ORF and ELF controls also execute
  fewer Fast instructions. Paired encoder and compiler CPU measurements overlap their
  repeated controls.
- Next: test a shared relocation base over the existing allocations. The compiler-generated
  Zstandard pool removes 755,508 Fast instructions without spills, but the decoder and
  Balanced still need all four original tables. The extra 448 bytes and the overlapping
  paired CPU timings leave the pool unselected. A disp32 relative to a local code anchor
  needs non-interposable data in ELF and a JIT range decision before entry publication.
  Check cached ELF/PE and multiple shards, and measure a live base across the H.264 clamp
  call separately.
- Done when: indexed reads of separate immutable arrays reuse one base without relying on source allocation spacing, pass JIT/native relocation checks, and eliminate repeated base materialization without extra spills.

### compiler.codegen.017 — Merge imported interface metadata and measure Windows descriptor unification

- Evidence: the owner and an importer can reflect the same struct with different interface
  tables. In a statically linked PE probe under Wine, the importer's own `tableOf` lookup for
  its interface returns null after unification selects the declaring descriptor. Without
  unification the lookup succeeds through the importer's descriptor only. Choosing either
  complete header therefore cannot expose all interface implementations.
- Evidence: unification reduced the Linux Release Capture image by 5.0%. The same comparison
  with Windows Release under Wine reduced the PE from 14,476,800 to 13,884,416 bytes (4.1%)
  and from 66,687 to 51,950 DIR64 relocations (22.1%). Refreshing an unchanged dependency's
  manifest reused at least 4,681 of 4,714 functions per build across three pairs. This path
  still ran semantic analysis and rebuilt the image. Relink-only timing remains open.
- Evidence: split ELF and PE require the runtime interface count and array to come from the
  same linked descriptor. A compile-time receiver can preserve a module-local count after
  descriptor unification changes the runtime array.
- Evidence: PE reduction now merges compatible imported interface rows into the declaring
  descriptor before pruning the imported row tables and vtables. A native reducer test covers
  three disjoint interface imports, an empty owner, malformed rows, duplicate relocations, and a
  relocation in the count field; invalid groups retain their separate descriptors. On the prior
  Windows Release baseline `542d7f3390`, a PE32+ build and seven Wine consumer probes passed,
  including disjoint interfaces and rebasing by `+0x80000000`. On current master `83cab9e3e5`,
  the DevMode compiler build and all 2,051 C++ unit tests pass (154 filesystem tests are excluded
  by the default C++ stage).
- Next: preserve compile-time reflection of the current module's view and keep runtime slice
  reads consistent. Cover disjoint importers and rebasing in split ELF, then check unsplit
  incremental PE objects. Measure link time and memory on Windows.
- Done when: PE and ELF unification have measured costs and preserve type identity, reflection,
  serialization, dispatch, lifecycle callbacks, rebased loading, and native/JIT behavior.
- Related: compiler.build.120, compiler.optimization.119.

### compiler.codegen.020 — Represent 512-bit SIMD values and AVX-512 predicates

- Evidence: the x64 encoder uses fixed ZMM registers inside feature-gated carryless and
  weighted-byte kernels. Those intrinsics read and write memory buffers. Typed `#simd`
  values, Micro operands and register allocation still stop at 32 bytes.
- Evidence: a two-object AVX-512 oracle passes on ELF and Windows PE under Wine with nine
  vector arguments, all 65,536 dword masks and accesses at both guard-page edges. Foreign
  conventions disagree on wide results. Swag can specify its own indirect value convention and
  pass predicates as ordinary integers across calls.
- Evidence: for CRC-32 inputs of 1,024–2,047 bytes, the existing resident fold now keeps the
  four ZMM states across each run. Its loop goes from 37 to 15 instructions per 256-byte group.
  The measured sizes take 8–18% less median CPU time and 1,088 paired checksums match.
- Evidence: a 16-byte-aligned, 64-byte aggregate crosses Swag modules by direct and indirect
  calls in native and JIT ELF output. The native run with AVX-512 masked passes using four
  128-bit copies. A separate guarded encoder proof passes every dword mask, overlap and both
  guard-page edges with a private ZMM and opmask.
- Evidence: the Pixel alpha-conversion scan uses AVX2 and a bounded overlapping tail.
  On four opaque inputs `Image.convertAlphaTo` uses 53–57% of the XMM control's CPU time,
  with identical output. Non-opaque controls overlap the repeated baseline. This supplies
  the working AVX2 comparison for the guarded ZMM predicate leaf.
- Next: find a workload that benefits from the guarded leaf across a representative size
  range. In the Pixel trial ZMM reduces CPU time another 15–18% on 1,025 and 1,039 opaque
  pixels. The ratios cross parity on the larger images. Masked-feature native and JIT
  controls take the AVX2 path and preserve pixels. Keep typed copies, spills and calls on
  the baseline until residency has explicit feature and lifetime rules.
- Done when: arithmetic, comparison, masked load/store, calls, spills, constants, reflection,
  and cross-module use work behind feature gating, with the x86-64-v3 baseline selected on
  supported machines that lack the optional feature.
- Related: platform.portability.103, std.core.043, std.core.044.

### compiler.codegen.021 — Extend portable packed integer division

- Evidence: unsigned 16-bit SIMD lanes support division and remainder by a nonzero constant
  scalar that fits `u16`, including compound assignment and constant folding. The portable
  lowering uses shifts or unsigned multiply-high and corrective arithmetic. Tests sweep every
  dividend for ten divisors on 128- and 256-bit vectors. Both execution modes also pass the
  language reference and SIMD suites with Release and DevMode compilers.
- Evidence: constant scalar divisors also work for signed 16-bit SIMD lanes. Quotients truncate
  toward zero, nonzero remainders keep the dividend sign, and `Min / -1` wraps to `Min`.
  The packed quotient for sixteen lanes divided by −7 uses 11 Micro instructions including
  argument and result transfers. The scalar control uses 73, including sixteen divisions.
- Evidence: a runtime scalar divisor for word lanes needs one scalar division, an unsigned
  packed multiply-high and one quotient correction. The magnitude estimate is exact or one
  below, including for a divisor of one. Math safety reports a zero divisor through the same
  guard as scalar division. The pinned 16-lane signed control uses 51.5% of scalar CPU time
  over 13 pairs, with identical aggregates.
- Evidence: constant scalar divisors work for signed and unsigned 32-bit lanes. The AVX2
  lowering assembles the high halves of even and odd widening products and uses the same
  reciprocal correction as word lanes. For eight signed lanes divided by -7, the packed
  block-array control uses 13–14% of scalar CPU time. A loop that overwrites one input lane
  immediately before the vector load measures 105%, so producer layout affects the result.
- Evidence: a runtime scalar divisor for dwords reuses the bounded reciprocal and quotient
  correction. With the scalar controls explicitly unrolled, the packed quotient and remainder
  use 37–62% of scalar CPU time for 128-bit vectors and 19–25% for 256-bit vectors, with
  identical aggregates. Signed minimum divided by -1 wraps, and Math safety reports zero.
- Evidence: matching constant per-lane divisors work for signed and unsigned 16-bit vectors.
  Each lane uses a precomputed reciprocal and one possible quotient correction. Tests sweep
  all 65,536 input bit patterns in every lane. The native controls use 22–26% of scalar CPU
  time at 128 bits and 10–14% at 256 bits. A zero divisor reports the lane index.
- Evidence: constant per-lane divisors also work for signed and unsigned 32-bit vectors.
  Precomputed odd-lane multipliers keep the AVX2 widening sequence free of a multiplier
  shuffle. Across sixteen paired quotient and remainder controls, the packed versions use
  40–77% of scalar CPU time at 128 bits and 22–48% at 256 bits, with identical aggregates.
- Evidence: signed and unsigned 64-bit lanes support constant scalar divisors with a
  power-of-two magnitude. On arrays of 1,024 vectors, packed division and remainder by 8
  use 41–71% of scalar CPU time in 128 bits and 35–54% in 256 bits. A signed division by
  7 with the observed widening multiply-high sequence uses 141% and 145%, respectively.
- Evidence: signed and unsigned 64-bit vectors support matching constant lane divisors with
  power-of-two magnitudes. AVX2 shifts qwords independently, and the signed sequence keeps
  truncation toward zero, the dividend's remainder sign, and wrapping at `Min / -1`. In
  matched array and vector-XOR controls, quotient and remainder use 41–64% of scalar CPU
  time at 128 bits and 31–60% at 256 bits. A scalar store immediately before an overlapping
  vector load takes 3.2–8.5 times the explicitly unrolled scalar time. Loading the row and
  replacing the lane with a register select before the store uses 45–95% of scalar CPU time.
- Evidence: Pixel's RGBA8 source-over row reuses each runtime alpha divisor for three colors.
  Exact 24-bit reciprocals and one quotient correction use 77–87% of the previous f32 row's
  median CPU time across three alpha distributions. The packed path and scalar tail agree
  across all alpha pairs and exact half-byte ties. A general prepared word/dword control
  uses 39–86% of scalar CPU time for two uses and 27–71% for three, including preparation.
- Evidence: SILK selects its spectral codebook tables once before the coefficient loop.
  `decodeNlsf` and its two getters execute 22.1% fewer instructions on the Opus fixtures
  with identical PCM. Timings of the complete decoder overlap the repeated control.
  Precomputed reciprocals reach parity with cold tables at their observed alignment.
- Next: define runtime per-lane and general 64-bit division, with explicit fallbacks where
  a packed sequence loses to scalar code.
- Done when: signed/unsigned lanes, zero divisors, `Min / -1`, constant and variable divisors,
  constant folding, and runtime execution have one documented contract and the cost model declines
  transformations that would lose to scalar code.
- Related: std.core.050, std.pixel.040, std.pixel.042.

### compiler.codegen.022 — Dot products have no VNNI form

- Evidence: `Swag.vecDotAddPairs` implements 128- and 256-bit signed-word accumulation with
  `vpdpwssd` and wrapping dword results. `PackedWordDot` checks VNNI, vector length support and
  OS-enabled AVX-512 state. The reference fallback uses `vecMulAddPairs` and addition, and the
  differential tests also pass with AVX-512 masked.
- Evidence: an HEVC experiment runs the measured strips 11–20% faster and preserves the 90
  decoded pictures. Whole-decoder measurements vary, and the fallback caller gains 48 bytes
  of frame storage. The codec dispatch remains experimental.
- Evidence: the signed-word FLAC prediction prototype passes native, JIT and VNNI-masked
  tests. Its total decoder CPU time increases 2.6–3.2% on the measured fixtures. A JPEG
  full-band IDCT prototype folded eleven constant loads into RIP-relative `vpdpwssd`
  operands in ELF and PE. It uses 300 instructions versus 322 for the existing AVX2 body,
  and 256 block outputs match. Normalized CPU timing changes direction across pinned cores.
- Evidence: the SILK LPC synthesis experiment replaces two multiply-add and addition pairs
  with VNNI accumulation. Dispatching once per frame preserves the masked decoder's kernel
  instruction and stack counts, at a cost of 3,970 cloned code bytes. Seven PCM outputs match
  with the feature enabled and masked. The paired decoder CPU timings overlap the controls.
- Evidence: a standalone BGRA-to-NV12 Swag kernel passes 270 JIT and native frames plus
  284 independent C++ cases, including UBSan and VNNI-masked fallback. Repacking the AVX2
  loop cuts CPU time about 52% at 1080p and 43–47% at 4K. VNNI removes five more loop
  instructions, but its timing delta remains within control variation; this kernel does not
  validate an end-to-end consumer dispatch.
- Next: measure a dispatch with less caller pressure on a real workload. Compare the packed
  pair, SAD and constant-memory forms before selecting the default path.
- Done when: a VNNI accumulation is chosen on a host that reports the feature, the baseline
  sequence still runs everywhere else, and both answer the same on the differential tests.
- Related: platform.portability.103, compiler.codegen.023, std.pixel.041, std.pixel.image.054, std.pixel.image.055.

### compiler.codegen.023 — Extend measured dynamic SIMD lane lowering

- Evidence: a bounded computed dword read from a 256-bit value now selects directly from the
  vector. The isolated read went from eight to seven instructions and removed its frame
  accesses. Reads from caller-owned storage keep their memory form.
- Evidence: a computed dword update of a private 256-bit value now blends in registers when
  the index is masked or dominated by an unsigned range check. The isolated native leaf is
  about twice as fast as the store-and-reload path. The Core control is neutral. Escaped
  storage and indexes without a range proof keep the memory path.
- Evidence: a shared dynamic qword selector takes 123% and 142% of the indexed memory
  time in the two- and four-word AES key-wrap controls. In DTS, selecting from a published
  DCT pair in XMM takes 98–100% of the indexed scalar time over nine measurement pairs.
  The 16 native DTS tests execute 521,984 scalar history conversions. Folding each load
  into its conversion saves at most 0.38% of their instructions and reaches timing parity
  in the isolated control.
- Next: look for a measured consumer of the update and for profitable reads and writes at
  other widths. An AV1 palette experiment selects adjacent word thresholds with one XMM
  shuffle and removes 45,612 vector stack operations. With the selector folded into the
  shuffle, whole-decode instructions still rise 0.60% and paired native timings overlap.
  In the Core RegExp tail, XMM byte selection replaces 128.5 million indexed byte reads,
  all simulated L1 hits. It adds four instructions per byte selected, raising whole-benchmark
  instructions 6.98% without a native timing gain. Keep the indexed byte load there.
  Preserve separate rounding for explicit `Swag.mulAdd`.
- Done when: encoder regressions and `PrintMicro` confirm each retained idiom and end-to-end
  benchmarks show no fallback regression.
- Related: compiler.codegen.022.

### compiler.codegen.025 — Isolate DNG forward-matrix corruption under caller pressure

- Evidence: a Release `image.raw.dng.linear.swg` failure changed one or more coefficients by
  exactly 1.0 in the forward-matrix scaling loop. Logging made the result stable, and the
  decoder now spells out the coefficient updates. Restoring the original nested loop in the
  full Pixel caller passes repeated Linux Release runs. The restored loop and explicit updates
  each pass both focused Windows Release tests under Wine. The restored code emits all nine
  updates and uses separate input and result storage at the call.
- Evidence: the Windows Release compiler builds from `f837f59a14`. Its archived Pixel test
  workspace stops at an `s32` to `u32` conversion diagnostic in the PNG unit before running
  the original matrix fixture. The old compiler's matrix behavior remains unverified.
- Evidence: a real Canon EOS 5D Mark III DNG from raw.pixls.us entry 2204 (CC0 1.0,
  SHA-256 `1d77dcc6cdb839b10c1948f0b4471984ab48cf15e973fb77520584cee72b603e`) passes through
  `Raw.loadPreview` and the normal dual-matrix calibration path, producing a 960×409 developed
  image. With the current compiler, the historical nested loop and the explicit matrix builder
  give the same result except for one float32 ULP in one mapped matrix coefficient; this changes
  three output bytes by ±1. Independent float32 evaluation confirms that difference comes from
  source grouping (`forward * (balance * scale)` versus `(forward * balance) * scale`). It does
  not reproduce the historical 1.0 corruption. The existing synthetic test does not cover a
  dual-matrix real DNG or assert this ULP difference.
- Evidence: the archived Release compiler at `f837f59a148f8d6445327326cba89c862f07f50c` also
  completes `Raw.loadPreview` on that Canon fixture with both the historical nested loop and the
  explicit matrix builder, producing 960×409 images. Its synthetic RGB comparator still fails,
  but prints no differing bytes; sandbox cleanup prevented capturing the real RGB output or
  coefficient bits. This does not confirm the historical 1.0 corruption.
- Next: make the isolated real-DNG test emit its RGB hash and exact forward/camera matrix float
  bits under the archived compiler. If it does not reproduce 1.0, establish the historical build
  explanation and remove this entry.
- Done when: a minimal compiler test reproduces and a backend fix passes, or the original
  failure has a source-level or historical explanation and this entry is removed.

### compiler.codegen.033 — Close the HEVC and H.264 decode-rate gap with FFmpeg

- Evidence: `bench/video-benchmark` decodes generated 1080p streams with one runtime worker.
  Swag takes about 1.4 times FFmpeg's single-thread time on H.264 and 1.7 on HEVC. On the HEVC
  stream Swag runs 9.4 billion instructions against FFmpeg's 7.1 under callgrind (1.3 times), so
  roughly half of the time gap is lower throughput per instruction. Release builds carry no safety
  checks. Weighted by executed instructions, 7.6% of the HEVC decode touches the stack frame
  (4.4% loads, 3.2% stores), so frame traffic alone does not explain the gap; it is highest in
  `filterFlaggedEdge` (18%), `filterLumaEdge` (17%), `residualCoding` and `applySaoBlock` (11%).
  `residualCoding` is 17% of the instructions and calls 19 functions.
- Evidence: callgrind's cache and branch simulation on the same HEVC stream gives similar branch
  mispredictions (40.0 million against 36.4) and fewer data references than FFmpeg (2.41 billion
  against 2.60), but twice the first-level write misses (46.6 million against 21.5) and 1.6 times
  the total misses. The write misses sit in `combinePrediction` (6.8 million), `applySaoBlock`
  (6.4), `memcpy` (4.5), `Frame.reducePlane` (4.4, plus 8.7 read misses), `fillBlocks`,
  `storeMotion`, `startPicture` and `memset`: sixteen-bit working planes, their conversion to the
  output planes, and whole-plane copies and clears. `inverseTransform` and `combinePrediction`
  hold the most mispredictions (1.9 and 1.6 million).
- Evidence: in-place SAO now skips copying unchanged blocks back to the picture. On a
  12-picture sample with four workers, `applySaoBlock` executes 1.78 million fewer instructions
  over two passes. The one-worker whole-picture SAO kernels execute the same instructions.
  The decoded planes match for both worker counts on 12- and 90-picture streams.
- Evidence: motion storage snapshots the block's motion before filling its grid cells, and
  picture setup resets the motion grid with typed initialization. On the 12-picture single-worker
  control over two passes, `storeMotion` executes 5.44 million fewer instructions and
  `startPicture` 6.27 million fewer. The whole process saves 11.71 million instructions.
  The 12- and 90-picture plane digests match with one and four workers.
- Evidence: `Frame.reducePlane` converts 32 adjacent samples per AVX2 iteration, preserving
  the 16-sample and scalar tails. On the 90-picture 1080p Main control it executes 120.53
  million fewer instructions over two passes (37.5% fewer in the converter and 0.67% fewer
  overall). All six 8-, 10- and 12-bit outputs match. The paired native runs vary by more
  than the whole-process instruction change.
- Evidence: constant AVX2 shuffles that preserve dword pairs use an immediate quadword
  permutation. The 8-bit HEVC reducer executes 9.09% fewer instructions and reads 2.33
  million fewer mask operands over two passes of the 12-picture control. The 10- and
  12-bit reducers also execute fewer instructions, and the decoded planes match.
- Evidence: across ten paired blocks per 1080p stream, the seven combined decoder changes
  produce byte-identical planes to the control and FFmpeg 7.1.5. With the repository benchmark’s
  timing, Swag takes 1.31x FFmpeg on CABAC, 1.62x on CAVLC, and 1.59x and 1.47x on the
  two HEVC streams. The combined changes’ CPU-time intervals overlap the repeated control.
- Evidence: 8-bit one-list luma blocks with identity weights and one fractional axis can
  filter and write the picture directly in the padded window. About one third of the luma
  blocks that previously reached `combinePrediction` take this path on the two 1080p
  streams. On the 12-picture control, whole-decode instructions fall 0.27% and simulated
  D1 write misses fall 0.76%. Both full streams remain byte-exact against FFmpeg.
- Evidence: HEVC lanes publish top padding once and finish writing the bottom edge before
  completion. On two passes over the 12-picture Main prefix this avoids 5,760 duplicate
  row copies (16.59 MB) and lowers simulated D1 write misses 1.39%. The serial copy count
  is identical. Both 90-picture streams match FFmpeg at one and four configured workers.
- Evidence: HEVC CABAC reuses the loaded range and tests the low offset register directly
  before a refill. On the 12-picture Main prefix, residual coding executes 2.04% fewer
  instructions. Whole-decode instructions fall 0.47% and data reads fall 1.69%. Both 90-picture
  streams and the transform-skip fixture match FFmpeg.
- Evidence: the residual decoder reuses the significance mask left by the greater-than-one
  loop. Over the CABAC control, this removes another 5.76 million instructions on the Main
  prefix, or 1.06% in `residualCoding` and 0.20% overall. The full planes remain byte-exact.
- Evidence: `inverseTransform` reuses a 32×32 s16 buffer owned by each private WPP decoder.
  Release stack reservation drops from 2,928 to 96 bytes while each decoder grows by 2 KiB.
  One hundred seven HEVC tests pass in JIT and native, including all 8-, 10- and 12-bit
  transform shapes. Main and noisy 90-picture streams and the 48-picture Main10 WPP corpus
  match FFmpeg and stock at four actual workers. The scheduler records four worker registrations,
  and the direct WPP conformance test records 22 `decodeWavefrontRows` and 88 row calls.
- Evidence: a CTB seam guard removes 438,656 intra-CTB wrapper calls. Under four actual
  workers, whole-decode instructions fall 0.474% on Main and 0.407% on the noisy stream.
  The filter body grows 23 bytes and its frame grows 16; the D1 misses are nearly unchanged,
  and six ordered native Main trials do not distinguish runtime.
- Next: measure with hardware counters (cycles, store-forwarding
  blocks, fetch stalls) to size each cause. Then cut data movement first: write the output planes
  directly for 8-bit streams, drop the plane-wide copies and clears per picture, and fuse
  `combinePrediction` with the SAO pass where the blocks are still in cache. After that take the
  instruction-count gap function by function (`residualCoding` first). A direct DC-only
  residual path covered 2.15–6.86% of coded blocks in the two short controls and saved less
  than 0.09% of whole-decode instructions with no reproducible time gain. Measure instructions
  and time with alternating passes after each change.
- Done when: the Swag/FFmpeg single-thread ratio is repeatably below 1.2 on both streams with
  decoded planes unchanged, or the remaining gap is attributed to named causes with evidence.

### compiler.codegen.034 — Keep the DFA scan's invariants out of its hot back edge

- Evidence: in `Parser.RegExp` the DFA forward scan (`dfa.swg`, the `while pos < limit` loop of
  the forward search) has calls only on its cold arms (`computeTransition`, `resync`). The hot
  path reads a byte, a class and a transition, yet each iteration also stores `pos` and the slot
  to the frame and, on the back edge, reloads six loop invariants (`limit`, `data`, `classes`
  and three others) from their spill slots, `r14` and `r15` included. The values sit in
  registers the body reuses for temporaries, so the merge after the cold arms restores them. A
  scan of `[a-z]+[0-9]+[a-z_0-9]*` over 470 KB runs about 20 instructions per byte, 8 of them
  frame traffic.
- Evidence: the backend now moves two of the five remaining latch reloads after the last
  guarded call or possibly aliasing store, when register and frame values agree on all other
  paths. On the matched Release DFA workload, the scan drops from 306.0 to 286.2 million
  instructions and from 69.1 to 49.4 million direct frame accesses at the same code size.
  With the current in-place SAO, the HEVC control adds 6,818 cold `applySaoBlock` frame loads
  at both worker counts. Whole-process instruction changes are below 0.001%.
- Evidence: a return-edge reload of `lastMatch` now runs only when the shared test exits the
  scan. The matched workload drops further to 266.5 million instructions and 39.5 million direct
  frame accesses, and its body shrinks by 17 bytes. All 80 regexp cases pass in each mode.
  CABAC, CAVLC and HEVC match byte for byte with one and four workers, and the linked codec
  controls retain their instruction sequences.
- Next: inspect the three remaining latch reloads and the loop-carried position stores. A
  tag-arm rename removed 9.87 million instructions and direct frame accesses in the matched
  scan. The default placement moved the latch across a second fetch window. Native timings
  changed direction with the 64-byte alignment phase and overlapped the A/A variation,
  so require a reproducible gain before retaining the rename.
- Done when: the hot back edge of the DFA scan has no frame loads, and the regexp kernel's time
  drops without regressing the codec consumers of compiler.codegen.007.
- Related: compiler.codegen.007.

### compiler.codegen.037 — Release a temporary whose view is stored by a handled call

- Evidence: `let found = try find(owner.toString())` keeps the temporary for the rest of the
  function, and never drops it, when three things hold: the call sits under `try`, `expect` or
  `catch`, the operand reaches it as a view, and the stored or returned value can hold that view (a
  pointer, a string, a slice, an interface, or a structure). `=> build(owner.toString())` does the
  same when it returns a structure. `registerTemporaryDrop` skips these drops on purpose. Every other
  operand of a handled call is dropped once, on success and on failure.
- Evidence: the same exception covers an arm of a conditional, both sides of `orelse` and a link of an
  optional chain, when the statement stores or returns the view: `x ? null : table.tryFind(build())`.
  Swag Scope relies on it, as `let folder = Path.directoryName(fixture(name)) orelse ""` reads the
  view later. An argument that contains a `try`, as in `Value.ofString(.String, try readString())`,
  was also seen to keep its owner in the USD importer; this one is not reduced.
- Evidence: without `try`, the same statement drops the operand at its end. A result that views it
  then dangles with no diagnostic: `func view(s: String)->string => s.toString()` followed by
  `let v = view(build())` prints freed memory. `sanity_err_borrow_temporary` covers a direct
  conversion only, not a view that a call returns.
- Evidence: dropping these operands too passed every compiler suite but `managedoperand.swg`, which
  states the current lifetime, and freed the memory that the example above reads under `expect`. The
  JPEG encoder aliases and the TagBin codec have relied on that lifetime.
- Next: let the escape analysis tell whether the result of a call can view an argument, report the
  view that outlives its temporary, correct the consumers it finds, then drop these operands.
- Done when: a view of a temporary argument that a call returns is either consumed by the statement
  or reported, with and without `try`, and no operand outlives its statement.

### compiler.codegen.041 — Run the hooks of a narrow struct returned by the Windows C convention

- Evidence: the Swag convention returns every struct with a lifecycle hook through caller storage,
  and System V results already pass through storage. A function declared with the C convention on
  Windows still returns a struct of at most eight bytes in a register, as the platform requires, and
  `emitFunctionReturn` runs no `opPostCopy` there.
- Evidence: this was read in the code and not reproduced. No function under `bin/` is known to
  return such a struct with that convention.
- Next: reproduce it on Windows, then either give the register path a stack slot for the hook, as
  the System V path has, or refuse the signature with a diagnostic.
- Done when: a Windows case holds the count of such a result, or the declaration is rejected.

### compiler.codegen.047 — Keep `defer #fail` quiet when a call made by an error handler succeeds

- Evidence: a function whose `defer #fail` resets an output runs that deferred statement although it
  succeeds, when it is called with `try` from the handler of a `catch { ... } { ... }` block:

  ```swag
  func inner(count: *u64) fail { defer #fail deref count = 0; deref count = 5; }
  func outer(count: *u64) fail { catch { try bad() } { try inner(count) } }
  ```

  `expect inner(ref a)` leaves 5 and `expect outer(ref b)` leaves 0. With `catch inner(count) orelse`
  in the handler the deferred statement stays quiet, and so it does without an error being handled.
- Evidence: this made the zlib inflater return an empty output with no error, so the image viewer
  reads its fallback after `catch { ... } into failure` instead of inside a handler.
- Next: find how the end of a function decides that it failed: the error of the handled block seems
  to be read as its own. Save it before the handler runs, or decide from the call's own state.
- Done when: a native and a JIT case hold the example above, with `#fail` and `#nofail`.

### compiler.codegen.048 — Keep every lane when a 256-bit product meets a reloaded operand

- Evidence: `ReloadedAccumulation::match` in `Pass.PostRAPeephole.FloatThreeOperand.cpp` refuses
  accumulations of `B128` but not of `B256`. The two rewrites that use it build scalar fused
  operations only, so `x * splat(a) + splat(b)` on `#simd [8] f32`, with a spilled splat reloaded
  between the product and the addition, becomes `vfmadd231ss`. Lane 0 is right, lanes 1 to 7 are
  wrong, and nothing is reported.
- Evidence: seen natively in Release on Linux, in a function of eight-lane floats with many live
  splats. The same expression alone in a function compiles correctly: it takes register pressure.
  Refusing `B256` in `match` as well made every lane of that function correct. No other test ran
  with that change.
- Next: write a native case with enough register pressure to fail, for `f32` and `f64`, then refuse
  `B256` or emit the packed fused operations under the `noNaN` condition of `tryFuseFloatProduct`.
  Check whether the bootstrapped compiler carries the same rewrite.
- Done when: the case checks every lane, fails without the fix and passes with it, and the SIMD
  tests still pass.

### compiler.codegen.049 — Accept an integer literal cast to a pointer as a field default

- Evidence: the program below ends with "internal compiler error: job 'CodeGen' returned an error
  without a diagnostic".

  ```swag
  struct S { at: [*] u8 = cast([*] u8, 1_u64) }
  #main { var s: S; Swag.assert(s.at == cast([*] u8, 1_u64)) }
  ```

- Next: find how the default value of the struct is materialized, and emit the address as plain data
  without a relocation.
- Done when: the program runs, and a native case covers it beside a null default.

### compiler.codegen.050 — Copy a five-byte struct chosen by a conditional without writing past it

- Evidence: this program prints `bad` with `-bc release` and `ok` with `-bc devmode`. `known` takes five
  bytes, the release code copies eight, and the write reaches the saved return address.

  ```swag
  struct Five { a, b, c, d, e: bool }
  struct Holder { mask: u16, isPlain: bool, isOn: bool }
  #[Swag.NoInline]
  func make(on, last: bool)->Five => {on, on, on, on, on or last}
  impl Holder
  {
      #[Swag.NoInline]
      mtd const get(last: bool)->Five
      {
          let known = .isPlain ? Five{false, false, false, false, last} : make(.isOn, last)
          return {
              a: known.a or .mask & 1,
              b: known.b or .mask & 2,
              c: known.c or .mask & 4,
              d: known.d or .mask & 8,
              e: known.e or .mask & 16}
      }
  }
  #main
  {
      var h: Holder
      h.isOn = true
      let r = h.get(false)
      Swag.print(r.a and r.e ? "ok\n" : "bad\n")
  }
  ```

- Next: find the pass that widens the copy, and check the sizes 3, 5, 6 and 7 for both arms of a
  conditional and for a returned struct.
- Done when: the program prints `ok` in both configurations, and a native case covers each size.
- Related: compiler.optimization.181

### compiler.codegen.051 — Keep the width of an atomic addition whose result is converted

- Evidence: `func f(p: *u8, v: u8)->u64 { return Swag.atomicAdd(p, v) }` also changes the byte after `p`.
  With the bytes 250 and 1 and `v` equal to 10, the memory becomes 4 and 2 in place of 4 and 1, in devmode
  and in release. The same function with a `u8` result is right.
- Next: take the width of the memory access from the pointed type, not from the type that the result is
  converted to. Check the other atomic intrinsics and the widths 16 and 32.
- Done when: a native case checks the bytes around the target for every atomic intrinsic and width.

### compiler.codegen.052 — Keep the length of a string that a closure captures by value

- Evidence: this program prints `[] 0 [0]` in place of `[abc] 3 [4]`, in devmode and in release.

  ```swag
  #main
  {
      let q = "abc"
      let f = func|q|()->string => q
      let g = func|y = "abcd"|()->string => y
      Swag.print("[", f(), "] ", f().count, " [", g().count, "]\n")
  }
  ```

- Next: check the size that the capture copies for a value of two words that is a constant, then the other
  types of two words: slice, `any` and interface.
- Done when: a native case captures a value of each of these types, constant and not constant, by value and
  by `name = expression`.

### compiler.codegen.053 — Call an operator through a `using` field that is not the only field

- Evidence: the executable of this program stops on an access violation (exit code 139). With a single field
  in `D`, it prints `true`.

  ```swag
  struct B { x: s32 }
  impl B { mtd const opEquals(k: s32)->bool => .x == k }
  struct D
  {
      using b: B
      z: s32
  }
  #main
  {
      let d = D{{7}, 1}
      Swag.print(d == 7, "\n")
  }
  ```

- Next: compare how the receiver is passed for `d == 7` and for `d.b == 7`; the second form gives the address
  of the field.
- Done when: the program prints `true`, and a native case covers a comparison, an arithmetic operator and an
  assignment through a `using` field at an offset other than zero.

### compiler.codegen.054 — Negate the lanes of a vector as a float is negated

- Evidence: the unary minus on a float lane that holds +0 gives +0, while the same operator on a scalar
  gives -0. This program prints `0 2147483648`.

  ```swag
  #main
  {
      var a: #simd [4] f32
      a = -a
      var b: f32
      b = -b
      Swag.print(cast #bit (u32, a[0]), " ", cast #bit (u32, b), "\n")
  }
  ```

- Next: flip the sign bit of each lane in place of a subtraction from zero, for `f32` and `f64`.
- Done when: both numbers are equal, and a native case covers zero, infinity and a NaN in each lane type.

### compiler.codegen.055 — Give a field of a struct literal its value through `opSet`

- Evidence: this program stops the compiler with an internal error (`CodeGen.Constant.cpp:895`, `hasLayout`).
  With `var b: A = [1, 2]` the same conversion works.

  ```swag
  struct A { v: [2] s32 }
  impl A { mtd opSet(s: [..] const s32) { .v[0] = s[0]; .v[1] = s[1] } }
  struct C { b: A }
  #main
  {
      let c = C{b: [1, 2]}
      Swag.print(c.b.v[0], c.b.v[1], "\n")
  }
  ```

- Next: build the slice of the array literal before the call, as the initialization of a variable does.
- Done when: the program prints `12`, and a native case covers an `opSet` for a slice, an array and a string
  in a struct literal.

### compiler.codegen.056 — Choose between a proven `maybe` pointer and a pointer

- Evidence: this program ends with "internal compiler error: job 'CodeGen' returned an error without a
  diagnostic", in both configurations. The conditional is accepted by the semantic pass.

  ```swag
  struct B { d: s32 }
  func go(b: maybe *B, c: *B)
  {
      if not b { return; }
      let a = c.d == 0 ? b : c
      Swag.print(a.d, #stringof(#typeof(a)), "\n")
  }
  #main { var b: B
   go(ref b, ref b) }
  ```

- Next: give both branches the type without `maybe` once the first one is proven, before the code is generated.
- Done when: the program prints `0*B`, and a native case covers the proven value in each branch.

### compiler.codegen.057 — Keep a constant moved out of a loop

- Evidence: this program prints a wrong second number with `-bc release`, on x64 Linux. It is right in
  `devmode`. The loop loads the constant once, then writes each product in the register that holds it, so
  only the first turn reads the constant. A constant of 32 bits fits in the instruction and hides the fault.

  ```swag
  var g_W: [35] u64

  func scale()
  {
      for i in 32
      {
          g_W[i] *= #wrap 7691682945321957653_u64
      }
  }

  #main
  {
      for i in 2
      {
          g_W[i] = cast #wrap(u64, (i + 1) * #wrap 7_u32)
      }

      scale()
      Swag.print(g_W[0], " ", g_W[1], "\n")
  }
  ```

- Next: find which pass gives the product the register of the constant, although the next turn reads it.
- Done when: the program prints `16948292469834600339 15449840865959649062` in both configurations, and a
  native case covers a constant of 64 bits that a loop multiplies by.

### compiler.codegen.058 — Index an array chosen by a conditional

- Evidence: this program stops with a segmentation fault in both configurations: the value of the first
  element is used as the address of the array.

  ```swag
  #[Swag.NoInline]
  func pick(c: bool, i: u64)->s32
  {
      let row = c ? [1_s32, 2, 0] : [77_s32, 150, 29]
      return row[i]
  }

  #main { Swag.print(pick(false, 1), " ", pick(true, 1), "\n") }
  ```

- Next: give the conditional the address of the array literal of each branch, as for a struct.
- Done when: the program prints `150 2`, and a native case covers array literals in both branches.

### compiler.codegen.059 — Keep the definition of a value that folds to zero

- Evidence: this program prints `falsetrue 0.0 0.0` with `-bc release`, on x64 Linux, and `truetrue 0.0 0.0` in
  `devmode`, which is right. `#main` begins with `test ecx, 8; sete cl; test eax, 8; sete al`: both products
  `v11 * 5` were removed, and the tests that read them were not. The results depend on what the registers
  hold, so a change elsewhere in the program can hide the fault. `pick` alone, without parameters, is right.

  ```swag
  var g_V: [64] u64

  func pick(a1: u16, a3: f32, a4: u64)->bool
  {
      discard a1
      discard a3
      discard a4
      var v7  = 0_u8
      var v11 = 4_u8 != v7 ? 0_s64 : 1_s64
      return ((v11 * #wrap 5_s64) & 8) == 0
  }

  func second(a20: s32, a21: s64 = 9_s64)->f64
  {
      discard a20
      discard a21
      return 0
  }

  func third()->f64
  {
      return 0
  }

  #main
  {
      let r59 = pick(0_u16, 0.0_f32, g_V[45])
      let r60 = pick(0_u16, cast(f32, 0_s32 & 127), g_V[11])
      let r34 = second(0)
      let r35 = third()
      Swag.print(r59, r60, " ", r34, " ", r35, "\n")
  }
  ```

- Next: find which pass removes the product, or its zero, while the test still reads its register.
- Done when: the program prints `truetrue 0.0 0.0` in both configurations, and a native case covers it.

### compiler.codegen.060 — Round the values next to a half and above 2^52

- Evidence: `Swag.round` of an `f64` gives a wrong result for three kinds of values, in devmode and in release
  on x64 Linux: 1 for 0.49999999999999994, 4503599627370498 for 4503599627370497, and +0 for -0. This program
  prints `4607182418800017408 4841369599423283202 0`.

  ```swag
  #[Swag.NoInline]
  func bits(x: f64)->u64 => cast #bit(u64, Swag.round(x))

  #main
  {
      Swag.print(bits(0.49999999999999994_f64), " ", bits(4503599627370497.0_f64), " ", bits(-0.0_f64), "\n")
  }
  ```

- Evidence: the same three wrong results on x64 Windows, in devmode and in release, and with values that are read
  when the program runs.
- Evidence: such results come from adding a half before the truncation, which was not checked in the compiler.
  The compiler written in Swag gives the right bits when it is built by itself. Built by swc-cpp, it folds the calls
  with the code of swc-cpp and gives the wrong ones.
- Next: round the magnitude down, add one when what is left is at least a half, then put the sign back. Check
  `f32` too.
- Done when: the program prints `0 4841369599423283201 9223372036854775808`, and a native case covers these
  values and their opposites for `f32` and `f64`.

### compiler.codegen.061 — Keep the bytes of a swapped number that is extended

- Evidence: `Swag.byteSwap` of a `u32` or of a `u16` gives 0 when the function returns it as a `u64`, in devmode
  and in release on x64 Linux. The value is right when a variable holds it before the return. This program
  prints `0 0 67305985`.

  ```swag
  #[Swag.NoInline]
  func swap32(x: u32)->u64 => Swag.byteSwap(x)

  #[Swag.NoInline]
  func swap16(x: u16)->u64 => Swag.byteSwap(x)

  #[Swag.NoInline]
  func named(x: u32)->u64
  {
      let y = Swag.byteSwap(x)
      return y
  }

  #main
  {
      Swag.print(swap32(0x01020304), " ", swap16(0x0102), " ", named(0x01020304), "\n")
  }
  ```

- Evidence: such results come from a swap of all 64 bits whose low half is kept, which was not checked in the
  compiler. The compiler written in Swag gives the right values.
- Next: find how the implicit conversion of the result changes the width of the intrinsic.
- Done when: the program prints `67305985 513 67305985` in both configurations, and a native case covers it.
