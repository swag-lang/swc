#global internal

using Core, Core.Math, Swag

// One vertex of a traced primitive as the shaders read it: 48 bytes.
struct TracedVertex
{
    position: Vector3
    u:        f32
    normal:   Vector3
    v:        f32
    tangent:  Vector4     // Zero when the primitive has no texture coordinates.
}

// Keep the primary stream compact. When a primitive has extra attributes,
// append a parallel block after its vertices. The first two four-word
// records carry UV1..3 and the third one carries linear RGBA.
private func appendTraceExtras(vertices: *Array!{TracedVertex}, geometry: GeometryView)->u32
{
    if geometry.extras.count == 0
    {
        return 0
    }

    var cursor = 0_u64
    for vertex in geometry.vertices
    {
        // buildExtras starts at TEXCOORD_1. UV0 lives in the primary record
        // and only supplies defaults for absent sets in this extra record.
        var uv: [3] Vector2 = [vertex.texCoord, vertex.texCoord, vertex.texCoord]
        for set in geometry.extraSets
        {
            uv[set] = {geometry.extras[cursor], geometry.extras[cursor + 1]}
            cursor  += 2
        }

        var color = Vector4{1, 1, 1, 1}
        if geometry.hasColors
        {
            color  = {geometry.extras[cursor], geometry.extras[cursor + 1], geometry.extras[cursor + 2], geometry.extras[cursor + 3]}
            cursor += 4
        }

        vertices.add(TracedVertex{{uv[0].x, uv[0].y, uv[1].x}, uv[1].y, {uv[2].x, uv[2].y, 0}, 0, color})
    }

    return cast(u32, geometry.vertices.count)
}

// One triangle of a traced primitive: three indices in the vertex array, and its index within
// its primitive, which names its emissive triangle record.
struct TracedTriangle
{
    a:        u32
    b:        u32
    c:        u32
    original: u32
}

// Packs the revision in ascending word order for shaders that use 32-bit arithmetic.
func proxyPublicationWords(revision: u64)->Shading.U32x2
    => [cast(u32, revision & 0xFFFF_FFFF_u64), cast(u32, revision >> 32)]

// One primitive: the root of its hierarchy and its material.
struct TracedPrimitive
{
    root:          u32
    firstTriangle: u32
    material:      u32
    extraOffset:   u32     // Vertex displacement to the optional attributes, or zero.
    triangleCount: u32
    publication:   Shading.U32x2     // Revision of the proxy in the published geometry tables.
    padding:       u32
}

#assert(#sizeof(TracedPrimitive) == 2 * #sizeof(Vector4))

// One material as the shaders read it: eight four-word texels, texture mappings and volume attenuation.
struct TracedMaterial
{
    baseColor:         Vector4     // Linear base color and opacity.
    emission:          Vector3     // Emitted radiance, the emissive strength applied.
    flags:             u32         // Alpha, sidedness, lighting and transmission flags.
    surface:           Vector4     // Metallic, roughness, normal scale, specular factor.
    textures:          [4] u32     // Texture entries of the base color, metallic-roughness, normal and emissive maps.
    samplers:          [4] u32     // Their sampler entries.
    alphaCutoff:       f32
    opacityTexture:    u32
    opacitySampler:    u32
    ior:               f32         // Index of refraction of the dielectric.
    transmission:      Vector4     // Diffuse tint and factor, or the shell attenuation color and thickness over attenuation distance.
    transmissionMaps:  [4] u32     // Factor texture and sampler, then color texture and sampler.
    mappings:          [7] TextureMapping
    volumeAbsorption:  Vector4     // Attenuation color and distance in world units, zero distance for none.
    terrainLayers:     Shading.U32x4
    terrainParameters: Vector4
    reflection:        TextureMapping
}

#assert(#sizeof(TracedMaterial) == 27 * #sizeof(Vector4))

private struct TracedPlacementTransform
{
    toWorld, toObject: [3] Vector4
    deformation: u8
}

// One instance of a primitive in the world: 112 bytes.
struct TracedInstance
{
    toWorld:      [3] Vector4     // Rows of the affine transform to the world, for column vectors.
    toObject:     [3] Vector4     // Rows of its inverse.
    primitive:    u32
    coverageSeed: u32     // Coverage seed for blended geometry, world slot plus one for closed glass.
    offset:       f32     // How far the traced surface may lie from the drawn one, in world units: the error of a proxy level times the instance's largest scale.
    lightAndPose: u32     // Bit zero skips deforming geometry in probes. Upper bits hold the first emissive triangle plus one.
}

impl TracedInstance
{
    mtd const deforming()->bool => (.lightAndPose & 1) != 0
}

// Where the geometry of one primitive lies in the arrays of a [[RayScene]].
struct TracedSpan
{
    firstVertex: u32
    vertexCount: u32
    firstNode:   u32
    nodeCount:   u32
    streamed:    bool     // Whether it entered after the upload, through a proxy level of detail.
}

// The proxy level of detail of a streamed primitive, waiting for the next update of a
// [[RayScene]].
//
// Its hierarchy is built on the task pool as soon as it is staged, apart from the scene's
// arrays: its nodes count from zero and its leaves from its first triangle, until
// [[RayScene.insert]] moves them. The frame never builds a hierarchy.
struct StagedProxy
{
    primitive:      u32
    error:          f32     // How far its surface may lie from the primitive's, in local units.
    simplifyTo:     f32     // When positive, the error in local units its whole geometry is simplified to first.
    counted:        u64     // Triangles it adds to [[RayScene.stagedTriangles]], as staged.
    cancelled:      Swag.AtomicFlag
    source:         GeometryStreams
    sourceLoader:   maybe *Streaming.Loader
    sourceClaim:    Streaming.Request
    sourceGeometry: GeometryView
    sourceBytes:    u64
    sourceReleased: Swag.AtomicFlag
    extraOffset:    u32
    vertices:       Array!{TracedVertex}
    indices:        Array!{u32}
    nodes:          Array!{Gpu.BvhNode}
    triangles:      Array!{TracedTriangle}
    work:           Swag.Work
}

impl StagedProxy
{
    // Proxies of fewer triangles are traced as they are.
    const MinSimplified = 256_u64

    // Simplifies the whole geometry of the proxy when it asks to, then builds the hierarchy of
    // its triangles.
    mtd build()
    {
        defer
        {
            .indices.free()
            if .cancelled.isRaised()
            {
                .vertices.free()
                .nodes.free()
                .triangles.free()
            }
        }

        scope
        {
            let streams = #move .source
            defer
            {
                if let loader = .sourceLoader
                {
                    loader.release(.sourceClaim)
                    .sourceReleased.raise()
                }
            }

            if .cancelled.isRaised()
            {
                return
            }

            let geometry = .sourceLoader ? .sourceGeometry : streams.view(.indices.toSlice())
            if .sourceLoader
            {
                .indices.add(geometry.indices)
            }

            .vertices.reserve(geometry.vertices.count)
            for vertex in geometry.vertices
            {
                .vertices.add(TracedVertex{vertex.position, vertex.texCoord.x, vertex.normal, vertex.texCoord.y, vertex.tangent})
            }

            .extraOffset = appendTraceExtras(ref .vertices, geometry)
        }

        if .cancelled.isRaised()
        {
            return
        }

        if .simplifyTo > 0 and .indices.count / 3 > MinSimplified
        {
            var positions: Array!{Vector3}
            positions.reserve(.vertices.count)
            for vertex in .vertices.toSlice()[0 until (.extraOffset ? cast(u64, .extraOffset) : .vertices.count)]
            {
                positions.add(vertex.position)
            }

            var simplifier = MeshSimplifier.create(positions.toSlice(), .indices.toSlice())
            discard simplifier.reduce(0, .simplifyTo)
            let kept = simplifier.triangles()
            if kept.count and kept.count < .indices.count
            {
                .indices.clear()
                .indices.add(kept)
                .error = simplifier.error()
            }
        }

        if .cancelled.isRaised()
        {
            return
        }

        let triangleCount = .indices.count / 3
        var boxes: Array!{Bounds}
        boxes.reserve(triangleCount)
        for t in triangleCount
        {
            var box: Bounds
            for corner in 3_u32
            {
                box.add(.vertices[.indices[t * 3 + corner]].position)
            }

            boxes.add(box)
        }

        var order: Array!{u32}
        discard Gpu.buildBvh(boxes.toSlice(), 0, ref .nodes, ref order)
        if .cancelled.isRaised()
        {
            return
        }

        .triangles.reserve(triangleCount)
        for triangle in order
        {
            let first = cast(u64, triangle) * 3
            .triangles.add(TracedTriangle{.indices[first], .indices[first + 1], .indices[first + 2], triangle})
        }
    }
}

private struct ProxyGrowthPlan
{
    nodes, vertices, triangles: u64
    copiedBytes:               u64
}

// The published arrays stay readable while a worker copies the live prefixes. Append and
// compaction wait for these copies before modifying an array that the worker borrows.
#[Swag.NoCopy]
private struct ProxyStorageGrowth
{
    sourceNodes:     [..] const Gpu.BvhNode = []
    sourceVertices:  [..] const TracedVertex = []
    sourceTriangles: [..] const TracedTriangle = []
    nodes:           Array!{Gpu.BvhNode}
    vertices:        Array!{TracedVertex}
    triangles:       Array!{TracedTriangle}
    cancelled:       Swag.AtomicFlag
    work:            Swag.Work
}

private struct ProxyCompactionMove
{
    primitive:     u32
    source:        TracedSpan
    rootOffset:    u32
    oldTriangle:   u32
    triangleCount: u32
    firstNode:     u32
    firstVertex:   u32
    firstTriangle: u32
}

// The worker reads the published layout without changing primitive records. The renderer
// takes the completed arrays and rebases records at the start of their publication.
#[Swag.NoCopy]
private struct ProxyCompaction
{
    sourceNodes:     [..] const Gpu.BvhNode = []
    sourceVertices:  [..] const TracedVertex = []
    sourceTriangles: [..] const TracedTriangle = []
    baseNodes:       u64
    baseVertices:    u64
    baseTriangles:   u64
    moves:           Array!{ProxyCompactionMove}
    nodes:           Array!{Gpu.BvhNode}
    vertices:        Array!{TracedVertex}
    triangles:       Array!{TracedTriangle}
    cancelled:       Swag.AtomicFlag
    work:            Swag.Work
}

impl ProxyCompaction
{
    mtd copy()
    {
        if .cancelled.isRaised()
        {
            return
        }

        .nodes.add(.sourceNodes[until .baseNodes])
        .vertices.add(.sourceVertices[until .baseVertices])
        .triangles.add(.sourceTriangles[until .baseTriangles])
        for move in .moves
        {
            if .cancelled.isRaised()
            {
                return
            }

            let span = move.source
            .vertices.add(.sourceVertices[span.firstVertex until span.firstVertex + span.vertexCount])

            // An inner node names its left child, a leaf its first triangle.
            .nodes.add(.sourceNodes[span.firstNode until span.firstNode + span.nodeCount])
            for ref node in .nodes.toSlice()[move.firstNode to]
            {
                node.first = node.count ? node.first - move.oldTriangle + move.firstTriangle : node.first - span.firstNode + move.firstNode
            }

            .triangles.add(.sourceTriangles[move.oldTriangle until move.oldTriangle + move.triangleCount])
            for ref triangle in .triangles.toSlice()[move.firstTriangle to]
            {
                triangle.a = triangle.a - span.firstVertex + move.firstVertex
                triangle.b = triangle.b - span.firstVertex + move.firstVertex
                triangle.c = triangle.c - span.firstVertex + move.firstVertex
            }
        }
    }
}

// Counters of the traced scene of a [[Prism.Renderer]], for the streamed primitives that enter it
// through a proxy level of detail.
struct TracedSceneStats
{
    proxies:     u32     // Streamed primitives traced through their proxy level.
    staged:      u32     // Proxies resident and waiting for the next update.
    triangles:   u64     // Triangles the traced scene holds, every primitive included.
    bytes:       u64     // Bytes of its hierarchies, vertices and triangles.
    updates:     u32     // Updates that added or removed proxies since the upload.
    compactions: u32     // Of them, those that rewrote the arrays to drop departed proxies.
    updateTime:  u64     // Microseconds of CPU those updates took, building the hierarchies and writing them.
    lastUpdate:  u64     // Microseconds of the last one.
}

// One emissive triangle in the world: 80 bytes.
struct EmissiveTriangle
{
    a:           Vector3
    area:        f32
    b:           Vector3
    material:    u32
    c:           Vector3
    flags:       u32
    vertices:    [3] u32     // In light winding order, for separate emission and coverage coordinates.
    extraOffset: u32
    translation: Vector3     // Kept separate from the first corner and the two transformed edge vectors.
    probability: f32         // Probability of selecting this triangle by power.
}

// One punctual light as the shaders read it: 64 bytes.
struct TracedLight
{
    position:     Vector3
    range:        f32
    direction:    Vector3
    kind:         u32     // Light kind in the low bits and its baked shadow key above it.
    radiance:     Vector3
    area:         f32
    spotScale:    f32
    spotOffset:   f32
    indirectBias: f32
    twoSided:     f32
}

impl TracedLight
{
    func from(light: RenderLight)->TracedLight
    {
        // A ray samples the center. Convert nits to on-axis candela here and apply
        // the projected cosine at the hit. Punctual lights already store candela.
        var area = 0_f32
        if light.kind == .Rect
        {
            area = 4 * light.extentX * light.extentY
        }
        else if light.kind == .Disk
        {
            area = Math.ConstF32.Pi * light.extentX * light.extentX
        }

        let intensity = area > 0 ? light.radiance * area : light.radiance
        return {light.position, light.range, light.direction, cast(u32, light.kind) | (light.bakedShadowKey << Shading.LampKindBits),
                intensity, area, light.spotScale, light.spotOffset, light.indirectScale - 1, light.twoSided ? 1 : 0}
    }
}

// The inputs of the shared punctual table. The sun may replace an authored directional light.
struct TracedPunctualInput
{
    revision:  u64
    sun:       TracedLight
    headlight: TracedLight
    hasSun:    bool
}

