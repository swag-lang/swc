#global internal

using Core, Core.Math

// Compares what the rays of the probes bring back, whose order in a group does not matter.
//
// The sums of the light behind the sheets are in the data of the probes, which another group can claim first.
private func compareProbeTrace(twins: *ShaderTwins, shaders: ShaderSources, push: Shading.ProbeTracePush, groups: [3] u32)
{
    twins.compare!{Shading.ProbeTracePush}(shaders, push, func(push: *Shading.ProbeTracePush, tables: [..] const u32)
    {
        push.volume = tables[0]
        push.rays   = tables[1]
        push.data   = tables[2]
        push.cache  = push.cache != 0 ? tables[4] : 0
        push.hits   = push.hits != 0 ? tables[5] : 0
    }, groups)
}

// A hit that a trace leaves: its place and the ray, its normals and its sheet, then its lobes.
private struct LeftHit
{
    place, facing, scatter: Shading.U32x4
}

// Returns the hits that a trace left, in the order of their rays.
private func leftHits(bytes: [..] u8)->[..] LeftHit
{
    let first = cast([*] const Shading.U32x4, bytes.buffer)[0]
    Swag.require(first.w > 100 and first.x == (first.w + 31) / 32, Format.toString("% hits in % groups", first.w, first.x))
    let result = Swag.makeSlice(cast([*] LeftHit, bytes.buffer + 16), first.w)
    Slice.sort(result, func(a, b) => a.place.w <=> b.place.w)
    return result
}

