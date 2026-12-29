#global namespace Blender

using Core, Core.Math, Core.Errors

// Levels beyond this one add nothing that can be seen.
private const MaxSubdivisionLevels = 6_u64

// The Subdivision Surface modifier of an object, as the viewport shows it.
struct SubsurfSettings
{
    levels:          u64
    isSimple:        bool     // Simple splits faces without moving them; else Catmull-Clark.
    useCreases:      bool
    useLimitSurface: bool
    keepsCorners:    bool     // Boundary corners stay sharp.
    quality:         u64      // Levels that creases take before the limit surface forgets them.
    uvSmooth:        u64
}

// A mesh split into the faces of its subdivision, with what brings the data of its points there.
struct SubdividedMesh
{
    source:  MeshSource
    surface: Usd.Subdivision
}

impl Document
{
    // Returns the Subdivision Surface modifier to apply to `object`, if any, and reports the other
    // modifiers of its stack that the import leaves out.
    mtd const subsurfModifier(object: Record, scene: *Scene)->SubsurfSettings fail
    {
        var result: SubsurfSettings
        if not .schema.find(object.structure, "modifiers")
        {
            return result
        }

        var link = try .first(object, "modifiers")
        var seen: HashTable!{u64, bool}
        var isBlocked = false     // A modifier left out runs before the subdivision.
        while link
        {
            let block = try .requireBlock(link, object.owner)
            if seen.contains(link) or block.structure >= .schema.structures.count
            {
                fail invalidError("Blender modifier list is invalid")
            }

            seen.add(link, true)
            let type     = .schema.structures[block.structure].name.toString()
            let modifier = try .record(block, type)
            let base     = type == "ModifierData" ? modifier : try .embedded(modifier, try .field(modifier, "modifier"))
            link = try .pointerIf(base, "next")
            if not ((try .numberIf(base, "mode")) & 1)
            {
                continue
            }

            switch type
            {
            case "ArmatureModifierData", "CollisionModifierData":
                break

            case "NodesModifierData", "ParticleSystemModifierData":
                isBlocked = true

            case "SubsurfModifierData":
                let levels = try .numberIf(modifier, "levels")
                if not levels
                {
                    continue
                }

                if isBlocked or result.levels
                {
                    scene.noteIgnored("Blender subdivision behind another modifier (apply the modifiers before saving)")
                    continue
                }

                let flags = try .numberIf(modifier, "flags")
                result = {levels: levels,
                          isSimple: (try .numberIf(modifier, "subdivType")) == 1,
                          useCreases: (flags & 16) != 0,
                          useLimitSurface: (flags & 64) == 0,
                          keepsCorners: (try .numberIf(modifier, "boundary_smooth")) == 1,
                          uvSmooth: try .numberIf(modifier, "uv_smooth"),
                          quality: Math.max(try .numberIf(modifier, "quality", 3), 1_u64)}

            default:
                isBlocked = true
                var name = type
                if Utf8.endsWith(name, "ModifierData")
                {
                    name = name[0 until name.count - 12]
                }

                scene.noteIgnored(Format.toString("Blender % modifier (apply it before saving)", name).toString())
            }
        }

        return result
    }

    // The two vertices of every edge of a mesh.
    mtd const edgeVertices(mesh: Record, edges, vertices: u64)->Array!{u32} fail
    {
        var result: #returntype
        if not edges
        {
            return result
        }

        var data = try .attribute(mesh, .EdgeVertices, edges)
        var second = 4_u64
        if not data.offset
        {
            let address = try .pointerIf(mesh, "medge")
            if not address
            {
                return result
            }

            let block = try .requireBlock(address, mesh.owner)
            let first = try .record(block, "MEdge")
            discard try .record(block, "MEdge", edges - 1)
            let offset = try .fieldOffset(first, try .field(first, "v1"), 4)
            second = try .fieldOffset(first, try .field(first, "v2"), 4) - offset
            data   = {offset, .schema.structures[first.structure].size}
        }

        result.reserve(edges * 2)
        for edge in edges
        {
            let a = .reader.number(data.at(edge), 4)
            let b = .reader.number(data.at(edge) + second, 4)
            if a >= vertices or b >= vertices
            {
                fail invalidError("Blender edge refers to a vertex outside its mesh")
            }

            result.add(cast(u32, a))
            result.add(cast(u32, b))
            if edge % 4096 == 0
            {
                try checkImportCancellation("Blender")
            }
        }

        return result
    }

