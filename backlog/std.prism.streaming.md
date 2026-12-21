# Prism streaming and cooking

Mesh and texture residency, demand, virtual texturing, texture cooking, and background asset delivery.

[Prism backlog](std.prism.md)

### std.prism.streaming.001 — Stream resources by priority, with mipmaps and levels of detail

- Evidence: import decodes every buffer and image before the first frame, the whole scene is
  uploaded at once, and textures are decoded to RGBA8; FlightHelmet and Sponza wait for every
  texture before showing anything. The decoders exist as components that glTF import uses
  without registration:
  `Prism.Meshopt` (`src/import/gltf/meshopt.swg`) decodes every `KHR_`/`EXT_meshopt_compression`
  bitstream and filter, bit-exact with the reference scalar decoder on BrainStem and
  MeshoptCubeTest. Attribute groups decode through the byte-shuffle path of the reference SIMD
  decoder (`Math.Simd.shuffle`), about 2.2 times the former scalar path on 16 MB of output;
  the delta reconstruction is still scalar, where the reference transposes and sums four
  lanes at once (`decodeDeltas4Simd`). `std/pixel` decodes KTX2 UASTC (Zstandard or not) to RGBA8
  for every level (`decode/basisu/uastc.swg` through `TextureBlocks`), 51 Mtexel/s with
  Zstandard on FlightHelmet. It also decodes BasisLZ (ETC1S) to RGBA8, alpha slices included
  (`decode/basisu/etc1s.swg`): the five ETC1S textures of FlightHelmet reach 34.9 to 38.7 dB
  PSNR against their source PNGs at 2048x2048, about 10 ms each inside the decoder (420
  Mpixel/s, one thread, Linux release; slice decoding is 4 to 5 ms of it, serial Huffman).
  `ImageReader.readCompressedTexture` transcodes ETC1S to BC7 mode 5 blocks with their layout
  (a CPU-side `CompressedTextureSource`), about 7.5 ms for 2048x2048 with per-selector cached
  fits and SIMD endpoints, decoding to 43 to 53 dB PSNR of the RGBA8 path. The reader layers
  around both add 1 to 3 ms per image. UASTC transcodes to BC7 the same way
  (`decode/basisu/uastc.bc7.swg`, a port of the reference transcoder): each of the 19 modes becomes
  the BC7 mode that keeps its weights, with p-bits picked per endpoint. Random blocks of every mode
  decode within 42 to 55 dB of the UASTC texels and the FlightHelmet normal crop within 53 dB; a
  2048x2048 texture of random blocks takes about 16 ms (260 Mtexel/s, one thread), against 8 ms
  to decode it to RGBA8 (a vector palette, exact in 16-bit lanes), with table-driven p-bit searches, indices packed as one word, and the
  fused rounding of the release build reproduced exactly so every configuration writes the same
  blocks. `DecodeOptions.transcodeTarget` also sends UASTC to ASTC 4x4
  (`uastc.astc.swg`: the coded endpoints, weights and partition seeds rewritten under each mode's
  ASTC block mode, subsets that would trip blue contraction swapped, solid blocks as void
  extents), which decodes to exactly the UASTC texels for every mode and for the FlightHelmet
  crop, and to ETC2 RGB or RGBA (`uastc.etc2.swg`: ETC1 colors from the encoder's flip,
  intensity and bias hints, EAC alpha from its table hint), about 28 dB on that crop, 2 dB under a
  search of every flip and intensity. The 2048x2048 random texture takes about 11 ms to ASTC
  (380 Mtexel/s), 14 ms to ETC2 RGB and 19 ms to ETC2 RGBA, with SIMD subblock sums, bias,
  thresholds and selector ranks, a vector EAC search and the ASTC weights reversed as whole
  words, writing the same bytes in every configuration. `std/pixel` decodes
  ASTC 4x4 LDR and ETC2 RGB/RGBA (ETC1, T, H, planar and EAC) blocks on the CPU, also read from
  KTX2 Vulkan formats 147/148, 151/152 and 157/158. ETC1S takes the same three targets:
  ETC2 RGB exactly (an ETC1 differential block with a zero delta), its alpha slice as EAC blocks
  searched once per alpha endpoint and set of used levels, and ASTC from the BC7 least-squares
  fit, with 8-bit endpoints when opaque and a dual plane of 48-level endpoints with alpha (the
  layouts of UASTC modes 1 and 11), 32 to 58 dB on the FlightHelmet levels. With slice decoding,
  the 2048x2048 MetalParts base color reads in about 5.4 ms to ETC2, 7.4 ms to BC7 and 8.4 ms to
  ASTC. The ETC1S global codebooks are decoded again for each
  image read; cache them per file when mip streaming needs it. `Prism.Draco` (`src/import/gltf/draco/`)
  is a native port of Draco 2.2 mesh decoding: sequential and Edgebreaker connectivity
  (standard and valence traversals, attribute seams), rANS and tagged/raw symbol coding, and
  every attribute prediction of 2.2 (difference, parallelogram, multi- and constrained
  multi-parallelogram, portable texture coordinates, geometric normals, wrap and octahedron
  transforms). It decodes all 253 Draco primitives of the 16 glTF-Draco sample models with the
  same triangles as their plain glTF variant within quantization, at about 4 Mtri/s or 41 MB/s
  of compressed input (134,483 faces in 33.7 ms, one thread, Linux release), with vertex fans
  gathered once, rANS decoded in registers and SIMD for its tables and zigzag decoding. `decode` takes
  `Limits` on faces, points and bytes, and `Draco.GltfDecoder` implements
  `Gltf.IPrimitiveDecoder` for `KHR_draco_mesh_compression`, which the glTF importer uses
  unless another decoder is registered. The device contract takes block formats:
  `TextureFormat` has BC1 to BC7 (BC6H unsigned and signed), ASTC 4x4 and ETC2 (RGB and RGBA)
  with their sRGB variants, `DeviceFeatures` says which of the three families (BC, ASTC, ETC2) the device samples and
  `preferredTextureCompression` picks BC7, then ASTC, then ETC2. `createTexture` takes every
  level of a compressed texture, largest first, and `writeTexture` takes whole blocks; compressed
  textures are never renderable, 3D or read back. The Vulkan device enables the BC, ASTC LDR and
  ETC2 features and reports one only when both encodings can be sampled, filtered and copied
  into. `ImportOptions.textureCompression` makes the glTF importer keep, next to the RGBA8 image,
  the transcoded block chain of each KTX2 image (`Scene.compressedImages`), and the stored chain
  of a KTX2 or DDS texture of BC, ASTC or ETC2 blocks, turned top-down by
  `Pixel.CompressedTextureSource.turnTopDown`; `Renderer.upload` uploads that chain when the
  device samples its format, else the RGBA8 image. A color read needs an sRGB variant, so BC4,
  BC5 and BC6H blocks go up only for data reads, and BC4 reads as red on the GPU and as gray when
  decoded, so its blocks go up only for images every material reads through its red channel.
  Pixel extracts BC6H blocks from DDS and KTX2 and decodes them to RGB half floats. HDR
  environment panoramas are still baked from decoded images.
  A recording test checks the contract, the import of the FlightHelmet lenses KTX2 to each target
  and the fallback; an integration test (`integration/compressedtextures.swg`) draws each format
  the device samples and compares it with the CPU decode: the transcoded lenses texture within 1,
  BC1 to BC5 within 2 (BC3 alpha, BC4 and BC5 interpolation rounds differently across decoders),
  BC6H exactly. It passes on lavapipe (Mesa 25.2, Linux) for BC7 and BC1 to BC6H under the
  validation layer; lavapipe has no ASTC or ETC2, which still wait for a GPU.
  Pixel's OpenGL renderer uploads BC1 to BC7 blocks directly, BC6H included as RGB half floats:
  blocks that cannot turn bottom-up go up top-down, and the base shader flips their vertical
  texture coordinate while readback reverses their rows. It keeps decoding ETC2 and ASTC on the
  CPU.
- Decision: streaming is two layers. The generic part is `Prism.Streaming` in `std/prism` (`src/assets/`; it began as the `std/assets`
  module, merged into Prism, see std.assets.md), which also holds the pack format (`Prism.Streaming.Pack`) and cooking (`Prism.Cook`,
  std.assets.001) and depends on nothing but core (threads, files, Zstandard, hashing). It began
  in core; the owner moved it out: streaming and cooking are engine capabilities shared by audio,
  physics, gameplay data, tools and servers without a GPU, so they cannot live in Prism, and they
  are too large and too specialised for core. It knows nothing of Prism:
  a `Streaming.Loader` takes requests for byte ranges of named resources, each with a priority,
  dependencies, a coalescing key and an optional decode function, and hands back bytes ready to
  use. Prism plugs resource kinds in as decode functions and keeps GPU residency to itself. A
  request is a handle with a generation; one handle per holder, so identical requests (same key)
  share one entry, counted by its handles, whose priority is the highest of its holders and of
  the requests that depend on it. An entry moves through `Queued` (in a priority heap whose keys
  change in place), `Reading`, `Waiting` (read, its dependencies not yet ready), `Decoding` (a
  `Swag.Work` at `Background` priority, a bounded number at a time, highest priority first),
  `Ready`, or `Failed`; uploading, partially resident and resident are the owner's states on top
  of `Ready`. Releasing the last handle cancels: a queued entry leaves the heap at once, a read in
  flight or a decode finishes its stage, then frees its memory and delivers nothing, and a
  dependency stays alive while a dependent holds it. A failed or cancelled dependency fails its
  dependents. Completions are delivered only by `Loader.pump`, on the thread the owner chooses
  (the renderer calls it once per frame); between pumps, stage transitions happen on the thread
  that finishes a stage, so a frame never waits and a level does not wait a frame per stage. A
  manual mode advances only inside `pump`, decodes included, for deterministic tests. Staging
  memory (read buffers and decoded output) is charged to a budget: a read starts only while it
  fits and fewer than the configured reads are in flight, so an owner that does not consume
  ready data stops new reads (back-pressure). The task graph needs no external completion for
  this: the frame does not wait on loads, it pumps them, and a decode that wants parallelism runs
  a graph of its own inside its `Work`; std.core.064 keeps external completions for a frame job
  that must start after a GPU or loader event in the same frame. All I/O is batched, for the
  fast-SSD stacks: a `Streaming.ISource` takes a batch of `Streaming.Read` records and completes
  them in batches through a completion queue (the DirectStorage queue and io_uring model), never
  one blocking read per call. A read declares its stored range, its codec, its uncompressed size
  and its destination (staging memory the loader owns, or an opaque device buffer target of the
  owner), and a source says which codecs it decompresses itself; the loader decompresses the
  rest on the CPU before the decode. The file source submits batches to an `io_uring` ring on
  Linux and to I/O threads of its own elsewhere, so no pool worker blocks; the Windows I/O ring
  replaces those threads behind the same interface. DirectStorage on PC (GDeflate decompressed on
  the GPU into a destination buffer), Xbox Velocity (DirectStorage with BCPack) and the PS5 I/O
  complex (Kraken in hardware) each become a source that accepts reads of its codec with a device
  destination; nothing above the source changes. On the GPU, a streamed texture is reallocated
  to change its resident levels: going finer creates a texture of the new size, writes the new
  levels, copies the resident ones into it on the GPU (`IDevice.copyTextureLevels`), takes a new
  table entry and writes it into the material records that read the texture, and retires the old
  texture and entry through the device's deferred destruction. A frame makes at most one change
  per texture: its tail, or every finer level ready in a row, within a per-frame upload budget. A table entry
  in use by a submitted frame is never rewritten (update-unused-while-pending forbids it), and the
  material records are written in queue order, so no pipeline, shader key or CPU material changes:
  the shader key lists a streamed slot from the start and reads a neutral 1x1 texture (white,
  black for emission, a flat normal) until the texture's tail is resident. Eviction is the same
  move toward a smaller allocation: over the GPU budget, the texture of lowest priority (ties:
  the least recently raised) drops its finest level first, never its tail. Sparse residency,
  where a device has it, would replace the copy behind the same renderer contract. The tail is
  the run of levels at most 128 texels on a side, read and uploaded as one request; finer levels
  are one request each, at a priority that falls with their size, so across a scene every tail
  comes first and every level 0 last. KTX2 stores the smallest levels first behind its header,
  so the header and the tail are two short reads. Images without levels (PNG, JPEG) stream as one
  request decoded on a worker, whose mip chain the GPU builds; their lasting answer is the cooked
  container.
- Cooked container: one versioned file format for everything Prism derives from source assets,
  not one per kind. It absorbs the environment cache of std.prism.materials.001 (`PRISMIBL` files: version,
  kind, key, size, xxHash64, cube levels as half floats): a header with a magic, a format version,
  the producer's identity (compiler build, device identity where the content depends on it) and
  the content key; then a table of sections (texture, mesh buffers, environment cubes and
  harmonics, BRDF table), each a list of resources, each resource a list of levels or ranges;
  then the payload, stored as independently decompressible chunks of at most 64 KiB of output,
  each starting on a 4 KiB boundary, with a chunk table giving the file offset, stored size,
  output size and codec (none or Zstandard now; GDeflate, Kraken or BCPack written by a platform
  cooker), so any range is read and decompressed chunk by chunk by a CPU or a hardware path.
  Texture levels are stored smallest first in the device's block format, so a streamed texture
  reads its tail and each level as a byte range exactly as from KTX2 (stage 4, done). Migration of the
  environment cache (`src/lighting/environmentcache.swg`, done in stage 4): its `.prismibl` files of kind
  `Environment` and `BrdfTable` become environment and BRDF sections of this container under the
  same key, which already hashes the device and the filter shaders; `EnvironmentCache` keeps its
  read and write contract and reads its payload through the container's reader (an `ISource`),
  and a file of the old format is treated as a miss and rewritten once.
