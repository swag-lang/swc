#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// A mesh subdivided down to its limit surface, with what brings its primvars there.
struct RefinedMesh
{
    topology:   Topology     // The refined faces, over the points of the surface.
    surface:    Subdivision
    firstFaces: Array!{u32}     // First refined face of each control face, then the number of refined faces.

    private
    {
        cage:        HalfEdges       // The control faces of three corners or more, with their sharpness.
        cageCorners: Array!{u32}     // Corner of the prim that each corner of `cage` is.
        rules:       SubdivisionRules
        levelCount:  u32
        linearity:   String     // Value of `faceVaryingLinearInterpolation`.
    }
}

impl RefinedMesh
{
    // Subdivides the faces `control` of the mesh `prim` `levelCount` times.
    func create(prim: *const Prim, control: *const Topology, rules: SubdivisionRules, levelCount: u32, code: f64)->RefinedMesh fail
    {
        var result: #returntype
        result.rules      = rules
        result.levelCount = levelCount
        result.linearity  = prim.tokenAt("faceVaryingLinearInterpolation", code, "cornersPlus1")

        // Leave out the faces with nothing to refine.
        var starts: Array!{u32}
        var points: Array!{u32}
        starts.add(0)
        for face in control.faceCount()
        {
            let corners = control.cornersOf(face)
            if corners.count >= 3
            {
                for point, side in corners
                {
                    points.add(point)
                    result.cageCorners.add(control.faceStarts[face] + cast(u32, side))
                }

                starts.add(cast(u32, points.count))
            }
        }

        result.cage = HalfEdges.create(#move starts, #move points, control.points.count)
        result.readSharpness(prim, code)
        let boundary = prim.tokenAt("interpolateBoundary", code, "edgeAndCorner")
        if boundary == "edgeAndCorner"
        {
            for count, point in result.cage.cornerCounts where count == 1
            {
                result.cage.pointSharpness[point] = InfinitelySharp
            }
        }

        result.surface = try Subdivision.create(ref result.cage, rules, levelCount)
        result.linkFaces(control, boundary == "none")
        result.topology.points = result.surface.evaluateVectors(control.points.toSlice())
        return result
    }

    // Subdivides the faces of `cage`, which carries its sharpness, `levelCount` times: the meshes of
    // other formats. `linearity` is a value of `faceVaryingLinearInterpolation`.
    func createFromCage(cage: #move HalfEdges, rules: SubdivisionRules, levelCount: u32, linearity: string)->RefinedMesh fail
    {
        var result: #returntype
        result.rules      = rules
        result.levelCount = levelCount
        result.linearity  = String.from(linearity)
        result.cage       = #move cage
        for corner in result.cage.points.count
        {
            result.cageCorners.add(cast(u32, corner))
        }

        result.surface             = try Subdivision.create(ref result.cage, rules, levelCount)
        result.topology.corners    = result.surface.mesh.points
        result.topology.faceStarts = result.surface.mesh.faceStarts

        // A face of the cage gives one refined face per corner, and each of them four per level after.
        var first = 0_u64
        let each  = 1_u64 << (2 * (levelCount - 1))
        for face in result.cage.faceCount()
        {
            result.firstFaces.add(cast(u32, first))
            first += cast(u64, result.cage.faceStarts[face + 1] - result.cage.faceStarts[face]) * each
        }

        result.firstFaces.add(cast(u32, first))
        return result
    }

    // Sets how the face-varying primvars refined from now on smooth.
    mtd setLinearity(linearity: string)
    {
        .linearity = String.from(linearity)
    }

    // Reads the sharpness of the creases and corners of `prim`. What names no edge or point of the
    // mesh is left out, as OpenUSD does.
    private mtd readSharpness(prim: *const Prim, code: f64)
    {
        func integers(prim: *const Prim, name: string, code: f64)->Array!{s64}
        {
            let value = prim.property(name)?.valueAt(code)
            return value != null ? integersOf(value) : Array!{s64}{}
        }

        func numbers(prim: *const Prim, name: string, code: f64)->Array!{f32}
        {
            let value = prim.property(name)?.valueAt(code)
            return value != null ? value.floats() : Array!{f32}{}
        }

        func sharpnessOf(values: *const Array!{f32}, index: u64)->f32
        {
            let value = index < values.count ? values[index] : 0
            return value > 0 ? Math.min(value, InfinitelySharp) : 0
        }

        let cornerPoints    = integers(prim, "cornerIndices", code)
        let cornerSharpness = numbers(prim, "cornerSharpnesses", code)
        for point, index in cornerPoints where point >= 0 and cast(u64, point) < .cage.pointCount
        {
            .cage.pointSharpness[cast(u64, point)] = sharpnessOf(ref cornerSharpness, index)
        }

        let creasePoints    = integers(prim, "creaseIndices", code)
        let creaseLengths   = integers(prim, "creaseLengths", code)
        let creaseSharpness = numbers(prim, "creaseSharpnesses", code)
        if creasePoints.isEmpty()
        {
            return
        }

        var edges: HashTable!{u64, u32}
        for corner, edge in .cage.edgeCorners
        {
            edges.add(edgeKey(.cage.points[corner], .cage.points[.cage.next(corner)]), cast(u32, edge))
        }

        // The sharpness is given per crease, or per edge of every crease.
        let isPerCrease = creaseSharpness.count == creaseLengths.count
        var first       = 0_u64
        var side        = 0_u64
        for length, crease in creaseLengths
        {
            if length < 0 or cast(u64, length) > creasePoints.count - first
            {
                return
            }

            for index in first + 1 until first + Math.max(cast(u64, length), 1_u64)
            {
                let from  = creasePoints[index - 1]
                let goal  = creasePoints[index]
                let value = sharpnessOf(ref creaseSharpness, isPerCrease ? crease : side)
                side += 1
                if from >= 0 and goal >= 0 and Math.max(from, goal) < Swag.U32.Max
                {
                    if let edge = edges.tryFind(edgeKey(cast(u32, from), cast(u32, goal)))
                    {
                        .cage.edgeSharpness[edge.value] = value
                    }
                }
            }

            first += cast(u64, length)
        }
    }

    // Fills in the refined faces from those of `control`, each a run of them. `hidesBoundary`
    // leaves open the faces that touch a boundary, which has no surface of its own then.
    private mtd linkFaces(control: *const Topology, hidesBoundary: bool)
    {
        let mesh  = ref .surface.mesh
        let sides = .rules.isTriangular ? 3_u32 : 4_u32
        .topology.isLeftHanded = control.isLeftHanded
        .topology.corners      = mesh.points
        .topology.faceStarts   = mesh.faceStarts
        .topology.isHole.resize(mesh.faceCount())

        var opensAt: Array!{bool}
        opensAt.resize(.cage.pointCount)
        if hidesBoundary
        {
            for twin, corner in .cage.twins where twin == NoCorner
            {
                opensAt[.cage.points[corner]] = true
                opensAt[.cage.points[.cage.next(cast(u32, corner))]] = true
            }
        }

        // One corner of the control mesh gives as many refined corners as any other.
        let spread = mesh.points.count / Math.max(.cage.points.count, 1_u64)
        var corner = 0_u64
        .firstFaces.reserve(control.faceCount() + 1)
        for face in control.faceCount()
        {
            let first   = corner * spread / sides
            var isHole  = control.isHole[face]
            let corners = control.cornersOf(face)
            .firstFaces.add(cast(u32, first))
            if corners.count >= 3
            {
                corner += corners.count
                for point in corners where opensAt[point]
                {
                    isHole = true
                }
            }

            for refined in first until corner * spread / sides
            {
                .topology.isHole[refined] = isHole
            }
        }

        .firstFaces.add(cast(u32, mesh.faceCount()))
    }

    // Returns the normals of the surface when its control points are at `points`.
    mtd const normalsOf(points: [..] const Vector3)->Primvar
    {
        var result: #returntype
        result.width   = 3
        result.reach   = .FaceVarying
        result.indices = .surface.normals
        for normal in .surface.evaluateNormals(points)
        {
            let side = .topology.isLeftHanded ? -1_f32 : 1_f32
            result.values.add([normal.x * side, normal.y * side, normal.z * side])
        }

        return result
    }

    // Brings `primvar`, read on the control mesh, to the refined one.
    mtd const refined(primvar: Primvar)->Primvar fail
    {
        if not primvar.isPresent() or primvar.reach == .Constant
        {
            return primvar
        }

        var result: #returntype
        result.width = primvar.width
        result.reach = primvar.reach
        switch primvar.reach
        {
        case .Uniform:
            result.values = primvar.values
            result.indices.resize(.topology.faceCount())
            for face in .firstFaces.count - 1
            {
                for refined in .firstFaces[face] until .firstFaces[face + 1]
                {
                    result.indices[refined] = primvar.indices.isEmpty() ? cast(u32, face) : primvar.indices[face]
                }
            }

        case .Vertex:
            result.values = .surface.evaluate(.pointValues(primvar).toSlice(), primvar.width)

        case .Varying:
            let straight = try Subdivision.create(ref .cage, .linearRules(), .levelCount)
            result.values = straight.evaluate(.pointValues(primvar).toSlice(), primvar.width)

        case .FaceVarying:
            return try .refinedCorners(primvar)

        case .Constant:
            break
        }

        return result
    }

    private mtd const linearRules()->SubdivisionRules => {isTriangular: .rules.isTriangular, isLinear: true}

    // Returns the values of `primvar` at each control point.
    private mtd const pointValues(primvar: Primvar)->Array!{f32}
    {
        if primvar.indices.isEmpty()
        {
            return primvar.values
        }

        var result: #returntype
        for point in .cage.pointCount
        {
            result.add(primvar.item(point))
        }

        return result
    }

    // Refines a face-varying primvar as a surface of its own, which is cut where the corners of a
    // point hold different elements. `faceVaryingLinearInterpolation` tells which of its points
    // stay in place, after the options of OpenSubdiv.
    private mtd const refinedCorners(primvar: Primvar)->Primvar fail
    {
        // Give a point to each element of each point of the mesh.
        var points: Array!{u32}
        var values: Array!{f32}
        var owners: Array!{u32}     // Point of the mesh of each value.
        var known:  HashTable!{u64, u32}
        for corner, index in .cageCorners
        {
            let element = primvar.indices.isEmpty() ? corner : primvar.indices[corner]
            let point   = .cage.points[index]
            let entry   = known.add((cast(u64, point) << 32) | element, cast(u32, owners.count), updateValue: false)
            points.add(entry.value)
            if entry.value == owners.count
            {
                owners.add(point)
                values.add(primvar.item(corner))
            }
        }

        // Without indices every face has its own corners, which nothing smooths.
        let isLinear = .linearity == "all" or (primvar.indices.isEmpty() and .linearity != "none")
        var sheet    = HalfEdges.create(.cage.faceStarts, #move points, owners.count)
        for edge, corner in sheet.edges
        {
            sheet.edgeSharpness[edge] = .cage.edgeSharpness[.cage.edges[corner]]
        }

        .sharpenCorners(ref sheet, owners.toSlice())
        let refined = try Subdivision.create(ref sheet, isLinear ? .linearRules() : .rules, .levelCount)
        return {values: refined.evaluate(values.toSlice(), primvar.width),
                width: primvar.width,
                reach: .FaceVarying,
                indices: refined.mesh.points}
    }

    // Holds in place the values of `sheet` that the option of the mesh keeps. `owners` gives the
    // point of the mesh under each.
    private mtd const sharpenCorners(sheet: *HalfEdges, owners: [..] const u32)
    {
        var valueCounts: Array!{u32}      // Values at each point of the mesh.
        var hasCorner:   Array!{bool}     // Whether a single face holds one of them.
        valueCounts.resize(.cage.pointCount)
        hasCorner.resize(.cage.pointCount)
        for owner, value in owners
        {
            valueCounts[owner] += 1
            hasCorner[owner]   = hasCorner[owner] or sheet.cornerCounts[value] == 1
        }

        var isOpen: Array!{bool}     // Whether the value is on a boundary of the sheet.
        isOpen.resize(owners.count)
        for twin, corner in sheet.twins where twin == NoCorner
        {
            isOpen[sheet.points[corner]] = true
            isOpen[sheet.points[sheet.next(cast(u32, corner))]] = true
        }

        for owner, value in owners
        {
            let count    = valueCounts[owner]
            let isCorner = sheet.cornerCounts[value] == 1
            var isSharp: bool
            switch .linearity.toString()
            {
            case "none":
                break

            case "cornersOnly":
                isSharp = isCorner

            case "boundaries":
                isSharp = isOpen[value]

            case "cornersPlus2":
                let isDart = count == 1 and
                             isOpen[value] and
                             .cage.cornerCounts[owner] > 1 and
                             not .isBoundary(owner)
                isSharp = isCorner or count > 2 or isDart or hasCorner[owner]

            default:
                isSharp = isCorner or count > 2
            }

            sheet.pointSharpness[value] = isSharp ? InfinitelySharp : .cage.pointSharpness[owner]
        }
    }

    private mtd const isBoundary(point: u32)->bool
    {
        var ring: CornerRing
        .cage.readRing(point, ref ring)
        return not ring.isClosed
    }
}

private func edgeKey(a, b: u32)->u64 => (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)
