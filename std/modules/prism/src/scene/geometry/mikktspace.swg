// Generates tangents with MikkTSpace, the algorithm the glTF specification asks for when a
// primitive has no `TANGENT` attribute, and the one baking tools assume when they bake a normal
// map. A tangent baked against another frame reads back as a wrong normal.
//
// @LICENCE: Zlib
// @ORIGIN: MikkTSpace, https://github.com/mmikk/MikkTSpace
// @MODIFIED: Ported to Swag for indexed triangle lists, with the vertex split of corners whose tangents differ.
// @NOTICE: /THIRDPARTY.md#mikktspace

using Core, Core.Math, Swag

public impl Primitive
{
    // Generates the tangents of the primitive with MikkTSpace, from texture coordinate set `texCoordSet`.
    //
    // The tangent of a corner follows increasing U, averaged over the faces around its vertex
    // that share a texture mapping orientation, each weighted by its angle at the vertex. The
    // result is the one of the reference MikkTSpace implementation, so a normal map baked
    // against it reads back unchanged. As in glTF, the bitangent is the cross product of the
    // normal and the tangent multiplied by the tangent's W, and follows decreasing V. A
    // primitive without normals, shaded flat, uses the normal of each face.
    //
    // A vertex whose corners receive different tangents, across a texture seam or a mirrored
    // mapping, is split: each copy repeats every attribute of the vertex and `indices` refer to
    // it. Returns false, and changes nothing, when `texCoordSet` does not hold one coordinate
    // per vertex or an index lies beyond the vertices.
    //
    // Several threads share a large primitive, and the result does not depend on their number.
    #[Swag.Discardable]
    mtd generateTangents(texCoordSet: u32 = 0)->bool
    {
        return .makeTangents(texCoordSet, .indices.count < SharedCorners ? 1 : tangentLanes())
    }
}

internal impl Primitive
{
    // Generates the tangents like [[Prism.Primitive.generateTangents]] in a decode job. The jobs that
    // do so at once share the threads: a large primitive that the cook memory runs alone gets them all.
    mtd decodeTangents(texCoordSet: u32)->bool
    {
        let others = tangentDecodes.add(1)
        defer discard tangentDecodes.sub(1)
        return .makeTangents(texCoordSet, Math.max(tangentLanes() / (others + 1), 1))
    }

    // Generates the tangents like [[Prism.Primitive.generateTangents]], on up to `lanes` threads.
    mtd makeTangents(texCoordSet: u32, lanes: u64)->bool
    {
        let vertexCount = .positions.count
        if not vertexCount or .texCoords(texCoordSet).count != vertexCount
        {
            return false
        }

        for index in .indices where index >= vertexCount
        {
            return false
        }

        var sources: Array!{u32}     // Vertex each copy repeats.
        scope
        {
            var space = MikkTSpace{
                primitive: me,
                texCoords: .texCoords(texCoordSet),
                flat: .normals.count != vertexCount,
                lanes: lanes}
            space.run()
            .tangents = space.split(ref sources)
        }

        .copyVertices(sources, vertexCount)
        return true
    }
}

private impl Primitive
{
    // Appends a copy of vertex `sources[i]` for each `i` to every attribute that has one element per vertex.
    mtd copyVertices(sources: Array!{u32}, vertexCount: u64)
    {
        if sources.isEmpty()
        {
            return
        }

        copyElements(ref .positions, sources, vertexCount)
        copyElements(ref .normals, sources, vertexCount)
        copyElements(ref .colors, sources, vertexCount)
        for ref set in .texCoordSets
        {
            copyElements(set, sources, vertexCount)
        }

        for ref target in .targets
        {
            copyElements(ref target.positions, sources, vertexCount)
            copyElements(ref target.normals, sources, vertexCount)
            copyElements(ref target.tangents, sources, vertexCount)
        }

        for ref influences in .influences
        {
            copyElements(ref influences.weights, sources, vertexCount)
            if influences.joints.count != vertexCount * 4
            {
                continue
            }

            influences.joints.reserve((vertexCount + sources.count) * 4)
            for source in sources
            {
                for joint in 4
                {
                    let value = influences.joints[source * 4 + joint]
                    influences.joints.add(value)
                }
            }
        }
    }
}

