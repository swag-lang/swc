// Generates tangents with MikkTSpace, the algorithm the glTF specification asks for when a
// primitive has no `TANGENT` attribute, and the one baking tools assume when they bake a normal
// map. A tangent baked against another frame reads back as a wrong normal.
//
// @LICENCE: Zlib
// @ORIGIN: MikkTSpace, https://github.com/mmikk/MikkTSpace
// @MODIFIED: Ported to Swag for indexed triangle lists, with the vertex split of corners whose tangents differ.
// @NOTICE: /bin/THIRDPARTY.md#mikktspace

using Core, Core.Math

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
    #[Swag.Discardable]
    mtd generateTangents(texCoordSet: u32 = 0)->bool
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

        var space = MikkTSpace{primitive: me, texCoords: .texCoords(texCoordSet), flat: .normals.count != vertexCount}
        let cornerTangents = space.run()

        // Gives each vertex the tangent of its first corner, and a copy to every other tangent.
        var tangents: Array!{Vector4}     // A zero W marks a vertex no corner reached yet.
        var copies:   Array!{u32}         // Next copy of the same vertex, plus one.
        var sources:  Array!{u32}         // Vertex each copy repeats.
        tangents.resize(vertexCount)
        copies.resize(vertexCount)
        for corner in cornerTangents.count
        {
            let tangent = cornerTangents[corner]
            let source  = .indices[corner]
            var vertex  = source
            if tangents[vertex].w == 0
            {
                tangents[vertex] = tangent
                continue
            }

            while tangents[vertex] != tangent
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

            .indices[corner] = vertex
        }

        // A vertex no triangle uses keeps a frame along X.
        for ref tangent in tangents where tangent.w == 0
        {
            deref tangent = {1, 0, 0, 1}
        }

        .tangents = #move tangents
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
    mtd generateTangents()
    {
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
                    primitive.generateTangents(reader.tangentTexCoord())
                }
            }
        }
    }
}

// Bits of [[MikkTSpaceTriangle.flags]].
private const GroupWithAny     = 1_u32     // The texture mapping gives the face no direction: it joins any group.
private const OrientPreserving = 2_u32     // The texture mapping keeps the winding of the face.

// Marks a missing triangle or group.
private const NoIndex = Swag.U32.Max

// Smallest positive normal `f32`, under which MikkTSpace takes a value for zero.
private const SmallestNormal = 1.17549435e-38_f32

// The cosine of the angle over which the default MikkTSpace splits the tangents of one group: 180 degrees.
private const SplitCosine = -1_f32

// A face that is not degenerate, with its texture derivatives and its links.
private struct MikkTSpaceTriangle
{
    ids:       [3] u32     // Welded vertex of each corner.
    neighbors: [3] u32     // Face across the edge from corner `i` to the next, or `NoIndex`.
    groups:    [3] u32     // Group of each corner, or `NoIndex`.
    os, ot:    Vector3     // Unit position derivatives along U and V, zero when undefined.
    triangle:  u32         // Index of the triangle in the primitive.
    flags:     u32         // `GroupWithAny` and `OrientPreserving`.
}

// The faces around one welded vertex that share a mapping orientation and are joined through edges.
private struct MikkTSpaceGroup
{
    vertex:           u32      // Welded vertex.
    orientPreserving: bool     // Orientation of every face of the group.
    first, count:     u32      // Range of the faces in `MikkTSpace.groupFaces`.
}

// A set of faces of a group whose tangents are averaged together.
private struct MikkTSpaceSubgroup
{
    first, count: u32         // Range of the faces in the member list of the group.
    tangent:      Vector3     // Averaged unit tangent.
}

// One edge of a face, its ends ordered, to pair the faces that share it.
private struct MikkTSpaceEdge
{
    key:  u64     // Lower end in the high half, higher end in the low half.
    face: u32
}

// The state of one MikkTSpace run over a primitive.
//
// Corners are welded by value: two corners with the same position, normal and coordinates are
// one vertex, whatever their indices. With flat normals the corners of one face share its normal,
// so the welded items are the corners themselves; otherwise they are the vertices.
private struct MikkTSpace
{
    primitive:   *Primitive
    texCoords:   [..] const Vector2
    flat:        bool
    faceNormals: Array!{Vector3}
    ids:         Array!{u32}     // Welded item of each corner.
    triangles:   Array!{MikkTSpaceTriangle}
    degenerate:  Array!{u32}     // Triangles whose corners do not span three positions.
    groups:      Array!{MikkTSpaceGroup}
    groupFaces:  Array!{u32}
    tangents:    Array!{Vector4}     // Result, per corner.
}