- Stage 1 (done): `Prism.Streaming` (loader, batched `ISource`, `FileSource`, `MemorySource`) with
  headless tests of priority, reprioritization, cancellation in each stage, coalescing,
  dependencies, failure propagation, budget back-pressure and a stress run; `Pixel.Ktx2Levels`
  reads one KTX2 level from its own byte range; `ImportOptions.deferImageFiles` leaves external
  image files to the renderer (`Scene.imageFiles`), and `Renderer.upload` streams them
  (`src/renderer/streaming/imagestreaming.swg`): header and level index, then the tail, then each finer
  level, decoded on loader workers to the block format the device samples (the importer's rules)
  or RGBA8, raised as above; PNG and JPEG files arrive whole. `Renderer.setImagePriority` (zero
  pauses an image, cancelling its pending levels), `setImageUploadBudget` (64 MiB a frame by
  default) and `imageStreamingStats` are its controls. The Vulkan device now retires an object
  released while upload commands are recorded only once they are submitted: destroying a
  texture right after writing or copying it had invalidated the pending upload buffer. A Vulkan
  test on lavapipe checks the neutral, tail and full frames, every level's content after the
  copies, equality with the synchronous upload (RGBA8 and BC7), pause and resume, with no
  validation message.
- Measured (prismbench `-load`, FlightHelmet at 640x480 on lavapipe, 4 shared cores, warm file
  cache, three runs each; times from the start of the import, device already open): KTX2
  BasisU decoded at import (`Decoded`, GPU-built mips) reaches its first frame at 1.20 to 1.28 s,
  transcoded at import to BC7 (`Blocks`) at 1.47 to 1.51 s; streamed, the first frame (neutral
  texels) ends at 0.80 to 0.84 s, every level is read and decoded by then (31.6 MB read, peak
  staging 72 MB), and full detail follows at frame 3: 2.01 to 2.10 s with the default 64 MiB
  budget, 1.50 to 1.56 s at frame 2 with an unlimited one. The PNG variant: 1.25 to 1.29 s
  decoded; streamed, first frame 0.81 to 0.85 s, data ready 0.93 to 1.06 s, full detail at
  1.27 to 1.30 s unlimited, 1.54 to 1.59 s (frame 5) with the default budget. The final streamed
  frame equals the `Blocks` frame (KTX2) and the `Decoded` frame (PNG) pixel for pixel. A
  lavapipe frame of this scene costs 0.4 to 0.7 s on the CPU, so time to full detail here is
  counted in frames: on a GPU it is the data-ready time plus two frames. The header round trip
  costs one of them (the level requests are issued by the frame that sees the header).
- Stage 2 (done): priorities from the frame and a GPU memory budget
  (`src/renderer/streaming/imageresidency.swg`). After culling and sorting, a frame job ("image demand")
  measures each streamed image its camera draws read: the most screen pixels one unit of its
  texture coordinates covers (log2, from the nearest point of each draw's world box, the
  largest axis scale of the instance, and the texture units per local unit of the primitive's
  coordinate set, computed once at upload from triangle and UV areas, times the slot's
  `KHR_texture_transform` scale), and the share of the screen the boxes cover. The next pump turns
  it into priorities: a level of side `s` is needed as much as `demand + coverage + log2(caller
  priority) - log2(s)`, so near, large images and magnified levels come first and an image no
  draw read ranks below every visible one (`setImagePriority` now scales the demand; zero still
  pauses). Each pump then plans, within `Renderer.setImageMemoryBudget` (1 GiB by default):
  tails, whole images (PNG, JPEG) and failed images are fixed; the finer levels of every image
  are taken most needed first while they fit, a resident level counting one level more needed
  so that levels do not trade places on a small change of view, and an image whose next level
  does not fit takes no finer one. Requests follow the plan: levels down to the target are
  requested, finer ones cancelled, priorities refreshed when the demand moved by a quarter level,
  and an image that waits for nothing releases its header and reads it again (its recorded size)
  when it needs a level later. Raises are made most urgent first within the upload budget; a
  finer level goes up only where the budget holds it once the levels beyond their plan are
  dropped, and the frame drops exactly what its raises and any overrun need, the least needed
  level first (ties: the least recently raised), never a tail, each image in one reallocation
  with `copyTextureLevels` toward a smaller texture (`Renderer.lowerResidency`). Byte counts use
  the delivered format, or before the tail the one expected from the KTX2 `vkFormat`
  (`Pixel.Ktx2Levels.vkFormat`, new) and the device's compression. `ImageStreamingStats` gained
  `settled`, `visible`, `visibleSettled`, `evicted` and `resident`. Tests: a headless one checks
  the measured demand against the projection, the ranking of a visible and an unseen image and
  the priority factor; another drives two textures under a budget of both tails and one level
  zero through three camera moves (recording device: resident bytes within the budget after
  every frame, the visible one complete, the other at its tail, one level dropped per move, the
  header read again); a Vulkan test on lavapipe repeats the moves and reads every level of both
  textures after each drop and re-raise, with the frame showing the finest resident level and no
  validation message.
- Stage 5 (done): `DirtyRecords` (`src/renderer/world/deformation.swg`) marks changed records of an
  `ElementArray` and writes each run of consecutive marked records once, or the whole array when
  it grows. The forward material table and the traced material array (`RayScene.retexture` marks,
  `RayScene.writeMaterials` writes once per pump) write only the records a residency change
  touched; a test checks the runs, and the streaming tests that no write after the upload reaches
  the default material's record in either table.
- Measured (prismbench `-load Streamed -memoryBudget <MiB> -orbitFrames <n>`, 640x480 on
  lavapipe, 4 cores shared with a load average near 12, so times are indicative): FlightHelmet
  KTX2 BasisU (15 streamed images, 71.3 MB resident unlimited) reaches full detail at frame 3 as
  in stage 1 (3.4 to 4.6 s here against 3.4 to 8.0 s for the stage 1 build run alternately);
  under 24 MiB it holds at most 24.9 MB, reads 15.7 of 31.6 MB and settles at frame 5, under
  12 MiB 12.3 MB, 9.1 MB read. Every image stays visible while the camera turns around the helmet,
  so nothing is evicted. Sponza with its textures written as RGBA8 KTX2 with full chains at half
  resolution (69 images, 91 MB of files; at full resolution the files pass the importer's 256 MiB
  input limit, below), seen from inside the atrium and turned through 24 frames: unlimited, 95.1
  MB resident and 99.5 MB read; under 24 MiB, at most 25.08 MB (budget 25.17 MB) over every frame,
  12 levels evicted and read again as the walls come into view, 42.6 MB read; the 65 visible
  images hold their planned levels at frame 3 in both.
- Stage 3 (done): `ImportOptions.deferMeshBuffers` leaves the geometry of primitives stored in
  buffer files, or in the binary chunk of a GLB read by `Scene.load`, in its file: the primitive
  keeps its material and the box of its position accessor, and `Primitive.deferred`
  (`src/scene/primitivefile.swg`) records its byte ranges, merged per primitive across gaps of
  up to 64 KiB, each with its meshopt encoding, and a recipe: the primitive's accessors and views
  remapped into a small glTF document (`src/import/gltf/deferral.swg`) that a worker decodes with
  the importer's own geometry path (`Parser.importGeometry`), Draco included, so the result is the
  synchronous import's, tangent generation included. The parser now reads buffers and views
  lazily when deferring. `Renderer.upload` streams such primitives
  (`src/renderer/streaming/meshstreaming.swg`): one loader request per range, keyed by an xxHash64 of its
  place and encoding so shared ranges read once, meshopt views decoded by the range's decode
  function, then a request of zero bytes (new in `Prism.Streaming`: it reads nothing and decodes
  once its dependencies are ready) that decodes the primitive and builds its vertex streams on
  the worker; each frame writes the ready primitives within `setMeshUploadBudget` (64 MiB by
  default, at least one a frame), and a primitive not resident is not drawn or shadowed.
  `setMeshPriority` (zero pauses a mesh) and `meshStreamingStats` are its controls. Skinned and
  morphed primitives, sparse accessors, data URIs, positions without a box and GLB bytes given in
  memory stay synchronous; the ray-traced scene (probe volumes, reflections, emissive lights)
  is built at upload and sees only the primitives resident then. Headless tests check the merged
  ranges, the decoded geometry against the synchronous import (plain, meshopt, Draco, GLB chunk,
  tangents) and the cases left synchronous; a Vulkan test on lavapipe checks the paused frame,
  one primitive a frame under a budget of one byte, and the final frame equal to the synchronous
  upload pixel for pixel, with no validation message.
- Measured (prismbench `-load ... -defer-meshes`, 640x360 on lavapipe, 4 cores shared at a load
  of about 10, one run each, so within roughly 30%; times from the start of the import, without
  then with deferred meshes; full detail is every image and primitive resident):
  Sponza (103 primitives, 10.2 MB read), images decoded at import: first frame 2.50 to 1.74 s,
  full 2.50 to 2.66 s; images streamed: first frame 1.33 to 0.18 s, full 3.68 to 2.58 s (meshes
  resident at 1.48 s). Sponza through gltfpack `-cc` (meshopt, 25 primitives, 1.9 MB): decoded
  images 4.35 to 1.63 s first, 4.35 to 2.36 s full; streamed images 1.20 to 0.15 s first, 3.34
  to 2.63 s full. ABeautifulGame GLB (15 primitives, 24 MB of geometry; its JPEGs are in the GLB
  and still decode at import): first frame 5.75 to 2.84 s, full 5.75 to 3.99 s. Its ETC1S and
  Draco GLB: import 1.65 to 0.64 s, first frame 4.96 to 3.16 s, full 4.96 to 5.58 s (frame 3).
  CarConcept KTX2 and Draco (109 primitives): first frame 2.32 to 0.11 s, full 3.58 to 3.26 s.
  Avocado Draco (one primitive): first frame 0.21 to 0.13 s, full unchanged at 0.77 s. Without
  geometry the first frame also skips pipeline compilation, which moves to the frames that
  receive the primitives.
- Decision (levels of detail): no scene of the corpus carries `MSFT_lod` (none of its glTF
  documents names the extension), so source levels have nothing to stream yet. Generated levels
  are the next step and belong with the cooked container: simplify each primitive meshopt-style
  (edge collapse under a quadric error, attribute seams and borders locked, an error bound per
  level) at cook time, store the levels coarsest first, stream the coarsest with the box and draw
  the finest resident level the screen error asks for; `MSFT_lod` then maps onto the same levels.
- Stage 4 (done): the cooked container is `Prism.Streaming.Pack` (`std/prism` `src/assets/pack/`), not
  a Prism type: it depends only on core (files, Zstandard, xxHash64), it is the storage
  counterpart of `ISource`, and any consumer that derives data from sources (audio, GUI
  thumbnails) can cook into it; section kinds are `u32` tags the
  producer defines, and Prism names its own (`CookedSection`: texture, mesh buffers,
  environment, BRDF table, in `src/renderer/cook/cooked.swg`). Format 1: a 64-byte header (magic
  `SWAGPACK`, version, index size, producer, key, table counts, xxHash64 of the index), then the
  section table sorted by kind, the resource table (name, opaque descriptor bytes, parts as
  ranges, chunk span, size), the parts, the chunk table (file offset, stored size, output size,
  codec, xxHash64 of the stored bytes) and the strings; then the chunks, each at most 64 KiB of
  output on a 4 KiB boundary, Zstandard where it is smaller and stored otherwise. A part that
  does not fit the open chunk starts a new one, so a level is never split across more chunks
  than its size needs. `Streaming.Codec` gains `GDeflate`, `Kraken` and `BcPack` as reserved
  values; the loader fails a read in a codec neither it nor its source decompresses.
  `Pack.Writer` builds a pack in memory and saves it through a temporary file and a rename;
  `Pack.Index` checks the version (a newer one is `UnsupportedFormatError`), every table bound
  and the index hash; `Streaming.Pack.Source` is an `ISource` over another source (normally a
  `FileSource`): each read becomes one inner read of the chunks it spans, and its completion
  checks each chunk's hash and decompresses chunk by chunk into the destination, partial chunks
  through a scratch buffer; `readResource` reads a whole resource synchronously for caches.
  The producer identity of Prism's packs hashes the layout version and the compiler build
  (`cookedProducer`); the key is the caller's. The environment cache now writes one pack per
  bake (environment or BRDF section, same key, same `.prismibl` names, same `EnvironmentCache`
  contract); an old `PRISMIBL` file, a damaged chunk, a cut file, another version or another
  producer is a miss, and the next bake rewrites the file once. `std/pixel` gained a BC7 encoder
  (`TextureBlocks.encodeBc7`, mode 6 with a principal-axis fit refined by least squares,
  p-bits forced for opaque and transparent blocks so alpha stays exact, rows in parallel;
  `CompressedTextureSource.encode`): a 67x33 gradient within 36 dB. PNG and JPEG streamed by a
  renderer with a cache directory are cooked once (`src/renderer/cook/texturecook.swg`):
  the whole file is decoded on a loader worker, its chain built by 2x2 boxes (in linear light
  for images only read as color), encoded to BC7 where the device samples it and RGBA8
  otherwise, written smallest level first as one texture resource of a pack
  `texture-<key>.swagpack` whose descriptor gives format and size, and uploaded whole that
  first time. The key hashes the path, the byte range, the file size and modification time
  (`ImageFile.modified`, which the glTF importer fills), the format and the filtering. Later
  runs read the first 4 KiB of the pack, check producer, key, descriptor and part sizes, and
  hand a `LevelIndex` to the same path as KTX2 (tail, then each finer level, under stage 2's
  priorities, budget and eviction); a missing or unusable pack cooks again, and a pack whose
  levels fail to read is deleted and cooked again. Fixes found on the way: compressed Vulkan
  textures are now created as copy sources (and block formats are reported only when
  `TRANSFER_SRC` is supported), since a streamed BC7 texture copies its resident levels into
  the next allocation; the thread backend of `FileSource` kept one completion queue per lane,
  so two owners posting before a drain sent the first's reads to the second's queue; and the
  runtime's `helpUntil` before the pool started computed an underflowed home list (a devmode
  panic). Tests: `assets` `functional/pack/pack.swg` (round trip through the loader, chunk
  layout and reads across chunk boundaries, damaged chunk, cut pack, damaged index, newer
  version, short prefix, not a pack, file save and replace, reserved codec) and the two-queue
  `FileSource` test on both backends; `pixel` `image.blocks.bc7encode.swg`; `prism`
  `functional/environmentcache.swg` (warm path, old file rewritten once, misses) and the
  environment cache integration tests; a Vulkan test (`integration/streaming.swg`) cooks a
  300x200 PNG once, checks the pack, streams it by level in a second renderer (three changes)
  to the same final frame as the cold one and as the cooked blocks uploaded at once, and cooks
  a damaged pack again, with no validation message.
- Measured (stage 4, prismbench `-load Streamed`, FlightHelmet glTF with its 15 PNG textures,
  640x480 on lavapipe, 4 shared cores, environment cache warm, three runs each): cold (no
  texture packs) first frame 0.89 to 1.05 s, data ready 8.8 to 9.8 s and full detail 9.4 to
  11.5 s (12 to 14 frames), the cost being the BC7 encode of 15 images, 12 of them 2048x2048
  (earlier runs at a higher load: 12.9 to 13.7 s data ready); the packs take 47.3 MB against
  45.2 MB of PNG. Warm: first frame 0.99 to 1.06 s, every level read and decompressed by then
  (71.4 MB of levels), the visible levels at 1.01 to 1.09 s and full detail at frame 2, 1.68 to
  1.80 s, the same with an unlimited upload budget; decoding the PNG at import (`Decoded`)
  gives its single frame at 1.24 s. The warm frame equals the cold one pixel for pixel and is
  within 52.5 dB PSNR of the `Decoded` frame (BC7 against RGBA8).
- Stage 4 follow-up (done): the Pixel BC7 encoder (`textureblocks.bc7.swg`) fits mode 6 first and
  keeps it when its squared error is within 128 per block; otherwise an opaque block also tries
  modes 3 and 1 (two subsets, 4 and 8 steps) and a block with alpha modes 5 (separate alpha, best
  rotation) and 7 (two subsets with alpha), keeping the smallest error. The partition is chosen
  without fitting all 64: the texels split in two clusters along the principal axis (two k-means
  moves), the 8 partitions nearest that split are ranked by the residual variance of their subsets
  around their own axes, and the best is fitted. Fits are generic over channels and index bits
  (unrolled), indices are found exactly for 2 and 3 bits, endpoints refined twice by least squares,
  and the anchor bits fixed by mirroring. Blocks are encoded in runs of 64 on the pool. Measured on
  the 15 FlightHelmet PNGs, level zero, 4 shared cores, mode 6 only against the new encoder: RGB
  PSNR mean 44.7 to 47.3 dB (each image 0.2 to 4.6 dB better but the flat lens normal map, above 99
  dB both ways; normals 34.8 to 38.4, 37.9 to 42.2, 43.8 to 47.2; occlusion-roughness-metal 41.3 to
  45.8; the lens base colour alpha 46.0 to 48.4 dB), encode wall time 2.8 to 3.9 s and CPU time 4.9
  to 10.0 s for all 15 (one 2048x2048 image 0.14 to 0.89 s, the noisy leather normal map the
  slowest). Earlier stage timing showed the encode is not where a cold cook spends its seconds
  (about 0.17 s of encode per 2048x2048 image before): the frames on lavapipe are.
  `Streaming.Pack.Source` no longer checks or decompresses on the I/O completion thread: its
  completion copies the stored chunks out of its staging block into the read (`Read.stored`,
  `Read.chunks`, public `ReadChunk`; a block handed over instead would have to outlive the source,
  which a renderer drops while its loader may still hold the read) and the loader runs
  `Read.unpackChunks` (hash, then None copy or Zstandard into the destination, partial chunks
  through scratch) on its decode worker before the decode; staging charges the stored bytes until
  then, and `readResource` unpacks after its wait. Tests: `assets` `functional/pack/pack.swg` (a
  read submitted to a `Pack.Source` holds its chunks unwritten until `unpackChunks`, which matches
  the levels and fails a damaged chunk); `pixel` `image.blocks.bc7encode.swg` (two-gradient opaque
  blocks choose mode 1 or 3, crossed colour and alpha ramps choose 5 or 7, each above 40 dB).
- Stage 4 remaining: qualify role-specific encoders on more scenes. Sponza's opaque color
  textures have a wide spread in BC1 error. The cooker accepts BC1 only when every mip meets
  its RGB error limit. Benchmark first-load cost on detailed color corpora, where the trial
  still costs time if most candidates fall back to BC7. Packed occlusion, roughness and metal
  stay BC7 because the channels need independent detail. BC4 is selected for images every
  material reads through the red channel.
- Stage 4 normal maps: Prism cooks normal-only images to BC5 XY and a BC4 Z plane on devices
  that sample both. It filters the original XYZ before packing and samples both planes with the
  same mip bias. The raster shader recovers the length of the filtered mean for specular
  antialiasing. On Sponza the pair cut cold full-detail time from 8.04 s to 5.79 s and
  improved PSNR against uncompressed normals in both views. The extra plane added 13.33 MiB
  of resident texture payload. Evaluate normal residency on scenes with tight texture budgets. Pre-encoded KTX2 can stream BC,
  ASTC or ETC2, or transcode Basis Universal. Direct PNG and JPEG cooking on ASTC and ETC2
  devices still falls back to RGBA8.
- Stage 4 GPU option: the opt-in Vulkan mode 6 base-level cooker reads its blocks back on a
  loader worker and falls back to CPU encoding. An isolated Sponza prototype encoded all 704
  mips with one queue submission per texture and matched separate dispatches byte for byte.
  Lavapipe measured 5.27 s for that batch and 5.35 s for separate submissions. Color PSNR
  at mips 4 to 10 fell from 40.76 dB with CPU BC7 to 34.44 dB with mode 6. Compare on physical
  hardware with separate cold cook caches, including first usable mip, full detail and frame
  times. Improve or qualify the fit on noisy maps and cutout alpha before enabling mode 6
  on coarse mips. The uncooked RGBA8 upload builds mips on the GPU.
- Stage 4b (done): the three cookers run on the assets cook cache (std.assets.001). Textures
  (`prism-texture`), mesh levels (`prism-mesh`) and environments and the BRDF table
  (`prism-environment`, `prism-brdf`) are results of `Prism.Cook.Cache`, keyed by the MD5 of the
  content of their sources (the image file, the byte ranges of a primitive, the panorama's
  pixels), their parameters and the compiler build, never by path or time; packs of the earlier
  names and producers are not found. An image or primitive starts with a lookup through its
  loader (`Cache.requestLookup`): known sources are keyed from the source index, others hashed
  on the loader workers, then the key is found in the tiers or cooked; a damaged pack is removed
  and cooked again. `Prism.CookOptions` (`RendererOptions.cook`) replaces `cacheDirectory` and
  `diskCache`: `enabled`, `directory` (default `cache` under Prism's cache root, none in tests),
  `shared` with `sharedAccess` and `copyShared`, `localBudget` (4 GiB, LRU),
  `sharedTimeout`, `racyWindow`, `onDemand` (cook what no tier holds, or stream the source
  as it is), and `textures`, `meshes`, `environments`. `Renderer.cookStats` reports the cache;
  `prismbench` takes `-cache-directory`, `-shared-cache` and `-cook-on-demand` and prints the
  hits, misses and bytes hashed. The BC7 agent's alternative (stream a key-matching pack first,
  verify the source afterwards at low priority) was weighed: with the source index a warm start
  hashes nothing, so the content check costs about 2 us a file and needs no later recook; a cold
  start hashes each source once at about 600 MB/s before its lookup.
- Measured (stage 4b, prismbench `-load Streamed` 640x480 on lavapipe, 4 shared cores, one run
  each): FlightHelmet glTF, cold (empty local tier) first frame 1.20 s, data ready 7.75 s, full
  detail 8.38 s, 45.1 MB of PNG hashed, 17 results published (48 MB); warm local first frame
  0.56 s, full detail 2.55 s, nothing hashed, 17 local hits; shared only (a second machine's
  empty local tier, a shared directory a first machine published to) first frame 0.55 s, full
  detail 2.24 s, 17 shared hits copied local, the sources hashed once into its own index.
  Sponza with `-defer-meshes`: cold first frame 0.43 s, meshes ready 16.8 s, full detail 17.4 s,
  174 results (87 MB), 248 source ranges hashed (53.4 MB); warm first frame 0.10 s, meshes ready
  1.09 s, full detail 1.33 s; shared only first frame 0.08 s, meshes ready 1.05 s, full detail
  1.61 s, 170 shared hits.
- Stage 4b shaders (done): shader compilation is a cooker of the assets cook cache (std.assets.001
  states the key and the toolchain lists). `Shader.Cache` cooks each stage as a `shader` asset
  with its `#include` files as discovered `shader-include` assets, through a `Cook.Graph` that
  runs on the calling thread (`GraphOptions.concurrent` off). `VulkanDeviceOptions` replaces
  `shaderDirectory` and `shaderSources` with three tiers: the local one under `cacheDirectory`
  (`shaders`), the baked set (`bakedShaders`, else `SWAG_PRISM_SHADERS`, else `prism-shaders`
  beside the executable, read-only) and an optional shared one (`sharedShaders`);
  `compileShaders` still turns shaderc off. `PipelineDesc.fallback` names stages drawn while
  those of `shaders` cook: when no tier holds the stages and a tier holds the fallback's, the
  device builds the pipeline from the fallback at once, queues the real stages on its cook
  thread (an `Executor` of its own, so the cook never runs on the frame), which compiles them
  and builds the pipeline with the format variants the handle gained meanwhile (it reads only
  state the device never changes after opening), and the next `submit` swaps it in under the
  same handle; a variant drawn after the cook started sends it back for that variant first.
  Destroying the pipeline cancels its cook; closing the device waits for them. Without shaderc
  the fallback stays. `shaderFallbacks` (on `VulkanDeviceOptions`, `DeviceOptions` and
  `View.open`) off compiles at once instead: a frame read back must be exact, so the tests'
  devices and views, and the benchmark's scored frames, turn it off. With it on, a test drew a
  probe-lit floor with the neutral permutation of an earlier test from the shared local tier. The renderer gives each material permutation the neutral permutation of
  its pass as fallback (`ShaderKey.fallback`: pass, alpha mode, deformation, flat normals and
  coverage, without textures, features, vertex colors, extra coordinate sets or probes).
  `VulkanDeviceStats` counts `shaderCompiles`, `shadersFound`, `blockingCompiles` (compiled
  while the creating thread waited), `fallbackPipelines`, `pendingPipelines`,
  `swappedPipelines` and `failedCooks`; `VulkanDevice.waitForShaderCooks` is for tools and
  tests.