public impl Scene
{
    // Generates MikkTSpace tangents for every primitive that has none and draws with a material that reads a tangent frame.
    //
    // A material reads one through a normal texture, a clearcoat normal texture or anisotropy,
    // under its primitive's material or any variant ([[Prism.Material.readsTangentFrame]]). The
    // coordinates are those of the first such material's [[Prism.Material.tangentTexCoord]].
    // Importers call it once the meshes and materials are read, as the glTF specification asks
    // when a primitive has no `TANGENT` attribute; see [[Prism.Primitive.generateTangents]]. A
    // deferred primitive ([[Prism.Primitive.deferred]]) records the set instead, and
    // [[Prism.PrimitiveFile.decode]] generates its tangents when the file has none.
    //
    // Threads share the primitives, and the result does not depend on their number. When the work
    // running it is asked to stop ([[Swag.isCancelled]]), the primitives not started yet are left
    // without tangents.
    mtd generateTangents()
    {
        struct Job
        {
            primitive:   *Primitive
            texCoordSet: u32
        }

        var jobs: Array!{Job}
        var corners = 0_u64
        for ref mesh in .meshes
        {
            for ref primitive in mesh.primitives where primitive.tangents.count != primitive.positions.count or not primitive.deferred.isEmpty()
            {
                // Returns the material drawn with `index`, the default one for `NoMaterial`.
                func materialOf(scene: *Scene, index: u32)->Material => index < scene.materials.count ? scene.materials[index] : Material{}

                var reader = materialOf(me, primitive.material)
                for variant in primitive.variants where not reader.readsTangentFrame()
                {
                    reader = materialOf(me, variant.material)
                }

                if reader.readsTangentFrame() and not primitive.deferred.isEmpty()
                {
                    primitive.deferred.recipe.tangentSet = reader.tangentTexCoord()
                }
                else if reader.readsTangentFrame()
                {
                    primitive.tangents.clear()
                    jobs.add({primitive, reader.tangentTexCoord()})
                    corners += primitive.indices.count
                }
            }
        }

        // A primitive too large to share the memory with others, or larger than the share of a
        // thread, is computed alone by all the threads. The others are computed side by side.
        let lanes = corners < SharedCorners ? 1 : tangentLanes()
        let share = Math.max(Math.min(corners, MaxCornersTogether) / lanes, SharedCorners)
        var alone:    Array!{Job}
        var together: Array!{Job}
        for job in jobs
        {
            if lanes > 1 and job.primitive.indices.count > share
            {
                alone.add(job)
            }
            else
            {
                together.add(job)
            }
        }

        for job in alone where not Swag.isCancelled()
        {
            discard job.primitive.makeTangents(job.texCoordSet, lanes)
        }

        runPieces(together.count, lanes, func|ref together|(index)
        {
            if not Swag.isCancelled()
            {
                discard together[index].primitive.makeTangents(together[index].texCoordSet, 1)
            }
        })
    }
}

// Corners from which the tangents are worth several threads. Fewer stay on the calling thread.
private const SharedCorners = 48 * 1024_u64

// Decode jobs that generate tangents at this moment.
private var tangentDecodes: AtomicValue!{u64}

// Corners of the primitives computed side by side, all threads together, which bounds the memory they take.
private const MaxCornersTogether = 6 * 1024 * 1024_u64

// Threads computing tangents together at most.
private const MaxTangentLanes = 32_u64

// Items of one weld partition, whose tables stay in the cache of a processor.
private const WeldPartitionItems = 16 * 1024_u64
private const MaxWeldPartitions  = 256_u64

// Edges at one vertex compared one by one. More are sorted first.
private const MaxScannedEdges = 32_u64

// Items of a primitive one piece of work holds at least.
private const ItemsPerPiece = 4096_u64

// Returns the number of threads that can compute tangents together, the calling one included.
private func tangentLanes()->u64 => Math.clamp(cast(u64, Swag.workerCount()), 1, MaxTangentLanes)

// Runs `body` for every piece below `pieces`, on up to `lanes` threads that each take the next
// piece left. The group passes on the cancellation of the calling work.
private func runPieces(pieces, lanes: u64, body: func||(u64))
{
    var next = 0_u64
    let work = func|ref next, ref body, pieces|()
    {
        for
        {
            let piece = Swag.atomicAdd(ref next, 1)
            if piece >= pieces
            {
                return
            }

            body(piece)
        }
    }

    var group: Swag.TaskGroup
    for _ in 1 until Math.min(pieces, lanes)
    {
        group.spawn(work)
    }

    work()
    group.wait()
}

// Bits of `MikkTSpace.flags`.
private const GroupWithAny     = 1_u8     // The texture mapping gives the face no direction: it joins any group.
private const OrientPreserving = 2_u8     // The texture mapping keeps the winding of the face.
private const Degenerate       = 4_u8     // The corners do not span three positions.

// Marks a missing neighbor.
private const NoIndex = Swag.U32.Max

// Smallest positive normal `f32`, under which MikkTSpace takes a value for zero.
private const SmallestNormal = 1.17549435e-38_f32

// The cosine of the angle over which the default MikkTSpace splits the tangents of one group: 180 degrees.
private const SplitCosine = -1_f32

// The texture derivatives of a face and its links.
private struct MikkTSpaceTriangle
{
    os, ot:    Vector3      // Unit position derivatives along U and V, zero when undefined.
    neighbors: [3] u32      // Face across the edge from corner `i` to the next, or `NoIndex`.
    grouped:   [3] bool     // Whether each corner is in a group. Bytes, as threads can write them side by side.
}

// The faces around one welded vertex that share a mapping orientation and are joined through edges.
private struct MikkTSpaceGroup
{
    vertex:           u32      // Welded vertex.
    orientPreserving: bool     // Orientation of every face of the group.
    first, count:     u32      // Range of the faces.
}

// A set of faces of a group whose tangents are averaged together.
private struct MikkTSpaceSubgroup
{
    first, count: u32         // Range of the faces in the member list of the group.
    tangent:      Vector3     // Averaged unit tangent.
}

// One edge at the lower of its two ends.
private struct MikkTSpaceEdge
{
    high:       u32     // Higher end.
    corner:     u32     // Corner the edge starts from.
    tail, head: u32     // Ends in the winding of the face.
}

// Buffers one thread reuses from a group to the next.
private struct MikkTSpaceWork
{
    faces:     Array!{u32}         // Faces of the group, at the front.
    pending:   Array!{u32}         // Neighbors left to visit.
    os, ot:    Array!{Vector3}     // Projected derivatives of each face.
    weighted:  Array!{Vector3}     // Derivative along U of each face, weighted by its angle at the vertex.
    members:   Array!{u32}         // Positions in `faces` of the members of the subgroups, back to back.
    subgroups: Array!{MikkTSpaceSubgroup}
}

