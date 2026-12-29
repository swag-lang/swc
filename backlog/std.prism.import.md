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

### std.prism.import.002 — Calibrate the workspace estimates for streamed image decode

- Tags: #performance #streaming #memory #3d
- Evidence: uncached whole-image and KTX2 decodes reserve process-wide workspace before
  allocating pixels. Their charge is based on input bytes and texel counts.
- Progress: Whole-image extent probes borrow the staged encoded bytes and release their
  temporary image index before reserving decode workspace.
- Next: Measure peak allocations for high-bit-depth, animated and BasisLZ inputs, separating
  decoder tables, conversion scratch and delivered output. Compare the observed peak with
  the reservation on each codec.
- Done when: The reservation covers measured peaks and leaves enough room for other loads.
  Use codec-specific estimates where measured costs fall outside the shared estimate.

### std.prism.import.003 — Bound the cost of importing dense scenes

- Tags: #performance #memory #stress #3d
- Evidence: the three codecs construct their triangle buffers eagerly. Blender can inflate a
  complete compressed file before building geometry, and Maya retains sparse source data before
  emitting corner-expanded buffers. A local 2.1-million-triangle GoZ reached roughly 580 MiB
  peak RSS in the Release import probe.
- Progress: glTF checks cancellation before each primitive. A task cancelled during the first
  Draco decode of a 4,096-primitive mesh returns before starting the second. A new import
  builds the complete mesh.
- Next: measure parsing, tessellation, partitioning and depth/texture preparation separately.
  Extend budget and cancellation checks to expensive inner loops within a primitive or codec.
  Evaluate deferred buffers or an incremental cook where the source provides stable ranges.
  Include parser, archive expansion, geometry snapshots, simplification and pack writes in the
  process peak. Measure cancellation latency within large decode steps and the time until
  reservations return without another frame.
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
- Progress: decoded and file-backed static primitives share the 1,536-triangle threshold and
  check the base material and its alternatives. Opaque and masked variants can use clusters.
  A blended or transmissive alternative keeps classic geometry available throughout the switch.
  The lavapipe replay compares settled cutout draws with shadows, picks through the holes, and
  switches to the opaque variant and back.
- Next: compare per-sample coverage and page choices after recooking. Cancel and reopen
  large native scenes during lookup, cook, publication and level upload in Scope.
- Done when: eligible inputs preserve matching surfaces and use cluster packs whether decoded
  or deferred. Reloads reclaim the abandoned cook workspace and fall back or restore the
  correct cached levels under a bounded GPU and CPU budget.
- Related: std.prism.import.003, std.prism.geometry.001, std.prism.geometry.051, app.scope.model.003

## Import scale, project dependencies and asset delivery

### std.prism.import.032 — Expose triangulation fallbacks that can change a surface

- Tags: #test #conformance #robustness #3d
- Next: Expose the source mesh and face of a fallback from FBX, USD and Blender imports.
  Compare coverage and per-corner seams for bridged and self-intersecting contours.
- Evidence: OBJ can report or reject a fallback with `ImportOptions.onPolygonFallback`.
  An approximate fan can fill the exterior of a concave polygon.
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
- Progress: `Scene.decodeMounted` reads glTF buffers and images through a host mount at a
  caller-selected revision. It resolves relative URIs within the mount root and checks the byte
  limit before each read. Fixtures compare disk, memory and archive results, isolate equal
  sidecar names in two roots, and exercise revision changes and cancellation.
- Next: Carry mount ownership and revision into deferred reads. Extend host resolution to MTL,
  USD layers and GoZ maps, and record optional dependencies even when they are absent.
- Done when: Disk, archive and memory mounts yield equivalent scenes. Identical relative names
  in two roots stay distinct. Track missing optional resources so adding one invalidates
  affected results. Reject obsolete reads after remount.
- Related: std.prism.import.033, std.prism.import.037

### std.prism.import.037 — Reconstruct the exact dependency closure of an imported zone

- Tags: #feature #test #3d #streaming
- Progress: Graph manifests distinguish the named reader, its input paths and ranges, and
  its declared dependency names. Equivalent content can still share a cooked pack. A lookup
  follows only the discovery manifest of its own reader, including compatible older manifests.
