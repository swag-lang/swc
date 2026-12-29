#global #[Swag.StrictSafety]
#global namespace ThreeDs

using Core, Core.Math, Prism.Usd

// Longest list of vertices walked at one position. Beyond, a corner makes a vertex of its own.
private const MaxPositionEntries = 64_u32

// What geometry may still add to the scene.
struct Budget
{
    vertices: u64
    indices:  u64
}

// Turns a mesh of the file into primitives, one per material.
struct MeshBuilder
{
    #[Swag.View]
    mesh:    *const MeshEntry
    options: ImportOptions
    #[Swag.View]
    budget:  *Budget
}

impl MeshBuilder
{
    // Builds the primitives, whose materials are the indices in `mesh.groups`, or `NoMaterial` for the
    // faces that no group has. `toNode` takes the vertices to the node that places them.
    mtd build(toNode: Matrix4x4)->Array!{Primitive} fail
    {
        let mesh  = .mesh
        let count = mesh.corners.count / 3
        var positions: Array!{Vector3}
        positions.reserve(mesh.positions.count)
        for position in mesh.positions
        {
            positions.add(toNode.transformPoint(position))
        }

        // Of the groups that name a face, the last one has it.
        var groupOf: Array!{u32}
        groupOf.resize(count)
        groupOf.fill(NoMaterial)
        for ref group, index in mesh.groups
        {
            for face in group.faces
            {
                groupOf[face] = cast(u32, index)
            }
        }

        var order:  Array!{u32}
        var starts: Array!{u32}
        starts.resize(mesh.groups.count + 2)
        for group in groupOf
        {
            starts[slotOf(group) + 1] += 1
        }

        for index in mesh.groups.count + 1
        {
            starts[index + 1] += starts[index]
        }

        var next = starts
        order.resize(count)
        for group, face in groupOf
        {
            order[next[slotOf(group)]] = cast(u32, face)
            next[slotOf(group)]        += 1
        }

        let normals = .normalsOf(positions)
        var heads: Array!{u32}
        heads.resize(positions.count)
        heads.fill(NoIndex)
        var result: #returntype
        for slot in mesh.groups.count + 1 where starts[slot] != starts[slot + 1]
        {
            try checkImportCancellation("3DS")
            var primitive = try .buildPart(positions, normals, order[starts[slot] until starts[slot + 1]], heads.toSlice())
            if not primitive.indices.isEmpty()
            {
                primitive.material = slot ? cast(u32, slot - 1) : NoMaterial
                result.add(#move primitive)
            }
        }

        return result
    }

    private func slotOf(group: u32)->u64 => group == NoMaterial ? 0 : cast(u64, group) + 1

    // Returns the normal of each corner: the one of its face, or the mean of those that share a smoothing
    // group there. Vertices at the same place, which texture coordinates split, are one there.
    private mtd const normalsOf(positions: Array!{Vector3})->Array!{Vector3}
    {
        let mesh = .mesh
        var shares:  Array!{Vector3}
        var result:  #returntype
        var masks:   Array!{u32}
        var points:  Array!{u32}
        var pointOf: Array!{u32}
        var known:   HashTable!{Vector3, u32}
        for position, index in positions
        {
            // Two zeros are at the same place.
            let key = position + Vector3{}
            if not known.contains(key)
            {
                known.add(key, cast(u32, index))
            }

            pointOf.add(known[key])
        }

        for face in mesh.corners.count / 3
        {
            let corners = mesh.corners[face * 3 until face * 3 + 3]
            let a       = positions[corners[0]]
            let b       = positions[corners[1]]
            let c       = positions[corners[2]]
            let normal  = unitFaceNormal(a, b, c)
            for corner, index in corners
            {
                let place  = positions[corner]
                let before = unitVector(positions[corners[(index + 2) % 3]] - place)
                let after  = unitVector(positions[corners[(index + 1) % 3]] - place)
                shares.add(normal * Math.acos(Math.clamp(before.dot(after), -1, 1)))
                result.add(normal)
                points.add(pointOf[corner])
                masks.add(mesh.masks.isEmpty() ? 0 : mesh.masks[face])
            }
        }

        if mesh.masks.isEmpty()
        {
            return result
        }

        let sums = groupedNormals(points.toSlice(), shares.toSlice(), masks.toSlice(), positions.count)
        for sum, corner in sums where not sum.isZeroEpsilon()
        {
            result[corner] = unitVector(sum)
        }

        return result
    }

    // Builds the primitive of `faces`. `heads` gives the first vertex at each position, and is left
    // cleared.
    private mtd buildPart(positions, normals: Array!{Vector3}, faces: [..] const u32, heads: [..] u32)->Primitive fail
    {
        let mesh = .mesh
        var result:  #returntype
        var nexts:   Array!{u32}
        var origins: Array!{u32}
        if not mesh.texCoords.isEmpty()
        {
            result.texCoordSets.add({})
        }

        for face in faces
        {
            // A face without area draws nothing.
            if normals[face * 3].isZero()
            {
                continue
            }

            if .budget.indices < 3
            {
                fail limitError("3DS scene exceeds the limit of % indices", .options.maxIndices)
            }

            .budget.indices -= 3
            for corner in face * 3 until face * 3 + 3
            {
                let position = mesh.corners[corner]
                let normal   = normals[corner]
                var vertex   = heads[position]
                for _ in MaxPositionEntries
                {
                    if vertex == NoIndex or result.normals[vertex] == normal
                    {
                        break
                    }

                    vertex = nexts[vertex]
                }

                if vertex == NoIndex or result.normals[vertex] != normal
                {
                    if .budget.vertices == 0
                    {
                        fail limitError("3DS scene exceeds the limit of % output vertices", .options.maxVertices)
                    }

                    .budget.vertices -= 1
                    vertex = cast(u32, result.positions.count)
                    nexts.add(heads[position])
                    origins.add(position)
                    heads[position] = vertex
                    result.positions.add(positions[position])
                    result.normals.add(normal)
                    if not mesh.texCoords.isEmpty()
                    {
                        // The V of the file points up.
                        let texCoord = mesh.texCoords[position]
                        result.texCoordSets[0].add({texCoord.x, 1 - texCoord.y})
                    }
                }

                result.indices.add(vertex)
            }
        }

        for position in origins
        {
            heads[position] = NoIndex
        }

        return result
    }
}