// The last directions computed from one vertex to its neighbors.
private struct MikkTSpaceRays
{
    items:      [16] u32     // Welded item of each direction, plus one, by its lowest bits.
    directions: [16] Vector3
}

// The state of one MikkTSpace run over a primitive.
//
// Corners are welded by value: two corners with the same position, normal and coordinates are
// one vertex, whatever their indices. With flat normals the corners of one face share its normal,
// so the welded items are the corners themselves; otherwise they are the vertices.
//
// What happens around a welded vertex depends on no other vertex, so threads share the vertices.
// Only a face without a mapping direction links them: the first group to reach it orients it. The
// groups of its vertices are built one after another, in the order of the faces.
private struct MikkTSpace
{
    primitive:   *Primitive
    texCoords:   [..] const Vector2
    flat:        bool
    lanes:       u64     // Threads to use at most.
    faceNormals: Array!{Vector3}
    ids:         Array!{u32}     // Welded item of each corner.
    flags:       Array!{u8}      // `GroupWithAny`, `OrientPreserving` and `Degenerate` of each triangle.
    triangles:   Array!{MikkTSpaceTriangle}
    allFlags:    u32                 // Union of `flags`.
    isTangled:   bool                // Whether a face that is not degenerate has one item twice, as a NaN position can give.
    ends:        Array!{u32}         // End of the range of each welded item in `corners`; it starts where the one before ends.
    corners:     Array!{u32}         // Corners of the faces that are not degenerate, by welded item, in increasing order.
    tangents:    Array!{Vector4}     // Result, per corner.
}

private impl MikkTSpace
{
    // Computes the tangent of each corner, with the glTF bitangent sign in W.
    mtd run()
    {
        let space         = me
        let triangleCount = .primitive.triangleCount()
        if .flat
        {
            discard .faceNormals.emplaceAddress(cast(u32, triangleCount))
            .share(triangleCount, func|space|(first, end)
            {
                for triangle in first until end
                {
                    space.faceNormals[triangle] = space.faceNormal(triangle)
                }
            })
        }

        scope
        {
            let items = .weld()
            .initTriangles(items)
        }

        .listCorners()

        // The links of a tangled face go to the wrong edges, in an order that matters.
        if .isTangled
        {
            .lanes = 1
        }

        .buildNeighbors()
        discard .tangents.emplaceAddress(cast(u32, triangleCount * 3))
        .share(triangleCount * 3, func|space|(first, end)
        {
            for corner in first until end
            {
                space.tangents[corner] = {1, 0, 0, 1}
            }
        })

        .generateSpaces()
        if .allFlags & Degenerate
        {
            .copyToDegenerates()
        }
    }

    // Gives each vertex the tangent of its first corner, and a copy to every other tangent. Returns
    // the tangent of each vertex and copy, and appends the vertex each copy repeats to `sources`.
    mtd split(sources: *Array!{u32})->Array!{Vector4}
    {
        let space       = me
        let vertexCount = .primitive.positions.count
        var tangents: Array!{Vector4}     // A zero W marks a vertex no corner reached yet.
        var copies:   Array!{u32}         // Next copy of the same vertex, plus one.
        var isLeft:   Array!{bool}        // Corners left to the pass in order, all of them when empty.
        tangents.resize(vertexCount)
        copies.resize(vertexCount)
        .triangles.free()

        // The corners of a vertex are in the range of one welded item, unless normals are flat.
        // Threads share the items, and leave the corners whose tangent is not that of the first, and
        // the items a degenerate triangle uses, which `corners` does not list in full.
        if .lanes > 1 and not .flat
        {
            isLeft.resize(.tangents.count)
            var isShort: Array!{bool}
            if .allFlags & Degenerate
            {
                isShort.resize(.itemCount())
                for flags, triangle in .flags where flags == Degenerate
                {
                    for corner in triangle * 3 until triangle * 3 + 3
                    {
                        isShort[.ids[corner]] = true
                        isLeft[corner]        = true
                    }
                }
            }

            .share(.itemCount(), func|space, ref tangents, ref isLeft, ref isShort|(first, end)
            {
                for item in first until end
                {
                    for corner in space.cornersOf(item)
                    {
                        let tangent = ref tangents[space.primitive.indices[corner]]
                        if not isShort.isEmpty() and isShort[item]
                        {
                            isLeft[corner] = true
                        }
                        else if tangent.w == 0
                        {
                            deref tangent = space.tangents[corner]
                        }
                        else if not isSameTangent(deref tangent, space.tangents[corner])
                        {
                            isLeft[corner] = true
                        }
                    }
                }
            })
        }

        // The pass in order reads the corner tangents and the indices, not the welded items.
        .ids.free()
        .flags.free()
        .ends.free()
        .corners.free()

        for corner in .tangents.count where isLeft.isEmpty() or isLeft[corner]
        {
            let tangent = .tangents[corner]
            let source  = .primitive.indices[corner]
            var vertex  = source
            if tangents[vertex].w == 0
            {
                tangents[vertex] = tangent
                continue
            }

            while not isSameTangent(tangents[vertex], tangent)
            {
                if not copies[vertex]
                {
                    copies[vertex] = cast(u32, tangents.count + 1)
                    tangents.add(tangent)
                    copies.add(0)
                    sources.add(source)
                }

                vertex = copies[vertex] - 1
            }

            .primitive.indices[corner] = vertex
        }

        // A vertex no triangle uses keeps a frame along X.
        for ref tangent in tangents where tangent.w == 0
        {
            deref tangent = {1, 0, 0, 1}
        }

        return tangents
    }

