#global internal

using Core

// What the passes of the emissive light read and write, in the order of the descriptors of [[StageTrial.run]].
private enum EmissiveTable: u32
{
    Surfaces
    LastSurfaces
    Reservoirs
    LastReservoirs
    Materials
    Light
    LastPast
    Past
    Radiance
    Depth
    Normals
    Reflectance
}

private const Width  = ScreenScene.Width
private const Height = ScreenScene.Height
private const Pixels = cast(u64, Width) * Height

#[Swag.NoCopy]
private struct EmissiveInputs
{
    traced:      TracedTrial
    scene:       ScreenScene
    reflectance: Array!{Shading.F32x4}
    buffers:     [9] Array!{u8}
}

impl EmissiveInputs
{
    private func create(device: *CpuDevice, isStill: bool)->EmissiveInputs
    {
        var result = EmissiveInputs{traced: TracedTrial.create(device, .Panels), scene: ScreenScene.create()}
        var random: Random.Generator
        for i in Pixels
        {
            // Some surfaces do not tell their whole material, and need a ray of the camera.
            result.scene.normals[i].w = random.nextF32() < 0.9 ? 0.0_f32 : 0.5
            result.reflectance.add([random.nextF32(), random.nextF32(), random.nextF32(), random.nextF32() < 0.9 ? 1.0_f32 : 0.5])
        }

        // The rays of the camera and the reprojection use the view of the G-buffer.
        var frame = cast([*] const Shading.TraceFrame, cast(*const void, ref result.traced.renderer.rayScene.frame))[0]
        frame.viewProjection         = result.scene.view.viewProjection
        frame.inverseViewProjection  = result.scene.view.inverseViewProjection
        frame.previousViewProjection = isStill ? result.scene.view.viewProjection : result.scene.view.previousViewProjection
        frame.cameraPosition         = result.scene.view.camera
        frame.jitterStep             = isStill ? cast(Shading.F32x2, [0, 0]) : [0.2, -0.1]
        result.traced.trace.world.w  = result.traced.buffer([frame])

        const Bytes: [9] u64 = [16, 16, 16, 16, 16, 4, 8, 8, 16]
        for ref buffer, i in result.buffers
        {
            buffer.resize(Pixels * Bytes[i])
            buffer.fill(0)
        }

        return result
    }

    // Runs a pass, requires what it is for, and keeps what it writes for the next ones.
    private mtd run(pass, frame: u32, hasGBuffer: bool)
    {
        var trial: StageTrial
        trial.device    = .traced.device
        for ref buffer in .buffers
        {
            trial.add(buffer.toSlice())
        }

        trial.addTexture(Width, Height, .R32Float, .scene.depth.toSlice())
        trial.addTexture(Width, Height, .Rgba32Float, .scene.normals.toSlice())
        trial.addTexture(Width, Height, .Rgba32Float, .reflectance.toSlice())

        const Written: [3] u32 = [0b10101, 0b100000, 0b110000000]
        let trace        = ref .traced.trace
        let gpu: IDevice = .traced.device
        let push         = Shading.EmissivePush{scene: deref trace, params: [Width, Height, frame, 0], extra: [0, 0, 0, pass == 0 and hasGBuffer ? Width | (Height << 16) : 0], previousSize: [Width, Height]}
        trial.run!{Shading.EmissivePush}(EmissiveLighting.pipelineDesc(gpu, pass).shaders, push, func|pass|(push: *Shading.EmissivePush, tables: [..] const u32)
        {
            func at(tables: [..] const u32, table: EmissiveTable)->u32 => tables[cast(u32, table)]
            push.tables    = [at(tables, .Surfaces), at(tables, .LastSurfaces), at(tables, .LastReservoirs), 0]
            push.params.w  = at(tables, .Reservoirs)
            push.materials = at(tables, .Materials)
            if pass == 0
            {
                push.extra = [at(tables, .Depth), at(tables, .Normals), at(tables, .Reflectance), push.extra.w]
            }
            else
            {
                push.extra = [at(tables, .LastPast), at(tables, .Past), at(tables, .Light), 0]
            }

            if pass == 1
            {
                push.tables = [push.tables.x, at(tables, .Light), at(tables, .Reservoirs), 0]
            }

            if pass == 2
            {
                push.tables.z = at(tables, .Radiance)
            }
        }, [pass == 1 ? Width / 16 : Width / 8, Height / 8, 1])
        switch pass
        {
        case 0:
            requireSurfaces(ref trial)
            requireReservoirs(ref trial, frame)

        case 1:
            requireLight(ref trial)

        default:
            requirePast(ref trial)
        }

        for i in 9_u64 where (Written[pass] >> cast(u32, i)) & 1 != 0
        {
            .buffers[i].clear()
            .buffers[i].add(trial.results[i].toSlice())
        }
    }