    // Returns the crease of every edge and of every vertex, from 0 to 1, or nothing.
    private mtd const creases(mesh: Record, edges, vertices: u64)->(Array!{f32}, Array!{f32}) fail
    {
        var ofEdges, ofVertices: Array!{f32}
        let edgeData = try .attribute(mesh, .EdgeCrease, edges)
        if edgeData.offset
        {
            for edge in edges
            {
                ofEdges.add(.reader.floatAt(edgeData.at(edge)))
            }
        }
        else if edges
        {
            // Older files keep a byte in each edge.
            let address = try .pointerIf(mesh, "medge")
            if address
            {
                let block = try .requireBlock(address, mesh.owner)
                let first = try .record(block, "MEdge")
                discard try .record(block, "MEdge", edges - 1)
                if let field = .schema.find(first.structure, "crease")
                {
                    let offset = try .fieldOffset(first, deref field, 1)
                    let stride = .schema.structures[first.structure].size
                    for edge in edges
                    {
                        ofEdges.add(.reader.bytes[offset + edge * stride] / 255)
                    }
                }
            }
        }

        let vertexData = try .attribute(mesh, .VertexCrease, vertices)
        if vertexData.offset
        {
            for vertex in vertices
            {
                ofVertices.add(.reader.floatAt(vertexData.at(vertex)))
            }
        }

        return (#move ofEdges, #move ofVertices)
    }
}

// Blender's crease, from 0 to 1, as the sharpness that subdivision reads.
private func sharpnessOf(crease: f32)->f32
{
    let value = crease > 0 ? Math.min(crease, 1) : 0
    return value * value * Usd.InfinitelySharp
}

private func edgeKey(a, b: u32)->u64 => (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)

impl MeshSource
{
    // Returns how many levels of `settings` keep the mesh within the budgets, zero for none.
    mtd const subdivisionLevels(settings: SubsurfSettings, vertexBudget, indexBudget: u64, scene: *Scene)->u64
    {
        var levels = Math.min(settings.levels, MaxSubdivisionLevels)

        // Each level gives four faces for one, the first one a face per corner; a face has two triangles.
        while levels and (.cornerCount << (2 * (levels - 1))) > Math.min(indexBudget / 6, vertexBudget / 2)
        {
            levels -= 1
        }

        if levels != settings.levels
        {
            scene.noteIgnored("Blender subdivision levels beyond the limit of the import")
        }

        return levels
    }

