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

// Reserving a run charges the pool before a writer fills it, and cancelling it leaves its sibling intact.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let shape = clusterPageShape(16)
    let streams = GeometryStreams.build(ref shape)
    let dag = MeshPageCook.build(ref shape, geometryHead(ref shape, streams), streams.view(shape.indices.toSlice()), uploadReady: true)
    let page = dag.parts[0].toSlice()
    let unit = cast(u64, ClusterPagePool.PageUnit) * 4
    let next = (page.count + unit - 1) / unit * unit     // A page starts at a whole unit.
    let room = next + page.count + cast(u64, ClusterPagePool.SpareWords) * 4
    var pool: ClusterPagePool
    defer pool.releaseAll(gpu)

    let first  = expect pool.reserve(gpu, page.count, room)
    let second = expect pool.reserve(gpu, page.count, 0)
    Swag.require(first.chunk != ClusterPagePool.NoChunk and first.chunk == second.chunk)
    Swag.require(first.byteOffset() == 0 and second.byteOffset() == next)
    Swag.require(pool.payloadBytes == page.count * 2 and pool.committedBytes == room)
    Swag.require(device.bufferWrites.isEmpty())

    let denied = expect pool.reserve(gpu, page.count, 0)
    Swag.require(denied.chunk == ClusterPagePool.NoChunk and pool.payloadBytes == page.count * 2)
    requireError(try pool.reserve(gpu, 3, room), Errors.BadParameterError)
    requireError(try pool.writeReserved(gpu, first, page[until page.count - 4]), Errors.BadParameterError)
    Swag.require(pool.payloadBytes == page.count * 2 and device.bufferWrites.isEmpty())

    expect pool.writeReserved(gpu, second, page)
    let buffer = pool.chunks[second.chunk].words
    let copied = device.contents[buffer.id - 1].toSlice()
    Swag.require(device.bufferWrites.count == 1 and device.bufferWrites[0].offset == second.byteOffset())
    Swag.require(copied[second.byteOffset() until second.byteOffset() + page.count] == page)

    pool.release(gpu, first)
    let reused = expect pool.reserve(gpu, page.count, 0)
    Swag.require(reused.chunk == first.chunk and reused.byteOffset() == first.byteOffset())
    Swag.require(pool.payloadBytes == page.count * 2 and pool.committedBytes == room)
    Swag.require(device.bufferWrites.count == 1)
    Swag.require(copied[second.byteOffset() until second.byteOffset() + page.count] == page)
    pool.release(gpu, reused)
    pool.release(gpu, second)
    Swag.require(not pool.payloadBytes and not pool.totalCommittedBytes())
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
    let step    = Shading.powerOfTwo(grid.positionExponent)
    let texStep = Shading.powerOfTwo(grid.texCoordExponent)
    let setStep = Shading.powerOfTwo(grid.setExponents[0])
    let stride  = view.extras.count / view.vertices.count
    Swag.require(stride == 6 and split.pages.count > 4)

    // The topology may require a finer step than the target precision.
    var box: Bounds
    for vertex in view.vertices
    {
        box.add(vertex.position)
    }

    let precision = box.radius() * cast(f32, ClusterGrid.PositionPrecision)
    Swag.require(step <= precision)
    let fine = ClusterGrid.of(view, 1e-4)
    Swag.require(Shading.powerOfTwo(fine.positionExponent) <= 0.5e-4)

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
                let field = Shading.extraField(1, cast(u32, index))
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
    for channel in 4_u32
    {
        var low  = Swag.F32.Max
        var high = -Swag.F32.Max
        for vertex in view.vertices.count
        {
            let value = view.extras[vertex * stride + 2 + channel]
            low  = Math.min(low, value)
            high = Math.max(high, value)
        }

        let colorStep = Shading.powerOfTwo(grid.colorExponents[channel])
        Console.printf("cluster page color channel %: range %, step %, error %\n", channel, high - low, colorStep, color[channel])
        Swag.require(color[channel] <= colorStep * 0.5)
        Swag.require(high == low or colorStep * 0.5 <= (high - low) / cast(f32, ClusterGrid.ColorSteps))
    }
}

// A common position grid must keep a short edge and a thin triangle, and retain exact positions
// when the range of the primitive makes both requirements impossible in grid coordinates.
#test
{
    let cases: [4] struct {points: [3] Vector3, exact: bool} = [
        {points: [{0, 0, 0}, {0.000001, 0, 0}, {0, 1, 0}],                    exact: false},
        {points: [{0, 0, 0}, {1, 0, 0}, {0.5, 0.000001, 0}],                  exact: false},
        {points: [{-1024, 0, 0}, {1024, 0, 0}, {0, 0.0000006, 0}],            exact: true},
        {points: [{0, 0, -0.5}, {0.000000001, 0, -0.5}, {-1000000, 1, -0.5}], exact: true}]
    for shape in cases
    {
        var primitive: Primitive
        primitive.positions.add(shape.points)
        primitive.indices.add([0_u32, 1, 2])
        let dag      = cookPages(ref primitive)
        let bytes    = dag.parts[0].toSlice()
        let geometry = expect ClusterPage.decode(bytes)
        let a        = geometry.vertices[geometry.indices[0]].position
        let b        = geometry.vertices[geometry.indices[1]].position
        let c        = geometry.vertices[geometry.indices[2]].position
        Swag.require((b - a).cross(c - a).z != 0, "position encoding lost a source triangle")
        let page = ClusterPage.viewOf(bytes)
        Swag.require((page.head().layout & Shading.ClusterPageView.HasExactPositions != 0) == shape.exact)
        if shape.exact
        {
            Swag.require(a == shape.points[0] and b == shape.points[1] and c == shape.points[2])
            let widened = ClusterPage.widened(bytes)
            let copy    = ClusterPage.viewOf(widened.toSlice())
            for corner in 3
            {
                let local    = copy.vertexOf(cast(u32, corner))
                let point    = copy.positionOf(local).place
                let original = shape.points[corner]
                Swag.require(point.x == original.x and point.y == original.y and point.z == original.z)
            }
        }
    }
}