private impl MikkTSpace
{
    // Returns the tangent of each corner, with the glTF bitangent sign in W.
    mtd run()->Array!{Vector4}
    {
        let cornerCount = .primitive.triangleCount() * 3
        .tangents.reserve(cornerCount)
        for cornerCount
        {
            .tangents.add({1, 0, 0, 1})
        }

        if .flat
        {
            .faceNormals.reserve(cornerCount / 3)
            for triangle in cornerCount / 3
            {
                let p0 = .cornerPosition(triangle * 3)
                .faceNormals.add(unitOrZero((.cornerPosition(triangle * 3 + 1) - p0).cross(.cornerPosition(triangle * 3 + 2) - p0)))
            }
        }

        .weld()
        .initTriangles()
        .buildNeighbors()
        .buildGroups()
        .generateSpaces()
        .copyToDegenerates()
        return #move .tangents
    }

    mtd const cornerPosition(corner: u64)->Vector3 => .primitive.positions[.primitive.indices[corner]]

    // Attributes of a welded item, a vertex or a corner.
    mtd const position(item: u32)->Vector3 => .primitive.positions[.flat ? .primitive.indices[item] : item]
    mtd const normal(item: u32)->Vector3   => .flat ? .faceNormals[item / 3] : .primitive.normals[item]
    mtd const texCoord(item: u32)->Vector2 => .texCoords[.flat ? .primitive.indices[item] : item]

    // Maps every corner to the first item with the same position, normal and coordinates.
    mtd weld()
    {
        // Positive and negative zero are equal, so they hash alike.
        func bits(value: f32)->u64 => cast(u64, cast #bit (u32, value + 0))
        func mix(hash: u64, value: f32)->u64 => (hash ^ bits(value)) * #wrap 0x100000001B3_u64

        let count = .flat ? .primitive.indices.count : .primitive.positions.count
        var items:   Array!{u32}     // Welded item of each item.
        var byKey:   HashTable!{u64, u32}     // First item of a hash, plus one.
        var sameKey: Array!{u32}     // Next item of the same hash, plus one.
        items.resize(count)
        sameKey.resize(count)
        for i in count
        {
            let item     = cast(u32, i)
            let position = .position(item)
            let normal   = .normal(item)
            let texCoord = .texCoord(item)
            var hash     = 0xCBF29CE484222325_u64
            hash = mix(mix(mix(hash, position.x), position.y), position.z)
            hash = mix(mix(mix(hash, normal.x), normal.y), normal.z)
            hash = mix(mix(hash, texCoord.x), texCoord.y)

            let entry = byKey.findOrAdd(hash)
            var found = entry.value
            while found and
                  (.position(found - 1) != position or
                   .normal(found - 1) != normal or
                   .texCoord(found - 1) != texCoord)
            {
                found = sameKey[found - 1]
            }

            if found
            {
                items[item] = found - 1
                continue
            }

            sameKey[item] = entry.value
            entry.value   = item + 1
            items[item]   = item
        }

        .ids.resize(.primitive.triangleCount() * 3)
        for ref id, corner in .ids
        {
            deref id = items[.flat ? cast(u32, corner) : .primitive.indices[corner]]
        }
    }

    // Sets the degenerate triangles aside, and gives the others their texture derivatives.
    mtd initTriangles()
    {
        .triangles.reserve(.primitive.triangleCount())
        for triangle in cast(u32, .primitive.triangleCount())
        {
            let p0 = .cornerPosition(triangle * 3)
            let p1 = .cornerPosition(triangle * 3 + 1)
            let p2 = .cornerPosition(triangle * 3 + 2)
            if p0 == p1 or p0 == p2 or p1 == p2
            {
                .degenerate.add(triangle)
                continue
            }

            var info = MikkTSpaceTriangle{triangle: triangle, flags: GroupWithAny}
            for corner in 3
            {
                info.ids[corner]       = .ids[triangle * 3 + corner]
                info.neighbors[corner] = NoIndex
                info.groups[corner]    = NoIndex
            }

            // Solve the edges for the derivatives of the position along U and V.
            let t1   = .texCoord(info.ids[0])
            let t2   = .texCoord(info.ids[1])
            let t3   = .texCoord(info.ids[2])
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
            let os   = d1 * t31y - d2 * t21y
            let ot   = d1 * (-t31x) + d2 * t21x
            if area > 0
            {
                info.flags |= OrientPreserving
            }

            if notZero(area)
            {
                let lengthS = Math.sqrt(os.lengthSquared())
                let lengthT = Math.sqrt(ot.lengthSquared())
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
                    info.flags &= ~GroupWithAny
                }
            }

            .triangles.add(info)
        }
    }

