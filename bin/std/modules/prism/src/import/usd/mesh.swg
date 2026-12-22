#global namespace Usd

using Core, Core.Math

private const CancellationFace = 16384_u64

// The faces of a mesh, with every index checked against the points.
private struct Topology
{
    points:       Array!{Vector3}
    faceStarts:   Array!{u32}      // First corner of each face, then the number of corners.
    corners:      Array!{u32}      // Point of each face corner.
    isHole:       Array!{bool}     // Whether each face is left open.
    isLeftHanded: bool             // Whether faces turn clockwise seen from the front.
}

private impl Topology
{
    mtd const faceCount()->u64 => .isHole.count
    mtd const domain()->PrimvarDomain => {.faceCount(), .points.count, .corners.count}

    mtd const cornersOf(face: u64)->[..] const u32
    {
        return .corners[cast(u64, .faceStarts[face]) until .faceStarts[face + 1]]
    }

    // Returns twice the area vector of `face`, toward the front of the mesh.
    mtd const areaVector(face: u64)->Vector3
    {
        let corners = .cornersOf(face)
        var result: Vector3
        for index in 2 until Math.max(corners.count, 2_u64)
        {
            let origin = .points[corners[0]]
            result += (.points[corners[index - 1]] - origin).cross(.points[corners[index]] - origin)
        }

        return .isLeftHanded ? result * -1 : result
    }

    // Returns one normal per point, averaged over the faces around it by their areas: the look of
    // the smooth surface that the mesh is the cage of.
    mtd const smoothNormals()->Primvar
    {
        var sums: Array!{Vector3}
        sums.resize(.points.count)
        for face in .faceCount() where not .isHole[face]
        {
            let area = .areaVector(face)
            for point in .cornersOf(face)
            {
                sums[point] += area
            }
        }

        var result: #returntype
        result.width = 3
        result.reach = .Vertex
        result.values.reserve(sums.count * 3)
        for sum in sums
        {
            result.values.add(sum.x)
            result.values.add(sum.y)
            result.values.add(sum.z)
        }

        return result
    }
}

// Gathers the vertices of a primitive: corners at the same point with equal attributes share one.
private struct VertexWelder
{
    points: Array!{u32}     // Point of each vertex.
    rows:   Array!{f32}     // `stride` attribute numbers per vertex.
    stride: u64
    slots:  Array!{u32}     // Hash table of the vertices, one more than their index, or zero.
}

private impl VertexWelder
{
    func create(stride, cornerCount: u64)->VertexWelder
    {
        var result: #returntype
        result.stride = stride
        var slots = 16_u64
        while slots < cornerCount * 2
        {
            slots *= 2
        }

        result.slots.resize(slots)
        return result
    }

    // Returns the vertex at `point` with the attributes `row`, a new one when none has them.
    mtd vertexOf(point: u32, row: [..] const f32)->u32
    {
        var hash = cast(u64, point) * #wrap 0x9E37_79B9_7F4A_7C15
        for number in row
        {
            hash = (hash ^ (hash >> 29) ^ cast #bit(u32, number)) * #wrap 0xBF58_476D_1CE4_E5B9
        }

        let mask = .slots.count - 1
        var slot = (hash ^ (hash >> 32)) & mask
        while .slots[slot]
        {
            let vertex = .slots[slot] - 1
            let start  = vertex * .stride
            if .points[vertex] == point and Slice.equals(.rows[start until start + .stride], row)
            {
                return vertex
            }

            slot = (slot + 1) & mask
        }

        let vertex = cast(u32, .points.count)
        .points.add(point)
        .rows.add(row)
        .slots[slot] = vertex + 1
        return vertex
    }
}

// The primvars that the vertices of a primitive carry. A vertex is a row of numbers: the normal, each
// set of texture coordinates, then the color and its opacity, without those the mesh lacks.
private struct VertexAttributes
{
    normals:   Primvar
    texCoords: Array!{Primvar}
    colors:    Primvar
    opacities: Primvar
}

private impl VertexAttributes
{
    mtd const hasColors()->bool => .colors.isPresent() or .opacities.isPresent()

