#global namespace Ply

using Core, Core.Math

// Values read between two checks for cancellation.
private const CancellationValues = 262144_u64
private const MaxFaceCorners     = 65536_u64

// Copies of one vertex compared before another one is added, which bounds the time a hostile file
// can spend on a vertex that every face paints differently.
private const MaxCopiesCompared = 64

// Links of `Builder.copies`.
private const NotDrawn = Swag.U32.Max         // No face uses the vertex yet.
private const NoCopy   = Swag.U32.Max - 1     // The vertex has no further copy.

// Scale of the zeroth spherical harmonic, which a Gaussian splat stores its color in.
private const HarmonicScale = 0.28209479_f64

private const NoGroup = Swag.U32.Max

private const White = Vector4{1, 1, 1, 1}

// Values a face gives to one of its corners.
private struct Corner
{
    uv:    Vector2
    color: Vector4 = White
    group: u32     = NoGroup     // What is drawn on the face, an index in `Header.textures` or `Builder.materials`.
}

private struct Builder
{
    header:       Header
    cursor:       Cursor
    options:      ImportOptions
    vertexLimit:  u64
    sourceCount:  u64     // Vertices of the file; those after them are copies.
    missingCount: u64     // Vertices without a finite position, dropped once the faces are read.
    unchecked:    u64     // Values read since the last check for cancellation.
    primitive:    Primitive
    texCoords:    Array!{Vector2}
    lowestAlpha:  f32 = 1
    highestAlpha: f32

    // Vertices are split where the faces around them disagree. `copies` chains the copies of each
    // vertex, and is empty when faces hold nothing but indices.
    copies:        Array!{u32}
    groups:        Array!{u32}     // Group of each vertex, empty when no face selects one.
    hasCornerUvs:  bool
    hasFaceColors: bool

    // Materials the faces select, used in a file that names no texture.
    materials:    Array!{Material}
    hasMaterials: bool

    grid: RangeGrid

    faces: u64              // Faces added.
    issue: PolygonIssue     // The first of them cut approximately.

    // The face being read, kept to reuse the buffers.
    cutter:    PolygonCutter
    corners:   Array!{u32}
    cornerUvs: Array!{Vector2}
    outline:   Array!{Vector3}
}

func isFinitePoint(point: Vector3)->bool
    => Math.isFinite(point.x) and Math.isFinite(point.y) and Math.isFinite(point.z)

// Returns `vector` with a length of one, or zero when it has no direction.
private func unitOrZero(vector: Vector3)->Vector3
{
    let scale = Math.max(Math.abs(vector.x), Math.max(Math.abs(vector.y), Math.abs(vector.z)))
    if scale == 0 or not Math.isFinite(scale) or not Math.isFinite(vector.x + vector.y + vector.z)
    {
        return {}
    }

    return Vector3{vector.x / scale, vector.y / scale, vector.z / scale}.normalized()
}

// Returns a texture coordinate measured from the top of the image; PLY measures V from the bottom.
private func texCoordOf(u, v: f64)->Vector2
{
    let result = Vector2{cast(f32, u), cast(f32, 1 - v)}
    return Math.isFinite(result.x) and Math.isFinite(result.y) ? result : {}
}

// Returns a color channel as 0..1. Real values are stored so, and 16-bit ones span their type.
// Every other integer is an 8-bit value, which some writers declare as a wider or signed type.
private func channelOf(value: f64, type: ScalarType)->f32
{
    if not Math.isFinite(value)
    {
        return 0
    }

    switch type
    {
    case .F32, .F64: return cast(f32, Math.clamp(value, 0, 1))
    case .U16:       return cast(f32, Math.clamp(value / 65535, 0, 1))
    case .S8:        return cast(f32, Math.clamp((value < 0 ? value + 256 : value) / 255, 0, 1))
    default:         return cast(f32, Math.clamp(value / 255, 0, 1))
    }
}

