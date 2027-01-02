# Prism streaming and cooking

Mesh and texture residency, demand, virtual texturing, texture cooking, and background asset delivery.

[Prism backlog](std.prism.md)

### std.prism.streaming.001 — Stream resources by priority, with mipmaps and levels of detail

- Tags: #feature #optim #design #memory #gpu #startup #image #archive #3d #streaming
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
  BC1 to BC5 within 8, the 3 percent Direct3D allows a decoder (an RTX 4050 is up to 5 apart),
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
  replaces those threads behind the same interface. DirectStorage on PC, Xbox Velocity and PS5
  need device-targeted pack requests (std.assets.013) and device-side lifetime and synchronization
  (std.prism.streaming.154). On the GPU, a streamed texture is reallocated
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
  runtime's `helpUntil` before the pool started computed an underflowed home list (a safe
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
- Stage 4 GPU option: the opt-in base-level cooker encodes with `Pixel.GpuTextureEncoder`, in mode 6,
  reads its blocks back on a loader worker and falls back to CPU encoding. An isolated Sponza prototype encoded all 704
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
  `compileShaders` still turns the compiler off. `PipelineDesc.fallback` names stages drawn while
  those of `shaders` cook: when no tier holds the stages and a tier holds the fallback's, the
  device builds the pipeline from the fallback at once, queues the real stages on its cook
  thread (an `Executor` of its own, so the cook never runs on the frame), which compiles them
  and builds the pipeline with the format variants the handle gained meanwhile (it reads only
  state the device never changes after opening), and the next `submit` swaps it in under the
  same handle; a variant drawn after the cook started sends it back for that variant first.
  Destroying the pipeline cancels its cook; closing the device waits for them. With the compiler off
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
  that lets a device without a compiler key its lookups. Without scenes it holds about 120 shaders,
  3 MB, baked in 7 s on lavapipe. Sync is kept by a test rather than by review: `shaders.swg`
  bakes the set in the test itself and requires that a device without a compiler draw a textured
  material from it with zero compiles, so a renderer change that leaves a pass outside the bake
  fails there. A stale shipped set degrades instead of breaking: lookups miss, and a device that
  compiles compiles, one that does not fails the pipeline with the reason.
