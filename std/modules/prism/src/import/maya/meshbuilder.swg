#global namespace Maya

using Core, Core.Math, Core.Errors

private const MaxUvSets = 4

// Target offsets of every vertex of every morphed mesh, bounded over the whole file.
private const MinMorphVertices = 32 * 1024 * 1024_u64
private func maxMorphVertices()->u64 => hostLimit(MinMorphVertices, 16)

private struct Corner
{
    edge:       u32
    start, end: u32
    following:  u32     // Next corner of the same contour.
    reversed:   bool
    smooth:     bool
}

private struct EdgeCorners
{
    start, end: u32
}

private struct LockedNormal
{
    vertex: u32
    normal: Vector3
}

private struct NormalLink
{
    parent: u32
    rank:   u8
}

private struct FaceFragment
{
    firstVertex, vertexCount: u64
    firstIndex, indexCount:   u64
    material: u32
}

// Builds triangles and joins face normals across the soft edges of each shape.
struct MeshBuilder
{
    options:   ImportOptions
    meters:    f32
    holesLeft: bool     // A hole of some face could not be cut out.
    issue:     PolygonIssue     // First face of the last mesh built that was cut approximately.

    private
    {
        vertices:    u64
        indices:     u64
        morphed:     u64
        cutter:      PolygonCutter
        outline:     Array!{Vector3}
        starts:      Array!{u32}             // First corner of each hole of the current face.
        uvSets:      Array!{u32}             // File index of each UV set of the current shape.
        locked:      Array!{LockedNormal}    // Normals the file fixes, over the computed ones.
        faceCorner:  u64                     // Corners of the faces before the current one.
        usesLocked:  bool
        corners:     Array!{Corner}
        links:       Array!{NormalLink}
        edgeCorners: HashTable!{u32, EdgeCorners}
    }
}