// Distinct sheets must stay distinct even when neither triangle would lose area on the coarse grid.
#test
{
    var primitive: Primitive
    primitive.positions.add([Vector3{0, 0, 0}, Vector3{1, 0, 0}, Vector3{0, 1, 0},
                             Vector3{0, 0, 0.000001}, Vector3{1, 0, 0.000001}, Vector3{0, 1, 0.000001}])
    primitive.indices.add([0_u32, 1, 2, 3, 4, 5])
    let dag      = cookPages(ref primitive)
    let geometry = expect ClusterPage.decode(dag.parts[0].toSlice())
    let a        = geometry.vertices[geometry.indices[0]].position
    let b        = geometry.vertices[geometry.indices[3]].position
    Swag.require(a.z != b.z, "position encoding welded two distinct sheets")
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
        let first = ClusterPage.viewOf(page.toSlice()).extraHead()
        Swag.require(Shading.widthOf(first, 8) == 0 and Shading.widthOf(first, 9) == 0)
        Swag.require(Shading.widthOf(first, 6) <= 16 and Shading.widthOf(first, 7) <= 16)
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
        for corner in (before.counts >> 16) * 3
        {
            Swag.require(ClusterPage.viewOf(bytes.toSlice()).vertexOf(corner) == ClusterPage.viewOf(page.toSlice()).vertexOf(corner))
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

// A pool over its limit closes the chunks that have to go, and keeps the same ones closed: no page enters them
// again, so they empty as their pages leave, and the pool fits. It takes them back if the limit rises first.
#test
{
    const PageBytes = 64 * 1024_u64

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var pool: ClusterPagePool
    defer pool.releaseAll(gpu)

    // Three chunks, for 4, 8 and 16 pages.
    const Guard = cast(u64, ClusterPagePool.SpareWords) * 4
    var places: Array!{ClusterPagePlace}
    for pages in [4_u64, 8, 16]
    {
        for page in pages
        {
            places.add(expect pool.reserve(gpu, PageBytes, page ? 0 : pages * PageBytes + Guard))
        }
    }

    Swag.require(pool.chunks.count == 3 and places.back().chunk == 2)
    Swag.require(not pool.fit(pool.committedBytes) and pool.openBytes() == pool.committedBytes)

    // The chunk of 8 pages is the smallest that is enough alone.
    let limit = pool.committedBytes - 6 * PageBytes
    Swag.require(pool.fit(limit) and pool.chunks[1].closed and not pool.chunks[0].closed and not pool.chunks[2].closed)
    Swag.require(not pool.hasRoom(PageBytes, limit))

    // A limit that comes back opens it again.
    Swag.require(not pool.fit(pool.committedBytes) and not pool.chunks[1].closed)
    Swag.require(pool.fit(limit))

    // Two pages leave the large chunk. What a plan moves goes there, never where it came from.
    for index in [12_u64, 13]
    {
        pool.release(gpu, places[index])
    }

    Swag.require(pool.hasRoom(2 * PageBytes, limit) and not pool.hasRoom(2 * PageBytes + 4, limit))
    for index in 4 until 12
    {
        pool.release(gpu, places[index])
        discard pool.fit(limit)
        let moved = expect pool.reserve(gpu, PageBytes, 0)
        Swag.require(moved.chunk == (index < 6 ? 2_u32 : ClusterPagePool.NoChunk))
        Swag.require(index == 11 or pool.chunks[1].closed)
    }

    Swag.require(pool.committedBytes <= limit and not pool.chunks[1].words.isValid())
    Swag.require(not pool.fit(limit) and not pool.chunks[1].closed)
}

// When no chunk is enough alone, the largest goes first, and a limit that fits none closes them all.
#test
{
    const PageBytes = 64 * 1024_u64

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var pool: ClusterPagePool
    defer pool.releaseAll(gpu)

    for pages in [2_u64, 4, 8]
    {
        for page in pages
        {
            discard expect pool.reserve(gpu, PageBytes, page ? 0 : pages * PageBytes + cast(u64, ClusterPagePool.SpareWords) * 4)
        }
    }

    Swag.require(pool.fit(pool.chunks[0].bytes + 4) and pool.chunks[2].closed and pool.chunks[1].closed and not pool.chunks[0].closed)
    Swag.require(pool.fit(4) and pool.openBytes() == 0)
}
