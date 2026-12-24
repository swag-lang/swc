#global private

using Core, Core.Math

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
// each axis, each texture coordinate of either set within half a step of its own grid, each
// channel of the color within half a step of its own, each normal and tangent within the
// octahedral bound, the handedness and the indices exact. A vertex two pages hold decodes to the
// same floats in both, so that the clusters meet without a crack.
#test
{
    var shape   = clusterPageShape(48)
    let streams = GeometryStreams.build(ref shape)
    let head    = geometryHead(ref shape, streams)
    let view    = streams.view(shape.indices.toSlice())
    let grid    = ClusterGrid.of(view, 0)
    let split   = splitClusterPages(head, view, grid)
    let step    = ClusterPage.powerOfTwo(grid.positionExponent)
    let texStep = ClusterPage.powerOfTwo(grid.texCoordExponent)
    let setStep = ClusterPage.powerOfTwo(grid.setExponents[0])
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
    let fine = ClusterGrid.of(view, 1e-4)
    Swag.require(ClusterPage.powerOfTwo(fine.positionExponent) <= 0.5e-4)

    var decoded: Array!{Vertex}
    var held:    Array!{bool}
    var shared   = 0
    var position = 0_f32
    var texCoord = 0_f32
    var normal   = 0_f32
    var tangent  = 0_f32
    var second   = 0_f32
    var color:   [4] f32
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
                let exact = view.extras[vertexOf[local] * stride + index]
                let field = ClusterPage.extraField(1, cast(u32, index))
                let error = Math.abs(value - exact)
                Swag.require(value == ClusterGrid.onGrid(exact, grid.extraExponent(field)))
                if field < ClusterPage.ColorField
                {
                    second = Math.max(second, error)
                }
                else
                {
                    color[field - ClusterPage.ColorField] = Math.max(color[field - ClusterPage.ColorField], error)
                }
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

    Console.printf("cluster page round trip: % pages, % shared vertices, step %, position % texture % second set % normal % tangent % radians\n",
                   split.pages.count,
                   shared,
                   step,
                   position,
                   texCoord,
                   second,
                   normal,
                   tangent)
    Swag.require(shared > 0)
    Swag.require(position <= step * 0.5 and texCoord <= texStep * 0.5 and second <= setStep * 0.5)
    Swag.require(setStep == texStep)
    Swag.require(normal <= DirectionBound and tangent <= DirectionBound)

    // Each channel within half its step, which is at most its range over 65535.
    for channel in 4
    {
        var low  = Swag.F32.Max
        var high = -Swag.F32.Max
        for vertex in view.vertices.count
        {
            let value = view.extras[vertex * stride + 2 + channel]
            low  = Math.min(low, value)
            high = Math.max(high, value)
        }

        let colorStep = ClusterPage.powerOfTwo(grid.colorExponents[channel])
        Console.printf("cluster page color channel %: range %, step %, error %\n", channel, high - low, colorStep, color[channel])
        Swag.require(color[channel] <= colorStep * 0.5)
        Swag.require(high == low or colorStep * 0.5 <= (high - low) / cast(f32, ClusterGrid.ColorSteps))
    }
}

// A page takes at most half the bytes per triangle of the float vertices and 32-bit indices the
// clusters took before: in the cooked hierarchies of the waves (positions and normals) and of a
// turned piece (and texture coordinates), and in the pages of a turned piece with tangents, a
// second coordinate set and colors.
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
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
    let bytes   = split.bytes()
    Console.printf("cluster pages with every stream: % triangles, % bytes per triangle, % as floats\n",
                   split.triangles,
                   cast(f64, bytes) / cast(f64, split.triangles),
                   cast(f64, split.floats) / cast(f64, split.triangles))
    Swag.require(bytes * 2 <= split.floats)
}