impl TracedPunctualInput
{
    mtd const matches(other: *const TracedPunctualInput)->bool
    {
        return .revision == other.revision and
               .hasSun == other.hasSun and
               Memory.compare(ref .sun, ref other.sun, #sizeof(TracedLight)) == 0 and
               Memory.compare(ref .headlight, ref other.headlight, #sizeof(TracedLight)) == 0
    }
}

// A directional light with the world slot used to break brightness ties like the raster grid.
struct TracedDirectionalLight
{
    slot:  u64
    light: TracedLight
}

impl Shading.TraceFrame
{
    mtd const hasTop()->bool => .top != 0
}

// Returns the rows of `transform`, a matrix for row vectors, as an affine map for column vectors.
func affineRows(transform: Matrix4x4)->[3] Vector4
{
    var result: [3] Vector4
    for row in 3
    {
        result[row] = {transform.m[0, row], transform.m[1, row], transform.m[2, row], transform.m[3, row]}
    }

    return result
}

// Returns `values` as the 16-byte elements a storage array holds.
func elementsOf!{T}(values: [..] const T)->[..] const Vector4
{
    #assert(#sizeof(T) % #sizeof(Vector4) == 0)
    return Swag.makeSlice(cast([*] const Vector4, cast([*] const void, values.buffer)), values.count * #sizeof(T) / #sizeof(Vector4))
}

// The scene of the traced passes: what they need to cast rays against the world, shade what
// the rays hit, and sample its lights.
//
// The shaders traverse two levels of bounding volume hierarchies in software
// (`shaders/tracescene.swg`): one per primitive over its triangles in object space, built on the
// CPU once at upload with the surface area heuristic, and one over the instances of the world,
// rebuilt when the instance records or world boxes change. The same split, a bottom
// level per primitive and a top level of instances with a per-instance table, is the one ray
// queries over acceleration structures will use: only the traversal changes.
//
// The light list gathers the emissive triangles of the world, each with its world vertices,
// area and the power its material emits (emissive color times strength times the average of its
// emissive map at its corners and center), and an alias table chooses them in proportion to it.
// Punctual lights are listed as they are, and the environment is read from its radiance cube.
//
// The hierarchies hold the bind geometry of skinned and morphed primitives. Persistent probe
// lighting uses rigid surfaces, and screen-space lighting sees the current deformed pose.
//
// A primitive the renderer streams (std.prism.024) is traced through a fixed proxy level of
// detail, chosen from the spacing of the probes rather than from the camera, so that the traced
// scene does not change as the camera moves. [[RayScene.stage]] takes the proxy once it is
// resident; [[RayScene.update]] then adds the staged proxies together, appending their
// hierarchies to the arrays and writing only what was appended, coalescing ready proxies for
// one target frame interval when streaming asynchronously. Every
// update is an edit of the light the probes restart from. A primitive whose levels are released
// leaves at the next update, and the arrays are compacted once departed proxies hold as many
// triangles as the live ones. Each instance carries the error of its proxy in world units:
// probes push their hits back by it, and a ray leaving a drawn surface skips the stand-in of that
// surface within it (`shaders/tracescene.swg`).
// Read-only geometry for CPU focus rays. During a proxy transfer the top
// level still uses the primitive records and addresses of the published batch.
struct RayFocusGeometry
{
    nodes:      [..] const Gpu.BvhNode
    vertices:   [..] const TracedVertex
    triangles:  [..] const TracedTriangle
    primitives: [..] const TracedPrimitive
    previous:   maybe *const HashTable!{u32, TracedPrimitive}
}

impl RayFocusGeometry
{
    mtd const primitive(index: u32)->TracedPrimitive
    {
        let record = .primitives[index]
        return .previous ? .previous.getOrDefault(index, record) : record
    }
}

struct RayScene
{
    // Built at upload, then extended by the proxies of streamed primitives.
    blasNodes:   Array!{Gpu.BvhNode}
    vertices:    Array!{TracedVertex}
    triangles:   Array!{TracedTriangle}
    primitives:  Array!{TracedPrimitive}
    deformation: Array!{u8}     // Skin and morph topology present in each primitive.
    materials:   Array!{TracedMaterial}
    emission:    Array!{Array!{Vector3}}     // Share of its material's emission each triangle of each primitive emits; empty for none.

    // Streamed primitives, which enter and leave through their proxy levels.
    errors:             Array!{f32}              // Error of the geometry each primitive is traced with, in local units; zero when exact.
    spans:              Array!{TracedSpan}       // Where each primitive's geometry lies in the arrays.
    staged:             Array!{*StagedProxy}     // Proxies waiting for the next update, in the order they arrived, each building its hierarchy.
    retired:            Array!{*StagedProxy}     // Withdrawn proxies kept alive until their worker finishes.
    stagedTriangles:    u64
    leaving:            Array!{u32}     // Primitives that leave at the next update.
    entered:            Array!{u32}     // Primitives the last update added, for the acceleration structures.
    left:               Array!{u32}     // Primitives the last update removed.
    readySinceNs:       u64             // First service of the current ready group.
    placementNs:        f64             // Cost of the last full placement pass.
    baseVertices:       u64             // Ends of the arrays after the upload: a compaction moves only what follows.
    baseNodes:          u64
    baseTriangles:      u64
    garbage:            u64             // Triangles of departed proxies the arrays still hold.
    emptyNode:          u32             // An empty hierarchy, the root of a primitive without triangles.
    revision:           u64             // Changes with every update of the geometry.
    offsets:            bool = true     // Whether instances carry the error of their proxy; off only to measure what it prevents.
    counters:           TracedSceneStats
    publishedGeometry:  TracedSceneStats
    proxyTransfer:      u64
    proxyTransferWork:  ProfileWork
    proxyTransferBytes: u64
    pendingNodes:       ElementArray
    pendingVertices:    RayVertexStorage
    pendingTriangles:   ElementArray
    pendingPrimitives:  ElementArray
    pendingUpload:      bool     // Whether the CPU proxy batch still needs to reach the GPU.
    private proxyGrowth: maybe *ProxyStorageGrowth
    private proxyAppend: maybe *StagedProxy
    private proxyCompaction: maybe *ProxyCompaction
    compacted:          bool
    keptNodes:          u64
    keptVertices:       u64
    keptTriangles:      u64
    focusPrimitives:    HashTable!{u32, TracedPrimitive}     // Before records were edited by the unpublished batch.
    focusNodes:         Array!{Gpu.BvhNode}                 // The old layout retained only across a compaction.
    focusVertices:      Array!{TracedVertex}
    focusTriangles:     Array!{TracedTriangle}

    // Placement and emissive tables are reusable across views of the same world.
    preparedPlacement:  u64     // Placement revision the instance and light tables hold; zero to build them again.
    preparedSelection:  u64
    seedRevision:       u64
    selectedSeeds:      Array!{u32}
    preparedOffsets:    bool
    preparedIrradiance: u64     // Baked binding revision of the ordered instance table.
    preparedWorld:      u64     // Lifetime of the world whose placement order the hierarchy covers.
    placementCursor:    ChangeCursor     // World slot edits incorporated into the traced tables.
    placementStarts:    Array!{u32}      // First traced record of each world slot, plus one end index.
    preparedInstances:  u64     // Revision of its live instance set.
    placementBuildCost: f64     // Surface-area cost of the last full top-level build.
    placementCost:      f64     // Current cost, updated when a refit changes bounds.
    unwrittenLights:    bool     // Whether the light tables wait to be copied to the GPU.
    instanceDirty:      DirtyRecords     // Ordered instance records the GPU does not hold yet.
    unwrittenIrradiance: bool    // Whether the ordered baked irradiance indices need a copy.
    hierarchyDirty:     DirtyRecords     // Top-level BVH nodes the GPU does not hold yet.
    tlasNodes:          Array!{Gpu.BvhNode}
    hierarchyStarts:    Array!{u32}     // First leaf-order record below each node.
    instanceBoxes:      Array!{Bounds}     // Bounds of each dense instance, in the order of the world's slots.
    instanceOrder:      Array!{u32}     // Dense instance index of each record in leaf order.
    orderedLocations:   Array!{u32}     // Leaf-order location of each dense instance.
    instanceRevision:   u64     // Changes when the instance records or their leaf order may have changed.
    placementHash:           u64     // Hash of the geometry, material and instance records used by the probes.
    placementHashGeometry:   u64
    placementHashKnown:      bool
    placementRowsHash:       u64
    placementBlockHashes:    Array!{u64}
    placementDirtyBlocks:    Array!{u32}
    placementMaterialsHash:  u64
    placementMaterialsKnown: bool
    ordered:            Array!{TracedInstance}     // The instances in the order of the leaves of `tlasNodes`.
    lights:             Array!{EmissiveTriangle}
    lightWeights:       Array!{f32}
    lightShares:        Array!{Vector3}     // Power of each of `lights` per unit of its material's emission; empty when no clip changes a material.
    relit:              bool                // Whether an animated emission changed since `lightWeights` was filled.
    lightKeys:          Array!{#type [4] u32}     // Slot, generation, primitive and triangle count in proposal order.
    lightAreas:         Array!{f32}         // Reference area for each reservoir sample index.
    emittingArea:       f32                // Area of the current mesh-light proposals.
    sparseEmitters:     bool
    mixedEmitters:      bool
    lightRevision:      u64
    lightTable:         AliasTable
    punctual:           Array!{TracedLight}
    punctualInput:      TracedPunctualInput     // Inputs of the punctual records last uploaded.
    punctualCounts:     [2] u32     // Total and directional light counts, excluding the empty-table placeholder.
    punctualReady:      bool
    frameDirectionals:  Array!{TracedDirectionalLight}
    frameLocalLights:   Array!{TracedLight}
    frame:              Shading.TraceFrame

    // GPU copies. The probe trace shares the bindless tables with graphics ray passes and
    // streaming uploads. Its queue waits for the graphics handoff and any submitted uploads.
    blasNodeArray:         ElementArray = {concurrentRead: true}
    vertexArray:           RayVertexStorage
    triangleArray:         ElementArray = {concurrentRead: true}
    primitiveArray:        ElementArray = {concurrentRead: true}
    materialArray:         ElementArray = {concurrentRead: true}
    primitivesChanged:     bool              // Whether `primitives` changed material since `primitiveArray` was written.
    hasVariant:            bool              // Whether a material variant was ever shown: a proxy transfer under way may hold older materials.
    variantCandidates:     HashSet!{u32}     // Primitives a variant of which tests its hits.
    materialsDirty:        DirtyRecords      // Entries of `materials` that `materialArray` does not hold yet.
    tlasNodeArray:         ElementArray = {concurrentRead: true}
    instanceArray:         ElementArray = {concurrentRead: true}
    irradianceIndices:     Array!{u32}     // In the same order as `instanceBoxes`, allocated for baked scenes only.
    orderedIrradiance:     Array!{u32}     // In leaf order, as each ray names its instance.
    irradianceArray:       ElementArray = {concurrentRead: true}
    lightArray:            ElementArray = {concurrentRead: true}
    lightTableArray:       ElementArray = {concurrentRead: true}
    punctualArray:         ElementArray = {concurrentRead: true}
    punctualBounds:        TracedLightBounds
    frameArray:            ElementArray = {concurrentRead: true}
    environmentCube:       Descriptor
    environmentSampler:    Descriptor
    environmentShown:      maybe *const Environment     // Environment whose radiance cube is bound.
    brdfTexture:           TextureHandle
    brdfDescriptor:        Descriptor
    uploaded:              bool     // Whether `upload` ran since the last release.
    hasBlendedMaterials:   bool
    hasClosedGlass:        bool
    hasUnlitSurfaces:      bool     // A traced primitive can use an unlit material.
    hasLitSurfaces:        bool     // A traced primitive can use a lit material.
    metallicBlendMaterials: u32     // Lit blended materials whose base metalness permits a reflected visibility ray.
    complexProbeMaterials: u32      // Materials that need more than the opaque probe factors.
    factorGlassMaterials:  u32      // Of those, clear glass whose transmission uses only its constants.
    factorSheetMaterials:  u32      // Diffuse sheets whose surface and transmission use constants.
    animated:              Array!{bool}     // Whether a clip changes each material.
    animatesMaterials:     bool             // Whether a clip changes any material.
    emits:                 Array!{bool}     // Whether each material emits light, now or in a clip.
    materialRevision:      u64              // Values of the renderer's animated materials that `materials` hold.
    hasDiffuseSheets:      bool
    advancedProbeSurfaces: bool     // A traced primitive needs coverage, transmission or glossy probe rays.
    traceMaterials:        TraceMaterials     // What the materials of the traced primitives do to the rays, now or in a clip.
}

impl RayScene
{
    // The files that a shader needs to trace rays, then to know the surfaces that they hit.
    internal const SwagRays    = #run joined([RayVertexStorage.OneRange, swagFile("tracescene.swg", #include("shaders/tracescene.swg")), swagFile("tracefilms.swg", #include("shaders/tracefilms.swg")), swagFile("tracerays.swg", #include("shaders/tracerays.swg"))])
    internal const SwagSurface = #run joined([SwagAuthoredLighting, SwagMaterialData, swagFile("tracesurface.swg", #include("shaders/tracesurface.swg"))])

    // Its lights and the reflectance of its surfaces, after [[SwagSurface]].
    internal const SwagLights = #run joined([SwagReflectance, swagFile("tracelights.swg", #include("shaders/tracelights.swg"))])

    // Flags of `TracedMaterial.flags`.
    const UnlitFlag                = 1_u32
    const DoubleSidedFlag          = 2_u32
    const MaskedFlag               = 4_u32
    const DiffuseTransmissionFlag  = 8_u32
    const ShadowFilterFlag         = 16_u32
    const BlendedFlag              = 32_u32
    const SpecularTransmissionFlag = 64_u32
    const ThinGlassFlag            = 128_u32
    const TextureMappingFlag       = 256_u32     // The next seven bits mark the affine mappings.
    const ClosedGlassFlag          = 32768_u32
    const ProbeGlassFlag           = 65536_u32
    const VisibleEmissionOnlyFlag  = 131072_u32
    const ShadowlessFlag           = 262144_u32
    const FrontFaceShadowFlag      = 524288_u32
    const AlphaFlags               = MaskedFlag | BlendedFlag
    const DeformingLightFlag       = 0x80000000_u32     // In the flags of an emissive triangle alone.
    const RayCandidateFlags        = AlphaFlags |
                                     ShadowlessFlag |
                                     FrontFaceShadowFlag |
                                     ShadowFilterFlag |
                                     ThinGlassFlag |
                                     ProbeGlassFlag
    private const SkinDeformation  = 1_u8
    private const MorphDeformation = 2_u8

    func isThinGlass(material: Material)->bool
    {
        return not material.unlit and
               material.transmission == 1 and
               material.metallic == 0 and
               material.roughness == 0 and
               material.volume.thickness == 0 and
               material.alphaMode != .Blend and
               not material.texture(.Transmission).isPresent()
    }

    // Both shadow maps and probe rays filter along the incident direction.
    // Smooth absorbing shells use the authored thickness in mesh units.
    func isClearShell(material: Material)->bool
    {
        return not material.unlit and
               material.volume.thickness > 0 and
               (material.volume.attenuationDistance == Swag.F32.Inf or
                (material.volume.attenuationDistance > 0 and
                 material.roughness == 0 and
                 material.dispersion == 0 and
                 not material.texture(.Thickness).isPresent())) and
               material.transmission == 1 and
               material.alphaMode == .Opaque and
               (material.metallic < 1 or material.texture(.MetallicRoughness).isPresent()) and
               not material.texture(.Transmission).isPresent()
    }

    // Reports whether `device` runs the traced passes: compute and storage buffers.
    func isSupported(device: IDevice)->bool
    {
        let features = device.features()
        return features.compute and features.storageBuffers
    }

    mtd opDrop()
    {
        .cancelProxyAppend()
        .dropStaged()
        for proxy in .retired
        {
            proxy.work.wait()
            Memory.delete(proxy)
        }
    }

    // Releases the GPU copies and forgets the scene.
    mtd release(device: IDevice)
        where ends .emission
        where ends .retired
    {
        device.destroyDescriptor(.brdfDescriptor)
        .brdfTexture    = {}
        .brdfDescriptor = {}
        .cancelProxyAppend()
        if let growth = .proxyGrowth
        {
            growth.cancelled.raise()
            growth.work.wait()
            Memory.delete(growth)
            .proxyGrowth = null
        }

        if let compaction = .proxyCompaction
        {
            compaction.cancelled.raise()
            compaction.work.wait()
            Memory.delete(compaction)
            .proxyCompaction = null
        }

        .releaseProxyTransfer(device)
        .blasNodeArray.release(device)
        .vertexArray.release(device)
        .triangleArray.release(device)
        .primitiveArray.release(device)
        .materialArray.release(device)
        .materialsDirty    = {}
        .primitivesChanged = false
        .hasVariant        = false
        .variantCandidates.clear()
        .tlasNodeArray.release(device)
        .tlasNodes.clear()
        .hierarchyStarts.clear()
        .preparedPlacement  = 0
        .preparedWorld      = 0
        .preparedIrradiance = 0
        .placementCursor    = {}
        .placementStarts.clear()
        .selectedSeeds.clear()
        .seedRevision = 0
        .preparedInstances  = 0
        .placementBuildCost = 0
        .placementCost      = 0
        .unwrittenLights    = false
        .emittingArea       = 0
        .instanceDirty = {}
        .unwrittenIrradiance = false
        .hierarchyDirty = {}
        .instanceBoxes.clear()
        .orderedLocations.clear()
        .dropPlacementBlocks()
        .placementMaterialsKnown = false
        .ordered.clear()
        .instanceArray.release(device)
        .irradianceIndices = {}
        .orderedIrradiance = {}
        .irradianceArray.release(device)
        .lightArray.release(device)
        .lightTableArray.release(device)
        .punctualArray.release(device)
        .punctualBounds.data.release(device)
        .punctualBounds.index = 0
        .punctualReady = false
        .frameArray.release(device)
        device.destroyDescriptor(.environmentCube)
        device.destroyDescriptor(.environmentSampler)
        .environmentCube    = {}
        .environmentSampler = {}
        .environmentShown   = null
        .blasNodes.clear()
        .vertices.clear()
        .triangles.clear()
        .primitives.clear()
        .deformation.clear()
        .materials.clear()
        .emission.clear()
        .errors.clear()
        .spans.clear()
        .dropStaged()
        .leaving.clear()
        .entered.clear()
        .left.clear()
        .stagedTriangles = 0
        .readySinceNs    = 0
        .placementNs     = 0
        .garbage         = 0
        .counters        = {}
        .pendingUpload   = false
        .releaseFocusGeometry()
        .uploaded        = false
        .animated.clear()
        .animatesMaterials = false
        .relit = false
        .emits.clear()
        .materialRevision      = 0
        .hasBlendedMaterials   = false
        .hasClosedGlass        = false
        .hasUnlitSurfaces      = false
        .hasLitSurfaces        = false
        .metallicBlendMaterials = 0
        .complexProbeMaterials = 0
        .factorGlassMaterials  = 0
        .factorSheetMaterials  = 0
        .hasDiffuseSheets      = false
        .advancedProbeSurfaces = false
        .traceMaterials        = .Plain
    }

    // Builds the primitive hierarchies and the material table of `scene`, as `renderer` uploaded
    // it, and copies them to the GPU.
    mtd upload(device: IDevice, scene: *const Scene, renderer: *const Renderer) fail
    {
        .release(device)
        .materials.reserve(renderer.materials.count)
        .primitives.reserve(renderer.primitives.count)
        .deformation.reserve(renderer.primitives.count)
        .emission.reserve(renderer.primitives.count)
        .errors.reserve(renderer.primitives.count)
        .spans.reserve(renderer.primitives.count)
        let defaultMaterial = cast(u32, scene.materials.count)
        for index in renderer.materials.count
        {
            let material = index < scene.materials.count ? scene.materials[index] : Material{}
            .addTracedMaterial(renderer, cast(u32, index), material)
        }

        // The permutations of the traced passes are chosen for everything the clips can turn on.
        for ref material in renderer.animatedMaterials
        {
            .animatesMaterials        = true
            .animated[material.index] = true
            .emits[material.index]    = lightsScene(material.reach)
            discard .tracedMaterial(renderer, material.index, material.reach)
        }

        var boxes: Array!{Bounds}
        var order: Array!{u32}
        for mesh in scene.meshes
        {
            for primitive in mesh.primitives
            {
                let material    = primitive.material < defaultMaterial ? primitive.material : defaultMaterial
                // The rasterizer and ray queries share the same residency
                // order, including for primitives decoded before upload.
                if let streaming = renderer.meshStreaming where .primitives.count < streaming.byPrimitive.count
                {
                    let index = streaming.byPrimitive[.primitives.count]
                    if index != MeshStreaming.NotStreamed and streaming.meshes[index].eagerIndices
                    {
                        .addTracedPrimitive({material: material})
                        .deformation.add(0)
                        .emission.add({})
                        .errors.add(0)
                        .spans.add({})
                        .addVariants(cast(u32, .primitives.count - 1), primitive)
                        continue
                    }
                }

                let firstVertex = cast(u32, .vertices.count)
                let streams     = GeometryStreams.build(primitive)
                for vertex in streams.vertices
                {
                    .vertices.add(TracedVertex{vertex.position, vertex.texCoord.x, vertex.normal, vertex.texCoord.y, vertex.tangent})
                }

                // Triangles of the primitive, in object space.
                let triangleCount = primitive.triangleCount()
                boxes.clear()
                for t in triangleCount
                {
                    var box: Bounds
                    for corner in 3_u32
                    {
                        box.add(primitive.positions[primitive.indices[t * 3 + corner]])
                    }

                    boxes.add(box)
                }

                let firstTriangle = cast(u32, .triangles.count)
                let root = Gpu.buildBvh(boxes.toSlice(), firstTriangle, ref .blasNodes, ref order)
                for t in order
                {
                    let i = cast(u64, t) * 3
                    .triangles.add(TracedTriangle{firstVertex + primitive.indices[i], firstVertex + primitive.indices[i + 1], firstVertex + primitive.indices[i + 2], t})
                }

                let extraOffset = appendTraceExtras(ref .vertices, streams.view(primitive.indices.toSlice()))
                .addTracedPrimitive({root: root, firstTriangle: firstTriangle, material: material, extraOffset: extraOffset, triangleCount: cast(u32, triangleCount)})
                let skin  = primitive.influences.isEmpty() ? 0_u8 : SkinDeformation
                let morph = primitive.targets.isEmpty() ? 0_u8 : MorphDeformation
                .deformation.add(skin | morph)
                .emission.add(.sceneEmission(renderer, scene, primitive, material))
                .errors.add(0)
                .spans.add(TracedSpan{firstVertex, cast(u32, .vertices.count) - firstVertex, root, cast(u32, .blasNodes.count) - root, false})
                .addVariants(cast(u32, .primitives.count - 1), primitive)
            }
        }

        // The root of the primitives without triangles, whose proxies have not entered or left.
        // An empty scene still binds one element of each table, which rays miss.
        .emptyNode = cast(u32, .blasNodes.count)
        .blasNodes.add(Gpu.BvhNode{lo: {1, 1, 1}, hi: {-1, -1, -1}})
        if .vertices.isEmpty()
        {
            .vertices.add(TracedVertex{})
        }

        if .triangles.isEmpty()
        {
            .triangles.add(TracedTriangle{})
        }

        if .primitives.isEmpty()
        {
            .primitives.add(TracedPrimitive{root: .emptyNode})
            .errors.add(0)
            .spans.add(TracedSpan{})
        }

        .baseVertices  = .vertices.count
        .baseNodes     = .blasNodes.count
        .baseTriangles = .triangles.count
        try .blasNodeArray.write(device, elementsOf(.blasNodes.toSlice()))
        try .vertexArray.write(device, elementsOf(.vertices.toSlice()), device.features().maxStorageBufferBytes)
        try .triangleArray.write(device, elementsOf(.triangles.toSlice()))
        try .primitiveArray.write(device, elementsOf(.primitives.toSlice()))
        try .materialArray.write(device, elementsOf(.materials.toSlice()))
        .uploaded = true
    }

    // Prepares the instance hierarchy and lights of `world` and assembles the frame constants.
    // `headlight` lights a world without any punctual lights. [[writeFrame]] publishes the
    // constants once the traversal has been selected.
    mtd prepareFrame(device: IDevice, world: *const RenderWorld, frame: Shading.TraceFrame, environment: *const Environment, cubeSampler: SamplerHandle, brdfTable: TextureHandle, headlight: TracedLight, sun: RenderLight) fail
    {
        Swag.assert(.uploaded, "upload a scene before tracing it")
        .frame = frame

        try .preparePlacements(device, world)

        try .preparePunctualLights(device, world, headlight, sun)
        .frame.counts = [cast(u32, .lightWeights.count), .punctualCounts[0], .punctualCounts[1], frame.counts[3]]
        .frame.punctualBounds   = .punctualBounds.index
        if .sparseEmitters and not .lightWeights.isEmpty()
        {
            .frame.counts[3] |= Shading.FrameSparseEmitters
        }
        else if .mixedEmitters and not .lightWeights.isEmpty()
        {
            .frame.counts[3] |= Shading.FrameMixedEmitters
        }

        if .hasUnlitSurfaces
        {
            .frame.counts[3] |= Shading.FrameUnlitSurfaces
        }

        try .prepareEnvironment(device, environment, cubeSampler)
        if .brdfTexture.id != brdfTable.id
        {
            let descriptor = brdfTable.isValid() ? try device.createTextureDescriptor(brdfTable) : Descriptor{}
            device.destroyDescriptor(.brdfDescriptor)
            .brdfTexture    = brdfTable
            .brdfDescriptor = descriptor
        }

        .frame.environmentRotation = columnsOf(environment.uniforms().rotation)
        .frame.environment         = [environment.intensity, cast #bit (f32, .environmentCube.index), cast #bit (f32, .environmentSampler.index), cast #bit (f32, .brdfDescriptor.index)]
    }

    // Camera motion affects the shared light table only when the view supplies its headlight.
    private mtd preparePunctualLights(device: IDevice, world: *const RenderWorld, headlight: TracedLight, sun: RenderLight) fail
    {
        let input = TracedPunctualInput{revision: world.lightingRevision,
                                        hasSun: sun.live,
                                        sun: sun.live ? TracedLight.from(sun) : TracedLight{},
                                        headlight: not world.lightCount() and
                                                   not sun.live and
                                                   not headlight.radiance.isZero() ? headlight : TracedLight{}}
        if .punctualReady and .punctualInput.matches(ref input)
        {
            return
        }

        .frameDirectionals.clear()
        .frameLocalLights.clear()
        let lights      = world.lights.records.toSlice()
        let sunSlot     = solarLightSlot(lights, sun)
        let countLights = lights.count + cast(u64, sunSlot == lights.count)
        for slot in countLights
        {
            let light = slot == sunSlot ? sun : lights[slot]
            if light.live
            {
                let traced = TracedLight.from(light)
                if light.kind == .Directional
                {
                    .frameDirectionals.add({slot, traced})
                }
                else
                {
                    .frameLocalLights.add(traced)
                }
            }
        }

        // Keep the same brightest directional sources as the raster light grid.
        .frameDirectionals.sort(func(a, b: TracedDirectionalLight)->s32
        {
            let brightnessA = a.light.radiance.x + a.light.radiance.y + a.light.radiance.z
            let brightnessB = b.light.radiance.x + b.light.radiance.y + b.light.radiance.z
            return brightnessA > brightnessB ? -1 : brightnessA < brightnessB ? 1 : a.slot <=> b.slot
        })
        let prefix = cast(u32, Math.min(.frameDirectionals.count, LightGrid.MaxDirectionalLights))
        let keepBounds = .unchangedLightBounds(prefix)
        .punctualReady = false
        .punctual.clear()
        for light, index in .frameDirectionals where index < prefix
        {
            .punctual.add(light.light)
        }

        var directionals = prefix
        for light in .frameLocalLights
        {
            .punctual.add(light)
        }

        if not input.headlight.radiance.isZero()
        {
            .punctual.add(input.headlight)
            directionals = 1
        }

        let count = cast(u32, .punctual.count)
        if not count
        {
            .punctual.add(TracedLight{})
        }

        try .punctualArray.write(device, elementsOf(.punctual.toSlice()))
        if not keepBounds
        {
            try .punctualBounds.prepare(device, .punctual.toSlice()[0 until count], directionals)
        }

        .punctualInput  = input
        .punctualCounts = [count, directionals]
        .punctualReady  = true
    }

    // The index addresses the existing record order. Only changes to a finite bound or to its
    // slot in that order need a rebuild. Color, intensity and direction all stay in the lamp table.
    private mtd const unchangedLightBounds(prefix: u32)->bool
    {
        if not .punctualReady or .punctualBounds.index == 0 or prefix != .punctualCounts[1] or
           .frameLocalLights.count != .punctualCounts[0] - prefix
        {
            return false
        }

        for ref light, index in .frameLocalLights
        {
            let previous = ref .punctual[prefix + index]
            if light.range != previous.range or (light.range > 0 and light.position != previous.position)
            {
                return false
            }
        }

        return true
    }

    // Publishes the constants after selecting the traversal. A zero address selects the
    // software hierarchy.
    mtd writeFrame(device: IDevice, top: u64) fail
    {
        .frame.top = top
        .frame.irradiance.y = .orderedIrradiance.isEmpty() ? 0 : .irradianceArray.descriptor.index
        let frameElements = Swag.makeSlice(cast([*] const Vector4, cast(*const void, ref .frame)), #sizeof(Shading.TraceFrame) / #sizeof(Vector4))
        try .frameArray.write(device, frameElements)
    }

    // Reports whether a primitive of the uploaded scene emits light.
    mtd const hasLights()->bool
    {
        for emission in .emission where not emission.isEmpty()
        {
            return true
        }

        return false
    }

    // Returns the tables that the shaders of this frame trace with.
    mtd const tables()->Shading.TraceScene
        =>
    {geometry: [.blasNodeArray.descriptor.index, .vertexArray.binding(), .triangleArray.descriptor.index, .primitiveArray.descriptor.index],
     world: [.tlasNodeArray.descriptor.index, .instanceArray.descriptor.index, .materialArray.descriptor.index, .frameArray.descriptor.index],
     lights: [.lightArray.descriptor.index, .lightTableArray.descriptor.index, .punctualArray.descriptor.index, .vertexArray.pageShift]}
}

internal impl RayScene
{
    private const PlacementBlockRows = 128_u64

    // All probe views share these tables. Recompute only the instance blocks touched by sparse
    // placement edits. Seeding each block's digest with its index keeps the combined hash
    // sensitive to block order.
    mtd probePlacementHash()->u64
    {
        if not .placementHashKnown or .placementHashGeometry != .revision
        {
            if not .placementMaterialsKnown
            {
                let materials = .materials.toSlice()
                let bytes = Swag.makeSlice(cast([*] const u8, materials.buffer), materials.count * #sizeof(TracedMaterial))
                .placementMaterialsHash = Hash.xxHash64(bytes)
                .placementMaterialsKnown = true
            }

            .refreshPlacementBlocks()
            let signature = [.revision, .placedCount(), .placementRowsHash, .placementMaterialsHash]
            .placementHash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref signature), #sizeof(signature)))
            .placementHashGeometry = .revision
            .placementHashKnown = true
        }

        return .placementHash
    }

    private mtd const hashPlacementBlock(block: u64)->u64
    {
        let start = block * PlacementBlockRows
        let count = Math.min(.placedCount() - start, PlacementBlockRows)
        var rows: [PlacementBlockRows] TracedInstance
        for row in count
        {
            rows[row] = deref .placedInstance(start + row)
        }

        let bytes = Swag.makeSlice(cast([*] const u8, ref rows), count * #sizeof(TracedInstance))
        return Hash.xxHash64(bytes, block)
    }

    private mtd refreshPlacementBlocks()
        where ends .placementBlockHashes
    {
        if .placementBlockHashes.isEmpty()
        {
            let count = (.placedCount() + PlacementBlockRows - 1) / PlacementBlockRows
            .placementBlockHashes.resize(count)
            .placementRowsHash = 0
            for block in count
            {
                let digest = .hashPlacementBlock(block)
                .placementBlockHashes[block] = digest
                .placementRowsHash ^= digest
            }
        }
        else
        {
            for block in .placementDirtyBlocks
            {
                let digest = .hashPlacementBlock(block)
                .placementRowsHash ^= .placementBlockHashes[block] ^ digest
                .placementBlockHashes[block] = digest
            }
        }

        .placementDirtyBlocks.clear()
    }

    private mtd dropPlacementBlocks()
    {
        .placementBlockHashes.clear()
        .placementDirtyBlocks.clear()
        .placementHashKnown = false
    }

    private mtd markPlacementBlock(row: u64)
        where ends .placementDirtyBlocks
    {
        if .placementBlockHashes.isEmpty()
        {
            return
        }

        let block = cast(u32, row / PlacementBlockRows)
        if not .placementDirtyBlocks.isEmpty() and .placementDirtyBlocks.back() == block
        {
            return
        }

        if .placementDirtyBlocks.count < .placementBlockHashes.count
        {
            .placementDirtyBlocks.add(block)
        }
        else
        {
            .dropPlacementBlocks()
        }
    }

    private const MinRefitPlacements = 64_u64
    private const SparseRefitLimit = 64_u64
    private const RefitCostLimit = 1.4_f64

    private func hierarchyNodeCost(node: *const Gpu.BvhNode)->f64
    {
        return cast(f64, Gpu.boxArea({min: node.lo, max: node.hi})) * Math.max(node.count, 1)
    }

    private mtd refitPlacementNode(index: u64)->f64
    {
        let node = ref .tlasNodes[index]
        var bounds: Bounds
        if node.count
        {
            for item in node.first until node.first + node.count
            {
                bounds.add(.instanceBoxes[.instanceOrder[item]])
            }
        }
        else
        {
            let left  = ref .tlasNodes[node.first]
            let right = ref .tlasNodes[node.first + 1]
            bounds.add(Bounds{min: left.lo, max: left.hi})
            bounds.add(Bounds{min: right.lo, max: right.hi})
        }

        let lo = bounds.isEmpty() ? Vector3{1, 1, 1} : bounds.min
        let hi = bounds.isEmpty() ? Vector3{-1, -1, -1} : bounds.max
        if not Memory.bytesEqual(ref node.lo, ref lo) or not Memory.bytesEqual(ref node.hi, ref hi)
        {
            node.lo = lo
            node.hi = hi
            .hierarchyDirty.mark(index)
        }

        return cast(f64, Gpu.boxArea(bounds)) * Math.max(node.count, 1)
    }

    // Children follow parents in the BVH. A larger move batch traverses the nodes once in reverse
    // storage order so each parent's children are current.
    private mtd refitPlacementHierarchy()->f64
    {
        var cost = 0.0_f64
        for index in reversed(.tlasNodes.count)
        {
            cost += .refitPlacementNode(index)
        }

        return cost
    }

    // A small batch follows the changed records' leaf ranges from the root, then refits each
    // distinct leaf and ancestor bottom-up. The other nodes keep their bounds and cost.
    private mtd refitPlacementPaths(moved: [..] const u32)->f64
    {
        var paths: Array!{u32}
        paths.reserve(moved.count * 16)
        for placement in moved
        {
            let location = .orderedLocations[placement]
            var index = 0_u32
            for
            {
                paths.add(index)
                let node = ref .tlasNodes[index]
                if node.count
                {
                    break
                }

                let right = node.first + 1
                index = location < .hierarchyStarts[right] ? node.first : right
            }
        }

        if moved.count > 1
        {
            Slice.sort(paths.toSlice())
        }

        var cost = .placementCost
        var last = Swag.U32.Max
        for i in reversed(paths.count)
        {
            let index = paths[i]
            if index != last
            {
                let before = hierarchyNodeCost(ref .tlasNodes[index])
                cost += .refitPlacementNode(index) - before
                last = index
            }
        }

        return cost
    }

    // Returns whether a full build produced a new leaf order.
    private mtd updatePlacementHierarchy(allowRefit: bool, moved: [..] const u32)->bool
    {
        if allowRefit
        {
            let cost = moved.count ? .refitPlacementPaths(moved) : .refitPlacementHierarchy()
            if cost >= 0 and cost <= .placementBuildCost * RefitCostLimit
            {
                .placementCost = cost
                return false
            }
        }

        .tlasNodes.clear()
        discard Gpu.buildBvh(.instanceBoxes.toSlice(), 0, ref .tlasNodes, ref .instanceOrder)
        .reorderInstances()
        .orderedLocations.resize(.instanceOrder.count)
        for instance, location in .instanceOrder
        {
            .orderedLocations[instance] = cast(u32, location)
        }

        .hierarchyDirty.markAll()
        .placementBuildCost = 0
        .hierarchyStarts.clear()
        if .placedCount() >= MinRefitPlacements
        {
            .hierarchyStarts.resize(.tlasNodes.count)
            for index in reversed(.tlasNodes.count)
            {
                let node = ref .tlasNodes[index]
                .hierarchyStarts[index] = node.count ? node.first : .hierarchyStarts[node.first]
                .placementBuildCost += hierarchyNodeCost(node)
            }
        }

        .placementCost = .placementBuildCost
        return true
    }

    private func transformOfPlacement(world: *const RenderWorld, slot: u64)->TracedPlacementTransform
    {
        let transform = world.transforms[slot]
        // The rows of the normal matrix are the inverse's columns for the shader.
        let inverse = world.normalMatrix(slot).m
        let toObject: [3] Vector4 = [{inverse[0, 0], inverse[0, 1], inverse[0, 2], inverse[0, 3]},
                                     {inverse[1, 0], inverse[1, 1], inverse[1, 2], inverse[1, 3]},
                                     {inverse[2, 0], inverse[2, 1], inverse[2, 2], inverse[2, 3]}]
        let skin  = world.jointCounts[slot] != 0 ? SkinDeformation : 0_u8
        let morph = world.weightCounts[slot] != 0 ? MorphDeformation : 0_u8
        return {affineRows(transform), toObject, skin | morph}
    }

    // Reports whether rays can hit `primitive`: a streamed one has no hierarchy until its proxy arrives.
    private mtd const hasGeometry(primitive: u32)->bool => .primitives[primitive].triangleCount != 0

    private mtd const instanceOfPlacement(primitive, slot: u32, transform: Matrix4x4, placement: *const TracedPlacementTransform)->TracedInstance
    {
        var instance = TracedInstance{toWorld: placement.toWorld, toObject: placement.toObject, primitive: primitive}
        if .offsets and .errors[primitive] > 0
        {
            instance.offset = .errors[primitive] * largestScale(transform)
        }

        if .hasClosedGlass and (.materials[.primitives[primitive].material].flags & ClosedGlassFlag) != 0
        {
            instance.coverageSeed = slot + 1
        }

        instance.lightAndPose = cast(u32, (.deformation[primitive] & placement.deformation) != 0)
        return instance
    }

    // Returns the number of ray instances of the world.
    mtd const placedCount()->u64 => .instanceBoxes.count

    // Returns ray instance `index`, counted in the order of the world's slots.
    mtd const placedInstance(index: u64)->*const TracedInstance => ref .ordered[.orderedLocations[index]]

    // Moves the ray instances from the leaf order that `orderedLocations` tells to that of
    // `instanceOrder`, which a full build just wrote.
    private mtd reorderInstances()
    {
        var moved: Array!{TracedInstance}
        moved.reserve(Math.max(.instanceOrder.count, 1))
        for index in .instanceOrder
        {
            moved.add(deref .placedInstance(index))
        }

        // The table of an empty world still binds one record.
        if moved.isEmpty()
        {
            moved.add(TracedInstance{})
        }

        .ordered = #move moved
        .instanceDirty.markAll()
    }

    // Copies the authored binding indices into the order the ray hierarchy uses.
    private mtd repackOrderedIrradiance()
    {
        .orderedIrradiance.clear()
        if not .irradianceIndices.isEmpty()
        {
            .orderedIrradiance.resize((.irradianceIndices.count + 3) & ~3_u64)
            for index, leaf in .instanceOrder
            {
                .orderedIrradiance[leaf] = .irradianceIndices[index]
            }
        }

        .unwrittenIrradiance = true
    }

    // Small edits in a nonblended scene need only the changed world slots when the baked
    // bindings stay fixed. Validate the placement and light ranges before writing.
    private mtd tryPlaceChanges(world: *const RenderWorld, revision: u64)->bool
    {
        if .preparedPlacement == 0 or .preparedWorld != world.lifetime or .preparedInstances != world.instancesRevision or
           .preparedOffsets != .offsets or .placementStarts.count != world.slotCount() + 1 or .tlasNodes.isEmpty() or
           .placedCount() < MinRefitPlacements or .placementBuildCost <= 0 or not Math.isFinite(.placementBuildCost)
        {
            return false
        }

        if .hasBlendedMaterials or .hasVariant or .primitivesChanged or
           .preparedIrradiance != world.irradianceBindingRevision
        {
            return false
        }

        let cursor = world.changeCursor()
        if cursor.origin != .placementCursor.origin or cursor.serial <= .placementCursor.serial or
           cursor.serial - .placementCursor.serial > SparseRefitLimit
        {
            return false
        }

        var slots: Array!{u32}
        if not world.changedSlots(.placementCursor, ref slots)
        {
            return false
        }

        Slice.sort(slots.toSlice())
        var touched = 0_u64
        var unique = 0_u64
        for i in slots.count
        {
            let slot = slots[i]
            if unique and slots[unique - 1] == slot
            {
                continue
            }

            if slot >= world.slotCount()
            {
                return false
            }

            let start = .placementStarts[slot]
            let span = .placementStarts[slot + 1] - start
            let mesh = world.meshes[slot]
            if mesh == NoMesh or world.singular[slot] or not RenderWorld.tracesCell(world.cellFades[slot])
            {
                if span
                {
                    return false
                }

                continue
            }

            var placed = 0_u32
            for primitive in world.meshFirst[mesh] until world.meshFirst[mesh + 1] where .hasGeometry(cast(u32, primitive))
            {
                if placed == span or .placedInstance(start + placed).primitive != primitive
                {
                    return false
                }

                placed += 1
            }

            if placed != span
            {
                return false
            }

            touched += span
            if touched > Math.min(SparseRefitLimit, .placedCount() / 16)
            {
                return false
            }

            if not .lightKeys.isEmpty()
            {
                for index in start until start + span
                {
                    let instance = .placedInstance(index)
                    let light    = instance.lightAndPose >> 1
                    if light and cast(u64, light - 1) + .primitives[instance.primitive].triangleCount > .lightWeights.count
                    {
                        return false
                    }
                }
            }

            slots[unique] = slot
            unique += 1
        }

        var moved: [SparseRefitLimit] u32
        var movedCount = 0_u64
        var changed = false
        var movedLights = false
        for slot in slots.toSlice()[0 until unique]
        {
            let transform = world.transforms[slot]
            let placement = transformOfPlacement(world, slot)
            for index in .placementStarts[slot] until .placementStarts[slot + 1]
            {
                let previous  = .placedInstance(index)
                let primitive = previous.primitive
                let light     = previous.lightAndPose >> 1
                var instance  = .instanceOfPlacement(primitive, slot, transform, ref placement)
                instance.lightAndPose |= light << 1
                if not Memory.bytesEqual(previous, ref instance)
                {
                    .markPlacementBlock(index)
                    let location = .orderedLocations[index]
                    .ordered[location] = instance
                    .instanceDirty.mark(location)
                    changed = true

                    if light
                    {
                        .writeLightTriangles(primitive, transform, instance.deforming(), light - 1)
                        movedLights = true
                    }
                }

                let box = world.primitiveBoxes[primitive].transformed(transform).toBounds()
                if not Memory.bytesEqual(ref .instanceBoxes[index], ref box)
                {
                    .instanceBoxes[index] = box
                    moved[movedCount] = index
                    movedCount += 1
                }
            }
        }

        if movedCount
        {
            if .updatePlacementHierarchy(true, moved[0 until movedCount]) and not .irradianceIndices.isEmpty()
            {
                .repackOrderedIrradiance()
            }
        }

        if changed or movedCount
        {
            .instanceRevision += 1
            .placementHashKnown = false
        }

        if movedLights
        {
            discard .refreshAnimatedLightWeights()
            .finishLightChanges(false)
        }
        else
        {
            if movedCount
            {
                .updateEmitterSparsity()
            }

            .relight()
        }

        .preparedPlacement = revision
        .placementCursor = cursor
        return true
    }

    // Builds the view-independent ray instances and emissive lights of `world` when their inputs
    // changed since the last build, on the CPU alone; [[RayScene.writePlacements]] copies them to
    // the GPU. A frame builds them while the passes of the frame before record, which read none of
    // them.
    mtd place(world: *const RenderWorld)
    {
        // Geometry changed on the CPU. Keep the matching published placements until its
        // replacement tables can be swapped with them.
        if .pendingUpload
        {
            return
        }

        let revision = world.placementRevision
        let selection = ref world.raySelection
        let sameSelection = selection.revision == .preparedSelection
        if sameSelection and revision != 0 and revision == .preparedPlacement and .offsets == .preparedOffsets and
           .preparedIrradiance == world.irradianceBindingRevision
        {
            .relight()
            return
        }

        if sameSelection and not selection.active and .tryPlaceChanges(world, revision)
        {
            return
        }

        var placing: Time.Stopwatch
        placing.start()
        defer { .placementNs = cast(f64, placing.elapsedMicroseconds()) * 1000 }

        // A sparse edit to the current world can keep the topology. A new world, a change to
        // its live set or too many changed bounds take the full build path.
        var allowRefit = .preparedPlacement != 0 and not .tlasNodes.isEmpty() and .offsets == .preparedOffsets and
                         .preparedWorld == world.lifetime and .preparedInstances == world.instancesRevision and
                         .placedCount() >= MinRefitPlacements and .placementBuildCost > 0 and Math.isFinite(.placementBuildCost)
        let refitBudget = .placedCount() / 16
        var movedBoxes = 0_u64
        var movedBounds: [SparseRefitLimit] u32

        // Publish only once all tables are built.
        .preparedPlacement = 0

        // The records may stay identical after a placement revision, for example after moving a light.
        // Compare both inputs exactly: a rotation can preserve the box but change the hit.
        var rebuild = .tlasNodes.isEmpty()
        var changed = false
        var irradianceChanged = false
        var rewriteInstances = false
        var patchedInstances = 0_u64
        let patchLimit = Math.max(16, .placedCount() / 8)
        var count = 0_u64
        if not .placedCount()
        {
            .ordered.clear()
        }

        .lights.clear()
        .lightWeights.clear()
        .lightShares.clear()
        .relit = false
        var emitters   = 0_u64
        var reassigned = false
        var coverageSeeds: Array!{u32}
        if not sameSelection or not selection.active or not revision or revision != .seedRevision or .preparedWorld != world.lifetime
        {
            .selectedSeeds.clear()
        }
        let hasIrradiance = not world.irradianceSlots.isEmpty()
        let trackSlots = not selection.active and world.liveCount >= MinRefitPlacements and not .hasBlendedMaterials and not .hasVariant
        .placementStarts.resize(trackSlots ? world.slotCount() + 1 : 0)
        if not hasIrradiance and not .irradianceIndices.isEmpty()
        {
            .irradianceIndices.clear()
            irradianceChanged = true
        }

        let candidates = selection.active ? selection.slots.count : world.slotCount()
        for index in candidates
        {
            let slot = selection.active ? cast(u64, selection.slots[index]) : index
            if trackSlots
            {
                .placementStarts[slot] = cast(u32, count)
            }

            let mesh = world.meshes[slot]
            if mesh == NoMesh or
               world.singular[slot] or
               not RenderWorld.tracesCell(world.cellFades[slot])
            {
                continue
            }

            // A primitive whose geometry has not arrived traces nothing. Its publication places it.
            var first = world.meshFirst[mesh]
            let end   = world.meshFirst[mesh + 1]
            while first < end and not .hasGeometry(first)
            {
                first += 1
            }

            if first == end
            {
                continue
            }

            let transform = world.transforms[slot]
            let placement = transformOfPlacement(world, slot)
            let irradiance = hasIrradiance ? world.bakedIrradianceOf(cast(u32, slot)) : 0
            for primitive in first until end where .hasGeometry(cast(u32, primitive))
            {
                var instance = .instanceOfPlacement(cast(u32, primitive), cast(u32, slot), transform, ref placement)
                if .hasBlendedMaterials and .materials[.primitives[primitive].material].flags & BlendedFlag
                {
                    if selection.active
                    {
                        // Proxy publication changes the ray tables independently of
                        // the authored placements. Reuse their stable identities.
                        if .selectedSeeds.isEmpty()
                        {
                            .selectedSeeds = placementCoverageSeeds(world)
                            .seedRevision = revision
                        }

                        instance.coverageSeed = .selectedSeeds[index]
                    }
                    else
                    {
                        if coverageSeeds.isEmpty()
                        {
                            coverageSeeds = placementCoverageSeeds(world)
                        }

                        instance.coverageSeed = coverageSeeds[slot]
                    }
                }

                if not .emission[primitive].isEmpty()
                {
                    // A transform change moves a proposal but preserves its barycentrics.
                    let key: [4] u32 = [cast(u32, slot), world.generations[slot], cast(u32, primitive), .primitives[primitive].triangleCount]
                    if emitters == .lightKeys.count
                    {
                        .lightKeys.add(key)
                        reassigned = true
                    }
                    else if Memory.compare(ref key, ref .lightKeys[emitters], #sizeof(key)) != 0
                    {
                        .lightKeys[emitters] = key
                        reassigned = true
                    }

                    emitters += 1
                    instance.lightAndPose |= (cast(u32, .lights.count) + 1) << 1
                    .addLights(cast(u32, primitive), transform, instance.deforming())
                }

                if hasIrradiance
                {
                    if count == .irradianceIndices.count
                    {
                        .irradianceIndices.add(irradiance)
                        irradianceChanged = true
                    }
                    else if .irradianceIndices[count] != irradiance
                    {
                        .irradianceIndices[count] = irradiance
                        irradianceChanged = true
                    }
                }

                let box = world.primitiveBoxes[primitive].transformed(transform).toBounds()
                if count == .placedCount()
                {
                    .orderedLocations.add(cast(u32, .ordered.count))
                    .ordered.add(instance)
                    .instanceBoxes.add(box)
                    rebuild = true
                    allowRefit = false
                }
                else
                {
                    if (rebuild and not allowRefit) or not Memory.bytesEqual(ref .instanceBoxes[count], ref box)
                    {
                        .instanceBoxes[count] = box
                        rebuild = true
                        if allowRefit
                        {
                            if movedBoxes < movedBounds.count
                            {
                                movedBounds[movedBoxes] = cast(u32, count)
                            }

                            movedBoxes += 1
                            allowRefit = movedBoxes <= refitBudget
                        }
                    }

                    // Update rows where the shaders already find them. A full rebuild moves them
                    // to the new leaf order later. It and a dense edit upload the entire table.
                    let fullBuild = rebuild and not allowRefit
                    let location  = .orderedLocations[count]
                    if fullBuild or not Memory.bytesEqual(ref .ordered[location], ref instance)
                    {
                        .ordered[location] = instance
                        changed = true
                        rewriteInstances = rewriteInstances or fullBuild or patchedInstances >= patchLimit
                        if not rewriteInstances
                        {
                            .instanceDirty.mark(location)
                            patchedInstances += 1
                        }
                    }
                }

                count += 1
            }
        }

        if trackSlots
        {
            .placementStarts[world.slotCount()] = cast(u32, count)
        }

        rebuild = rebuild or count != .placedCount()
        var reordered = false
        if rebuild
        {
            .instanceBoxes.resize(count)
            let sparse: [..] const u32 = movedBoxes <= movedBounds.count ? movedBounds[0 until movedBoxes] : []
            reordered = .updatePlacementHierarchy(allowRefit and count == .instanceOrder.count, sparse)
        }

        if rewriteInstances
        {
            .instanceDirty.markAll()
        }

        if reordered or irradianceChanged
        {
            if hasIrradiance
            {
                .irradianceIndices.resize(count)
            }

            .repackOrderedIrradiance()
        }

        if changed or rebuild or irradianceChanged
        {
            .instanceRevision += 1
            if changed or rebuild
            {
                .dropPlacementBlocks()
            }
        }

        reassigned = reassigned or emitters != .lightKeys.count
        .lightKeys.resize(emitters)
        .finishLightChanges(reassigned)

        .preparedWorld     = world.lifetime
        .preparedSelection = selection.revision
        .preparedInstances = world.instancesRevision
        .preparedPlacement = revision
        .preparedOffsets   = .offsets
        .preparedIrradiance = world.irradianceBindingRevision
        .placementCursor   = world.changeCursor()
    }

    // Refreshes the probabilities and the reference areas for temporal light samples.
    // Rigid transforms can round an area slightly. A fixed reference prevents a gradual
    // area change from escaping invalidation in many small steps.
    private mtd finishLightChanges(reassigned: bool)
    {
        .lightAreas.resize(.lights.count)
        .updateLightDistribution()
        var invalidate = reassigned
        for ref light, index in .lights
        {
            let area = .lightAreas[index]
            if invalidate or Math.abs(light.area - area) > area * 0.00001
            {
                .lightAreas[index] = light.area
                invalidate         = true
            }
        }

        .updateEmitterSparsity()
        if invalidate
        {
            .lightRevision += 1
        }

        if .lights.isEmpty()
        {
            .lights.add(EmissiveTriangle{})
            .lightTable.entries.add(AliasEntry{})
        }

        .unwrittenLights = true
    }

    // Weighs the emissive triangles again after an animated emission changed and nothing moved.
    mtd relight()
    {
        if .refreshAnimatedLightWeights()
        {
            .updateLightDistribution()
            .unwrittenLights = true
        }
    }

    private mtd refreshAnimatedLightWeights()->bool
    {
        if not .relit
        {
            return false
        }

        .relit = false
        if .lightWeights.isEmpty()
        {
            return false
        }

        for ref weight, index in .lightWeights
        {
            deref weight = lightWeight(.materials[.lights[index].material].emission, .lightShares[index])
        }

        return true
    }

    // Estimates how often a diffuse ray can find an emitter within the current world bounds.
    // The total area is independent of triangle order and subdivision.
    private mtd updateEmitterSparsity()
    {
        let root = .tlasNodes[0]
        .sparseEmitters = .emittingArea > 0 and .emittingArea * 4096 < Gpu.boxArea({min: root.lo, max: root.hi})
    }

    // Keep each triangle's PDF with its geometry. A large emitting area can
    // hide small, much brighter lamps from the sparse-emitter test. Compare
    // peak channel radiance with its area-weighted mean so splitting a panel
    // into more triangles or scaling all lights leaves the decision unchanged.
    private mtd updateLightDistribution()
    {
        .lightTable.build(.lightWeights.toSlice())
        var area, integral, peak: f32
        for ref light, index in .lights
        {
            light.probability = .lightTable.entries[index].probability
            area += light.area
            if light.area > 0 and .lightWeights[index] > 0
            {
                let e        = .materials[light.material].emission
                let radiance = Math.max(e.x, Math.max(e.y, e.z))
                integral += radiance * light.area
                peak     = Math.max(peak, radiance)
            }
        }

        .emittingArea  = area
        .mixedEmitters = peak * area > 2 * integral
    }

    // Returns the power of a triangle of share `share` under a material of emission `emission`.
    private func lightWeight(emission, share: Vector3)->f32
    {
        return Math.max(Swag.vecDot(vectorOf(emission) * vectorOf(share), Shading.Luminance), 0)
    }

    // Takes the values the renderer gave its animated materials ([[Renderer.applyWorldMaterials]]).
    // A change of emission weighs the light list again, and one of the flags that candidate hits
    // test lists the instances of the top level again.
    mtd applyMaterials(renderer: *const Renderer)
        where ends .materialsDirty.indices
    {
        if .materialRevision == renderer.materialRevision
        {
            return
        }

        .materialRevision = renderer.materialRevision
        for ref material in renderer.animatedMaterials
        {
            let current = ref .materials[material.index]
            let next    = .tracedMaterial(renderer, material.index, material.current)
            if Memory.compare(current, ref next, #sizeof(TracedMaterial)) == 0
            {
                continue
            }

            if next.flags != current.flags
            {
                .instanceRevision += 1
            }

            // Lights keep their flags beside their triangle.
            if next.flags != current.flags
            {
                .preparedPlacement = 0
            }
            else if next.emission != current.emission
            {
                .relit = true
            }

            .replaceTracedMaterial(material.index, next)
        }
    }

    private func isMetallicBlend(material: *const TracedMaterial)->bool
    {
        return (material.flags & (BlendedFlag | UnlitFlag)) == BlendedFlag and material.surface.x >= 1
    }

    private const ProbeGlassFlags = ThinGlassFlag | ClosedGlassFlag | ProbeGlassFlag | SpecularTransmissionFlag

    private func hasProbeMaps(material: *const TracedMaterial)->bool
    {
        return material.opacityTexture != 0 or material.terrainLayers[0] != 0 or
               (material.textures[0] | material.textures[1] | material.textures[2] | material.textures[3]) != 0
    }

    private func needsFullProbeSurface(material: *const TracedMaterial)->bool
    {
        const Extra = ShadowFilterFlag | DiffuseTransmissionFlag | Shading.MaterialSpecular
        return (material.flags & Extra) != 0 or hasProbeMaps(material)
    }

    private func needsFullProbe(material: *const TracedMaterial)->bool
    {
        return (material.flags & ProbeGlassFlags) != 0 or needsFullProbeSurface(material)
    }

    private func hasSheetFactors(material: *const TracedMaterial)->bool
    {
        return (material.flags & DiffuseTransmissionFlag) != 0 and
               (material.flags & (ProbeGlassFlags | Shading.MaterialSpecular)) == 0 and
               not hasProbeMaps(material) and (material.transmissionMaps[0] | material.transmissionMaps[2]) == 0
    }

    private func hasGlassFactors(material: *const TracedMaterial)->bool
    {
        return (material.flags & (ThinGlassFlag | ProbeGlassFlag)) != 0 and not needsFullProbeSurface(material)
    }

    mtd replaceTracedMaterial(index: u32, material: TracedMaterial)
        where ends .materialsDirty.indices
    {
        let current = ref .materials[index]
        .metallicBlendMaterials -= cast(u32, isMetallicBlend(current))
        .metallicBlendMaterials += cast(u32, isMetallicBlend(ref material))
        .complexProbeMaterials -= cast(u32, needsFullProbe(current))
        .complexProbeMaterials += cast(u32, needsFullProbe(ref material))
        .factorGlassMaterials -= cast(u32, hasGlassFactors(current))
        .factorGlassMaterials += cast(u32, hasGlassFactors(ref material))
        .factorSheetMaterials -= cast(u32, hasSheetFactors(current))
        .factorSheetMaterials += cast(u32, hasSheetFactors(ref material))
        .hasUnlitSurfaces = .hasUnlitSurfaces or (material.flags & ~current.flags & UnlitFlag) != 0
        .hasLitSurfaces   = .hasLitSurfaces or ((current.flags & UnlitFlag) != 0 and (material.flags & UnlitFlag) == 0)
        deref current = material
        .placementMaterialsKnown = false
        .placementHashKnown = false
        .materialsDirty.mark(index)
    }

    // Reports whether a hit on a surface of material `index` can need a test: always for one that a
    // clip changes, as acceleration structures keep the answer.
    mtd const testsHits(index: u32)->bool
    {
        return index < .materials.count and (.animated[index] or (.materials[index].flags & RayCandidateFlags) != 0)
    }

    // Replaces a single material slot, including when several slots read the same placeholder.
    mtd retexture(index, slot, texture: u32, normalZ: f32 = 0)
        where ends .materialsDirty.indices
    {
        let material = ref .materials[index]
        let neededFullProbe = needsFullProbe(material)
        let hadGlassFactors = hasGlassFactors(material)
        let hadSheetFactors = hasSheetFactors(material)
        switch slot
        {
        case cast(u32, TextureSlot.BaseColor):
            material.textures[0] = texture

        case cast(u32, TextureSlot.MetallicRoughness):
            material.textures[1] = texture

        case cast(u32, TextureSlot.Normal):
            material.textures[2]        = texture
            material.mappings[2].row1.w = normalZ

        case cast(u32, TextureSlot.Emissive):
            material.textures[3] = texture

        case cast(u32, TextureSlot.Reflection):
            material.reflection.row0.w = cast #bit(f32, texture)

        case cast(u32, TextureSlot.Opacity):
            if not (material.flags & AlphaFlags)
            {
                return
            }

            material.opacityTexture = texture

        case cast(u32, TextureSlot.DiffuseTransmission),
             cast(u32, TextureSlot.DiffuseTransmissionColor):
            if not (material.flags & DiffuseTransmissionFlag)
            {
                return
            }

            material.transmissionMaps[slot == cast(u32, TextureSlot.DiffuseTransmission) ? 0 : 2] = texture

        default:
            return
        }

        .complexProbeMaterials -= cast(u32, neededFullProbe)
        .complexProbeMaterials += cast(u32, needsFullProbe(material))
        .factorGlassMaterials -= cast(u32, hadGlassFactors)
        .factorGlassMaterials += cast(u32, hasGlassFactors(material))
        .factorSheetMaterials -= cast(u32, hadSheetFactors)
        .factorSheetMaterials += cast(u32, hasSheetFactors(material))
        .placementMaterialsKnown = false
        .placementHashKnown = false
        .materialsDirty.mark(index)
    }

    // Writes the materials that changed since the last write, each run of them in one write.
    mtd writeMaterials(device: IDevice) fail
        where ends .materialsDirty.runs
    {
        try .materialsDirty.write(device, ref .materialArray, elementsOf(.materials.toSlice()), #sizeof(TracedMaterial) / #sizeof(Vector4))
    }

    // Adds rows for deferred primitives. They have no triangles until their proxy enters.
    mtd appendStreamedCatalog(renderer: *const Renderer, scene: *const Scene, primitiveFirst, materialFirst: u32)
    {
        if not primitiveFirst
        {
            // The empty upload bound a dummy primitive to keep the empty GPU table addressable.
            .primitives.clear()
            .spans.clear()
            .errors.clear()
        }

        for material, index in scene.materials
        {
            .addTracedMaterial(renderer, materialFirst + cast(u32, index), material)
        }

        for primitive in primitiveFirst until renderer.primitives.count
        {
            .addTracedPrimitive({root: .emptyNode, material: renderer.primitives[primitive].material})
            .deformation.add(0)
            .emission.add({})
            .errors.add(0)
            .spans.add({})
        }

        if not scene.materials.isEmpty()
        {
            .materialsDirty.markAll()
        }
    }

    // Changes the material before a new region streams geometry into a cleared proxy row.
    mtd rebindStreamedMaterial(primitive, material: u32)
    {
        .keepFocusPrimitive(primitive)
        .primitives[primitive].material = material
        .primitivesChanged = true
        .noteProbeSurface(material)
    }

    // Stages `geometry`, the proxy level of detail of streamed primitive `primitive` whose surface
    // lies within `error` local units of the primitive's, to enter at the next update in place of
    // what the primitive is traced with. When `request` is the ready delivery containing
    // `geometry`, the worker may keep it alive through conversion. Other geometry is copied.
    //
    // With `simplifyTo` positive, the geometry is whole: it is first simplified, on the task
    // pool, until its surface would move by more than `simplifyTo` local units.
    mtd stage(primitive: u32, geometry: GeometryView, error: f32, simplifyTo: f32 = 0,
              loader: maybe *Streaming.Loader = null, request: Streaming.Request = {})
        where ends .retired
        where ends .staged
    {
        .unstage(primitive)
        let proxy = Memory.new!{StagedProxy}()
        proxy.primitive  = primitive
        proxy.error      = error
        proxy.counted    = geometry.indices.count / 3
        proxy.simplifyTo = simplifyTo
        if let sourceLoader = loader where request.isValid() and geometry.byteCount() > ProxyCopyLimit
        {
            // Charge the full delivery, including other levels in a cold cook.
            let bytes = sourceLoader.data(request).count
            var borrowed = 0_u64
            for proxies in [.staged.toSlice(), .retired.toSlice()]
            {
                for active in proxies where active.sourceLoader == sourceLoader and not active.sourceReleased.isRaised()
                {
                    borrowed += active.sourceBytes
                }
            }

            if bytes and bytes <= sourceLoader.lookupStagingRoom(borrowed)
            {
                let claim = sourceLoader.retainReady(request)
                if claim.isValid()
                {
                    proxy.sourceLoader   = sourceLoader
                    proxy.sourceClaim    = claim
                    proxy.sourceGeometry = geometry
                    proxy.sourceBytes    = bytes
                }
            }
        }

        if not proxy.sourceLoader
        {
            proxy.source.vertices.add(geometry.vertices)
            proxy.source.extras.add(geometry.extras)
            proxy.source.extraSets = geometry.extraSets
            proxy.source.hasColors = geometry.hasColors
            proxy.indices.add(geometry.indices)
        }

        .stagedTriangles += proxy.counted
        .staged.add(proxy)
        proxy.work.submit(func|proxy|() { proxy.build() }, .Background)
    }

    // Waits until the hierarchy of every staged proxy is built, so that the next update takes
    // them all.
    mtd awaitStaged()
    {
        for proxy in .staged
        {
            proxy.work.wait()
        }
    }

    // Takes streamed primitive `primitive` out of the traced scene at the next update, and
    // forgets its staged proxy.
    mtd withdraw(primitive: u32)
        where ends .leaving
        where ends .retired
    {
        .unstage(primitive)
        if .spans[primitive].streamed
        {
            .leaving.add(primitive)
        }
    }

    mtd const hasProxyGrowth()->bool => .proxyGrowth != null

    // Small copies finish on the caller. Large copies of resident geometry run on the
    // same worker pool that builds proxies.
    private const ProxyCopyLimit = 2 * 1024 * 1024_u64

    private mtd const proxyGrowthPlan(proxy: *const StagedProxy)->ProxyGrowthPlan
    {
        var result: ProxyGrowthPlan
        let nodes = .blasNodes.count + proxy.nodes.count
        if nodes > .blasNodes.capacity
        {
            result.nodes = Math.max(nodes, .blasNodes.capacity * 2)
            result.copiedBytes += .blasNodes.count * #sizeof(Gpu.BvhNode)
        }

        let vertices = .vertices.count + proxy.vertices.count
        if vertices > .vertices.capacity
        {
            result.vertices = Math.max(vertices, .vertices.capacity * 2)
            result.copiedBytes += .vertices.count * #sizeof(TracedVertex)
        }

        let triangles = .triangles.count + proxy.triangles.count
        if triangles > .triangles.capacity
        {
            result.triangles = Math.max(triangles, .triangles.capacity * 2)
            result.copiedBytes += .triangles.count * #sizeof(TracedTriangle)
        }
        return result
    }

    private mtd startProxyGrowth(plan: ProxyGrowthPlan)
    {
        let growth = Memory.new!{ProxyStorageGrowth}()
        // Keep allocator calls on the renderer. The worker only fills the reserved ranges.
        if plan.nodes
        {
            growth.nodes.allocator = .blasNodes.allocator
            growth.nodes.reserve(plan.nodes)
            growth.sourceNodes = .blasNodes.toSlice()
        }

        if plan.vertices
        {
            growth.vertices.allocator = .vertices.allocator
            growth.vertices.reserve(plan.vertices)
            growth.sourceVertices = .vertices.toSlice()
        }

        if plan.triangles
        {
            growth.triangles.allocator = .triangles.allocator
            growth.triangles.reserve(plan.triangles)
            growth.sourceTriangles = .triangles.toSlice()
        }

        .proxyGrowth = growth
        growth.work.submit(func|growth|()
        {
            if not growth.cancelled.isRaised()
            {
                growth.nodes.add(growth.sourceNodes)
            }
            if not growth.cancelled.isRaised()
            {
                growth.vertices.add(growth.sourceVertices)
            }
            if not growth.cancelled.isRaised()
            {
                growth.triangles.add(growth.sourceTriangles)
            }
        })
    }

    private mtd finishProxyGrowth()->bool
    {
        if let growth = .proxyGrowth
        {
            if growth.work.isPending()
            {
                return false
            }

            if not .staged.isEmpty()
            {
                if growth.nodes.capacity
                {
                    .blasNodes = #move growth.nodes
                }
                if growth.vertices.capacity
                {
                    .vertices = #move growth.vertices
                }
                if growth.triangles.capacity
                {
                    .triangles = #move growth.triangles
                }
            }

            Memory.delete(growth)
            .proxyGrowth = null
        }
        return true
    }

    private const ProxyAppendLimit = 8 * 1024 * 1024_u64

    private func proxyAppendBytes(proxy: *const StagedProxy)->u64
        => proxy.vertices.count * #sizeof(TracedVertex) +
           proxy.nodes.count * #sizeof(Gpu.BvhNode) +
           proxy.triangles.count * #sizeof(TracedTriangle)

    // Write only to reserved slots beyond the published counts. The renderer leaves those
    // allocations alone until the worker has finished, so focus can still read the prefix.
    private mtd startProxyAppend(proxy: *StagedProxy)
    {
        .blasNodes.grow(.blasNodes.count + proxy.nodes.count)
        .vertices.grow(.vertices.count + proxy.vertices.count)
        .triangles.grow(.triangles.count + proxy.triangles.count)

        let firstNode     = cast(u32, .blasNodes.count)
        let firstVertex   = cast(u32, .vertices.count)
        let firstTriangle = cast(u32, .triangles.count)
        let nodes         = .blasNodes.storage() + firstNode
        let vertices      = .vertices.storage() + firstVertex
        let triangles     = .triangles.storage() + firstTriangle
        .proxyAppend = proxy
        proxy.work.submit(func|proxy, nodes, vertices, triangles, firstNode, firstVertex, firstTriangle|()
        {
            if proxy.cancelled.isRaised()
            {
                return
            }

            Memory.copy(vertices, proxy.vertices.storage(), proxy.vertices.count * #sizeof(TracedVertex))
            Memory.copy(nodes, proxy.nodes.storage(), proxy.nodes.count * #sizeof(Gpu.BvhNode))
            Memory.copy(triangles, proxy.triangles.storage(), proxy.triangles.count * #sizeof(TracedTriangle))
            rebaseProxyData(Swag.makeSlice(nodes, proxy.nodes.count),
                            Swag.makeSlice(triangles, proxy.triangles.count),
                            firstNode, firstVertex, firstTriangle)
        })
    }

    private mtd cancelProxyAppend()
    {
        if let proxy = .proxyAppend
        {
            proxy.cancelled.raise()
            proxy.work.wait()
            .proxyAppend = null
        }
    }

    // Amortize rebuilding the placement hierarchy over enough frames to
    // fit the streaming share. Departures and the final batch never wait.
    // After publication, `entered` and `left` list the primitives added and removed.
    mtd update(device: IDevice, moreComing: maybe func||()->bool = null, asyncTransfer: bool = false, profile: maybe *ProfileSnapshot = null, budget: StreamingFrameBudget = {})->bool fail
    {
        if let proxy = .proxyAppend
        {
            if proxy.work.isPending()
            {
                return false
            }

            if proxy.cancelled.isRaised()
            {
                .proxyAppend = null
            }
        }

        .reapRetired()
        if not .finishProxyGrowth()
        {
            return false
        }

        var clock: Time.Stopwatch
        if .pendingUpload
        {
            clock.start()
            if let compaction = .proxyCompaction
            {
                if compaction.work.isPending()
                {
                    return false
                }

                .publishCompaction(compaction)
                Memory.delete(compaction)
                .proxyCompaction = null
            }
            return try .publishProxies(device, clock, asyncTransfer, profile)
        }

        .entered.clear()
        .left.clear()
        var first = 0_u64
        while first < .staged.count and .staged[first].work.isPending()
        {
            first += 1
        }

        if first == .staged.count
        {
            .readySinceNs = 0
            if .leaving.isEmpty()
            {
                return false
            }
        }

        let canCopyAsync = asyncTransfer and device is VulkanDevice and Swag.workerCount() != 0
        let prepared = .proxyAppend
        if first < .staged.count and .leaving.isEmpty()
        {
            if budget.startNs and not .readySinceNs
            {
                .readySinceNs = budget.startNs
            }

            // Start the storage copy during the batch's coalescing interval.
            if canCopyAsync and not prepared
            {
                let proxy = .staged[first]
                let plan = .proxyGrowthPlan(proxy)
                if plan.copiedBytes > ProxyCopyLimit
                {
                    .startProxyGrowth(plan)
                    return false
                }

                if proxyAppendBytes(proxy) > ProxyAppendLimit
                {
                    .startProxyAppend(proxy)
                    return false
                }
            }

            let interval = Math.max(budget.frameNs, .placementNs / StreamingFrameBudget.GpuFrameShare)
            if budget.startNs and cast(f64, budget.startNs - .readySinceNs) < interval and
               (not moreComing or moreComing())
            {
                return false
            }
        }

        clock.start()
        .publishedGeometry = .stats()
        .preparedPlacement = 0
        .keptNodes         = .blasNodes.count
        .keptVertices      = .vertices.count
        .keptTriangles     = .triangles.count
        for primitive in .leaving
        {
            .remove(primitive)
        }

        // The worker wrote this proxy at the current ends of the arrays. Publish its
        // new counts before adding other ready proxies to those arrays.
        if let proxy = prepared
        {
            .proxyAppend = null
            for active, index in .staged where active == proxy
            {
                .staged.removeAtOrdered(index)
                break
            }

            .stagedTriangles -= proxy.counted
            .insert(proxy, copied: true)
            Memory.delete(proxy)
        }

        // Keep the relative order of ready proxies. A pending hierarchy does not
        // hold up another primitive, and the budget admits at least one ready proxy.
        var admitted      = prepared != null
        var readyLeft     = false
        var pausedForCopy = false
        var kept          = first
        for index in first until .staged.count
        {
            let proxy   = .staged[index]
            let pending = proxy.work.isPending()
            if canCopyAsync and not pending and not pausedForCopy
            {
                pausedForCopy = proxyAppendBytes(proxy) > ProxyAppendLimit or .proxyGrowthPlan(proxy).copiedBytes > ProxyCopyLimit
            }
            if pending or pausedForCopy or (admitted and not budget.hasRoom())
            {
                .staged[kept] = proxy
                kept          += 1
                readyLeft     = readyLeft or not pending
                continue
            }

            .stagedTriangles -= proxy.counted
            .insert(proxy)
            Memory.delete(proxy)
            admitted = true
        }

        .staged.removeAtOrdered(kept, .staged.count - kept)
        .leaving.clear()
        if not readyLeft
        {
            .readySinceNs = 0
        }

        // Departed proxies are dropped once they hold as many triangles as the live ones.
        let streamedTriangles = .triangles.count - .baseTriangles
        .compacted     = false
        .pendingUpload = true
        if .garbage and .garbage * 2 >= streamedTriangles
        {
            .compact(canCopyAsync)
            if .proxyCompaction
            {
                return false
            }
        }

        return try .publishProxies(device, clock, asyncTransfer, profile)
    }

    // Replays an interrupted GPU publication without consuming the next CPU batch.
    mtd publishProxies(device: IDevice, clock: Time.Stopwatch, asyncTransfer: bool, profile: maybe *ProfileSnapshot)->bool fail
    {
        let nodes     = .compacted ? .baseNodes : .keptNodes
        let vertices  = .compacted ? .baseVertices : .keptVertices
        let triangles = .compacted ? .baseTriangles : .keptTriangles
        if device is VulkanDevice as vulkan where asyncTransfer
        {
            if not (try .transferProxies(vulkan, nodes * 2, vertices * 3, triangles, profile))
            {
                return false
            }
        }
        else
        {
            try .blasNodeArray.writeGrowing(device, elementsOf(.blasNodes.toSlice()), nodes * 2)
            try .vertexArray.write(device, elementsOf(.vertices.toSlice()), device.features().maxStorageBufferBytes, kept: vertices * 3, growing: true)
            try .triangleArray.writeGrowing(device, elementsOf(.triangles.toSlice()), triangles)
            try .primitiveArray.write(device, elementsOf(.primitives.toSlice()))
        }

        .pendingUpload        = false
        .releaseFocusGeometry()
        .primitivesChanged    = .primitivesChanged or .hasVariant
        .counters.compactions += cast(u32, .compacted)
        .revision             += 1
        .counters.updates     += 1
        .counters.lastUpdate  = clock.elapsedMicroseconds()
        .counters.updateTime  += .counters.lastUpdate
        return true
    }

    mtd releaseProxyTransfer(device: IDevice)
    {
        .pendingNodes.release(device)
        .pendingVertices.release(device)
        .pendingTriangles.release(device)
        .pendingPrimitives.release(device)
        .proxyTransfer      = 0
        .proxyTransferWork  = {}
        .proxyTransferBytes = 0
    }

    mtd transferProxies(device: *VulkanDevice, nodes, vertices, triangles: u64, profile: maybe *ProfileSnapshot)->bool fail
    {
        if .proxyTransfer
        {
            if not device.streamDone(.proxyTransfer)
            {
                return false
            }

            .blasNodeArray.publishSnapshot(device, ref .pendingNodes)
            .triangleArray.publishSnapshot(device, ref .pendingTriangles)
            .primitiveArray.publishSnapshot(device, ref .pendingPrimitives)
            if .pendingVertices.data.buffer.isValid()
            {
                .vertexArray.release(device)
                .vertexArray     = #move .pendingVertices
                .pendingVertices = {}
            }

            .proxyTransferWork.finish(bytes: .proxyTransferBytes, transfer: true)
            .proxyTransfer      = 0
            .proxyTransferWork  = {}
            .proxyTransferBytes = 0
            return true
        }

        if not device.canQueueStreamTransfer()
        {
            return false
        }

        let work = profile?.beginWork("Transfer traced proxy geometry") orelse ProfileWork{}
        device.setTransferCapture(true)
        defer
        {
            device.setTransferCapture(false)
            device.sealStreamBatch()
        }

        // If admission stops after a prefix was queued, its buffers retire through that
        // ticket and the CPU geometry can be retried on a later frame.
        catch
        {
            defer #fail .releaseProxyTransfer(device)

            // Until the ticket completes, the published primitive table only points at the prefix.
            let appendOnly = not .compacted
            let vertexData = elementsOf(.vertices.toSlice())
            try .pendingNodes.writeSnapshot(device, ref .blasNodeArray, elementsOf(.blasNodes.toSlice()), nodes, appendOnly)
            try .pendingTriangles.writeSnapshot(device, ref .triangleArray, elementsOf(.triangles.toSlice()), triangles, appendOnly)
            if appendOnly and vertexData.count <= .vertexArray.data.count
            {
                if vertices < vertexData.count
                {
                    try .vertexArray.data.writeAt(device, vertices, vertexData[vertices until vertexData.count])
                }
            }
            else
            {
                try .pendingVertices.write(device, vertexData, device.features().maxStorageBufferBytes, kept: vertices, source: .vertexArray.data.buffer, headroom: appendOnly ? ElementArray.SnapshotHeadroom : 0)
            }

            // New catalog records may grow this array while the batch is in flight.
            let bytes = Swag.makeSlice(cast([*] const u8, unwrap .primitives.buffer), .primitives.count * #sizeof(TracedPrimitive))
            .pendingPrimitives.concurrentRead = .primitiveArray.concurrentRead
            try .pendingPrimitives.replace(device, bytes.count / #sizeof(Vector4), try device.keepStreamPayload(bytes))
            .proxyTransfer     = device.transferSequence()
            .proxyTransferWork = work
            let copiedNodes     = .blasNodes.count * 2 - (.pendingNodes.buffer.isValid() ? 0 : nodes)
            let copiedVertices  = vertexData.count - (.pendingVertices.data.buffer.isValid() ? 0 : vertices)
            let copiedTriangles = .triangles.count - (.pendingTriangles.buffer.isValid() ? 0 : triangles)
            .proxyTransferBytes = (copiedNodes + copiedVertices + copiedTriangles) * #sizeof(Vector4) + bytes.count
        } as error
        {
            if not (error is GpuMemoryBudgetError)
            {
                fail error
            }
        }

        return false
    }

    // Keep the first published value if this row changes more than once.
    mtd keepFocusPrimitive(primitive: u32)
    {
        if not .tlasNodes.isEmpty()
        {
            discard .focusPrimitives.add(primitive, .primitives[primitive], updateValue: false)
        }
    }

    private mtd releaseFocusGeometry()
    {
        .focusPrimitives.clear()
        .focusNodes.free()
        .focusVertices.free()
        .focusTriangles.free()
    }

    mtd const focusGeometry()->RayFocusGeometry
    {
        var result: RayFocusGeometry
        result.primitives = .primitives.toSlice()
        result.previous   = .pendingUpload ? ref .focusPrimitives : null
        if .pendingUpload and .compacted
        {
            result.nodes     = .focusNodes.toSlice()
            result.vertices  = .focusVertices.toSlice()
            result.triangles = .focusTriangles.toSlice()
        }
        else
        {
            result.nodes     = .blasNodes.toSlice()
            result.vertices  = .vertices.toSlice()
            result.triangles = .triangles.toSlice()
        }

        return result
    }

    // Returns the counters of the traced scene.
    mtd const stats()->TracedSceneStats
    {
        var result = .counters
        result.staged = cast(u32, .staged.count)
        if .pendingUpload
        {
            result.proxies   = .publishedGeometry.proxies
            result.triangles = .publishedGeometry.triangles
            result.bytes     = .publishedGeometry.bytes
            return result
        }

        result.triangles = .triangles.count - .garbage
        result.bytes     = .blasNodes.count * #sizeof(Gpu.BvhNode) + .vertices.count * #sizeof(TracedVertex) + .triangles.count * #sizeof(TracedTriangle)
        for span in .spans where span.streamed
        {
            result.proxies += 1
        }

        return result
    }
}

private impl RayScene
{
    // Updates view-independent ray instances and emissive lights when their inputs change, and
    // copies them to the GPU.
    mtd preparePlacements(device: IDevice, world: *const RenderWorld) fail
    {
        .place(world)

        // The rays of the frame see the materials its lights were weighed with.
        if .animatesMaterials
        {
            try .writeMaterials(device)
        }

        // A material edit cannot upload the staged geometry around a held transfer.
        if .primitivesChanged and not .pendingUpload
        {
            try .primitiveArray.write(device, elementsOf(.primitives.toSlice()))
            .primitivesChanged = false
            .focusPrimitives.clear()
        }

        try .writePlacements(device)
    }

    // Copies to the GPU the instance and light tables [[RayScene.place]] built since the last copy.
    mtd writePlacements(device: IDevice) fail
    {
        if not .unwrittenLights and not .unwrittenIrradiance and .hierarchyDirty.isClean() and .instanceDirty.isClean()
        {
            return
        }

        // A failed copy builds the tables again before the next frame can use them.
        defer #fail
        {
            .preparedPlacement = 0
            .tlasNodes.clear()
            .hierarchyDirty.markAll()
            .instanceDirty.markAll()
        }

        try .hierarchyDirty.write(device, ref .tlasNodeArray, elementsOf(.tlasNodes.toSlice()), #sizeof(Gpu.BvhNode) / #sizeof(Vector4))

        try .instanceDirty.write(device, ref .instanceArray, elementsOf(.ordered.toSlice()), #sizeof(TracedInstance) / #sizeof(Vector4))

        if .unwrittenIrradiance
        {
            if not .orderedIrradiance.isEmpty()
            {
                let entries = Swag.makeSlice(cast([*] const Vector4, .orderedIrradiance.storage()), .orderedIrradiance.count / 4)
                try .irradianceArray.write(device, entries)
            }
            else
            {
                .irradianceArray.release(device)
            }

            .unwrittenIrradiance = false
        }

        if .unwrittenLights
        {
            try .lightArray.write(device, elementsOf(.lights.toSlice()))
            try .lightTableArray.write(device, elementsOf(.lightTable.entries.toSlice()))
            .unwrittenLights = false
        }
    }

    // Authored nodes keep their identity when roots or siblings are submitted in another order.
    // Use the handle for placements created directly, which have no authored node.
    func placementCoverageSeeds(world: *const RenderWorld)->Array!{u32}
    {
        var result: #returntype
        let selection = ref world.raySelection
        var starts: Array!{u32}
        if selection.active
        {
            var start = 0_u32
            starts.reserve(selection.masks.count)
            for mask in selection.masks
            {
                starts.add(start)
                start += cast(u32, Math.countOnes(mask))
            }
        }

        result.resize(selection.active ? selection.slots.count : world.slotCount())
        for ref seed, index in result
        {
            let slot = selection.active ? cast(u64, selection.slots[index]) : index
            let identity: [3] u32 = [cast(u32, slot), world.generations[slot], 0]
            deref seed = Hash.hash32(identity)
        }

        // A composed scene may reuse nodes copied from several imported assets. Those whose
        // source indices collide use their scene node indices, like nodes built by a caller.
        var seen, reused: HashSet!{u32}
        seen.reserve(world.nodePlacements.count)
        for index in world.nodePlacements where index < world.placementSources.count
        {
            let source = world.placementSources[index]
            if source == Swag.U32.Max
            {
                continue
            }

            if seen.contains(source)
            {
                discard reused.add(source)
            }

            discard seen.add(source)
        }

        for placement, index in world.placements where world.contains(placement)
        {
            var target = placement.slot
            if selection.active
            {
                let block = placement.slot / 64
                let bit = 1_u64 << (placement.slot % 64)
                let mask = selection.masks[block]
                if not (mask & bit)
                {
                    continue
                }

                target = starts[block] + cast(u32, Math.countOnes(mask & (bit - 1)))
            }

            let node     = world.placementNodes[index]
            let ordinal  = cast(u32, index) - world.nodePlacements[node]
            let source   = world.placementSources[index]
            let authored = source != Swag.U32.Max and not reused.contains(source)
            let identity: [3] u32 = [authored ? source : node, ordinal, authored ? 2 : 1]
            result[target] = Hash.hash32(identity)
        }

        return result
    }

    // Forgets the staged proxy of `primitive`, if any.
    mtd unstage(primitive: u32)
    {
        for proxy, index in .staged where proxy.primitive == primitive
        {
            .stagedTriangles -= proxy.counted
            .staged.removeAtOrdered(index)
            .retire(proxy)
            return
        }
    }

    // Cancels the pending work without joining it on the frame thread.
    mtd dropStaged()
    {
        for proxy in .staged
        {
            .retire(proxy)
        }

        .staged.clear()
        .stagedTriangles = 0
        .reapRetired()
    }

    // Before the mesh loader is cleared, cancel and join workers that still hold its data.
    internal mtd releaseReadyProxySources()
    {
        .dropStaged()
        for proxy in .retired where proxy.sourceLoader and not proxy.sourceReleased.isRaised()
        {
            proxy.work.wait()
        }

        .reapRetired()
    }

    mtd retire(proxy: *StagedProxy)
    {
        if proxy.work.isPending() or proxy == .proxyAppend
        {
            discard proxy.cancelled.raise()
            .retired.add(proxy)
            return
        }

        Memory.delete(proxy)
    }

    mtd reapRetired()
    {
        for index in reversed(.retired.count)
        {
            let proxy = .retired[index]
            if proxy != .proxyAppend and not proxy.work.isPending()
            {
                .retired.removeAt(index)
                Memory.delete(proxy)
            }
        }
    }

    // Inner nodes store child indices. Leaves store triangle indices.
    func rebaseProxyData(nodes: [..] Gpu.BvhNode, triangles: [..] TracedTriangle, firstNode, firstVertex, firstTriangle: u32)
    {
        let inner = nodes.count > 1
        for ref node in nodes
        {
            node.first += (node.count == 0 and inner) ? firstNode : firstTriangle
        }

        for ref triangle in triangles
        {
            triangle.a += firstVertex
            triangle.b += firstVertex
            triangle.c += firstVertex
        }
    }

    // Replaces the old proxy in the batch that publishes the ready hierarchy. Until this
    // batch publishes, the traced tables still refer to the old geometry.
    mtd insert(proxy: *const StagedProxy, copied = false)
    {
        .remove(proxy.primitive)
        let firstVertex   = cast(u32, .vertices.count)
        let firstNode     = cast(u32, .blasNodes.count)
        let firstTriangle = cast(u32, .triangles.count)
        let triangleCount = proxy.triangles.count
        if copied
        {
            .vertices.resizeUninitialized(firstVertex + proxy.vertices.count)
            .blasNodes.resizeUninitialized(firstNode + proxy.nodes.count)
            .triangles.resizeUninitialized(firstTriangle + triangleCount)
        }
        else
        {
            .vertices.add(proxy.vertices.toSlice())
            .blasNodes.add(proxy.nodes.toSlice())
            .triangles.add(proxy.triangles.toSlice())
            rebaseProxyData(.blasNodes.toSlice()[firstNode until], .triangles.toSlice()[firstTriangle until],
                            firstNode, firstVertex, firstTriangle)
        }

        let root = firstNode

        // A proxy emits the radiance of its material evenly: the emissive map of a streamed
        // primitive is not read on the CPU. A clip can light a material that is dark now.
        let primitive = proxy.primitive
        let record    = ref .primitives[primitive]
        record.root          = root
        record.firstTriangle = firstTriangle
        record.triangleCount = cast(u32, triangleCount)
        record.extraOffset   = proxy.extraOffset
        record.publication   = proxyPublicationWords(.revision + 1)
        .emission[primitive].clear()
        if .emits[record.material]
        {
            .emission[primitive].resize(triangleCount)
            for ref share in .emission[primitive]
            {
                deref share = {1, 1, 1}
            }
        }

        .errors[primitive] = proxy.error
        .spans[primitive]  = TracedSpan{firstVertex, cast(u32, proxy.vertices.count), firstNode, cast(u32, .blasNodes.count) - firstNode, true}
        .entered.add(primitive)
    }

    // Makes streamed primitive `primitive` trace nothing; its geometry stays in the arrays until
    // the next compaction.
    mtd remove(primitive: u32)
    {
        // An empty row can still have a published instance when a proxy enters.
        .keepFocusPrimitive(primitive)
        if not .spans[primitive].streamed
        {
            return
        }

        let record = ref .primitives[primitive]
        .garbage    += record.triangleCount
        record.root = .emptyNode
        record.triangleCount = 0
        .emission[primitive].clear()
        .errors[primitive] = 0
        .spans[primitive]  = {}
        .left.add(primitive)
    }

    // Rewrites the arrays after those of the upload with the geometry of the proxies traced now,
    // in the order of their primitives, dropping that of departed ones.
    mtd compact(asyncCopy = false)
    {
        let compaction = Memory.new!{ProxyCompaction}()
        compaction.sourceNodes     = .blasNodes.toSlice()
        compaction.sourceVertices  = .vertices.toSlice()
        compaction.sourceTriangles = .triangles.toSlice()
        compaction.baseNodes       = .baseNodes
        compaction.baseVertices    = .baseVertices
        compaction.baseTriangles   = .baseTriangles

        var liveNodes     = .baseNodes
        var liveVertices  = .baseVertices
        var liveTriangles = .baseTriangles
        for span, primitive in .spans where span.streamed
        {
            let record = ref .primitives[primitive]
            compaction.moves.add({primitive: cast(u32, primitive), source: span, rootOffset: record.root - span.firstNode,
                                  oldTriangle: record.firstTriangle, triangleCount: record.triangleCount,
                                  firstNode: cast(u32, liveNodes), firstVertex: cast(u32, liveVertices),
                                  firstTriangle: cast(u32, liveTriangles)})
            liveNodes     += span.nodeCount
            liveVertices  += span.vertexCount
            liveTriangles += record.triangleCount
        }

        // Reserve once while focus queries and GPU readers still have their old layout.
        // Leave room for appends after the compaction.
        compaction.nodes.reserve(liveNodes + liveNodes / 4)
        compaction.vertices.reserve(liveVertices + liveVertices / 4)
        compaction.triangles.reserve(liveTriangles + liveTriangles / 4)
        let bytes = liveNodes * #sizeof(Gpu.BvhNode) + liveVertices * #sizeof(TracedVertex) + liveTriangles * #sizeof(TracedTriangle)
        if asyncCopy and bytes > ProxyCopyLimit
        {
            .proxyCompaction = compaction
            compaction.work.submit(func|compaction|() { compaction.copy() })
            return
        }

        compaction.copy()
        .publishCompaction(compaction)
        Memory.delete(compaction)
    }

    mtd publishCompaction(compaction: *ProxyCompaction)
    {
        for move in compaction.moves
        {
            .keepFocusPrimitive(move.primitive)
            let record = ref .primitives[move.primitive]
            let span   = ref .spans[move.primitive]
            record.root          = move.firstNode + move.rootOffset
            record.firstTriangle = move.firstTriangle
            span.firstVertex     = move.firstVertex
            span.firstNode       = move.firstNode
        }

        .focusNodes     = #move .blasNodes
        .focusVertices  = #move .vertices
        .focusTriangles = #move .triangles
        .blasNodes      = #move compaction.nodes
        .vertices       = #move compaction.vertices
        .triangles      = #move compaction.triangles
        .garbage        = 0
        .compacted      = true
    }

    // Reports whether the surfaces of `material` belong in the light list. One without any opacity shows no light: it would take
    // shares of the samples from the lights that do.
    func lightsScene(material: Material)->bool
    {
        let isClear = material.baseColor.w <= 0 and (material.alphaMode == .Blend or (material.alphaMode == .Mask and material.alphaCutoff > 0))
        return not material.unlit and
           not material.visibleEmissionOnly and
               not isClear and
           not (material.emissive * material.emissiveStrength).isZero()
    }

    mtd addTracedMaterial(renderer: *const Renderer, index: u32, material: Material)
    {
        .hasBlendedMaterials = .hasBlendedMaterials or material.alphaMode == .Blend
        .animated.add(false)
        .emits.add(lightsScene(material))
        let traced = .tracedMaterial(renderer, index, material)
        .metallicBlendMaterials += cast(u32, isMetallicBlend(ref traced))
        .complexProbeMaterials += cast(u32, needsFullProbe(ref traced))
        .factorGlassMaterials += cast(u32, hasGlassFactors(ref traced))
        .factorSheetMaterials += cast(u32, hasSheetFactors(ref traced))
        .materials.add(traced)
        .placementMaterialsKnown = false
        .placementHashKnown = false
    }

    // Only materials named by primitives affect the probe shader. The unused default
    // material, for example, has nonzero metalness.
    mtd addTracedPrimitive(primitive: TracedPrimitive)
    {
        .noteProbeSurface(primitive.material)
        .primitives.add(primitive)
    }

    // Reports whether every traced primitive uses an unlit material.
    internal mtd const onlyUnlitSurfaces()->bool => .hasUnlitSurfaces and not .hasLitSurfaces and not .animatesMaterials

    // Chooses the shaders that can trace and shade material `index`.
    mtd noteProbeSurface(index: u32)
    {
        let material = ref .materials[index]
        let unlit = (material.flags & UnlitFlag) != 0
        .hasUnlitSurfaces = .hasUnlitSurfaces or unlit
        .hasLitSurfaces   = .hasLitSurfaces or not unlit
        if .animated[index] or (material.flags & (ThinGlassFlag | ProbeGlassFlag)) != 0
        {
            .traceMaterials = .Panes
        }
        else if .traceMaterials == .Plain and (material.flags & (AlphaFlags | ShadowlessFlag | FrontFaceShadowFlag)) != 0
        {
            .traceMaterials = .Cutout
        }

        .advancedProbeSurfaces = .advancedProbeSurfaces or
                                 (material.flags & (RayCandidateFlags |
                                                    DiffuseTransmissionFlag |
                                                    SpecularTransmissionFlag)) != 0 or
                                 .animated[index]
        if material.terrainLayers[0] == 0
        {
            .advancedProbeSurfaces = .advancedProbeSurfaces or material.surface.x != 0
        }
        else
        {
            for layer in material.terrainLayers where layer != 0
            {
                .advancedProbeSurfaces = .advancedProbeSurfaces or
                                         .materials[layer - 1].surface.x != 0 or
                                         .animated[layer - 1]
            }
        }
    }

    mtd tracedMaterial(renderer: *const Renderer, index: u32, material: Material)->TracedMaterial
    {
        var result: #returntype
        result.baseColor   = material.baseColor
        result.emission    = material.emissive * material.emissiveStrength
        result.surface     = {material.metallic, material.roughness, material.normalScale, material.specular.factor}
        result.alphaCutoff = material.alphaCutoff
        result.ior         = material.ior
        // The scalar weight already lives in surface.w. Only a tint or a map needs the
        // extended specular record for a finite nonnegative index of refraction.
        if material.features() & .Specular and
           (material.specular.color != (Vector3{1, 1, 1}) or material.texture(.Specular).isPresent() or
            material.texture(.SpecularColor).isPresent() or material.ior < 0 or not Math.isFinite(material.ior))
        {
            result.flags |= Shading.MaterialSpecular
        }

        if not (material.vertexColorChannels & .Rgb)
        {
            result.flags |= Shading.MaterialIgnoresVertexRgb
        }

        if not (material.vertexColorChannels & .Alpha)
        {
            result.flags |= Shading.MaterialIgnoresVertexAlpha
        }

        if material.unlit
        {
            result.flags |= UnlitFlag
        }

        if material.doubleSided
        {
            result.flags |= DoubleSidedFlag
        }

        if material.alphaMode == .Mask
        {
            result.flags |= MaskedFlag
        }
        else if material.alphaMode == .Blend
        {
            result.flags |= BlendedFlag
        }

        if material.frontFaceShadow and not material.doubleSided
        {
            result.flags |= FrontFaceShadowFlag
        }

        if material.shadowless
        {
            result.flags |= ShadowlessFlag
        }

        if material.visibleEmissionOnly
        {
            result.flags |= VisibleEmissionOnlyFlag
        }

        if result.flags & AlphaFlags
        {
            let map = renderer.materials[index].maps[cast(u32, TextureSlot.Opacity)]
            result.opacityTexture = map.x
            result.opacitySampler = map.y
        }

        if not material.unlit and material.transmission > 0
        {
            result.flags |= SpecularTransmissionFlag
            if isThinGlass(material)
            {
                result.flags |= ThinGlassFlag
            }

            if isClearShell(material)
            {
                result.flags |= ProbeGlassFlag
                if material.volume.attenuationDistance < Swag.F32.Inf
                {
                    let tint = material.volume.attenuationColor
                    result.transmission = {tint.x, tint.y, tint.z, material.volume.thickness / material.volume.attenuationDistance}
                }
            }

            if material.volume.thickness > 0 and
               material.alphaMode == .Opaque and
               material.metallic == 0 and
               material.roughness < GlassRefractionPass.MaxRoughness and
               material.dispersion == 0 and
               not material.texture(.Thickness).isPresent()
            {
                .hasClosedGlass = true
                result.flags |= ClosedGlassFlag
                let color    = material.volume.attenuationColor
                let distance = material.volume.attenuationDistance
                result.volumeAbsorption = {color.x, color.y, color.z, distance < Swag.F32.Inf ? distance : 0}
            }
        }

        if not material.unlit and
           material.alphaMode != .Blend and
           material.transmission == 0 and
           material.diffuseTransmission.factor > 0
        {
            .hasDiffuseSheets = true
            result.flags      |= DiffuseTransmissionFlag
            if filtersLight(ref material)
            {
                result.flags |= ShadowFilterFlag
            }

            let tint = material.diffuseTransmission.color
            result.transmission = {tint.x, tint.y, tint.z, material.diffuseTransmission.factor}
            let slots: [2] TextureSlot = [.DiffuseTransmission, .DiffuseTransmissionColor]
            for slot, i in slots
            {
                let map = renderer.materials[index].maps[cast(u32, slot)]
                result.transmissionMaps[i * 2]     = map.x
                result.transmissionMaps[i * 2 + 1] = map.y
            }
        }

        let slots: [4] TextureSlot = [.BaseColor, .MetallicRoughness, .Normal, .Emissive]
        for slot, i in slots
        {
            let map = renderer.materials[index].maps[cast(u32, slot)]
            result.textures[i] = map.x
            result.samplers[i] = map.y
        }

        let mappedSlots: [7] TextureSlot = [.BaseColor, .MetallicRoughness, .Normal, .Emissive, .Opacity, .DiffuseTransmission, .DiffuseTransmissionColor]
        for slot, i in mappedSlots
        {
            let reference = material.texture(slot)
            if reference.isPresent() and (reference.texCoord != 0 or not reference.transform.isIdentity())
            {
                result.flags       |= TextureMappingFlag << cast(u32, i)
                result.mappings[i] = TextureMapping.of(reference)
            }
        }

        let record = ref renderer.materialTable[index]
        result.mappings[2].row1.w = record.mappings[cast(u32, TextureSlot.Normal) * 2 + 1].w
        result.terrainLayers      = record.terrainLayers
        result.terrainParameters  = {record.terrainParameters.x, record.terrainParameters.y, record.terrainMacro, record.reflectionStrength}
        let reflection = cast(u32, TextureSlot.Reflection)
        let image = material.texture(.Reflection)
        if image.isPresent()
        {
            result.reflection = TextureMapping.of(image)
            result.reflection.row0.w = cast #bit(f32, record.maps[reflection].x)
            result.reflection.row1.w = cast #bit(f32, record.maps[reflection].y)
        }

        return result
    }

    // Returns the share of the radiance of `material` that each triangle of `primitive` emits, the
    // average of its emissive map: empty when it emits nothing.
    mtd const sceneEmission(renderer: *const Renderer, scene: *const Scene, primitive: *const Primitive, material: u32)->Array!{Vector3}
    {
        if .animated[material]
        {
            if let animated = renderer.animatedMaterial(material)
            {
                return emissionOf(scene, primitive, animated.reach)
            }
        }

        return emissionOf(scene, primitive, material < scene.materials.count ? scene.materials[material] : Material{})
    }

    func emissionOf(scene: *const Scene, primitive: *const Primitive, material: Material)->Array!{Vector3}
    {
        var result: #returntype
        if not lightsScene(material)
        {
            return result
        }

        let reference = material.textures[cast(u32, TextureSlot.Emissive)]
        let image     = scene.imageOf(reference)
        var texCoords = primitive.texCoords(Math.min(reference.texCoord, 3))
        if texCoords.count != primitive.positions.count
        {
            texCoords = primitive.texCoords()
        }

        let count = primitive.triangleCount()
        result.resize(count)
        if image >= scene.images.count or
           texCoords.count != primitive.positions.count or
           scene.images[image].width == 0
        {
            for index in result.count
            {
                result[index] = {1, 1, 1}
            }

            return result
        }

        // The average of the map at the corners and the center, decoded from sRGB.
        let map = ref scene.images[image]

        // The coordinate that the sampler reads, from zero to one.
        func wrapped(coordinate: f32, wrap: TextureWrap)->f32
        {
            let tile = coordinate - Math.floor(coordinate)
            switch wrap
            {
            case .ClampToEdge:    return Math.clamp(coordinate, 0, 1)
            case .MirroredRepeat: return Math.floor(coordinate * 0.5) * 2 == Math.floor(coordinate) ? tile : 1 - tile
            default: return tile
            }
        }

        func fetch(map: *const Pixel.Image, sampler: Sampler, uv: Vector2)->Vector3
        {
            let u     = wrapped(uv.x, sampler.wrapS)
            let v     = wrapped(uv.y, sampler.wrapT)
            let x     = Math.min(cast(s32, u * cast(f32, map.width)), map.width - 1)
            let y     = Math.min(cast(s32, v * cast(f32, map.height)), map.height - 1)
            let color = map.pixelColor(x, y)
            return {Gpu.CpuTexel.SrgbToLinear[color.r], Gpu.CpuTexel.SrgbToLinear[color.g], Gpu.CpuTexel.SrgbToLinear[color.b]}
        }

        let mapping = TextureMapping.of(reference)
        let sampler = scene.samplerOf(reference)
        for t in result.count
        {
            let a       = mapping.apply(texCoords[primitive.indices[t * 3]])
            let b       = mapping.apply(texCoords[primitive.indices[t * 3 + 1]])
            let c       = mapping.apply(texCoords[primitive.indices[t * 3 + 2]])
            let sum     = fetch(map, sampler, a) + fetch(map, sampler, b) + fetch(map, sampler, c) + fetch(map, sampler, (a + b + c) * (1 / 3.0))
            let average = sum * 0.25

            // A small floor keeps a triangle whose samples miss a bright detail reachable.
            result[t] = {Math.max(average.x, 0.01), Math.max(average.y, 0.01), Math.max(average.z, 0.01)}
        }

        return result
    }

    // Adds the emissive triangles of `primitive` placed by `transform` to the light list, in the
    // order of its triangles. The probes leave out those of a `deforming` placement.
    mtd addLights(primitive: u32, transform: Matrix4x4, deforming: bool)
    {
        let first = .lights.count
        let end   = first + .primitives[primitive].triangleCount
        .lights.resize(end)
        .lightWeights.resize(end)
        if .animatesMaterials
        {
            .lightShares.resize(end)
        }

        .writeLightTriangles(primitive, transform, deforming, first)
    }

    // Updates the existing proposal rows of one placement, without assigning new light IDs.
    mtd writeLightTriangles(primitive: u32, transform: Matrix4x4, deforming: bool, first: u64)
    {
        let record   = .primitives[primitive]
        let material = .materials[record.material]
        let flags    = material.flags | (deforming ? DeformingLightFlag : 0)
        let sides    = material.flags & DoubleSidedFlag ? 2.0_f32 : 1.0_f32
        let emission = .emission[primitive].toSlice()
        let mirrored = transform.determinant() < 0
        let animates = .animatesMaterials

        // Triangle records are in hierarchy order; each knows its index in the primitive.
        for i in record.firstTriangle until record.firstTriangle + record.triangleCount
        {
            let triangle = .triangles[i]
            let va       = .vertices[triangle.a]
            var ib       = triangle.b
            var ic       = triangle.c
            let vb       = .vertices[ib]
            let vc       = .vertices[ic]
            let a        = transform.transformDirection(va.position)
            var b        = transform.transformDirection(vb.position - va.position)
            var c        = transform.transformDirection(vc.position - va.position)

            // The rasterizer reverses front winding for a mirrored instance.
            let cross = b.cross(c)
            if mirrored
            {
                let swapped = b
                b = c
                c = swapped
                let swappedVertex = ib
                ib = ic
                ic = swappedVertex
            }

            let area  = cross.length() * 0.5
            let share = emission[triangle.original]
            let shift = Vector3{transform.m[3, 0], transform.m[3, 1], transform.m[3, 2]}
            .lights[first + triangle.original] = EmissiveTriangle{a, area, b, record.material, c, flags,
                                                                  [triangle.a, ib, ic], record.extraOffset, shift, 0}
            let power = share * (area * Math.ConstF32.Pi * sides)
            .lightWeights[first + triangle.original] = lightWeight(material.emission, power)
            if animates
            {
                .lightShares[first + triangle.original] = power
            }
        }
    }

    // Binds the radiance cube. The renderer keeps the same clamp sampler.
    mtd prepareEnvironment(device: IDevice, environment: *const Environment, cubeSampler: SamplerHandle) fail
    {
        if .environmentShown == environment
        {
            return
        }

        let cube = try device.createTextureDescriptor(environment.radiance.texture)
        defer #fail device.destroyDescriptor(cube)
        if not .environmentSampler.isValid()
        {
            .environmentSampler = try device.createSamplerDescriptor(cubeSampler)
        }

        device.destroyDescriptor(.environmentCube)
        .environmentCube  = cube
        .environmentShown = environment
    }
}
