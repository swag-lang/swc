#global namespace Usd

using Core, Core.Math

// Faces cut into triangles by one task, and corners that make one more range of points worth a task.
private const BlockFaces   = 4096_u64
private const RangeCorners = 32768_u64

// Levels of subdivision, 16 quads for each one of the control mesh. This is what `usdview` shows at
// its high complexity: a cube already draws as a round shape, and since the points are brought to
// the limit surface itself, more levels change its outline by less than a hundredth of a face.
private const MaxLevelCount = 2_u32

// Triangles that subdivision can give one mesh, all the meshes of a stage, and points it can give
// the morph targets of one mesh. A control mesh too dense for them takes fewer levels, or none: it
// is then close to its surface already.
private const MinRefinedTriangles = 1_000_000_u64
private func maxRefinedTriangles()->u64 => hostLimit(MinRefinedTriangles, 1024)

private const MinStageTriangles = 4_000_000_u64
private func maxStageTriangles()->u64 => hostLimit(MinStageTriangles, 512)

private const MinRefinedTargets = 8_000_000_u64
private func maxRefinedTargets()->u64 => hostLimit(MinRefinedTargets, 64)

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
        // The area vectors come first. The tasks then share the points, and each one adds in the order
        // of the faces, so that the rounding is the same whatever their number.
        var areas: Array!{Vector3}
        areas.reserve(.faceCount())
        areas.count = .faceCount()
        let self = me
        parallel for |ref areas, self| face in self.faceCount()
        {
            areas[face] = self.areaVector(face)
        }

        var sums: Array!{Vector3}
        sums.resize(.points.count)
        let taskCount = .corners.count < RangeCorners * 2 ? 1_u64 :
                        Math.min(.corners.count / RangeCorners, cast(u64, Swag.workerCount()) + 1)
        let taskPoints = .points.count / taskCount + 1
        parallel for |ref areas, ref sums, self, taskPoints| task in taskCount
        {
            let first = task * taskPoints
            for face in self.faceCount() where not self.isHole[face]
            {
                for point in self.cornersOf(face) where point - #wrap first < taskPoints
                {
                    sums[point] += areas[face]
                }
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
//
// Equal corners are at one point, so several welders can share the work, each with its own points.
private struct VertexWelder
{
    points:     Array!{u32}     // Point of each vertex.
    corners:    Array!{VertexCorner}     // First corner found at each vertex.
    firstSlots: Array!{u32}     // Drawn corner that made each vertex, ascending.
    rows:       Array!{f32}     // `stride` attribute numbers per vertex.
    stride:     u64
    slots:      Array!{u32}     // Hash table of the vertices, one more than their index, or zero.
}

private impl VertexWelder
{
    func create(stride: u64)->VertexWelder
    {
        var result: #returntype
        result.stride = stride
        result.slots.resize(16)
        return result
    }

    #[Swag.Inline]
    func hashOf(point: u32, row: [..] const f32)->u64
    {
        var hash = cast(u64, point) * #wrap 0x9E37_79B9_7F4A_7C15
        for number in row
        {
            hash = (hash ^ (hash >> 29) ^ cast #bit(u32, number)) * #wrap 0xBF58_476D_1CE4_E5B9
        }

        return hash ^ (hash >> 32)
    }

    // Returns the attributes of `vertex`, none when the stride is zero.
    #[Swag.Inline]
    mtd const rowOf(vertex: u64)->[..] const f32
    {
        let start = vertex * .stride
        return .rows.toSlice()[start until start + .stride]
    }

    // Doubles the hash table.
    mtd grow()
    {
        var slots: Array!{u32}
        slots.resize(.slots.count * 2)
        let mask = slots.count - 1
        for point, vertex in .points
        {
            var slot = hashOf(point, .rowOf(vertex)) & mask
            while slots[slot]
            {
                slot = (slot + 1) & mask
            }

            slots[slot] = cast(u32, vertex + 1)
        }

        .slots = #move slots
    }

    // Returns the vertex at `point` with the attributes `row`, one made for `corner`, the drawn
    // corner `drawn`, when none has them.
    mtd vertexOf(point: u32, corner: VertexCorner, drawn: u32, row: [..] const f32)->u32
    {
        #[Swag.Inline]
        func isSame(first, second: [..] const f32)->bool
        {
            for index in first.count where cast #bit(u32, first[index]) != cast #bit(u32, second[index])
            {
                return false
            }

            return true
        }

        if .points.count * 2 >= .slots.count
        {
            .grow()
        }

        let mask = .slots.count - 1
        var slot = hashOf(point, row) & mask
        while .slots[slot]
        {
            let vertex = .slots[slot] - 1
            if .points[vertex] == point and isSame(.rowOf(vertex), row)
            {
                return vertex
            }

            slot = (slot + 1) & mask
        }

        .points.add(point)
        .corners.add(corner)
        .firstSlots.add(drawn)
        .rows.add(row)
        .slots[slot] = cast(u32, .points.count)
        return cast(u32, .points.count - 1)
    }
}

// A set of drawn corners, which numbers its members in ascending order.
private struct CornerRanks
{
    words:  Array!{u64}     // One bit for each corner.
    before: Array!{u32}     // Members before each word.
}

private impl CornerRanks
{
    // Returns the set of the corners that made the vertices of `welders`.
    func create(welders: [..] const VertexWelder, cornerCount: u64)->CornerRanks
    {
        var result: #returntype
        result.words.resize((cornerCount + 63) / 64)
        for ref welder in welders
        {
            for corner in welder.firstSlots
            {
                result.words[corner / 64] |= 1_u64 << (corner % 64)
            }
        }

        var total = 0_u32
        result.before.reserve(result.words.count)
        for word in result.words
        {
            result.before.add(total)
            total += cast(u32, Swag.countOnes(word))
        }

        return result
    }

    // Returns the number of members before the member `corner`.
    #[Swag.Inline]
    mtd const rankOf(corner: u32)->u32
    {
        let below = .words[corner / 64] & ((1_u64 << (corner % 64)) - 1)
        return .before[corner / 64] + cast(u32, Swag.countOnes(below))
    }
}

// The faces of a primitive. Their corners are numbered one face after the other.
private struct DrawnFaces
{
    topology:   *const Topology
    faces:      [..] const u32
    firstSlots: Array!{u32}      // Number of the first corner of each face.
    isDrawn:    Array!{bool}     // Whether each face has triangles.
}

// Faces that one task cuts into triangles.
private struct FaceBlock
{
    corners: Array!{u32}     // Three drawn corners per triangle.
    start:   u64             // Index of the first one in the primitive.
    issue:   PolygonIssue    // First face of the block cut approximately.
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

    // Fills `row`, of `stride` numbers, with the attributes of corner `corner`, of face `face` at point
    // `point`.
    mtd const read(topology: *const Topology, face, point, corner: u64, row: [..] f32)
    {
        var column = 0_u64
        if .normals.isPresent()
        {
            let normal = topology.normalAt(ref .normals, face, point, corner)
            row[0] = normal.x
            row[1] = normal.y
            row[2] = normal.z
            column = 3
        }

        // The origin of an image is its top left corner for Prism, its bottom one for USD.
        for ref set in .texCoords where set.isPresent()
        {
            let numbers = set.at(face, point, corner)
            row[column]     = numbers[0]
            row[column + 1] = 1 - numbers[1]
            column          += 2
        }

        if .hasColors()
        {
            for channel in 3_u64
            {
                row[column + channel] = .colors.isPresent() ? .colors.at(face, point, corner)[channel] : 1
            }

            row[column + 3] = .opacities.isPresent() ? .opacities.at(face, point, corner)[0] : 1
        }
    }

    // Gives `primitive` arrays for the attributes of `vertexCount` vertices, to be filled by `store`.
    mtd const allocate(vertexCount: u64, primitive: *Primitive)
    {
        if .normals.isPresent()
        {
            primitive.normals.reserve(vertexCount)
            primitive.normals.count = vertexCount
        }

        for set in .texCoords
        {
            var coordinates: Array!{Vector2}
            if set.isPresent()
            {
                coordinates.reserve(vertexCount)
                coordinates.count = vertexCount
            }

            primitive.texCoordSets.add(#move coordinates)
        }

        if .hasColors()
        {
            primitive.colors.reserve(vertexCount)
            primitive.colors.count = vertexCount
        }
    }

    // Splits `row` into the attributes of vertex `vertex` of `primitive`.
    mtd const store(row: [..] const f32, vertex: u64, primitive: *Primitive)
    {
        var column = 0_u64
        if .normals.isPresent()
        {
            primitive.normals[vertex] = {row[0], row[1], row[2]}
            column = 3
        }

        for set, index in .texCoords where set.isPresent()
        {
            primitive.texCoordSets[index][vertex] = {row[column], row[column + 1]}
            column += 2
        }

        if .hasColors()
        {
            primitive.colors[vertex] = {row[column], row[column + 1], row[column + 2], row[column + 3]}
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
    mtd const primvar(builder: *SceneBuilder, name: string, minWidth: u64)->Primvar fail
    {
        let result = builder.primvar(name, minWidth, .control.domain())
        return .isRefined ? try .refined.refined(result) : result
    }

    // Gives `primitive` its joints and its targets. `points` and `corners` hold the point and the
    // first corner of each vertex.
    mtd const deform(builder: *const SceneBuilder, prim: u32, points: [..] const u32, corners: [..] const VertexCorner, primitive: *Primitive) fail
    {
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
                for corner, vertex in corners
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

// Builds the faces that a tetrahedral mesh shows: the ones it lists, else those that only one
// tetrahedron has, turned away from the point it has across.
private func readSurfaceFaces(prim: *const Prim, path: string, code: f64)->Topology fail
{
    // The corners of the face across each corner of a tetrahedron.
    const Across: [4, 3] u8 = [[1, 2, 3], [0, 3, 2], [0, 1, 3], [0, 2, 1]]

    // Returns the point indices of the attribute `name`, `width` in each element.
    func indicesOf(prim: *const Prim, name: string, width: u64, pointCount: u64, path: string, code: f64)->Array!{u32} fail
    {
        var result: #returntype
        let value = prim.property(name)?.valueAt(code)
        if value == null or elementLayout(value.type).count != width
        {
            return result
        }

        for index in value.count() * width
        {
            let number = value.number(index)
            if number < 0 or number >= cast(f64, pointCount)
            {
                fail invalidError("USD mesh % has a vertex index % at corner % beyond its % points", path, number, index, pointCount)
            }

            result.add(cast(u32, number))
        }

        return result
    }

    var result: #returntype
    result.points       = try pointsOf(prim, path, code)
    result.isLeftHanded = prim.tokenAt("orientation", code, "rightHanded") == "leftHanded"
    if result.points.isEmpty()
    {
        return result
    }

    result.corners = try indicesOf(prim, "surfaceFaceVertexIndices", 3, result.points.count, path, code)
    if result.corners.isEmpty()
    {
        let tets = try indicesOf(prim, "tetVertexIndices", 4, result.points.count, path, code)

        // Two tetrahedra side by side have the three points of a face in common, in any order: list the
        // faces with their points sorted, to find those alone.
        struct SolidFace
        {
            points: [3] u32
            side:   u32     // Corner across the face, among those of every tetrahedron.
        }

        func compare(a, b: SolidFace)->s32
        {
            for axis in 3 where a.points[axis] != b.points[axis]
            {
                return a.points[axis] < b.points[axis] ? -1 : 1
            }

            return 0
        }

        var faces: Array!{SolidFace}
        faces.reserve(tets.count)
        for index in tets.count
        {
            let tet  = tets[index / 4 * 4 until index / 4 * 4 + 4]
            let a    = tet[Across[index % 4, 0]]
            let b    = tet[Across[index % 4, 1]]
            let c    = tet[Across[index % 4, 2]]
            let low  = Math.min(a, Math.min(b, c))
            let high = Math.max(a, Math.max(b, c))
            faces.add({[low, a ^ b ^ c ^ low ^ high, high], cast(u32, index)})
        }

        faces.sort(func(a, b: SolidFace)->s32 => compare(a, b))
        var shown: Array!{u32}
        for ref face, index in faces
        {
            if (index == 0 or compare(faces[index - 1], deref face) != 0) and
               (index + 1 == faces.count or compare(faces[index + 1], deref face) != 0)
            {
                shown.add(face.side)
            }
        }

        // Keep the order of the file.
        Slice.sort(shown.toSlice())
        for side in shown
        {
            let first  = side / 4 * 4
            let a      = tets[first + Across[side % 4, 0]]
            let b      = tets[first + Across[side % 4, 1]]
            let c      = tets[first + Across[side % 4, 2]]
            let origin = result.points[a]
            let normal = (result.points[b] - origin).cross(result.points[c] - origin)
            let isOut  = normal.dot(origin - result.points[tets[side]]) >= 0
            let isKept = isOut != result.isLeftHanded
            result.corners.add([a, isKept ? b : c, isKept ? c : b])
        }
    }

    for corner in result.corners.count / 3 + 1
    {
        result.faceStarts.add(cast(u32, corner * 3))
    }

    result.isHole.resize(result.corners.count / 3)
    return result
}

private func readTopology(prim: *const Prim, path: string, code: f64)->Topology fail
{
    var result: #returntype
    result.points       = try pointsOf(prim, path, code)
    result.isLeftHanded = prim.tokenAt("orientation", code, "rightHanded") == "leftHanded"
    if result.points.isEmpty()
    {
        return result
    }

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

// Reports whether `prim` has `points` of a type its schema does not allow, which draw nothing.
private func hasMistypedPoints(prim: *const Prim, code: f64)->bool
{
    let value = prim.property("points")?.valueAt(code)
    return value != null and value.isValid() and not isPointArray(value)
}

private func isPointArray(value: *const Value)->bool => value.isArray and elementLayout(value.type).count == 3

// Returns the `points` of a point-based prim, empty when it has none.
func pointsOf(prim: *const Prim, path: string, code: f64)->Array!{Vector3} fail
{
    var result: #returntype
    let property = prim.property("points")
    let value    = property?.valueAt(code)
    if value == null or not isPointArray(value)
    {
        return result
    }

    let numbers = property!.floatsAt(code)
    result.add(Swag.makeSlice(cast([*] const Vector3, numbers.storage()), numbers.count / 3))
    for ref point, index in result
    {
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
        let path    = builder.stage.pathOf(prim)
        let isSolid = element.typeName == "TetMesh"
        drawing.control = isSolid ? try readSurfaceFaces(element, path, builder.timeStart) :
                          try readTopology(element, path, builder.timeStart)
        let control = ref drawing.control
        if control.corners.isEmpty()
        {
            if hasMistypedPoints(element, builder.timeStart)
            {
                builder.ignore("UsdGeomPointBased.points that are not an array of 3D vectors")
            }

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
        else
        {
            reportAnimatedPoints(builder, prim)
        }

        let scheme     = isSolid ? "none" : element.tokenAt("subdivisionScheme", builder.timeStart, "catmullClark")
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
            if quads * 2 <= maxRefinedTriangles() and
               .stageCorners * spread * 2 <= maxStageTriangles() and
               quads * targetCount <= maxRefinedTargets() and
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
            if not isAnimated
            {
                for property in builder.pointInputs(prim, "normals") where property.varies()
                {
                    builder.ignore(Format.toString("UsdGeom%.%.timeSamples", builder.stage.prims[prim].typeName, property.name))
                }
            }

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

        try .weldFaces(prim, drawing, ref attributes, faces.toSlice(), ref result)
        try .finishPrimitive(prim, group.bound, ref result)
        return result
    }

    // Fills `primitive` with the triangles of `faces` and their vertices, in the order of the corners
    // that need them. The work is cut in tasks, whose number changes nothing of the result.
    private mtd weldFaces(prim: u32, drawing: *const MeshDrawing, attributes: *const VertexAttributes, faces: [..] const u32, primitive: *Primitive) fail
    {
        let topology = drawing.topology()
        if faces.count <= BlockFaces and topology.corners.count < RangeCorners * 2
        {
            try .weldFewFaces(prim, drawing, attributes, faces, primitive)
            return
        }

        // Number the corners to draw.
        var cornerCount = 0_u64
        var drawn       = DrawnFaces{topology: topology, faces: faces}
        drawn.isDrawn.resize(faces.count)
        drawn.firstSlots.reserve(faces.count)
        for face in faces
        {
            drawn.firstSlots.add(cast(u32, cornerCount))
            cornerCount += topology.cornersOf(face).count
        }

        // Cut the faces into triangles.
        var blocks: Array!{FaceBlock}
        blocks.resize((faces.count + BlockFaces - 1) / BlockFaces)
        if blocks.count == 1
        {
            cutFaces(ref .cutter, ref drawn, 0, ref blocks[0])
        }
        else
        {
            parallel for |ref blocks, ref drawn| index in blocks.count
            {
                if not Swag.isCancelled()
                {
                    var cutter: PolygonCutter
                    cutFaces(ref cutter, ref drawn, index * BlockFaces, ref blocks[index])
                }
            }

            try checkImportCancellation("USD")
        }

        var issue: PolygonIssue
        for ref block in blocks
        {
            issue.add(block.issue.face, block.issue.reason)
        }

        try .reportIssue(prim, drawing, issue)
        var indexCount = 0_u64
        for ref block in blocks
        {
            block.start = indexCount
            indexCount  += block.corners.count
        }

        try .checkBudget(prim, 0, indexCount)

        // Find the vertex of each corner, a range of points at a time.
        let rangeCount = cornerCount < RangeCorners * 2 ? 1_u64 :
                         Math.min(cornerCount / RangeCorners, cast(u64, Swag.workerCount()) + 1)
        let rangePoints = topology.points.count / rangeCount + 1
        var welders: Array!{VertexWelder}
        welders.resize(rangeCount)
        var vertices: Array!{u32}
        vertices.resize(cornerCount)
        parallel for |ref welders, ref vertices, ref drawn, attributes, rangePoints| range in rangeCount
        {
            let welder = ref welders[range]
            deref welder = VertexWelder.create(attributes.stride())
            var row: Array!{f32}
            row.resize(welder.stride)
            let topology   = drawn.topology
            let firstPoint = range * rangePoints
            for face, index in drawn.faces where drawn.isDrawn[index]
            {
                if index % BlockFaces == BlockFaces - 1 and Swag.isCancelled()
                {
                    break
                }

                for point, side in topology.cornersOf(face) where point - #wrap firstPoint < rangePoints
                {
                    let corner = topology.faceStarts[face] + cast(u32, side)
                    let slot   = drawn.firstSlots[index] + cast(u32, side)
                    attributes.read(topology, face, point, corner, row.toSlice())
                    let vertex = welder.vertexOf(point, {face, corner}, slot, row.toSlice())
                    vertices[slot] = welder.firstSlots[vertex]
                }
            }
        }

        try checkImportCancellation("USD")
        var vertexCount = 0_u64
        for ref welder in welders
        {
            vertexCount += welder.points.count
        }

        try .checkBudget(prim, vertexCount, indexCount)

        // Number the vertices in the order of the corners that made them.
        var ranks = CornerRanks.create(welders.toSlice(), cornerCount)
        primitive.indices.reserve(indexCount)
        primitive.indices.count = indexCount
        parallel for |ref blocks, ref vertices, ref ranks, primitive| index in blocks.count
        {
            let block = ref blocks[index]
            for slot, position in block.corners
            {
                primitive.indices[block.start + position] = ranks.rankOf(vertices[slot])
            }
        }

        var points:  Array!{u32}
        var corners: Array!{VertexCorner}
        points.resize(vertexCount)
        corners.resize(vertexCount)
        primitive.positions.reserve(vertexCount)
        primitive.positions.count = vertexCount
        attributes.allocate(vertexCount, primitive)
        parallel for |ref welders, ref ranks, ref points, ref corners, topology, attributes, primitive| range in rangeCount
        {
            let welder = ref welders[range]
            for point, index in welder.points
            {
                let vertex = ranks.rankOf(welder.firstSlots[index])
                points[vertex]  = point
                corners[vertex] = welder.corners[index]
                primitive.positions[vertex] = topology.points[point]
                attributes.store(welder.rowOf(index), vertex, primitive)
            }
        }

        // Tangents split vertices, so the joints and the targets that name points come first.
        try drawing.deform(.builder, prim, points.toSlice(), corners.toSlice(), primitive)
    }

    // Does what `weldFaces` does for a mesh too small to share, without the numbering that takes.
    private mtd weldFewFaces(prim: u32, drawing: *const MeshDrawing, attributes: *const VertexAttributes, faces: [..] const u32, primitive: *Primitive) fail
    {
        let topology = drawing.topology()
        var welder   = VertexWelder.create(attributes.stride())
        var row:          Array!{f32}
        var facePoints:   Array!{Vector3}
        var faceVertices: Array!{u32}
        row.resize(welder.stride)
        var issue: PolygonIssue
        for face in faces
        {
            let points = topology.cornersOf(face)
            facePoints.clear()
            for point in points
            {
                facePoints.add(topology.points[point])
            }

            .cutter.cut(facePoints.toSlice())
            issue.add(face, .cutter.fallback)
            let triangles = ref .cutter.triangles
            if triangles.isEmpty()
            {
                continue
            }

            faceVertices.clear()
            for point, side in points
            {
                let corner = topology.faceStarts[face] + cast(u32, side)
                attributes.read(topology, face, point, corner, row.toSlice())
                faceVertices.add(welder.vertexOf(point, {face, corner}, corner, row.toSlice()))
            }

            for triangle in triangles.count / 3
            {
                let at = triangle * 3
                primitive.indices.add(faceVertices[triangles[at]])
                primitive.indices.add(faceVertices[triangles[at + (topology.isLeftHanded ? 2 : 1)]])
                primitive.indices.add(faceVertices[triangles[at + (topology.isLeftHanded ? 1 : 2)]])
            }
        }

        try .reportIssue(prim, drawing, issue)
        let vertexCount = welder.points.count
        try .checkBudget(prim, vertexCount, primitive.indices.count)
        primitive.positions.reserve(vertexCount)
        attributes.allocate(vertexCount, primitive)
        for point, vertex in welder.points
        {
            primitive.positions.add(topology.points[point])
            attributes.store(welder.rowOf(vertex), vertex, primitive)
        }

        // Tangents split vertices, so the joints and the targets that name points come first.
        try drawing.deform(.builder, prim, welder.points.toSlice(), welder.corners.toSlice(), primitive)
    }

    // Rejects or lists the mesh of `prim` when a face of it was cut approximately. A subdivided
    // surface is tessellated, not cut: its quads are not polygons of the source.
    private mtd reportIssue(prim: u32, drawing: *const MeshDrawing, issue: PolygonIssue) fail
    {
        if issue.reason == .None or drawing.isRefined
        {
            return
        }

        let builder = .builder
        let name    = builder.nameOf(prim)
        try issue.report(ref builder.scene, builder.options, "USD", name.toString())
    }

    // Cuts the block of faces that starts at `first` into triangles, and marks those that have some.
    private func cutFaces(cutter: *PolygonCutter, drawn: *DrawnFaces, first: u64, block: *FaceBlock)
    {
        let topology = drawn.topology
        var facePoints: Array!{Vector3}
        let end      = Math.min(first + BlockFaces, drawn.faces.count)
        block.corners.reserve((end - first) * 6)
        for index in first until end
        {
            facePoints.clear()
            for point in topology.cornersOf(drawn.faces[index])
            {
                facePoints.add(topology.points[point])
            }

            cutter.cut(facePoints.toSlice())
            block.issue.add(drawn.faces[index], cutter.fallback)
            let start     = drawn.firstSlots[index]
            let triangles = ref cutter.triangles
            drawn.isDrawn[index] = not triangles.isEmpty()
            for triangle in triangles.count / 3
            {
                let at = triangle * 3
                block.corners.add(start + triangles[at])
                block.corners.add(start + triangles[at + (topology.isLeftHanded ? 2 : 1)])
                block.corners.add(start + triangles[at + (topology.isLeftHanded ? 1 : 2)])
            }
        }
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