- Measured (stage 4b shaders, prismbench `-load Decoded` 640x480 on lavapipe, 4 shared cores,
  median of three; the renderer's own cook cache warm; the first frame excludes the upload):
  | Scene | Run | Device and renderer | First frame | Compiles (blocking) | Fallback, swapped |
  | --- | --- | --- | --- | --- | --- |
  | FlightHelmet | cold, empty tiers | 236 ms | 867 ms | 24 (24) | 0 |
  | FlightHelmet | warm local tier | 123 ms | 924 ms | 0 | 0 |
  | FlightHelmet | baked set, compiler off | 46 ms | 900 ms | 0 | 4, 0 |
  | FlightHelmet | baked set, compiler on | 120 ms | 802 ms | 8 (0) | 4, 4 after 483 ms |
  | Sponza | cold, empty tiers | 255 ms | 1002 ms | 24 (24) | 0 |
  | Sponza | warm local tier | 124 ms | 1073 ms | 0 | 0 |
  | Sponza | baked set, compiler off | 48 ms | 1001 ms | 0 | 4, 0 |
  | Sponza | baked set, compiler on | 124 ms | 1072 ms | 8 (0) | 4, 4 after 718 ms |
  With the external compiler measured here, on lavapipe the compiles move the device and renderer
  creation by about 110 ms, 75 ms of which loaded its library, and the first frame by less than its
  noise: the frame is lavapipe's pipeline creation and the texture work. Each scene
  draws 4 material permutations: cold, they compile on the frame; with the baked set, none
  does, they draw neutral (untextured) for 0.5 to 0.7 s, then swap.
- Stage 4b remaining: a scene cooked ahead of time by a tool through `Cook.Graph`; a cold start
  could stream the source while hashing it instead of hashing before the lookup; the
  pipeline cook
  layer (`VkPipelineCache` by device identity, design in std.assets.001); compute pipelines and
  the renderer's fixed passes have no fallback, so a cold start without the baked set still
  compiles them where they are created.
- Stage 6 (Linux done): `Streaming.FileSource` takes `FileSourceOptions` (`backend`
  `Automatic`, `Threads` or `Ring`, `threads`, `queueDepth`) and answers `backend()`. On Linux it
  creates an `io_uring` ring of its own (raw `io_uring_setup`/`io_uring_enter`, both queues in one
  mapping, bindings in `std/linux` `linux.io_uring.swg` and `sys.eventfd.swg`; kernel 5.6 and
  later, checked through the reported features) driven by one I/O thread
  (`src/assets/streaming/filesource.linux.swg`): `submit` only queues the batch and writes an eventfd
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
  the push constant `ForwardPush.levelFade` holds the incoming share (positive for the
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
  level's error times the instance's largest scale (`ForwardPush.casterOffset`, applied in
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
  6. Batched OS I/O: the Windows I/O ring, fixed buffers and direct reads by default in
     std.assets.002. GPU-targeted pack reads and platform integration are in std.assets.013
     and std.prism.streaming.154.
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

- Tags: #feature #optim #memory #gpu #image #3d #streaming
- Progress: A scene material can bind a cooked virtual base-color map. A bounded atlas and
  page table hold its 128 × 128 useful texel pages. The shader blends adjacent mips and
  follows resident ancestors. The mip tail stays pinned. Explicit page loads can replace an
  unpinned layer after its graphics and compute users retire. The atlas uploads both normal
  planes before it publishes their mapping. Only pipelines for bound materials compile
  virtual sampling. Masked virtual maps use hardware coverage in software visibility frames.
  Materials using the same stable pack version and layer capacity share its atlas, page table
  and resident pages. Each binding keeps a separate shader feedback ID range. Compatible
  distinct base-color packs can also share their physical fine layers with `shareFinePages`.
  Each pack keeps its own pinned tail and page table. A shared-cache pack places all its
  block-aligned tail pages in one layer and uploads them together. An eviction clears its
  former owner's mapping and invalidates the dependent materials. Replacement accounts for
  the prior readers of every atlas using that cache.
- Evidence: The 8K R8 fixture uses 208,896 bytes for its nine-layer software GPU atlas and
  page table. It loads and replaces a fine page within that allocation. Raster fixtures
  compare the coarse, fine and authored colors. A held Graphics and Compute replay checks
  that an attempted replacement changes neither the mapping nor the wait counter. In the 32-binding
  fixture, sharing one RGBA8 pack uses 995,840 recorded device bytes instead of 31,866,880,
  or 995,704 Vulkan bytes instead of 31,862,528 on llvmpipe. An unbind keeps the allocation
  live for the other materials, and a replaced file uses a new atlas. Repeated demands for
  a shared one-layer cache publish only one replacement. Two distinct 1,024 × 512 RGBA8 packs
  use 1,494,016 device bytes with dedicated atlases, 1,411,072 with one shared fine layer
  and separate tail layers, and 388,096 with packed tails on the software device. Vulkan
  on llvmpipe used 387,832 RGBA8 bytes versus 1,493,752 dedicated bytes, and 97,528 BC7
  bytes versus 374,008 dedicated bytes. After an eviction the first pack samples its own
  tail and the second samples its new fine data.
  A gated Vulkan replay confirms that a pending reader of one atlas samples its old page
  while a different atlas queues its replacement. All packed tail levels and fractional
  blends match the dedicated atlas, and repair of a damaged tail page preserves the other
  levels.
- Next: Compare fixed-cache bytes, sampling cost and visible misses to ordinary textures in
  std.prism.validation.036. Keep small maps on the direct whole-mip path.
- Done when: a scene whose textures exceed GPU memory several times renders without visible
  blur at the camera, within a fixed texture memory budget.
- Related: std.prism.streaming.001, std.prism.streaming.018, std.prism.streaming.019,
  std.prism.streaming.162, std.prism.streaming.163

### std.prism.streaming.003 — Take the rest of the streaming integration off the frame thread

- Tags: #optim #concurrency #gpu #3d #streaming
- Evidence: opening the Bistro exterior streams 337 MB of mesh levels and 1.35 million proxy
  triangles into the traced scene. Vulkan reads prepared texture packs into mapped upload buffers.
  Geometry uploads count payload bytes and advance large meshes in pieces. Proxy workers convert
  snapshots of the source geometry. CPU array growth, compaction and these snapshots can still
  move a large amount of data on the frame thread.
- Windows High cold scooter route at `2beef33551`, without capture or Vulkan validation:
  383 measured frames at 26.6 fps, 65.6 ms at p99 and a 106.2 ms maximum.
  One `traced scene update` call occupied the Prism Device thread for 47.3 ms.
  The longer transfer events span asynchronous work. Attribute the CPU time to
  proxy insertion, compaction, and snapshot preparation before changing the budgets.
  At `8d1bcfe63c`, 387 frames averaged 34.0 fps and took 78.4 ms at p99,
  with a 107.4 ms maximum. Traced scene update still reached 46.1 ms.
  All mesh and texture decode scopes ran on their dedicated loader threads.
- Later cold reproductions reached 17.1 fps at `c18c4f05cd` and 16.6 fps at
  `b39825ae33`. The latter reached 69.0 ms in traced scene update. A control
  with only the cook sharing change reversed gave 16.6 fps. Rebuilding the
  Prism sources from the original 34.0 fps revision gave 18.1 fps. During
  that control the RTX 4050 Laptop GPU was at full utilization and 1260 MHz
  in P3. The driver also reported active software power and thermal limits
  during the session. The same Prism sources produced 34.0 and 18.1 fps
  under the two sets of runtime conditions.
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
- CPU proxy compaction: reserve storage from the live spans and copy each geometry block
  before rebasing its indices. In a paired CPU replay of 1,600 proxies and 1,411,200
  triangles, retiring half the proxies takes a median 7.17–7.42 ms across two runs, down
  from 17.27–25.20 ms. The append batches still have spikes when resident arrays grow.
  The replay isolates CPU array work. Focus queries are checked through a pending Vulkan
  publication as well as an out-of-order proxy compaction.
- CPU proxy array growth: Vulkan reserves larger arrays on the renderer and copies the
  resident prefix on a worker during the batch's coalescing interval. The old geometry
  stays available until the new storage is ready. Retirement still runs if its staged
  proxy is withdrawn. In a paired llvmpipe replay of a 24 MiB vertex-array growth, the
  longest service call at a 16 ms interval falls from a median 15.93–26.98 ms to
  8.14–9.46 ms. Both paths publish in a median of three calls. Elapsed publication is
  43.99–45.56 ms against 50.36–61.38 ms before. An unpaced drain control reduced peak
  service time while increasing elapsed publication. Native validation covers retained
  geometry, withdrawal, teardown and subsequent publication.
- Large proxy compactions also build their replacement geometry on a worker. Primitive
  offsets change at the publication boundary, and CPU focus continues to read the old layout
  through compaction and transfer. In a paired llvmpipe replay compacting 24 MiB of vertices
  at 16 ms polling intervals, the median longest service call falls from 11.13–13.57 ms
  to 3.72–3.88 ms. Median publication moves from 32.18–34.61 ms to 38.14–55.68 ms. Native
  validation checks a published focus view, successful replacement and teardown while
  compaction is pending.
- Large streamed proxies let the worker convert the ready loader delivery directly. The
  worker releases its handle before simplification and hierarchy construction. Outstanding
  loans charge the whole delivery and use up to an eighth of the applicable staging budget.
  Other proxies still take a snapshot. In two pairs of CPU replays with 24.75 MiB of
  decoded geometry, median staging time falls from 3.14–3.33 ms to 17–20 µs and the
  median time to a built hierarchy falls from 11.96–13.37 ms to 9.52–9.57 ms. The
  renderer waits for any remaining loans before resetting its mesh loader.
- For Vulkan proxy appends over 8 MiB, a worker copies and rebases data in reserved
  array slots. Their published counts advance after the copy completes. In paired
  llvmpipe replays of a 524,288-triangle proxy polled at 16 ms, the median longest
  service call drops from 19.67–29.29 ms to 11.97–18.24 ms. Median publication moves
  from 53.99–64.18 ms to 55.83–71.91 ms, with a median 3.5–4 service calls versus
  three before. Native validation covers the published prefix, withdrawal during
  the copy, and rebasing for a later successful append.
- Captured replacements of the traced node, triangle and vertex buffers allocate storage
  without an initial clear. The retained prefix and the new range are both written before
  publication, and further appends initialize spare capacity before using it. In two pairs
  of paced llvmpipe replays of the 524,288-triangle proxy, median preparation before
  submission falls from 3.66–6.94 ms to 45–48 µs. The median longest service call falls
  from 6.76–7.33 ms to 0.09–0.65 ms and median publication from 58.12–94.12 ms to
  35.63–52.10 ms. Vulkan validation checks byte-for-byte readback of all three used
  ranges after appending, and shader reads across vertex descriptor boundaries.
- Next: measure between-graph publication on a hardware device, isolate the worst driver calls,
  and move dedicated allocation retirement off that path while keeping it charged through
  completion. Write classic mesh deliveries into mapped buffers from the loader. Size the traced
  CPU arrays from the proxy levels of the headers or split them into fixed pages. Cook the proxy
  hierarchies with the levels.
- Next: separate device-side visibility readback polling from CPU demand measurement. Batch
  image and mesh measurement from a versioned visibility snapshot on a worker and use the latest
  compatible demand at admission. Measure frame time and time to full detail during camera
  movement, including a scene change while a measurement is pending.
- Done when: no frame of the Bistro opening spends more than 5 ms of the frame thread on
  streaming, measured from `prism.view.frameStats` jobs in Swag Scope, and a frame can submit
  while the next demand sample is still being measured.
- Related: std.prism.streaming.001, std.prism.141

### std.prism.streaming.018 — Measure separate residency for color and data uses

- Tags: #optim #rendering #image #3d #streaming
- Progress: mixed texture cooks store separate data and linear-light color mips, with
  linear alpha and shared base bytes. The mixed recipe has a distinct cache key.
  The checker yields data code 128 and color code 188 on cold and warm Vulkan loads.
  Odd extents match separate cooks byte for byte, and authored KTX2 levels are preserved.
- Next: compare memory and upload costs when the two roles of a shared streamed image
  have different screen footprints. Evaluate independent eviction and reacquisition.
- Done when: each use can keep the level it needs without forcing the other use to hold it.
- Related: std.prism.streaming.001

### std.prism.streaming.019 — Preserve cutout coverage in cooked mask mips

- Tags: #bug #rendering #image #3d #streaming
- Evidence: The texture cook selects the nearest attainable coverage at each fixed material
  cutoff. One cutoff uses alpha rescaling. Several cutoffs share an ordered remap of filtered
  alpha. An image-space pattern splits ties when needed, offset per tile to resist aliasing
  as the view moves. Zero padding stays clear. The cook uses RGBA8
  if BC7 changes which texels pass any cutoff. The recipe keys the set of cutoffs separately
  from ordinary opacity, including for two images of the same source.
  Animated material opacity and alpha cutoff use coverage targets across the byte range,
  so an interpolated pose keeps the same chain. Vertex alpha, opacity maps and blended
  materials use ordinary alpha filtering.
  Eagerly uploaded decoded images use the same coverage adjustment when on-demand texture
  cooking is enabled. Supplied block-compressed chains retain their authored mip levels.
  The Vulkan moving chart stays within two percentage points of 25% authored coverage with
  point sampling inside each mip, including when adjacent mips are blended.
- Evidence: when a cooked mip splits equal alpha values at a single cutoff, moving the more
  common rank toward the cutoff retains the point classifications and improves trilinear coverage.
  In the moving chart at 960 x 540, past the first mip transition at cutoff 0.5, the mean
  coverage error against the authored 25% falls from 13.91 to 1.43 percentage points. At cutoffs
  0.25 and 0.75 the new chain has errors of 1.30 and 1.73 points in that interval.
  A matched fence panel goes from 11.31% to 24.46% visible coverage for a 21.875% source.
  Four alternating 28-frame lavapipe runs per scene at 960 x 540 measure median GPU times
  of 30.18 to 34.82 ms on the fence and 46.10 to 44.01 ms on the fern route. The two
  fern baseline run medians span 44.51 to 49.53 ms.
- When masks use nearest texels and blend mip levels, tied alpha values sit symmetrically
  around a single cutoff. A linear texel filter for any mask use keeps the weighted cook.
  The two recipes have distinct cache keys. In the 17-frame Vulkan motion chart, the
  maximum coverage drift falls from 19.43 to 0.92 percentage points for both decoded
  and streamed images. The six measurements of the linearly filtered sparse-mask chart
  match the previous cook exactly.
- Next: Check the first transition from the authored level and compare anisotropic sampling
  on leaves, fences and hair cards. Measure visible area, shadows and ray hits, including
  atlas padding. Target under two percentage points of mean coverage drift.
- Done when: masked silhouettes retain representative coverage as
  mips change and blended materials preserve their intended opacity.
- Related: std.prism.streaming.001, std.prism.materials.003

### std.prism.streaming.061 — Reuse verified source reads on cold cook misses

- Tags: #optim #3d #streaming
- Evidence: when the source index has no digest, the lookup
  reads the range to compute the key. A subsequent miss reads
  that range again for cooking and verifies it before publishing.
- Progress: Graph cooks also verify source bytes against the digest used to build their key.
  A source replaced between keying and reading fails the cook before any pack is written.
  The next cook can publish the replacement under its own key. Packed lookups share digest work
  within the same mounted source. Two mounts with the same resource name and range can produce
  different cook keys, while duplicate requests within either mount still share their read.
- Progress: A mounted mesh with one unencoded range can hand its verified staging read
  to the cold cook. Pending lookups use at most one eighth of the smaller applicable
  staging budget. Hits and cancellations release the retained read. If a pack is
  replaced while the lookup awaits delivery, its already verified bytes can cook
  under the original mount's key. A new mount hashes the replacement under its own key.
- Progress: A CPU texture cook can also use its local file range from a cold hash request.
  The loader reserves room before retaining bytes and falls back to the block hash under
  pressure. A worker checks the source stamp again before using the retained bytes.
  Replacement while the cook is queued triggers a fresh file read and prevents publishing
  the replacement under the old key. The cook releases the snapshot once it owns the pixels
  and any authored blocks.
- Measured: A cold raw mesh range went from two source reads to one and from 61,536 to
  30,768 bytes read, with a 96,304-byte peak loader staging charge in both runs. A cold
  512 × 512 BMP went from 2,097,260 to 1,048,630 source bytes read. Its cooked pack was
  byte-identical across both paths, with a 1,398,124-byte peak staging charge in both runs.
- Next: Extend reuse to ordinary mesh file ranges, multi-range or encoded packed meshes
  and the Vulkan encoder lookup. Preserve source generation checks and the bounded fallback.
- Done when: a cold miss reuses verified ranges within the
  staging budget, and each pack still names the bytes cooked.
- Related: std.prism.streaming.047, std.assets.001

### std.prism.streaming.098 — Retry recoverable asynchronous hardware proxy build failures (done)

- Tags: #bug #robustness #gpu #3d #streaming
- Outcome: If Vulkan refuses memory before submitting a proxy batch, each still-resident
  proxy can retry once with its existing geometry and bottom level. Withdrawn or replaced
  builds retire with the failed recording. A second refusal for the same proxy releases its
  inputs and reports the original typed Vulkan result.
- Validation: A native command-pool allocation failure leaves a queued proxy eligible and
  releases a withdrawn neighbor. The next batch publishes the original bottom level. Two
  consecutive failures retire the exhausted build while the published neighbor stays usable.
- Related: std.prism.streaming.097, std.prism.gi.164


### std.prism.streaming.109 — Avoid queue-wide waits for independent asset uploads

- Tags: #optim #concurrency #gpu #image #3d #streaming
- Evidence: Vulkan asset uploads used to wait for every earlier submission on another queue.
  The other queues still wait for the newest submitted transfer so a later bindless reader sees
  its data.
- Progress: batches that initialize private buffers and unaliased image levels from internal
  staging or loader-written upload ranges can overlap earlier work on other queues. Overwrites,
  placed images and copies of live data retain their waits. A submission test with two other
  queues observed zero incoming waits for a new batch and two for a mixed batch. Native Vulkan
  validation checked the uploaded image, preserved copy and replacement contents.
- Next: trace a fresh image upload and disjoint buffer ranges beside a long compute pass on a
  device with multiple queues, then repeat with overlapping ranges and distinct queue families.
  Track first-use dependencies so later submissions that read unrelated resources can skip their
  wait too. Compare compute overlap, frame time and first-use latency.
- Done when: unrelated queue work can overlap the upload,
  and transfers that access published data remain correctly
  ordered with their readers and writers.
- Related: std.prism.streaming.003, std.prism.streaming.083

### std.prism.streaming.132 — Prepare streamed geometry buffers off the frame thread

- Tags: #optim #concurrency #gpu #3d #streaming
- Evidence: Vulkan captures mesh copies for a worker, but the
  frame-boundary upload still calls `createGeometry` before
  it can record those copies. Vertex, index and extra streams
  create and bind native buffers synchronously, including the
  first slice of a large incremental delivery.
- Fixed: incremental destinations that will be completely overwritten skip
  the inherited zero fill. The Vulkan regression reads back every vertex and
  index byte after interleaving a 512 KiB slice with an independent geometry.
- Measured: on Lavapipe, across seven warm replays, the median p95 for batches
  of four 2,949,216-byte destinations fell from 2.36 ms to 16.5 us with
  transfer capture. The single-destination p95 fell from 401 us to 4.4 us.
- Next: profile the remaining native creation, allocation and binding on a
  hardware Vulkan driver. If those calls still dominate frame admission,
  prepare destinations on a device worker and keep the reservations visible.
- Done when: ready mesh arrivals no longer wait on native
  buffer creation in the frame admission window, and cancelled
  or superseded allocations retire without publishing geometry.
- Related: std.prism.streaming.003, std.prism.streaming.099

### std.prism.streaming.139 — Reuse the single-image path during HLOD prefetch

- Tags: #optim #memory #3d #streaming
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

### std.prism.streaming.147 — Preserve visible Bistro geometry through the first cold camera turn

- Tags: #bug #investigate #rendering #startup #3d #streaming
- Evidence: the left hedge loses coverage in a Windows High
  capture from the scooter during the cold turn. The warm run
  keeps it with GPU occlusion both enabled and disabled.
  Aggregate cold counters show 648 of 1068 visible meshes
  awaiting drawable geometry, which cannot identify whether
  individual hedge and pavement primitives are awaiting their
  first draw or losing an already drawn representation.
- A repeat of the cold scooter route on Windows High at `dad182ba09`
  completed under Vulkan validation and SwagCapture. The sampled
  peak was 657 of 1136 meshes awaiting drawable geometry, and
  the recording still shows missing road and facade sections.
  A separate run without capture or Vulkan validation at
  `2beef33551` peaked at 500 of 1150 and ended at 0 of 147.
- On `8d1bcfe63c` the separate cold profile peaked at 153 of
  984 and ended at 0 of 147. In a SwagCapture run from the
  same scooter camera without Vulkan validation, the road
  was still flat in frame 60 while the HUD reported 757 of
  757 visible meshes streamed and material shaders were
  compiling. The pavers appear in later frames and the left
  hedge is visible as the camera passes it. The stream count
  alone does not establish when the road first draws.
- A cold pass in the stock GLB, using per-mesh LODs and cluster
  pages, still reported 237 of 1,084 visible meshes without a
  drawable base after 1,498 of 1,591 mesh cooks had finished.
  Track publication separately from decode and material readiness.
- Next: trace the first submitted draw and each subsequent
  change of representation by primitive for the left hedge
  and nearby pavement. Compare identical camera poses and
  record classic draw, page draw, pipeline readiness, repair
  state, eviction and culling decisions when coverage disappears.
  Replay the captured route with warm packs and cold pipelines, then cold packs
  and warm pipelines. Match stable primitive IDs to depth and material output for the
  road and hedge. Measure uncovered pixel-frames, frames at fallback detail and time
  from the first submitted draw to the first correctly shaded sample.
- Done when: under the same cold camera route, each already
  drawn, still-visible primitive keeps coverage while its
  replacement streams or cooks, without a frame-path wait.
- Related: std.prism.geometry.021, std.prism.geometry.084

### std.prism.streaming.153 — Read cooked mesh cluster pages into mapped upload buffers

- Tags: #feature #optim #memory #gpu #image #archive #3d #streaming
- Next: Compare raw mapped reads, ordinary raw staging and CPU Zstd at equal
  page coverage on physical storage. Count storage amplification, CPU bytes copied,
  mapped padding and p99 submission delay with cold and warm caches. Replace the
  source pack while a transfer is pending and exercise misaligned reads and fallback.
- Done when: eligible cluster pages reach the pool with identical bytes and
  draw results, with no CPU decompression or intermediate CPU copy into
  upload memory. Compare time to the first drawable cut, CPU streaming time
  and bytes read against the Zstd path with cold and warm file caches.
- Evidence: `CookOptions.rawMeshPages` stores the pool's final 16-bit-index pages
  as raw chunks under a separate recipe key. Vulkan can read into a mapped upload
  buffer, verify the chunk and page in place, and copy directly to the pool. The
  shared staging budget charges the mapped range until the last read or transfer releases it.
- Related: std.prism.streaming.040, std.prism.streaming.083

### std.prism.streaming.154 — Stream cooked mesh cluster pages into device memory

- Tags: #feature #optim #gpu #linux #windows #archive #3d #streaming
- Next: Submit a device-targeted read into a reserved pool range. Order the storage write
  after prior readers and make it visible to shader reads before publishing residency.
  Retire cancelled or failed ranges after the writer can no longer access them. Keep host
  reads available for classic LOD merges that consume page bytes on the CPU.
- Evidence: `ClusterPagePool.reserve` charges a range before its producer writes it.
  The host upload path uses the same reservation and returns its run if the write fails.
- Validate a single page from a cooked pack on each target before scaling up to scene streaming.
  - Windows PC: use DirectStorage buffer requests and GDeflate GPU decompression. Verify Vulkan
    can read the shared destination after the storage write, with correct fence and resource states.
  - Xbox Series X|S: use the GDK DirectStorage queue, native GPU destination and supported
    general-purpose hardware codec for mesh pages. BCPack applies to texture payloads.
  - PS5: use the SDK storage queue and hardware Kraken decompression into a GPU-visible
    range. Verify the SDK alignment, completion and memory visibility requirements.
- Done when: each target draws the same pages through its device path and the host fallback,
  and a failed or cancelled read never publishes a partial page. Compare the time to the
  first drawable cut, CPU streaming time, storage bytes and GPU time against the mapped
  upload path on each target.
  Report GPU decompression time and interference with concurrent rendering.
  Verify unsupported codecs, unavailable interop and device pressure select a working
  fallback. Keep identical camera and shadow coverage through a mid-stream switch.
- Related: std.assets.013, std.prism.streaming.153

### std.prism.streaming.157 — Bound the cost of making a dense cell visible

- Tags: #optim #memory #3d #streaming
- Evidence: [budgeted preparation](../bench/render-benchmark/reports/cooking.md#budgeted-dense-cell-activation)
  computes transforms and bounds while the cell is hidden and publishes its slots together.
  The forest replay shares the budget across incoming cells and keeps the outgoing level until
  its replacement is ready. The 100,000-placement steady replay brought the median peak down
  from 17.25 ms to 6.26 ms, with a staged p95 of 15.70 ms and p99 of 29.34 ms.
- Evidence: a follow-up paired replay reduced median slot publication from 5.13 ms to 3.68 ms
  with partitioned copies. Its four cold allocations finished in 10.17–13.49 ms. The warm
  publication p99 stayed near 39 ms in that replay.
- Evidence: a [draw-table replay](../bench/render-benchmark/reports/cooking.md#uploading-the-tables-after-a-burst-of-arrivals)
  takes the world from 100,000 to 200,000 placements before retiring the old cells. Bounded buffer
  headroom reduced median arrival upload time from 20.11 ms to 3.98 ms on the CPU backend.
  Software Vulkan measured 50.41 ms after the change, including 44.94 ms median hierarchy work.
- Evidence: a follow-up software Vulkan replay reduced median hierarchy ordering and rebuild
  time from 51.04 ms to 30.93 ms by ordering disjoint subtrees in parallel. The reference leaf
  memberships still agree and the rebuild itself remains over budget.
- Evidence: deferring dense hierarchy builds reduced the software Vulkan median arrival
  upload from 52.90 ms to 13.74 ms and its p95 from 149.36 ms to 103.20 ms. The GPU scans
  the current slots while the hierarchy rebuilds, then uses the new tree 2–4 frames after
  retirement. Peak sampled device bytes in use rose from 58.7 to 85.6 MiB, with 193 MiB reserved.
- Evidence: growing the Vulkan draw buffers now copies their unchanged prefix on the GPU.
  The paired arrival p95 fell from 102.48 ms to 42.57 ms. The median time to write draw
  records on growth frames fell from 25.62 ms to 0.20 ms.
- Evidence: retaining the change log through growth and preallocating the CPU mirrors reduced
  the paired arrival p95 from 74.82 ms to 20.50 ms. The median arrival with log growth fell
  from 50.99 ms to 2.29 ms.
- Evidence: waiting for a quiet update before taking the hierarchy snapshot and parallelizing
  draw record preparation brought the paired arrival p95 from 40.90 ms to 20.55 ms.
  The median first arrival fell from 16.70 to 3.58 ms.
- Evidence: across 120 Release arrivals with the updated code, the table upload measured
  3.79 ms at p50, 15.14 ms at p95 and 23.80 ms at p99. Five arrivals exceeded 18 ms.
  A separate diagnostic found CPU mirror and upload work in the remaining outliers.
- Evidence: reusing the hierarchy over unchanged slots during a burst reduced the llvmpipe
  culling median from 19.50 to 10.34 ms and its p95 from 36.75 to 21.05 ms. The GPU scans
  the new slots alongside the tree and switches to a full scan if the old prefix changes.
  The paired replay kept all 40 draw-table uploads under 18 ms after this change.
- Next: reduce the remaining publication outliers. Measure fallback culling, GPU handoff
  and residency on a camera teleport on a physical GPU.
- Done when: a burst, reversal, cancellation and teleport respect the configured preparation
  budget per frame, never expose a partial cell or a hole, and release all abandoned handles.
  Report activation p95/p99, time to visibility and peak overlapping bytes before and after.
- Related: std.prism.streaming.084, std.prism.geometry.084, std.prism.validation.019

### std.prism.streaming.162 — Cook independently readable virtual texture pages

- Tags: #feature #memory #image #3d #streaming
- Done: `Prism.Cook.VirtualTexture` cooks versioned packs of 128 × 128 useful texels per page.
  Each resource is an independent byte range. The descriptor preserves format, channel usage,
  wrap policy and gutter size. The reader can fetch the coarse tail directly, and retries an
  ancestor when a finer page fails. Existing whole-mip packs still use their original reader.
- Evidence: The 8K fixture cooks 4,096 finest pages and reads 128 dispersed pages and the tail
  from disk. Other fixtures cover odd extents, the three wrap modes, exact clamped BC blocks,
  color, scalar, alpha and normal planes, and recovery from a damaged last-column page.
- Evidence: Four, eight and sixteen gutter texels per side add 12.89%, 26.56% and 56.25% to full
  page storage before pack compression. On Prism's software sampler with a 16:1 footprint at
  seams and corners, the largest RGBA vector error against the full image was 0.15428, 0.00000170
  and 0.00000188 respectively. The default gutter is eight texels.
- Validation: 71 tests passed in both Release and Safe, and seven through Vulkan validation.
  llvmpipe returned the same samples at 1× and 16×, so the gutter decision uses the software
  sampler measurements. Hardware anisotropy remains to be measured with renderer page demand.
- Related: std.prism.streaming.002, std.prism.streaming.018, std.prism.streaming.019,
  std.prism.streaming.163

### std.prism.streaming.163 — Keep virtual page demand bounded across views and offscreen hits

- Tags: #feature #optim #memory #gpu #rendering #image #3d #streaming
- Progress: Opaque forward shading and visibility resolve report missing virtual base-color
  pages through a per-view, three-slot GPU feedback ring. Masked shadow casters and traced
  reflection hits use the offscreen partition. Each partition holds at most 1,024 IDs. CPU
  readback coalesces repeats and discards captures from previous camera or pack
  generations. Opt-in draws and explicit service calls issue worker reads in camera priority
  order, with up to 32 live requests (two offscreen) and four GPU publications per admission.
  Views in a batch share the budget. A changed view or pack invalidates its reads. The atlas
  retains its coarse fallback while a fine page is absent or damaged. Vulkan orders atlas
  copies behind earlier users on the GPU. Other backends defer while readers are in flight.
- Evidence: The GPU stress fixture submits 2,048 offscreen writes and preserves all 64
  main-camera writes independently. A real two-view draw delivers only each view's
  material pages and discards the readback after a camera reset or pack replacement. The
  Vulkan fixture captures camera and masked-shadow requests in both cascade and virtual modes.
  The delivery test fills the read limit, cuts one view and publishes only the four most sampled
  ready pages from the surviving view. An automatic draw refines its material without calls
  from the host, and a two-view batch ignores the first view's pre-cut feedback while leaving
  the second view's manual feedback available. A gated Vulkan reader keeps the old page while
  the replacement queues, and the next reader sees the new page. A separate GPU fixture
  holds a second timeline and confirms the upload waits for it even on a single-queue adapter.
  A slab visible only in a native traced reflection emits 234 samples for one offscreen page;
  publishing the page refines the reflection on its next draw.
- Next: Extend demand to other indirect hits, including coverage of virtual cutouts and traced
  glass. Prefetch adjacent pages under the same budget and track residency costs across the
  frames that share the atlas.
  Partition requests by producing view and generation before merging. Saturate
  feedback with one mirror and measure the main camera's coarsest visible misses.
  Test late feedback after atlas slot reuse and page eviction during a trilinear
  transition. Include table storage and both sides of any mapping swap in peak bytes.
- Evidence: Whole-level demand misses spatial sparsity. Screen-only feedback would also miss
  textures visible solely in a mirror or shadow.
- Done when: With two cameras, fast reversals, a cut and forced feedback overflow, no view
  samples another page or loses the coarse fallback. Track duplicate IDs, misses, overflow,
  arrival latency, evictions, wasted reads and GPU feedback time under a fixed byte cap.
- Related: std.prism.streaming.002, std.prism.streaming.162, std.prism.streaming.115,
  std.prism.validation.036

### std.prism.streaming.164 — Select normal and mask compression by shading error and bytes

- Tags: #optim #validate #memory #gpu #rendering #image #3d #streaming
- Next: Compare BC5 XY with BC4 Z, reconstructed Z, a reduced variance plane and variance folded
  into roughness. Test constant tilt, alternating slopes and animated normal scale. For color
  sweep the BC1 error cutoff against BC7, with separate cutout tests. Measure decode, upload,
  sample counts and rendered error per mip.
- Evidence: One complete 4K BC5 chain uses about 21.33 MiB plus 10.67 MiB for BC4 Z.
  texturecook.swg can reject BC1 for the entire chain when one level exceeds its channel or
  squared-error limit.
- Done when: Select a recipe only within stated angular, coverage, energy and flicker tolerances
  against uncompressed sources. Keep high-fidelity fallback and include the recipe in cache
  keys. Report cold and warm performance, device format support and final allocation.
- Related: std.prism.materials.043, std.prism.streaming.019

### std.prism.streaming.165 — Keep texture delivery within budget on devices without desktop BC formats

- Tags: #design #validate #memory #gpu #image #3d #streaming
- Next: Build a format matrix for native blocks, KTX2 transcoding and RGBA8 decode. On a target
  without BC compare ASTC and ETC2 delivery where supported. Separate offline pack size, CPU
  decode, worker contention, staging, upload and first usable mip for the same source assets.
- Evidence: The streamed compressed-level path in imagestreaming.swg may expand unsupported
  input to RGBA8. A 4K chain then needs 85.33 MiB compared with about 21.33 MiB for BC7.
- Done when: Publish the supported device and format combinations and measured crossover for
  adding a delivery variant. Verify sRGB, normal orientation, mask coverage and descriptor
  replacement against decoded controls. Unsupported inputs have a deterministic budgeted
  fallback.
- Related: std.prism.streaming.080, std.prism.streaming.164

### std.prism.streaming.166 — Reconcile resource lifetimes with physical memory

- Tags: #feature #test #memory #gpu #3d #streaming
- Progress: Vulkan allocation statistics reconcile committed, assigned, unassigned and
  retiring bytes per physical heap on the device owner, without polling the driver.
  Placed buffers and images count through their owning heap. The fixture checks that
  two buffers at one offset add one commitment, retirement preserves the assigned bytes,
  and collection restores the previous usage. A separate two-heap fixture verifies
  the dedicated and pooled paths and accounts for free bytes within the host pool.
- Validation: In the warmed fragmented-pool replay, median allocation and free cost
  per 16 KiB pair was 35.4 ns before accounting and 35.9 ns after,
  over 160 batches of 2,048 pairs per path. The Vulkan test retains the prior buffer
  across a slot replacement and reconciles the readback and the retirement counters.
- Next: Carry the load ID from decode through staging, destination reservation, submission,
  fence, publication, last use and destruction. Join logical mesh and image ownership to
  Vulkan block, heap, offset and size. Replay a cancelled upgrade and a replacement still
  referenced by an older frame.
- Evidence: File-read and decode spans share a load ID across coalesced requests.
  Vulkan heap statistics distinguish queued, submitted and reusable stream staging.
  Renderer.memoryReport reports logical residency. Device allocation counters also include
  unused ranges, upload buffers and deferred releases. Their peaks can occur apart.
- Done when: At every sampled instant reconcile unique committed blocks with live ranges,
  pending and retiring ranges, padding and free space. Count shared and aliased ranges once.
  Attribute the difference from driver telemetry and show peak contributors at the same
  timestamp. Verify tracing overhead and a return to the expected idle owners after teardown.
- Related: std.prism.streaming.010

### std.prism.streaming.168 — Derive pressure from the heap an upload can use

- Tags: #optim #test #validate #robustness #memory #gpu #3d #streaming
- Progress: An allocation refused by a local heap can try another heap compatible with its
  memory type mask and chosen flags. A driver refusal of a pool block can also commit only
  the resource's aligned size. A two-heap dispatch fixture verifies that a 64 MiB image can
  reach its alternate heap and that a 4 KiB buffer fits after a refused 64 MiB commitment.
  The allocation limit, incompatible type masks and device-loss results remain enforced.
- Progress: Without driver budget telemetry, Vulkan reports each heap's tracked commitments
  by memory type. The streaming budget sees nonlocal staging on its own heap.
  A two-heap fixture holds a 64 MiB image and a 64 MiB upload pool with two live ranges.
  The previous fallback attributed 128 MiB to the local heap. The fixture now reports
  64 MiB on each heap.
  Releasing one upload retains the pool commitment. Releasing both and the image returns
  the two usage values to zero. Measured budgets still use the driver's values.
- Classic mesh streaming recovers from native Vulkan memory exhaustion during allocation
  and copy. A two-heap fixture denies the large mesh on its compatible heap while the
  aggregate budget still has room. Previously the driver error escaped the streaming
  service and blocked the queued reader. The smaller mesh now becomes resident first,
  and the large mesh reopens its source after the updated memory sample arrives. Staging
  falls from the refused large delivery to 880 of 1,760 bytes, then returns to zero.
- The Vulkan allocator reports the heaps that refused its allocation. A parked classic
  mesh records the headroom on those heaps. With measured budgets it retries when one
  of them gains room. In the two-heap replay, 128 MiB of headroom on the unrelated
  heap leaves the mesh parked. The mesh begins reading again when the compatible heap
  gains 128 MiB at the original aggregate budget. Without measured budgets, retries
  also use tracked commitments and the existing logical budget signals. The renderer
  reads the heap mask through Gpu's portable allocation error API.
- Next: Restrict an image and a mapped buffer to different memory types. Compare aggregate
  headroom with compatible heap headroom and record sample age, intervening commitments and
  per-heap refusals in the streaming scheduler.
- Evidence: DeviceMemory sums local heaps. StreamingScheduler samples measured budgets
  asynchronously at intervals of at least 100 ms. An older sample may outlive several frames.
- Done when: Replay an external allocation between sample and submission, a stalled query
  and a driver without measured budgets. Avoid repeated impossible admissions, retain
  drawable bases and resume when pressure clears. Verify shared RAM is counted once on
  integrated hardware and the configured Vulkan allocation limit remains enforced.
- Related: std.prism.streaming.166

### std.prism.streaming.170 — Bound aggregate host memory during concurrent asset preparation

- Tags: #optim #memory #concurrency #3d #streaming
- Next: Simultaneously import a scene, cook geometry and BC textures, load world cells and
  retain ready deliveries. Test two renderers with different cook limits. Trace process
  reservations, loader arenas, working arrays, mapped ranges and retained source files.
- Evidence: Cook limits estimated work across participants to the smallest configured
  allowance and sampled host headroom. Each GPU streaming scheduler shares a 256 MiB
  staging allowance across its mesh and image loaders, charging the full allocated block
  for a live arena-backed read even when the requested range is unaligned.
- Progress: two 64 MiB staging reservations and a 96 MiB cook held 224 MiB
  concurrently in a native replay. Inactive mesh and image loaders now release
  free staging immediately and return borrowed blocks when cancellation completes.
  The replay's reusable staging fell from 128 MiB to zero after release, and RSS
  fell from 301,596 to 203,284 KiB. A Vulkan world-unload regression frees the
  10,551,296 image staging bytes formerly retained. With a 64 MiB staging
  allowance shared between the two loaders, the same native replay held
  160 MiB concurrently and sampled 236,024 KiB RSS. A denied Vulkan
  texture allocation still lets the mesh base become resident and the
  texture resumes once memory is available. Cook and other renderers
  still have independent admission.
- Done when: Enforce a declared shared admission policy with bounded progress for a single
  oversized request. Report private committed bytes, RSS or PSS, page faults and admission
  wait p99 under pressure. Release one consumer mid-decode and verify no deadlock, double
  charge or growth across three identical load and unload cycles.
- Related: std.prism.streaming.040, std.prism.streaming.161

### std.prism.streaming.171 — Measure Vulkan fragmentation under Prism allocation churn

- Tags: #optim #validate #memory #gpu #3d #streaming
- Progress: A failed first-fit search records the largest free range in that block.
  Larger requests can skip the block until a free range grows. The bound is independent
  of alignment, and coalescing widens it before the next allocation.
- Validation: In a simulated two-block replay with 8,192 holes of 4 KiB in the first
  block, each allocation/free pair reuses a range in the appropriate block. Across
  80 warmed batches of 2,048 pairs per size, median cost per pair for 16 KiB fell from
  8.14 µs to 35 ns, and for 1 MiB from 8.15 µs to 35 ns. The respective p95 fell
  from 9.53 to 0.076 µs and 9.97 to 0.079 µs. The 4 KiB control stayed near 3.1 µs
  and peak commitment stayed at 128 MiB. A smaller-cap test verifies that alignment
  changes and coalescing both make a formerly skipped block eligible again.
- Next: Replay mesh, texture, staging and readback allocations from a recorded fly-through.
  Interleave long-lived small allocations with requests just below, at and above 32 MiB
  for a 64 MiB block. Repeat under a smaller explicit cap and noncoherent alignment.
- Evidence: VulkanMemory uses separate linear and image blocks, first-fit free ranges
  and dedicated allocations from half a block. Empty blocks can retire after the last user.
- Done when: Report used and committed bytes by type, largest compatible hole, allocation
  count, search p99, retirement delay and denials. Compare size classes or lifetime grouping
  against first fit on the same trace. Keep a change only with lower cost or peak memory
  and identical resource contents after reuse, including independently flushed uploads.
- Related: std.prism.streaming.010, std.prism.streaming.079, std.prism.streaming.166

### std.prism.streaming.172 — Scale publication work with the remaining frame time

- Tags: #optim #validate #concurrency #gpu #rendering #3d #streaming
- Next: Match the device queue and caller wait spans to presentation. Split publication
  into admission and driver work, then correlate it with transfer completion and proxy
  builds. Compare the current window with one based on frame slack and outstanding bytes
  at 30, 60 and 120 Hz. Measure interactive, fixed-step and service-only paths separately.
- Evidence: A capture records the caller wait, the device queue interval and worker
  publication independently, including polls between frames. The 3 ms limit is checked
  between publications and covers 9%, 18% and 36% of those frame intervals.
- Done when: Report p50/p95/p99 wait and frame times, missed presentations, bytes admitted
  and oldest visible base age. Lower tail latency without permanent starvation or longer
  time to useful detail. Preserve deterministic fixed-step output under repeated replays.
- Related: std.prism.streaming.003, std.prism.streaming.050, std.prism.streaming.109,
  std.prism.streaming.157

### std.prism.streaming.173 — Measure the cost of the last mile from demand to visible pixels

- Tags: #test #validate #gpu #rendering #image #3d #streaming
- Next: Join the physical load IDs on successful texture, mesh and page publication to
  demand generations and stable draw identities. Trace pipeline readiness, first submission,
  depth contribution and shading at requested detail. Distinguish culled, genuinely occluded,
  placeholder, failed, coarse and correctly shaded samples. Compare a fixed resident
  reference with repeated resident and streamed Bistro frames.
- Evidence: imageSettled includes failures. The [Bistro samples](../bench/render-benchmark/reports/bistro-convergence.csv)
  at frame 895 show MAE 1.5908 for stream and 0.1641 for repeat against resident. Aggregate
  color error alone cannot identify the missing stage.
- Done when: Explain sampled outliers by stable primitive, material and view. Publish time
  to first coverage and target detail, uncovered pixel-frames, visible mip deficit and
  temporal error before and after resolve. Match camera, shadow and reflected cutouts
  during replacement and distinguish intentional budget reductions from failed delivery.
- Related: std.prism.streaming.115, std.prism.streaming.147, std.prism.geometry.112,
  std.prism.validation.036

### std.prism.streaming.174 — Decide when to merge reads or bypass the file cache

- Tags: #optim #validate #linux #windows #archive #3d #streaming
- Next: Replay identical pack offsets on local SSD and slower storage with threaded
  FileSource, available io_uring modes and Windows batched reads. Use aligned and
  unaligned 4 KiB, 64 KiB, 256 KiB and 1 MiB ranges. Separate cold storage, warm OS
  cache and warm packs after GPU eviction. Check priority and cancellation on each backend.
- Evidence: Threaded Linux combines adjacent cached ranges within the existing publication
  limit. A warm tmpfs replay reduced read and seek calls from 110,800 to 4,400 with the
  same bytes delivered. Page-cache bypass still needs a physical storage comparison.
- Done when: Record actual backend, physical and useful bytes, CPU per MiB, faults,
  queue depth, p99 latency and first drawable time. Choose defaults from measured
  crossovers on local SSD and slower storage. Preserve byte identity, priority and
  cancellation for every surviving consumer, including short reads and backend fallback.
- Related: std.prism.streaming.026, std.prism.streaming.047, std.prism.streaming.153,
  std.prism.streaming.154

### std.prism.streaming.175 — Bound cold-cache work when shared storage stalls

- Tags: #test #validate #robustness #startup #archive #3d #streaming
- Fixed: shared lookup, metadata and range workers report completed file reads before a
  full 4 MiB transfer block is ready. A metadata worker shares only its progress state.
- Measured: on a read-only local FUSE mount, a 9 MiB pack with continuous 150 ms reads
  timed out at 650 ms before the fix. With 200 ms reads, raw and Zstd-envelope copies and
  in-place reads completed in 1.91 to 2.80 seconds without timing out. Halting after 6 MiB
  failed both routes with one timeout, no local entry and no remaining memory reservation.
  A Linux FIFO control serves an unrelated local hit during the stall and installs the
  recovered pack after retry. The cache suite covers truncated packs and disk limits.
- Progress: Releasing the last loader request cancels its pending cache lookup and releases
  the decode slot. FIFO replays released the slot and blocked read worker in 36 to 41 ms
  against a 1,200 ms inactivity timeout, preserved an unrelated local hit, and retried the
  same shared entry without an offline interval or a leftover reservation.
- Next: Attribute bytes and time to verification, recooking and publication on a physical
  share. Replace the authoring source during verification and repeat with adaptiveLocal,
  an explicit disk limit and a free-space reserve varied independently.
- Done when: Attribute bytes and time to metadata, verification, transfer, recook and
  publication. Preserve a valid previous entry on failure, remove abandoned temporary
  files and respect read-only tiers. Verify bounded cancellation and successful retry
  with the current source, without delaying unrelated visible requests.
- Related: std.prism.streaming.047, std.prism.streaming.061, std.prism.streaming.064,
  std.prism.streaming.084

### std.prism.streaming.176 — Detect when even the active texture tails exceed the budget

- Tags: #design #test #memory #gpu #rendering #image #3d #streaming
- Next: Exercise two competing cameras under a physical heap cap that cannot fit
  the active tails. Compare whole tails and virtual parents at equal physical commitment.
- Evidence: At one layer, before device alignment, each such tail takes 21,872 bytes
  in BC7 or 87,380 in RGBA8. Ten thousand cost about 208.6 or 833.3 MiB. The planner
  accounts for tails before allocating finer levels. A refused base keeps its ready delivery
  and remains pending for idle service. When the base working set exceeds the budget, that
  image retries after four plans.
- Progress: Image streaming counters expose the active tail bytes, the minimum
  including whole images and the deficit against the current image budget. The
  planner reserves the floor first and skips finer candidates when there is no
  space for them. A 10,000-image replay verifies BC7 and RGBA8 delivery, shared
  color and data uses and odd BC5 extents with a BC4 plane. Across 56 warmed
  samples, median planning time below the minimum fell from 731 to 311
  microseconds. The Vulkan idle-service fixture preserves the tail without
  extra reads and regains mip zero when the budget grows.
- Done when: Expose the true floor by delivered format and the resulting deficit.
  Define admission and fallback for an impossible working set. Retain valid color,
  normal and alpha samples, bound repeated reads and recover detail when demand falls.
  Compare whole tails and virtual parents at the same physical commitment.
- Related: std.prism.streaming.002, std.prism.streaming.070, std.prism.streaming.162,
  std.prism.streaming.165

### std.prism.streaming.177 — Predict arrivals without starving visible bases

- Tags: #optim #validate #gpu #rendering #3d #streaming
- Next: Compare current priority with time-to-visibility estimated from trajectory and
  measured read, decode and upload latency. Allocate a bounded speculative share after
  visible bases. Replay turns, stops, reversal, HLOD handoffs and teleports with a second
  view travelling in the opposite direction. Cancel obsolete generations.
- Done when: Report useful prefetch fraction, bytes never drawn, rereads, oldest waiting
  base, time below requested detail and p99 frame time at equal memory limits. Adopt
  prediction only where visible misses fall without regression on abrupt cuts or
  starvation of the other view. Preserve a usable parent across every handoff.
- Related: std.prism.streaming.042, std.prism.streaming.087, std.prism.streaming.119,
  std.prism.geometry.111

### std.prism.streaming.178 — Coordinate persistent render memory with streaming headroom

- Tags: #optim #design #validate #memory #gpu #rendering #3d #streaming
- Next: During a dense upload alternate 1080p and UHD internal sizes with one, two and
  four views. Toggle aliasTransients and asynchronous compute independently. Attribute
  simultaneous peaks to live graph intervals, old and replacement heaps, histories,
  visibility, fog, virtual shadows, ReSTIR, particle pools, poses and ray structures.
- Evidence: RenderGraph aliases eligible single-queue resources by kind. Pool retention
  spans three unused frames and a replaced heap can coexist with its successor.
- Done when: Reconcile graph statistics with physical peaks through resize, view removal
  and GPU retirement. Define a pressure order and recovery hysteresis for optional
  resources. Verify valid history resets, no alias hazards or lost bases, and no repeated
  stream eviction cycle during resolution oscillation. Report frame and quality costs.
- Related: std.prism.streaming.166, std.prism.postprocess.023, std.prism.gi.105,
  std.prism.shadows.020, std.prism.geometry.114, std.prism.geometry.120

### std.prism.streaming.179 — Exercise memory pressure from cold start through idle recovery

- Tags: #test #validate #robustness #memory #gpu #rendering #3d #streaming
- Next: Extend the functional and Vulkan memory budget cases with one deterministic trace.
  Hold a cluster transfer, admit a classic LOD and a texture, cut the budget while a
  decode is live, cancel one replacement and stop drawing. Continue service alone, then
  restore headroom and resume the same view. Inject a failure at each handoff separately.
- Done when: At 100%, 75%, 50% and 25% of measured working set, report unmet floors,
  denials, retry counts, simultaneous RAM and device peaks and frames to regain detail.
  Require no invalid binding, silent failure, stranded reservation or loss of the previous
  drawable representation during replacement. On integrated and discrete GPUs compare
  telemetry enabled and fallback modes. Separate cold runs from A/B/B/A runs with 120
  warm-up and 600 measured frames, fixed packs, trajectory, internal size and driver.
- Related: std.prism.streaming.166,
  std.prism.streaming.173

### std.prism.streaming.180 — Cook textures on the GPU when the waiting batch pays for it

- Tags: #optim #gpu #image #streaming
- Next: measure a cold cook of a large scene, Intel Sponza, with CPU BC7 alone, the device alone and
  the measured choice, and how it splits between decoding, mips, encoding and disk. `EncodeChooser`
  compares one encode with another: it does not count the processor time that the device frees for
  decoding, which can make the device worth taking at equal durations.
- Done when: with separate cold caches, a large scene reaches full detail sooner than with CPU BC7 on
  an integrated and a discrete GPU, a single texture is never slower, frame times during the cook stay
  within their budget.
- Evidence: on a machine with a GPU, the side is chosen per texture from measured durations, for level zero of opaque
  images only, on a second device opened after 100 ms of CPU encoding. Encoding 2048 texels takes
  10 ms on an i7-13700H, 4.9 ms on an RTX 4050 Laptop and 10.8 ms on an Iris Xe.
- Related: std.pixel.image.105, std.pixel.image.106, std.pixel.image.107, std.prism.streaming.164

### std.prism.streaming.181 — Show GPU cooked blocks before they are read back

- Tags: #optim #gpu #image #streaming
- Next: encode on the render device's compute queue and copy the blocks from the output buffer straight
  into the BC7 texture. Read them back later, at low priority, for the cook cache.
- Done when: a cold texture becomes visible without waiting for a readback, its later pack holds the same
  blocks, and losing the readback leaves a cache miss and no damaged pack.
- Evidence: the blocks go to the host and come back to the device before their first use.
- Related: std.prism.streaming.180, std.prism.streaming.173

### std.prism.streaming.182 — Encode the pages of virtual textures in GPU batches

- Tags: #optim #gpu #image #streaming
- Next: gather the BC7 pages that `Prism.Cook.VirtualTexture` encodes one by one, gutters included, into
  one source buffer and dispatch them together. Pages have one size, so buffers and groups are fixed.
- Done when: an 8K resource cooks its pages with a bounded number of submissions, each page equals its
  separate encode, and a failed batch falls back to the CPU without rewriting the pages already written.
- Evidence: the 8K fixture has 4,096 finest pages, each a separate CPU encode.
- Related: std.prism.streaming.162, std.pixel.image.105, std.pixel.image.106

### std.prism.streaming.183 — Size texture cook reservations by peak live workspace

- Tags: #optim #memory #image #streaming
- Evidence: `reserveTextureCook` charges twice the input size plus 32 bytes per source
  pixel, or 48 for separate linear and sRGB mip chains. At 4096 × 4096 this reserves
  512 or 768 MiB before input. These are estimates. One RGBA8 level takes 64 MiB.
  A cold Swag Scope run on the isolated Electric Dreams rotten stump reserved up to
  2.64 GiB across cooks. Two visible textures waited. All twelve images settled
  at 240 MiB on the GPU. Device residency does not measure CPU scratch.
- Evidence: an already decoded mask reserves 32 bytes per pixel as one workspace before
  admission. If even one workspace cannot fit the configured or host budget, its placeholder
  stays pending indefinitely. A borrowed `Renderer.upload` additionally needs an owned pixel
  snapshot and fails if that cannot be reserved; `uploadOwned` and views retain their scene.
- Next: Trace live allocations through source staging, decoder, conversion, filtering,
  block encoder and asynchronous pack publication. Separate borrowed ranges from copies.
  Use the peak of overlapping phases for each path. Transfer the remaining charge to
  queued writers and release scratch promptly. Keep bounded coarse previews and retries.
  Make decoded mask filtering and delivery incremental so at least one cook can advance
  with a smaller working set, without executing any cook on the caller. Admit all cooks that
  fit concurrently; a temporary shortage must not force synchronous work or permanent waiting.
- Done when: Compare measured and reserved peaks, admission waits, frame p99 and time to
  first preview and final mip on 4K and 8K inputs including masks, normals and split
  chains. Preserve output bytes and enforce the process budget under concurrent cooks.
- Related: std.prism.streaming.170, std.prism.streaming.180

### std.prism.streaming.184 — Remove the last fixed maxima of virtual textures and stream batches

- Tags: #optim #gpu #memory #streaming
- Evidence: the decoders, the read threads, the staging memory, the packs that wait for the disk and the bytes that a
  frame uploads follow the processors, the free memory and the measured copy rate of the device. Two fixed maxima
  remain. The feedback buffer of a view names 1,024 pages
  (`VirtualFeedbackCapacity`), a size that the shaders share. Four transfer batches can be in flight
  (`VulkanDevice.StreamBatchesInFlight`), whatever their size.
- Next: size the feedback buffer from the output resolution. Measure on a discrete device whether a fifth transfer batch is ever needed.
- Done when: no fixed number caps the work on a faster machine, and frame times while pages load stay within budget.
- Related: std.prism.streaming.180, std.prism.streaming.183

### std.prism.streaming.185 — Make the removal of a failed cooked pack hold under load

- Tags: #test #windows #streaming
- Evidence: `renderer.cookrecovery.swg:337` failed once in `batches -bc release --workers 2 --module std/prism` on
  Windows ("the failure of an old pack only removes that pack") and passed seven times alone. `removePack` gives up
  silently when the delete fails, which Windows does while another handle is open; the handle is not identified.
- Next: report which of the two iterations fails and the error of the delete, then run the batches until it repeats.
- Done when: the test cannot fail from the load of the machine.

### std.prism.streaming.186 — Make the file source test hold under load

- Tags: #test #windows #streaming
- Evidence: `filesource.swg:555` failed at line 593 once in `batches -bc release --workers 2` on Windows and passed
  alone (14 of 14). The cause is not identified.
- Next: read what the assertion at line 593 depends on, then run the batches until it repeats.
- Done when: the test cannot fail from the load of the machine.

### std.prism.streaming.187 — Make the cooked mesh levels test hold under load

- Tags: #test #windows #streaming
- Evidence: `renderer.meshlevels.swg:199` failed at the assertion of line 192 (the publication of the cooked levels)
  once in `batches -bc release --workers 2` on Windows and passed three times alone (20 of 20).
- Next: report what the wait for the publication gave up on, then run the batches until it repeats.
- Done when: the test cannot fail from the load of the machine.