    // Links each face to the face across each of its edges, opposite winding first come.
    mtd buildNeighbors()
    {
        var edges: Array!{MikkTSpaceEdge}
        edges.reserve(.triangles.count * 3)
        for info, face in .triangles
        {
            for corner in 3
            {
                let a = info.ids[corner]
                let b = info.ids[(corner + 1) % 3]
                edges.add({(cast(u64, Math.min(a, b)) << 32) | Math.max(a, b), cast(u32, face)})
            }
        }

        // Pairs are searched among the faces of one edge, in face order.
        edges.sort(func(x, y: MikkTSpaceEdge)->s32 => x.key != y.key ? x.key <=> y.key : x.face <=> y.face)

        // Returns the edge of `ids` that joins the ends of `key`: edge `n` runs from corner `n` to the next.
        func edgeOf(ids: [3] u32, key: u64)->u32
        {
            let low  = cast(u32, key >> 32)
            let high = cast(u32, key & 0xFFFFFFFF)
            if ids[0] != low and ids[0] != high
            {
                return 1
            }

            return ids[1] == low or ids[1] == high ? 0 : 2
        }

        // Pairs the first two faces that run along an edge in opposite directions.
        for edge, i in edges
        {
            let first   = ref .triangles[edge.face]
            let numberA = edgeOf(first.ids, edge.key)
            if first.neighbors[numberA] != NoIndex
            {
                continue
            }

            for j in i + 1 until edges.count
            {
                let other = edges[j]
                if other.key != edge.key
                {
                    break
                }

                let second  = ref .triangles[other.face]
                let numberB = edgeOf(second.ids, other.key)
                let reverse = second.ids[numberB] == first.ids[(numberA + 1) % 3] and second.ids[(numberB + 1) % 3] == first.ids[numberA]
                if reverse and second.neighbors[numberB] == NoIndex
                {
                    first.neighbors[numberA]  = other.face
                    second.neighbors[numberB] = edge.face
                    break
                }
            }
        }
    }

    // Gathers, around each vertex, the faces of one orientation that are joined through edges.
    mtd buildGroups()
    {
        var pending: Array!{u32}
        for face in cast(u32, .triangles.count)
        {
            for corner in 3
            {
                let info = ref .triangles[face]
                if info.flags & GroupWithAny or info.groups[corner] != NoIndex
                {
                    continue
                }

                let group = cast(u32, .groups.count)
                let first = cast(u32, .groupFaces.count)
                .groups.add({info.ids[corner], (info.flags & OrientPreserving) != 0, first, 0})
                .groupFaces.add(face)
                info.groups[corner] = group

                pending.clear()
                pending.add(info.neighbors[corner])
                pending.add(info.neighbors[(corner + 2) % 3])
                while not pending.isEmpty()
                {
                    let next = pending.back()
                    pending.removeBack()
                    if next != NoIndex
                    {
                        .join(next, group, ref pending)
                    }
                }

                .groups[group].count = cast(u32, .groupFaces.count) - first
            }
        }
    }

    // Adds `face` to `group` when it has the orientation of the group, and queues its neighbors around the vertex.
    mtd join(face, group: u32, pending: *Array!{u32})
    {
        let info   = ref .triangles[face]
        let corner = cornerOf(info.ids, .groups[group].vertex)
        if info.groups[corner] != NoIndex
        {
            return
        }

        // The first group to reach a face without a mapping direction gives it its orientation.
        let orient = .groups[group].orientPreserving
        if info.flags & GroupWithAny and
           info.groups[0] == NoIndex and
           info.groups[1] == NoIndex and
           info.groups[2] == NoIndex
        {
            info.flags = orient ? info.flags | OrientPreserving : info.flags & ~OrientPreserving
        }

        if ((info.flags & OrientPreserving) != 0) != orient
        {
            return
        }

        .groupFaces.add(face)
        info.groups[corner] = group
        pending.add(info.neighbors[corner])
        pending.add(info.neighbors[(corner + 2) % 3])
    }

