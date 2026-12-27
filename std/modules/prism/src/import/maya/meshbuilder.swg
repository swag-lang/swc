#global namespace Maya

using Core, Core.Math, Core.Errors

private struct Corner
{
    edge:       u32
    start, end: u32
    reversed:   bool
    smooth:     bool
}

private struct EdgeCorners
{
    start, end: u32
}

private struct NormalLink
{
    parent: u32
    rank:   u8
}

// Builds triangles and joins face normals across the soft edges of each shape.
struct MeshBuilder
{
    options: ImportOptions
    meters:  f32

    private
    {
        vertices:    u64
        indices:     u64
        cutter:      PolygonCutter
        outline:     Array!{Vector3}
        corners:     Array!{Corner}
        links:       Array!{NormalLink}
        edgeCorners: HashTable!{u32, EdgeCorners}
    }
}

impl MeshBuilder
{
    mtd build(shape: *const Shape, name: string)->Primitive fail
    {
        if shape.faces.count != shape.faceCount
        {
            fail invalidError("Maya ASCII mesh '%' is missing polygon faces", name)
        }

        .edgeCorners.clear()
        .links.clear()
        var primitive: Primitive
        if not shape.uv.isEmpty()
        {
            primitive.texCoordSets.add({})
        }

        for index in shape.faceCount
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya ASCII")
            }

            try .addFace(shape, name, ref shape.faces[index], ref primitive)
        }

        if not .edgeCorners.isEmpty()
        {
            .smoothNormals(ref primitive)
        }

        .vertices += primitive.positions.count
        .indices  += primitive.indices.count
        return primitive
    }

    private mtd addFace(shape: *const Shape, name: string, face: *const Face, primitive: *Primitive) fail
    {
        .outline.clear()
        .corners.clear()
        let count = face.edges.count
        for edgeIndex, index in face.edges
        {
            let reversed = edgeIndex < 0
            let id       = reversed ? cast(u32, -1_s64 - edgeIndex) : cast(u32, edgeIndex)
            let edge     = shape.edges.tryFind(id)
            if not edge
            {
                fail invalidError("Maya ASCII mesh '%' references missing edge %", name, id)
            }

            let e     = edge.value
            let start = reversed ? e.end : e.start
            let end   = reversed ? e.start : e.end
            if index != 0 and .corners[index - 1].end != start
            {
                fail invalidError("Maya ASCII mesh '%' has polygon edges that do not join", name)
            }

            let point = shape.positions.tryFind(start)
            if not point
            {
                fail invalidError("Maya ASCII mesh '%' references missing vertex %", name, start)
            }

            let position = (point.value + shape.offsets.getOrDefault(start, {})) * .meters
            if not position.isFinite()
            {
                fail invalidError("Maya ASCII mesh '%' has a vertex outside the finite position range", name)
            }

            .corners.add({id, start, end, reversed, e.smooth})
            .outline.add(position)
        }

        if .corners[count - 1].end != .corners[0].start
        {
            fail invalidError("Maya ASCII mesh '%' has a polygon whose edges do not close", name)
        }

        for uv in face.uv where uv != Missing and not shape.uv.contains(uv)
        {
            fail invalidError("Maya ASCII mesh '%' references missing UV %", name, uv)
        }

        for color in face.color where color != Missing and not shape.colors.contains(color)
        {
            fail invalidError("Maya ASCII mesh '%' references missing vertex color %", name, color)
        }

        .cutter.cut(.outline.toSlice())
        if .cutter.triangles.isEmpty()
        {
            return
        }

        let maxVertices = Math.min(.options.maxVertices, Swag.U32.Max)
        let maxIndices  = Math.min(.options.maxIndices, Swag.U32.Max)
        if .vertices + primitive.positions.count + count > maxVertices
        {
            fail limitError("Maya ASCII scene exceeds the limit of % output vertices", maxVertices)
        }

        if .indices + primitive.indices.count + .cutter.triangles.count > maxIndices
        {
            fail limitError("Maya ASCII scene exceeds the limit of % triangle indices", maxIndices)
        }

        let first  = cast(u32, primitive.positions.count)
        let normal = .faceNormal()
        for position, index in .outline
        {
            primitive.positions.add(position)
            primitive.normals.add(normal)
            .links.add({parent: first + cast(u32, index)})
            if not primitive.texCoordSets.isEmpty()
            {
                let uv = face.uv.isEmpty() ? Missing : face.uv[index]
                primitive.texCoordSets[0].add(shape.uv.getOrDefault(uv, {}))
            }

            if not shape.colors.isEmpty()
            {
                let color = face.color.isEmpty() ? Missing : face.color[index]
                primitive.colors.add(shape.colors.getOrDefault(color, {1, 1, 1, 1}))
            }
        }

        for index in .cutter.triangles
        {
            primitive.indices.add(first + index)
        }

        for corner, index in .corners where corner.smooth
        {
            let a    = first + cast(u32, index)
            let b    = first + cast(u32, (index + 1) % count)
            let pair = corner.reversed ? EdgeCorners{b, a} : EdgeCorners{a, b}
            if let other = .edgeCorners.tryFind(corner.edge)
            {
                .join(pair.start, other.value.start)
                .join(pair.end, other.value.end)
            }
            else
            {
                discard .edgeCorners.add(corner.edge, pair)
            }
        }
    }

    private mtd const faceNormal()->Vector3
    {
        let origin = .outline[0]
        var x, y, z: f64
        for index in 1 until .outline.count - 1
        {
            let a  = .outline[index]
            let b  = .outline[index + 1]
            let ax = cast(f64, a.x) - origin.x
            let ay = cast(f64, a.y) - origin.y
            let az = cast(f64, a.z) - origin.z
            let bx = cast(f64, b.x) - origin.x
            let by = cast(f64, b.y) - origin.y
            let bz = cast(f64, b.z) - origin.z
            x += ay * bz - az * by
            y += az * bx - ax * bz
            z += ax * by - ay * bx
        }

        let length = Math.sqrt(x * x + y * y + z * z)
        return length == 0 ? {} : {cast(f32, x / length), cast(f32, y / length), cast(f32, z / length)}
    }

    private mtd root(index: u32)->u32
    {
        var current = index
        while .links[current].parent != current
        {
            let parent = .links[current].parent
            .links[current].parent = .links[parent].parent
            current = parent
        }

        return current
    }

    private mtd join(first, second: u32)
    {
        let a = .root(first)
        let b = .root(second)
        if a == b
        {
            return
        }

        if .links[a].rank < .links[b].rank
        {
            .links[a].parent = b
        }
        else
        {
            .links[b].parent = a
            if .links[a].rank == .links[b].rank
            {
                .links[a].rank += 1
            }
        }
    }

    private mtd smoothNormals(primitive: *Primitive)
    {
        var sums: Array!{Vector3}
        sums.resize(.links.count)
        for normal, index in primitive.normals
        {
            sums[.root(cast(u32, index))] += normal
        }

        for ref normal, index in primitive.normals
        {
            let sum = sums[.root(cast(u32, index))]
            if not sum.isZero()
            {
                deref normal = sum.normalized()
            }
        }
    }
}