    // Returns the unit normal of `triangle`.
    #[Swag.NoInline]
    mtd const faceNormal(triangle: u64)->Vector3
    {
        let p0 = .cornerPosition(triangle * 3)
        return unitOrZero((.cornerPosition(triangle * 3 + 1) - p0).cross(.cornerPosition(triangle * 3 + 2) - p0))
    }

    mtd const cornerPosition(corner: u64)->Vector3 => .primitive.positions[.primitive.indices[corner]]

    // Attributes of a welded item, a vertex or a corner.
    mtd const position(item: u32)->Vector3 => .primitive.positions[.flat ? .primitive.indices[item] : item]
    mtd const normal(item: u32)->Vector3   => .flat ? .faceNormals[item / 3] : .primitive.normals[item]
    mtd const texCoord(item: u32)->Vector2 => .texCoords[.flat ? .primitive.indices[item] : item]
    mtd const itemCount()->u64 => .flat ? .primitive.triangleCount() * 3 : .primitive.positions.count

    // Returns the start of the range of `item` in `corners`.
    mtd const startOf(item: u64)->u32 => item ? .ends[item - 1] : 0

    // Returns the corners of `item`, none when it was welded to another one.
    mtd cornersOf(item: u64)->[..] u32
    {
        // The range of an item without corners can start after the last one.
        let start = .startOf(item)
        return Swag.makeSlice(.corners.buffer + start, .ends[item] - start)
    }

    // Returns in how many pieces to cut the work on `count` items: several per thread, as some
    // threads can be busy elsewhere.
    mtd const pieceCount(count: u64)->u64 => .lanes == 1 ? 1 : Math.clamp(count / ItemsPerPiece, 1, .lanes * 4)

    // Runs `body` for ranges that cover `count` items.
    mtd const share(count: u64, body: func||(u64, u64))
    {
        let pieces = count ? .pieceCount(count) : 0
        runPieces(pieces, .lanes, func|ref body, count, pieces|(piece) { body(count * piece / pieces, count * (piece + 1) / pieces) })
    }

