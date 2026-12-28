# Prism scene import and asset cooking

Import fidelity, project dependencies, incremental builds and delivery. Use FBX, glTF and USD
fixtures as controls for equivalent Prism scene data. Use saved native files and measurements from
the authoring application for rules specific to each format. GoZ transfers an individual sculpt
mesh. Multi-subtool ZBrush documents require a separate format decision.

## Shared importer work

### std.prism.import.001 — Describe visible omissions after a successful import

- Tags: #conformance #diagnostics #3d
- Evidence: a Blender comparison scene loses collection placements, a curve, an evaluated
  subdivision surface, animated camera and light properties, and a linked roughness value with an
  empty `ignoredExtensions` list. Maya skips many unrecognized DAG and DG forms. GoZ reports
  masks, creases and levels that cannot be read from its mesh transfer.
- Evidence: Scope exposes a structured Unreal report for dependencies, approximations and
  substitutes. Unhandled visible classes, some failed component reads and an empty scene still
  need attributed reasons. [Unreal reporting work](app.scope.model.md#appscopemodel017--report-visible-omissions-and-their-causes-in-unreal-previews)
- Next: mark each of those supported fallbacks or rejected features at the point that detects it,
  distinguish visible omissions from irrelevant editor metadata, and keep the remaining scene.
  Expose severity, source location, replacement and visible effect through a shared host report.
  Compare permissive preview and strict build policies on missing rigs and materials.
- Done when: fixtures exercise one unsupported feature and one missing dependency per codec.
  Each retained scene has an actionable report identifying the source object or resource.
- Related: app.scope.model.003, app.scope.model.017, std.prism.193, std.prism.194

### std.prism.import.002 — Carry image decode budgets through deferred texture loads

- Tags: #bug #streaming #memory #3d
- Evidence: the shared `Ply.TextureLoader` used by Maya, Blender and GoZ passes pixel and decoded
  byte bounds to eager decodes. Under a 16-pixel cap, two 64×64 GoZ maps are omitted by the eager
  loader and registered by the deferred loader. A Maya case reproduces the same discrepancy.
  The whole-file streaming decoder calls `Pixel.Image.decode` with its defaults.
- Next: carry the effective pixel and decoded byte limits into image requests and cache admission.
  Check the resulting texel footprint, including transcodes and conversions such as GoZ relief.
  Replay whole files, embedded ranges, warm packs and block transcodes with identical limits.
  Check combined decoded and temporary bytes across concurrent images.
- Done when: the same texture under an undersized budget produces the same safe fallback on
  eager loading, deferred loading and a warm cache. An admitted image renders in all three paths.

### std.prism.import.003 — Bound the cost of importing dense scenes

- Tags: #performance #memory #stress #3d
- Evidence: the three codecs construct their triangle buffers eagerly. Blender can inflate a
  complete compressed file before building geometry, and Maya retains sparse source data before
  emitting corner-expanded buffers. A local 2.1-million-triangle GoZ reached roughly 580 MiB
  peak RSS in the Release import probe.
- Next: measure parsing, tessellation, partitioning and depth/texture preparation separately.
  Extend budget and cancellation checks to expensive loops that precede output checks.
  Evaluate deferred buffers or an incremental cook where the source provides stable ranges.
  Include parser, archive expansion, geometry snapshots, simplification and pack writes in the
  process peak. Measure cancellation latency within one mesh containing thousands of primitives
  and time until reservations return without another frame.
- Done when: a reproducible density series measures time and peak RSS for raw and compressed
  inputs, shared placements and image sidecars. Over-budget imports and cancellations leave
  no partial scene. Repeat the dense-scene checks in Scope on a supported renderer.
- Related: std.prism.streaming.040, std.prism.187

### std.prism.import.004 — Grow a reproducible native scene conformance corpus

- Tags: #test #conformance #stress #3d
- Evidence: the maintained cases cover small authored Blender 3.4, 4.3 and 5.3 scenes,
  a Maya 2023 binary rig, and GoZ mesh and map records. Large generated cases can check importer
  invariants and cost. Native files are needed to distinguish format differences from generator errors.
- Next: record source provenance, versions, use rights, reference counts and sampled transforms.
  Select Maya FOR4 and FOR8 scenes with different topology and attribute layouts, Blender files
  with old and current SDNA schemas and compression, and GoZ transfers from multiple exporter versions.
  Add paired Khronos glTF, composed OpenUSD and evaluated FBX controls for axes, pivots, UVs,
  instances, skin weights and animated morphs. Cover OBJ, COLLADA, 3DS, STL, PLY and 3MF units,
  colors and dependencies with small fixtures.
- Done when: small focused cases exercise each supported representation and limit. Larger
  production and generated scenes can be reproduced or loaded from a local corpus, with
  triangle, attribute, material, pose and resource-cost checks. Keep large files outside Git.

### std.prism.import.005 — Represent native skinning methods beyond linear blends

- Tags: #feature #conformance #animation #3d
- Evidence: Maya dual-quaternion and blended skinning and Blender Armature Preserve Volume use a
  different deformation from Prism's linear skinning. The importers report their approximations.
- Next: compare identical weighted twists in Maya, Blender and the Prism reference renderer.
  Define the scene data needed for a deformation method and optional per-vertex blend weights.
- Done when: the same twist at the same poses matches the reference deformation within a
  documented tolerance, including nonuniform scales and mixed methods. An unsupported renderer
  names the approximation it uses.
- Related: std.prism.025

## Maya ASCII and Binary

### std.prism.import.006 — Resolve Maya binary instances, skinning, and local scene references

- Tags: #feature #conformance #3d
- Evidence: binary node creation reads the first parent. A secondary ASCII DAG path of a
  skinned shape displays the bind geometry and reports the missing deformation. A local
  reference probe retains one of two expected placements with no omission notice.
- Next: find a native binary file with saved extra parents and decode those links into the
  shared DAG traversal. Give skinned paths bindings that place the deformed geometry in
  each instance's space. Resolve local scenes with a bounded resolver and retain reference
  edits for supported transforms and material bindings.
- Done when: paired native files preserve distinct transforms and shading bindings for the
  same shape, including material slots identified by instance number. At two poses a joint
  deforms all skinned paths in the correct spaces. Nested references preserve namespace
  and edit order. A missing or cyclic reference reports its path and preserves independent
  geometry.
- Related: std.prism.import.005, std.prism.import.007

### std.prism.import.007 — Preserve affine and joint placement in Maya rigs

- Tags: #bug #conformance #animation #3d
- Evidence: the transform reader handles TRS, pivots, shear, rotate axis, joint orientation and
  rotation order. It drops `offsetParentMatrix` and segment scale compensation. Animation on
  a sheared node is explicitly skipped.
- Next: compare Maya world and bind matrices for a short stepped rig using each of these
  operations. Carry the supported operations through hierarchy and animation sampling.
- Done when: world matrices and deformed positions agree with the reference at rest and at
  intermediate poses for negative and nonuniform scales, pivots and mixed affine transforms.
  Remaining approximations identify the affected node.

### std.prism.import.008 — Preserve Maya polygon attributes in both encodings

- Tags: #feature #conformance #3d
- Evidence: ASCII reads the first UV and color sets. Binary skips its stored normal table and
  only reads the first UV set. The importer reconstructs normals from edge hardness. Polygon
  holes cause an import error.
- Next: decode locked corner normals, named UV sets and face-varying RGBA in the shared mesh
  writer. Route inner rings into a triangulator that can preserve holes.
- Done when: paired native files agree on normals, face-corner colors, both texture UV sets
  and the visible hole. Add a nearly flat or self-intersecting face to separate geometric
  cleanup from indices that are invalid in the file.

### std.prism.import.009 — Recover visible Maya geometry from common shape sources

- Tags: #feature #conformance #3d
- Evidence: Maya construction history can carry polygon spheres, cylinders with cap layouts
  beyond a single triangle fan, and planes in binary files. Curves, NURBS, smooth preview,
  creases and cache-backed geometry also lack an import path.
- Next: reconstruct the remaining cylinder cap layouts, polygon spheres and binary planes
  with stable face IDs for bindings. Reuse Prism's curve, NURBS and subdivision geometry for
  authored shapes and define a policy for cache-backed and evaluated geometry.
- Done when: standalone and skinned procedural inputs import in both encodings. Native samples
  for curves, a NURBS patch and smooth preview match reference topology and bounds under the
  chosen tessellation. Remaining histories name what they need baked.

### std.prism.import.010 — Import Maya blend shapes and ordered deformer history

- Tags: #feature #conformance #animation #3d
- Evidence: the skin graph reads selected paths through a skin cluster, group parts and tweaks.
  It can substitute a stored original. Additional tweak payloads and multiple deformer stages
  can change the result, and blend shapes do not become Prism targets.
- Next: extract targets, in-betweens, weight channels and component masks from a saved linear
  blend-shape and skin stack. Distinguish deformer order and preserve original mesh bindings.
- Done when: a saved face rig matches Maya vertex positions at the base pose and between
  shape keys, with weights retained after triangulation and material splitting. Unsupported
  downstream deformers identify the affected mesh.
- Related: std.prism.import.005, std.prism.025

### std.prism.import.011 — Preserve Maya texture sampling and authored shader inputs

- Tags: #feature #materials #conformance #3d
- Evidence: a subset of Maya shaders and direct file/bump links maps to Prism. The placement
  parser uses repeat and offset and clamps when both axes are disabled. Nondefault texture UV
  bindings, per-axis sampling, tiled images and more complex shader graphs are omitted.
- Next: import per-slot UV names, independent wrap and rotation, packed scalar channels,
  color-managed texture roles and supported standard-surface and Arnold inputs. Resolve
  local project-relative paths and reuse the MaterialX and UDIM representations where they fit.
- Done when: paired Maya fixtures match sampled base color, roughness, normal and opacity
  on two UV sets, across a UDIM seam and under the authored wrap. Unavailable graphs and
  resources have an explicit usable fallback.

### std.prism.import.012 — Preserve Maya timeline composition and driven properties

- Tags: #feature #conformance #animation #3d
- Evidence: the baker creates a scene timeline from directly connected time curves and a
  limited unit-conversion chain. Animation layers, editor clips, driven keys, time warps and
  constraint or IK graphs are omitted. The schedule covers authored keys, which can miss
  repeated events on shorter channels along the clip.
- Next: match layered additive and override channels in a small native scene. Add the common
  driven and retimed paths that can be resolved without executing scripts. Compare weighted
  tangents, half-frame keys, steps and pre/post infinity against Maya.
- Done when: named clips preserve timing, layer blends and repeated events against reference
  samples. Unsupported evaluation graphs are identified and have a predictable bake path.

### std.prism.import.013 — Match Maya camera and light properties and environments

- Tags: #feature #conformance #lighting #3d
- Evidence: perspective and orthographic cameras, four light kinds, and selected optical and
  intensity tracks import. Film gate behavior across aspect ratios, additional animated light
  properties, aim graphs and dome or ambient lighting need broader coverage.
- Next: compare native projection and attenuation at two view aspect ratios in each encoding.
  Route supported exposure, color, angle, aspect and environment inputs through Prism's existing
  camera and light data.
- Done when: the test scenes reproduce the reference field of view, clipping, light direction,
  photometric falloff and a textured dome. Routes that require unavailable evaluation are reported.

## Blender

### std.prism.import.015 — Preserve Blender evaluated instance placements

- Tags: #feature #conformance #3d
- Evidence: vertex, face and particle duplication and Geometry Nodes can produce mesh
  placements absent from stored collection membership. The importer reports these
  evaluated instances as ignored.
- Next: compare saved files and their Blender dependency graphs to identify authored
  placements that can be reconstructed without simulation. Preserve geometry sharing
  and cap the number of placements. Specify a bake workflow for procedural placements
  that require Blender evaluation.
- Done when: a vertex or face duplicator matches the Blender dependency graph for mesh
  identity, placement count and world matrices. An animated example updates the
  affected placements. A scene using the bake workflow opens with matching placements.
- Related: std.prism.import.022, std.prism.import.023

### std.prism.import.016 — Preserve Blender split normals and named UV sets

- Tags: #bug #conformance #3d
- Evidence: the mesh builder reads the render UV set and face smoothness. It does not keep
  hard edge fans, custom corner normals or secondary UV sets. The audit grid with 263,169
  source points emits 1,048,576 positions for its UV/material partitions.
- Next: build normal fans from the sharp edge and custom normal data. Retain the UV sets
  referenced by materials and reuse an output vertex when its source point, fan and attributes
  agree.
- Done when: authored split normals and both UV sets match Blender on a mirrored hinge.
  The continuous grid shares vertices within genuine seams while retaining triangle counts
  and shape and skin vertex mappings.

### std.prism.import.018 — Translate Blender texture channels, mapping and samplers

- Tags: #feature #conformance #materials #3d
- Evidence: the importer reads constant Principled properties, base and emission image links
  and a normal map. A linked roughness value can silently become its constant input. Sampling,
  alternate UV sources, simple Mapping graphs and color-space roles are only partly represented.
- Next: preserve direct scalar links and channel packing, wrap and filtering, texture roles,
  named UV inputs and representable 2D transforms. Resolve packed, external and tiled images
  with explicit notices for unsupported procedural and sequence sources.
- Done when: the same packed and file-backed materials match sampled color, alpha, roughness
  and normals, including a named UV set and mixed repeat and clamp. Unsupported links retain
  a documented fallback and identify the affected channel.

### std.prism.import.019 — Compose Blender layered Actions and NLA strips

- Tags: #feature #conformance #animation #3d
- Evidence: the reader keeps source Actions as clips and selects the first layer and strip of a
  layered Action. It omits NLA trim, time mapping, repeat, extrapolation and blending.
  F-Curve easing and modifiers outside the current subset use an approximate fallback.
- Next: preserve Action boundaries and add a documented timeline composition for keyframe
  strips, including common easing and extrapolation. Bound baked samples for long sparse takes.
- Done when: independent Actions remain selectable, and offset, repeated and layered strips
  match Blender at reference frames and between them, with explicit notices for drivers and
  other unsupported evaluation.

### std.prism.import.020 — Animate Blender camera, light, visibility and material data

- Tags: #feature #conformance #animation #3d
- Evidence: the animation store binds Actions from Objects and shape keys and emits transform
  and weight tracks. The representative Blender scene loses lens and light energy Actions.
  Prism already has camera, light, visibility and material animation paths.
- Next: route camera and light datablocks through their static unit conversions, then bind
  supported stepped visibility and direct material properties.
- Done when: native clips preserve lens, clipping, color, energy and visibility at sampled
  frames, and animate an imported material property. The static scene retains its values for
  channels with no animation.

### std.prism.import.021 — Preserve Blender masked shapes and armature behavior

- Tags: #feature #conformance #animation #3d
- Evidence: only relative unmasked shape keys become position morphs. The armature reader
  reports limits for envelopes, masks, stacked modifiers, inheritance and constraints.
- Next: apply relative shape masks before corner remapping and read the authored armature
  modes that map to Prism's skin and transform data. Specify how to sample absolute shape keys
  and when normal offsets need to accompany the positions.
- Done when: masked shapes and a weighted armature compose correctly through UV seams and
  material splits at rest and at three poses. Unsupported constraint, IK or modifier results
  have a named bake path.
- Related: std.prism.import.005, std.prism.025

### std.prism.import.022 — Draw Blender non-mesh geometry and selected modifier output

- Tags: #feature #conformance #3d
- Evidence: the importer selects stored polygon meshes and skips loose points and edges,
  curves and other drawable object types. A subdivision test imports 12 cage triangles in place
  of 192 evaluated triangles without an omission notice. Objects parented to vertices or
  driven along a curve can also lose their evaluated placement.
- Next: carry loose geometry into `MarkSet`, tessellate authored curves and surface profiles
  with bounded resolution, and support a chosen subdivision subset. Use authored vertices
  and curve samples to recover supported attachment transforms. Distinguish native generated
  meshes, unloaded simulation caches, hair, volumes and Geometry Nodes from stored source data.
- Done when: the fixture renders loose marks and curve geometry and matches the supported
  subdivision result including crease boundaries. A vertex attachment and a path-driven object
  agree with reference placements. Remaining procedural geometry has a visible notice and a
  documented bake route.

### std.prism.import.023 — Resolve Blender scene dependencies and world data

- Tags: #feature #conformance #3d
- Evidence: the loader opens the saved scene and reports linked libraries as ignored.
  Blender world lighting and nonstandard cameras have incomplete representation. Three
  Assimp corpus files from Blender 2.49, 2.50 and 2.76 open in Blender and fail Prism with
  generic SDNA field or layout errors.
- Next: document the supported scene/header/schema pairs, and bound resolution of local linked
  objects and materials. Map an image-backed World to Prism's environment, and compare
  camera gate and area light shape and intensity against Blender.
- Done when: linked and nested local scene assets preserve sharing and overrides, unresolved
  libraries identify a source path, and named cameras plus a textured World match the
  documented projection and lighting. Validate older supported layouts with authentic files.
- Related: std.prism.import.004, std.prism.025

## ZBrush GoZ

### std.prism.import.024 — Recover and validate authored GoZ map sidecars

- Tags: #conformance #materials #3d
- Evidence: a portable relative path is matched by its exact spelling on Linux. An absolute
  exporter path falls back to a sibling filename. That lookup can still miss a moved sidecar
  whose spelling only matched on a case-insensitive volume.
- Next: define deterministic recovery for Windows and POSIX transfers, including matched
  case, duplicate basenames and inaccessible references. Compare the UV origin, polypaint
  and normal-map direction on genuine transfers from both platforms and a GoB round trip.
- Done when: moved bundles render the expected diffuse, normal and paint on a CPU reference
  and in Scope. Ambiguous case-folded names do not choose an arbitrary texture.
- Related: std.prism.import.001, std.prism.import.002, std.prism.import.004

### std.prism.import.025 — Open complete GoZ multi-SubTool transfers

- Tags: #feature #conformance #3d
- Evidence: the codec reads a single mesh transfer. GoZ exchange workflows can write multiple
  mesh files with a transfer list, whose parts share placement conventions.
- Next: use a verified authored transfer list to define the local bundle entry point, path
  handling, part labels, shared coordinates, and a unit and axis policy.
- Done when: a three-SubTool transfer opens as one scene with correct part placement,
  independent maps and polygroups. Duplicates, missing parts, aggregate budgets and
  cancellation are covered without requiring the exporter to run.

### std.prism.import.026 — Preserve GoZ mask, crease and subdivision information

- Tags: #feature #conformance #geometry #3d
- Evidence: the decoder names omitted masks, edge creases and subdivision levels. Numeric
  polygroups become material primitives, and source faces are triangulated for rendering.
- Next: identify how genuine transfers encode masks, crease strength, and the level included
  in the saved mesh. Preserve source group and mask membership across partitions and reuse
  crease-aware subdivision where the transfer has the required data.
- Done when: an authored mask is inspectable on all copies of its original points, and a
  creased example renders the reference boundaries with bounded subdivision. A transfer with
  insufficient data reports which sculpt operation remains omitted.
- Related: std.prism.194

### std.prism.import.027 — Preserve precision and scale in GoZ displacement

- Tags: #feature #conformance #materials #3d
- Evidence: texture-path displacement uses fixed 0.01 UV parallax and packs normalized scalar
  height into eight-bit RGB. The file path supplies no depth, neutral height or vector basis.
- Next: compare 16-bit and float scalar ramps with authored reference relief and carry their
  precision into the renderer. Provide explicit scale and neutral height when the transfer
  lacks them, and evaluate Prism's geometric displacement bake for a silhouette test.
- Done when: a measured scalar ramp and shared UV seams reproduce the reference depth within
  an agreed tolerance. Vector displacement has a verified producer-space contract and a
  matching fixture before it is treated as supported.

### std.prism.import.028 — Establish the supported native ZBrush document workflow

- Tags: #investigate #conformance #3d
- Evidence: the current GoZ codec opens transfers of sculpt mesh data. A Tool or Project can
  also carry SubTools, transforms, sculpt layers, subdivision history and application state.
- Next: check for a supported vendor bridge or a verified file contract for native Tool
  (`.ztl`) and Project (`.zpr`) data. Decide which native scene data needs an importer and
  which should arrive through a transfer bundle. Treat writing GoZ as a separate interoperability decision.
- Done when: the supported entry point is documented and demonstrated with appropriately
  licensed native examples and an independent geometry and SubTool inventory. Each additional
  native data category has a verified reference before implementation.
- Related: std.prism.import.025, std.prism.import.026

## Importer-independent virtual geometry

### std.prism.import.029 — Align cluster admission and verify dense scene reloads

- Tags: #conformance #streaming #geometry #stress #3d
- Evidence: decoded mesh admission excludes masked materials and material variants. The
  file-range path does not use those exclusions. Scope reloads during a large parsed scene's
  lookup, cook, publication and level upload still need an end-to-end pass.
- Next: compare identical decoded and deferred masked meshes and material variants. Verify
  texture alpha, shading and shadows before using a common admission rule. Cancel and reopen
  large native scenes during the successive stages in Scope.
  Exercise 1,535, 1,536 and 1,537 triangles through immediate, deferred and recooked paths.
  Compare picking IDs, page choice, coverage per sample and shadows after a variant switch.
- Done when: eligible inputs preserve matching surfaces and use cluster packs whether decoded
  or deferred. Reloads reclaim the abandoned cook workspace and fall back or restore the
  correct cached levels under a bounded GPU and CPU budget.
- Related: std.prism.import.003, std.prism.geometry.001, std.prism.geometry.051, app.scope.model.003

## Import scale, project dependencies and asset delivery

### std.prism.import.030 — Scale deferred glTF preparation with referenced attributes

- Tags: #optim #test #memory #3d #streaming
- Next: Generate GLB and external glTF grids of 1k, 10k and 50k separate triangles with distinct
  position, normal, UV and index views. Force deferMeshBuffers. Compare local pairs or
  generation-stamped scratch against document-wide remaps in deferPrimitive.
- Evidence: Two fresh u32 tables per eligible primitive initialize 4P(A+V) bytes cumulatively.
  At 50k primitives and four accessors and views each, that models 74.5 GiB of initialization,
  independent of peak RSS.
- Done when: Report initialized slots, allocations, RSS and time against merged and instanced
  controls. Scale with references touched. Preserve recipe identity and output for shared views,
  meshopt, Draco, fallback and cancellation.
- Related: std.prism.import.003, std.prism.006

### std.prism.import.031 — Decide GLB range loading before reading the entire root

- Tags: #optim #test #memory #3d #streaming
- Next: Compare Scene.load with only deferExternalAboveBytes against explicit deferral on a
  small JSON chunk with a large referenced BIN chunk. Test just below, at and above threshold
  with maxInputBytes between JSON and file size.
- Evidence: The range branch checks explicit flags before File.readAllBytes. Scope separately
  checks the root size before calling Prism.
- Done when: The threshold alone selects partial reads when eligible. Track actual bytes and
  verify identical diagnostics, bounds and final content for path, memory and mixed external
  dependencies. Charge all required eager data.
- Related: std.prism.import.030, std.assets.016

### std.prism.import.032 — Expose triangulation fallbacks that can change a surface

- Tags: #test #conformance #robustness #3d
- Next: Drive polygon.clipEars past MaxEarTests with concave faces. Include collinear, repeated,
  reversed and self-intersecting contours. Record which source face reached addFan.
- Evidence: A fan used after an impasse can fill the exterior of a concave polygon.
- Done when: Compare signed area, winding, per-corner seams and coverage against a trusted
  tessellation for simple polygons. Diagnose ambiguous geometry and allow strict cooks to reject
  lossy recovery.
- Related: std.prism.import.001, std.prism.import.004

### std.prism.import.033 — Preserve game references when reimporting a scene

- Tags: #feature #test #api #3d
- Next: Persist a mapping from logical asset and source subobject to stable host identity.
  Prefer authored IDs. Exercise duplicate and empty names, reordered nodes, rename, mesh splits,
  deletion and changed material slots.
- Evidence: Node.sourceIndex follows the imported document and Node.name can be empty.
- Done when: Unaffected placements, animation bindings and game overrides survive reimport and
  restart. Report ambiguous matches and removals explicitly. Never attach an old override to a
  different object by index.
- Related: std.prism.import.001, std.prism.import.034

### std.prism.import.034 — Resolve source dependencies through the game host

- Tags: #feature #test #api #3d #streaming
- Next: Define relative resolution, logical origin, revision, size, range reads and cancellation
  for a mounted project. Start with a glTF document in memory, external buffers and textures,
  then MTL, USD layers and GoZ maps.
- Evidence: Scene.decode takes a base directory for sidecars. Deferred requests can outlive
  initial parsing.
- Done when: Disk, archive and memory mounts yield equivalent scenes. Identical relative names
  in two roots stay distinct. Track missing optional resources so adding one invalidates
  affected results. Reject obsolete reads after remount.
- Related: std.prism.import.033, std.prism.import.037

### std.prism.import.035 — Include decoder compatibility in derived geometry keys

- Tags: #test #robustness #3d #streaming
- Next: Register Draco decoder A and then B for the same byte ranges. Give them different
  observable output under identical layouts. Exercise replacement between import and delayed
  decode and across cache restarts.
- Evidence: The glTF recipe identity records Draco presence. A registered decoder can replace
  the built-in implementation.
- Done when: Name the implementation and compatibility version in cook diagnostics. Incompatible
  outputs never share a hit. Unversioned extensions use an explicit safe policy. Verify local
  and shared tiers against a clean decode.
- Related: std.prism.import.034, std.assets.001

### std.prism.import.036 — Scale reverse dependency queries for shared project assets

- Tags: #optim #test #memory #3d #streaming
- Next: Benchmark ReverseIndex.build and affectedBy separately for stars, diamonds and deep
  chains at 1k, 10k and 100k readers. Compare indexed membership and an iterative worklist with
  addUnique and recursive collect.
- Evidence: For 10k distinct readers of one file the linear duplicate checks can each incur
  49,995,000 name comparisons per phase.
- Done when: Report build, update, query and memory costs. Return each affected asset once in
  stable order without quadratic scans or stack growth on deep chains. Verify edge removal and
  renamed inputs.
- Related: std.prism.import.037, std.assets.001

### std.prism.import.037 — Reconstruct the exact dependency closure of an imported zone

- Tags: #feature #test #3d #streaming
- Next: Trace one edit through model, external maps, skeleton, clips, material variants, shader
  stages, proxies and HLOD. Reconcile declared and discovered graph edges with renderer-specific
  mesh and texture cooks.
- Evidence: Cook.Graph records discovered dependencies but the renderer also produces assets
  through separate paths.
- Done when: For each edit compare incremental output with an independent clean build. Explain
  every invalidation. Test a new optional file, removed dependency, cycle and two equal-content
  assets with distinct provenance. Preserve both readers after deduplication.
- Related: std.prism.import.034, std.prism.import.036, std.prism.shaders.094

### std.prism.import.038 — Keep source revisions consistent through publication

- Tags: #test #robustness #concurrency #3d #streaming
- Next: Pause after SourceIndex lookup and before CookContext.read. Replace one sidecar, change
  a range during decode and repeat with equal sizes and preserved modification times. Use
  verifySources and a clean build as controls.
- Evidence: Source metadata lookup, digest calculation and consumption occur at different
  points.
- Done when: A published key always corresponds to the consumed revision. Retry or abandon stale
  work without exposing partial results. Confirm recovery after restart and concurrent edits on
  another worker.
- Related: std.prism.import.034, std.prism.import.037, std.prism.streaming.061

### std.prism.import.039 — Reproduce cooked outputs across build workers

- Tags: #test #validate #build #3d #streaming
- Next: Vary buildIdentity, cooker version, simplifier, target format and decoder independently
  on Linux and Windows. Audit raw structure bytes for padding, byte order and floating point
  differences. Compare 1, 2, 4 and 8 workers.
- Evidence: Mesh and texture recipes include the SWC build. Several mesh parameters use the
  bytes of native records.
- Done when: Report the changed key component and byte differences per product. Require
  identical artifacts within a declared compatibility class or isolate incompatible outputs.
  Measure unnecessary rebuilds and verify two publishers converge after a worker stops.
- Related: std.prism.import.035, std.prism.import.038, std.assets.015

### std.prism.import.040 — Bound pack construction and measure incremental patch cost

- Tags: #optim #test #memory #archive #3d #streaming
- Next: Compare Graph pack.finish with sequential publication for large outputs. Record peak
  RSS, temporary disk, index, aligned padding and payload for local, compacted, shared and
  shipped packs.
- Evidence: Chunks start at 4 KiB boundaries. A 1 KiB stored chunk uses a quarter of its stride
  before the next aligned chunk.
- Done when: Preserve descriptors and independent reads across cancellation and restart. Measure
  regrouping by zone against random reads and teleport latency. Publish changed, transferred and
  installed bytes after editing one material and one cell.
- Related: std.prism.import.039, std.assets.006

### std.prism.import.041 — Install and play a zone without authoring inputs

- Tags: #feature #test #build #3d #streaming
- Next: Build a per-target zone manifest of mandatory assets, approved fallbacks, ranges and
  versions. Install only that output, disconnect the share, remove access to sources and
  writable caches and disable on-demand cooking.
- Evidence: Standalone HLOD exports exist. The deferred catalog workflow also allows reads from
  the original files.
- Done when: Traverse, teleport, animate and switch material variants without missing
  dependencies, source reads or unexpected cooks. Verify textures, meshes, proxies and shaders
  after eviction, interrupted patch and rollback. Diagnose one intentionally missing required
  asset.
- Related: std.prism.import.037, std.prism.import.040, std.prism.shaders.097

### std.prism.import.042 — Publish reimported resources as a coherent game revision

- Tags: #feature #test #concurrency #gpu #api #3d #streaming
- Next: Replace a mesh, skeleton and material together while two views draw and a cell streams.
  Cancel during decode, cache publication and upload. Save again while old work is pending.
- Evidence: Independent asynchronous completions can belong to different project revisions.
- Done when: Expose metadata, proxy, faithful image and final residency milestones. Reject stale
  completions and preserve the previous compatible set on failure. Release CPU and GPU leases
  after their final uses even if no new frame arrives.
- Related: std.prism.import.033, std.prism.import.041, std.prism.frame.002, std.prism.gpu.016

### std.prism.import.043 — Compare target cooks at equivalent visual quality

- Tags: #optim #validate #rendering #image #3d #streaming
- Next: Compare matched meshoptimizer and Prism outputs on identical seams and error limits.
  Compare BC, RGBA and KTX2 transcodes for one image reused as color, data, normal and mask at
  multiple cutoffs. Include mirrored UVs and MikkTSpace seams.
- Evidence: Transfer function, texture usage and compression profile change the correct derived
  data for the same input bytes.
- Done when: Report vertex reuse, overdraw, projected error, normal angle, alpha coverage per
  mip and motion flicker alongside build time, bytes, upload, transient memory and GPU duration.
  Select per-target defaults only at equal quality.
- Related: std.prism.import.029, std.prism.geometry.117, std.prism.streaming.018