- Decision (baked set): it is not committed. SPIR-V packs are build output, and the set must
  match the renderer's shader text byte for byte, so a committed copy would go stale with any
  change to a shader and miss silently. `tools/std/prism/shaders/bake-shaders.swgs` produces it at packaging time
  from the code itself: it opens a device on an empty local tier, creates the renderer, its
  neutral permutations (`Renderer.bakeFallbacks`, every pass, alpha mode, deformation, flat
  normal and coverage combination) and an empty frame at one and four samples, then draws the
  glTF scenes of an optional directory; its output is that local tier, with the toolchain list
  that lets a build without shaderc key its lookups. Without scenes it holds about 120 shaders,
  3 MB, baked in 7 s on lavapipe. Sync is kept by a test rather than by review: `shaders.swg`
  bakes the set in the test itself and requires that a device without a compiler draw a textured
  material from it with zero compiles, so a renderer change that leaves a pass outside the bake
  fails there. A stale shipped set degrades instead of breaking: lookups miss, and a build with
  shaderc compiles, one without fails the pipeline with the reason.
- Measured (stage 4b shaders, prismbench `-load Decoded` 640x480 on lavapipe, 4 shared cores,
  median of three; the renderer's own cook cache warm; the first frame excludes the upload):
  | Scene | Run | Device and renderer | First frame | Compiles (blocking) | Fallback, swapped |
  | --- | --- | --- | --- | --- | --- |
  | FlightHelmet | cold, empty tiers | 236 ms | 867 ms | 24 (24) | 0 |
  | FlightHelmet | warm local tier | 123 ms | 924 ms | 0 | 0 |
  | FlightHelmet | baked set, no shaderc | 46 ms | 900 ms | 0 | 4, 0 |
  | FlightHelmet | baked set, shaderc | 120 ms | 802 ms | 8 (0) | 4, 4 after 483 ms |
  | Sponza | cold, empty tiers | 255 ms | 1002 ms | 24 (24) | 0 |
  | Sponza | warm local tier | 124 ms | 1073 ms | 0 | 0 |
  | Sponza | baked set, no shaderc | 48 ms | 1001 ms | 0 | 4, 0 |
  | Sponza | baked set, shaderc | 124 ms | 1072 ms | 8 (0) | 4, 4 after 718 ms |
  shaderc compiles a Prism stage in about 4 ms, so on lavapipe the compiles move the device and
  renderer creation by about 110 ms and the first frame by less than its noise: the frame is
  lavapipe's pipeline creation and the texture work. Loading the shaderc library costs about
  75 ms of the device opening even when nothing compiles (warm against no shaderc). Each scene
  draws 4 material permutations: cold, they compile on the frame; with the baked set, none
  does, they draw neutral (untextured) for 0.5 to 0.7 s, then swap.
- Stage 4b remaining: a scene cooked ahead of time by a tool through `Cook.Graph`; a cold start
  could stream the source while hashing it instead of hashing before the lookup; load shaderc
  only at the first compile, which would take its 75 ms out of a warm start; the pipeline cook
  layer (`VkPipelineCache` by device identity, design in std.assets.001); compute pipelines and
  the renderer's fixed passes have no fallback, so a cold start without the baked set still
  compiles them where they are created.
- Stage 6 (Linux done): `Streaming.FileSource` takes `FileSourceOptions` (`backend`
  `Automatic`, `Threads` or `Ring`, `threads`, `queueDepth`) and answers `backend()`. On Linux it
  creates an `io_uring` ring of its own (raw `io_uring_setup`/`io_uring_enter`, both queues in one
  mapping, bindings in `std/linux` `linux.io_uring.swg` and `sys.eventfd.swg`; kernel 5.6 and
  later, checked through the reported features) driven by one I/O thread
  (`src/streaming/filesource.linux.swg`): `submit` only queues the batch and writes an eventfd
  whose read stays armed in the ring, so the thread sleeps in `io_uring_enter` whether it waits
  for reads or for work; it opens the files (64 kept open, never one with a read in the ring),
  keeps at most `queueDepth - 1` reads in flight, continues short reads and splits ranges above
  1 GiB, fails a range that passes the end of its file, and pushes each pass of completions as
  one batch per queue. `Automatic` falls back to the threads where the kernel or a seccomp policy
  refuses the ring (and at compile time); `Ring` then fails every read with the reason.
  `CompletionQueue.take` is public, for owners other than the loader. The `ISource` contract is
  unchanged. Tests (`assets` `functional/streaming/filesource.swg`, and the loader's file test)
  run on both backends where the ring exists: ranges ending at and past the end of the file, a
  range read in 7-byte operations, 3 000 reads of 4 to 64 KiB in one batch through a 32-entry
  ring, 100 files read twice through an 8-entry ring, destroying the source with 500 reads in
  flight, releasing half of 400 requests while they are read, and a refused ring.
- Measured (stage 6, `FileSource` alone, four 32 MiB files, random aligned ranges, one batch,
  best of 7; Linux 6.18 in a VM with a virtio disk, 4 shared cores at load 8 to 12; threads with
  2 and 4 I/O threads against the ring). Cold cache (`POSIX_FADV_DONTNEED` before each batch):
  8192 reads of 4 KiB take 28 to 42 ms on the ring against 98 to 497 ms on threads (3.1 to
  3.5 us of process CPU per read against 8.4 to 14.6), 16 KiB 65 to 71 ms against 149 to
  585 ms (6.2 to 6.5 us against 10.3 to 15.2), 2048 reads of 64 KiB 46 to 48 ms against 64 to
  576 ms (19 to 20 us against 26 to 36), 512 of 256 KiB 38 to 59 ms against 124 to 499 ms (67
  to 75 us against 87 to 110). One read per `submit` (a loader starting reads one at a time)
  keeps the gap: 4 KiB cold 26 ms against 132 to 212 ms. Warm cache, the copy dominates: 4 KiB
  costs 0.59 us of CPU per read on the ring against 0.91 to 1.10 us, larger reads the same CPU,
  but the ring copies cached data on its one thread, so 16 to 256 KiB batches take 1.1 to 1.5
  times the wall time of 2 to 4 threads (about 4 to 5.5 GB/s against 4.4 to 8.6). Forcing
  worker threads for reads of 64 KiB and more (`IOSQE_ASYNC`) recovered the warm wall time
  (256 KiB in 10 ms against 11 to 12) but cost cold CPU and latency (64 KiB cold 70 ms, 27 us
  per read), so it is not used. FlightHelmet KTX2 streamed (`-load Streamed`, 640x480,
  lavapipe, at load 8 to 12, 16 runs of each, 5 of them cold): no difference above the noise, first
  frame 0.67 to 1.58 s on the ring against 0.63 to 1.19 s on threads, full detail 2.0 to 4.9 s
  (one run 8.1 s) against 2.2 to 7.0 s; the scene reads 31.6 MB in about 45 reads, and decode
  and lavapipe frames dominate.
- Stage 6 staging (done): the loader's reads land in a `StagingArena`
  (`std/prism` `src/assets/streaming/staging.swg`): page-aligned blocks in size classes (whole pages up to
  16 KiB, then four classes per doubling, so at most a quarter is wasted), kept on a free list per
  class once used, and trimmed largest first so that free blocks never exceed the budget left
  beside the bytes held; `LoaderStats.stagingCapacity` reports them. Sources receive the whole
  block (a `Read.destination` may now be larger than its bytes). A range with nothing to decode or
  inflate is ready as it lands and is delivered from its block, without a task on the pool; a
  Zstandard range inflates into a block. `Pack.Source` reads its chunk spans into an arena of its
  own, kept up to the most bytes it had in flight. `FileSourceOptions.direct` makes the Linux ring
  read a range that starts on a 4 KiB boundary into memory aligned the same way (pack chunks and
  loader blocks qualify) through a second descriptor switched to `O_DIRECT`, rounded up to whole
  blocks; an unaligned range, a read cut short off a block boundary, and a file system that
  refuses direct reads go through the page cache. The loader's overshoot for dependency chains
  (a request linked by a dependency starting beyond the budget when nothing is in flight) fired
  whatever held the budget, so an owner holding delivered data made the loader read one more range
  each time it went idle (full-resolution Sponza held 385 MB of staging against 256 MiB): it now
  starts only if it fits beside the data not held for a pending dependent. Tests: size classes,
  block reuse and trimming, reads landing in the same block, free blocks bounded by the budget,
  the overshoot held back by owner data, direct reads of aligned, end-of-file, unaligned and
  failing ranges on both backends, a pack read through a direct source.
- Measured (stage 6 staging, the loader with 64 reads in flight and a 64 MiB budget over four
  32 MiB files, random aligned ranges, requests released as delivered, one loader kept across
  7 timed batches; same VM at load 5 to 8, before and after alternately, ranges per read over
  both backends). Warm, no decode: 4 KiB 5.2 to 31 us of CPU per read before, 1.7 to 2.6 after;
  64 KiB 20 to 41 against 8.5 to 11; 256 KiB 89 to 153 against 28 to 36 (the source alone takes
  37), 36 to 62 ms against 9 to 18 ms for 512 reads; 1 MiB 367 to 485 against 116 to 151. Page
  faults per read fall from 9 to 24 (256 KiB) and 99 (1 MiB) to about one or none, and context
  switches per read from up to 3.9 to none. With a decode that touches each page: 256 KiB 68 to 89
  against 36 to 50, 1 MiB 418 to 454 against 139 to 212. Direct reads on the ring, cold
  (`POSIX_FADV_DONTNEED` before each batch): CPU per read 4.4 against 2.5 us (4 KiB), 19 against
  6.3 (64 KiB), 60 against 14 (256 KiB), 288 against 63 (1 MiB), wall 25 against 17 ms for 4096
  reads of 4 KiB but 48 against 69 (64 KiB), 37 against 51 (256 KiB) and 38 against 82 ms
  (1 MiB) on this virtio disk; warm they read the device every time (2.3 to 9 times the wall time).
  FlightHelmet KTX2 streamed, 6 runs of each warm and cold at load 6 to 8: no difference above
  the noise (first frame 0.65 to 1.13 s against 0.67 to 1.18 s, full detail 2.5 to 5.0 s against
  2.6 to 6.1 s); decode and lavapipe frames dominate. Sponza with its images as RGBA8 KTX2 at full
  resolution (69 images, 363 MB of files, which no longer count against the import limit, see
  Next) streams from inside the atrium through a 24-frame turn: unlimited, 380 MB resident and
  385 MB read with at most 268.4 MB of staging (256 MiB budget); under 64 MiB, at most 67.02 MB
  resident (budget 67.11 MB), 11 levels evicted, 126 MB read, full detail at frame 5; under
  24 MiB, at most 25.08 MB, 42 MB read, full detail at frame 4.
- Stage 6 remaining: batched OS reads on every platform, in `Prism.Streaming`, are
  std.assets.002.
- Stage 7 (done): generated levels of detail and mesh priorities from the frame.
  `Scene.MeshSimplifier` (`src/scene/geometry/simplifier.swg`) reduces an indexed mesh by quadric edge
  collapse, meshopt-style: area-weighted plane quadrics per position, candidates sorted by error,
  passes of independent collapses (no shared triangle) cheapest first, a collapse refused when it
  turns a triangle over or breaks the link condition, so a closed oriented surface stays closed
  and oriented. Borders and edges of more than two triangles are locked; a position held by two
  vertices (an attribute seam) moves only along its seam, both vertices at once, each onto the
  vertex of its own side, and a position held by more is locked. It reports the largest error
  it accepted, and stops at a target index count or an error bound. `MeshCook`
  (`src/renderer/cook/meshcook.swg`) cooks each deferred primitive into its own `Prism.Streaming` pack
  (`mesh-<key>.swagpack` in the cache directory, keyed by the primitive's recipe, ranges and the
  size and time of its files, section `MeshBuffers`): level 0 as imported, then up to seven
  coarser levels that halve the triangles under an error of at most half the box radius, each
  kept only below 85% of the previous one and above 16 triangles; a descriptor gives each level's
  bytes, index count and error, and the parts are stored coarsest first. `MeshStreaming` reads
  the descriptor, then the levels coarsest first, a finer level waiting until the next coarser
  one is resident; a pack that fails to read is deleted and cooked again, and a primitive that
  cannot be cooked streams whole as before. Each level is its own vertex, extra and index
  buffers. The streaming-demand job, now before the draw sort, measures every draw of a streamed
  primitive in the camera's kept list (screen scale of a unit of object space at its box's
  nearest point, coverage of its box) and the sort draws the coarsest resident level whose error
  times that scale stays within `setMeshLevelError` pixels (one by default), so the finest level
  the screen asks for when it is resident and the best resident one otherwise; shadows draw the
  same level. Coverage sets each primitive's priority, and each level's priority follows how
  much the screen wants it; unseen primitives fall behind and paused ones last. `MSFT_lod` is not
  mapped: no corpus scene uses it. Headless tests check the simplifier (a closed icosphere
  halved five times keeps Euler characteristic 2, orientation and its deviation within twice
  the reported error, deterministically; a flat grid with a seam collapses with no error, its
  border kept and its seam coarsened on both sides alike) and the cook and stream (levels
  coarsest first, cooked once and read warm, the far view holding fewer levels, priorities of
  seen against unseen primitives); a Vulkan test on lavapipe streams cold and warm, holds fewer
  levels from afar, and at a level error of zero draws the synchronous upload pixel for pixel,
  with no validation message.
- Measured (stage 7, prismbench `-load Streamed -defer-meshes true`, 640x360 on lavapipe, 4
  shared cores at a load of about 5, one run each, so within roughly 30%; textures cooked;
  `-far-factor` moves the camera that many times farther; GPU memory is the resident level
  buffers): Sponza (103 primitives, 395 levels): first frame 0.11 to 0.14 s warm (0.81 s before
  levels), meshes resident 0.79 to 0.92 s (0.86 s), full detail 1.43 to 1.70 s (1.55 s); mesh
  cook 1.1 s extra in the cold run. Triangles drawn per frame 222,097 at level error zero (every
  level 0), 70,753 to 76,671 at the default view, 42,249 at four times the distance and 39,927
  at sixteen; resident geometry 21.7 MB at level error zero (24.8 MB every level), 7.4 to 8.0 MB
  at the default view, 3.5 MB and 3.1 MB from afar; read 8.5 MB warm (10.2 MB before levels).
  Before seams could move, Sponza's coarsest levels stayed at 93,311 triangles from afar.
  ABeautifulGame GLB (15 primitives, 89 levels): first frame 2.26 to 2.44 s warm (2.35 s
  before), meshes 2.74 to 2.93 s (2.61 s), full 3.13 to 3.31 s (3.31 s); cold 2.53 s first, 6.29
  s meshes, so about 3.4 s of cook. Triangles drawn 1,499,072 at level error zero, 145,166 at
  the default view, 114,466 at four times and 87,774 at sixteen; resident geometry 62.5 MB at
  level error zero and every level, 14.1 MB at the default view, 11.0 MB and 7.4 MB from afar;
  read 14.1 MB warm (24.0 MB before).
- Stage 8 (done): crossfades between levels, a mesh memory budget, and shadow casters with their
  own levels. Crossfade: a draw whose level changes draws both levels for
  `setMeshLevelFade(duration, unit)` (a quarter of a second by default, or a count of frames) in
  the same pass, through complementary masks of an 8x8 Bayer dither of the screen position:
  the push constant `ForwardConstants.levelFade` holds the incoming share (positive for the
  incoming draw, negated for the outgoing one, zero outside a fade), and `forward.frag`
  discards against the rank of its pixel. The dither depends on the screen pixel alone, so it is
  stable from frame to frame, and the two masks cover every pixel exactly once, so the depth
  prepass (where the clip runs too, under the same key) and the `EQUAL` shading pass agree and
  temporal anti-aliasing integrates the dither into a blend. One shader-key bit
  (`ShaderKey.LevelFadeBit`, only on primitives with levels, cleared for shadow pipelines) adds
  `LEVEL_FADE`, and the neutral fallback permutations keep it (`bakeFallbacks` bakes both): no
  other permutation, no descriptor and no state change; the incoming draw is
  appended after the compaction of the camera's list and sorted with it, so the parallel
  recording and split passes need nothing new. `LevelFades` (`src/renderer/visibility/levelfade.swg`) keeps
  the level each draw shows, per instance and primitive, starts, reverses or continues a fade,
  forgets the draws a frame no longer draws, and switches at once when the level it showed was
  released. Hysteresis (`setMeshLevelHysteresis`, 0.25 by default): a finer level is taken at
  once, a coarser one only when its error covers at most three quarters of the allowed pixels,
  so a camera at a boundary does not alternate. Budget: `setMeshMemoryBudget` (512 MiB by
  default), separate from the image budget of stage 2: the two have different measures of need
  (screen error against texel density), one budget would let a texture-heavy view evict
  geometry the silhouette needs, and an engine keeps them apart the same way (a texture pool
  and a geometry streaming pool). The plan follows stage 2: the bytes of the primitives drawn
  whole and of every coarsest level are fixed (never evicted, so the floor of the budget is
  their sum); the finer levels of every primitive are taken in order of need (the error of the
  next coarser level against what the screen and the shadows allow, on a log scale, resident
  levels with a bonus of one), each primitive's levels contiguous, until the budget is spent.
  A seen primitive releases the levels finer than both what it drew and what it wants
  (`released`); over budget, the least needed finest level goes first (`evicted`), unseen
  primitives keeping theirs until the bytes are needed; a level dropped is read again from its
  pack when the plan takes it back (the pack is reopened at its descriptor). Cooked deliveries
  write the coarsest level and the finer ones only while the plan wants them.
  `meshStreamingStats` reports `shadowTriangles`, `fading`, `evicted`, `released` and
  `memoryBudget`.
- Decision (geometry of shadows): each shadow view chooses a caster's level from its own
  projection, the size of its texels at the point of the caster's box nearest the light, with
  the camera's rule (`setMeshShadowLevelError`, one texel by default) and no camera input, so a
  caster's level changes only when its cascade or the light changes; the choice is the coarsest
  resident level within the error, without hysteresis state (an orthographic cascade's texel
  size does not move with the camera, so there is nothing to oscillate). Shadows switch levels
  without a crossfade: a dithered caster in a depth map gives a dithered shadow that filtering
  turns into a partial shadow for the length of the fade, and doubles the shadow draws, for a
  change that happens only when a cascade or the light moves. The mismatch between a coarse
  caster and the finer receiver is handled by moving the caster away from the light by its
  level's error times the instance's largest scale (`ForwardConstants.casterOffset`, applied in
  `forward.vert` for the shadow pass along the view's depth axis), not by a global bias: a level
  of error `e` lies within `e` of the surface, so the offset removes the self-shadowing and costs
  no light leak on full-detail casters, whose error is zero. The levels shadows ask for stream
  with the camera's (the need is the larger of the two).
- Decision (geometry of global illumination): the traced scene uses a fixed proxy level per
  streamed primitive, the coarsest whose error stays below a fraction of the spacing of the finest
  probe cascade (`GlobalIlluminationSettings.proxyError`, half by default, as
  `ProbeOcclusionReach`), always resident and counted as a fixed cost of the mesh budget. Probes
  integrate over their spacing, so finer geometry changes nothing they can resolve, and a fixed
  level keeps the traced scene and the probes' history stable (no flicker from camera-driven
  levels). Traced reflections keep the same proxy: a second, camera-driven traced level would
  rebuild the hierarchy whenever the camera moves; mirror-like surfaces keep the screen-space
  reflection, which sees the drawn level, and a finer reflection level is a later option for the
  hardware path, whose instance rebuilds are cheap.
- Done (stage 9, the GI proxy): `startMeshStreaming` gives each streamed primitive, when the
  traced scene is built at upload (probes, traced reflections, emissive lights or the path
  tracer), a bound of `proxyError` times the finest spacing divided by the largest scale its mesh
  is placed at;
  `proxyLevelOf` takes the coarsest cooked level under it when the pack's index arrives. The
  proxy and every coarser level are fixed costs of the plan (`proxyBytes`), never evicted, and
  load at the coarse priority less one, right after the coarsest levels. A proxy written to the
  GPU is staged in `RayScene` with its CPU copy; `RayScene.update` adds the staged proxies in
  one batch (65,536 triangles, eight frames, or at once when no other proxy is on its way),
  appending their hierarchies and writing only the appended tails (`ElementArray.writeGrowing`),
  removes primitives whose levels were released, and compacts the arrays once departed
  triangles equal live ones. Each update bumps `revision`, which the probes take as a lighting
  edit. On a device with ray queries the bottom levels of
  the entered proxies are built with the next scene structures (`RayTracingScene.enter`), the
  others never rebuilt. Each instance carries its proxy's error times its largest scale: probes
  lengthen their visibility distances by it (`probeRayOffset`, a second texel per ray), and a
  traced reflection skips hits on faces nearly parallel to its surface within that distance
  along its normal (`traceGuard` in `raytrace.glsl`, on both traversals). Nothing runs without a
  traced scene: no bound, no proxy, no staging. `meshStreamingStats` reports `proxies`,
  `stagedProxies`, `proxyBytes`, `tracedTriangles`, `tracedBytes`, `tracedUpdates` and
  `tracedUpdateTime`; prismbench `-gi-proxy-error` sets the fraction and its loading line adds
  them with `proxies_traced_us`.
- Measured (stage 9, prismbench `-load Streamed -defer-meshes true -gi true`, Sponza, 640x360 on
  lavapipe, warm cook cache, two runs each): with the default proxy the traced scene holds
  42,078 triangles in 4.36 MB (hierarchies, vertices and triangles) against 262,268 in 18.5 MB
  with a proxy error of 1e-6 (every finest level); the proxies' fixed cost above the coarsest
  levels is 0.36 MB against 21.7 MB, and the resident geometry 8.0 MB against 24.8 MB. Every
  primitive is traced 1.3 to 1.7 s after the start (one update of 26 to 27 ms of CPU) against
  3.0 to 3.7 s (three updates, 169 to 236 ms in all); full detail is reached at 1.9 to 2.5 s
  against 3.4 to 4.1 s. Over 30 orbit frames the probe trace pass takes a median of 16.0 ms
  against 16.7 ms (the ray budget, not the hierarchy, bounds it on lavapipe); the traced scene
  job a median of 0.06 ms in both, its p95 0.4 ms against 47 ms. Before the update that runs
  when the last proxy arrives, the eight-frame batch made the default proxies enter after full
  detail. Without global illumination the traced scene job takes 0.3 us and nothing is staged.
- Stage 9 tests: headless (`functional/renderer.tracedproxy.swg`) check the proxy level chosen
  from the bound, the fixed cost and priorities in the plan, the batching (two small proxies
  in one update after eight frames, a full batch at once, the last proxy at once, a replaced
  proxy, a withdrawn one, the compaction keeping live geometry), and end to end the proxies of
  cooked spheres placed at scale two, their instance errors, a traced scene unchanged while the
  camera orbits, and no proxy without global illumination. On lavapipe with no validation
  message (`integration/tracedproxy.swg`): a streamed Cornell room converges to the probe light
  of the imported room (floor 0.198 against 0.191, 193 traced triangles against 768, one
  update), and turning the camera moves the floor's light no more than the imported room's
  (range 0.017 in both); a rippled metal floor lit by probes and traced reflections through a
  proxy of error 0.56 darkens by 65 codes on average without the offset and by 8.7 with it,
  against its exact proxy.
- Stage 9 remaining: an emissive proxy emits its material's radiance evenly, the emissive map is
  not read on the CPU; proxies are captured only when the traced scene is built at upload, so a
  renderer that enables tracing later traces no streamed primitive until the
  next upload; the bound uses the largest scale of a mesh's placements and the spacing at upload
  (a scene whose probe volume changes keeps its proxies); the batch sizes are not tuned on a GPU;
  a finer reflection level for the hardware path, above.
- Measured (stage 8, prismbench `-load Streamed -defer-meshes true`, Sponza, 640x360 on lavapipe,
  4 shared cores at a load near 5, one run each, warm cook cache): orbit of 24 frames with the
  default budget held 8.09 MB at most (194 of 395 levels); under budgets of 6, 4 and 3 MiB it
  held 6.28, 4.18 and 3.15 MB at most (154, 112 and 103 levels; 66,852, 50,567 and 39,927
  triangles drawn against 75,294), the 3 MiB run at the floor of its coarsest levels
  (3,147,540 bytes, 1,812 over, as the plan keeps them). A level change of eight times the level
  error with the camera still: without a fade one frame changes a pixel by up to 87 codes and the
  mean of an 8x8 block by up to 18.1; with a fade of eight frames the pixels change by the same
  amount (each pixel switches once) but the block means by at most 6.9, 40 draws drawing twice at
  most; with the default quarter second (one to two frames at lavapipe speed) 14.5. Frames during
  a fade took a median of 242 ms against 187 ms still (lavapipe, within the noise of the shared
  cores), the cost being the doubled draws of the fading primitives. Released levels: 80 when
  the error was raised. Sun shadows (`-sun 0.3 1 0.2`): shadow casters 262,267 triangles at a
  shadow error of zero (24.8 MB resident, every level), 162,245 at one texel (16.1 MB, 329
  levels) and 66,757 at four (8.0 MB); shadow pass median 73.6, 62.7 and 11.4 ms; the frames at
  zero and one texel differ by more than 16 codes on 0.06 % of the pixels. Global illumination
  is not measured: the traced scene holds no streamed primitive. A proxy level would trace
  between 39,927 triangles (every coarsest level) and 75,294 (the default view's levels) against
  222,097 at full detail; at about 16 bytes of triangle, 26 of vertex and up to 64 of nodes per
  triangle that is 4 to 8 MB of hierarchy against about 23 MB.
- Stage 8 tests: headless (`functional/renderer.levelfade.swg`) check the hysteresis of the
  level choice, a fade's progress, reversal, eviction and forgetting, a duration of zero, and
  the plan: need order, eviction of the least needed finest level, release of unneeded fine
  levels, unseen primitives kept; `renderer.meshlevels.swg` holds fewer levels from afar and
  reads finer ones near. On lavapipe with no validation message (`integration/meshstreaming.swg`):
  the middle frame of a four-frame fade takes each pixel from one level or the other with both
  present, and the last equals the frame of the new level drawn alone; three spheres visited in
  turn under a budget of the coarsest levels plus a quarter keep the resident bytes within it on
  every frame, evict, and draw at the end the frame of an unlimited renderer; a sunlit wave
  field cast by its coarsest level darkens 5,466 of 16,384 pixels of the fine frame without the
  caster offset, and none with it.
- Stage 8 remaining: the loader cooks independent primitives in parallel. Profile a large
  single primitive before parallelizing candidate construction and scoring within a pass.
  The ordered collapses share topology and each level starts from its predecessor. The cook
  keeps every attribute of a vertex, so seams of normals on hard edges keep their vertices
  doubled at every level. Measure the frame costs of the fade on a GPU.
- Next, in stages that can proceed in parallel:
  2b. GPU mip feedback: the demand measured from boxes assumes the texture spans its primitive's
     coordinates evenly and that every uncovered draw shows its nearest point. A feedback buffer
     gives the level each texture was actually sampled at. Design: the forward and G-buffer
     shaders write, for a dithered subset of pixels (one in 8x8, rotating each frame), the
     texture-table index of each streamed slot they sample and the level `textureQueryLod` gives,
     as an `atomicMin` into a storage buffer indexed by streamed image (finest level wanted),
     cleared at the start of the frame and read back two frames later through the frame ring;
     the demand of an image is then the finer of the measured one and the sampled one, so the
     box measure keeps working for frames whose feedback is not back yet and on devices without
     storage writes from fragment shaders. Needs a streamed-image index in the material record
     (one per slot) and a readback ring; the plan and eviction above do not change. Also make
     the measure a part of the culling jobs once scenes reach thousands of streamed draws (it is
     one pass over the camera's kept draws now).
  3. Let GLB bytes given in memory defer geometry and images through a `MemorySource` with an
     explicit lifetime. `Scene.load` already reads GLB files by range when deferral is enabled.
  6. Batched OS I/O: the Windows I/O ring, fixed buffers, direct reads by default and platform
     sources (DirectStorage, Velocity, PS5), in std.assets.002.
  10. Extend mounted world packs with independently cooked geometry levels and texture tiles.
      The current packs stream deferred geometry and images from a self-contained GLB resource.
      Give the catalog independent resource identities so cook outputs can be shared across
      mounts. Supply a camera-route policy that queries a spatial index by the current and
      predicted position, using hysteresis at cell boundaries. Let a loaded cell place its
      instances in the render world through `RenderWorld.add` and `remove`, so a cell costs its
      own instances and reaches a view through its `Prism.WorldHandoff`, not a new extraction.
  11. Bound the work of individual uploads within the Vulkan memory ceiling. Stream bounded
      chunks through `UploadRing` on the transfer queue where available, including assets larger
      than one frame's upload budget. Measure p95 and p99 streaming CPU time, frame time, time
      to coarse visibility, peak memory and bytes read for cancelled requests along a sustained
      route with boundary crossings and teleports on a hardware GPU, with cold and warm caches.
  Import: image files that `deferImageFiles` leaves to the renderer no longer count against
  `ImportOptions.maxInputBytes`; the renderer's streaming budgets bound what they hold.
- Draco: deferred primitives decode on loader workers (stage 3); the synchronous import still
  decodes them one after another on the importing thread.
- Evidence: on Intel Arc, an eight-frame geometry fade in a warm streamed grid reduced the
  largest 8 × 8 mean channel change from 60.73 to 8.55 codes. The seven active frames cost
  about 0.45 ms at the median, compared with 0.25–0.27 ms during immediate replacement.
  [LOD measurement](../bench/render-benchmark/reports/intel-arc-pixel-cost.md#geometry-lod-fade)
- Evidence: on the same adapter with warm Crytek Sponza, a larger GI proxy batch cut the number
  of updates from four to two. The default had the shorter median proxy load time in the warm
  runs. [GPU measurements](../bench/render-benchmark/reports/intel-arc-ray-queries.md)
- Done when: every streaming-tier scene loads, the first frame of every showcase scene appears
  within a fixed time from its coarsest data whatever the scene size, and GPU memory stays within
  the configured budget while the camera moves through Sponza and traverses the cell route.
- Related: std.prism.006, std.prism.geometry.001, std.prism.validation.001

### std.prism.streaming.002 — Sample textures through virtual texturing

- Evidence: streaming loads whole mip levels by priority (std.prism.streaming.001); scenes with many large
  textures still hold texels the view never samples.
- Next: sparse textures or an indirection page table of 128 by 128 texel pages, filled from the
  pages a feedback pass records as sampled, with tile-based transcoding from the cooked pack and
  a fixed physical page cache.
- Done when: a scene whose textures exceed GPU memory several times renders without visible
  blur at the camera, within a fixed texture memory budget.
- Related: std.prism.streaming.001

### std.prism.streaming.003 — Take the rest of the streaming integration off the frame thread

- Evidence: opening the Bistro exterior streams 337 MB of mesh levels and 1.35 million proxy
  triangles into the traced scene. Vulkan reads prepared texture packs into mapped upload buffers.
  Geometry uploads count payload bytes and advance large meshes in pieces. Proxy workers convert
  snapshots of the source geometry. CPU array growth, compaction and these snapshots can still
  move a large amount of data on the frame thread.
- Texture preparation: Vulkan creates streamed images and views on a device executor. The render
  thread admits bounded batches of ready replacements. Retirement waits for the GPU timeline and
  sends native destruction back to the executor. Across three paced lavapipe runs of all 405
  prepared Bistro textures, the median peak of publication falls from 263.1 to 1.9 ms. The median
  peak of the entire streaming job falls from 266.6 to 20.6 ms. Texture planning and admission
  still exceed 5 ms on some frames. The full scene reached the benchmark timeout before its first
  frame on that host.
- Read submission: a paced Bistro texture frame spent 22.25 ms of stream preparation dispatching
  reads to sources. The Vulkan texture loader now submits selected batches on a worker and keeps
  cancelled packs alive through their outstanding reads. In paired lavapipe runs with two Swag
  workers and one llvmpipe worker, median peak submission falls from 7.93 to 1.26 ms and detail
  arrives in 2.80 s instead of 3.21 s. Some frames still spend over 5 ms in total streaming. The
  wider worker configuration has a higher median detail time in the paired runs.
- Frame boundary: visibility emits demand. Vulkan residency plans for images, meshes and pages
  run on a renderer scheduler outside the frame graph. The device admits ready changes between
  graphs, and admits streamed bottom levels by completed submission tickets. The admission clock
  stops between operations. Vulkan allocation, reclamation and scheduling can still exceed it.
- Loader contention: on the full Bistro, a geometry loader batch took 72.99 ms elapsed and
  0.052 ms of frame-thread CPU. Frame-boundary admission now skips busy loaders, and workers
  validate mesh pack indices and prepare their sources before the device takes the results.
- Transfer tickets: Vulkan records asset copies on a worker and submits ready batches with a
  timeline value separate from the frame's value. Prepared textures keep their mapped reads.
  Mesh levels, cluster pages and ray proxies commit after their upload tickets complete. In the
  full lavapipe Bistro run, the peak streaming phase falls from 24.60 to 16.60 ms and detail
  arrives in 107.22 s, compared with 170.61 s in the earlier run. Frame 32 spends 10.78 ms
  in preparation with zero time recorded in writes.
  A synchronous control compiled from the same source reached a 49.27 ms peak and had
  settled 291 of 405 textures at its last sample before the 250 s cutoff.
- Asset I/O uses one pool shared by the residency policies. Recorded Vulkan batches submit
  on the worker with their own timeline, independently of draw submission. Admission and
  publication still run between frame graphs. On the Arc at 1280×800 in High and 16 MiB per
  upload budget, completed runs without a long driver stall reached full detail in 14.2 to
  14.6 s with the new path, against 15.2 to 16.6 s before. A separate run of the new path exceeded
  the 120 s cutoff with one 116.8 s frame spent in the driver compiler (std.prism.021).
- The Scope viewer from the authored Bistro scooter camera exposed a later visual completion
  than the asset benchmark. At 20.8 s the scooter, awnings and foliage still used placeholders
  before the change. With view-driven mip requests and initial tails published before upgrades,
  those surfaces show their textures at the same time and render size. In a separate slow
  control run the synthetic acceleration warmup was still active at 52.9 s. While it was active,
  the software final gather, reflections and emissive passes pushed GPU frames up to 520 ms.
  Streamed-only scenes warm the top level and record their real bottom levels on the worker.
  The view uses probes and screen-space lighting while hardware tracing is pending.
- Overlapped frames can start CPU preparation with the published assets while the previous
  graph finishes. `Renderer.serviceStreaming` lets the render owner advance uploads between
  draw requests while simulation publishes through `WorldHandoff`. A native Vulkan integration
  test reaches full texture detail with completed transfer tickets before any draw.
- Two before-and-after Swag Scope Release comparisons used the Bistro scooter camera and
  the same viewport, with the run order reversed for the second pair. Relative to the last
  capture of the first control, the center of the image stayed within 15 RGB levels of mean
  error from 8.5 and 9.0 s with the new path, against 11.8 and 14.1 s before. The first image
  took longer in the new runs, and final lighting convergence and GPU frame time varied.
- Evidence: in four warm-cache Bistro openings, the last streamed file read and decode ended
  4.9–8.1 s before the opening streaming milestone. The device was still running the streaming
  pump and traced-scene update in its final service step. Identify what keeps `streamingNeedsService`
  true during that tail, and separate publication that changes the image from retirement.
- Evidence: `requestVisibleAssets` measures image and mesh demand on the device thread before
  the view starts. The residency scheduler consumes that demand at a later admission boundary,
  while the frame can draw the resident data it already has.
- Evidence: reserving append capacity for traced proxy geometry reduced the transfer volume from
  2.00–2.11 GB to 1.21–1.29 GB over 26–28 batches. In the matched longer captures, the geometry
  transfers ended at 6.9 s and 5.3 s, and the opening settled at 14.1 s and 9.7 s, respectively.
  The hardware probes started before the last geometry transfer in both captures. With adaptive
  native batching, the same 1,591 Bistro proxies took 118 batches at a 1.245 ms GPU budget and 71
  at 4.995 ms. The last native batch completed within 20 ms of the streaming milestone in the
  earlier completed captures. The first batch's recording can still dominate this path
  (std.prism.021).
- Next: measure between-graph publication on a hardware device, isolate the worst driver calls,
  and move dedicated allocation retirement off that path while keeping it charged through
  completion. Write mesh deliveries into mapped buffers from the loader and lend the source
  geometry to proxy workers. Size the traced CPU arrays from the proxy levels of the headers or
  split them into fixed pages. Cook the proxy hierarchies with the levels.
- Next: separate device-side visibility readback polling from CPU demand measurement. Batch
  image and mesh measurement from a versioned visibility snapshot on a worker and use the latest
  compatible demand at admission. Measure frame time and time to full detail during camera
  movement, including a scene change while a measurement is pending.
- Done when: no frame of the Bistro opening spends more than 5 ms of the frame thread on
  streaming, measured from `prism.view.frameStats` jobs in Swag Scope, and a frame can submit
  while the next demand sample is still being measured.
- Related: std.prism.streaming.001, std.prism.141

### std.prism.streaming.006 — Measure image demand in the authored texture coordinate set

- Evidence: `imageresidency.swg` records the set each texture slot uses, then
  clamps it to UV1 when estimating demand. The cooked geometry headers also
  carry only UV0 and UV1 scales. A square covering 512 pixels with UV1
  spanning 16 units per side and the selected UV2 spanning one unit is
  measured at 32 pixels per UV unit instead of 512, a four-mip difference.
- Next: compare identical UV2 and UV3 charts against a UV0 control with
  different unused charts, using both resident meshes and cooked geometry.
  Carry the selected set's scale across pack publication and define a
  compatible fallback for existing packs.
- Done when: changing an unused coordinate set has no effect on the target
  mip and selecting a different set uses that set's scale in both paths.
- Related: std.prism.streaming.001

### std.prism.streaming.010 — Account for committed memory in the cluster page pool

- Evidence: each `ClusterPagePool` chunk allocates an 8 MiB GPU buffer.
  The mesh residency budget and statistics count page payloads instead.
  A single surviving 4 KiB page can thus keep an 8 MiB chunk allocated
  while contributing only 4 KiB to the budget. A failed first write
  releases its run but can leave an empty chunk allocated.
- Next: track committed and payload bytes separately, charge allocations
  at chunk creation and reclaim an empty chunk after a failed placement.
  Compare low-budget churn across several partially occupied chunks.
  In a separate case, let a new chunk allocate but refuse its first
  upload staging allocation. After the failure and GPU retirement,
  check that another request can use the recovered capacity.
- Done when: the budget reflects actual allocations, failed placements
  leave no empty allocations, and residency still preserves fallback
  geometry under the existing mandatory-tail rules.
- Related: std.prism.geometry.001, std.prism.streaming.001

### std.prism.streaming.011 — Service pending residency plans without another draw

- Evidence: neither `setMeshMemoryBudget` nor
  `setImageMemoryBudget` marks its planner pending. A lowered
  cap on settled geometry or images can leave service idle with
  fine levels still resident. The Vulkan idle check also omits
  pending or unapplied mesh plans. A cluster plan can have new
  page admissions with no reads queued until it is applied.
- Next: lower each budget in a settled Vulkan scene and drive
  only `serviceStreaming`. Hold a cluster plan with measured
  demand and no budget change, then release it with all loaders
  idle. Track useful work through plan application.
- Done when: service-only operation applies budget changes and
  issues planned page reads, retains mandatory bases and returns
  to idle when no plan can change residency.
- Related: std.prism.streaming.003

### std.prism.streaming.013 — Retire paged geometry when its last cell deactivates

- Evidence: `setMeshStreamingActive(false)` cancels reads and releases
  classic levels but leaves resident cluster pages and pending page
  uploads. Both cluster planners can still admit stale demand because
  they check pack availability and priority without checking dormancy.
- Next: deactivate the last cell of a paged mesh while a page is resident
  and another is uploading. Reject stale publication and demand for the
  dormant generation, and retire page allocations after their GPU use ends.
- Done when: the dormant mesh issues no more page reads, sheds its page
  memory after the fence and streams again correctly on reactivation.
- Related: std.prism.geometry.006, std.prism.streaming.001

### std.prism.streaming.014 — Admit usable cluster roots under a tight page budget

- Evidence: the cluster planners stop at the first page that will not
  fit the remaining budget. GPU seeding requires every page of the root.
  With 6 KiB free, a higher-priority root of two 4 KiB pages admits one
  unusable page and prevents a lower-priority 2 KiB root from loading,
  leaving both meshes on classic fallback.
- Next: compare admitting missing root pages as a residency unit with
  the current prefix rule. Keep transfers incremental and measure
  root readiness and draw paths across steady and changing budgets.
- Done when: a root that cannot fit does not strand a usable smaller
  root, and admitted roots can become drawable without exceeding the
  residency budget.
- Related: std.prism.geometry.006, std.prism.streaming.010

### std.prism.streaming.015 — Retire superseded asynchronous image replacements

- Evidence: a Vulkan mip upgrade stores the new textures in
  `image.transfer` until a later admission publishes them. Cancelling
  the finer requests or pausing the image leaves this transfer intact.
  If no new raise or drop follows, the finished replacement still owns
  GPU memory outside the image's reported resident bytes.
- Next: pause an image and reverse its requested mip while an upgrade is
  in flight. Retire replacements that no longer serve the current target
  after their tickets complete, keeping the published texture available.
- Done when: both cases recover the replacement memory at the device
  boundary and the old texture remains drawable until a valid new
  residency is published.
- Related: std.prism.streaming.001, std.prism.streaming.003

### std.prism.streaming.016 — Use one planned and decoded format for streamed KTX2 mips

- Evidence: `appendLevel` selects native blocks or RGBA8 separately
  for each mip. A bottom-up BC1 tail can mix block-compatible and
  decoded levels and reject the combined result. Before publication,
  `expectedFormat` can also budget a BC4 image used as color at
  eight bytes per block even when the decode must deliver RGBA8.
- Next: choose the representation for the entire chain before
  requesting levels and use it to estimate residency. Compare eager
  and deferred loading of bottom-up BC1, native top-down BC1 and a
  BC4 color binding that requires decoding.
- Done when: all streamed mips agree with eager orientation and
  the pre-admission byte costs match the delivered format.
- Related: std.prism.streaming.001

### std.prism.streaming.017 — Read back only measured instance demand

- Evidence: GPU instance culling allocates, clears and copies three
  demand words per scene primitive for each measured view.
  `GpuCulling.readDemand` then scans every record, including ones left
  at zero. A catalog of one million primitives copies 12 MB per view
  even if only a few hundred primitives contribute demand.
- Next: benchmark compacting nonzero primitive IDs and their accumulated
  demand against the dense path on sparse and dense views. Preserve
  coverage across both culling phases and the existing per-view weights.
- Done when: sparse views transfer and scan fewer records, with the same
  texture and geometry priorities as the dense path.
- Related: std.prism.streaming.003, std.prism.geometry.001

### std.prism.streaming.018 — Cook color and data mip chains with their own transfer functions

- Evidence: when one streamed image is used as both color and data,
  `ImageStreaming` cooks one chain without linear-light filtering and
  copies it into both GPU textures. Averaging equal black and white
  gives a stored value of 128 in RGBA8. That is correct for linear
  data, but the sRGB copy decodes it to about 0.216 instead of 0.5.
- Next: compare a shared image with separate copies bound as color
  and data. Distinguish the generated mip payloads and their cache
  keys where the interpretations differ.
- Done when: both interpretations match their separate-image controls
  through cold cooking, warm cache loading and streamed mip changes.
- Related: std.prism.streaming.001

### std.prism.streaming.019 — Preserve cutout coverage in cooked mask mips

- Evidence: `TextureCook` averages alpha without knowing the mask
  cutoff. At a cutoff of 0.5, a footprint with one opaque and three
  transparent texels becomes alpha 0.25 and loses all covered area.
  Texture usage metadata groups masked and blended base color under
  the same alpha flag.
- Next: measure surviving coverage across mips of a foliage card with
  varying density. Compare coverage-preserving mask mips with plain
  averaging, including a blended control and a shared image with
  multiple cutoffs.
- Done when: masked silhouettes retain representative coverage as
  mips change and blended materials preserve their intended opacity.
- Related: std.prism.streaming.001, std.prism.materials.003

### std.prism.streaming.020 — Keep image planning waits off cell transitions

- Evidence: `setImagePriority` and `setImageStreamingActive` join the
  in-flight image plan before applying an edit, even before activation
  checks for a no-op. World streaming invokes those edits as cells
  gain or lose their first or last image references, so a cell
  transition can wait on an entire plan outside the admission budget.
- Next: profile a boundary crossing with a large image plan still
  running. Skip no-op edits and compare queuing real edits at plan
  boundaries with versioned inputs and publication.
- Done when: steady cell transitions do not wait for the full plan
  and late plan results cannot publish a superseded texture.
- Related: std.prism.streaming.003

### std.prism.streaming.021 — Surface asynchronous Vulkan failures in service-only streaming

- Evidence: an asynchronous batch that fails before submission
  records a device streaming error without signalling its timeline.
  The normal graphics submit checks that error, but
  `serviceStreaming` continues reporting pending work while that
  unsignalled batch remains in the queue.
- Next: inject a recoverable recording failure in a service-only Vulkan
  session. Report the original error at the service boundary and
  retire failed and skipped batches after their worker work ends.
- Done when: service reports the original failure, retained leases
  are released safely and failed copies are never published.
- Related: std.prism.streaming.003, std.prism.streaming.011

### std.prism.streaming.022 — Budget classic cuts by their decoded GPU footprint

- Evidence: a warm paged pack sets the classic LOD's planned size to
  the sum of its packed page bytes. The Vulkan admission check uses
  the actual decoded vertex and index bytes. With a 2 MiB packed cut,
  a 5 MiB decoded cut and only 3 MiB free, the plan can repeatedly
  request a ready level that admission cannot upload.
- Next: keep packed read bytes separate from decoded allocation
  bytes and update the planner when a cut is decoded. Compare cold
  and warm residency under a budget between the two sizes.
- Done when: the planner settles using actual allocation costs and
  no rejected ready cut keeps competing indefinitely for unavailable
  memory.
- Related: std.prism.geometry.013, std.prism.streaming.010

### std.prism.streaming.023 — Avoid counting GPU demand after a view returns to CPU culling

- Evidence: `measureViewDemand` measures the current CPU draw list
  and then adds cached GPU demand independently of whether that view
  still uses GPU culling. Turning GPU culling off can count the same
  coverage from a current CPU draw and a previous GPU sample. A draw
  covering 30 percent of the view then contributes about 60 percent.
- Next: hold the camera fixed while switching between culling modes
  with GPU samples still in flight. Validate the GPU demand source
  against the current view's draw ownership before merging it.
- Done when: coverage and priorities agree with the CPU control on
  the first fallback frame, and stable GPU views still use readbacks.
- Related: std.prism.geometry.007, std.prism.streaming.017

### std.prism.streaming.024 — Keep mixed manual and automatic budgets within the device share

- Evidence: `applyDeviceMemory` computes the usual one-third geometry
  and two-thirds image split, then leaves any manually set budget
  untouched. An available streaming share of 1,152 MiB and a manual
  geometry budget of 768 MiB can therefore leave an automatic image
  budget of 768 MiB, overcommitting the share by 384 MiB.
- Next: test each manual override above its usual share on a recording
  device. Cap the automatic sibling by the available remainder while
  retaining the manual cap and existing minimum-budget policy.
- Done when: one override cannot overcommit the automatic allocation
  where the reserve and mandatory floors fit, and the automatic pair
  still follows the normal split.
- Related: std.prism.streaming.001, std.prism.streaming.010

### std.prism.streaming.026 — Reuse physical chunks across nearby world-pack reads

- Evidence: a pack source submits one physical read per logical
  range, even when distinct ranges cover the same compressed
  chunk. Each result then copies, verifies and decompresses that
  chunk again. Sixteen disjoint 1 KiB requests in one 64 KiB chunk
  can repeat the physical read and decompression sixteen times.
- Next: compare batch coalescing and a bounded decoded-chunk
  cache by mounted source and chunk. Exercise separate request
  cancellations and compare delivered bytes and check failures.
- Done when: overlapping chunk work decreases without changing
  any request's bytes, cancellation or error result.
- Related: std.assets.002

### std.prism.streaming.027 — Bound idle staging memory across mounted packs

- Evidence: `Pack.Source.giveStaging` trims free blocks against each
  source's historical peak. Mounted sources survive until the
  renderer's catalog is released, so sequential visits can keep
  several inactive packs' previous staging allocations. A hundred
  idle sources that each retain 8 MiB can hold 800 MiB of CPU memory.
- Next: measure staging memory across a region walk and revisit.
  Compare sharing arenas among mounts with trimming inactive
  arenas against a common ceiling.
- Done when: idle staging remains bounded by the shared policy and
  revisiting a pack still delivers the same data within a measured
  latency budget.
- Related: std.prism.streaming.001, std.prism.streaming.026

### std.prism.streaming.028 — Reclaim retired Vulkan resources during uncapped service-only streaming

- Evidence: with the default uncapped allocator,
  `beginStreamingUploads` collects transfer tickets and proxy
  recordings without running the general garbage collector.
  Replaced textures and descriptors enter that collector's queue,
  which can remain pending indefinitely when the client services
  streaming without submitting a graphics frame.
- Next: stream several replacements without rendering or waiting on
  a graphics frame. Process completed retirements on the service
  path and include genuinely pending retirement in its idle check.
- Done when: texture memory and descriptor slots become reusable
  after their fences while service still reaches idle.
- Related: std.prism.streaming.003, std.prism.streaming.015,
  std.prism.streaming.021

### std.prism.streaming.029 — Initialize fallback texture mips before Vulkan publication

- Evidence: a whole-image fallback can provide only base pixels.
  Vulkan prepares an image with a full mip chain, but the
  prepared-handle branch of `raiseResidency` writes only mip zero
  and then publishes the descriptor. The synchronous
  `createTexture` path generates the remaining levels.
- Next: stream a cache-disabled image through asynchronous Vulkan
  and compare minified reads against eager upload. Generate the
  missing mip levels inside the transfer or choose a preparation
  path that performs the same generation before publication.
- Done when: every sampled mip is initialized before the texture
  replaces its placeholder and both upload paths agree under
  minification.
- Related: std.prism.streaming.001, std.prism.streaming.003

### std.prism.streaming.030 — Keep urgent memory trim active across busy planner passes

- Evidence: a denied visible base upload sets `streamTrim` so the
  next image plan trims optional detail. If the image planner is
  still busy, the next boundary can pump only meshes and clear
  that flag without retrying the image. When the trimmed image
  plan arrives, admission compares its zero budget with the normal
  budget and discards the trim.
- Next: hold the image worker across an intervening mesh-only
  service pass after a denied tail upload. Track the trim request
  until its drop work is applied or the denied upload is no longer
  needed.
- Done when: temporary planner contention does not cancel pending
  reclamation, and the visible tail can use the space once its
  retirements complete.
- Related: std.prism.streaming.003, std.prism.streaming.021

### std.prism.streaming.031 — Validate the current admission settings on completed image plans

- Evidence: `takeImagePlan` only compares the residency budget.
  A plan built with background prefetch enabled can still
  upload off-screen detail after switching to view-only demand.
  A plan built with a larger upload budget can also admit
  several transfers after that budget is lowered.
- Next: switch to view-only service or lower the upload budget
  while a plan is in flight. Validate the settings when taking
  the plan or rerank under the new constraints.
- Done when: admission follows the current demand policy and
  upload budget, including the first-upload progress exception.
- Related: std.prism.streaming.003

### std.prism.streaming.032 — Recover fine classic levels after an in-memory cook loses residency

- Evidence: when a cooked pack cannot be reopened,
  `keepCookedLevels` marks the mesh packless and leaves its existing
  GPU levels drawable. The budget planner can still evict its fine
  levels. On returning near the mesh, packless demand is limited to
  the remaining resident level and no reopen or recook is attempted.
- Next: force a cooked mesh to retain its in-memory levels without
  a readable pack. Apply budget pressure, then restore room at the
  same near view. Protect unrecoverable levels or add a demand-
  driven recook with bounded retries.
- Done when: the mesh can regain its earlier detail after pressure
  subsides, or the necessary levels are explicitly kept and charged.
- Related: std.prism.geometry.014, std.prism.streaming.022

### std.prism.streaming.033 — Honor a zero-priority pause for partially resident meshes

- Evidence: `MeshStreaming.setPriority` pauses header, whole and
  level requests but leaves the `Resident` stage unchanged. A
  nonpaged cook can enter that stage after publishing only coarse
  levels. When the camera approaches, the next plan can reopen
  the pack for finer levels despite the zero priority. A paged
  mesh has the opposite problem: CPU and GPU cut selection reject
  its resident pages at zero priority, and the planners can then
  retire them. It can switch abruptly to a coarser classic level
  or lose its first drawable root before the classic merge arrives.
- Next: pause a partially resident nonpaged mesh and approach it
  with room in the budget. Also pause a paged mesh that is already
  drawing, with a coarse or pending classic replacement. Separate
  use of resident pages from demand for new reads and transfers.
- Done when: a paused mesh keeps its drawable representation
  at steady budget, starts no new fine work, and resumes normally
  when its priority is raised.
- Related: std.prism.streaming.001, std.prism.streaming.032

### std.prism.streaming.034 — Keep the drawable fallback after a failed pack reopen

- Evidence: a cold paged mesh cook can publish a classic proxy
  before reopening the new pack. Invalid headers go through
  `rejectPack`, which keeps that proxy on reopen. A read failure
  is sent straight to `recook`, so repeated reopen failures can
  repeatedly cook and replace the same usable fallback.
- Next: inject a one-shot and a persistent failure between pack
  lookup and header delivery after a successful cold cook.
  Route failed reads through the reopen fallback policy.
- Done when: a persistent error cannot cause unbounded recooks,
  and the coarsest drawable level survives while recovery is tried.
- Related: std.prism.geometry.014, std.prism.streaming.032

### std.prism.streaming.035 — Retain intermediate classic levels within the recent-demand window

- Evidence: the classic planner keeps one finest level and its
  age. If level 0 was needed on plan 0, level 1 on plan 110 and
  level 2 when level 0 expires, it replaces the retained level
  directly with level 2. Level 1 can be evicted even with ample
  budget, although its own demand is still recent.
- Next: exercise this sequence at the 120-plan boundary.
  Track last demand by resident level or use a bounded window
  that preserves intermediate requests.
- Done when: expiration releases level 0 alone, level 1 remains
  eligible until its own age or budget pressure, and retention
  alone does not reread an already evicted level.
- Related: std.prism.streaming.001, std.prism.streaming.022

### std.prism.streaming.037 — Restore mapped uploads when evicted texture levels return

- Evidence: reaching mip zero clears both level requests and
  mapped upload slots. Dropping residency reopens requests
  without restoring the mapped slots. `requestCookedRange` sends
  compatible cooked mips through CPU staging on reacquisition.
  The low-memory path that releases the whole texture does the same.
- Next: restore mapped slots with requests when reopening level
  streaming. Load a cooked block-compressed image to mip zero,
  evict its fine levels and request them again on Vulkan.
- Done when: reacquired levels are identical and the mapped byte
  counter increases again for compatible mips.
- Related: std.prism.streaming.003, std.prism.streaming.015

### std.prism.streaming.038 — Admit smaller independent reads when the staging head cannot fit

- Evidence: `Loader.startReads` stops at the first priority-queue
  entry that exceeds the remaining staging budget. Its fallback
  only considers dependency chains. With 60 MiB retained out
  of 64, a queued 8 MiB read can leave an independent 1 MiB
  texture tail waiting despite free read slots and staging room.
- Next: test a retained ready result with a blocked large read
  and smaller queued requests. Admit fitting work within a
  bounded search and preserve progress for the blocked head.
- Done when: the texture tail can finish during the hold and
  the highest-priority read still starts once its staging fits.
- Related: std.prism.streaming.001

### std.prism.streaming.039 — Retire packs independently of unrelated loader traffic

- Evidence: the image and mesh pack collectors require the whole
  loader to be idle. Requests from other packs can indefinitely
  retain a retired pack whose reads and callbacks are complete.
  The source's own idle flag currently cannot see reads selected
  by the loader that have yet to reach it.
- Next: track outstanding work per source from selection through
  completion. Stress repeated retirements while another source
  stays busy, including a pause between selection and submission.
- Done when: each retired pack is reclaimed after its own work
  drains and stays alive across delayed submission.
- Related: std.prism.streaming.003, std.prism.streaming.027

### std.prism.streaming.040 — Reserve the staging cost of compressed reads before allocation

- Evidence: `Loader.startReads` admits both ordinary and dependency
  reads by stored byte count. A source that decompresses charges
  its larger destination in `startRead`. For CPU decompression,
  `decodeEntry` acquires an inflation block before accounting
  for it. World-pack reads can also allocate an extra stored span
  in `Pack.Source.submit` and charge it to the loader only in `harvest`.
- Next: use the known destination and temporary storage costs
  at read and decode admission. Exercise an inflating custom
  source, CPU Zstd, and a mounted pack with a held ready result.
- Done when: measured peak staging includes concurrent compressed
  inputs and destinations, with the budget exceeded only for
  documented progress cases.
- Related: std.prism.streaming.001, std.prism.streaming.027, std.prism.streaming.038

### std.prism.streaming.041 — Let cluster admissions skip pages with nothing to retire

- Evidence: `ClusterPlanner.select` leaves every out-of-budget
  candidate in its drop list. `pumpClusterPlan` visits at most
  32 entries per pass and waits for that list to finish before
  issuing or publishing selected loads. With 32,000 unrequested
  and nonresident rejected pages, a fitting cold root can wait
  at least 1,000 passes even if there is no memory to reclaim.
- Next: build a retirement list from rejected pages with a
  residency, read or upload to release. Compare first-root
  latency in a cold scene with a large rejected set.
- Done when: admission waits only for outstanding retirement work
  and retains the current budget and cancellation behavior.
- Related: std.prism.streaming.003, std.prism.streaming.014

### std.prism.streaming.042 — Refresh queued cluster reads when demand changes

- Evidence: `pumpMeshCluster` passes the projected priority when
  creating a request. It polls an existing request without
  updating that priority, even when the next cut raises it.
  Under I/O contention a newly important page can wait behind
  pages whose current demand is lower.
- Next: hold read slots busy, keep two sets of pages in the
  residency plan and invert their demand. Apply the same
  priority-change threshold used for classic mesh reads.
- Done when: the loader reorders queued cluster reads for the new
  demand while shared classic-cut consumers keep their own priority.
- Related: std.prism.streaming.001, std.prism.geometry.006

### std.prism.streaming.043 — Share streamed texture cooks that miss the same cache entry

- Evidence: two active image indices can resolve to the same
  source and miss on the same texture cook key. `requestWhole`
  submits unkeyed loader jobs, so both jobs decode the image,
  build the mip chain and try to write the same pack.
- Next: coalesce keyed whole-image cooks when the full cook
  configuration matches. Gate the workers until two image
  indices referencing the same external PNG observe a cold miss.
- Done when: both consumers share one decode, encode and pack
  publication, and cancelling one ticket leaves the other usable.
- Related: std.prism.streaming.001, std.assets.001

### std.prism.streaming.044 — Honor disabled on-demand cooking after a cached pack fails

- Evidence: the texture and mesh paths respect `onDemand` after
  a lookup miss. If a pack reported as a hit is removed before
  its header read or fails during a level read, the recovery
  can still cook and publish a replacement.
- Next: use the same source fallback policy at pack rejection
  as at lookup miss. Remove a previously valid pack between lookup
  and open, and separately fail a fine-level read, with on-demand
  cooking disabled and enabled.
- Done when: disabled on-demand cooking loads the source without
  invoking an encoder or publishing a replacement pack.
- Related: std.prism.streaming.034, std.assets.001

### std.prism.streaming.045 — Apply cluster residency plans against the current trim budget

- Evidence: the asynchronous cluster plan snapshots the space
  left for pages, but validates only the hierarchy revision before
  applying retirements. A zero-room trim plan can drop usable
  pages after room has returned. An earlier permissive plan can
  also publish a finished page after admission switches to zero
  room, because publication precedes the room check.
- Next: keep a cluster plan in flight while switching into and
  out of trim. Revalidate its budget before retirement and
  publication, and reclaim superseded transfers after their fence.
- Done when: budget changes take effect at application, retained
  pages survive an abandoned trim and already queued transfers
  preserve correct ownership until they finish.
- Related: std.prism.streaming.030, std.prism.streaming.031, std.prism.streaming.041

### std.prism.streaming.047 — Read replaced source files through current file handles

- Evidence: a scene reload clears streamed entries and retains
  the file source, whose ring and worker lanes reuse open files
  by path. After an atomic file replacement, that handle can
  still read the old file. The cooking lookup compares two
  stable path stamps for the new file and can associate its
  stamp with bytes from the old handle.
- Next: keep a renderer alive across replacement of an external
  image with an equal-length file. Compare the reloaded pixels,
  with and without cooking, through the ring and threaded paths.
  Tie the read and its recorded source stamp to the same file.
- Done when: reloading reads the replacement and the source index
  cannot record one file's content under another file's stamp.
- Related: std.prism.streaming.001, std.assets.001

### std.prism.streaming.049 — Respect base-level-only samplers in texture residency demand

- Evidence: the Vulkan and CPU samplers with mipmapping disabled
  sample the first mip of the bound texture. Image streaming ranks
  finer levels by screen footprint without the sampler mode.
  A minified draw can settle with a tail as its first mip even
  when enough residency budget exists for the authored base mip.
- Next: include base-level-only use when deriving demand. Draw a
  texture with distinct authored mips under a non-mipmapped sampler
  and a trilinear control, using view-only demand and spare budget.
- Done when: the base-level-only binding can reach the same
  sampled level as the resident image while normal mipmapped
  bindings retain their footprint-based residency policy.
- Related: std.prism.streaming.006, std.prism.streaming.031

### std.prism.streaming.050 — Admit urgent mesh deliveries before draining an older batch

- Evidence: the loader sorts all ready tickets under its lock
  before the mesh planner's clock can bound delivery processing.
  A shared load can finish thousands of tickets together. The
  planner then waits for that batch to drain before pumping
  again, delaying a later, more urgent visible base. The delivery
  loop also stops when 64 headers await validation, even if a
  whole mesh or a decoded level is ready later in the same batch.
- Next: complete a burst of tickets from one shared load and make
  a visible base ready during its drain. Also hold header validation
  while a full header queue precedes a ready whole mesh. Measure
  the initial sort and route deliveries through a bounded merge
  that only applies header capacity to tickets needing that work.
- Done when: a visible base can advance promptly in either
  scenario, the preparation budget holds and older work progresses.
- Related: std.prism.streaming.003

### std.prism.streaming.051 — Include directional UV stretch in streamed mip demand

- Evidence: image demand collapses a slot's texture transform
  to the square root of its area scale. A transform of (16, 1/16)
  therefore leaves demand unchanged. On a head-on quad under
  isotropic mip filtering it increases the largest texture
  derivative by sixteen and shifts sampling by four mip levels.
- Next: compare two such bindings with identical projected
  coverage and an isotropic mip sampler. Use directional texture
  footprint and the actual sampler when ranking detail, or
  use measured mip feedback where available.
- Done when: the residency plan can drop unused fine mips for
  the stretched binding while preserving detail required by
  anisotropic sampling.
- Related: std.prism.streaming.001, std.prism.streaming.006

### std.prism.streaming.052 — Give visible base meshes a turn during long detail uploads

- Evidence: a classic mesh larger than one frame's upload
  budget occupies the single incremental transfer slot. A
  newly ready base mesh that also needs multiple slices cannot
  start while the optional detail owns the slot, even when it
  ranks first in the upload queue.
- Next: start a large fine LOD under a small per-frame budget
  and make a smaller visible base mesh ready. Allow bounded
  progress for the base while preserving the partial detail
  transfer's ownership and retirement rules.
- Done when: the base becomes drawable before the optional
  detail finishes, and the renderer publishes only complete levels.
- Related: std.prism.streaming.003, std.prism.streaming.050

### std.prism.streaming.054 — Stop cancelled texture cooks between mip levels

- Evidence: a texture cook can finish filtering and encoding
  its entire mip chain after its last ticket is released.
  `decodeCooked` checks cancellation before pack publication,
  then still assembles the output the loader will discard.
- Next: check cancellation at mip boundaries and before
  assembling the delivery. Deactivate the last user during a
  cold cook and use a new texture to measure how soon worker
  capacity becomes available.
- Done when: a cancelled cook stops at the next safe boundary,
  writes no partial pack and leaves a shared cook running when
  another ticket still needs it.
- Related: std.prism.streaming.003, std.prism.streaming.043

### std.prism.streaming.055 — Service unsampled texture demand and priority edits

- Evidence: a frame can publish new demand after streaming
  finishes the previous sample. Raising the priority of a
  partially resident image only changes priorities of existing
  requests. The service predicate can see neither new input
  when there is no loader work or prepared upload yet.
- Next: drive service without another draw after a new camera
  sample, then after a priority increase with unchanged camera.
  Track each input until a residency plan processes it.
- Done when: both changes can request and publish the appropriate
  detail, and service returns to idle once it settles.
- Related: std.prism.streaming.003, std.prism.streaming.011

### std.prism.streaming.056 — Keep prepared textures when the Vulkan transfer queue is full

- Evidence: residency raises and drops take completed textures
  from their preparation job before checking transfer capacity.
  With all batches occupied, they release the new textures and
  retry later, potentially repeating allocations and view creation
  for the same valid replacement.
- Next: occupy the transfer slots while a raise and a drop
  finish preparation. Defer taking their textures until a slot
  opens, while still publishing any completed transfer.
- Done when: a stable replacement stays prepared across queue
  contention and each change publishes once.
- Related: std.prism.streaming.003, std.prism.streaming.015

### std.prism.streaming.057 — Report idle for settled streaming without a Vulkan planner

- Evidence: without a streaming scheduler, `streamingNeedsService`
  reports whether any image or mesh is active. Residency keeps
  these entries active after their work finishes, so a CPU
  renderer's service-only loop can keep returning true forever.
- Next: account for outstanding work and unapplied demand in
  the synchronous planner path. Service a deferred image and a
  mesh to completion on the CPU device without further draws.
- Done when: service returns false after both settle, then
  resumes for new requests, budget changes or pending deliveries.
- Related: std.prism.streaming.003, std.prism.streaming.011

### std.prism.streaming.058 — Skip Vulkan submissions for copyless streaming drafts

- Evidence: a streamed mesh can retain its source ticket and
  open a transfer draft before allocating the first GPU buffer.
  When that allocation is denied, sealing the draft still
  records barriers and submits it without a copy. The draft
  occupies one of the four in-flight slots until the GPU
  releases its ticket.
- Next: reject the first allocation with no other transfer work,
  then test a refusal after another delivery recorded a copy.
  Release copyless drafts without a GPU submission and handle
  their retirement bookkeeping.
- Done when: failed empty drafts release their claims promptly
  and batches with recorded copies still complete in order.
- Related: std.prism.streaming.003, std.prism.streaming.056

### std.prism.streaming.059 — Preserve the mesh upload budget after a failed allocation

- Evidence: an unchunked delivery debits the frame's upload
  budget before allocating geometry. If the first allocation
  fails, admission retains the debit even though no data was
  written. With 16 MiB of upload room, a rejected 12 MiB
  delivery can defer a separate 6 MiB base that fits on the device.
- Next: inject a budget refusal before the first copy and
  attempt the fitting base on the same pass. Account for bytes
  actually recorded, including an error after a partial write.
- Done when: failed first allocations leave room for other
  deliveries and recorded copies still count against the budget.
- Related: std.prism.streaming.052, std.prism.streaming.058

### std.prism.streaming.060 — Keep BC7 recipe keys separate across texture reactivation

- Evidence: a completed Vulkan BC7 cook keeps its CPU fallback
  key after deactivation. When reactivated without a level
  index, the image repeats the CPU lookup but can skip the
  Vulkan lookup because that fallback key is still set.
  The Vulkan encoder can then publish under the CPU recipe key.
- Next: track the lookup variant and initialize its state on
  each attempt. Cook an opaque BC7 image with no CPU pack,
  deactivate it and reactivate it while the Vulkan pack remains.
- Done when: reactivation finds the Vulkan pack without
  recooking, and only the CPU encoder fills the CPU recipe entry.
- Related: std.prism.streaming.043, std.prism.streaming.044

### std.prism.streaming.061 — Publish streamed cooks under the key of the bytes they consumed

- Evidence: a cache miss carries the key of the source inspected
  during lookup, but the texture and mesh cook paths read their
  source again. If a valid file is replaced between those events,
  the newly read data can be published under the earlier key
  even when the file source opens a fresh handle.
- Next: bind publication to the same source generation as
  lookup, or retry when the source changes. Replace a same-size
  source after a miss and verify both source versions through
  independent cache lookups. With an unchanged source and an
  empty source index, also count the identical ranges read first
  to compute the key and again to cook. Reuse the read data
  under a bounded lease where practical.
- Done when: one source generation never populates the other
  version's recipe entry, and the cold miss avoids a second
  logical read of unchanged ranges it already holds.
- Related: std.prism.streaming.047, std.assets.001

### std.prism.streaming.062 — Keep small-instance coverage in GPU streaming feedback

- Evidence: the instance culler rounds every primitive placement's
  coverage to a multiple of 1/65536 before summing it. At 3840 ×
  2160, a 32-pixel contribution becomes zero. Thirty thousand
  such placements of one primitive can lose over a tenth of the
  view's measured coverage and fall behind other read requests.
- Next: compare CPU and GPU demand for small repeated placements.
  Increase accumulation precision or aggregate before rounding,
  retaining the carry into the high word.
- Done when: small placements retain their combined coverage and
  the GPU's read priorities agree with the CPU control.
- Related: std.prism.streaming.017, std.prism.streaming.023

### std.prism.streaming.063 — Retry cache lookup when a raw fallback is reactivated

- Evidence: a cache miss with on-demand cooking disabled clears
  the same flag that enables future lookups. Deactivating and
  reactivating the texture or mesh releases the raw residency
  but keeps the flag cleared. A pack published since the miss
  is ignored until the scene is reloaded.
- Next: distinguish configured cache eligibility from the
  current load's fallback. Activate with an empty cache,
  deactivate, publish a matching pack and reactivate.
- Done when: the new activation can use the pack without a
  local cook or a scene reload.
- Related: std.prism.streaming.043, std.prism.streaming.044

### std.prism.streaming.064 — Share source verification across texture cook variant lookups

- Evidence: a CPU recipe miss can trigger a separate Vulkan BC7
  lookup after the first lookup has released its source dependencies.
  A recently written texture cannot reuse an indexed digest and
  may be reread just to test the second recipe. This includes
  BC5 normal maps whose cook cannot use the Vulkan BC7 encoder.
- Next: verify a fresh source once for the ordered CPU and Vulkan
  lookups and skip variants that cannot supply the chosen format.
  Measure read and hash bytes on a cold BC7 image and a BC5 control.
- Done when: the two lookups share source verification, the CPU
  pack remains preferred and normal maps skip the redundant lookup.
- Related: std.prism.streaming.060, std.prism.streaming.061

### std.prism.streaming.065 — Recheck residency before committing an active HLOD transition

- Evidence: `trySetDetail` normally checks the requested side's
  readiness. During an active fade it commits immediately.
  If a Vulkan allocation refusal drops a child texture to its
  placeholder during the fade, the call can hide the still-ready
  proxy and report success before that texture is drawable again.
- Next: reject or defer completion while the requested side
  is no longer ready. Force a child-only texture to lose its
  tail during a fade and then restore its residency.
- Done when: a completed transition follows the same readiness
  contract as an immediate switch and resumes when the target
  side becomes ready again.
- Related: std.prism.streaming.030, std.prism.geometry.027

### std.prism.streaming.066 — Admit smaller image uploads when the first delivery is blocked

- Evidence: the image residency planner spends the frame's upload
  allowance on its first ready whole image even if the transfer
  exceeds the allowance. If its allocation is refused or its
  preparation or fence is still pending, lower-ranked deliveries
  were already left out of the plan. The same decoded image can
  take the first slot again on the next update.
- Next: hold an oversized whole image at the head of the queue
  with a per-image allocation refusal or a delayed fence. Let an
  independent small texture tail fit and check its publication.
- Done when: ready transfers can use the allowance left by a
  blocked delivery, and the first actual transfer can still
  exceed the allowance to make progress.
- Related: std.prism.streaming.056, std.prism.streaming.059

### std.prism.streaming.068 — Apply classic mesh eviction under the current budget

- Evidence: the background classic mesh planner captures the
  memory budget and the mesh and shadow error tolerances.
  Publishing checks membership, level revision, stage and
  priority, then immediately releases levels for each output
  entry. Raising the budget before publication can still evict
  a fine level that remains needed and fits the new budget.
- Next: pause publication of a trim plan, raise the budget with
  the camera fixed and then let it finish. Revalidate the policy
  used by the plan before applying releases and publishing the
  remaining budget for cluster pages.
- Done when: neither eviction nor the reported cluster allowance
  can come from an earlier budget or error policy, including when
  the policy changes between two publication batches.
- Related: std.prism.streaming.011, std.prism.streaming.045

### std.prism.streaming.070 — Admit texture tails before fine mips during prefetch

- Evidence: the texture planner ranks each image by its next
  missing mip, but read admission can use the remaining quota
  on finer mips from that same image before visiting the next
  one. Under the 48-request cap, twelve textures with a tail
  and three fine reads each can leave four other textures
  without even a tail request in the same service pass.
- Next: start with sixteen textures whose headers are ready and
  prefetch with enough memory for them all. Give the ranked
  tails a turn before admitting fine reads in both the mapped
  pack and ordinary read paths.
- Done when: the first pass reserves a tail read for each
  eligible texture in the fixture, then uses the remaining
  admission slots for detail.
- Related: std.prism.streaming.031, std.prism.streaming.050

### std.prism.streaming.071 — Keep streaming placeholders neutral for each material slot

- Evidence: placeholders are shared by all color or data slots
  of an image. An image used for both a normal map and
  metallic-roughness gets white data, which tilts the normal.
  A shared base-color and emissive image gets white color,
  which can make a material glow while the image is missing.
- Next: render both slot pairings before the image arrives and
  after it is deactivated. Assign each binding its own neutral
  placeholder and continue sharing the resident image copies.
- Done when: the normal is flat and emission is dark while the
  image is absent, and both bindings switch to the resident
  texture when the image returns.
- Related: std.prism.streaming.018, std.prism.streaming.065

### std.prism.streaming.072 — Publish image raises that fit during an unrelated drop

- Evidence: the renderer suppresses every planned image raise
  while any image drop is incomplete. An independent 1 MiB
  texture tail may already be prepared with 2 MiB of current
  logical room and enough GPU memory. It still waits for the
  drop that a larger raise needs.
- Next: hold the unrelated drop's preparation or transfer
  ticket and let the small texture use the room available
  before the drop completes. Keep admission of the larger
  raise tied to the bytes actually reclaimed.
- Done when: the small texture becomes resident during the
  pending drop, and both the logical and GPU budgets hold.
- Related: std.prism.streaming.056, std.prism.streaming.066

### std.prism.streaming.073 — Keep absent pages out of deferred cluster retirement

- Evidence: retiring the previous camera cut is time- and
  count-limited. Beyond the limit, even pages with no resident
  allocation, request or upload are marked wanted again.
  The next cluster plan can start reads for those pages when
  budget becomes available after the camera turns away.
- Next: leave more than 32 pages of one cut unloaded, change
  the cut while the primitive remains active and then add room.
  Charge the retirement allowance to work that owns resources
  and keep deferred retirement distinct from new read demand.
- Done when: the abandoned cut starts no reads while outstanding
  uploads and resident pages still retire safely.
- Related: std.prism.streaming.041, std.prism.streaming.045

### std.prism.streaming.074 — Reserve geometry residency while uploads are in flight

- Evidence: the admission check counts published geometry bytes.
  Cluster uploads hold space in the page pool before their fence
  completes. Classic LOD uploads can use the same reported
  headroom while those pages are pending and then publish along
  with them, exceeding a fixed mesh residency budget.
- Next: hold page transfers behind a fence, then deliver a
  classic upgrade that only fits before their reservations are
  counted. Include the reverse ordering and a cancelled transfer.
- Done when: both upload paths reserve from the same headroom,
  publication moves the reservation into resident bytes once
  and cancellation releases it when the storage is safe to reuse.
- Related: std.prism.streaming.010, std.prism.streaming.045

### std.prism.streaming.078 — Keep existing placement deltas valid when mounting catalog entries

- Evidence: every batch of regional HLOD descriptors calls
  `appendMeshCatalog` and restarts the world change log. Existing
  instance slots can remain identical, yet the next handoff copies
  the whole world and the draw tables compare every slot. A mount
  spread across frames can repeat the work at each step.
- Next: mount a large region in small batches beside a large
  static world. Measure copied snapshot bytes and slot scans.
  Carry append-only catalog changes separately from the live
  placement journal and preserve ordering before the first placement
  references a new entry.
- Done when: attaching a small batch adds work proportional to
  the new catalog rows and actual slot changes, and later handoffs
  render the new meshes with matching bounds.
- Related: std.prism.geometry.042

### std.prism.streaming.079 — Trim completed Vulkan transfer staging after a burst

- Evidence: Vulkan keeps the upload blocks added by each
  streaming burst. Fence completion makes them reusable but
  schedules no trim. With an explicit memory cap a later
  denial can free a completed block. Without a cap, an idle
  burst's high watermark can stay allocated and compete for
  shared memory on an integrated GPU.
- Next: stream a large temporary asset, retire it and service
  transfers until its fence completes. Measure retained staging
  while rendering a small stable set. Trim idle blocks above
  a bounded cache while continuing to reuse active sizes.
- Done when: staging shrinks after the burst without freeing
  blocks still referenced by transfers or reallocating on
  every steady-state upload.
- Related: std.prism.streaming.027, std.prism.streaming.028

### std.prism.streaming.080 — Keep texture residency decodes moving during Vulkan BC7 cooks

- Evidence: cold texture cooks and ready mip decodes share the
  texture loader's decode slots. The optional Vulkan BC7 encoder
  serializes its calls through a mutex held through GPU completion
  and readback. Several cold cooks can fill the slots while only
  one encodes, leaving a higher-priority texture tail waiting.
- Next: hold the first BC7 encode ticket, fill the cook queue
  and introduce a ready tail from a cached texture. Schedule
  encoder waits separately from short decodes or reserve bounded
  decode capacity for residency.
- Done when: the independent tail can become resident before
  the blocked encode finishes and the cook queue stays bounded.
- Related: std.prism.streaming.054, std.prism.streaming.064

### std.prism.streaming.081 — Keep classic geometry drawable through a successful recook

- Evidence: a failed read leaves the existing coarse resident
  level in use during the recook. On the first cooked delivery,
  the renderer releases the old indexed levels and tracing
  proxy before a replacement upload has completed. A partial
  transfer or pending fence can leave the mesh absent. The
  traced scene also schedules withdrawal when a replacement
  proxy starts building, so rays can lose the old proxy
  before the replacement is ready even after raster recovers.
- Next: fail a fine-level read with a drawable coarse level,
  then hold the first replacement transfer and the traced
  proxy build separately. Keep the old stores referenced
  until the matching replacement can be published.
- Done when: both the raster draw and tracing proxy remain
  usable throughout replacement and old storage retires safely.
- Related: std.prism.streaming.034, std.prism.streaming.074

### std.prism.streaming.082 — Admit fitting mapped tails after larger reservations fail

- Evidence: mapped texture admission counts a request before
  it acquires a staging lease. An acquisition that returns no
  lease still uses a request slot. With 48 oversized tails
  ahead of a smaller fitting one, a service pass can use its
  entire quota without submitting a read.
- Next: keep 16 KiB free in the mapped pool, queue 48 tails
  larger than 16 KiB, then add a ready 4 KiB tail. Charge
  actual submissions to the request quota and bound candidate
  scanning separately, preserving another turn for larger tails.
- Done when: the small tail starts using the available space
  and higher-priority tails resume when their leases fit.
- Related: std.prism.streaming.038, std.prism.streaming.070

### std.prism.streaming.083 — Avoid ordering uploads to disjoint cluster page ranges

- Evidence: a second copy into the same Vulkan buffer in one
  stream batch is ordered with a global memory barrier even
  if its range is disjoint. The cluster page pool packs many
  such writes into one 8 MiB buffer, so N disjoint writes can
  insert N minus one internal barriers.
- Next: count barriers and time a batch of disjoint page writes.
  Use range dependencies and retain ordering for overlapping
  writes, reused slots and reads of the copied prefix.
- Done when: disjoint copies use fewer barriers and the
  overlapping and prefix-copy controls still publish identical
  geometry with synchronization validation enabled.
- Related: std.prism.streaming.074, std.prism.streaming.079

### std.prism.streaming.084 — Move cook source metadata reads off cell activation

- Evidence: activating a deferred asset can start a cache lookup
  that obtains a file stamp for each recipe range on the caller's
  thread. Multiple streams in one GLB repeat metadata reads on
  the same path. A slow file server can stall cell activation
  before the lookup enters the queue with its timeout.
- Next: hold the metadata read of a multi-range mesh source,
  activate the cell and measure activation latency and per-path
  stat calls. Move source generation capture into queued work
  and share it across compatible inputs.
- Done when: independent cell changes progress while metadata is
  pending, and stale source generations cannot produce cache hits
  for different input bytes.
- Related: std.prism.streaming.020, std.prism.streaming.064

### std.prism.streaming.085 — Cancel paged mesh reads in one loader batch

- Evidence: pausing or deactivating a paged mesh stops every
  cluster's request, including empty handles. Releasing each
  handle locks the loader and attempts to advance its queue.
  A mesh with 50,000 clusters and eight live reads can perform
  50,000 such calls while changing cells.
- Next: instrument this deactivation and batch only valid
  tickets, using the active page list where possible. Check
  that cancelling the mesh submits no additional read still
  waiting in the same cancellation set.
- Done when: cancellation work tracks live tickets and the
  loader releases their resources without delaying unrelated
  meshes.
- Related: std.prism.streaming.013, std.prism.streaming.073

### std.prism.streaming.086 — Consume final GPU demand while servicing without draws

- Evidence: a completed instance-demand or cluster-cut readback
  is consumed when a later draw reuses the frame slot. Streaming
  service alone uses earlier CPU and cached GPU samples. Assets
  first selected by the final GPU-culling pass can therefore
  stay below the requested residency while the camera is idle.
- Next: render a last view containing a newly visible GPU-seeded
  mesh, finish its GPU work and then call only streaming service.
  Collect its completed feedback once and associate it with the
  view batch that produced it.
- Done when: textures and cluster pages from the last view
  advance without another draw and service reaches idle after
  consuming its final feedback.
- Related: std.prism.streaming.055, std.prism.geometry.034

### std.prism.streaming.087 — Reject stale GPU demand after a view discontinuity

- Evidence: instance demand readbacks check the primitive count
  and culling revision. Cluster readbacks check the table
  generation. Neither separates the previous camera from the
  new one after a cut in the same view. Old coverage can enter
  the new batch with the view's current weighting and take
  priority over the newly visible geometry or textures.
- Next: teleport one of two named GPU-culled cameras from one
  asset set to another, leaving the other camera fixed. Repeat
  with a sharp resolution change and preserve the producing
  view's extent and demand generation in each readback.
- Done when: obsolete feedback cannot raise demand after the
  discontinuity and valid feedback from the fixed view survives.
- Related: std.prism.streaming.023, std.prism.streaming.086

### std.prism.streaming.088 — Finish retiring idle pack sources during deferred service

- Evidence: a mesh plan can retire one pack per service pass
  while the loader is idle. The service predicate omits the
  retirement queue and worker, so further idle packs can remain
  allocated after all deliveries settle. A cancelled image read
  can also free a lease without increasing the delivery count
  used to schedule another collection.
- Next: queue two mesh pack retirements and complete a cancelled
  image read while continuing only service calls. Track eligible
  retirements as pending service work until their source leases
  and staging memory are released.
- Done when: every eligible pack retires before service reports
  settled with no new render or asset requests.
- Related: std.prism.streaming.028, std.prism.streaming.039

### std.prism.streaming.090 — Charge the residency delta of a recooked texture

- Evidence: when a cooked mip read fails, the texture can retain
  its resident tail until a whole-image replacement is published.
  The planner adds the full replacement size to the logical
  budget even though the old tail leaves during the swap.
  With a 2 MiB tail and 10 MiB of other textures, an 8 MiB
  replacement should fit an 18 MiB logical budget but the plan
  can evict 2 MiB from unrelated textures.
- Next: reproduce the replacement with enough GPU memory for
  both old and new allocations during the transfer. Admit the
  net logical growth and keep the transient allocation check.
- Done when: the replacement publishes without evicting
  unrelated detail when the resulting residency fits.
- Related: std.prism.streaming.044, std.prism.streaming.072

### std.prism.streaming.091 — Restore mip residency planning after repairing a texture pack

- Evidence: repairing a pack after a fine mip read fails
  clears the mip index. The whole cooked replacement then
  becomes Complete without an index and is treated as fixed
  residency. Later demand and budget changes cannot release
  its fine mips during the same activation.
- Next: fail a fine read after its tail is visible, complete
  the recook and then move away or lower the budget. Reattach
  the repaired mip index and matching residency after the
  drawable replacement is published.
- Done when: repair preserves the drawable base and the fine
  mips can be dropped and requested again like those in a
  warm pack.
- Related: std.prism.streaming.044, std.prism.streaming.090

### std.prism.streaming.092 — Recover a KTX2 fine mip after a transient read failure

- Evidence: a failed fine read of an ordinary KTX2 asset
  marks the image Failed while leaving its tail bound.
  The planner no longer requests ranges for that state,
  so it cannot restore detail even when the file becomes
  readable and its demand stays high.
- Next: fail one fine range after publishing a valid tail,
  then let the same source answer normally. Retry a transient
  failure within a bounded policy and keep a separate
  permanent-failure control.
- Done when: the tail stays drawable, the requested detail
  returns during the same activation and a permanent
  failure does not keep spinning.
- Related: std.prism.streaming.044, std.prism.streaming.047

### std.prism.streaming.097 — Keep streamed proxies traceable during hardware builds

- Evidence: the renderer publishes the software proxy tables
  before the matching bottom-level hardware builds complete.
  A scene with an existing valid bottom level can keep a
  nonzero hardware top address and give the new proxy a zero
  ray mask. Rays then miss an already published proxy because
  they select the hardware traversal for the entire scene.
- Next: hold one streamed opaque blocker in the hardware
  build queue after publishing its software tables. Compare
  the same segment with hardware queries enabled and disabled.
  Keep a complete traversal available during the handoff.
- Done when: the blocker stays visible to rays from software
  publication through hardware completion, and settled scenes
  still use hardware traversal.
- Related: std.prism.streaming.003

### std.prism.streaming.098 — Retry recoverable asynchronous hardware proxy build failures

- Evidence: a proxy leaves the waiting queue when recording
  starts. If the worker then fails to allocate its command
  buffer, completion cleanup destroys that proxy's bottom
  level and inputs. The software scene has already published
  the arrival, and normal service has no pending build to retry.
- Next: fail one command-buffer allocation after the proxy
  leaves the queue. Preserve or reconstruct current inputs
  for a bounded retry, and check cancellation if the region
  leaves before that retry.
- Done when: a resident proxy reaches hardware tracing after
  a transient failure without reloading the region, while
  withdrawn proxies release their inputs and stay withdrawn.
- Related: std.prism.streaming.021, std.prism.streaming.097


### std.prism.streaming.099 — Preserve staging room for an incremental base mesh upload

- Evidence: a cold mesh upload can reserve all destination
  buffers before asking for its first staging slice. Under a
  hard Vulkan cap, a 24 MiB destination can leave only 1 MiB
  free for a 2 MiB slice. When no suitable staging chunk can
  be reused, the failed write keeps the destination and the
  single incremental transfer slot. The next attempt requests
  the same slice and can stall other large uploads as well.
- Next: inject that cap with no evictable allocations and a
  second visible mesh. Reserve destination and initial staging
  together, or adapt the slice and release an unstartable
  reservation before accepting another delivery.
- Done when: a fitting mesh advances across the boundary,
  other visible base meshes still get a turn and the hard
  cap remains enforced.
- Related: std.prism.streaming.052, std.prism.streaming.059, std.prism.streaming.074

### std.prism.streaming.103 — Prepare streamed draw bounds before device publication

- Evidence: when a mesh delivery becomes drawable, Vulkan
  publication scans every vertex to compute draw bounds on
  the device thread. This also happens after an asynchronous
  upload. The service clock is checked between deliveries,
  so one large mesh can exceed that window on its own.
- Next: time the bounds scan separately from allocations and
  traced proxy staging on a cold large mesh. Carry the bounds
  of the delivered vertex stream from the loader or cooker,
  including when loading a pack written by an older version.
- Done when: Vulkan publication avoids the full vertex scan
  and draw occlusion still uses bounds covering the actual
  delivered geometry.
- Related: std.prism.streaming.003, std.prism.geometry.013


### std.prism.streaming.104 — Retire completed transfer batches before service goes idle

- Evidence: timeline completion removes the last Vulkan
  transfer from the active list and queues lease and command
  pool cleanup. Only a later collection deletes the batch
  and releases its host copies and payload arrays. The idle
  predicate ignores that release queue and can skip collection
  even if the caller continues to service without drawing.
- Next: block the cleanup worker after the final transfer
  leaves the active list, then release it and continue with
  service calls alone. Track the host payload retained by
  the finished batch.
- Done when: release work and host payloads retire without
  another frame or scene teardown, and the renderer can
  settle normally afterwards.
- Related: std.prism.streaming.028, std.prism.streaming.088

### std.prism.streaming.105 — Invalidate streaming depth when an animated occluder moves

- Evidence: historical streaming depth is accepted when
  the world and depth revision still match. Updating joint
  matrices or morph weights without moving the placement
  leaves that revision unchanged. Animated placement through
  the rig can also move an otherwise rigid occluder without
  changing the depth revision. Demand can still omit a
  mesh that the old pose covered, even though its current
  draw is visible.
- Next: capture depth behind a skinned or morphed opaque
  panel, then uncover a streamed object using only its pose
  at a fixed camera. Repeat with a rigid panel moved by a
  translation track and use a direct placement edit as a control.
- Done when: the uncovered object's detail can be requested
  immediately and a stationary panel still suppresses demand.
- Related: std.prism.streaming.087

### std.prism.streaming.109 — Avoid queue-wide waits for independent asset uploads

- Evidence: every Vulkan streaming batch on the graphics
  queue waits for all prior submissions on the other queues.
  Every later submission on those queues also waits for the
  last submitted streaming batch. This creates a round trip
  through graphics even for fresh images with no readers in
  the in-flight frame and compute work unrelated to the upload.
- Next: trace a fresh image upload beside a long unrelated
  compute pass on a multi-queue device. Scope the waits to
  resources touched by the batch and keep explicit cases
  for overwrites and copies from live allocations.
- Done when: unrelated queue work can overlap the upload,
  and transfers that access published data remain correctly
  ordered with their readers and writers.
- Related: std.prism.streaming.003, std.prism.streaming.083

### std.prism.streaming.114 — Batch sparse traced material updates from a streamed texture

- Evidence: `swapImageTextures` dirties each matching traced
  material. `publishStreaming` flushes those rows after the
  timed admission and transfer capture end. The dirty writer
  groups adjacent rows only, so 256 alternating dirty rows
  produce 256 staging copies and two Vulkan buffer transitions
  per run even when the image upload ran asynchronously.
- Next: promote one shared texture in two scenes with the same
  number of affected rows, adjacent in one and interleaved in
  the other. Profile `stream traced materials` and group the
  sparse ranges under shared transitions within the frame
  budget. Preserve descriptor lifetime and table ordering.
- Done when: sparse placement no longer adds a barrier pair
  for every run, and raster and traced draws see valid entries
  in frame order.
- Related: std.prism.streaming.083, std.prism.streaming.109

### std.prism.streaming.115 — Refresh cached virtual shadows when caster textures stream in

- Evidence: `swapImageTextures` replaces bindings for masked
  and light-filtering materials without notifying the virtual
  shadow maps. Their cache tracks world changes and streamed
  geometry. A mapped page can retain the solid footprint of a
  cutout placeholder after its texture tail opens holes in
  the visible surface.
- Next: draw a static masked quad with its image read held
  until a virtual page is warm. Release the tail and compare
  the lit receiver before and after a forced page redraw.
  Route changes in shadow-relevant material bindings to the
  affected casters in each atlas.
- Done when: overlapping depth or filter pages follow the
  new binding while unrelated pages stay cached, including
  across eviction to a placeholder.
- Related: std.prism.streaming.019, std.prism.shadows.006

### std.prism.streaming.116 — Bound cluster demand capture on the frame thread

- Evidence: the Vulkan cluster planner sorts on a worker.
  Before scheduling it, `pumpClusterPlan` still walks every
  demanded page and builds two arrays on the frame thread.
  The clock bounds applying an older plan but does not bound
  this capture. `keepPreviousClusters` also walks the entire
  previous demand even after its drop quota is exhausted.
- Next: hold the resident budget fixed while raising the
  demanded page count. Time capture and previous-demand
  processing separately from sorting and uploads. Hand off
  an immutable demand batch or capture it in bounded slices
  while retaining its generation and retirement state.
- Done when: device preparation stops within its admission
  window under dense cuts, ready bases keep progressing and
  applying the resulting plan preserves priority and residency.
- Related: std.prism.streaming.003, std.prism.streaming.041

### std.prism.streaming.118 — Give another visible base a turn after an unsuccessful reserved attempt

- Evidence: the expired-window reserve counts a base attempt
  before checking if it wrote anything. A permanently refused
  high-coverage mesh stays first in a small ready set and uses
  every reserve. A smaller drawable base behind it never gets
  an attempt even though the rejected mesh holds no GPU slot.
- Next: keep the window expired with two ready meshes. Refuse
  the larger mesh before destination allocation and allow the
  smaller one. Bound failed attempts or rotate the next base
  after a refusal or a zero-progress result.
- Done when: the smaller base draws within a bounded number
  of service ticks and successful reserved work stays bounded.
- Related: std.prism.streaming.052, std.prism.streaming.099

### std.prism.streaming.119 — Admit hidden prefetched bases before an HLOD switch

- Evidence: prefetched cells have no draw instances until the
  HLOD transition confirms their residency. The expired-window
  reserve requires a visible base, so it cannot make a hidden
  prefetched child drawable while each window stays expired.
  The visible proxy then remains active despite a ready CPU
  delivery for the child.
- Next: keep a proxy visible, prefetch a hidden child and hold
  the publication window expired after the child's decode.
  Reserve bounded progress for bases needed by a prefetched
  cell without placing the child early.
- Done when: the child reaches readiness and the transition
  starts while the proxy continues covering pending geometry.
- Related: std.prism.streaming.050, std.prism.streaming.065

### std.prism.streaming.120 — Keep new mesh reads moving behind a destination that cannot fit

- Evidence: decoded geometry stays charged to the mesh loader
  until GPU publication. An oversized decoded mesh can fill
  the staging budget by itself. If its base destination is
  repeatedly refused before any copy can start, its ready
  delivery is kept and even a small independent read can stay
  queued with zero reads and decodes in flight.
- Next: reduce the loader budget in a fixture and let a large
  pending base finish decoding above that budget. Refuse only
  that GPU allocation, then request a small fitting base.
  Bound the bytes held by a blocked delivery and preserve a
  way to retry it after the GPU budget changes.
- Done when: the fitting mesh publishes without losing the
  oversized mesh's recoverability, and retained CPU data is
  reclaimed or remains within its budget.
- Related: std.prism.streaming.038, std.prism.streaming.099

### std.prism.streaming.122 — Publish ready traced proxies past an unrelated build

- Evidence: `RayScene.update` starts a batch only when its
  first staged proxy is ready and consumes only the ready
  prefix. A long hierarchy build at the front keeps later
  completed proxies absent from tracing, even when their
  raster meshes already draw.
- Next: hold one staged hierarchy build and finish an
  independent blocker behind it. Admit bounded ready work
  without changing which staged version owns each primitive.
- Done when: the blocker enters the traced scene while the
  unrelated build is held, and the held proxy still enters
  once it finishes.
- Related: std.prism.streaming.050, std.prism.streaming.097

### std.prism.streaming.123 — Skip the active mesh scan when no proxy batch can publish

- Evidence: every eligible streaming tick calls
  `MeshStreaming.proxiesComing` before `RayScene.update`
  checks whether a batch is ready. A settled streamed scene
  keeps its meshes active. The check walks the entire active
  list on frames that have no proxy publication to schedule.
- Next: profile a settled scene with increasing counts of
  active traced meshes. Evaluate whether this is the last
  arrival only when it can change the batch decision, and
  keep retired worker cleanup on its current service path.
- Done when: idle traced-scene updates avoid the full mesh
  scan and the final ready batch still publishes promptly.
- Related: std.prism.streaming.003, std.prism.streaming.122

### std.prism.streaming.124 — Share cold mesh cooks across equivalent geometry recipes

- Evidence: two deferred primitives can share the same accessors
  and cook recipe while using different materials. Their source
  reads coalesce, but `loadWhole` submits unkeyed cook jobs.
  If both lookups miss, both build the same hierarchy and
  classic levels and try to write the same pack.
- Next: use two primitives with identical dense geometry and
  different materials that use the same vertex inputs. Hold
  their cooks until both lookups miss. Share the work for the
  same recipe and source generation.
- Done when: both primitives become drawable from one cook
  and one pack publication, and cancelling one consumer leaves
  the other able to finish.
- Related: std.prism.streaming.043, std.prism.streaming.061

### std.prism.streaming.125 — Scope mesh and texture cook progress to its source scene

- Evidence: the view resets cook counters for a replacement
  scene before the old streaming loaders are joined. Old
  mesh and image jobs still report through the shared view
  log. A late outcome can count a cook for the new scene or
  attach the previous scene's failure to its HUD.
- Next: hold an old-scene mesh or texture cook until after
  the counter reset, then let it complete during teardown.
  Tag asset cook events with their scene or move the reset
  to a boundary after the old work and before the new cooks.
- Done when: late successes and failures stay attached to
  the scene that issued them, and current-scene counters
  still report its own results.

### std.prism.streaming.126 — Count a resident cluster root only when the view can draw it

- Evidence: the missing-base counter accepts a root from the
  shared GPU cut tables without checking the view's active draw
  route. With GPU culling off, those tables can remain in use
  and report an evicted root as resident. A view without a
  classic level can then report no missing base even though
  its CPU draw path rejected the primitive.
- Next: publish the root but hold the classic merge, then
  switch one view to CPU culling and compare a mixed GPU/CPU
  view batch. Evaluate coverage for the view that needs the
  base and include a pending exact pipeline as a control.
- Done when: a view reports an absent base in both cases,
  and a view drawing a paged root counts the mesh as ready.
- Related: std.prism.geometry.064

### std.prism.streaming.127 — Drain automatic decode batches iteratively when the pool runs inline

- Evidence: a decode completion reserves and submits the
  next automatic decode before returning. With no scheduler
  workers, `Work.submit` immediately runs it on the same
  thread. Many loads released by one completed dependency
  can therefore build a call stack proportional to the queue.
- Next: use the zero-worker configuration with one decode
  slot and let one held read release a large batch of small
  dependent decodes. Drain inline completions iteratively
  outside the loader lock and include cancellation during drain.
- Done when: all ready decodes finish with bounded stack
  depth, the loader still observes priorities and every
  cancelled load releases its slot and data.
- Related: std.prism.streaming.085, std.assets.002

### std.prism.streaming.129 — Bound classic cut request construction during mesh demand updates

- Evidence: the Vulkan demand loop checks elapsed time between
  meshes. One call to `updateLevels` can still enumerate several
  fine cuts and create a loader dependency for every page before
  it returns. A dense primitive demanding its exact traced
  level can exceed the window after its base has started.
- Next: warm a paged hierarchy, publish its base, then raise its
  target to the finest cut. Time page enumeration and ticket
  creation in the regular demand loop. Move or split that work
  while keeping valid pack references and the coarsest-first order.
- Done when: one dense primitive's finer cuts do not monopolize
  frame-boundary preparation and an independent base still advances.
- Related: std.prism.geometry.013, std.prism.streaming.116

### std.prism.streaming.130 — Keep deferred pack reads independent of working-directory changes

- Evidence: opening a world or disk-backed HLOD pack by relative
  path reads its catalog from the current directory and retains the
  relative spelling for later ranges. Changing directories before
  prefetch can put otherwise valid meshes into a terminal read failure.
- Next: open a world pack and an HLOD level from relative paths,
  change to a directory without those files, then prefetch with spare
  GPU memory. Preserve an absolute backing path from the opening
  operation, including descriptors returned by a disk cook.
- Done when: deferred ranges still read from the opened pack after
  a directory change and an actually missing pack reports its failure.
- Related: std.prism.streaming.047

### std.prism.streaming.131 — Preserve frame preparation overlap for inactive HLOD reserves

- Evidence: reserving HLOD table capacity creates a mesh
  streaming controller before a cell is mounted. Early frame
  preparation treats controller existence as active streaming,
  so it gives up overlap even when there are no cell loads.
- Next: profile an overlapped readback view with an empty HLOD
  reserve and compare its frame dependencies before and after
  reservation. Apply the same check after retiring the last cell.
- Done when: empty reserves keep frame preparation overlapped,
  and pending changes still publish at a safe frame boundary.
- Related: std.prism.streaming.003, std.prism.streaming.078

### std.prism.streaming.132 — Prepare streamed geometry buffers off the frame thread

- Evidence: Vulkan captures mesh copies for a worker, but the
  frame-boundary upload still calls `createGeometry` before
  it can record those copies. Vertex, index and extra streams
  create and bind native buffers synchronously, including the
  first slice of a large incremental delivery.
- Next: profile native buffer creation and binding separately
  from copies when a large cold mesh becomes ready. Prepare
  destination buffers on a device worker and keep their memory
  reservations visible to the admission policy.
- Done when: ready mesh arrivals no longer wait on native
  buffer creation in the frame admission window, and cancelled
  or superseded allocations retire without publishing geometry.
- Related: std.prism.streaming.003, std.prism.streaming.099

### std.prism.streaming.134 — Reclaim retired streamed image memory before service goes idle

- Evidence: Vulkan sends retired streamed images to an image worker
  for native destruction. Their memory and descriptors are reclaimed
  only during a subsequent collection. The service predicate omits
  that second phase, including when a device memory cap is enabled.
- Next: replace one streamed texture under a Vulkan cap, hold its
  destruction worker and continue service without rendering. Release
  the worker after the last upload and observe the memory commitment
  and descriptor reclamation.
- Done when: service remains available through final reclamation,
  the committed bytes fall and the renderer can then settle.
- Related: std.prism.streaming.028, std.prism.streaming.104

### std.prism.streaming.135 — Keep a texture tail through recoverable native allocation failures

- Evidence: the image preparation worker stores native creation
  failures as text. Admission receives a generic error where it
  handles only a streaming memory budget refusal. A transient
  Vulkan allocation failure while raising detail can stop service
  even though the old texture is still drawable.
- Next: inject one recoverable native allocation failure when a
  coarse resident texture requests detail. Preserve the failure
  kind and route pressure through the existing retry or trim policy.
  Include a device-loss control.
- Done when: the tail stays bound, detail can arrive once
  allocation recovers and device loss is still reported.
- Related: std.prism.streaming.021, std.prism.streaming.066

### std.prism.streaming.138 — Keep short residency plans moving beside large mesh header batches

- Evidence: validating mesh headers, building image and mesh
  plans, and preparing cluster admissions all use one executor.
  The mesh header job can run its entire batch before a queued
  image plan begins, even when the image's first mip is ready.
- Next: hold a large batch of cold mesh headers and complete a
  small independent image read. Profile the queued and running
  times separately and split header work or isolate its lane
  while retaining bounded planner ownership.
- Done when: a small ready tail can advance during bulk header
  preparation, and cancelled headers still release their leases.
- Related: std.prism.streaming.003, std.prism.streaming.129

### std.prism.streaming.139 — Reuse the single-image path during HLOD prefetch

- Evidence: tracking required texture roles now allocates a
  temporary image hash table for the first image in each cell.
  Cells using one already-active atlas therefore allocate and
  release a table even though they start no new image request.
- Next: count allocations while prefetching many cells that
  share one atlas. Keep the first image inline and aggregate
  its required roles before allocating a table for other images.
- Done when: single-image cells avoid the temporary table, and
  a texture used for both BaseColor and a secondary slot
  always retains its required role.
- Related: std.prism.streaming.078, std.prism.streaming.084

### std.prism.streaming.140 — Record opening stream completion during continuous frame requests

- Evidence: overlapped frames can now publish streamed assets
  at handover. The view records the opening settlement marker
  only from its idle service poll or while waiting on a shared
  target. Continuous readback requests can finish uploading
  without either path recording when the opening settled.
- Next: profile a cold scene with continuous non-picking
  readback requests and check whether it records settlement
  after the last publication. Include an idle-poll control and
  preserve the requirement for a first presentation.
- Done when: the opening trace records its streaming milestone
  promptly in both presentation paths and pending work does not
  produce an early milestone.
- Related: std.prism.streaming.003, std.prism.streaming.104

### std.prism.streaming.142 — Recover a failed mesh level without deleting cache files on the frame thread

- Evidence: a failed packed level reaches
  `MeshStreaming.levelsFailed` while the planner holds the loader
  batch. It calls `Cache.remove` before restarting the load. That
  performs synchronous filesystem deletions in the writable local
  tiers and takes the cache mutex. The preparation clock is only
  checked between deliveries.
- Next: inject a level read failure and delay cache deletion while
  another visible mesh is ready to publish. Move invalidation and
  any conditional file removal off the frame thread and out of
  the loader batch, preserving a replacement published meanwhile.
- Done when: slow cache cleanup no longer delays presentation or
  unrelated delivery, and the recovered level replaces the
  failed result without removing a newer pack.
- Related: std.assets.008, std.prism.streaming.034

### std.prism.streaming.143 — Skip traced material uploads for geometry-only HLOD mounts

- Evidence: `appendHlodBatch` reuses existing material indices,
  but `RayScene.appendStreamedCatalog` calls
  `materialsDirty.markAll` even for a batch containing no material
  records. The next `publishStreaming` rewrites the entire traced
  material array after timed transfer admission, once per frame
  with a mounted batch.
- Next: mount a region in small steps beside a large resident
  material table and measure the bytes in `stream traced materials`.
  Preserve new and edited material updates while skipping the
  rewrite for a geometry-only append.
- Done when: an HLOD append that reuses materials uploads no
  traced material bytes, and mounts with new materials and streamed
  texture updates still publish their records.
- Related: std.prism.streaming.078, std.prism.streaming.114

### std.prism.streaming.145 — Reuse Vulkan command pools across streaming batches

- Evidence: each recorded streaming batch creates a Vulkan
  command pool and allocates a command buffer, then destroys
  the pool when released. Many small mesh and mip deliveries
  repeat those driver calls even though recording is serial
  and at most four batches are in flight.
- Next: count pool creations for successive single-delivery
  batches and test reusing slots on the stream executor after
  the corresponding timeline value completes. Exercise drains
  and submission failures.
- Done when: driver allocations scale with concurrent batches
  instead of total deliveries, and resets never touch commands
  still in use.

### std.prism.streaming.147 — Preserve visible Bistro geometry through the first cold camera turn

- Evidence: the left hedge loses coverage in a Windows High
  capture from the scooter during the cold turn. The warm run
  keeps it with GPU occlusion both enabled and disabled.
  Aggregate cold counters show 648 of 1068 visible meshes
  awaiting drawable geometry, which cannot identify whether
  individual hedge and pavement primitives are awaiting their
  first draw or losing an already drawn representation.
- Next: trace the first submitted draw and each subsequent
  change of representation by primitive for the left hedge
  and nearby pavement. Compare identical camera poses and
  record classic draw, page draw, pipeline readiness, eviction
  and culling decisions when coverage disappears.
- Done when: under the same cold camera route, each already
  drawn, still-visible primitive keeps coverage while its
  replacement streams or cooks, without a frame-path wait.
- Related: std.prism.geometry.021, std.prism.geometry.083,
  std.prism.geometry.084

### std.prism.streaming.148 — Deliver cooked assets before slow cache persistence completes

- Evidence: the mesh and texture decoders write the cooked
  result to the cache before returning their drawable payload.
  Publication writes each local tier synchronously and may
  then run eviction. A finished payload waits for disk work,
  and a busy cache can occupy every dedicated decode worker
  while other visible bases wait to decode.
- Next: delay local writes or eviction after a raster payload
  has been produced and trace readiness for that payload and
  an independent small mesh. Bound background persistence
  and track its acknowledgement separately from drawable data,
  including paged levels that must reopen the committed pack.
- Done when: completed raster payloads and unrelated decodes
  can advance during slow cache writes, and the paged path
  only reopens a published pack.
- Related: std.prism.geometry.013, std.prism.streaming.061

### std.prism.streaming.149 — Keep explicitly activated meshes when their last cell leaves

- Evidence: renderer cell references cover demand from every
  controller, but they omit demand issued directly through
  `setMeshStreamingActive` and `setImageStreamingActive`.
  Releasing the last cell deactivates both assets. In a native
  Release reproduction, removing a hidden cell dropped the
  mesh's draw and its BaseColor while the explicitly activated
  instance remained in the same world. Both stayed absent
  across subsequent frames until explicit reactivation.
- Next: track direct activation and cell ownership separately
  and update residency from the combined demand. Test a
  visible world instance beside a hidden cell using the same
  mesh and image, and release the two claims in both orders.
- Done when: releasing one claim leaves the other drawable,
  and releasing the final claim retires both resources.

### std.prism.streaming.150 — Restore a paused texture tail after a refused mip downgrade

- Evidence: a memory-budget refusal during `publishImageDrops`
  releases the entire image and swaps in placeholder bindings.
  With priority zero the image becomes paused, so subsequent
  plans cannot restore the tail although the mip budget promises
  to retain it. A temporary allocation refusal can therefore
  remove an existing texture indefinitely.
- Next: start with a visible KTX2 texture containing fine mips
  and its tail. Pause it and lower the budget, refuse the smaller
  replacement once, then restore allocation headroom while it
  stays paused. Preserve the old texture where it fits, or
  recover the tail without treating that as a fine-mip request.
- Done when: the temporary refusal cannot strand a paused
  texture on a placeholder and hard memory limits still hold.
- Related: std.prism.streaming.037, std.prism.streaming.135
