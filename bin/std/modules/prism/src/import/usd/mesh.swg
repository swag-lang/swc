#global namespace Usd

using Core, Core.Math

private const CancellationFace = 16384_u64

// Levels of subdivision, 16 quads for each one of the control mesh. This is what `usdview` shows at
// its high complexity: a cube already draws as a round shape, and since the points are brought to
// the limit surface itself, more levels change its outline by less than a hundredth of a face.
private const MaxLevelCount = 2_u32

// Triangles that subdivision can give one mesh, all the meshes of a stage, and points it can give
// the morph targets of one mesh. A control mesh too dense for them takes fewer levels, or none: it
// is then close to its surface already.
private const MaxRefinedTriangles = 1_000_000_u64
private const MaxStageTriangles   = 4_000_000_u64
private const MaxRefinedTargets   = 8_000_000_u64

// The faces of a mesh, with every index checked against the points.
struct Topology
{
    points:       Array!{Vector3}
    faceStarts:   Array!{u32}      // First corner of each face, then the number of corners.
    corners:      Array!{u32}      // Point of each face corner.
    isHole:       Array!{bool}     // Whether each face is left open.
    isLeftHanded: bool             // Whether faces turn clockwise seen from the front.
}

impl Topology
{
    mtd const faceCount()->u64 => .isHole.count
    mtd const domain()->PrimvarDomain => {.faceCount(), .points.count, .corners.count, .points.count}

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

    // Returns the unit normal that `normals` gives corner `corner`, of face `face` at point `point`:
    // the one of the face when it is null.
    mtd const normalAt(normals: *const Primvar, face, point, corner: u64)->Vector3
    {
        let numbers = normals.at(face, point, corner)
        let normal  = Vector3{numbers[0], numbers[1], numbers[2]}.normalizedOrZero()
        return normal.isZero() ? .areaVector(face).normalizedOrZero() : normal
    }

    // Returns the normal of each face.
    mtd const faceNormals()->Primvar
    {
        var result: #returntype
        result.width = 3
        result.reach = .Uniform
        for face in .faceCount()
        {
            let normal = .areaVector(face).normalizedOrZero()
            result.values.add([normal.x, normal.y, normal.z])
        }

        return result
    }

