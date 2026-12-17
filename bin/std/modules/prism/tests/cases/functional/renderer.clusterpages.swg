#global private

using Core, Core.Math, Assets

// Largest angle between a direction and the octahedral direction of 12 bits a coordinate that
// stands for it: the grid of the octahedral square is 2/4095 wide, and the nearest of the four
// points around a direction lies within about 0.05 degrees of it.
const DirectionBound = 1e-3_f32

// Returns the angle between `a` and `b`, accurate for small angles.
func angleOf(a, b: Vector3)->f32 => Math.atan2(a.cross(b).length(), a.dot(b))

// Cooks the cluster hierarchy of `primitive` in memory.
func cookPages(primitive: *const Primitive)->CookedClusterDag
{
    let streams = GeometryStreams.build(primitive)
    return MeshPageCook.build(primitive, geometryHead(primitive, streams), streams.view(primitive.indices.toSlice()))
}

// Returns the bytes of the clusters of `dag` as pages, and in `floats` those they took as float
// vertices and 32-bit indices, as the pack stored them before std.prism.099.
func pageBytesOf(dag: *const CookedClusterDag, floats: *u64)->u64
{
    var result = 0_u64
    for part in dag.parts
    {
        let geometry = expect ClusterPage.decode(part.toSlice())
        var bytes: Array!{u8}
        encodeGeometry(ref bytes, geometry.head, geometry.view())
        deref floats += bytes.count
        result       += part.count
    }

    return result
}

