# Prism scene import and asset cooking

Import fidelity, project dependencies, incremental builds and delivery. Use FBX, glTF and USD
fixtures as controls for equivalent Prism scene data. Use saved native files and measurements from
the authoring application for rules specific to each format. GoZ transfers an individual sculpt
mesh. Multi-subtool ZBrush documents require a separate format decision.

## Shared importer work

### std.prism.import.001 — Describe visible omissions after a successful import

- Tags: #conformance #diagnostics #3d
- Next: Design a shared report that carries severity, source object, replacement and visible effect,
  which needs a public API beyond the strings of `Scene.ignoredExtensions`. Then decide how a
  permissive preview and a strict build treat missing rigs and materials.
- Done when: Fixtures exercise one unsupported feature and one missing dependency per codec that can
  keep its scene without it, and each report identifies the source object or resource.
- Evidence: The USD, FBX, glTF, OBJ, COLLADA, STL, PLY, 3DS and GoZ importers list unreadable files and dropped
  features, often without the object that uses them. Still silent: OBJ textures on faces without
  texture coordinates and FBX deformers of line geometry.
- Evidence: Scope exposes a structured import report. Unhandled visible classes, some failed
  component reads and an empty scene still need attributed reasons.
  [Import reporting work](app.scope.model.md#appscopemodel017--report-visible-omissions-and-their-causes-in-editor-package-previews)
- Related: app.scope.model.003, app.scope.model.017, std.prism.193, std.prism.194

### std.prism.import.002 — Calibrate the workspace estimates for streamed image decode

- Tags: #performance #memory #3d #streaming
- Next: Measure large BasisLZ and UASTC KTX2 files through `decodeLevels`. When bytes-only decoding
  accepts JPEG XR, give it its own estimate.
- Done when: The reservation covers measured peaks for BasisLZ, UASTC and every codec that streaming
  can decode.
- Evidence: At 4096 by 4096, whole-image decodes reachable from bytes peak at 12 to 32 bytes per
  pixel beyond the input, within the reservation. JPEG XR peaks at 40 and 48, but bytes-only probing
  rejects it today.
- Related: std.prism.import.003

### std.prism.import.003 — Bound the cost of importing dense scenes

- Tags: #performance #memory #stress #3d
- Next: Reduce peaks far above the output (OBJ, USDA, 3MF and many-mesh scenes) and explain the
  higher FBX peak above 16,000 meshes. Measure GoZ, Blender, Maya, Draco, image sidecars, shared
  placements and over-budget imports, and check cancellation inside whole-file reads and inflation.
- Done when: A reproducible series covers time and peak RSS for those inputs, rejected and cancelled
  imports leave no partial scene, and the dense scenes pass in Scope on a supported renderer.
- Evidence: At 2 million triangles, Release imports take 50 ms to 1.5 s and peak at 98 to 600 MB;
  OBJ peaks at 462 MB from 149 MB and 3MF at 502 MB from 17 MB.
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

### std.prism.import.006 — Resolve Maya binary instances and remaining scene references

- Tags: #feature #conformance #3d
- Next: From native files, decode the extra parents of a binary instance and binary file references,
  and confirm which `file` lines carry `-dr`, the reference edit layout and the placement of skinned
  instances. Then convert referenced files with other units or up axis and apply reparenting edits.
- Done when: A native ASCII and binary reference chain matches Maya, unloaded references and skinned
  instances at two poses included, with distinct transforms and shading bindings per instance.
- Evidence: ASCII instances and local ASCII references import, tested on hand-written files only.
  Binary ones are only reported. The first path of a skinned shape ignores a world matrix that
  differs from `geomMatrix`, which the other paths use.
- Related: std.prism.import.005, std.prism.import.007

### std.prism.import.007 — Preserve affine and joint placement in Maya rigs

- Tags: #validate #conformance #3d #animation
- Next: Compare world and bind matrices with a rig saved by Maya, including a non-centimeter file
  with `offsetParentMatrix`. Then settle `offsetParentMatrix` with `inheritsTransform` off, driven
  offsets and inverse scales, and compensation on joints with pivots or shear.
- Done when: World matrices and deformed positions agree with the reference at rest and at
  intermediate poses, and each remaining approximation names the affected node.
- Evidence: `offsetParentMatrix`, segment scale compensation and animated shear are checked against
  the documented matrix formulas only.
- Related: std.prism.import.006

### std.prism.import.008 — Preserve Maya polygon attributes in both encodings

- Tags: #feature #conformance #3d
- Next: From paired native files, decode binary holes, the normal index table and face colors, and
  confirm the ASCII `.n` face-corner order, holed meshes included. Read color sets after the first
  once Prism can hold them, and keep UV set names.
- Done when: Paired native files agree on normals, face-corner colors, both texture UV sets and the
  visible hole.
- Evidence: ASCII reads holes, four UV sets, locked corner normals and the first color set. Binary
  reads four UV sets and reports locked normals, rejects holes and drops face colors silently.

### std.prism.import.009 — Recover visible Maya geometry from common shape sources

- Tags: #feature #conformance #3d
- Next: Check polygon sphere and ringed cylinder cap numbering against a Maya-saved file, then let
  skins, blend shapes, tweaks and face materials bind to them. Establish the binary type IDs and
  data of planes, spheres and NURBS shapes. Add sphere UVs, round caps, smooth preview and creases.
- Done when: Standalone and skinned procedural inputs import in both encodings, and native samples
  of curves, a NURBS patch and smooth preview match reference topology and bounds.
- Evidence: ASCII spheres, cylinder cap layouts and NURBS surfaces and curves draw, but their
  numbering and the NURBS layout have no Maya-saved sample. Binary NURBS shapes are skipped
  without a note.

### std.prism.import.010 — Import Maya blend shapes and ordered deformer history

- Tags: #feature #conformance #3d #animation
- Next: Validate the ASCII import on a face rig saved by Maya, decode the binary `blendShape` node
  from a native sample, add target normals and apply tweak node offsets in history order.
- Done when: A saved face rig matches Maya vertex positions at the base pose and between shape
  keys, in both encodings.
- Evidence: ASCII blend shapes before a skin cluster become morph targets, tested on hand-written
  files only. Binary blend shapes are named as unsupported deformers, and shapes after the skin
  cluster are named and left out.
- Related: std.prism.import.005, std.prism.025

### std.prism.import.011 — Preserve Maya texture sampling and authored shader inputs

- Tags: #feature #conformance #materials #3d
- Next: Confirm placement order, rotation direction, `uvChooser` links and Arnold attribute names on
  native files in both encodings. Then pack UDIM tiles as the USD importer does, and add
  transmission, sheen and `aiNormalMap` and `aiImage` inputs.
- Done when: Maya fixtures match sampled base color, roughness, normal and opacity on two UV sets,
  across a UDIM seam and under the authored wrap.
- Evidence: UV links, rotation, per-axis wrap, color gain and coat maps follow rules recalled
  without Maya. Tiled images keep tile 1001, meshes of one material share one UV set, and other
  shading graphs are only listed.

### std.prism.import.012 — Preserve Maya timeline composition and driven properties

- Tags: #feature #conformance #3d #animation
- Next: Author a layered and driven-key scene in both encodings. Decode layer weight, override and
  mute, the rotation and scale blend nodes and the binary driven-curve and blend records.
- Done when: Named clips keep timing, additive and override blends and repeated events against
  reference samples, and every unsupported evaluation graph is identified.
- Evidence: ASCII driven keys and scalar blend nodes bake and cyclic curves repeat. Layered
  rotation and scale keep the base layer, and only one timeline clip is made. Binary IK, clip and
  time warp nodes are not detected.

### std.prism.import.013 — Match Maya camera and light properties and environments

- Tags: #feature #conformance #3d #lighting
- Next: Compare projection, falloff and a textured sky dome with Maya at two view aspects in each
  encoding, starting with the dome's texture orientation and rotation.
- Done when: The scenes reproduce the reference field of view, clipping, light direction, falloff
  and textured dome.
- Evidence: The dome rotation is ignored, non-quadratic decay is only listed, ambient light is a
  uniform environment that reflections also see, textured colors of other lights are dropped
  without a note and binary sky domes are not read.

## Blender

### std.prism.import.015 — Preserve Blender evaluated instance placements

- Tags: #feature #conformance #3d
- Next: Apply shape-key animation to instanced children, and state the bake step of plain geometry
  instances (Realize Instances, then apply the modifier) in the notice.
- Done when: An instanced child's animated shape keys match Blender, and each reported case names a
  bake step that works.
- Evidence: Vertex and face instancing of unmodified meshes is rebuilt. Particle instances,
  duplicators with modifiers or shape keys, skinned children and nested duplicators are reported
  only, and an instanced child keeps its saved shape weights with no notice.
- Related: std.prism.import.022, std.prism.import.023

### std.prism.import.016 — Verify Blender legacy normal storage

- Tags: #validate #conformance #3d
- Next: Author fixtures with Blender 3.4 (sharp edges, Auto Smooth, custom normals) and with free
  normals.
- Done when: Each layout matches Blender's corner normals.
- Evidence: Edge records and corner edges of files older than 3.6, Auto Smooth of files older than
  4.1 (checked only on a relabeled 4.2 file) and normals stored as three floats have no authored
  fixture. The UV map named by a Normal Map node is not read.

### std.prism.import.018 — Translate Blender texture channels, mapping and samplers

- Tags: #feature #conformance #materials #3d
- Next: Support a constant multiply of an image through Mix and Math nodes, and report a linked
  Strength of an Emission shader, which keeps the constant silently.
- Done when: A tinted base color and a scaled roughness map match Blender, and every unused link
  names its input.
- Evidence: Clip extension, tiles beyond the first, sequences, movies, Texture and Normal mappings,
  X and Y rotation, procedural, Mix, Math and Bump nodes, and roughness and metalness read with
  different coordinates fall back with a notice.

### std.prism.import.019 — Compose Blender layered Actions and NLA strips

- Tags: #feature #conformance #3d #animation
- Next: Compose camera, light and material properties with their default values as the base, then
  transition strips.
- Done when: A transition between two strips and a material or light value driven through NLA match
  Blender at and between reference frames.
- Evidence: The `NLA Timeline` clip composes clip strips of object, bone and shape-key channels.
  Transition and meta strips, strip modifiers, NLA on data-block properties and F-Curve modifiers
  other than a first unrestricted Cycles are reported only.

### std.prism.import.020 — Animate the remaining Blender data-block properties

- Tags: #feature #conformance #3d #animation
- Next: Follow constant source nodes, and hide instanced contents with their instancer.
- Done when: A keyed Value or RGB node animates its material, and a hidden instancer matches
  Blender.
- Evidence: Sockets fed by Value or RGB nodes keep their static value with a notice, and hiding a
  collection instancer does not hide its contents. `hide_render`, camera `angle` and light
  temperature are reported only.

### std.prism.import.021 — Preserve remaining Blender armature and shape behavior

- Tags: #feature #conformance #3d #animation
- Next: Decide how absolute shape keys are sampled and when normal offsets are recomputed per
  shape, then which armature modes are baked at import rather than in Blender.
- Done when: Absolute keys match Blender at sampled times, and a shape that bends a surface is lit
  like Blender's evaluated mesh.
- Evidence: Absolute shape keys, bone envelopes, preserve volume, stacked modifiers, alternate
  inheritance, constraints and IK are reported only. Morph targets carry positions without normal
  or tangent offsets.
- Related: std.prism.import.005, std.prism.025

### std.prism.import.022 — Draw Blender non-mesh geometry and selected modifier output

- Tags: #feature #conformance #3d
- Next: Apply the Mirror modifier first. Then cover subdivision after another modifier, sharp edges
  and custom normals on subdivided meshes, three-vertex parents, path-follow rotation and animation,
  curve bevel objects and taper, and filled curves with holes.
- Done when: A mirrored and subdivided fixture matches Blender, an animated path follower agrees with
  reference placements, marks and curves are checked in a rendered image, and each remaining
  procedural type keeps a notice with its bake route.
- Evidence: Modifiers other than Subdivision Surface and Armature keep the stored mesh, so mirrored
  models import half their surface with a notice. Surfaces, text, metaballs, hair, point clouds,
  volumes, grease pencil and Geometry Nodes are only reported.

### std.prism.import.023 — Resolve Blender scene dependencies and world data

- Tags: #feature #conformance #3d
- Next: Import the textures of pre-node materials (`Material.mtex`), legacy face vertex colors
  (`mcol`) and legacy Auto Smooth. Then decide whether procedural and mirror-ball Worlds need
  support.
- Done when: The textured Assimp 2.48 and 2.79 files show their maps and vertex colors as Blender
  does, and the remaining World kinds are imported or documented as reported only.
- Evidence: These cases load with a notice and without the data.
- Related: std.prism.import.004, std.prism.025

## ZBrush GoZ

### std.prism.import.024 — Verify GoZ map conventions on genuine transfers

- Tags: #validate #conformance #materials #3d
- Next: Compare UV origin, polypaint and normal-map direction on genuine transfers from Windows and
  macOS and on a GoB round trip.
- Done when: Moved bundles render the expected diffuse, normal and paint.
- Evidence: V top-down and BGR paint follow the GoB add-on, not a file written by ZBrush.

### std.prism.import.025 — Verify GoZ multi-SubTool transfers against ZBrush

- Tags: #validate #conformance #3d
- Next: Check the line format of a list written by ZBrush, its folder relative to the parts and
  their shared placement and axes.
- Done when: A genuine three-SubTool transfer opens with correct placement, maps and polygroups.
- Evidence: `GoZ_ObjectList.txt` opens as one scene, following the GoB add-on. Parts are only looked
  up below the list's folder, which may not be the layout of a real installation.

### std.prism.import.026 — Preserve GoZ mask, crease and subdivision information

- Tags: #feature #conformance #geometry #3d
- Next: Decide how a `Primitive` carries a per-vertex mask. Confirm tag 30002 (one u16 per vertex,
  65535 unmasked) and tag 5002 (16-byte records starting with the level) on a genuine transfer, and
  decode creases (tag 40002) only from genuine data.
- Done when: An authored mask is inspectable on every copy of its points, a creased example renders
  the reference boundaries, and insufficient data names the omitted operation.
- Evidence: The decoder names omitted masks, creases and subdivision levels without reading them.
- Related: std.prism.194

### std.prism.import.027 — Preserve precision and scale in GoZ displacement

- Tags: #feature #conformance #materials #3d
- Next: Keep 16-bit or float height through texture cooking and upload, which convert to RGBA8.
  Give scale and neutral height explicitly, and test `Primitive.displaced` on a silhouette.
- Done when: A measured ramp and shared UV seams reproduce the reference depth, and vector
  displacement has a verified space and a fixture before it counts as supported.
- Evidence: The scene image keeps the source samples, but parallax uses a fixed depth of 0.01.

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
- Next: Diagnose zero-area contours, crossings through a vertex or along collinear edges and
  wrong-winding bridged holes, and add a Blender fixture with a crossing face. Decide whether
  `onPolygonFallback`, still OBJ only, gains the mesh and serves every importer (a signature break).
- Done when: Signed area, winding, per-corner seams and coverage are compared with a trusted
  tessellation for simple polygons, and every ambiguous contour is diagnosed.
- Evidence: The cutter diagnoses crossing and folded contours, and `rejectPolygonFallback` rejects
  them. The cases above still pass silently, and OBJ skips a face whose normal sums to zero before
  cutting it.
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
- Evidence: CPU texture keys and packs matched across source roots, Linux Release and Safe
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

### std.prism.import.044 — Open editor scenes through Prism

- Tags: #feature #conformance #api #3d
- Next: Extract the editor reader and its report from Scope into a Prism-owned importer with
  explicit mount, cancellation, progress and resource ownership options. Exercise .umap, .uproject
  and supported .uasset entries from a headless client.
- Done when: Scene loading, a headless cook and Scope share one implementation and diagnostics. A
  client without Gui, Scope, the source editor or a native Oodle library can open the supported Kraken corpus.
  Closing, replacing or cancelling a scene releases its files after the last reader.
- Related: app.scope.model.015, app.scope.model.017, app.scope.model.038, std.prism.validation.017.

### std.prism.import.045 — Publish editor cells progressively to the active world

- Tags: #feature #memory #concurrency #startup #3d #streaming
- Next: Index actor descriptors, bounds, layer state, references and proxies before decoding mesh
  and texture payloads. Queue the camera cell first and move the camera across a loaded and an
  unloaded boundary during import.
- Done when: A navigable proxy frame appears before the full dependency traversal finishes. Source
  and HLOD exchange without gaps or double draws, shared assets survive adjacent cell eviction and
  stale jobs cannot publish after a map change.
- Related: app.scope.model.022, app.scope.model.035, std.prism.import.037.

### std.prism.import.046 — Bound peak staging cost for dense editor sources

- Tags: #optim #robustness #memory #3d #streaming
- Next: Measure the largest single mesh and texture across mapped package, decompression,
  MeshDescription expansion, tangents, channel packing, staging, cook, upload and GPU residency.
  Repeat on disk and tmpfs with two simultaneous opens, cancellation and insufficient scratch
  space.
- Done when: Peak bytes and outstanding work respect declared host, staging and device budgets. A
  resource larger than a budget is chunked or reported before exceeding it. Refusal, cancellation,
  crash recovery and reopening leave no orphaned files or broken references.
- Related: std.prism.import.002, std.prism.import.003, app.scope.model.035.

### std.prism.import.047 — Reuse editor source cooks across opens and edits

- Tags: #feature #robustness #build #3d #streaming
- Next: Key geometry, textures and material products by source identity, content, dependent
  exports, relevant custom versions, import settings and cook profile. Reopen after moving a
  project, changing one shared material parent and replacing a bulk sidecar.
- Done when: Warm opens skip unchanged source decodes despite random temporary names. Only affected
  consumers change. A cancelled rebuild or corrupt cache cannot replace the last complete revision.
  A packaged Prism world plays without its original editor installation.
- Related: std.prism.import.039, std.prism.import.041, std.prism.import.042.

### std.prism.import.048 — Validate untrusted package dependency graphs before allocation

- Tags: #test #security #robustness #archive #3d
- Next: Mutate package tables, compressed lengths, source dimensions, section counts, external
  actor links, soft paths, recursive material functions and plugin mounts in small local fixtures.
  Include cycles, truncated mapped files and reparse points.
- Done when: No read escapes selected content roots. Work, recursion, allocations and diagnostics
  are bounded. Invalid inputs return a located error without a hang, crash, implicit download or
  execution of project code.
- Related: app.scope.model.018, app.scope.model.038, std.prism.import.046.

## Importer defects

### std.prism.import.066 — Aim FBX cameras and lights at their targets

- Tags: #bug #validate #conformance #3d
- Next: Save targeted cameras and lights from an authoring tool, establish how `LookAtProperty`
  aims them, then follow the target or report it.
- Done when: A targeted camera or light matches the source or is reported.
- Evidence: `LookAtProperty` is never read. Geometric transforms of cameras and lights have not
  been checked against a saved file.
- Evidence: `LookAtProperty` targets are now listed in `ignoredExtensions`; following them is open.
- Related: std.prism.193, std.prism.import.001

### std.prism.import.077 — Stream deferred TGA textures

- Tags: #bug #validate #materials #3d #streaming
- Next: Import a scene with a deferred `.tga` texture and let it stream. If it fails, pass the file
  extension or the codec to the deferred decode.
- Done when: A deferred TGA texture streams and matches the eager import.
- Evidence: `Pixel.ImageReader.probe("", bytes)` and `Image.decode(bytes)` fail for TGA, and
  `decodeWhole` and `textureSourceExtent` pass bytes only. Read in code, not reproduced end to end.
- Related: std.prism.import.002

### std.prism.import.078 — Leave the geometry of USD, FBX and Blender files in place

- Tags: #optim #memory #startup #3d #streaming
- Evidence: glTF buffers and editor packages give Prism file ranges that it decodes on demand. The
  other importers build every vertex array before the scene opens. A USD crate decodes each array
  value of a layer when the layer is read, whether or not a mesh uses it, and outside GLB
  `Scene.load` reads the whole main file first. The text formats OBJ, PLY and STL need one scan
  to find their ranges. `Prism.PrimitiveDecoder` already carries what an importer needs to
  describe such a primitive.
- Next: Keep large crate arrays as file ranges, and describe a static polygonal USD mesh with a
  primitive decoder. Do the same for FBX binary arrays, then Blender blocks, then the text
  formats. Generate a crate of several GiB, since no sample is that large.
- Done when: A scene larger than memory opens in each format with its hierarchy, bounds and
  materials, without an intermediate file. Its deferred primitives match those of an eager
  import, and skinned, morphed or subdivided meshes that stay eager are documented.
- Related: std.prism.import.002, std.prism.import.029, app.scope.model.035.
