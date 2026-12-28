#global internal

using Core

private func runStage(trial: *StageTrial, stage: ProbeStage, push: Shading.ProbePush, groups: u32)
{
    trial.run!{Shading.ProbePush}(GlobalIllumination.passShaders(stage), push, func(push: *Shading.ProbePush, tables: [..] const u32)
    {
        push.volume = tables[0]
        push.rays   = tables[1]
        push.data   = tables[2]
        push.target = push.target != 0 ? tables[4] : 0
        push.cache  = tables[4]
    }, [groups, 1, 1])
}

// The list of the probes that a frame updates, with limits that cut it or not.
#test
{
    for kind in 4_u32
    {
        var scene = ProbeScene.create(kind >= 2)
        var trial: StageTrial
        if kind == 2
        {
            // The lighting was edited in this frame, and thin sheets have light.
            scene.constant.params[3] = cast #bit (f32, ProbeScene.Frame)
        }

        scene.constant.schedule[3] = kind == 2 ? 1 : 0
        scene.constant.cascades[0].origin.w = kind == 3 ? 30 : 0
        scene.addTo(ref trial)
        trial.addEmpty(64)
        let limit = kind == 1 ? 9_u32 : 1000_u32
        runStage(ref trial, .Schedule, {target: 1, maxFull: limit, maxPartial: 1000, maxListed: 1000}, 1)

        // What it lists fits the limits and the budget.
        let texels = cast([*] const Shading.U32x4, trial.results[3].toSlice().buffer)
        let full   = texels[5].x
        Swag.require(full > 0 and
                     full <= limit and
                     full * ProbeScene.Rays + texels[5].y * ProbeVolume.FixedRays <= scene.volume.rayBudget)
    }
}

// Probes that move, sleep and wake up from what their fixed rays found.
#test
{
    for kind in 2_u32
    {
        let scene = ProbeScene.create(kind == 1)
        var trial: StageTrial
        scene.addTo(ref trial)
        trial.addEmpty(64)
        runStage(ref trial, .Relocate, {}, 2)

        // Some of the probes changed their state.
        let texels = cast([*] const Shading.U32x4, trial.results[2].toSlice().buffer)
        var moved: u32
        for i in scene.volume.storageCount()
        {
            moved += texels[i * 3].w != scene.data[i * 3].w ? 1 : 0
        }

        Swag.require(moved > 3)
    }
}

// The maps of the probes that the frame updates, from new and old ones, before and after an edit of the lighting.
#test
{
    for kind in 4_u32
    {
        let isIrradiance = kind < 2
        let scene        = ProbeScene.create(kind % 2 == 1)
        let size         = scene.volume.atlasSize(isIrradiance ? ProbeVolume.IrradianceTexels : ProbeVolume.VisibilityTexels)
        let lanes        = isIrradiance ? 4_u32 : 2_u32
        var trial:  StageTrial
        var random: Random.Generator
        var start:  Array!{u16}
        for _ in cast(u64, size.width) * size.height * lanes
        {
            start.add(cast(u16, Gpu.SoftGpu.Image.floatToHalf(random.nextF32())))
        }

        scene.addTo(ref trial)
        let bytes = Swag.makeSlice(cast([*] const u8, start.toSlice().buffer), start.count * 2)
        trial.addImage(size.width, size.height, isIrradiance ? .Rgba16Float : .Rg16Float, bytes)
        runStage(ref trial, isIrradiance ? .Irradiance : .Visibility, {target: 1}, ProbeScene.Listed)

        // The probes that are active changed their maps.
        let floats = cast([*] const f32, trial.results[4].toSlice().buffer)
        var changed: u32
        for half, i in start
        {
            changed += Math.abs(floats[i] - Gpu.SoftGpu.Image.halfToFloat(half)) > 0.01 ? 1 : 0
        }

        Swag.require(changed > 2000, Format.toString("% texels changed", changed))
    }
}

// The light that the rays add to the cache of the world. The groups take the entries of the table in any order, so only what
// the cells hold is the same.
#test
{
    let scene = ProbeScene.create(true)
    var trial: StageTrial
    scene.addTo(ref trial)
    trial.addEmpty(2 * 4096 * 16)
    runStage(ref trial, .Cache, {}, (scene.volume.rayCapacity() + 63) / 64)
    let texels = cast([*] const Shading.U32x4, trial.results[4].toSlice().buffer)
    var entries: u32
    for i in 4096_u64
    {
        entries += texels[i * 2].w == ProbeScene.Frame + 2 and texels[i * 2 + 1].w != 0 ? 1 : 0
    }

    Swag.require(entries > 100, Format.toString("% entries", entries))
}