// Reports whether a triangle has no area. The products of two 32-bit floats are exact in 64 bits,
// so only corners in line, or in the same place, are flat.
private func isFlat(a, b, c: Vector3)->bool
{
    let abx = cast(f64, b.x) - a.x
    let aby = cast(f64, b.y) - a.y
    let abz = cast(f64, b.z) - a.z
    let acx = cast(f64, c.x) - a.x
    let acy = cast(f64, c.y) - a.y
    let acz = cast(f64, c.z) - a.z
    return aby * acz == abz * acy and
           abz * acx == abx * acz and
           abx * acy == aby * acx
}

private impl Builder
{
    mtd progress(values: u64) fail
    {
        .unchecked += values
        if .unchecked >= CancellationValues
        {
            .unchecked = 0
            try checkImportCancellation("PLY")
        }
    }

    // Reads the body in the order of the file. Faces stored before the vertices are skipped, then
    // read once the vertices they name are known.
    mtd readBody() fail
    {
        for ref element in .header.elements
        {
            if element.kind == .Vertex
            {
                try .checkVertices(element)
            }

            if not .cursor.holds(element)
            {
                fail invalidError("PLY body ends before every value is read")
            }

            if element.kind == .Vertex
            {
                try .readVertices(element)
                .prepareCopies()
            }
            else if element.kind == .Material
            {
                try .readMaterials(element)
            }
            else if element.kind != .Other and .sourceCount
            {
                try .readFaces(element)
            }
            else
            {
                element.bodyStart = .cursor.offset
                try .skipRows(element)
            }
        }

        if not .sourceCount
        {
            fail invalidError("PLY file contains no vertices")
        }

        for element in .header.elements where element.bodyStart and element.kind != .Other
        {
            .cursor.offset = element.bodyStart
            try .readFaces(element)
        }

        if .primitive.indices.isEmpty() and not .grid.points.isEmpty()
        {
            try .addGrid()
        }
    }

    // Adds the surface of a range scan. A file with faces of its own does not need it.
    mtd addGrid() fail
    {
        let indices = try .grid.triangulate(.primitive.positions.toSlice())
        for triangle in indices.count / 3
        {
            .corners.clear()
            .corners.add(indices[triangle * 3 until triangle * 3 + 3])
            try .addFace({})
        }
    }