// The second stream of a page, a second coordinate set and colors, takes under 40 percent of
// the bytes it took as floats (std.prism.137), its head included: the coordinates in the bits of
// their range on the grid of the first set, the two varying channels of the color in 16 bits or
// less, the two constant ones in none.
#test
{
    var shape    = clusterPageShape(96)
    let streams  = GeometryStreams.build(ref shape)
    let view     = streams.view(shape.indices.toSlice())
    let split    = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
    var before   = 0_u64     // Bytes of the pages with a second stream of floats.
    var after    = 0_u64
    var extras   = 0_u64     // Bytes of the second streams, in floats then quantized.
    var packed   = 0_u64
    var vertices = 0_u64
    for page in split.pages
    {
        let head  = expect ClusterPage.check(page.toSlice())
        let count = cast(u64, head.counts & 0xFFFF)
        let float = count * ClusterPage.extraFloats(head.layout) * #sizeof(f32)
        Swag.require(ClusterPage.extraFloats(head.layout) == 6)
        before   += cast(u64, head.extraStart) * 4 + float
        after    += page.count
        extras   += float
        packed   += page.count - cast(u64, head.extraStart) * 4
        vertices += count

        // The bits of one vertex of the second stream: the colors' blue and alpha are constant.
        let words = Swag.makeSlice(cast([*] const u32, page.storage()), page.count / 4)
        let first = words[head.extraStart until head.extraStart + ClusterPage.ExtraHeadWords]
        Swag.require(ClusterPage.extraFieldBits(first, 8) == 0 and ClusterPage.extraFieldBits(first, 9) == 0)
        Swag.require(ClusterPage.extraFieldBits(first, 6) <= 16 and ClusterPage.extraFieldBits(first, 7) <= 16)
    }

    let pages = cast(f64, split.pages.count)
    Console.printf("cluster pages with two coordinate sets and colors: % pages, % vertices; per vertex % bytes as floats, % quantized; second stream % bytes per vertex as floats, % quantized; per page % bytes as floats, % quantized\n",
                   split.pages.count,
                   vertices,
                   cast(f64, before) / cast(f64, vertices),
                   cast(f64, after) / cast(f64, vertices),
                   cast(f64, extras) / cast(f64, vertices),
                   cast(f64, packed) / cast(f64, vertices),
                   cast(f64, before) / pages,
                   cast(f64, after) / pages)
    Swag.require(packed * 5 <= extras * 2)
}

// A page that is cut, whose head or second stream disagrees with its size, or whose index names
// a vertex it does not hold is refused.
#test
{
    var shape   = clusterPageShape(8)
    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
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

    // A second stream with bits past its fields, or whose vertices disagree with its fields.
    let head = expect ClusterPage.check(page)
    copy.clear()
    copy.add(page)
    copy[head.extraStart * 4 + 3] |= 0x40
    error = {}
    discard catch ClusterPage.decode(copy.toSlice()) into error
    Swag.require(error.value() != null)

    copy.clear()
    copy.add(page)
    copy[(head.extraStart + 1) * 4 + 2] ^= 0x10
    error = {}
    discard catch ClusterPage.decode(copy.toSlice()) into error
    Swag.require(error.value() != null)
}

// The page pool stores a page with 16-bit indices, which a draw binds: the head moves its streams
// behind them, and every index and every other word stays the same. A page that already holds them
// is left as it is.
#test
{
    var shape   = clusterPageShape(24)
    let streams = GeometryStreams.build(ref shape)
    let view    = streams.view(shape.indices.toSlice())
    let split   = splitClusterPages(geometryHead(ref shape, streams), view, ClusterGrid.of(view, 0))
    Swag.require(split.pages.count > 1)
    for page in split.pages
    {
        let bytes  = ClusterPage.widened(page.toSlice())
        let source = Swag.makeSlice(cast([*] const u32, page.storage()), page.count / 4)
        let words  = Swag.makeSlice(cast([*] const u32, bytes.storage()), bytes.count / 4)
        var before, after: ClusterPageHead
        Memory.copy(ref before, page.storage(), #sizeof(ClusterPageHead))
        Memory.copy(ref after, bytes.storage(), #sizeof(ClusterPageHead))
        Swag.require(after.layout == (before.layout | ClusterPage.WideIndices) and after.words == words.count)
        Swag.require(after.counts == before.counts and after.indexStart == before.indexStart)
        for corner in cast(u64, before.counts >> 16) * 3
        {
            Swag.require(ClusterPage.indexOf(words, after.layout, corner) == ClusterPage.indexOf(source, before.layout, corner))
        }

        Swag.require(after.extraStart - after.vertexStart == before.extraStart - before.vertexStart)
        Swag.require(words.count - after.vertexStart == source.count - before.vertexStart)
        for word in source.count - before.vertexStart
        {
            Swag.require(words[after.vertexStart + word] == source[before.vertexStart + word])
        }

        Swag.require(ClusterPage.widened(bytes.toSlice()).isEmpty())
    }
}