    // Returns the first item with the same position, normal and coordinates as each item.
    //
    // Items are first distributed by hash: equal ones meet in one partition, small enough for the
    // processor cache, and threads share the partitions.
    mtd weld()->Array!{u32}
    {
        // Positive and negative zero are equal, so they hash alike.
        func bits(value: f32)->u64 => cast(u64, cast #bit (u32, value + 0))
        func mix(hash: u64, value: f32)->u64 => (hash ^ bits(value)) * #wrap 0x100000001B3_u64

        let space      = me
        let count      = .itemCount()
        let pieces     = .pieceCount(count)
        let partitions = Math.roundUpToPowerOf2(Math.clamp(count / WeldPartitionItems, 1, MaxWeldPartitions))
        var items:   Array!{u32}
        var hashes:  Array!{u64}
        var order:   Array!{u32}     // Items by partition, in increasing order.
        var offsets: Array!{u32}     // Next place in `order` for each piece and partition.
        var bounds:  Array!{u32}     // Start of each partition in `order`, then the end of the last.
        discard items.emplaceAddress(cast(u32, count))
        discard hashes.emplaceAddress(cast(u32, count))
        discard order.emplaceAddress(cast(u32, count))
        offsets.resize(pieces * partitions)
        bounds.resize(partitions + 1)

        runPieces(pieces, .lanes, func|space, ref hashes, ref offsets, count, pieces, partitions|(piece)
        {
            let counts = unwrap offsets.buffer + piece * partitions
            for i in count * piece / pieces until count * (piece + 1) / pieces
            {
                let item     = cast(u32, i)
                let position = space.position(item)
                let normal   = space.normal(item)
                let texCoord = space.texCoord(item)
                var hash     = 0xCBF29CE484222325_u64
                hash = mix(mix(mix(hash, position.x), position.y), position.z)
                hash = mix(mix(mix(hash, normal.x), normal.y), normal.z)
                hash = mix(mix(hash, texCoord.x), texCoord.y)

                // Spreads the hash over the bits that pick the partition and the slot.
                hash         = (hash ^ (hash >> 32)) * #wrap 0x9E3779B97F4A7C15_u64
                hash         ^= hash >> 32
                hashes[item] = hash
                counts[hash & (partitions - 1)] += 1
            }
        })

        var start = 0_u32
        for partition in partitions
        {
            bounds[partition] = start
            for piece in pieces
            {
                let next = start + offsets[piece * partitions + partition]
                offsets[piece * partitions + partition] = start
                start = next
            }
        }

        bounds[partitions] = start
        runPieces(pieces, .lanes, func|ref hashes, ref offsets, ref order, count, pieces, partitions|(piece)
        {
            let places = unwrap offsets.buffer + piece * partitions
            for item in count * piece / pieces until count * (piece + 1) / pieces
            {
                let place = ref places[hashes[item] & (partitions - 1)]
                order[deref place] = cast(u32, item)
                deref place        += 1
            }
        })

        runPieces(partitions, .lanes, func|space, ref items, ref hashes, ref order, ref bounds|(partition)
        {
            let members = order[bounds[partition] until bounds[partition + 1]]
            let mask    = Math.roundUpToPowerOf2(members.count * 2 + 1) - 1
            var slots: Array!{u32}     // First item of each value, plus one.
            slots.resize(mask + 1)
            for item in members
            {
                let hash = hashes[item]
                var slot = (hash >> 32) & mask
                while slots[slot] and
                      (hashes[slots[slot] - 1] != hash or
                       space.position(slots[slot] - 1) != space.position(item) or
                       space.normal(slots[slot] - 1) != space.normal(item) or
                       space.texCoord(slots[slot] - 1) != space.texCoord(item))
                {
                    slot = (slot + 1) & mask
                }

                if not slots[slot]
                {
                    slots[slot] = item + 1
                }

                items[item] = slots[slot] - 1
            }
        })

        return items
    }

    // Sets the degenerate triangles aside, and gives the others their texture derivatives.
    mtd initTriangles(items: Array!{u32})
    {
        let space = me
        let count = .primitive.triangleCount()
        discard .ids.emplaceAddress(cast(u32, count * 3))
        discard .flags.emplaceAddress(cast(u32, count))
        discard .triangles.emplaceAddress(cast(u32, count))
        var tangled = 0_u32
        .share(count, func|space, ref items, ref tangled|(first, end)
        {
            var allFlags = 0_u32
            for index in first until end
            {
                let triangle = cast(u32, index)
                for corner in triangle * 3 until triangle * 3 + 3
                {
                    space.ids[corner] = items[space.flat ? corner : space.primitive.indices[corner]]
                }

                let flags = space.initTriangle(triangle)
                space.flags[triangle] = flags
                allFlags |= flags

                let ids = Swag.makeSlice(unwrap space.ids.buffer + triangle * 3, 3)
                if flags != Degenerate and (ids[0] == ids[1] or ids[0] == ids[2] or ids[1] == ids[2])
                {
                    discard Swag.atomicOr(ref tangled, 1)
                }
            }

            discard Swag.atomicOr(ref space.allFlags, allFlags)
        })

        .isTangled = tangled != 0
    }

    // Computes the texture derivatives of `triangle`, unless it is degenerate, and returns its flags.
    mtd initTriangle(triangle: u32)->u8
    {
        let p0 = .cornerPosition(triangle * 3)
        let p1 = .cornerPosition(triangle * 3 + 1)
        let p2 = .cornerPosition(triangle * 3 + 2)
        if p0 == p1 or p0 == p2 or p1 == p2
        {
            return Degenerate
        }

        var info  = MikkTSpaceTriangle{neighbors: [NoIndex, NoIndex, NoIndex]}
        var flags = GroupWithAny

        // Solve the edges for the derivatives of the position along U and V.
        let t1   = .texCoord(.ids[triangle * 3])
        let t2   = .texCoord(.ids[triangle * 3 + 1])
        let t3   = .texCoord(.ids[triangle * 3 + 2])
        let t21x = t2.x - t1.x
        let t21y = t2.y - t1.y
        let t31x = t3.x - t1.x
        let t31y = t3.y - t1.y
        let d1   = p1 - p0
        let d2   = p2 - p0

        // Twice the signed area in texture space, each product rounded to `f32` before the
        // difference, as MikkTSpace computes it: its sign orients the face and its zero marks a
        // face without mapping, so neither may depend on the contraction into a fused
        // multiply-add that Release allows. A product of two `f32` is exact in `f64`.
        let area = cast(f32, cast(f64, t21x) * t31y) - cast(f32, cast(f64, t21y) * t31x)
        let os   = combine(d1, t31y, d2, -t21y)
        let ot   = combine(d1, -t31x, d2, t21x)
        if area > 0
        {
            flags |= OrientPreserving
        }

        if notZero(area)
        {
            let lengthS = lengthOf(os)
            let lengthT = lengthOf(ot)
            let sign    = area > 0 ? 1_f32 : -1_f32
            if notZero(lengthS)
            {
                info.os = os * (sign / lengthS)
            }

            if notZero(lengthT)
            {
                info.ot = ot * (sign / lengthT)
            }

            // A face with a usable mapping in both directions joins only its own orientation.
            if notZero(lengthS / Math.abs(area)) and notZero(lengthT / Math.abs(area))
            {
                flags &= ~GroupWithAny
            }
        }

        .triangles[triangle] = info
        return flags
    }

    // Runs `body` for the corners of the faces that are not degenerate, in a range of items.
    // Lists the corners of each welded item. Threads count and place them with atomic additions, in
    // any order: [[buildNeighbors]] sorts the corners of each item.
    mtd listCorners()
    {
        let space = me
        .ends.resize(.itemCount())
        .corners.resize(.ids.count)
        .share(.flags.count, func|space|(first, end)
        {
            for triangle in first until end where space.flags[triangle] != Degenerate
            {
                for corner in triangle * 3 until triangle * 3 + 3
                {
                    space.countCorner(space.ids[corner])
                }
            }
        })

        var next = 0_u32
        for ref end in .ends
        {
            let count = deref end
            deref end = next
            next      += count
        }

        // Each start moves to the end of its range as the range fills up.
        .share(.flags.count, func|space|(first, end)
        {
            for triangle in first until end where space.flags[triangle] != Degenerate
            {
                for corner in triangle * 3 until triangle * 3 + 3
                {
                    space.corners[space.countCorner(space.ids[corner])] = cast(u32, corner)
                }
            }
        })
    }

    // Adds one to the number `ends` holds for `item`, and returns the number before.
    #[Swag.Inline, Swag.Discardable]
    mtd countCorner(item: u32)->u32
    {
        let count = ref .ends[item]
        if .lanes > 1
        {
            return Swag.atomicAdd(count, 1)
        }

        deref count += 1
        return deref count - 1
    }

    // Links each face to the face across each of its edges, opposite winding first come.
    mtd buildNeighbors()
    {
        let space = me
        .share(.itemCount(), func|space|(first, end)
        {
            var edges: Array!{MikkTSpaceEdge}
            for item in first until end
            {
                space.sortCorners(item)
                space.linkEdges(cast(u32, item), ref edges)
            }
        })
    }

    // Puts the corners of `item` in increasing order.
    mtd sortCorners(item: u64)
    {
        let corners = .cornersOf(item)
        for i in 1 until corners.count where corners[i] < corners[i - 1]
        {
            Slice.sort(corners)
            return
        }
    }

    // Links the faces across the edges whose lower end is `low`, with `edges` as a buffer.
    mtd linkEdges(low: u32, edges: *Array!{MikkTSpaceEdge})
    {
        // Returns the corner that starts the edge between `low` and `high`, in the face of first corner `first`.
        func startOfEdge(space: *const MikkTSpace, first, low, high: u32)->u32
        {
            if space.ids[first] != low and space.ids[first] != high
            {
                return first + 1
            }

            return space.ids[first + 1] == low or space.ids[first + 1] == high ? first : first + 2
        }

        edges.clear()
        for corner in .cornersOf(low)
        {
            let first = corner / 3 * 3
            let next  = corner == first + 2 ? first : corner + 1
            let last  = corner == first ? first + 2 : corner - 1
            let tip   = .ids[next]
            let back  = .ids[last]
            if .isTangled
            {
                // One item takes several corners: the first edge between two items stands for them.
                for high in [low <= tip ? tip : NoIndex, low < back ? back : NoIndex] where high != NoIndex
                {
                    let start = startOfEdge(me, first, low, high)
                    edges.add({high, start, .ids[start], .ids[start == first + 2 ? first : start + 1]})
                }

                continue
            }

            if low < tip
            {
                edges.add({tip, corner, low, tip})
            }

            if low < back
            {
                edges.add({back, last, back, low})
            }
        }

        // Pairs are searched among the faces of one edge, in face order, which is the order of the
        // corners. Many edges are sorted to read only those of one pair of ends.
        let isSorted = edges.count > MaxScannedEdges or .isTangled
        if isSorted
        {
            edges.sort(func(x, y)->s32 => x.high != y.high ? x.high <=> y.high : x.corner <=> y.corner)
        }

        // Pairs the first two faces that run along an edge in opposite directions.
        for edge, i in deref edges
        {
            let link = ref .triangles[edge.corner / 3].neighbors[edge.corner % 3]
            if deref link != NoIndex
            {
                continue
            }

            for j in i + 1 until edges.count
            {
                let other = ref edges[j]
                if other.high != edge.high
                {
                    if isSorted
                    {
                        break
                    }

                    continue
                }

                let back = ref .triangles[other.corner / 3].neighbors[other.corner % 3]
                if other.tail == edge.head and other.head == edge.tail and deref back == NoIndex
                {
                    deref link = other.corner / 3
                    deref back = edge.corner / 3
                    break
                }
            }
        }
    }

    // Gathers, around each vertex, the faces of one orientation that are joined through edges, and
    // gives each of their corners its tangent.
    mtd generateSpaces()
    {
        // Marks the items around which the order of the groups matters.
        let space = me
        var ordered: Array!{bool}
        if .allFlags & GroupWithAny or .isTangled
        {
            ordered.resize(.itemCount())
            for flags, triangle in .flags where flags != Degenerate and (flags & GroupWithAny or .isTangled)
            {
                for corner in 3_u32
                {
                    ordered[.ids[triangle * 3 + corner]] = true
                }
            }
        }

        .share(.itemCount(), func|space, ref ordered|(first, end)
        {
            var work: MikkTSpaceWork
            for item in first until end where ordered.isEmpty() or not ordered[item]
            {
                let start = space.startOf(item)
                for place in start until space.ends[item]
                {
                    let corner = space.corners[place]
                    let face   = corner / 3
                    if space.triangles[face].grouped[corner % 3]
                    {
                        continue
                    }

                    let vertex = cast(u32, item)
                    let orient = (space.flags[face] & OrientPreserving) != 0
                    let faces  = space.gather(corner, orient, ref work)
                    if faces.count == space.ends[item] - start
                    {
                        // One group holds every face, already listed in order.
                        for ref listed, index in faces
                        {
                            deref listed = space.corners[start + index] / 3
                        }
                    }
                    else
                    {
                        Slice.sort(faces)
                    }

                    space.average(vertex, orient, faces, ref work)
                }
            }
        })

        if not ordered.isEmpty()
        {
            .generateOrderedSpaces(ordered)
        }
    }

    // Does the work of [[generateSpaces]] for the items marked in `ordered`.
    mtd generateOrderedSpaces(ordered: Array!{bool})
    {
        var groups: Array!{MikkTSpaceGroup}
        var faces:  Array!{u32}     // Faces of the groups, back to back.
        var work:   MikkTSpaceWork
        for flags, triangle in .flags where flags != Degenerate
        {
            for corner in 3_u32
            {
                let start = cast(u32, triangle * 3 + corner)
                if .flags[triangle] & GroupWithAny or
                   not ordered[.ids[start]] or
                   .triangles[triangle].grouped[corner]
                {
                    continue
                }

                let first  = cast(u32, faces.count)
                let orient = (.flags[triangle] & OrientPreserving) != 0
                let group  = .gather(start, orient, ref work)
                faces.add(group)
                groups.add({.ids[start], orient, first, cast(u32, group.count)})
            }
        }

        let space = me
        .share(groups.count, func|space, ref groups, ref faces|(first, end)
        {
            var work: MikkTSpaceWork
            for group in groups[first until end]
            {
                let members = faces[group.first until group.first + group.count]
                Slice.sort(members)
                space.average(group.vertex, group.orientPreserving, members, ref work)
            }
        })
    }

    // Returns the faces of the group that corner `start` begins around its vertex, in the buffer
    // `faces` of `work`.
    mtd gather(start: u32, orientPreserving: bool, work: *MikkTSpaceWork)->[..] u32
    {
        // Every corner is taken once, and only those of the vertex unless a face is tangled.
        let vertex     = .ids[start]
        let limit: u64 = .isTangled ? .ids.count : .ends[vertex] - .startOf(vertex)
        work.faces.growResize(limit)
        work.pending.growResize(limit + 2)
        let faces   = work.faces.toSlice()
        let pending = work.pending.toSlice()     // Neighbors left to visit.
        var count   = 0_u64
        var waiting = 0_u64
        var face    = start / 3
        var corner  = start % 3
        for
        {
            // Takes the face in the group, and queues its neighbors around the vertex.
            let info = ref .triangles[face]
            info.grouped[corner] = true
            faces[count]         = face
            count                += 1
            pending[waiting]     = info.neighbors[corner]
            pending[waiting + 1] = info.neighbors[corner ? corner - 1 : 2]
            waiting              += 2

            // Looks for the next face to take.
            for
            {
                if not waiting
                {
                    return faces[until count]
                }

                waiting -= 1
                face    = pending[waiting]
                if face == NoIndex
                {
                    continue
                }

                corner = .cornerOf(face, vertex)
                let next = ref .triangles[face]
                if next.grouped[corner]
                {
                    continue
                }

                // The first group to reach a face without a mapping direction gives it its orientation.
                let flags = ref .flags[face]
                if deref flags & GroupWithAny and
                   not next.grouped[0] and
                   not next.grouped[1] and
                   not next.grouped[2]
                {
                    deref flags = orientPreserving ? GroupWithAny | OrientPreserving : GroupWithAny
                }

                if ((deref flags & OrientPreserving) != 0) == orientPreserving
                {
                    break
                }
            }
        }
    }

    // Splits the group of `faces` around `vertex` into the faces whose tangents agree, and gives
    // each corner the average of its subgroup. The faces are in increasing order.
    mtd average(vertex: u32, orientPreserving: bool, faces: [..] const u32, work: *MikkTSpaceWork)
    {
        // MikkTSpace's bitangent follows increasing V; glTF's follows decreasing V.
        let normal = .normal(vertex)
        let sign   = orientPreserving ? -1_f32 : 1_f32
        work.os.growResize(faces.count)
        work.weighted.growResize(faces.count)
        let os       = work.os[until faces.count]
        let weighted = work.weighted[until faces.count]
        var rays: MikkTSpaceRays
        for face, i in faces where not (.flags[face] & GroupWithAny)
        {
            os[i] = projectOnto(.triangles[face].os, normal)

            // The angle of the face at the vertex weighs its tangent. The product is stored, so that
            // it is rounded before the sum and not contracted with it.
            let first  = face * 3
            let corner = .cornerOf(face, vertex)
            let here   = .position(.ids[first + corner])
            if .isTangled
            {
                // The corner can be another vertex.
                rays = {}
            }

            let before = .rayTo(.ids[first + (corner + 2) % 3], here, normal, ref rays)
            let after  = .rayTo(.ids[first + (corner + 1) % 3], here, normal, ref rays)
            weighted[i] = os[i] * Math.acos(Math.clamp(before.dot(after), -1, 1))
        }

        if faces.count == 1 or .areClose(faces, os, normal)
        {
            var sum: Vector3
            for face, i in faces where not (.flags[face] & GroupWithAny)
            {
                sum += weighted[i]
            }

            let tangent = unitOrZero(sum)
            for face in faces
            {
                .tangents[face * 3 + .cornerOf(face, vertex)] = {tangent.x, tangent.y, tangent.z, sign}
            }

            return
        }

        // MikkTSpace compares every pair of faces.
        work.ot.growResize(faces.count)
        let ot = work.ot[until faces.count]
        for face, i in faces
        {
            ot[i] = projectOnto(.triangles[face].ot, normal)
        }

        work.members.clear()
        work.subgroups.clear()
        for face, i in faces
        {
            let first = cast(u32, work.members.count)
            for other, j in faces
            {
                let joinsAny = ((.flags[face] | .flags[other]) & GroupWithAny) != 0
                if joinsAny or
                   other == face or
                   (os[i].dot(os[j]) > SplitCosine and ot[i].dot(ot[j]) > SplitCosine)
                {
                    work.members.add(cast(u32, j))
                }
            }

            let count   = cast(u32, work.members.count) - first
            let members = Swag.makeSlice(work.members.buffer + first, count)

            // A subgroup already met keeps its tangent; the new members are dropped.
            var tangent: Vector3
            var known = false
            for subgroup in work.subgroups where subgroup.count == count
            {
                if Slice.equals(Swag.makeSlice(work.members.buffer + subgroup.first, count), members)
                {
                    tangent = subgroup.tangent
                    known   = true
                    break
                }
            }

            if known
            {
                work.members.resize(first)
            }
            else
            {
                var sum: Vector3
                for member in Swag.makeSlice(work.members.buffer + first, count) where not (.flags[faces[member]] & GroupWithAny)
                {
                    sum += weighted[member]
                }

                tangent = unitOrZero(sum)
                work.subgroups.add({first, count, tangent})
            }

            .tangents[face * 3 + .cornerOf(face, vertex)] = {tangent.x, tangent.y, tangent.z, sign}
        }
    }

    // Returns the unit direction from `here` to `item` across `normal`. Two faces of a vertex share
    // each of them, so `rays` keeps the last ones.
    mtd rayTo(item: u32, here, normal: Vector3, rays: *MikkTSpaceRays)->Vector3
    {
        let slot = item % rays.items.count
        if rays.items[slot] != item + 1
        {
            rays.items[slot]      = item + 1
            rays.directions[slot] = projectOnto(.position(item) - here, normal)
        }

        return rays.directions[slot]
    }

    // Returns whether no two of `faces` can have opposite derivatives across `normal`, where `os`
    // holds the unit ones along U: every derivative is well within a right angle of the first. False
    // when unsure.
    mtd const areClose(faces: [..] const u32, os: [..] const Vector3, normal: Vector3)->bool
    {
        // Compares the bits, as Release takes a NaN for impossible: those of a NaN, an infinity or a
        // negative number are above.
        #[Swag.Inline]
        func isBetween(value, low, high: f32)->bool
        {
            let bits = cast #bit(u32, value)
            return bits > cast #bit(u32, low) and bits < cast #bit(u32, high)
        }

        var firstOs, firstOt: Vector3
        var firstLength = 0_f32
        for face, i in faces where not (.flags[face] & GroupWithAny)
        {
            // The part of `ot` across the normal keeps its length, which spares a square root.
            let raw    = .triangles[face].ot
            let ot     = raw - normal * normal.dot(raw)
            let length = ot.lengthSquared()
            if not isBetween(os[i].lengthSquared(), 0.99, 1.01) or not isBetween(length, 0.001, 2)
            {
                return false
            }

            if firstLength == 0
            {
                firstOs     = os[i]
                firstOt     = ot
                firstLength = length
            }

            let cosine = ot.dot(firstOt)
            if os[i].dot(firstOs) < 0.1 or cosine <= 0 or cosine * cosine < 0.02 * length * firstLength
            {
                return false
            }
        }

        return true
    }

    // Gives each corner of a degenerate triangle the tangent of the first good corner of its welded vertex.
    mtd copyToDegenerates()
    {
        for flags, triangle in .flags where flags == Degenerate
        {
            for corner in triangle * 3 until triangle * 3 + 3
            {
                let item  = .ids[corner]
                let start = .startOf(item)
                if start != .ends[item]
                {
                    .tangents[corner] = .tangents[.corners[start]]
                }
            }
        }
    }

    // Returns the corner of `face` that is the welded vertex `vertex`.
    mtd const cornerOf(face, vertex: u32)->u32
    {
        let first = face * 3
        return .ids[first] == vertex ? 0 : .ids[first + 1] == vertex ? 1 : 2
    }
}

// Appends a copy of element `sources[i]` for each `i` to `values` when it holds one element per vertex.
private func copyElements!{T}(values: *Array!{T}, sources: Array!{u32}, vertexCount: u64)
{
    if values.count != vertexCount
    {
        return
    }

    values.reserve(vertexCount + sources.count)
    for source in sources
    {
        let value = values[source]
        values.add(value)
    }
}

// Returns whether MikkTSpace takes `value` for something other than zero.
private func notZero(value: f32)->bool => Math.abs(value) > SmallestNormal

// Returns `value` at unit length, or unchanged when every component is zero for MikkTSpace.
private func unitOrZero(value: Vector3)->Vector3
{
    if not notZero(value.x) and not notZero(value.y) and not notZero(value.z)
    {
        return value
    }

    return value * (1 / Math.sqrt(value.lengthSquared()))
}

// Returns the unit part of `value` across the unit `normal`, or zero.
private func projectOnto(value, normal: Vector3)->Vector3 => unitOrZero(value - normal * normal.dot(value))

// Returns `x * scaleX + y * scaleY`.
//
// Like [[lengthOf]], it is a function of its own so that Release always fuses the same products with
// the sums, whatever surrounds the call: the last bit of a tangent depends on it.
#[Swag.NoInline]
private func combine(x: Vector3, scaleX: f32, y: Vector3, scaleY: f32)->Vector3
{
    var result = x * scaleX
    result.x += y.x * scaleY
    result.y += y.y * scaleY
    result.z += y.z * scaleY
    return result
}

#[Swag.NoInline]
private func lengthOf(value: Vector3)->f32 => Math.sqrt(value.lengthSquared())

// Returns whether two corners share a tangent. Equal bits do, so that a NaN is not split without end.
private func isSameTangent(x, y: Vector4)->bool
{
    if x == y
    {
        return true
    }

    return cast #bit(u32, x.x) == cast #bit(u32, y.x) and
           cast #bit(u32, x.y) == cast #bit(u32, y.y) and
           cast #bit(u32, x.z) == cast #bit(u32, y.z) and
           cast #bit(u32, x.w) == cast #bit(u32, y.w)
}
