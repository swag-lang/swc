#global internal

using Core

// What the passes of the emissive light read and write, in the order of the descriptors of [[ShaderTwins.compare]].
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
    traced:      TracedTwins
    scene:       ScreenScene
    reflectance: Array!{Shading.F32x4}
    buffers:     [9] Array!{u8}
}

impl EmissiveInputs
{
    private func create(device: *CpuDevice, isStill: bool)->EmissiveInputs
    {
        var result = EmissiveInputs{traced: TracedTwins.create(device, .Panels), scene: ScreenScene.create()}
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

    // Runs a pass, compares what it writes, and keeps it for the next ones.
    private mtd run(pass, frame: u32, hasGBuffer: bool)
    {
        var twins: ShaderTwins
        twins.device    = .traced.device
        twins.tolerance = 2e-3
        for ref buffer in .buffers
        {
            twins.add(buffer.toSlice())
        }

        twins.addTexture(Width, Height, .R32Float, .scene.depth.toSlice())
        twins.addTexture(Width, Height, .Rgba32Float, .scene.normals.toSlice())
        twins.addTexture(Width, Height, .Rgba32Float, .reflectance.toSlice())

        // The words of these buffers are packed floats: [[compareWords]] compares them.
        const Written: [3] u32 = [0b10101, 0b100000, 0b110000000]
        twins.skipped = pass == 2 ? 0b10000000_u32 : Written[pass]
        twins.strays  = 24
        let trace        = ref .traced.trace
        let gpu: IDevice = .traced.device
        let glsl         = EmissiveLighting.source(pass)
        let push         = Shading.EmissivePush{scene: deref trace, params: [Width, Height, frame, 0], extra: [0, 0, 0, pass == 0 and hasGBuffer ? Width | (Height << 16) : 0], previousSize: [Width, Height]}
        twins.compare!{Shading.EmissivePush}(EmissiveLighting.pipelineDesc(gpu, pass, glsl).shaders, push, func|pass|(push: *Shading.EmissivePush, tables: [..] const u32)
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
            compareSurfaces(ref twins)
            compareReservoirs(ref twins, frame)

        case 1:
            compareLight(ref twins)

        default:
            comparePast(ref twins)
        }

        for i in 9_u64 where (Written[pass] >> cast(u32, i)) & 1 != 0
        {
            .buffers[i].clear()
            .buffers[i].add(twins.glsl[i].toSlice())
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

private func rows!{T}(twins: *const ShaderTwins, isSwag: bool, table: EmissiveTable)->[..] const T
{
    let runs  = isSwag ? ref twins.swag : ref twins.glsl
    let bytes = runs[cast(u64, table)].toSlice()
    return Swag.makeSlice(cast([*] const T, bytes.buffer), bytes.count / #sizeof(T))
}

private func requireFew(wrong: u32, what: string)
{
    Swag.require(wrong <= 24, Format.toString("% %", wrong, what))
}

private func compareSurfaces(twins: *ShaderTwins)
{
    let glsl  = rows!{Shading.U32x4}(twins, false, .Surfaces)
    let swag  = rows!{Shading.U32x4}(twins, true, .Surfaces)
    let left  = rows!{Shading.U32x4}(twins, false, .Materials)
    let other = rows!{Shading.U32x4}(twins, true, .Materials)
    var found, wrong: u32
    for i in Pixels
    {
        let isFound = glsl[i].w != 0x80008000
        let isSame  = isFound == (swag[i].w != 0x80008000)
        found += isFound ? 1 : 0
        if not isSame
        {
            wrong += 1
            continue
        }

        if not isFound
        {
            continue
        }

        let apart  = cast #bit (Shading.F32x3, glsl[i].xyz) - cast #bit (Shading.F32x3, swag[i].xyz)
        let turned = directionOf(glsl[i].w) - directionOf(swag[i].w)
        let tilted = directionOf(left[i].x) - directionOf(other[i].x)
        var near   = Swag.vecLength(apart) < 2e-3 and
                     Swag.vecLength(turned) < 2e-3 and
                     Swag.vecLength(tilted) < 2e-3
        for word in 1_u64 to 2
        {
            let a = unpackHalves(left[i][word])
            let b = unpackHalves(other[i][word])
            near = near and Swag.vecAll(Swag.abs(a - b) < 4e-3)
        }

        near = near and
               Swag.abs(cast(s32, left[i].w & 4095) - cast(s32, other[i].w & 4095)) <= 2 and
               (left[i].w >> 12) == (other[i].w >> 12)
        wrong += near ? 0 : 1
    }

    Swag.require(found > 1500, Format.toString("% surfaces", found))
    requireFew(wrong, "surfaces differ")
}

private func directionOf(packed: u32)->Shading.F32x3
{
    let x = cast(f32, cast #bit (s16, cast(u16, packed & 0xFFFF)))
    let y = cast(f32, cast #bit (s16, cast(u16, packed >> 16)))
    return Shading.unfoldDirection([x / 32767, y / 32767])
}

private func unpackHalves(word: u32)->Shading.F32x2 => [halfToFloat(cast(u16, word & 0xFFFF)), halfToFloat(cast(u16, word >> 16))]

private func compareReservoirs(twins: *ShaderTwins, frame: u32)
{
    let glsl = rows!{Shading.U32x4}(twins, false, .Reservoirs)
    let swag = rows!{Shading.U32x4}(twins, true, .Reservoirs)
    var chosen, longer, wrong: u32
    for i in Pixels
    {
        let a = glsl[i]
        let b = swag[i]
        chosen += (a.x & 0x3FFFFF) != 0x3FFFFF and a.z != 0 ? 1 : 0
        longer += (a.x >> 22) > 2 ? 1 : 0
        let share  = cast #bit (Shading.F32x2, a.zw)
        let other  = cast #bit (Shading.F32x2, b.zw)
        let isNear = a.x == b.x and Swag.vecAll(Swag.abs(share - other) <= Swag.max(Swag.abs(share) * 0.01, 1e-5))
        wrong += isNear ? 0 : 1
    }

    // A pixel draws in one frame of two, so the third one is the first to add to a pixel at rest.
    Swag.require(chosen > 500 and (frame != 2 or longer > 100), Format.toString("% reservoirs have a light, % a past", chosen, longer))

    // A target that is almost zero can turn a choice over.
    Swag.require(wrong <= 48, Format.toString("% reservoirs differ", wrong))
}

private func compareLight(twins: *ShaderTwins)
{
    let glsl = rows!{u32}(twins, false, .Light)
    let swag = rows!{u32}(twins, true, .Light)
    var lit, wrong: u32
    for i in Pixels
    {
        let a = Shading.unpackLight(glsl[i])
        let b = Shading.unpackLight(swag[i])
        lit   += a.x > 0.001 ? 1 : 0
        wrong += Swag.vecLength(a - b) <= Swag.max(Swag.vecLength(a) * 0.02, 1e-3) ? 0 : 1
    }

    Swag.require(lit > 300, Format.toString("% pixels have light", lit))
    requireFew(wrong, "lights differ")
}

private func comparePast(twins: *ShaderTwins)
{
    let glsl = rows!{Shading.U32x2}(twins, false, .Past)
    let swag = rows!{Shading.U32x2}(twins, true, .Past)
    var kept, wrong: u32
    for i in Pixels
    {
        let red    = unpackHalves(glsl[i].x)
        let blue   = unpackHalves(glsl[i].y)
        let others = unpackHalves(swag[i].x)
        let last   = unpackHalves(swag[i].y)
        kept += blue.y >= 1 ? 1 : 0
        let isNear = Swag.vecAll(Swag.abs(red - others) <= Swag.max(Swag.abs(red) * 0.01, 1e-3)) and
                     Swag.vecAll(Swag.abs(blue - last) <= Swag.max(Swag.abs(blue) * 0.01, 1e-3))
        wrong += isNear ? 0 : 1
    }

    Swag.require(kept > 1000, Format.toString("% pixels have a past", kept))
    requireFew(wrong, "past lights differ")
}

// The three passes of the emissive light over a few frames, on the surfaces that the rays of the camera find and on those of a
// G-buffer.
#test
{
    for kind in 4_u32
    {
        let device = TracedTwins.open(kind & 1 != 0)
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
