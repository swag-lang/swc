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

// The visibility of the two blended surfaces that each cell sees first.
#test
{
    let device = TracedTwins.open(true)
    defer CpuDevice.close(device)
    let traced = TracedTwins.create(device, .Stacks)
    for kind in 2_u32
    {
        var twins: ShaderTwins
        twins.device  = device
        twins.skipped = 1
        twins.addImage(2 * Width, Height, .Rgba32Float)
        let glsl = TransparentVisibilityPass.traceSource()
        let push = Shading.TransparentVisibilityPush{scene: traced.trace, reach: 0.8, low: 1 | (2 << 16), high: Width | ((Height - 1) << 16), size: [Width, Height], frame: 7, flags: kind == 0 ? 0_u32 : 3}
        twins.compare!{Shading.TransparentVisibilityPush}(TransparentVisibilityPass.pipelineDesc(glsl).shaders, push, func(push: *Shading.TransparentVisibilityPush, tables: [..] const u32)
        {
            push.destination = tables[0]
        }, [Width / 8, Height / 8, 1])

        // Three layers draw their receiver from the bits of the ray.
        let left  = cast([*] const Shading.F32x4, twins.glsl[0].toSlice().buffer)
        let right = cast([*] const Shading.F32x4, twins.swag[0].toSlice().buffer)
        var fronts, rears, metals, lit, partial, others, wrong: u32
        for i in 2 * Width * Height
        {
            let a = left[i]
            let b = right[i]
            let isReflected = a.x < 0
            if a.z != b.z or isReflected != (b.x < 0) or Math.abs(a.y - b.y) > 1e-3
            {
                others += 1
                continue
            }

            let count      = cast #bit (u32, a.w) >> 24
            let isRear     = i % (2 * Width) >= Width
            let visibility = isReflected ? -1 - a.x : a.x
            wrong += Math.abs(a.x - b.x) > 1e-2 or
                     count != cast #bit (u32, b.w) >> 24 or
                     not isLightClose(a.w, b.w, isReflected) ? 1 : 0
            fronts  += a.y > 0 and not isRear ? 1 : 0
            rears   += a.y > 0 and isRear ? 1 : 0
            metals  += isReflected ? 1 : 0
            lit     += isReflected and decodeLight(cast #bit (u32, a.w), true).x > 0.05 ? 1 : 0
            partial += visibility > 0.02 and visibility < 0.98 ? 1 : 0
        }

        let seen = Format.toString("% fronts, % rears, % metals, % with an emitter, % between", fronts, rears, metals, lit, partial)
        Swag.require(others <= 60 and wrong <= 60, Format.toString("% receivers are others and % have another light, of %", others, wrong, seen))
        Swag.require(fronts > 500 and rears > 100 and metals > 100 and lit > 20 and partial > 50, seen)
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

        var twins: ShaderTwins
        twins.skipped = 1 | (kind == 0 ? 2_u32 : 0)
        twins.addTexture(2 * Width, Height, .Rgba32Float, source.toSlice())
        twins.addTexture(Width, Height, .Rgba32Float, past.toSlice())
        twins.addTexture(Width, Height, .Rg32Float, names.toSlice())
        twins.addImage(Width, Height, .Rgba32Float)
        twins.addImage(Width, Height, .Rg32Float)
        let isFlat = kind == 3
        let glsl   = TransparentVisibilityPass.filterSource()
        let push   = Shading.TransparentFilterPush{
            clipToPrevious: [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [0.006, 0.004, 0, 1]],
            previous: kind >= 2 ? 1 : 0,
            placements: kind >= 1 ? 1 : 0,
            depthScale: isFlat ? 0.2 : 1,
            depthOffset: isFlat ? -1.02 : 0,
            reach: 0.3,
            lens: isFlat ? cast(Shading.F32x4, [0.1, 10, 0.1, 10]) : [0, 0, 0, 0]}
        twins.compare!{Shading.TransparentFilterPush}(TransparentVisibilityPass.filterDesc(glsl).shaders, push, func(push: *Shading.TransparentFilterPush, tables: [..] const u32)
        {
            push.source             = tables[0]
            push.previous           = push.previous != 0 ? tables[1] : 0
            push.previousPlacements = tables[2]
            push.destination        = tables[3]
            push.placements         = push.placements != 0 ? tables[4] : 0
        }, [Width / 8, Height / 8, 1])

        // One part in 125 of visibility is a step of the packed result.
        let left  = cast([*] const Shading.F32x4, twins.glsl[0].toSlice().buffer)
        let right = cast([*] const Shading.F32x4, twins.swag[0].toSlice().buffer)
        var wrong, reflections: u32
        for i in 2 * Width * Height
        {
            let a           = left[i / 2]
            let b           = right[i / 2]
            let lane        = (i & 1) * 2
            let isReflected = a[lane] < 0
            let first       = cast #bit (u32, Math.abs(a[lane])) >> 24
            let second      = cast #bit (u32, Math.abs(b[lane])) >> 24
            let isSame      = isReflected == (b[lane] < 0) and
                              a[lane + 1] == b[lane + 1] and
                              first <= second + 1 and
                              second <= first + 1
            wrong       += isSame and isLightClose(a[lane], b[lane], isReflected) ? 0 : 1
            reflections += isReflected ? 1 : 0
        }

        Swag.require(wrong <= 8 and reflections > 1000, Format.toString("% of % receivers differ, with % reflections", wrong, 2 * Width * Height, reflections))
    }
}