    // Starts the next frame: what this one wrote becomes the past.
    private mtd advance()
    {
        const Pairs: [3] [2] EmissiveTable = [[.Surfaces, .LastSurfaces], [.Reservoirs, .LastReservoirs], [.Past, .LastPast]]
        for pair in Pairs
        {
            let last = ref .buffers[cast(u64, pair[1])]
            last.clear()
            last.add(.buffers[cast(u64, pair[0])].toSlice())
        }
    }
}

private func rows!{T}(trial: *const StageTrial, table: EmissiveTable)->[..] const T
{
    let bytes = trial.results[cast(u64, table)].toSlice()
    return Swag.makeSlice(cast([*] const T, bytes.buffer), bytes.count / #sizeof(T))
}

private func requireSurfaces(trial: *StageTrial)
{
    var found: u32
    for surface in rows!{Shading.U32x4}(trial, .Surfaces)
    {
        found += surface.w != 0x80008000 ? 1 : 0
    }

    Swag.require(found > 1500, Format.toString("% surfaces", found))
}

private func unpackHalves(word: u32)->Shading.F32x2 => [Gpu.halfToFloat(cast(u16, word & 0xFFFF)), Gpu.halfToFloat(cast(u16, word >> 16))]

private func requireReservoirs(trial: *StageTrial, frame: u32)
{
    var chosen, longer: u32
    for sample in rows!{Shading.U32x4}(trial, .Reservoirs)
    {
        chosen += (sample.x & 0x3FFFFF) != 0x3FFFFF and sample.z != 0 ? 1 : 0
        longer += (sample.x >> 22) > 2 ? 1 : 0
        let share = cast #bit (Shading.F32x2, sample.zw)
        Swag.require(Swag.vecAll(share == share), "the weight of a reservoir is not a number")
    }

    // A pixel draws in one frame of two, so the third one is the first to add to a pixel at rest.
    Swag.require(chosen > 500 and (frame != 2 or longer > 100), Format.toString("% reservoirs have a light, % a past", chosen, longer))
}

private func requireLight(trial: *StageTrial)
{
    var lit: u32
    for light in rows!{u32}(trial, .Light)
    {
        lit += Shading.unpackLight(light).x > 0.001 ? 1 : 0
    }

    Swag.require(lit > 300, Format.toString("% pixels have light", lit))
}

private func requirePast(trial: *StageTrial)
{
    var kept: u32
    for past in rows!{Shading.U32x2}(trial, .Past)
    {
        kept += unpackHalves(past.y).y >= 1 ? 1 : 0
    }

    Swag.require(kept > 1000, Format.toString("% pixels have a past", kept))
}

// The three passes of the emissive light over a few frames, on the surfaces that the rays of the camera find and on those of a
// G-buffer.
#test
{
    for kind in 4_u32
    {
        let device = TracedTrial.open(kind & 1 != 0)
        defer CpuDevice.close(device)
        var inputs = EmissiveInputs.create(device, kind & 1 != 0)
        Swag.require(inputs.traced.renderer.rayScene.frame.counts[0] != 0)
        for frame in 3_u32
        {
            for pass in 3_u32
            {
                inputs.run(pass, frame, kind >= 2)
            }

            inputs.advance()
        }
    }
}
