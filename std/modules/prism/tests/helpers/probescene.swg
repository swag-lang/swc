#global internal

using Core

// A volume of two cascades whose probes are in every state, with the rays of a frame, for the shaders that update it.
#[Swag.NoCopy]
struct ProbeScene
{
    volume:   ProbeVolume
    constant: Shading.ProbeConstants
    data:     Array!{Shading.U32x4}
    schedule: Array!{Shading.U32x4}
    rays:     Array!{Shading.F32x4}
    listed:   [2] u32
}

impl ProbeScene
{
    const Frame    = 40_u32
    const Rays     = 64_u32
    const Listed   = 40_u32     // Probes that trace every ray in the frame.
    const Partial  = 10_u32     // Those that trace their fixed rays only.
    const Schedule = 64_u64     // Word of the constants that names the schedule buffer.
    const Atlases  = 8_u64

    // `retains` gives the atlas more slots than the active grid has probes, and `isCentered` puts it around the origin.
    func create(retains: bool, isCentered = false, seed = 0_u32)->ProbeScene
    {
        var result: #returntype
        result.volume.counts        = [4, 4, 4]
        result.volume.storageCounts = retains ? cast([3] u32, [6, 5, 6]) : cast([3] u32, [4, 4, 4])
        result.volume.cascadeCount  = 2
        result.volume.raysPerProbe  = Rays
        result.volume.rayBudget     = Listed * Rays + Partial * ProbeVolume.FixedRays
        result.volume.baseSpacing   = 0.5
        result.volume.spacing[0]    = 0.5
        result.volume.spacing[1]    = 1
        result.volume.origins[0]    = isCentered ? cast([3] s32, [-2, -1, -2]) : cast([3] s32, [-3, 1, 7])
        result.volume.origins[1]    = isCentered ? cast([3] s32, [-2, -2, -2]) : cast([3] s32, [-1, -2, 2])
        result.volume.fillConstants(ref result.constant, {intensity: 1.5}, Frame)
        result.constant.schedule[1] = 12
        result.constant.params[3]   = cast #bit (f32, 20_u32)

        var random: Random.Generator
        if seed != 0
        {
            random.seedU32(seed)
        }

        let storage: Shading.S32x3 = cast(Shading.S32x3, result.volume.storageCounts)
        let slots = result.volume.storageCount()
        for slot in slots
        {
            let cascade     = slot / (slots / 2)
            let place       = Shading.probeCoordinate(slot % (slots / 2), cast(Shading.U32x3, result.volume.storageCounts))
            let first: Shading.S32x3 = cast(Shading.S32x3, result.volume.origins[cascade])
            let grid        = first + Shading.probeWrap(cast(Shading.S32x3, place) - first, storage)
            let isElsewhere = random.nextF32() < 0.1
            let key         = cast #bit (Shading.U32x3, grid + (isElsewhere ? 1_s32 : 0_s32)) ^ result.constant.cascades[cascade].scaleKey
            let state       = random.nextF32() < 0.7 ? 1_u32 : random.nextU32() % 4
            let updates     = random.nextU32() % 30
            let offset      = cast #bit (Shading.U32x3, cast(Shading.F32x3, [random.nextF32(-0.1, 0.1), random.nextF32(-0.1, 0.1), slot % 5 == 0 ? 0.0_f32 : 0.05]))
            result.data.add([offset.x, offset.y, offset.z, state])
            result.data.add([key.x, key.y, key.z, updates])
            result.data.add([random.nextU32() % Frame, random.nextU32() % 6, cast #bit (u32, random.nextF32(0, 3)), random.nextU32() % 30])
        }

        // The directional moments, then the two tables of the light behind thin sheets.
        for i in 2 * cast(u64, slots)
        {
            var texel: Shading.U32x4
            for lane in 4_u64 where i % 2 == 0 or lane < 2
            {
                texel[lane] = Gpu.SoftGpu.Image.packHalf2x16({random.nextF32(-0.3, 0.3), random.nextF32(0.4, 1)})
            }

            texel.w = i % 2 == 0 ? texel.w : cast #bit (u32, random.nextF32(-1, 1))
            result.data.add(texel)
        }

        for i in 2_u64 * Shading.SheetCells
        {
            let isAdded = i < Shading.SheetCells
            let key     = 1 + random.nextU32() % 3
            if i % 3 == 0
            {
                result.data.add([0, 0, 0, 0])
                result.data.add([0, 0, 0, 0])
            }
            else if isAdded
            {
                result.data.add([key, random.nextU32() % 8, Frame - 1, 0])
                result.data.add([random.nextU32() % 9000, random.nextU32() % 9000, random.nextU32() % 9000, 0])
            }
            else
            {
                let light = cast #bit (Shading.U32x4, cast(Shading.F32x4, [random.nextF32(), random.nextF32(), random.nextF32(), 0]))
                result.data.add([key, 10 + random.nextU32() % 30, cast #bit (u32, random.nextF32(1, 60)), cast #bit (u32, random.nextF32(1, 6))])
                result.data.add(light)
            }
        }

        result.addSchedule(ref random)
        result.addRays(ref random)
        return result
    }

    // Adds the two atlases, of random light and distances. A volume then names them at [[Atlases]], before their sampler and the data.
    mtd const addAtlases(trial: *StageTrial, random: *Random.Generator)
    {
        var light: Array!{Shading.F32x4}
        let small = .volume.atlasSize(ProbeVolume.IrradianceTexels)
        for _ in cast(u64, small.width) * small.height
        {
            light.add([random.nextF32(), random.nextF32(0, 3), random.nextF32(), 1])
        }

        trial.addTexture(small.width, small.height, .Rgba32Float, light.toSlice())
        let large = .volume.atlasSize(ProbeVolume.VisibilityTexels)
        light.clear()
        for _ in cast(u64, large.width) * large.height
        {
            let distance = random.nextF32(0.3, 2)
            light.add([distance, distance * distance + random.nextF32(0, 0.1), 0, 0])
        }

        trial.addTexture(large.width, large.height, .Rgba32Float, light.toSlice())
    }

    // Lists every third probe for all its rays and others for the fixed ones, then the directions.
    mtd addSchedule(random: *Random.Generator)
    {
        let probes = .volume.probeCount()
        .schedule.resize(6 + (probes + 3) / 4 + Rays)
        .schedule[4] = [random.nextU32() % probes, random.nextU32() % probes, random.nextU32() % probes, 0]
        .schedule[5] = [Listed, Partial, 0, 0]
        for i in Listed + Partial
        {
            let place = i < Listed ? i : probes - 1 - (i - Listed)
            let words = cast([*] u32, .schedule.toSlice().buffer)
            var grid: Shading.S32x3
            words[24 + place] = .constant.activeIndex(i * 2, ref grid)
        }

        for ray in Rays
        {
            let isFixed = ray < ProbeVolume.FixedRays
            let turned  = Shading.probeSphericalFibonacci(isFixed ? ray : ray - ProbeVolume.FixedRays, ProbeVolume.FixedRays)
            .schedule[.schedule.count - Rays + ray] = cast #bit (Shading.U32x4, cast(Shading.F32x4, [turned.x, turned.y, turned.z, 0]))
        }
    }

    // Adds rays that end on a front, on a back, in the open or where they start.
    mtd addRays(random: *Random.Generator)
    {
        for i in Listed * Rays + Partial * ProbeVolume.FixedRays
        {
            // Some probes are mostly inside a wall, and some touch a surface.
            let probe    = i / Rays
            let pick     = random.nextF32()
            let inside   = probe % 5 == 0 ? 0.6_f32 : 0.1_f32
            var distance = random.nextF32(0.02, probe % 3 == 0 ? 0.3 : 3)
            if pick < inside
            {
                distance = -0.2 * distance
            }
            else if pick < inside + 0.1
            {
                distance = 1e28
            }
            else if probe % 7 == 0 and pick > 0.95
            {
                distance = 0
            }

            let isSampled = i % Rays < ProbeVolume.FixedRays and probe % 7 != 0
            let packed    = random.nextU32() & 0x3FFF3FFF
            .rays.add([random.nextF32(), random.nextF32(0, 4), random.nextF32(), distance])
            .rays.add([isSampled ? cast #bit (f32, packed) : random.nextF32(-0.01, 0.03), random.nextF32(), random.nextF32(), random.nextF32()])
        }
    }

    // Gives the buffers of the volume to a comparison: its constants, the rays, the data of the probes and the schedule.
    mtd const addTo(trial: *StageTrial)
    {
        let constants: [1] Shading.ProbeConstants = [.constant]
        trial.add(constants)
        trial.add(.rays.toSlice())
        trial.add(.data.toSlice())
        trial.add(.schedule.toSlice())
        trial.links.add({0, cast(u32, Schedule), 3})
        trial.links.add({0, cast(u32, Atlases + 3), 2})
    }
}