    // Reports whether every face lies in a plane, to a thousandth of its size.
    mtd const isFlat()->bool
    {
        for face in .faceCount() where .cornersOf(face).count > 3 and not .isHole[face]
        {
            let area   = .areaVector(face)
            let normal = area.normalizedOrZero()
            let origin = .points[.cornersOf(face)[0]]
            for point in .cornersOf(face)
            {
                let height = (.points[point] - origin).dot(normal)
                if height * height > area.length() * 1e-6
                {
                    return false
                }
            }
        }

        return true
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

// A corner of a face, by its position in the topology.
private struct VertexCorner
{
    face:   u32
    corner: u32
}

// Gathers the vertices of a primitive: corners at the same point with equal attributes share one.
private struct VertexWelder
{
    points:  Array!{u32}     // Point of each vertex.
    corners: Array!{VertexCorner}     // First corner found at each vertex.
    rows:    Array!{f32}     // `stride` attribute numbers per vertex.
    stride:  u64
    slots:   Array!{u32}     // Hash table of the vertices, one more than their index, or zero.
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

    // Returns the vertex at `point` with the attributes `row`, one made for `corner` when none has
    // them.
    mtd vertexOf(point: u32, corner: VertexCorner, row: [..] const f32)->u32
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
            if .points[vertex] == point and Slice.equals(.rows.toSlice()[start until start + .stride], row)
            {
                return vertex
            }

            slot = (slot + 1) & mask
        }

        let vertex = cast(u32, .points.count)
        .points.add(point)
        .corners.add(corner)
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
            let normal = topology.normalAt(ref .normals, face, point, corner)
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

// A mesh as it is drawn: its own faces, or those of its limit surface.
private struct MeshDrawing
{
    control:    Topology
    refined:    RefinedMesh
    isRefined:  bool
    influences: PointInfluences
    normals:    Primvar     // Absent for a faceted mesh.
    targets:    Array!{PointTarget}
}

private impl MeshDrawing
{
    // Returns the faces to draw.
    mtd const topology()->*const Topology => .isRefined ? ref .refined.topology : ref .control

    // Reads the primvar `name` of the mesh being built, over the faces to draw.
    mtd const primvar(builder: *const SceneBuilder, name: string, minWidth: u64)->Primvar fail
    {
        let result = builder.primvar(name, minWidth, .control.domain())
        return .isRefined ? try .refined.refined(result) : result
    }

    // Gives `primitive`, whose vertices are those of `welder`, its joints and its targets.
    mtd const deform(builder: *const SceneBuilder, prim: u32, welder: *const VertexWelder, primitive: *Primitive) fail
    {
        let points = welder.points.toSlice()
        if .influences.isPresent()
        {
            try .influences.deal(builder, prim, primitive, points)
        }

        for ref target in .targets
        {
            var result: MorphTarget
            if not target.positions.isEmpty()
            {
                for point in points
                {
                    result.positions.add(target.positions[point])
                }
            }

            if target.normals.isPresent()
            {
                for corner, vertex in welder.corners
                {
                    let normal = .topology().normalAt(ref target.normals, corner.face, points[vertex], corner.corner)
                    result.normals.add(normal - primitive.normals[vertex])
                }
            }
            else if not target.normalOffsets.isEmpty()
            {
                for point in points
                {
                    result.normals.add(target.normalOffsets[point])
                }
            }

            primitive.targets.add(#move result)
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
    //
    // `clip` receives the weights of the targets of a mesh whose points are animated.
    mtd readMesh(prim: u32, clip: *AnimationSampler)->Array!{Primitive} fail
    {
        var result:  #returntype
        let builder = .builder
        let element = ref builder.stage.prims[prim]
        var drawing: MeshDrawing
        drawing.control = try readTopology(element, builder.stage.pathOf(prim), builder.timeStart)
        let control = ref drawing.control
        if control.corners.isEmpty()
        {
            return result
        }

        // A mesh has the targets of its blend shapes, or those of its animated points.
        let pointCount = control.points.count
        let shapes     = try readBlendShapes(builder, prim, pointCount)
        var frames: PointFrames
        if shapes.isEmpty()
        {
            frames = try readFrames(builder, prim, control.points.toSlice())
        }

        let scheme     = element.tokenAt("subdivisionScheme", builder.timeStart, "catmullClark")
        let levelCount = .levelCount(control, scheme, shapes.count + frames.codes.count)
        if levelCount
        {
            let triangleRule = element.tokenAt("triangleSubdivisionRule", builder.timeStart, "catmullClark")
            let rules        = SubdivisionRules{isTriangular: scheme == "loop",
                                                isLinear: scheme == "bilinear",
                                                smoothsTriangles: triangleRule == "smooth"}
            drawing.refined   = try RefinedMesh.create(element, control, rules, levelCount, builder.timeStart)
            drawing.isRefined = true
        }

        drawing.influences = try readInfluences(builder, prim, pointCount)
        if levelCount and drawing.influences.isPresent()
        {
            drawing.influences = drawing.refined.surface.mixed(ref drawing.influences)
        }

        let isAnimated = not frames.codes.isEmpty()
        drawing.normals = try .normalsAt(prim, ref drawing, scheme, isAnimated, builder.timeStart)
        try .addTargets(prim, ref drawing, scheme, shapes.toSlice(), ref frames)
        deref clip = #move frames.clip

        let groups = try .faceGroups(prim, control)
        for group in groups where not group.faces.isEmpty()
        {
            var primitive = try .readGroup(prim, ref drawing, group)
            if not primitive.indices.isEmpty()
            {
                result.add(#move primitive)
            }
        }

        return result
    }

    // Returns the levels of subdivision that the mesh `prim` takes: none for a polygonal one, and
    // fewer than `MaxLevelCount` where the limits call for it.
    private mtd levelCount(control: *const Topology, scheme: string, targetCount: u64)->u32
    {
        let builder = .builder
        switch scheme
        {
        case "catmullClark":
            break

        case "bilinear":

            // Flat faces are drawn as they are.
            if control.isFlat()
            {
                return 0
            }

        case "loop":
            for face in control.faceCount() where control.cornersOf(face).count != 3
            {
                builder.ignore("UsdGeomMesh loop subdivision of polygons")
                return 0
            }

        default:
            return 0
        }

        // The corners of every subdivided mesh of the stage, once each.
        if not .stageCorners
        {
            for ref element in builder.stage.prims where element.typeName == "Mesh"
            {
                let indices = element.property("faceVertexIndices")?.valueAt(builder.timeStart)
                if indices != null and element.tokenAt("subdivisionScheme", builder.timeStart, "") != "none"
                {
                    .stageCorners += indices.count()
                }
            }
        }

        // The first level gives two triangles per corner, and each other one four times as many.
        // Texture seams can give a vertex to each of their corners.
        var spread = 1_u64 << ((MaxLevelCount - 1) * 2)
        for level in MaxLevelCount
        {
            let quads = control.corners.count * spread
            if quads * 2 <= MaxRefinedTriangles and
               .stageCorners * spread * 2 <= MaxStageTriangles and
               quads * targetCount <= MaxRefinedTargets and
               builder.vertexCount + quads * 4 <= builder.options.maxVertices and
               builder.indexCount + quads * 6 <= builder.options.maxIndices
            {
                return MaxLevelCount - level
            }

            spread /= 4
        }

        return 0
    }

    // Returns the normals of `drawing` at time code `code`, its control points being those of then.
    // An animated mesh needs some even when it is faceted.
    //
    // `primvars:normals` wins over the older `normals`, and a smooth surface over both.
    private mtd const normalsAt(prim: u32, drawing: *const MeshDrawing, scheme: string, isAnimated: bool, code: f64)->Primvar fail
    {
        let builder  = .builder
        let control  = ref drawing.control
        let isSmooth = scheme == "catmullClark" or scheme == "loop"
        if drawing.isRefined and isSmooth
        {
            return drawing.refined.normalsOf(control.points.toSlice())
        }

        var result = builder.primvarAt("normals", 3, control.domain(), code)
        if let attribute = builder.stage.prims[prim].property("normals") where not result.isPresent()
        {
            result = Primvar.read(attribute, null, 3, .Vertex, control.domain(), code)
        }

        if result.isPresent()
        {
            return drawing.isRefined ? try drawing.refined.refined(result) : result
        }

        if isSmooth
        {
            return control.smoothNormals()
        }

        if not isAnimated
        {
            return result
        }

        let normals = drawing.topology().faceNormals()
        return normals
    }

    // Brings the blend shapes `shapes`, or the frames `frames`, to the points that `drawing` draws.
    private mtd addTargets(prim: u32, drawing: *MeshDrawing, scheme: string, shapes: [..] const MorphTarget, frames: *const PointFrames) fail
    {
        let isSmooth = scheme == "catmullClark" or scheme == "loop"
        let points   = drawing.control.points
        defer drawing.control.points = points

        // Moves the control points by `offsets`.
        func move(drawing: *MeshDrawing, points, offsets: [..] const Vector3)
        {
            for ref point, index in drawing.control.points
            {
                deref point = points[index] + offsets[index]
            }
        }

        for ref shape in shapes
        {
            try checkImportCancellation("USD")
            var target: PointTarget
            if not drawing.isRefined
            {
                target.positions     = shape.positions
                target.normalOffsets = shape.normals
            }
            else if not shape.positions.isEmpty()
            {
                target.positions = drawing.refined.surface.evaluateVectors(shape.positions.toSlice())
                if isSmooth
                {
                    move(drawing, points.toSlice(), shape.positions.toSlice())
                    target.normals = drawing.refined.normalsOf(drawing.control.points.toSlice())
                }
            }

            drawing.targets.add(#move target)
        }

        for ref offsets, index in frames.offsets
        {
            try checkImportCancellation("USD")
            move(drawing, points.toSlice(), offsets.toSlice())
            var target: PointTarget
            target.normals   = try .normalsAt(prim, drawing, scheme, true, frames.codes[index])
            target.positions = drawing.isRefined ? drawing.refined.surface.evaluateVectors(offsets.toSlice()) : deref offsets
            drawing.targets.add(#move target)
        }
    }

    // Distributes the faces of the mesh `prim`, holes excepted, over its material subsets. A face
    // that two subsets claim stays in the first one.
    private mtd faceGroups(prim: u32, topology: *const Topology)->Array!{FaceGroup} fail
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
    private mtd readGroup(prim: u32, drawing: *const MeshDrawing, group: FaceGroup)->Primitive fail
    {
        var result:     #returntype
        let builder  = .builder
        let topology = drawing.topology()
        var attributes: VertexAttributes
        attributes.normals = drawing.normals
        for name in .texCoordNames(prim, group.bound)
        {
            attributes.texCoords.add(try drawing.primvar(builder, name.toString(), 2))
        }

        if group.bound.material == NoMaterial or group.bound.readsDisplayColor
        {
            attributes.colors    = try drawing.primvar(builder, "displayColor", 3)
            attributes.opacities = try drawing.primvar(builder, "displayOpacity", 1)
        }

        // List the faces to draw, those of the surface when it is refined.
        var faces: Array!{u32}
        for face in group.faces
        {
            if not drawing.isRefined
            {
                faces.add(face)
                continue
            }

            for refined in drawing.refined.firstFaces[face] until drawing.refined.firstFaces[face + 1] where not topology.isHole[refined]
            {
                faces.add(refined)
            }
        }

        var cornerCount = 0_u64
        for face in faces
        {
            cornerCount += topology.cornersOf(face).count
        }

        var welder = VertexWelder.create(attributes.stride(), cornerCount)
        var row:          Array!{f32}
        var facePoints:   Array!{Vector3}
        var faceVertices: Array!{u32}
        for face, index in faces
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
                let corner = topology.faceStarts[face] + cast(u32, side)
                attributes.read(topology, face, point, corner, ref row)
                faceVertices.add(welder.vertexOf(point, {face, corner}, row.toSlice()))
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
        try drawing.deform(builder, prim, ref welder, ref result)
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