- Validated: Two equal-content texture files share one pack publication and retain three
  invalidation targets each after reopening the cache. Before the fix, the second file had
  zero targets. An edit recooks only its texture, material and zone, and the result matches
  a clean build byte for byte. Equal recipes discovering relative maps in separate zones
  resolve their own maps without overwriting an older reader's manifest.
- Next: Trace one edit through a glTF model, its external maps, skeleton, clips, material
  variants, shader stages, proxies and HLOD. Reconcile graph edges with the renderer's mesh
  and texture cooks.
- Evidence: Cook.Graph records discovered dependencies but the renderer also produces assets
  through separate paths.
- Done when: For each edit compare incremental output with an independent clean build. Explain
  every invalidation. Test a new optional file, removed dependency, cycle and two equal-content
  assets with distinct provenance. Preserve both readers after deduplication.
- Related: std.prism.import.034, std.prism.shaders.094

### std.prism.import.039 — Reproduce cooked outputs across build workers

- Tags: #test #validate #build #3d #streaming
- Next: Repeat the texture replay on Windows and with eight runtime workers. Vary the SWC
  build, cooker version, simplifier, target format and decoder independently, and audit mesh
  recipe records for padding, byte order and floating point differences.
- Evidence: CPU texture keys and packs matched across source roots, Linux Release and DevMode
  builds and one, two or four runtime workers. BC5/BC4 normal packs share a key across unused
  fallback formats. Several mesh recipe parameters use the bytes of native records.
- Done when: Report the changed key component and byte differences per product. Require
  identical artifacts within a declared compatibility class or isolate incompatible outputs.
  Measure unnecessary rebuilds and verify two publishers converge after a worker stops.
- Related: std.assets.015

### std.prism.import.040 — Bound pack construction and measure incremental patch cost

- Tags: #optim #test #memory #archive #3d #streaming
- Progress: Local-only graphs publish the prepared index and chunks directly to a staged file.
  A 64 MiB replay preserved the pack bytes and removed the final contiguous file allocation.
- Next: Measure peak RSS, temporary disk, index, padding and payload for compacted, shared and
  shipped packs. Evaluate bounded sequential publication for shared results.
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
- Evidence: Both world pack writers reject external buffer and image references, and check
  inline data against the runtime's streamable mesh and image requirements. Standalone HLOD
  exports exist. The deferred catalog workflow also allows reads from the original files.
- Done when: Traverse, teleport, animate and switch material variants without missing
  dependencies, source reads or unexpected cooks. Verify textures, meshes, proxies and shaders
  after eviction, interrupted patch and rollback. Diagnose one intentionally missing required
  asset.
- Related: std.prism.import.037, std.prism.import.040, std.prism.shaders.097

### std.prism.import.042 — Publish reimported resources as a coherent game revision

- Tags: #feature #test #concurrency #gpu #api #3d #streaming
- Progress: Renderer upload prepares authored geometry, images and samplers while the current
  scene remains available. A preparation failure retires temporary GPU resources and returns
  the CPU reservation for any abandoned eager cook. The Vulkan replays keep both views
  pixel-identical after a texture or geometry buffer is refused, then display the retry.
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

### std.prism.import.044 — Open Unreal editor scenes through Prism

- Tags: #feature #conformance #api #3d
- Next: Extract the editor reader and its report from Scope into a Prism-owned importer with
  explicit mount, cancellation, progress and resource ownership options. Exercise .umap, .uproject
  and supported .uasset entries from a headless client.
- Done when: Scene loading, a headless cook and Scope share one implementation and diagnostics. A
  client without Gui, Scope, Unreal or a native Oodle library can open the supported Kraken corpus.
  Closing, replacing or cancelling a scene releases its files after the last reader.
- Related: app.scope.model.015, app.scope.model.017, app.scope.model.038, std.prism.validation.017.

### std.prism.import.045 — Publish Unreal cells progressively to the active world

- Tags: #feature #memory #concurrency #startup #3d #streaming
- Next: Index actor descriptors, bounds, layer state, references and proxies before decoding mesh
  and texture payloads. Queue the camera cell first and move the camera across a loaded and an
  unloaded boundary during import.