    // Returns the length of a row.
    mtd const stride()->u64
    {
        var result = .normals.isPresent() ? 3_u64 : 0_u64
        for set in .texCoords where set.isPresent()
        {
            result += 2
        }

        return .hasColors() ? result + 4 : result
    }

    // Replaces `row` with the attributes of corner `corner`, of face `face` at point `point`.
    mtd const read(topology: *const Topology, face, point, corner: u64, row: *Array!{f32})
    {
        row.clear()
        if .normals.isPresent()
        {
            let numbers = .normals.at(face, point, corner)
            var normal  = Vector3{numbers[0], numbers[1], numbers[2]}.normalizedOrZero()
            if normal.isZero()
            {
                normal = topology.areaVector(face).normalizedOrZero()
            }

            row.add(normal.x)
            row.add(normal.y)
            row.add(normal.z)
        }

        // The origin of an image is its top left corner for Prism, its bottom one for USD.
        for set in .texCoords where set.isPresent()
        {
            let numbers = set.at(face, point, corner)
            row.add(numbers[0])
            row.add(1 - numbers[1])
        }

        if .hasColors()
        {
            for channel in 3
            {
                row.add(.colors.isPresent() ? .colors.at(face, point, corner)[channel] : 1)
            }

            row.add(.opacities.isPresent() ? .opacities.at(face, point, corner)[0] : 1)
        }
    }