// A page decodes to its source within the grid: each position within half a step of the grid on
// each axis, each texture coordinate within half a step of its own grid, each normal and tangent
// within the octahedral bound, the handedness, the indices and the second stream exact. A vertex
// two pages hold decodes to the same floats in both, so that the clusters meet without a crack.
#test
{
    var shape   = clusterPageShape(48)
    let streams = GeometryStreams.build(ref shape)
    let head    = geometryHead(ref shape, streams)
    let view    = streams.view(shape.indices.toSlice())
    let grid    = ClusterGrid.of(view.vertices, 0)
    let split   = splitClusterPages(head, view, grid)
    let step    = ClusterPage.powerOfTwo(grid.positionExponent)
    let texStep = ClusterPage.powerOfTwo(grid.texCoordExponent)
    let stride  = view.extras.count / view.vertices.count
    Swag.require(stride == 6 and split.pages.count > 4)

    // The step is the largest power of two within the precision of the grid.
    var box: Bounds
    for vertex in view.vertices
    {
        box.add(vertex.position)
    }

    let precision = box.radius() * cast(f32, ClusterGrid.PositionPrecision)
    Swag.require(step <= precision and step * 2 > precision)
    let fine = ClusterGrid.of(view.vertices, 1e-4)
    Swag.require(ClusterPage.powerOfTwo(fine.positionExponent) <= 0.5e-4)

    var decoded: Array!{Vertex}
    var held:    Array!{bool}
    var shared   = 0
    var position = 0_f32
    var texCoord = 0_f32
    var normal   = 0_f32
    var tangent  = 0_f32
    decoded.resize(view.vertices.count)
    held.resize(view.vertices.count)
    for page, number in split.pages
    {
        let geometry = expect ClusterPage.decode(page.toSlice())
        let vertexOf = split.vertices[number].toSlice()
        Swag.require(geometry.indices.toSlice() == split.indices[number].toSlice())
        Swag.require(geometry.vertices.count == vertexOf.count and
                     geometry.head.extraSets == 1 and
                     geometry.head.hasColors)
        for vertex, local in geometry.vertices
        {
            let source = view.vertices[vertexOf[local]]
            let moved  = vertex.position - source.position
            position = Math.max(position, Math.max(Math.abs(moved.x), Math.max(Math.abs(moved.y), Math.abs(moved.z))))

            texCoord = Math.max(texCoord, Math.max(Math.abs(vertex.texCoord.x - source.texCoord.x), Math.abs(vertex.texCoord.y - source.texCoord.y)))
            normal   = Math.max(normal, angleOf(vertex.normal, source.normal))
            tangent  = Math.max(tangent, angleOf(vertex.tangent.xyz(), source.tangent.xyz()))
            Swag.require(vertex.tangent.w == source.tangent.w)
            for value, index in geometry.extras[local * stride until (local + 1) * stride]
            {
                Swag.require(value == view.extras[vertexOf[local] * stride + index])
            }

            let previous = ref decoded[vertexOf[local]]
            if held[vertexOf[local]]
            {
                Swag.require(Memory.compare(previous, ref geometry.vertices[local], #sizeof(Vertex)) == 0, "a vertex two pages hold decodes apart")
                shared += 1
            }

            held[vertexOf[local]] = true
            deref previous        = vertex
        }
    }

    Console.printf("cluster page round trip: % pages, % shared vertices, step %, position % texture % normal % tangent % radians\n",
                   split.pages.count,
                   shared,
                   step,
                   position,
                   texCoord,
                   normal,
                   tangent)
    Swag.require(shared > 0)
    Swag.require(position <= step * 0.5 and texCoord <= texStep * 0.5)
    Swag.require(normal <= DirectionBound and tangent <= DirectionBound)
}

// A page takes at most half the bytes per triangle of the float vertices and 32-bit indices the
// clusters took before: in the cooked hierarchies of the waves (positions and normals) and of a
// turned piece (and texture coordinates), and in the pages of a turned piece with tangents, a
// second coordinate set and colors, whose second stream stays in floats.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    var lathe = lathePrimitive(96)

    let shapes: [2] *const Primitive = [ref scene.meshes[0].primitives[0], ref lathe]
    let names:  [2] string = ["waves", "turned piece"]
    for shape, number in shapes
    {
        let dag       = cookPages(shape)
        var floats    = 0_u64
        let bytes     = pageBytesOf(ref dag, ref floats)
        var triangles = 0_u64
        for cluster in dag.clusters
        {
            triangles += cluster.indexCount / 3
        }

        Console.printf("cluster pages of the %: % clusters, % triangles, % bytes per triangle, % as floats\n",
                       names[number],
                       dag.clusters.count,
                       triangles,
                       cast(f64, bytes) / cast(f64, triangles),
                       cast(f64, floats) / cast(f64, triangles))
        Swag.require(bytes * 2 <= floats)
    }

    var shape   = clusterPageShape(96)
    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view.vertices, 0))
    let bytes   = split.bytes()
    Console.printf("cluster pages with every stream: % triangles, % bytes per triangle, % as floats\n",
                   split.triangles,
                   cast(f64, bytes) / cast(f64, split.triangles),
                   cast(f64, split.floats) / cast(f64, split.triangles))
    Swag.require(bytes * 3 <= split.floats * 2)
}

// A page that is cut, whose head disagrees with its size, or whose index names a vertex it does
// not hold is refused.
#test
{
    var shape   = clusterPageShape(8)
    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view.vertices, 0))
    let page    = split.pages[0].toSlice()
    let valid   = expect ClusterPage.decode(page)
    Swag.require(valid.vertices.count <= 256)

    var error: Swag.Error
    discard catch ClusterPage.decode(page[0 until page.count - 4]) into error
    Swag.require(error.value() != null)

    var copy: Array!{u8}
    copy.add(page)
    copy[ClusterPage.HeadWords * 4] = 0xFF
    error = {}
    discard catch ClusterPage.decode(copy.toSlice()) into error
    Swag.require(error.value() != null)

    copy.clear()
    copy.add(page)
    copy[4 * 4] ^= 1
    error       = {}
    discard catch ClusterPage.decode(copy.toSlice()) into error
    Swag.require(error.value() == null)
    copy[3 * 4 + 2] = 1
    error = {}
    discard catch ClusterPage.decode(copy.toSlice()) into error
    Swag.require(error.value() != null)
}
