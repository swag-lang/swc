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

struct TracedPlacementTransform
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

// The hierarchy of a primitive of the scene, built on its own before it joins the others.
#[Swag.NoCopy]
struct PrimitiveHierarchy
{
    primitive: maybe *const Primitive
    nodes:     Array!{Gpu.BvhNode}
    order:     Array!{u32}     // Triangles of the primitive in leaf order.
}

impl PrimitiveHierarchy
{
    mtd build()
    {
        let source = unwrap .primitive
        var boxes: Array!{Bounds}
        boxes.reserve(source.triangleCount())
        for t in source.triangleCount()
        {
            var box: Bounds
            for corner in 3_u32
            {
                box.add(source.positions[source.indices[t * 3 + corner]])
            }

            boxes.add(box)
        }

        discard Gpu.buildBvh(boxes.toSlice(), 0, ref .nodes, ref .order)
    }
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

struct ProxyGrowthPlan
{
    nodes, vertices, triangles: u64
    copiedBytes:               u64
}

// The published arrays stay readable while a worker copies the live prefixes. Append and
// compaction wait for these copies before modifying an array that the worker borrows.
#[Swag.NoCopy]
struct ProxyStorageGrowth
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

struct ProxyCompactionMove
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
struct ProxyCompaction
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

// One punctual light as the shaders read it: 80 bytes.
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
    axisX:        Vector3     // Of the width of a rectangle.
    extentX:      f32         // Half this width.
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
        return {light.position, light.range, light.direction, cast(u32, light.kind) | (light.squaredRange ? Shading.LampSquaredRange : 0) |
                (light.bakedShadowKey << Shading.LampKindBits),
                intensity, area, light.spotScale, light.spotOffset, light.indirectScale - 1, light.twoSided ? 1 : 0,
                light.axisX, light.extentX}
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
    //
    // With `later`, the hierarchies of the large surfaces at rest are built on the task pool: they trace nothing
    // until an update takes them, as the proxies of streamed primitives do.
    mtd upload(device: IDevice, scene: *const Scene, renderer: *const Renderer, later = false) fail
    {
        .release(device)
        var waiting: Array!{*StagedProxy}
        defer
        {
            for proxy in waiting
            {
                Memory.delete(proxy)
            }
        }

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

        // The primitives whose hierarchy this call builds. The hierarchies take nearly all its time and share nothing.
        let streams = func|renderer|(index: u64)->bool
        {
            let streaming = renderer.meshStreaming orelse return false
            if index >= streaming.byPrimitive.count
            {
                return false
            }

            let mesh = streaming.byPrimitive[index]
            return mesh != MeshStreaming.NotStreamed and streaming.meshes[mesh].eagerIndices != 0
        }

        let waits = func|self = me, later, defaultMaterial|(primitive: *const Primitive)->bool
        {
            return later and
                   primitive.triangleCount() > RayTracingScene.FastBuildTriangleLimit and
                   primitive.influences.isEmpty() and
                   primitive.targets.isEmpty() and
                   not self.emits[primitive.material < defaultMaterial ? primitive.material : defaultMaterial]
        }

        var built: Array!{PrimitiveHierarchy}
        var index = 0_u64
        for mesh in scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                if not streams(index) and not waits(primitive)
                {
                    built.add({primitive: primitive})
                }

                index += 1
            }
        }

        let hierarchies = built.toSlice()
        parallel for |hierarchies| number in hierarchies.count
        {
            hierarchies[number].build()
        }

        var nextBuilt = 0_u64
        for mesh in scene.meshes
        {
            for primitive in mesh.primitives
            {
                let material    = primitive.material < defaultMaterial ? primitive.material : defaultMaterial
                // The rasterizer and ray queries share the same residency
                // order, including for primitives decoded before upload.
                if streams(.primitives.count)
                {
                    .addTracedPrimitive({material: material})
                    .deformation.add(0)
                    .emission.add({})
                    .errors.add(0)
                    .spans.add({})
                    .addVariants(cast(u32, .primitives.count - 1), primitive)
                    continue
                }

                // An emissive surface lights the scene from its first frame, with the detail of its map.
                if waits(primitive)
                {
                    let proxy = Memory.new!{StagedProxy}()
                    proxy.primitive = cast(u32, .primitives.count)
                    proxy.counted   = primitive.triangleCount()
                    proxy.source    = GeometryStreams.build(primitive)
                    proxy.indices.add(primitive.indices.toSlice())
                    waiting.add(proxy)
                    .addTracedPrimitive({material: material})
                    .deformation.add(0)
                    .emission.add({})
                    .errors.add(0)
                    .spans.add({})
                    .addVariants(cast(u32, .primitives.count - 1), primitive)
                    continue
                }

                let firstVertex = cast(u32, .vertices.count)
                let geometry    = GeometryStreams.build(primitive)
                for vertex in geometry.vertices
                {
                    .vertices.add(TracedVertex{vertex.position, vertex.texCoord.x, vertex.normal, vertex.texCoord.y, vertex.tangent})
                }

                let triangleCount = primitive.triangleCount()
                let firstTriangle = cast(u32, .triangles.count)
                let root          = cast(u32, .blasNodes.count)
                let hierarchy     = ref built[nextBuilt]
                nextBuilt += 1
                rebaseProxyData(hierarchy.nodes.toSlice(), [], root, 0, firstTriangle)
                .blasNodes.add(hierarchy.nodes.toSlice())
                for t in hierarchy.order
                {
                    let i = cast(u64, t) * 3
                    .triangles.add(TracedTriangle{firstVertex + primitive.indices[i], firstVertex + primitive.indices[i + 1], firstVertex + primitive.indices[i + 2], t})
                }

                let extraOffset = appendTraceExtras(ref .vertices, geometry.view(primitive.indices.toSlice()))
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
        for proxy in waiting
        {
            .submitStaged(proxy)
        }

        waiting.clear()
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

        .submitStaged(proxy)
    }

    // Lists `proxy`, which the scene owns from now on, and builds its hierarchy on the task pool.
    private mtd submitStaged(proxy: *StagedProxy)
        where ends .staged
    {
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