- Done when: A navigable proxy frame appears before the full dependency traversal finishes. Source
  and HLOD exchange without gaps or double draws, shared assets survive adjacent cell eviction and
  stale jobs cannot publish after a map change.
- Related: app.scope.model.022, app.scope.model.035, std.prism.import.037.

### std.prism.import.046 — Bound peak staging cost for dense Unreal sources

- Tags: #optim #robustness #memory #3d #streaming
- Next: Measure the largest single mesh and texture across mapped package, decompression,
  MeshDescription expansion, tangents, channel packing, staging, cook, upload and GPU residency.
  Repeat on disk and tmpfs with two simultaneous opens, cancellation and insufficient scratch
  space.
- Done when: Peak bytes and outstanding work respect declared host, staging and device budgets. A
  resource larger than a budget is chunked or reported before exceeding it. Refusal, cancellation,
  crash recovery and reopening leave no orphaned files or broken references.
- Related: std.prism.import.002, std.prism.import.003, app.scope.model.035.

### std.prism.import.047 — Reuse Unreal source cooks across opens and edits

- Tags: #feature #robustness #build #3d #streaming
- Next: Key geometry, textures and material products by source identity, content, dependent
  exports, relevant custom versions, import settings and cook profile. Reopen after moving a
  project, changing one shared material parent and replacing a bulk sidecar.
- Done when: Warm opens skip unchanged source decodes despite random temporary names. Only affected
  consumers change. A cancelled rebuild or corrupt cache cannot replace the last complete revision.
  A packaged Prism world plays without its original Unreal installation.
- Related: std.prism.import.039, std.prism.import.041, std.prism.import.042.

### std.prism.import.048 — Validate untrusted Unreal dependency graphs before allocation

- Tags: #test #security #robustness #archive #3d
- Next: Mutate package tables, compressed lengths, source dimensions, section counts, external
  actor links, soft paths, recursive material functions and plugin mounts in small local fixtures.
  Include cycles, truncated mapped files and reparse points.
- Done when: No read escapes selected content roots. Work, recursion, allocations and diagnostics
  are bounded. Invalid inputs return a located error without a hang, crash, implicit download or
  execution of project code.
- Related: app.scope.model.018, app.scope.model.038, std.prism.import.046.

## Importer defects

### std.prism.import.049 — Reject malformed USDA and COLLADA values before indexing them

- Tags: #bug #crash #conformance #security #robustness #3d
- Next: Make `textreader.setField` reject a list-edit keyword on a typed field that is not a list, and make
  `collada/source.swg` reject a `Name_array`, `IDREF_array` or `bool_array` used as a numeric source.
- Done when: Both inputs raise a located format error, for COLLADA positions, normals, texture coordinates,
  weights and animation samplers alike, with a regression case for each.
- Evidence: `def "a" ( kind = "x"` followed by `add kind = "y" ) {}`, and a POSITION source holding a
  `Name_array`, both stop on `index out of range`.
- Related: std.prism.import.004

### std.prism.import.050 — Check declared glTF counts before allocating for them

- Tags: #bug #crash #security #robustness #memory #3d
- Next: Compare accessor, instancing and meshopt view counts with the import budgets and with the source
  length before `accessor()`, `Meshopt.decode` and the instance arrays reserve storage.
- Done when: A small file that declares a huge count fails with a limit or format error under default and
  bounded `ImportOptions`, without the allocation.
- Evidence: An accessor with no buffer view and `count: 1e12` requests 12 TB in `gltf/parser.swg` and panics
  before `countVertices` runs. Meshopt reserves in the same order (read in the code).
- Related: std.prism.import.003

### std.prism.import.051 — Apply the import budgets to the glTF Draco decoder

- Tags: #bug #security #robustness #memory #3d
- Next: Derive `Draco.Limits` from `ImportOptions` and from the primitive's accessors, and pass them to
  `decode` in the registered glTF decoder.
- Done when: A stream that claims more faces, points or bytes than the host allows is rejected before the
  decode allocates.
- Evidence: `gltf/draco/draco.swg` calls `decode(source)` with the default limits (16M faces, 16M points,
  2 GiB), so `maxVertices` and `maxInputBytes` do not apply. Read in the code.
- Related: std.prism.import.003