    // Splits each group into the faces whose tangents agree, and gives each corner the average of its subgroup.
    mtd generateSpaces()
    {
        var os, ot:    Array!{Vector3}     // Projected derivatives of each face of the group.
        var members:   Array!{u32}         // Faces of the subgroups of the group, back to back.
        var subgroups: Array!{MikkTSpaceSubgroup}
        for group in .groups
        {
            let normal = .normal(group.vertex)
            os.clear()
            ot.clear()
            for i in group.count
            {
                let info = ref .triangles[.groupFaces[group.first + i]]
                os.add(projectOnto(info.os, normal))
                ot.add(projectOnto(info.ot, normal))
            }

            members.clear()
            subgroups.clear()
            for i in group.count
            {
                let face  = .groupFaces[group.first + i]
                let flags = .triangles[face].flags
                let first = cast(u32, members.count)
                for j in group.count
                {
                    let other    = .groupFaces[group.first + j]
                    let joinsAny = ((flags | .triangles[other].flags) & GroupWithAny) != 0
                    if joinsAny or
                       other == face or
                       (os[i].dot(os[j]) > SplitCosine and ot[i].dot(ot[j]) > SplitCosine)
                    {
                        members.add(other)
                    }
                }

                let count = cast(u32, members.count) - first

                // A subgroup already met keeps its tangent; the new members are dropped.
                let faces = Swag.makeSlice(members.buffer + first, count)
                Slice.sort(faces)

                var tangent: Vector3
                var known = false
                for subgroup in subgroups where subgroup.count == count
                {
                    if Slice.equals(Swag.makeSlice(members.buffer + subgroup.first, count), faces)
                    {
                        tangent = subgroup.tangent
                        known   = true
                        break
                    }
                }

                if known
                {
                    members.resize(first)
                }
                else
                {
                    tangent = .averageTangent(faces, group.vertex)
                    subgroups.add({first, count, tangent})
                }

                // MikkTSpace's bitangent follows increasing V; glTF's follows decreasing V.
                let info = ref .triangles[face]
                let sign = group.orientPreserving ? -1_f32 : 1_f32
                .tangents[info.triangle * 3 + cornerOf(info.ids, group.vertex)] = {tangent.x, tangent.y, tangent.z, sign}
            }
        }
    }

    // Returns the unit average of the tangents of `faces` at `vertex`, each weighted by its angle there.
    mtd averageTangent(faces: [..] const u32, vertex: u32)->Vector3
    {
        var result: Vector3
        for face in faces
        {
            let info = ref .triangles[face]
            if info.flags & GroupWithAny
            {
                continue
            }

            let corner = cornerOf(info.ids, vertex)
            let normal = .normal(vertex)
            let here   = .position(info.ids[corner])
            let before = projectOnto(.position(info.ids[(corner + 2) % 3]) - here, normal)
            let after  = projectOnto(.position(info.ids[(corner + 1) % 3]) - here, normal)
            let angle  = Math.acos(Math.clamp(before.dot(after), -1, 1))
            result += projectOnto(info.os, normal) * angle
        }

        return unitOrZero(result)
    }

    // Gives each corner of a degenerate triangle the tangent of the first good corner of its welded vertex.
    mtd copyToDegenerates()
    {
        if .degenerate.isEmpty()
        {
            return
        }

        var firstCorner: Array!{u32}     // First good corner of each welded item, plus one.
        firstCorner.resize(.flat ? .primitive.indices.count : .primitive.positions.count)
        for info in .triangles
        {
            for corner in 3 where not firstCorner[info.ids[corner]]
            {
                firstCorner[info.ids[corner]] = info.triangle * 3 + corner + 1
            }
        }

        for triangle in .degenerate
        {
            for corner in 3
            {
                let source = firstCorner[.ids[triangle * 3 + corner]]
                if source
                {
                    .tangents[triangle * 3 + corner] = .tangents[source - 1]
                }
            }
        }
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

// Returns the corner of `ids` that is the welded vertex `vertex`.
private func cornerOf(ids: [3] u32, vertex: u32)->u32 => ids[0] == vertex ? 0 : ids[1] == vertex ? 1 : 2
