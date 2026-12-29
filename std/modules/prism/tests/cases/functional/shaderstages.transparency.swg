#global internal

using Core, Core.Math

private const Width  = 96_u32
private const Height = 72_u32

private func byteOf(bits, index: u32)->f32 => cast(f32, cast #bit (s8, cast(u8, (bits >> (index * 8)) & 0xFF))) / 127

// Returns the light of a reflection, or the direction that is blocked, from the low bits of a word.
private func decodeLight(bits: u32, isReflected: bool)->Shading.F32x3
{
    return isReflected ? Shading.unpackTransparentEmission(bits).xyz : [byteOf(bits, 0), byteOf(bits, 1), byteOf(bits, 2)]
}

// Tells whether two packed lights are close: a reflection has five bits for each color, and a direction seven.
private func isLightClose(left, right: f32, isReflected: bool)->bool
{
    let a = decodeLight(cast #bit (u32, Math.abs(left)), isReflected)
    let b = decodeLight(cast #bit (u32, Math.abs(right)), isReflected)
    return Swag.vecAll(Swag.abs(a - b) <= Swag.max(Swag.max(Swag.abs(a), Swag.abs(b)), 0.2) * 0.07)
}

// The visibility of the two blended surfaces that each cell sees first, in each shader mode.
#test
{
    let device = TracedTrial.open(true)
    defer CpuDevice.close(device)
    var traced = TracedTrial.create(device, .Stacks)
    let scene = ref traced.renderer.rayScene
    for mode in [Shading.TransparentVisibilityMode.Emissive, .Metallic, .Diffuse]
    {
        if mode == .Metallic
        {
            scene.frame.counts.x = 0
            expect scene.writeFrame(device, scene.frame.top)
        }
        else if mode == .Diffuse
        {
            for index in scene.materials.count
            {
                var material = scene.materials[index]
                if material.flags & RayScene.BlendedFlag and material.surface.x >= 1
                {
                    material.surface.x = 0
                    scene.replaceTracedMaterial(cast(u32, index), material)
                }
            }

            expect scene.writeMaterials(device)
        }

        Swag.require(TransparentVisibilityPass.modeOf(scene) == mode)
        for kind in 2_u32
        {
            var trial: StageTrial
            trial.device = device
            trial.addImage(2 * Width, Height, .Rgba32Float)
            let push = Shading.TransparentVisibilityPush{scene: traced.trace, reach: 0.8, low: 1 | (2 << 16), high: Width | ((Height - 1) << 16), size: [Width, Height], frame: 7, flags: kind == 0 ? 0_u32 : 3}
            trial.run!{Shading.TransparentVisibilityPush}(TransparentVisibilityPass.pipelineDesc(mode).shaders, push, func(push: *Shading.TransparentVisibilityPush, tables: [..] const u32)
            {
                push.destination = tables[0]
            }, [Width / 8, Height / 8, 1])

            let cells = cast([*] const Shading.F32x4, trial.results[0].toSlice().buffer)
            var fronts, rears, metals, lit, partial: u32
            for i in 2 * Width * Height
            {
                let a           = cells[i]
                let isReflected = a.x < 0
                let isRear      = i % (2 * Width) >= Width
                let visibility  = isReflected ? -1 - a.x : a.x
                fronts  += a.y > 0 and not isRear ? 1 : 0
                rears   += a.y > 0 and isRear ? 1 : 0
                metals  += isReflected ? 1 : 0
                lit     += isReflected and decodeLight(cast #bit (u32, a.w), true).x > 0.05 ? 1 : 0
                partial += visibility > 0.02 and visibility < 0.98 ? 1 : 0
            }

            let seen = Format.toString("% fronts, % rears, % metals, % with an emitter, % between", fronts, rears, metals, lit, partial)
            Swag.require(fronts > 500 and rears > 100 and partial > 50, seen)
            Swag.require(mode == .Diffuse ? metals == 0 : metals > 100, seen)
            Swag.require(mode == .Emissive ? lit > 20 : lit == 0, seen)
        }
    }
}

// The filter of that visibility over the cells and the frames.
#test
{
    const Names: [4] f32 = [3, 8388700, 77, -12]
    var random: Random.Generator
    for kind in 4_u32
    {
        // Without another frame, with the first one, with a past, and with that of an orthographic view.
        var source, past: Array!{Shading.F32x4}
        var names:        Array!{Shading.F32x2}
        for i in 2 * Width * Height
        {
            // The placements cover patches, so that the neighbors agree.
            let isRear      = i % (2 * Width) >= Width
            let patch       = ((i % Width) / 7 + i / (2 * Width) / 5 + (isRear ? 1_u32 : 0)) % 5
            let isReflected = patch == 2
            let light       = isReflected ? (random.nextU32() & 0xF07FFF) | ((13 + random.nextU32() % 4) << 15) : random.nextU32() & 0x3F3F3F
            let bits        = light | ((random.nextU32() % 3) << 24)
            let visibility  = random.nextF32()
            if patch == 4
            {
                source.add([1, 0, 0, 0])
                continue
            }

            source.add([isReflected ? -1 - visibility : visibility, 1 + patch * 0.5 + random.nextF32(0, 0.1), Names[patch], cast #bit (f32, bits)])
        }

        for i in Width * Height
        {
            var texel: Shading.F32x4 = [0, 0, 0, 0]
            var name:  Shading.F32x2 = [0, 0]
            for lane in 2_u64
            {
                let now         = source[(i / Width) * 2 * Width + i % Width + lane * Width]
                let isReflected = now.x < 0
                let light       = isReflected ? (random.nextU32() & 0xF07FFF) | (14 << 15) : random.nextU32() & 0x3F3F3F
                let packed      = cast #bit (f32, light | ((1 + random.nextU32() % 126) << 24))
                texel[lane * 2]     = isReflected ? -packed : packed
                texel[lane * 2 + 1] = now.y + random.nextF32(-0.03, 0.03)
                name[lane]          = random.nextF32() < 0.9 ? now.z : 5
            }

            past.add(i % 9 == 0 ? cast(Shading.F32x4, [texel.z, texel.w, texel.x, texel.y]) : texel)
            names.add(i % 9 == 0 ? cast(Shading.F32x2, [name.y, name.x]) : name)
        }

        var trial: StageTrial
        trial.addTexture(2 * Width, Height, .Rgba32Float, source.toSlice())
        trial.addTexture(Width, Height, .Rgba32Float, past.toSlice())
        trial.addTexture(Width, Height, .Rg32Float, names.toSlice())
        trial.addImage(Width, Height, .Rgba32Float)
        trial.addImage(Width, Height, .Rg32Float)
        let isFlat = kind == 3
        let push   = Shading.TransparentFilterPush{
            clipToPrevious: [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0.006, 0.004, 0, 1]],
            previous: kind >= 2 ? 1 : 0,
            placements: kind >= 1 ? 1 : 0,
            depthScale: isFlat ? 0.2 : 1,
            depthOffset: isFlat ? -1.02 : 0,
            reach: 0.3,
            lens: isFlat ? cast(Shading.F32x4, [0.1, 10, 0.1, 10]) : [0, 0, 0, 0]}
        trial.run!{Shading.TransparentFilterPush}(TransparentVisibilityPass.filterDesc().shaders, push, func(push: *Shading.TransparentFilterPush, tables: [..] const u32)
        {
            push.source             = tables[0]
            push.previous           = push.previous != 0 ? tables[1] : 0
            push.previousPlacements = tables[2]
            push.destination        = tables[3]
            push.placements         = push.placements.exists() ? tables[4] : 0
        }, [Width / 8, Height / 8, 1])

        let cells = cast([*] const Shading.F32x4, trial.results[0].toSlice().buffer)
        var reflections, seen: u32
        for i in 2 * Width * Height
        {
            let packed = cells[i / 2][(i & 1) * 2]
            seen        += cast #bit (u32, Math.abs(packed)) != 0 ? 1 : 0
            reflections += packed < 0 ? 1 : 0
        }

        Swag.require(seen > 2000 and reflections > 1000, Format.toString("% of % receivers, with % reflections", seen, 2 * Width * Height, reflections))
    }
}

// A smaller previous grid still covers the picture. A larger previous grid
// stores the rightmost receiver in a cell outside the current grid's index range.
#test
{
    const Receiver = 42.0_f32
    const NewReceiver = 43.0_f32
    const PreviousSignal = cast #bit (f32, 0x4000007F_u32)
    const CurrentGuide = cast #bit (f32, 0x01000000_u32)
    for grow in [true, false]
    {
        let width  = grow ? 4_u32 : 3_u32
        let height = grow ? 3_u32 : 2_u32
        let oldWidth  = grow ? 3_u32 : 7_u32
        let oldHeight = grow ? 2_u32 : 5_u32
        var source, previous: Array!{Shading.F32x4}
        var names: Array!{Shading.F32x2}
        for y in height
        {
            for x in 2 * width
            {
                let name = x == 0 and y == 0 ? NewReceiver : Receiver
                source.add(x < width ? cast(Shading.F32x4, [0.5, 2, name, CurrentGuide]) : cast(Shading.F32x4, [1, 0, 0, 0]))
            }
        }

        for _ in oldHeight
        {
            for x in oldWidth
            {
                let signal = x >= oldWidth - 2 ? PreviousSignal : cast #bit (f32, 0x40000000_u32)
                previous.add([signal, 2, 0, 0])
                names.add([Receiver, 0])
            }
        }

        var trial: StageTrial
        trial.addTexture(2 * width, height, .Rgba32Float, source.toSlice())
        trial.addTexture(oldWidth, oldHeight, .Rgba32Float, previous.toSlice())
        trial.addTexture(oldWidth, oldHeight, .Rg32Float, names.toSlice())
        trial.addImage(width, height, .Rgba32Float)
        trial.addImage(width, height, .Rg32Float)
        let push = Shading.TransparentFilterPush{clipToPrevious: columnsOf(Matrix4x4.createIdentity()), depthScale: 1, reach: 0.3}
        trial.run!{Shading.TransparentFilterPush}(TransparentVisibilityPass.filterDesc().shaders, push, func(push: *Shading.TransparentFilterPush, tables: [..] const u32)
        {
            push.source             = tables[0]
            push.previous           = tables[1]
            push.previousPlacements = tables[2]
            push.destination        = tables[3]
            push.placements         = tables[4]
        })

        let result = cast([*] const Shading.F32x4, trial.results[0].toSlice().buffer)
        let existing = decodeLight(cast #bit (u32, result[width - 1].x), false)
        let newlySeen = decodeLight(cast #bit (u32, result[0].x), false)
        Swag.require(existing.x > 0.8 and newlySeen.x == 0)
        Swag.require(result[width - 1].y == 2 and result[0].y == 2)
    }
}