### std.prism.import.052 — Bound the total cost of repeated glTF references

- Tags: #bug #security #memory #3d
- Next: Charge images, morph targets and animation sampler outputs to one import total, decode an image
  source once, and skip or defer images that no texture names.
- Done when: Many `images[]` entries on one buffer view, one accessor listed by many morph targets and many
  samplers reusing one output stay inside the import budget or fail with a limit error.
- Evidence: `startImages` decodes every entry and `maxImageBytes` applies to each one alone. Every morph or
  sampler reference copies the accessor again (`gltf/animation.swg`). Read in the code.
- Related: std.prism.import.003, std.pixel.image.036

### std.prism.import.053 — Keep skin arrays for an unsplit skinned Blender mesh

- Tags: #bug #crash #conformance #3d
- Next: Fill the source-vertex map in `blender/meshsource.swg` when corners are not split, or make skin
  application accept the identity map as shape keys do. Cover one and two material slots.
- Done when: A rigged, fully smooth mesh with no UV and no corner color imports with one influence per vertex
  and draws deformed.
- Evidence: `shapeSources` is filled only in the split-corner branch, so `JointInfluences.apply` receives an
  empty map and sizes the influences to zero. Material partitioning then indexes them out of bounds,
  or the deformation does at draw time. Read in the code, not yet reproduced with a saved file.
- Related: std.prism.import.016, std.prism.import.021

### std.prism.import.054 — Bound recursion through USD crate unregistered list operations

- Tags: #bug #crash #security #robustness #3d
- Next: Pass the current depth into the item decode of `cratefile.readListEdit` and include list
  operations in the enclosing-cycle check.
- Done when: A list operation that names itself raises a format error.
- Evidence: Items are decoded with `.value(rep, 1)`, so the depth guard never fires. An item of type
  `UnregisteredListOp` can point back at its own list. Read in the code, not yet reproduced.
- Related: std.prism.194

### std.prism.import.055 — Share one decoded-value budget across a composed USD import

- Tags: #bug #security #memory #archive #3d
- Next: Charge decoded values and package member bytes to one budget for every layer, and key package
  members by their resolved name.
- Done when: Many sublayers naming one large member through different spellings fail with a limit error or
  decode it once.
- Evidence: Each layer starts a fresh `maxValueBytes`, member bytes never enter `readBytes`, and `a.usdc`,
  `./a.usdc` or a stripped directory give distinct keys. Read in the code.
- Related: std.prism.import.003

### std.prism.import.056 — Bound scene-graph expansion in Maya and COLLADA

- Tags: #bug #crash #security #memory #3d
- Next: Detect an `instance_node` cycle, count pending COLLADA nodes against `maxNodes`, and cap the Maya
  DAG paths as `MaxInstancedNodes` does for Blender.
- Done when: Both inputs fail quickly with bounded memory under default options.
- Evidence: A 2.5 MB COLLADA file whose node instances itself 100,000 times reaches 1.7 GB before the depth
  error. A 2.7 KB Maya ASCII file with 20 levels of doubled parents reaches 2.25 GB.
- Related: std.prism.import.003, std.prism.import.006

### std.prism.import.057 — Remove unbounded quadratic work from Blender and Maya parsing

- Tags: #bug #security #memory #3d
- Next: Limit Blender SDNA name lengths, bound the total of deform weights before reading them, stop
  storing full Maya node paths per node, share Maya skin source geometry, and recheck `maxVertices`
  after Maya tangent generation.
- Done when: Crafted small files for each case fail with a limit error in bounded time and memory, and a Maya
  import never returns more vertices than the budget.
- Evidence: Read in the code: `blender/schema.swg` copies a long name once per field, shared `MDeformWeight`
  blocks multiply in `blender/rigweights.swg`, `maya/document.swg` stores every full path,
  `maya/skinstore.swg` copies the source geometry per mesh, and `maya/importer.swg` does not
  recheck the budget after tangents.
- Related: std.prism.import.003

### std.prism.import.058 — Keep collection material bindings distinct across USD instances

- Tags: #bug #conformance #3d
- Next: Include the collection membership of each instance path in `hierarchy.meshKey`.
- Done when: Two `instanceable` references bound to different materials by a collection each keep their own,
  including under a material variant, and equal bindings still share one mesh.