// Compares the hits that a trace leaves.
private func compareHits(twins: *ShaderTwins)
{
    let glsl = leftHits(twins.glsl[5].toSlice())
    let swag = leftHits(twins.swag[5].toSlice())
    Swag.require(glsl.count == swag.count)
    var wrong: u32
    for left, i in glsl
    {
        let right  = swag[i]
        let apart  = Swag.abs(cast #bit (Shading.F32x3, left.place.xyz) - cast #bit (Shading.F32x3, right.place.xyz))
        let isSame = left.place.w == right.place.w and
                     Swag.vecAll(left.facing.zw == right.facing.zw) and
                     left.scatter.w == right.scatter.w
        wrong += isSame and Swag.vecAll(apart <= 2e-3) ? 0 : 1
    }

    Swag.require(wrong <= 24, Format.toString("% hits of % differ", wrong, glsl.count))
}

// Compares the light that a trace adds behind the sheets.
private func compareSheets(twins: *ShaderTwins)
{
    var sums: [2] [4] f64
    for language in 2
    {
        let bytes  = language == 0 ? twins.glsl[2].toSlice() : twins.swag[2].toSlice()
        let texels = Swag.makeSlice(cast([*] const Shading.U32x4, bytes.buffer), bytes.count / 16)
        for i in texels.count - 4 * Shading.SheetCells until texels.count - 2 * Shading.SheetCells where i % 2 == 0
        {
            sums[language][3] += texels[i].y
            for lane in 3_u64
            {
                sums[language][lane] += texels[i + 1][lane]
            }
        }
    }

    for i in 4
    {
        Swag.require(Math.abs(sums[0][i] - sums[1][i]) <= 0.001 * sums[0][i], Format.toString("the sum % of the light behind the sheets is % in GLSL, % in Swag", i, sums[0][i], sums[1][i]))
    }
}

// The rays of the probes, in a scene with glass, sheets and emitters or with neither, and the pass that lights their hits. The last
// scene is on the layers of a terrain.
#test
{
    for setup in 3
    {
        let hasTop = setup == 1
        let device = TracedTwins.open(hasTop)
        defer CpuDevice.close(device)
        let traced = TracedTwins.create(device, setup == 2 ? .Terrain : .None)
        for kind in hasTop ? 6_u32 : 3_u32
        {
            // Rich, rich with the emitters for the image and the cache, plain, then the light of the hits of the two, and a trace that leaves them.
            let isDiffuse = kind == 2 or kind == 4
            let isLight   = kind == 3 or kind == 4
            let isLeft    = kind == 5
            var random: Random.Generator
            var probes    = ProbeScene.create(false, isCentered: true)
            probes.constant.schedule[2] = kind == 1 ? 1 : 0
            probes.constant.schedule[3] = 0

            // The probes of the plain scene have to find their place again.
            probes.constant.schedule[1] = kind == 2 ? ProbeScene.Frame : 12
            var hits: Array!{Shading.U32x4}
            hits.add([0, 1, 1, 0])
            if isLight
            {
                const Wanted: [6] u32 = [1, 3, 5, 7, 12, 0]
                for i in 640_u32
                {
                    let place = cast #bit (Shading.U32x3, cast(Shading.F32x3, [random.nextF32(-3, 3), random.nextF32(0.02, 2), random.nextF32(-3, 3)]))
                    let up    = (random.nextU32() & 0x3FFF) | ((random.nextU32() & 0x1FFF) << 16)
                    let light = SoftGpu.Image.packHalf2x16({random.nextF32(), random.nextF32()})
                    let state = (random.nextU32() & ~31_u32) | (isDiffuse ? 1_u32 : Wanted[i % 6])
                    hits.add([place.x, place.y, place.z, (i * 2) | (i % 5 == 0 ? 0x80000000_u32 : 0)])
                    hits.add([up, up, Shading.TraceNone, Shading.TraceNone])
                    hits.add([light, light, light, state])
                }

                hits[0].w = 640
            }

            let constants: [1] GpuProbeVolume = [probes.constant]
            var twins:     ShaderTwins
            twins.device    = device
            twins.tolerance = 2e-3
            twins.strays    = 48
            twins.records   = 0
            twins.add(constants)
            twins.add(probes.rays.toSlice())
            twins.add(probes.data.toSlice())
            twins.add(probes.schedule.toSlice())
            twins.addEmpty(4096 * 32)
            if isLeft
            {
                hits.resize(1 + 3 * ProbeScene.Listed * ProbeScene.Rays)
            }

            twins.add(hits.toSlice())
            probes.addAtlases(ref twins, ref random)
            for table, i in [6_u32, 7, 8, 2]
            {
                twins.links.add({0, cast(u32, ProbeScene.Atlases + i), table})
            }

            twins.links.add({0, cast(u32, ProbeScene.Schedule), 3})
            twins.skipped = (1 << 2) | (1 << 5)
            let glsl    = GlobalIllumination.traceSource(hasTop, isDiffuse, isLight)
            let shaders = GlobalIllumination.traceShaders(glsl, hasTop, isDiffuse, isLight)
            let groups  = isLight ? cast([3] u32, [20, 1, 1]) : cast([3] u32, [ProbeScene.Rays / 32, ProbeScene.Listed, 1])
            compareProbeTrace(ref twins, shaders, {scene: traced.trace, cache: kind == 1 ? 1 : 0, hits: isLight or isLeft ? 1 : 0}, groups)

            // Rays end on surfaces and in the open, and most bring light back.
            var found, missed, lit, changed: u32
            let texels = cast([*] const Shading.F32x4, twins.swag[1].toSlice().buffer)
            for i in ProbeScene.Listed * ProbeScene.Rays
            {
                let ray = texels[i * 2]
                found   += ray.w > 0 and ray.w < 1e20 ? 1 : 0
                missed  += ray.w > 1e20 ? 1 : 0
                lit     += ray.x > 0.01 ? 1 : 0
                changed += Swag.vecAny(ray != probes.rays[i * 2]) ? 1 : 0
            }

            Swag.require(found > 300 and missed > 200 and lit > 300 and changed > 300, Format.toString("kind %: % hits, % misses, % with light, % changed", kind, found, missed, lit, changed))
            if isLeft
            {
                compareHits(ref twins)
            }

            if not isLight and not isDiffuse
            {
                compareSheets(ref twins)
            }
        }
    }
}
