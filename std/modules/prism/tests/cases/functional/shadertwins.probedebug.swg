#global private

using Core, Core.Math

// Every debug view of the probe volume, on probes in every state.
#test
{
    const Size  = 48_u32
    const Boxes = 4_u32
    var random: Random.Generator
    let vertex   = ProbeDebug.source(ProbeDebug.VertexSource)
    let fragment = ProbeDebug.source(ProbeDebug.FragmentSource)
    for isLarger in 2_u32
    {
        let probes = ProbeScene.create(isLarger == 1)
        let constants: [1] GpuProbeVolume = [probes.constant]

        // The nodes of a hierarchy: internal ones, then leaves.
        let first = probes.volume.origins[1]
        let start = Vector3{cast(f32, first[0]), cast(f32, first[1]), cast(f32, first[2])}
        var nodes: Array!{Shading.F32x4}
        for node in Boxes
        {
            let low = start + Vector3{cast(f32, node) * 0.8, cast(f32, node % 2), 0.5}
            nodes.add([low.x, low.y, low.z, 0])
            nodes.add([low.x + 0.7, low.y + 1.2, low.z + 1, cast #bit (f32, node / 2)])
        }

        // Both cascades, seen from the side.
        let eye        = start + Vector3{8, 6, 9}
        let camera     = Matrix4x4.createLookAt(eye, start + Vector3{1.5, 1.5, 1.5}, {0, 1, 0})
        let projection = camera.multiplied(Matrix4x4.createPerspective(0.6, 1, 0.1, 100))
        for view in [Shading.ProbeDebugPush.Irradiance, Shading.ProbeDebugPush.IrradianceAtlas, 3, Shading.ProbeDebugPush.State, Shading.ProbeDebugPush.InstanceBvh]
        {
            var twins: ShaderTwins
            twins.tolerance = 2e-3
            twins.strays    = 8
            twins.add(constants)
            twins.add(probes.data.toSlice())
            twins.add(nodes.toSlice())
            probes.addAtlases(ref twins, ref random)
            for table, i in [3_u32, 4, 5, 1]
            {
                twins.links.add({0, cast(u32, ProbeScene.Atlases + i), table})
            }

            let count = view == Shading.ProbeDebugPush.InstanceBvh ? Boxes * 36 : view == Shading.ProbeDebugPush.Irradiance or view == Shading.ProbeDebugPush.State ? probes.volume.probeCount() * Shading.ProbeDebugPush.Vertices : 3_u32
            let push  = Shading.ProbeDebugPush{viewProjection: deref cast(*const Shading.Columns4x4, ref projection), view: view, exposure: 1.5, radius: 0.15}
            twins.draw!{Shading.ProbeDebugPush}({desc: ProbeDebug.desc(vertex, fragment), vertices: count, width: Size, height: Size}, push, func(push, tables)
            {
                push.volume = tables[0]
                push.bounds = tables[2]
            })

            // Something shows on the clear color.
            let texels = cast([*] const Shading.F32x4, twins.swag[0].toSlice().buffer)
            var shown: u64
            for i in Size * Size
            {
                shown += texels[i].z != 0.75 ? 1 : 0
            }

            Swag.require(shown > 100, Format.toString("view %: % pixels", view, shown))
        }
    }
}

// The depth of a visibility buffer of 64 bits.
#test
{
    const Size = 16_u32
    var random: Random.Generator
    var texels: Array!{Shading.U32x2}
    for i in Size * Size
    {
        texels.add([random.nextU32(), i % 5 == 0 ? Shading.VisibilityEmpty : cast #bit (u32, random.nextF32())])
    }

    let fragment = VisibilityRaster.source(VisibilityRaster.DepthSource)
    var twins: ShaderTwins
    twins.add(texels.toSlice())
    var desc = VisibilityRaster.depthDesc(fragment)
    twins.draw!{Shading.VisibilityDepthPush}({desc: desc, width: Size, height: Size}, {width: Size}, func(push, tables)
    {
        push.texels = tables[0]
    })
}