    // Reads the Phong materials faces select by row.
    mtd readMaterials(element: *const Element) fail
    {
        var values: [RoleCount] f64
        for _ in element.count
        {
            try .readScalars(element, ref values)
            var material = Material{metallic: 0}
            if element.hasColors()
            {
                material.baseColor = .materialColor(element, values)
                material.alphaMode = material.baseColor.w < 1 ? .Blend : .Opaque
            }

            let shininess = cast(f32, values[cast(u32, Role.Shininess)])
            if element.has(.Shininess) and Math.isFinite(shininess)
            {
                material.roughness = Obj.roughnessFromShininess(shininess)
            }

            .materials.add(#move material)
        }
    }

    // Reads a row without the lists it holds.
    mtd readScalars(element: *const Element, values: *[RoleCount] f64) fail
    {
        for property in element.properties
        {
            if property.role == .None
            {
                try .cursor.skipProperty(property)
            }
            else
            {
                (deref values)[cast(u32, property.role)] = try .cursor.readScalar(property.type)
            }
        }
    }

    mtd const checkVertices(element: *const Element) fail
    {
        if not element.has(.X) or not element.has(.Y) or not element.has(.Z)
        {
            fail invalidError("PLY vertices need x, y and z properties")
        }

        if element.count > .vertexLimit
        {
            fail limitError("PLY scene exceeds the limit of % vertices", .vertexLimit)
        }
    }

    mtd skipRows(element: *const Element) fail
    {
        // Without properties the count is free, and a hostile one is huge.
        if element.properties.isEmpty()
        {
            return
        }

        if not element.hasLists and .cursor.encoding != .Ascii
        {
            try .cursor.skip(0, element.count * element.rowBytes)
            return
        }

        for _ in element.count
        {
            for property in element.properties
            {
                try .cursor.skipProperty(property)
            }

            try .progress(element.rowValues)
        }
    }

    mtd linearChannel(value: f64, type: ScalarType)->f32
    {
        let channel = channelOf(value, type)
        return isReal(type) or type == .U16 ? Shading.decodeSrgb(channel) : Gpu.CpuTexel.SrgbToLinear[cast(u32, channel * 255 + 0.5)]
    }

    mtd materialColor(element: *const Element, values: [..] const f64)->Vector4
        =>
    {.linearChannel(values[cast(u32, Role.Red)], element.typeOf(.Red)),
     .linearChannel(values[cast(u32, Role.Green)], element.typeOf(.Green)),
     .linearChannel(values[cast(u32, Role.Blue)], element.typeOf(.Blue)),
     element.has(.Alpha) ? channelOf(values[cast(u32, Role.Alpha)], element.typeOf(.Alpha)) : 1}

    // Returns the linear color of a row, and records the range its alpha spans.
    mtd readColor(element: *const Element, values: [..] const f64)->Vector4
    {
        let color = .materialColor(element, values)
        if element.has(.Alpha)
        {
            .lowestAlpha  = Math.min(.lowestAlpha, color.w)
            .highestAlpha = Math.max(.highestAlpha, color.w)
        }

        return color
    }

    mtd readVertices(element: *const Element) fail
    {
        // `Cursor.holds` has checked that the file has a row for each vertex.
        let count = element.count
        .primitive.positions.resize(count)

        let hasNormals = element.has(.NormalX) and element.has(.NormalY) and element.has(.NormalZ)
        if hasNormals
        {
            .primitive.normals.resize(count)
        }

        let hasColors = element.hasColors()
        let isSplat   = not hasColors and
                        element.has(.SplatRed) and
                        element.has(.SplatGreen) and
                        element.has(.SplatBlue)
        if hasColors or isSplat
        {
            .primitive.colors.resize(count)
        }

        let hasTexCoords = element.has(.U) and element.has(.V)
        if hasTexCoords
        {
            .texCoords.resize(count)
        }

        var values: [RoleCount] f64
        for row in count
        {
            try .readScalars(element, ref values)
            let position = Vector3{cast(f32, values[cast(u32, Role.X)]),
                                   cast(f32, values[cast(u32, Role.Y)]),
                                   cast(f32, values[cast(u32, Role.Z)])}
            .primitive.positions[row] = position
            try .progress(element.rowValues)
            if not isFinitePoint(position)
            {
                // Scanners write such a point where they measured nothing.
                .missingCount += 1
                continue
            }

            if hasNormals
            {
                .primitive.normals[row] = unitOrZero({cast(f32, values[cast(u32, Role.NormalX)]),
                                                      cast(f32, values[cast(u32, Role.NormalY)]),
                                                      cast(f32, values[cast(u32, Role.NormalZ)])})
            }

            if hasColors
            {
                .primitive.colors[row] = .readColor(element, values)
            }
            else if isSplat
            {
                .primitive.colors[row] = {.linearChannel(0.5 + HarmonicScale * values[cast(u32, Role.SplatRed)], .F64),
                                          .linearChannel(0.5 + HarmonicScale * values[cast(u32, Role.SplatGreen)], .F64),
                                          .linearChannel(0.5 + HarmonicScale * values[cast(u32, Role.SplatBlue)], .F64),
                                          1}
            }

            if hasTexCoords
            {
                .texCoords[row] = texCoordOf(values[cast(u32, Role.U)], values[cast(u32, Role.V)])
            }
        }

        if .missingCount and .missingCount == count
        {
            fail invalidError("PLY file has no vertex with a finite position")
        }

        .sourceCount = count
    }

    // Decides from the header what the faces give to their corners. Colors of the vertices win
    // over those of the faces, and texture coordinates of the faces over those of the vertices.
    mtd prepareCopies()
    {
        for element in .header.elements where element.kind == .Face and element.has(.Corners)
        {
            .hasCornerUvs  = element.has(.CornerUvs)
            .hasFaceColors = element.hasColors() and .primitive.colors.isEmpty()
            .hasMaterials  = .header.textures.isEmpty() and
                             element.has(.MaterialNumber) and
                             .header.materialCount() > 0
            if .hasMaterials or (element.has(.TextureNumber) and not .header.textures.isEmpty())
            {
                .groups.resize(.sourceCount)
                .groups.fill(NoGroup)
            }
        }

        if .hasCornerUvs
        {
            .texCoords.resize(.sourceCount)
            .texCoords.fill({})
        }

        if .hasFaceColors
        {
            .primitive.colors.resize(.sourceCount)
            .primitive.colors.fill(White)
        }

        if .hasCornerUvs or .hasFaceColors or not .groups.isEmpty()
        {
            .copies.resize(.sourceCount)
            .copies.fill(NotDrawn)
        }
    }

    mtd readFaces(element: *const Element) fail
    {
        let isGrid = element.kind == .Grid
        if not element.has(.Corners) or (isGrid and not .hasGridSize(element.count))
        {
            try .skipRows(element)
            return
        }

        if isGrid
        {
            .grid.columns = .header.columns
        }

        if element.kind == .Face
        {
            // Every row holds a list; most of them are triangles.
            .primitive.indices.reserve(.primitive.indices.count + Math.min(element.count, .options.maxIndices / 3) * 3)
        }

        var values: [RoleCount] f64
        for row in element.count
        {
            .cornerUvs.clear()
            for property in element.properties
            {
                switch property.role
                {
                case .None:
                    try .cursor.skipProperty(property)

                case .Corners:
                    if element.kind == .Strips
                    {
                        try .readStrips(property)
                    }
                    else if element.kind == .Grid
                    {
                        try .readSample(property, row)
                    }
                    else
                    {
                        try .readCorners(property, row)
                    }

                case .CornerUvs:
                    try .readCornerUvs(property)

                default:
                    values[cast(u32, property.role)] = try .cursor.readScalar(property.type)
                }
            }

            if element.kind == .Face
            {
                var shared: Corner
                if .hasFaceColors
                {
                    shared.color = .readColor(element, values)
                }

                if not .groups.isEmpty()
                {
                    let role   = .hasMaterials ? Role.MaterialNumber : Role.TextureNumber
                    let number = values[cast(u32, role)]
                    if number >= 0 and number < cast(f64, .groupCount())
                    {
                        shared.group = cast(u32, number)
                    }
                }

                try .addFace(shared)
            }

            try .progress(element.rowValues + .corners.count)
        }
    }

    // Reports whether the header lays out `count` samples of a range scanner in rows.
    mtd const hasGridSize(count: u64)->bool
        => .header.columns > 0 and
           count % .header.columns == 0 and
           count / .header.columns == .header.rows

    // Reads one sample of a range scanner, which names a vertex when it measured one.
    mtd readSample(property: *const Property, row: u64) fail
    {
        try .readCorners(property, row)
        if .corners.isEmpty()
        {
            .grid.addMissing()
        }
        else
        {
            .grid.points.add(.corners[0])
        }

        .corners.clear()
    }

    // Returns the number of textures or materials faces select from.
    mtd const groupCount()->u64 => .hasMaterials ? .header.materialCount() : .header.textures.count

    mtd readCorners(property: *const Property, row: u64) fail
    {
        let count = try .cursor.readCount(property.countType)
        if count > MaxFaceCorners
        {
            fail limitError("PLY face exceeds the limit of % corners", MaxFaceCorners)
        }

        .corners.clear()
        for _ in count
        {
            let vertex = try .cursor.readInteger(property.type)
            if vertex < 0 or cast(u64, vertex) >= .sourceCount
            {
                fail invalidError("PLY face % needs one of % vertices, found index %", row, .sourceCount, vertex)
            }

            .corners.add(cast(u32, vertex))
        }
    }

    mtd readCornerUvs(property: *const Property) fail
    {
        let count = try .cursor.readCount(property.countType)
        if count > MaxFaceCorners * 2
        {
            fail limitError("PLY face exceeds the limit of % corners", MaxFaceCorners)
        }

        for _ in count / 2
        {
            let u = try .cursor.readScalar(property.type)
            let v = try .cursor.readScalar(property.type)
            .cornerUvs.add(texCoordOf(u, v))
        }

        try .cursor.skip(count % 2, count % 2 * scalarSize(property.type))
    }

    // Reads a list of strips. Each vertex after the first two of a strip makes a triangle with the
    // two before it, and every other one turns the opposite way.
    mtd readStrips(property: *const Property) fail
    {
        let count  = try .cursor.readCount(property.countType)
        var previous: [2] u32
        var length = 0_u64
        for _ in count
        {
            let vertex = try .cursor.readInteger(property.type)
            if vertex == -1 or (property.type == .U32 and vertex == Swag.U32.Max)
            {
                length = 0
                continue
            }

            if vertex < 0 or cast(u64, vertex) >= .sourceCount
            {
                fail invalidError("PLY strip needs one of % vertices, found index %", .sourceCount, vertex)
            }

            let current = cast(u32, vertex)
            if length >= 2
            {
                let isTurned = length % 2 == 1
                .corners.clear()
                .corners.add(previous[isTurned ? 1 : 0])
                .corners.add(previous[isTurned ? 0 : 1])
                .corners.add(current)
                try .addFace({})
            }

            previous = [previous[1], current]
            length   += 1
            try .progress(1)
        }

        .corners.clear()
    }

    // Adds the triangles of the face in `corners`, none when it has no area or uses a vertex without
    // a finite position. Every corner takes the values of `shared`, and its own texture coordinate
    // when the face gives one to each.
    mtd addFace(shared: Corner) fail
    {
        let face = .faces
        .faces += 1
        let count = .corners.count
        if count < 3
        {
            return
        }

        if .missingCount
        {
            for vertex in .corners where not isFinitePoint(.primitive.positions[vertex])
            {
                return
            }
        }

        var triangleCount = 1_u64
        if count == 3
        {
            if isFlat(.primitive.positions[.corners[0]],
                      .primitive.positions[.corners[1]],
                      .primitive.positions[.corners[2]])
            {
                return
            }
        }
        else
        {
            .outline.clear()
            for vertex in .corners
            {
                .outline.add(.primitive.positions[vertex])
            }

            .cutter.cut(.outline.toSlice())
            .issue.add(face, .cutter.fallback)
            triangleCount = .cutter.triangles.count / 3
            if not triangleCount
            {
                return
            }
        }

        if .primitive.indices.count + triangleCount * 3 > .options.maxIndices
        {
            fail limitError("PLY scene exceeds the limit of % triangle indices", .options.maxIndices)
        }

        if not .copies.isEmpty()
        {
            for ref vertex, index in .corners
            {
                var corner = shared
                if .cornerUvs.count == count
                {
                    corner.uv = .cornerUvs[index]
                }

                deref vertex = try .splitVertex(deref vertex, corner)
            }
        }

        if count == 3
        {
            .primitive.indices.add(.corners.toSlice())
            return
        }

        for index in .cutter.triangles
        {
            .primitive.indices.add(.corners[index])
        }
    }

    // Returns the copy of `vertex` that holds the values of `corner`, added when there is none.
    mtd splitVertex(vertex: u32, corner: Corner)->u32 fail
    {
        if .copies[vertex] == NotDrawn
        {
            .copies[vertex] = NoCopy
            .setCorner(vertex, corner)
            return vertex
        }

        var copy = vertex
        for _ in MaxCopiesCompared
        {
            if .holdsCorner(copy, corner)
            {
                return copy
            }

            copy = .copies[copy]
            if copy == NoCopy
            {
                break
            }
        }

        let added = .primitive.positions.count
        if added >= .vertexLimit
        {
            fail limitError("PLY scene exceeds the limit of % vertices", .vertexLimit)
        }

        .primitive.positions.addBorrowed(ref .primitive.positions[vertex])
        if not .primitive.normals.isEmpty()
        {
            .primitive.normals.addBorrowed(ref .primitive.normals[vertex])
        }

        if not .primitive.colors.isEmpty()
        {
            .primitive.colors.addBorrowed(ref .primitive.colors[vertex])
        }

        if not .texCoords.isEmpty()
        {
            .texCoords.addBorrowed(ref .texCoords[vertex])
        }

        if not .groups.isEmpty()
        {
            .groups.add(corner.group)
        }

        let result = cast(u32, added)
        .copies.add(.copies[vertex])
        .copies[vertex] = result
        .setCorner(result, corner)
        return result
    }

    mtd setCorner(vertex: u32, corner: Corner)
    {
        if .hasCornerUvs
        {
            .texCoords[vertex] = corner.uv
        }

        if .hasFaceColors
        {
            .primitive.colors[vertex] = corner.color
        }

        if not .groups.isEmpty()
        {
            .groups[vertex] = corner.group
        }
    }

    mtd const holdsCorner(vertex: u32, corner: Corner)->bool
    {
        return (not .hasCornerUvs or .texCoords[vertex] == corner.uv) and
               (not .hasFaceColors or .primitive.colors[vertex] == corner.color) and
               (.groups.isEmpty() or .groups[vertex] == corner.group)
    }

    // Removes the vertices without a finite position, which no index names.
    mtd dropMissing()
    {
        // Keeps the values of an attribute whose vertex stays. `values` can be empty.
        func compact!{T}(values: *Array!{T}, moved: [..] const u32, kept: u64)
        {
            for index in values.count where moved[index] != NotDrawn and moved[index] != index
            {
                values[moved[index]] = values[index]
            }

            values.resize(Math.min(values.count, kept))
        }

        var moved: Array!{u32}
        moved.resize(.primitive.positions.count)
        var kept = 0_u32
        for position, index in .primitive.positions
        {
            moved[index] = NotDrawn
            if isFinitePoint(position)
            {
                moved[index] = kept
                kept         += 1
            }
        }

        compact(ref .primitive.positions, moved.toSlice(), kept)
        compact(ref .primitive.normals, moved.toSlice(), kept)
        compact(ref .primitive.colors, moved.toSlice(), kept)
        compact(ref .texCoords, moved.toSlice(), kept)
        compact(ref .groups, moved.toSlice(), kept)
        for ref index in .primitive.indices
        {
            deref index = moved[deref index]
        }
    }

    // Gives the vertices the file has no normal for the one of the faces around them. Normals that
    // are all missing are left out, since the renderer computes them.
    mtd completeNormals()
    {
        var missing = 0_u64
        for normal in .primitive.normals where normal.isZero()
        {
            missing += 1
        }

        if not missing
        {
            return
        }

        if missing == .primitive.normals.count
        {
            .primitive.normals.free()
            return
        }

        var sums: Array!{Vector3}
        sums.resize(.primitive.normals.count)
        for triangle in .primitive.triangleCount()
        {
            let a = .primitive.indices[triangle * 3]
            let b = .primitive.indices[triangle * 3 + 1]
            let c = .primitive.indices[triangle * 3 + 2]
            if .primitive.normals[a].isZero() or
               .primitive.normals[b].isZero() or
               .primitive.normals[c].isZero()
            {
                let origin = .primitive.positions[a]
                let normal = (.primitive.positions[b] - origin).cross(.primitive.positions[c] - origin)
                sums[a] += normal
                sums[b] += normal
                sums[c] += normal
            }
        }

        for ref normal, index in .primitive.normals where normal.isZero()
        {
            deref normal = unitOrZero(sums[index])
            if normal.isZero()
            {
                // No face with an area uses the vertex, so any direction will do.
                deref normal = Vector3.UnitZ
            }
        }
    }

    // Reports whether the colors need blending to show. Writers without transparency leave zero in
    // every alpha, which would hide the whole scene, so such an alpha is replaced.
    mtd resolveAlpha()->bool
    {
        if .lowestAlpha == 1 or .highestAlpha > 0
        {
            return .lowestAlpha < 1
        }

        for ref color in .primitive.colors
        {
            color.w = 1
        }

        return false
    }

    // Moves the geometry into one primitive per group, the faces without any last. A vertex belongs
    // to one group only, as `splitVertex` copies the ones several groups share.
    mtd takeParts()->Array!{Primitive}
    {
        let noGroup = cast(u32, .groupCount())
        var result: #returntype
        result.resize(noGroup + 1)

        // Without a number, faces take the first file.
        var isWhole = true
        var whole   = 0_u32
        if not .groups.isEmpty()
        {
            whole = .groups[.primitive.indices[0]]
            for index in .primitive.indices where .groups[index] != whole
            {
                isWhole = false
                break
            }
        }

        if isWhole
        {
            if not .texCoords.isEmpty()
            {
                .primitive.texCoordSets.add(#move .texCoords)
            }

            result[Math.min(whole, noGroup)] = #move .primitive
            return result
        }

        if not .texCoords.isEmpty()
        {
            for ref part in result
            {
                part.texCoordSets.resize(1)
            }
        }

        var moved: Array!{u32}
        moved.resize(.primitive.positions.count)
        moved.fill(NotDrawn)
        for index in .primitive.indices
        {
            let part = ref result[Math.min(.groups[index], noGroup)]
            if moved[index] == NotDrawn
            {
                moved[index] = cast(u32, part.positions.count)
                part.positions.add(.primitive.positions[index])
                if not .primitive.normals.isEmpty()
                {
                    part.normals.add(.primitive.normals[index])
                }

                if not .primitive.colors.isEmpty()
                {
                    part.colors.add(.primitive.colors[index])
                }

                if not .texCoords.isEmpty()
                {
                    part.texCoordSets[0].add(.texCoords[index])
                }
            }

            part.indices.add(moved[index])
        }

        .primitive = {}
        .texCoords.free()
        .groups.free()
        return result
    }

    // Says which values of the file change its look and are left out.
    mtd const noteSkipped(scene: *Scene)
        where ends scene.ignoredExtensions
    {
        for ref element in .header.elements where element.count
        {
            if element.kind == .Other
            {
                scene.noteIgnored(Format.toString("PLY element '%'", element.name))
                continue
            }

            if element.kind != .Vertex
            {
                continue
            }

            let isSplat = not element.hasColors() and element.has(.SplatRed)
            for name in element.skipped
            {
                switch name.toString()
                {
                case "opacity", "scale_0", "rot_0":
                    if isSplat
                    {
                        scene.noteIgnored("PLY Gaussian splat opacities, sizes and orientations")
                    }

                case "f_rest_0":
                    if isSplat
                    {
                        scene.noteIgnored("PLY Gaussian splat view-dependent colors")
                    }

                default:
                    if not element.hasColors()
                    {
                        scene.noteIgnored("PLY vertex intensity")
                    }
                }
            }
        }
    }

    mtd build(baseDirectory: maybe string)->Scene fail
    {
        var scene: #returntype
        var mesh:  Mesh

        // What reading the faces needed is released before the textures are loaded.
        .copies.free()
        .cornerUvs.free()
        .outline.free()
        .grid = {}
        try .issue.report(ref scene, .options, "PLY", "")
        .noteSkipped(ref scene)
        if .missingCount
        {
            .dropMissing()
        }

        let isBlended = .resolveAlpha()
        if .primitive.indices.isEmpty()
        {
            try addCloud(ref mesh, #move .primitive, "PLY", .options)
        }
        else
        {
            .completeNormals()
            let hasTexCoords = not .texCoords.isEmpty()
            var loader       = TextureLoader{options: .options, loadedBytes: .cursor.bytes.count}
            var parts        = .takeParts()
            for ref part, index in parts where not part.indices.isEmpty()
            {
                if .hasMaterials and index < .materials.count
                {
                    // The colors of the vertices or of the faces replace the one of the material.
                    let material = ref .materials[index]
                    if not part.colors.isEmpty()
                    {
                        material.baseColor = White
                        material.alphaMode = isBlended ? .Blend : .Opaque
                    }

                    part.material = cast(u32, scene.materials.count)
                    scene.materials.add(#move deref material)
                }
                else if index < .header.textures.count
                {
                    let name    = .header.textures[index]
                    var texture = NoTexture
                    if not hasTexCoords
                    {
                        scene.noteIgnored(Format.toString("PLY texture '%' of faces without texture coordinates", name))
                    }
                    else
                    {
                        if baseDirectory
                        {
                            texture = loader.load(ref scene, baseDirectory, name)
                        }

                        if texture == NoTexture
                        {
                            scene.noteIgnored(Format.toString("PLY texture '%' that cannot be read", name))
                        }
                    }

                    if texture != NoTexture
                    {
                        // The colors of a textured scan are a copy of its texture, not a tint.
                        part.colors.free()
                        part.material = cast(u32, scene.materials.count)

                        var material = Material{name: .header.textures[index], metallic: 0}
                        material.setTexture(.BaseColor, {texture: texture})
                        scene.materials.add(#move material)
                    }
                }

                mesh.primitives.add(#move deref part)
            }

            // Loading the textures stops early when cancelled, leaving the materials incomplete.
            try checkImportCancellation("PLY")
        }

        // Colors need a material of their own, since the default one is a metal.
        let painted = cast(u32, scene.materials.count)
        var isUsed  = false
        for ref part in mesh.primitives where part.material == NoMaterial and not part.colors.isEmpty()
        {
            part.material = painted
            isUsed        = true
        }

        for ref cloud in mesh.marks
        {
            cloud.material = painted
            isUsed         = true
        }

        if isUsed
        {
            scene.materials.add(Material{metallic: 0, alphaMode: isBlended ? .Blend : .Opaque})
        }

        scene.meshes.add(#move mesh)
        scene.nodes.add(Node{mesh: 0})
        scene.roots.add(0)
        return scene
    }
}

private func parse(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
{
    if bytes.count > options.maxInputBytes
    {
        fail limitError("PLY input exceeds the limit of %", Format.byteSize(options.maxInputBytes))
    }

    if not options.maxNodes
    {
        fail limitError("PLY scene exceeds the limit of % nodes", options.maxNodes)
    }

    var header  = try Header.parse(bytes)
    let cursor  = Cursor{bytes, header.bodyStart, header.encoding}
    var builder = Builder{header: #move header,
                          cursor: cursor,
                          options: options,
                          vertexLimit: Math.min(options.maxVertices, NoCopy)}
    try builder.readBody()
    try checkImportCancellation("PLY")
    return try builder.build(baseDirectory)
}

// Imports PLY files, in ASCII and in binary of either byte order: polygon meshes, triangle strips,
// range scans, point clouds, and Gaussian splats shown as the colored points of their centres. Vertices
// without a finite position are left out, with the faces that use them.
//
// The neighbouring samples of a range scan make a surface, open where the depth jumps. Faces can
// select one of the Phong materials of a file that names no image. Colors and texture coordinates can belong to vertices or to faces, and `comment TextureFile`
// lines name the images. Colored and textured faces get a material that is no metal, blended when
// a color has an alpha below one. A texture replaces the colors of the faces it covers.
//
// [[Prism.Scene.ignoredExtensions]] names the elements the importer does not read, such as `edge`,
// vertex intensities without colors, the shapes, opacities and view-dependent colors of Gaussian
// splats, and each texture that cannot be read or has no coordinates.
struct Importer {}

impl ISceneImporter for Importer
{
    mtd impl format()->SceneFormat => {"PLY - Polygon File Format", ".ply"}

    mtd impl matches(head: [..] const u8)->bool => isSignature(head)

    mtd impl load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
        => try parse(bytes, baseDirectory, options)
}