- Evidence: With `/W/A` in a collection bound to red and a direct blue binding on `/W`, the instanced `/W/B`
  renders red. The same scene without instancing gives red and blue.
- Related: std.prism.194

### std.prism.import.059 — Keep a USD Plane double-sided when it has a material

- Tags: #bug #conformance #rendering #3d
- Next: Apply the schema's `doubleSided` fallback on the bound-material path of `materialbinding.swg`.
- Done when: A `Plane` with no authored `doubleSided` has the same sidedness with and without a material.
- Evidence: The plane is double-sided with no material and single-sided once one is bound.

### std.prism.import.060 — Skin USD curves, points, patches and solids

- Tags: #bug #conformance #3d
- Next: Apply skeleton influences and the geometry bind transform to every point-based prim, or report
  the prim as left in its rest pose.
- Done when: A skinned groom and point cloud follow their character at two poses, or each is named in the
  import report.
- Evidence: `readInfluences` is called for meshes only and `finishSkeletons` skips the rest. Read in the code.
- Related: std.prism.import.005, std.prism.194

### std.prism.import.061 — Report or import the USD inputs that are dropped silently

- Tags: #bug #conformance #3d
- Next: Evaluate or report `.spline` animation, general `UsdPrimvarReader` connections, per-instance
  `PointInstancer` primvars, rect light textures, IES and focus shaping, and the light diffuse and
  specular multipliers.
- Done when: Each input either changes the scene as OpenUSD does or appears in `ignoredExtensions`.
- Evidence: A spline rotation and a `color` primvar reader import with an empty ignored list. The primvar
  reader, instancer and light cases follow from reading the code.
- Related: std.prism.import.001, std.prism.194, std.prism.shadows.002, std.prism.shadows.022

### std.prism.import.062 — Verify the layer offset of an internal USD reference

- Tags: #validate #investigate #conformance #3d
- Next: Compare with OpenUSD a sublayer at offset 10 that authors an internal reference or payload to an
  animated prim.
- Done when: Sample times match OpenUSD, with a regression case.
- Evidence: `primindex.swg` applies the introducing layer's offset only when the arc names an asset. The
  expected OpenUSD behaviour has not been checked.
- Related: std.prism.194

### std.prism.import.063 — Keep the bind-shape share of a COLLADA skin weight

- Tags: #bug #conformance #3d
- Next: Carry the weight of joint `-1` to a bind-pose joint instead of dropping it before normalization.
- Done when: A vertex weighted 0.7 on `-1` and 0.3 on a joint moves by 30 % of that joint.
- Evidence: The share is skipped in `collada/controllers.swg` and the rest is renormalized to 1.0.
- Related: std.prism.import.005

### std.prism.import.064 — Accept COLLADA hierarchies up to the stated node depth

- Tags: #bug #conformance #robustness #3d
- Next: Reconcile the XML nesting limit of `xmlreader.swg` (256) with the COLLADA node limit (1024).
- Done when: A chain of 500 joints imports, and the depth diagnostic names one limit.
- Evidence: About 254 nested nodes fail on the XML limit. Read in the code.
- Related: std.prism.import.004

### std.prism.import.065 — Keep the FBX base layer when it is muted

- Tags: #bug #conformance #3d
- Next: Mark the base from the layer's position in the stack, not from the first unmuted layer.
- Done when: With a muted base, an additive layer still offsets the rest pose as in the authoring tool.
- Evidence: `fbx/animation.swg` skips muted layers before testing `layers.isEmpty()`, so the next layer
  replaces the rest values. Read in the code.
- Related: std.prism.193

### std.prism.import.066 — Match FBX camera and light switches, targets and offsets

- Tags: #bug #validate #conformance #3d
- Next: Honor `CastLight`, then check with saved files how `LookAtProperty` targets and geometric
  transforms place cameras and lights.
- Done when: A switched-off light adds no light, and targeted or offset cameras and lights match the source
  or are reported.
- Evidence: `CastLight` and `LookAtProperty` are never read and geometric transforms reach meshes only. The
  effect of the last two on real exports is not yet established.
- Related: std.prism.193, std.prism.import.001