impl MeshBuilder
{
    mtd build(shape: *const Shape, name: string, binding: maybe *const MeshMaterialBindings, skin: maybe *const SkinBinding = null,
              morph: maybe *const MorphBinding = null)->Array!{Primitive} fail
    {
        if shape.faces.count != shape.faceCount
        {
            fail invalidError("Maya mesh '%' is missing polygon faces", name)
        }

        .edgeCorners.clear()
        .links.clear()
        .issue = {}
        .locked.clear()
        .faceCorner = 0
        .usesLocked = not shape.normals.isEmpty() and shape.normalsNote() == ""
        .uvSets.clear()
        if not shape.uv.isEmpty()
        {
            .uvSets.add(0)
        }

        // Materials and shaders read four sets at most.
        for ref set in shape.moreUv where .uvSets.count < MaxUvSets
        {
            .uvSets.add(set.index)
        }

        var primitive: Primitive
        primitive.texCoordSets.resize(.uvSets.count)

        var fragments: Array!{FaceFragment}
        var origins:   Array!{u32}
        let split = binding and not binding.faces.isEmpty()
        if binding
        {
            primitive.material = binding.fallback
        }

        for index in shape.faceCount
        {
            if index % 4096 == 0
            {
                try checkImportCancellation("Maya")
            }

            let firstVertex = primitive.positions.count
            let firstIndex  = primitive.indices.count
            try .addFace(shape, name, ref shape.faces[index], ref primitive)
            .issue.add(index, .cutter.fallback)
            if (skin or morph) and firstVertex != primitive.positions.count
            {
                for corner in .corners
                {
                    origins.add(corner.start)
                }
            }

            if split and firstIndex != primitive.indices.count
            {
                fragments.add({firstVertex, primitive.positions.count - firstVertex,
                               firstIndex, primitive.indices.count - firstIndex,
                               (unwrap binding).material(index)})
            }
        }

        if not .edgeCorners.isEmpty()
        {
            .smoothNormals(ref primitive)
        }

        for locked in .locked
        {
            primitive.normals[locked.vertex] = locked.normal
        }

        .vertices += primitive.positions.count
        .indices  += primitive.indices.count
        if primitive.indices.isEmpty()
        {
            return {}
        }

        if morph
        {
            try .addTargets(morph, origins.toSlice(), ref primitive)
        }

        if skin
        {
            for ref origin in origins
            {
                deref origin = skin.pointIds[deref origin]
            }

            discard skin.weights.apply(ref primitive, origins.toSlice(), skin.ownJoint)
        }

        if not fragments.isEmpty()
        {
            let material = fragments[0].material
            for fragment in fragments where fragment.material != material
            {
                return try partition(ref primitive, fragments.toSlice())
            }

            primitive.material = material
        }

        var result: #returntype
        result.add(#move primitive)
        return result
    }

    // The full shape supplies its normals before material boundaries split the triangles.
    private func partition(primitive: *const Primitive, fragments: [..] const FaceFragment)
        ->Array!{Primitive} fail
    {
        var result: #returntype
        var parts:  HashTable!{u32, u32}
        for fragment, ordinal in fragments
        {
            if ordinal % 4096 == 0
            {
                try checkImportCancellation("Maya")
            }

            if not parts.contains(fragment.material)
            {
                discard parts.add(fragment.material, cast(u32, result.count))
                result.add({material: fragment.material})
            }

            let target = ref result[parts[fragment.material]]
            let first  = fragment.firstVertex
            let end    = first + fragment.vertexCount
            let offset = target.positions.count
            target.positions.add(primitive.positions[first until end])
            target.normals.add(primitive.normals[first until end])
            if not primitive.influences.isEmpty()
            {
                target.influences.resize(primitive.influences.count)
                for ref set, index in target.influences
                {
                    let source = ref primitive.influences[index]
                    set.joints.add(source.joints[first * 4 until end * 4])
                    set.weights.add(source.weights[first until end])
                }
            }

            if not primitive.colors.isEmpty()
            {
                target.colors.add(primitive.colors[first until end])
            }

            target.targets.resize(primitive.targets.count)
            for ref shape, index in target.targets
            {
                shape.positions.add(primitive.targets[index].positions[first until end])
            }

            target.texCoordSets.resize(primitive.texCoordSets.count)
            for ref set, index in target.texCoordSets
            {
                set.add(primitive.texCoordSets[index][first until end])
            }

            for index in primitive.indices[fragment.firstIndex until fragment.firstIndex + fragment.indexCount]
            {
                target.indices.add(cast(u32, index - first + offset))
            }
        }

        return result
    }

    // One offset per vertex for each target, so triangulation and splits keep them aligned.
    private mtd addTargets(morph: *const MorphBinding, origins: [..] const u32, primitive: *Primitive) fail
    {
        let total = origins.count * morph.channels.count
        if total > maxMorphVertices() - .morphed
        {
            fail limitError("Maya scene exceeds the limit of % morph target offsets", maxMorphVertices())
        }

        .morphed += total
        for ref channel in morph.channels
        {
            try checkImportCancellation("Maya")
            var target: MorphTarget
            target.positions.reserve(origins.count)
            for origin in origins
            {
                target.positions.add(channel.offsets.getOrDefault(origin, {}))
            }

            primitive.targets.add(#move target)
        }
    }

    private mtd addFace(shape: *const Shape, name: string, face: *const Face, primitive: *Primitive) fail
    {
        .outline.clear()
        .corners.clear()
        .starts.clear()
        let count      = face.edges.count
        let faceCorner = .faceCorner
        .faceCorner += count
        var begin = 0_u64
        for hole in face.holes.count + 1
        {
            let end = hole < face.holes.count ? cast(u64, face.holes[hole]) : count
            if hole != 0
            {
                .starts.add(cast(u32, begin))
            }

            try .addContour(shape, name, face.edges[begin until end])
            begin = end
        }

        for uv in face.uv where uv != Missing and not shape.uv.contains(uv)
        {
            fail invalidError("Maya mesh '%' references missing UV %", name, uv)
        }

        for ref more in face.more
        {
            for ref points in shape.moreUv where points.index == more.set
            {
                for uv in more.ids where uv != Missing and not points.points.contains(uv)
                {
                    fail invalidError("Maya mesh '%' references missing UV %", name, uv)
                }
            }
        }

        for color in face.color where color != Missing and not shape.colors.contains(color)
        {
            fail invalidError("Maya mesh '%' references missing vertex color %", name, color)
        }

        var outer = count
        if face.holes.isEmpty()
        {
            .cutter.cut(.outline.toSlice())
        }
        else
        {
            outer = face.holes[0]
            if not .cutter.cutWithHoles(.outline.toSlice(), .starts.toSlice())
            {
                // The face keeps its outer contour.
                .holesLeft = true
                .outline.count = outer
                .corners.count = outer
                .cutter.cut(.outline.toSlice())
            }
        }

        if .cutter.triangles.isEmpty()
        {
            return
        }

        let maxVertices = Math.min(.options.maxVertices, Swag.U32.Max)
        let maxIndices  = Math.min(.options.maxIndices, Swag.U32.Max)
        if .vertices + primitive.positions.count + .outline.count > maxVertices
        {
            fail limitError("Maya scene exceeds the limit of % output vertices", maxVertices)
        }

        if .indices + primitive.indices.count + .cutter.triangles.count > maxIndices
        {
            fail limitError("Maya scene exceeds the limit of % triangle indices", maxIndices)
        }

        let first  = cast(u32, primitive.positions.count)
        let normal = .faceNormal(outer)
        for position, index in .outline
        {
            primitive.positions.add(position)
            primitive.normals.add(normal)
            .links.add({parent: first + cast(u32, index)})
            for ref coords, set in primitive.texCoordSets
            {
                coords.add(.coordinate(shape, face, .uvSets[set], index))
            }

            if .usesLocked
            {
                if let found = shape.normals.tryFind(cast(u32, faceCorner + index))
                {
                    let length = found.value.length()
                    if length > 0 and Math.isFinite(length)
                    {
                        .locked.add({first + cast(u32, index), found.value / length})
                    }
                }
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
            let b    = first + corner.following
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

    // Adds the corners of one closed contour of a face.
    private mtd addContour(shape: *const Shape, name: string, edges: [..] const s32) fail
    {
        let begin = .corners.count
        for edgeIndex, index in edges
        {
            let reversed = edgeIndex < 0
            let id       = reversed ? cast(u32, -1_s64 - edgeIndex) : cast(u32, edgeIndex)
            let edge     = shape.edges.tryFind(id)
            if not edge
            {
                fail invalidError("Maya mesh '%' references missing edge %", name, id)
            }

            let e     = edge.value
            let start = reversed ? e.end : e.start
            let end   = reversed ? e.start : e.end
            if index != 0 and .corners[.corners.count - 1].end != start
            {
                fail invalidError("Maya mesh '%' has polygon edges that do not join", name)
            }

            let point = shape.positions.tryFind(start)
            if not point
            {
                fail invalidError("Maya mesh '%' references missing vertex %", name, start)
            }

            let position = (point.value + shape.offsets.getOrDefault(start, {})) * .meters
            if not position.isFinite()
            {
                fail invalidError("Maya mesh '%' has a vertex outside the finite position range", name)
            }

            let following = cast(u32, index + 1 == edges.count ? begin : .corners.count + 1)
            .corners.add({id, start, end, following, reversed, e.smooth})
            .outline.add(position)
        }

        if .corners[.corners.count - 1].end != .corners[begin].start
        {
            fail invalidError("Maya mesh '%' has a polygon whose edges do not close", name)
        }
    }

    // The texture coordinate of corner `corner` in the UV set of file index `set`.
    private mtd const coordinate(shape: *const Shape, face: *const Face, set: u32, corner: u64)->Vector2
    {
        if set == 0
        {
            let id = face.uv.isEmpty() ? Missing : face.uv[corner]
            return shape.uv.getOrDefault(id, {})
        }

        var id = Missing
        for ref more in face.more where more.set == set
        {
            id = more.ids[corner]
        }

        for ref points in shape.moreUv where points.index == set
        {
            return points.points.getOrDefault(id, {})
        }

        return {}
    }

    private mtd const faceNormal(corners: u64)->Vector3
    {
        let origin = .outline[0]
        var x, y, z: f64
        for index in 1 until corners - 1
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
