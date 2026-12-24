#global namespace Usd

using Core, Core.Math

// Writes the marks of meshes: a `Points` or a linear `BasisCurves` prim per set, placed directly under
// its node, since neither skins nor morph targets move them.
impl SceneWriter
{
    // Writes the marks of the mesh of node `index` under `parent`, the prim of the node, once per
    // instance.
    mtd writeMarks(parent, index: u32)
    {
        let node = ref .scene.nodes[index]
        let mesh = ref .scene.meshes[node.mesh]
        for ref marks in mesh.marks where marks.count()
        {
            if node.instances.isEmpty()
            {
                .writeMarkSet(parent, mesh.name, marks)
                continue
            }

            for ref instance in node.instances
            {
                let holder = .addPrim(parent, mesh.name, "Instance", "Xform")
                let prim   = ref .layer.prims[holder]
                prim.author("xformOp:transform", "matrix4d", matricesValue([instance.toMatrix4x4()], isArray: false))
                prim.author("xformOpOrder", "token[]", tokensValue([String.from("xformOp:transform")])).uniform = true
                .writeMarkSet(holder, mesh.name, marks)
            }
        }
    }

    // USD measures widths in scene units only: marks sized in pixels are written without one, which
    // the prims read as the default of the renderer.
    private mtd writeMarkSet(parent: u32, name: string, marks: *const MarkSet)
    {
        let isLines   = marks.kind == .Lines
        let index     = .addPrim(parent, name, isLines ? "Lines" : "Points", isLines ? "BasisCurves" : "Points")
        let prim      = ref .layer.prims[index]
        let isIndexed = not marks.indices.isEmpty()
        let count     = isIndexed ? marks.indices.count : marks.positions.count

        // Neither prim reads indices: every end of a segment gets a point of its own.
        var positions: Array!{Vector3}
        var colors:    Array!{Vector4}
        positions.reserve(count)
        colors.reserve(marks.colors.isEmpty() ? 0 : count)
        for vertex in count
        {
            let source = isIndexed ? cast(u64, marks.indices[vertex]) : vertex
            positions.add(marks.positions[source])
            if not marks.colors.isEmpty()
            {
                colors.add(marks.colors[source])
            }
        }

        prim.author("points", "point3f[]", arrayValue!{Vector3}(.Vec3f, positions.toSlice()))
        prim.author("extent", "float3[]", boundsValue(marks.bounds()))
        if isLines
        {
            var counts: Array!{s32}
            counts.resize(marks.count())
            counts.fill(2)
            prim.authorToken("type", "linear", uniform: true)
            prim.author("curveVertexCounts", "int[]", arrayValue!{s32}(.Int, counts.toSlice()))
        }

        if marks.size > 0 and marks.unit == .Scene
        {
            let widths = prim.author("widths", "float[]", arrayValue!{f32}(.Float, [marks.size]))
            widths.addMetadata("interpolation", Value.ofToken("constant"))
        }

        writeColors(prim, colors)
        .bindMaterial(index, marks.material, marks.variants)
    }
}