### std.prism.import.067 — Keep small triangles in 3DS and 3MF

- Tags: #bug #conformance #rendering #3d
- Next: Test face degeneracy and normalize normals without the absolute 1e-6 threshold of
  `normalizedOrZero`, as OBJ and STL do.
- Done when: Triangles with 0.5 mm legs in metre units survive 3DS import with unit normals, and the same
  3MF mesh keeps its normals and clips beam lattices correctly.
- Evidence: A 3DS right triangle with 0.5 mm legs imports as zero triangles. `threemf/importer.swg` and
  `latticeclip.swg` use the same threshold (read in the code).
- Related: std.prism.import.004

### std.prism.import.068 — Start 3DS animations at their segment and keep negative keys

- Tags: #bug #validate #conformance #3d
- Next: Sample the value at the segment start instead of clamping earlier keys to time zero, and check
  against a reference reader whether key frames are signed.
- Done when: A segment 100..200 with keys at 0 and 200 starts on the pose of frame 100, and a track with a
  negative key keeps its later keys.
- Evidence: Read in the code: `threeds/scene.swg` writes the earlier key at time zero and skips frame 100.
  `threeds/document.swg` turns a negative frame into `S32.Max`, which discards the following keys.
- Related: std.prism.import.004

### std.prism.import.069 — Import glTF points and lines that declare morph weights

- Tags: #bug #conformance #3d
- Next: Let morph weights of a mesh or node whose primitives are all marks be validated against the
  source target count and then ignored with a notice.
- Done when: The file imports with its marks at rest, with default weights, node weights and a weight clip.
- Evidence: A point primitive with one target and `weights: [0]` rejects the whole file with `has 1 default
  weights for 0 morph targets`.
- Related: std.prism.import.001

### std.prism.import.070 — Validate deferred glTF primitives as the eager path does

- Tags: #bug #conformance #robustness #3d #streaming
- Next: Check accessor shape, encoding and attribute counts in `deferPrimitive`, or leave the primitive
  to the reading path when they disagree.
- Done when: A file rejected by an eager load is rejected by `deferMeshBuffers` at load time too.
- Evidence: A NORMAL accessor of 3 elements beside 1000 positions loads deferred and fails only on the
  streaming worker. Read in the code.
- Related: std.prism.import.029, std.prism.import.034

### std.prism.import.071 — Decide how a glTF Draco primitive without indices is read

- Tags: #investigate #conformance #3d
- Next: Check `KHR_draco_mesh_compression` for an omitted `indices` accessor, then either keep the
  decoded connectivity or reject the primitive.
- Done when: Such a primitive never draws its points in storage order.
- Evidence: `gltf/parser.swg` keeps decoded indices only when the primitive declares some. Read in the code.

### std.prism.import.072 — Match Blender spot intensity and scene unit scale

- Tags: #bug #validate #conformance #3d
- Next: Render a spot beside a point light of equal power in Blender and Prism, then do the same with a
  centimetre scene, and settle whether power follows `scale_length`.
- Done when: Both comparisons agree within a documented tolerance and the functional case checks intensity.
- Evidence: `setPower` spreads spot flux over the cone, about 26 times Blender's `P / 4π` at 45 degrees.
  Positions are scaled and power is not, which a current test expects for an area light. Read in
  the code.
- Related: std.prism.import.013, std.prism.import.023

### std.prism.import.073 — Accept a Blender armature parented to the mesh it deforms

- Tags: #bug #conformance #3d
- Next: Separate the mesh transform dependency from its armature modifier while adding objects.
- Done when: Such a file imports, and a real parent cycle is still rejected.
- Evidence: `blender/builder.swg` re-enters the pending mesh through the armature's parent and reports an
  object hierarchy cycle. Read in the code.
- Related: std.prism.import.021

### std.prism.import.074 — Find PLY textures whose name differs in case

- Tags: #bug #conformance #robustness #linux #3d
- Next: Reuse the case-insensitive sidecar lookup of OBJ and 3DS for `TextureFile`.
- Done when: `TextureFile Scan.JPG` finds a sibling `scan.jpg` on Linux, and ambiguous names choose none.
- Evidence: `ply/textures.swg` matches the exact spelling only. Read in the code.
- Related: std.prism.import.024