    // Splits `rows` into the attribute arrays of `primitive`.
    mtd const store(rows: [..] const f32, vertexCount: u64, primitive: *Primitive)
    {
        let stride = .stride()
        var column = 0_u64
        if .normals.isPresent()
        {
            primitive.normals.reserve(vertexCount)
            for vertex in vertexCount
            {
                let at = vertex * stride
                primitive.normals.add({rows[at], rows[at + 1], rows[at + 2]})
            }

            column = 3
        }

        for set in .texCoords
        {
            var coordinates: Array!{Vector2}
            if set.isPresent()
            {
                coordinates.reserve(vertexCount)
                for vertex in vertexCount
                {
                    let at = vertex * stride + column
                    coordinates.add({rows[at], rows[at + 1]})
                }

                column += 2
            }

            primitive.texCoordSets.add(#move coordinates)
        }

        if .hasColors()
        {
            primitive.colors.reserve(vertexCount)
            for vertex in vertexCount
            {
                let at = vertex * stride + column
                primitive.colors.add({rows[at], rows[at + 1], rows[at + 2], rows[at + 3]})
            }
        }
    }
}

// The faces of a mesh that share a material.
private struct FaceGroup
{
    bound: BoundMaterial
    faces: Array!{u32}
}

private func readTopology(prim: *const Prim, path: string, code: f64)->Topology fail
{
    var result: #returntype
    result.points       = try pointsOf(prim, path, code)
    result.isLeftHanded = prim.tokenAt("orientation", code, "rightHanded") == "leftHanded"
    let countValue = prim.property("faceVertexCounts")?.valueAt(code)
    let indexValue = prim.property("faceVertexIndices")?.valueAt(code)
    if countValue == null or indexValue == null
    {
        return result
    }

    result.faceStarts.add(0)
    let indices = integersOf(indexValue)
    if indices.count > Swag.U32.Max
    {
        fail limitError("USD mesh % has more than % face corners", path, Swag.U32.Max)
    }

    var total = 0_u64
    for count, face in integersOf(countValue)
    {
        if count < 0 or cast(u64, count) > indices.count - total
        {
            fail invalidError("USD mesh % has a face % of % corners beyond its % vertex indices", path, face, count, indices.count)
        }

        total += cast(u64, count)
        result.faceStarts.add(cast(u32, total))
    }

    if total != indices.count
    {
        fail invalidError("USD mesh % has % vertex indices for % face corners", path, indices.count, total)
    }

    result.corners.reserve(indices.count)
    for index, corner in indices
    {
        if index < 0 or cast(u64, index) >= result.points.count
        {
            fail invalidError("USD mesh % has a vertex index % at corner % beyond its % points",
                              path,
                              index,
                              corner,
                              result.points.count)
        }

        result.corners.add(cast(u32, index))
    }

    result.isHole.resize(result.faceStarts.count - 1)
    if let holes = prim.property("holeIndices")?.valueAt(code)
    {
        for face in integersOf(holes) where face >= 0 and cast(u64, face) < result.isHole.count
        {
            result.isHole[cast(u64, face)] = true
        }
    }

    return result
}

// Returns the `points` of a point-based prim, empty when it has none.
func pointsOf(prim: *const Prim, path: string, code: f64)->Array!{Vector3} fail
{
    var result: #returntype
    let value = prim.property("points")?.valueAt(code)
    if value == null or elementLayout(value.type).count != 3
    {
        return result
    }

    let numbers = value.floats()
    result.resize(numbers.count / 3)
    for ref point, index in result
    {
        deref point = {numbers[index * 3], numbers[index * 3 + 1], numbers[index * 3 + 2]}
        if not point.isFinite()
        {
            fail invalidError("USD prim % has a point % that is not finite", path, index)
        }
    }

    return result
}

impl SceneReader
{
    // Reads the mesh `prim` into one primitive per material: one for each subset of the
    // `materialBind` family, and one for the faces that none of them holds.
    mtd readMesh(prim: u32)->Array!{Primitive} fail
    {
        var result: #returntype
        let builder  = .builder
        let element  = ref builder.stage.prims[prim]
        let topology = try readTopology(element, builder.stage.pathOf(prim), builder.timeStart)
        if topology.corners.isEmpty()
        {
            return result
        }

        // `primvars:normals` wins over the older `normals`. A subdivision surface without them is
        // smooth, where a polygonal mesh is faceted.
        var normals = builder.primvar("normals", 3, topology.domain())
        if let attribute = element.property("normals") where not normals.isPresent()
        {
            normals = Primvar.read(attribute, null, 3, .Vertex, topology.domain(), builder.timeStart)
        }

        let scheme = element.tokenAt("subdivisionScheme", builder.timeStart, "catmullClark")
        if not normals.isPresent() and (scheme == "catmullClark" or scheme == "loop")
        {
            normals = topology.smoothNormals()
        }

        let groups = try .faceGroups(prim, topology)
        for group in groups where not group.faces.isEmpty()
        {
            var primitive = try .readGroup(prim, topology, group, normals)
            if not primitive.indices.isEmpty()
            {
                result.add(#move primitive)
            }
        }

        return result
    }

    // Distributes the faces of the mesh `prim`, holes excepted, over its material subsets. A face
    // that two subsets claim stays in the first one.
    private mtd faceGroups(prim: u32, topology: Topology)->Array!{FaceGroup} fail
    {
        var result: #returntype
        let builder = .builder
        result.add(FaceGroup{})
        var isTaken = topology.isHole
        for child in builder.childrenOf(prim)
        {
            let subset = ref builder.stage.prims[child]
            if subset.typeName != "GeomSubset" or
               subset.tokenAt("familyName", builder.timeStart, "") != "materialBind" or
               subset.tokenAt("elementType", builder.timeStart, "face") != "face"
            {
                continue
            }

            let faces = subset.property("indices")?.valueAt(builder.timeStart)
            if faces == null
            {
                continue
            }

            var group: FaceGroup
            group.bound = try .materials.materialFor(child)
            for face in integersOf(faces)
            {
                if face < 0 or cast(u64, face) >= isTaken.count
                {
                    fail invalidError("USD subset % has a face % beyond the % faces of its mesh",
                                      builder.stage.pathOf(child),
                                      face,
                                      isTaken.count)
                }

                if not isTaken[cast(u64, face)]
                {
                    isTaken[cast(u64, face)] = true
                    group.faces.add(cast(u32, face))
                }
            }

            result.add(#move group)
        }

        for taken, face in isTaken where not taken
        {
            result[0].faces.add(cast(u32, face))
        }

        if not result[0].faces.isEmpty()
        {
            result[0].bound = try .materials.materialFor(prim)
        }

        return result
    }

    // Builds the primitive of the faces of `group`.
    private mtd readGroup(prim: u32, topology: Topology, group: FaceGroup, normals: Primvar)->Primitive fail
    {
        var result: #returntype
        let builder = .builder
        let domain  = topology.domain()
        with var attributes: VertexAttributes
        {
            .normals = normals
            for name in me.texCoordNames(prim, group.bound)
            {
                .texCoords.add(builder.primvar(name.toString(), 2, domain))
            }

            if group.bound.material == NoMaterial or group.bound.readsDisplayColor
            {
                .colors    = builder.primvar("displayColor", 3, domain)
                .opacities = builder.primvar("displayOpacity", 1, domain)
            }
        }

        var cornerCount = 0_u64
        for face in group.faces
        {
            cornerCount += topology.cornersOf(face).count
        }

        var welder = VertexWelder.create(attributes.stride(), cornerCount)
        var row:          Array!{f32}
        var facePoints:   Array!{Vector3}
        var faceVertices: Array!{u32}
        for face, index in group.faces
        {
            if index % CancellationFace == CancellationFace - 1
            {
                try checkImportCancellation("USD")
            }

            // Cut the face into triangles.
            let points = topology.cornersOf(face)
            facePoints.clear()
            for point in points
            {
                facePoints.add(topology.points[point])
            }

            .cutter.cut(facePoints.toSlice())
            let faceTriangles = ref .cutter.triangles
            if faceTriangles.isEmpty()
            {
                continue
            }

            // Find or add the vertex of each corner.
            faceVertices.clear()
            for point, side in points
            {
                attributes.read(ref topology, face, point, topology.faceStarts[face] + side, ref row)
                faceVertices.add(welder.vertexOf(point, row.toSlice()))
            }

            try .checkBudget(prim, welder.points.count, result.indices.count + faceTriangles.count)
            for triangle in faceTriangles.count / 3
            {
                let first = triangle * 3
                result.indices.add(faceVertices[faceTriangles[first]])
                result.indices.add(faceVertices[faceTriangles[first + (topology.isLeftHanded ? 2 : 1)]])
                result.indices.add(faceVertices[faceTriangles[first + (topology.isLeftHanded ? 1 : 2)]])
            }
        }

        result.positions.reserve(welder.points.count)
        for point in welder.points
        {
            result.positions.add(topology.points[point])
        }

        attributes.store(welder.rows.toSlice(), welder.points.count, ref result)

        // Tangents split vertices, so the joints and the targets that name points come first.
        if not .isPlacingInstances
        {
            try skinPrimitive(builder, prim, ref result, welder.points.toSlice())
        }

        try .finishPrimitive(prim, group.bound, ref result)
        return result
    }

    // Returns the primvars that hold the texture coordinates of a gprim: those its material reads,
    // else `st`, else the first one of a texture coordinate type.
    private mtd const texCoordNames(prim: u32, bound: BoundMaterial)->Array!{String}
    {
        const Namespace = "primvars:"
        if not bound.texCoordNames.isEmpty()
        {
            return bound.texCoordNames
        }

        var result: #returntype
        let element = ref .builder.stage.prims[prim]
        if element.property("primvars:st")
        {
            result.add("st")
            return result
        }

        for ref property in element.properties where property.typeName.startsWith("texCoord2")
        {
            if property.name.startsWith(Namespace)
            {
                result.add(property.name.toString()[Namespace.count to])
                break
            }
        }

        return result
    }
}