    // Splits the faces of the mesh, after the rules of OpenSubdiv that Blender follows.
    mtd const subdivide(document: *const Document, mesh: Record, settings: SubsurfSettings, levels, budget: u64, scene: *Scene)->SubdividedMesh fail
    {
        var positions: Array!{Vector3}
        positions.reserve(.vertexCount)
        for vertex in .vertexCount
        {
            let position = document.reader.vectorAt(.positions.at(vertex))
            if not position.isFinite()
            {
                fail invalidError("Blender vertex position is not finite")
            }

            positions.add(position)
        }

        var starts, points: Array!{u32}
        var previousEnd = 0_u64
        starts.add(0)
        for face in .faceCount
        {
            let (start, end) = .faceRange(document, face)
            if start != previousEnd or end < start + 3 or end > .cornerCount or end - start > MaxFaceCorners
            {
                fail invalidError("Blender face has an invalid corner range")
            }

            previousEnd = end
            for corner in start until end
            {
                let vertex = .cornerVertex(document, corner)
                if vertex >= .vertexCount
                {
                    fail invalidError("Blender corner refers to a vertex outside its mesh")
                }

                points.add(cast(u32, vertex))
            }

            starts.add(cast(u32, points.count))
        }

        if previousEnd != .cornerCount
        {
            fail invalidError("Blender face ranges do not cover the mesh corners")
        }

        var cage = Usd.HalfEdges.create(#move starts, #move points, .vertexCount)
        if settings.keepsCorners
        {
            for count, point in cage.cornerCounts where count == 1
            {
                cage.pointSharpness[point] = Usd.InfinitelySharp
            }
        }

        if settings.useCreases
        {
            let (ofEdges, ofVertices) = try document.creases(mesh, .edgeCount, .vertexCount)
            for crease, point in ofVertices where crease > 0
            {
                cage.pointSharpness[point] = Math.max(cage.pointSharpness[point], sharpnessOf(crease))
            }

            if not ofEdges.isEmpty()
            {
                let ends = try document.edgeVertices(mesh, .edgeCount, .vertexCount)
                var edges: HashTable!{u64, u32}
                for corner, edge in cage.edgeCorners
                {
                    edges.add(edgeKey(cage.points[corner], cage.points[cage.next(corner)]), cast(u32, edge))
                }

                for edge in ends.count / 2 where ofEdges[edge] > 0
                {
                    if let found = edges.tryFind(edgeKey(ends[edge * 2], ends[edge * 2 + 1]))
                    {
                        cage.edgeSharpness[found.value] = sharpnessOf(ofEdges[edge])
                    }
                }
            }
        }

        if .customNormals.values.offset
        {
            scene.noteIgnored("Blender custom normals of subdivided meshes")
        }

        if .sharpEdges.offset or .legacyEdgeFlags.offset
        {
            for edge in .edgeCount
            {
                let value = .sharpEdges.offset ? document.reader.number(.sharpEdges.at(edge), 1)
                            : document.reader.number(.legacyEdgeFlags.at(edge), 2) & (1 << 9)
                if value
                {
                    scene.noteIgnored("Blender sharp edges of subdivided meshes")
                    break
                }
            }
        }

        const Linearity = ["all", "cornersOnly", "cornersPlus1", "cornersPlus2", "boundaries", "none"]
        let rules = Usd.SubdivisionRules{isTriangular: false, isLinear: settings.isSimple, dropsSharpness: true}

        // Blender evaluates the limit surface from a refinement of its own depth: creases that
        // last longer than it are forgotten.
        var isSemiSharp = false
        for sharpness in cage.edgeSharpness where sharpness > 0 and sharpness < Usd.InfinitelySharp
        {
            isSemiSharp = true
        }

        for sharpness in cage.pointSharpness where sharpness > 0 and sharpness < Usd.InfinitelySharp
        {
            isSemiSharp = true
        }

        var deep = levels
        while isSemiSharp and settings.useLimitSurface and not settings.isSimple and deep < Math.min(settings.quality, MaxSubdivisionLevels) and
              (.cornerCount << (2 * deep)) <= budget
        {
            deep += 1
        }

        var deeper: Usd.Subdivision
        if deep > levels
        {
            deeper = try Usd.Subdivision.create(ref cage, rules, cast(u32, deep))
        }

        var refined = try Usd.RefinedMesh.createFromCage(#move cage, rules, cast(u32, levels), "all")
        if deep > levels
        {
            // The points of a level come last in the next one: keep those of the asked level.
            let kept  = refined.surface.mesh.pointCount
            let total = deeper.mesh.pointCount
            var chosen = Usd.Stencils.create(total, kept)
            for point in total - kept until total
            {
                chosen.add(point, 1)
                chosen.endRow()
            }

            deeper.levels.add(#move deeper.limit)
            deeper.limit       = #move chosen
            deeper.mesh        = #move refined.surface.mesh
            refined.surface    = #move deeper
        }
        if not settings.useLimitSurface
        {
            refined.surface.limit = {}
        }

        var result: SubdividedMesh
        let faces = ref refined.surface.mesh
        let output = ref result.source
        output.uvSets         = .uvSets
        output.colors         = {isCorner: .colors.isCorner}
        output.positionValues = refined.surface.evaluateVectors(positions.toSlice())
        output.vertexCount    = output.positionValues.count
        output.triangleStarts  = faces.faceStarts
        output.triangleCorners = faces.points
        output.faceCount       = faces.faceCount()
        output.cornerCount     = faces.points.count
        for face in .faceCount
        {
            let material = cast(u32, .faceMaterial(document, face))
            let sharp    = .isSharp(document, face)
            for _ in refined.firstFaces[face] until refined.firstFaces[face + 1]
            {
                output.triangleMaterial.add(material)
                output.triangleSharp.add(sharp)
            }
        }

        // Colors follow the faces; UV maps smooth as the modifier asks.
        if .colors.data.offset
        {
            let count = .colors.isCorner ? .cornerCount : .vertexCount
            var values: Array!{f32}
            values.reserve(count * 4)
            for index in count
            {
                let color = try .colors.read(ref document.reader, index, index)
                values.add(color.x)
                values.add(color.y)
                values.add(color.z)
                values.add(color.w)
            }

            let primvar = try refined.refined({values: #move values,
                                               width: 4,
                                               reach: .colors.isCorner ? .FaceVarying : .Varying})
            let total = .colors.isCorner ? output.cornerCount : output.vertexCount
            for index in total
            {
                let item = primvar.indices.isEmpty() ? index : primvar.indices[index]
                output.colorValues.add({primvar.values[item * 4],
                                        primvar.values[item * 4 + 1],
                                        primvar.values[item * 4 + 2],
                                        primvar.values[item * 4 + 3]})
            }
        }

        refined.setLinearity(Linearity[Math.min(settings.uvSmooth, cast(u64, 5))])
        for set in .uvSets
        {
            // Corners of a vertex that hold the same coordinates are one point of the map.
            var values:  Array!{f32}
            var indices: Array!{u32}
            var known:   HashTable!{u64, u32}
            var chain:   Array!{u32}     // Earlier element of the same vertex.
            for corner in .cornerCount
            {
                let offset = set.corners.isEmpty() ? set.data.at(corner) : set.corners[corner]
                let u      = document.reader.floatAt(offset)
                let v      = document.reader.floatAt(offset + 4)
                let vertex = .cornerVertex(document, corner)
                let head   = known.tryFind(vertex)
                var found  = head ? head.value : Swag.U32.Max
                while found != Swag.U32.Max and (values[found * 2] != u or values[found * 2 + 1] != v)
                {
                    found = chain[found]
                }

                if found == Swag.U32.Max
                {
                    found = cast(u32, chain.count)
                    chain.add(head ? head.value : Swag.U32.Max)
                    known.add(vertex, found)
                    values.add(u)
                    values.add(v)
                }

                indices.add(found)
            }

            let primvar = try refined.refined({values: #move values, width: 2, reach: .FaceVarying, indices: #move indices})
            var coords: Array!{Vector2}
            coords.reserve(output.cornerCount)
            for corner in output.cornerCount
            {
                let item = primvar.indices.isEmpty() ? corner : primvar.indices[corner]
                coords.add({primvar.values[item * 2], primvar.values[item * 2 + 1]})
            }

            output.uvValues.add(#move coords)
            try checkImportCancellation("Blender")
        }

        result.surface = #move refined.surface
        return result
    }
}

// Returns the joints of the points of `surface`, those of the control points mixed as their
// positions are: Blender deforms the control mesh and subdivides the result. A control point that no joint moves counts for `ownJoint`.
func subdividedInfluences(influences: *const JointInfluences, surface: *const Usd.Subdivision, ownJoint: u32)->JointInfluences
{
    func mixed(influences: *const JointInfluences, stencils: *const Usd.Stencils, ownJoint: u32)->JointInfluences
    {
        var list:   Array!{JointInfluence}
        var starts: Array!{u64}     // First influence of each row.
        var joints: Array!{JointInfluence}
        starts.add(0)

        for row in stencils.rowCount()
        {
            joints.clear()
            for term in stencils.starts[row] until stencils.starts[row + 1]
            {
                let source = cast(u64, stencils.sources[term])
                let weight = stencils.weights[term]
                var first, last: u64
                if source >= stencils.inputCount
                {
                    first = starts[source - stencils.inputCount]
                    last  = starts[source - stencils.inputCount + 1]
                }
                else
                {
                    first = influences.starts[source]
                    last  = influences.starts[source + 1]
                }

                for index in first until Math.max(last, first + 1)
                {
                    let influence = index >= last ? JointInfluence{0, ownJoint, 1} :
                                    source >= stencils.inputCount ? list[index] : influences.influences[index]
                    var isNew = true
                    for ref known in joints where known.joint == influence.joint
                    {
                        known.weight += weight * influence.weight
                        isNew = false
                    }

                    if isNew
                    {
                        joints.add({cast(u32, row), influence.joint, weight * influence.weight})
                    }
                }
            }

            for influence in joints where influence.weight > 0
            {
                list.add(influence)
            }

            starts.add(list.count)
        }

        return JointInfluences.create(ref list, stencils.rowCount())
    }

    var result = deref influences
    for ref level in surface.levels
    {
        result = mixed(ref result, level, ownJoint)
    }

    return surface.limit.starts.isEmpty() ? result : mixed(ref result, ref surface.limit, ownJoint)
}
