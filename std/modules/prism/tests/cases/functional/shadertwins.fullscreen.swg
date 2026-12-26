#global internal

using Core, Core.Math

private const Size = 16_u32

private func scene()->Array!{Vector4}
{
    var result: #returntype
    for i in Size * Size
    {
        let x = cast(f32, i % Size)
        let y = cast(f32, i / Size)
        result.add({x * 0.21 * (1 + y * 0.1), y * 0.4, x * y * 0.03, i % 5 == 0 ? 0.0_f32 : 0.25 + 0.05 * (x - 0.5 * y)})
    }

    return result
}

private func scaled(factor: f32)->Array!{Vector4}
{
    var result = scene()
    for ref color in result
    {
        deref color = color * factor
    }

    return result
}

// The copy of the scene behind the glass, and the one of the light of the history.
#test
{
    for isLit in [false, true]
    {
        var twins: ShaderTwins
        twins.tolerance = 1e-5
        twins.addTexture(Size, Size, .Rgba32Float, scene().toSlice())
        twins.addTexture(Size, Size, .Rgba32Float, scaled(0.5).toSlice())
        twins.draw!{Shading.CopyPush}({desc: Renderer.copyDesc()}, {background: [0.1, 0.2, 0.3, 1], motion: isLit ? 1_u32 : 0}, func(push, tables)
        {
            push.source  = tables[0]
            push.sampler = tables[2]
            push.motion  = push.motion ? tables[1] : 0
        })
    }
}

// The output pass with each curve, alone, then with every effect.
#test
{
    var bloom: Array!{Shading.F32x4}
    var local: Array!{Shading.F32x4}
    for i in 128
    {
        bloom.add([cast(f32, i % 13) * 0.05, cast(f32, i % 7) * 0.1, 0.02 * cast(f32, i % 11), 1])
        local.add([1 + 0.1 * cast(f32, i % 5), 0.5, cast(f32, i % 3) * 0.2, 1])
    }

    var exposure: [8] f32
    for i in 8
    {
        exposure[i] = 0.5 + 0.25 * cast(f32, i)
    }

    for mapper in [ToneMapper.PbrNeutral, .Aces, .Clamp, .Agx, .AgxPunchy]
    {
        for isFull in [false, true]
        {
            var twins: ShaderTwins
            twins.tolerance = 1.0 / 512
            twins.add(bloom.toSlice())
            twins.add(exposure)
            twins.add(local.toSlice())
            twins.addTexture(Size, Size, .Rgba32Float, scene().toSlice())
            let tone = packToneAndGrain(mapper, isFull ? 0.65_f32 : 0, 7)
            var push = Shading.TonemapPush{background: [0.1, 0.4, 0.7, 1], toneAndGrain: tone}
            if isFull
            {
                push.bloomLevels  = 3
                push.localGrid    = [4, 4]
                push.post         = [0.3, 8, 8, 0.2]
                push.contrast     = packPair(0.4, 0)
                push.sourceWidth  = 8
                push.sourceHeight = 8
                push.spacing      = 2
                push.shadowRange  = 0.2
                push.effects      = displayEffects(.Rgba8, 1.5, 3.25)
                push.grade        = [packPair(1.1, 0.9), packPair(1, 1), packPair(0.9, 1.1), packPair(1.2, 1), packPair(1, 1.1), packPair(1, 0.9), packPair(0, 0), packPair(0, 0)]
            }

            twins.draw!{Shading.TonemapPush}({desc: Renderer.toneMapDesc()}, push, func(push, tables)
            {
                push.source  = tables[3]
                push.sampler = tables[4]
                if push.bloomLevels
                {
                    push.bloom    = tables[0]
                    push.exposure = tables[1]
                    push.local    = tables[2]
                }
            })
        }
    }
}

// Two stops at the corner give one quarter of the center radiance. Equal sensor radii
// transmit equally on a wide frame, and the falloff leaves coverage alone.
#test
{
    const Width  = 65_u32
    const Height = 33_u32
    const Center = Width / 2 + Width * (Height / 2)
    var radiance: Array!{Shading.F32x4}
    for Width * Height
    {
        radiance.add([0.5, 0.5, 0.5, 1])
    }

    var twins: ShaderTwins
    twins.tolerance = 1e-4
    twins.addTexture(Width, Height, .Rgba32Float, radiance.toSlice())
    let push = Shading.TonemapPush{toneAndGrain: packToneAndGrain(.Clamp), effects: displayEffects(.Rgba16Float, 2)}
    twins.draw!{Shading.TonemapPush}({desc: Renderer.toneMapDesc(), width: Width, height: Height}, push, func(push, tables)
    {
        push.source  = tables[0]
        push.sampler = tables[1]
    })

    let pixels = cast([*] const Vector4, twins.swag[0].toSlice().buffer)
    let angle  = Math.atan(Math.sqrt(64.0_f32 * 64 + 32 * 32) / Math.sqrt(65.0_f32 * 65 + 33 * 33))
    let corner = 0.5 * Math.pow(Math.cos(angle), 4)
    Swag.require(Math.abs(pixels[Center].x - (1.055 * Math.pow(0.5_f32, 1.0 / 2.4) - 0.055)) < 0.001)
    Swag.require(Math.abs(pixels[0].x - (1.055 * Math.pow(corner, 1.0 / 2.4) - 0.055)) < 0.001)
    Swag.require(pixels[0] == pixels[Width - 1] and pixels[0] == pixels[Width * Height - 1])
    Swag.require(pixels[Center + 12] == pixels[Center + 12 * Width])
    Swag.require(pixels[0].w == 1 and pixels[Center].w == 1)
}

// Linear ramps show the subpixel magnification in both directions. The uncovered border
// still shows the background, and a displaced tap cannot introduce a dark fringe there.
#test
{
    const Width  = 65_u32
    const Height = 33_u32
    const Row    = Width * (Height / 2)
    const Edge   = 60_u32
    const Amount = 8.0_f32
    var radiance: Array!{Shading.F32x4}
    for Height
    {
        for x in Width
        {
            let coverage = x < Edge ? 1.0_f32 : 0
            let gray     = (0.125_f32 + cast(f32, x) / 128) * coverage
            radiance.add([gray, gray, gray, coverage])
        }
    }

    var twins: ShaderTwins
    twins.tolerance = 1e-4
    twins.addTexture(Width, Height, .Rgba32Float, radiance.toSlice())
    let push = Shading.TonemapPush{background: [0.125, 0.25, 0.375, 0.5], toneAndGrain: packToneAndGrain(.Clamp),
                                   effects: displayEffects(.Rgba16Float, 0, Amount)}
    twins.draw!{Shading.TonemapPush}({desc: Renderer.toneMapDesc(), width: Width, height: Height}, push, func(push, tables)
    {
        push.source  = tables[0]
        push.sampler = tables[1]
    })

    func encodedRamp(x: f32)->f32 => 1.055 * Math.pow(0.125_f32 + x / 128, 1.0 / 2.4) - 0.055

    let pixels = cast([*] const Vector4, twins.swag[0].toSlice().buffer)
    let center = pixels[Row + Width / 2]
    Swag.require(center.x == center.y and center.z == center.y)
    for x in [12_u32, 52]
    {
        let pixel = pixels[Row + x]
        let shift = Amount * (cast(f32, 2 * x + 1) - Width) / Math.sqrt(cast(f32, Width * Width + Height * Height))
        Swag.require(Math.abs(pixel.x - encodedRamp(cast(f32, x) - shift)) < 0.0002)
        Swag.require(Math.abs(pixel.y - encodedRamp(cast(f32, x))) < 0.0002)
        Swag.require(Math.abs(pixel.z - encodedRamp(cast(f32, x) + shift)) < 0.0002)
    }

    let silhouette = pixels[Row + Edge - 1]
    Swag.require(silhouette.z == silhouette.y and silhouette.w == 1)
    Swag.require(pixels[Row + Edge] == Vector4{0.125, 0.25, 0.375, 0.5})
}

// Grain changes the midtones each frame while preserving the luma of the flat field on average.
#test
{
    const Width  = 64_u32
    const Height = 32_u32
    var radiance: Array!{Shading.F32x4}
    for Height
    {
        for x in Width
        {
            let alpha = x < 8 ? 0.0_f32 : 1
            let gray  = x >= 56 ? 1.0_f32 : 0.25
            let light = x < 16 ? 0.0_f32 : gray
            radiance.add([light, light, light, alpha])
        }
    }

    func drawGrain(texels: [..] const Shading.F32x4, strength: f32, frame: u64)->Array!{Vector4}
    {
        var twins: ShaderTwins
        twins.tolerance = 1e-4
        twins.addTexture(Width, Height, .Rgba32Float, texels)
        let push = Shading.TonemapPush{background: [0.125, 0.25, 0.375, 0.5], toneAndGrain: packToneAndGrain(.Clamp, strength, frame)}
        twins.draw!{Shading.TonemapPush}({desc: Renderer.toneMapDesc(), width: Width, height: Height}, push, func(push, tables)
        {
            push.source  = tables[0]
            push.sampler = tables[1]
        })

        let data = cast([*] const Vector4, twins.swag[0].toSlice().buffer)
        var pixels: Array!{Vector4}
        pixels.add(Swag.makeSlice(data, Width * Height))
        return pixels
    }

    let plain  = drawGrain(radiance.toSlice(), 0, 7)
    let first  = drawGrain(radiance.toSlice(), 1, 7)
    let second = drawGrain(radiance.toSlice(), 1, 8)
    var total, variation: f32
    var changed, midtones: u32
    for i in Width * Height
    {
        let sample = first[i]
        let x      = i % Width
        if x < 16 or x >= 56
        {
            Swag.require(sample == plain[i] and sample == second[i])
            continue
        }

        let delta = sample.x - plain[i].x
        total     += delta
        variation += Math.abs(delta)
        midtones  += 1
        if sample != second[i]
        {
            changed += 1
        }

        Swag.require(sample.x == sample.y and sample.x == sample.z and sample.w == plain[i].w)
    }

    Swag.require(changed > midtones * 3 / 4)
    Swag.require(Math.abs(total / cast(f32, midtones)) < 0.006)
    Swag.require(variation / cast(f32, midtones) > 0.015)
}

// The sharpening, and the halved scene that the post-processing reads.
#test
{
    for strength in [0.0_f32, 0.4, 1]
    {
        var twins: ShaderTwins
        twins.tolerance = 1e-5
        twins.addTexture(Size, Size, .Rgba32Float, scene().toSlice())
        twins.draw!{Shading.SharpenPush}({desc: Upscaler.sharpenDesc(Renderer.FullScreenShader)}, {settings: [strength, 0, 0, 0]}, func(push, tables)
        {
            push.source  = tables[0]
            push.sampler = tables[1]
        })
    }

    var halved: ShaderTwins
    halved.tolerance = 1e-5
    halved.addTexture(Size, Size, .Rgba32Float, scene().toSlice())
    halved.draw!{Shading.PostSourcePush}({desc: PostProcess.sourceDesc(), width: Size / 2, height: Size / 2}, {}, func(push, tables)
    {
        push.source  = tables[0]
        push.sampler = tables[1]
    })
}

// The depth of the G-buffer, and each view of the screen-space results.
#test
{
    var depths: Array!{f32}
    for i in Size * Size
    {
        depths.add(cast(f32, i) / (Size * Size))
    }

    var copied: ShaderTwins
    copied.addTexture(Size, Size, .R32Float, depths.toSlice())
    copied.draw!{Shading.DepthCopyPush}({desc: ScreenSpaceLighting.depthCopyDesc(Renderer.FullScreenShader, ScreenSpaceLighting.source(ScreenSpaceLighting.DepthCopySource))}, {}, func(push, tables)
    {
        push.depth = tables[0]
    })
    let shown = cast([*] const f32, copied.swag[1].toSlice().buffer)
    Swag.require(shown[5] == depths[5] and shown[200] == depths[200])

    for mode in 9_u32
    {
        var twins: ShaderTwins
        twins.tolerance = 1e-5
        twins.addTexture(Size, Size, .Rgba32Float, scaled(0.3).toSlice())
        twins.draw!{Shading.DebugViewPush}({desc: ScreenSpaceLighting.debugDesc(Renderer.FullScreenShader, ScreenSpaceLighting.source(ScreenSpaceLighting.DebugSource))}, {mode: mode, exposure: 1.5, size: [Size, Size], range: 2}, func(push, tables)
        {
            push.source  = tables[0]
            push.nearest = tables[1]
        })
    }
}

// A view placed in a rectangle of the target.
#test
{
    var twins: ShaderTwins
    twins.tolerance = 1e-5
    twins.addTexture(Size, Size, .Rgba32Float, scene().toSlice())
    twins.draw!{Shading.ComposePush}({desc: Renderer.compositionDesc(), vertices: 6}, {region: [-0.6, -0.4, 1.1, 0.9]}, func(push, tables)
    {
        push.source  = tables[0]
        push.sampler = tables[1]
    })
}

// The layers of the transparent surfaces: none, one, then two over the others.
#test
{
    var layers: Array!{Shading.AlphaLayers}
    for i in Size * Size
    {
        let key = 0x3F00_0000_0000_0000_u64 + (cast(u64, 300 + i * 5) << 29) + 0x0F_30_80_20 + i * 0x01_03_05
        switch i % 3
        {
        case 0:  layers.add({Shading.EmptyAlphaLayer, Shading.EmptyAlphaLayer})
        case 1:  layers.add({key, Shading.EmptyAlphaLayer})
        default: layers.add({key, key + 0x0010_0000_0000_1234})
        }
    }

    var twins: ShaderTwins
    twins.tolerance = 1e-5
    twins.add(layers.toSlice())
    twins.addTexture(Size, Size, .Rgba32Float, scene().toSlice())
    twins.addTexture(Size, Size, .Rgba32Float, scaled(0.1).toSlice())
    let shaders = Renderer.alphaShaders()
    twins.draw!{Shading.AlphaResolvePush}({desc: Renderer.alphaResolveDesc(shaders.resolveVertex, shaders.resolveFragment), vertices: 6}, {region: [2, 1, 13, 15], size: [Size, Size]}, func(push, tables)
    {
        push.layers       = tables[0]
        push.weights      = tables[1]
        push.opticalDepth = tables[2]
        push.sampler      = tables[3]
    })
}

// Covers a part of each pixel along an edge.
private const EdgeVertex = """

    #version 450
    void main()
    {
        const vec2 corners[3] = vec2[](vec2(-1.0), vec2(1.0, -0.35), vec2(-1.0, 1.0));
        gl_Position = vec4(corners[gl_VertexIndex], 0.0, 1.0);
    }

    """

private const EdgeFragment = """

    #version 450
    layout(location = 0) out vec4 fragment;
    void main() { fragment = vec4(gl_FragCoord.x, 0.4, gl_FragCoord.y * 2.0, 0.8); }

    """

// The resolve of a target of four samples.
#test
{
    var twins: ShaderTwins
    twins.tolerance = 1e-3
    for language in [ShaderLanguage.Glsl, .Swag]
    {
        let device = expect CpuDevice.open({cacheDirectory: testShaderDirectory(), checkShaders: true, shaderLanguage: language})
        defer CpuDevice.close(device)
        let gpu:      IDevice = device
        let readback: ITargetTexelReadback = device
        let resolve = expect gpu.createPipeline(Renderer.resolveDesc())
        let target  = expect gpu.createTarget({width: Size, height: Size, samples: 4, format: .Rgba16Float, sampled: true, resolve: resolve})
        Swag.require((expect gpu.targetDesc(target)).samples == 4)
        var list: CommandList
        list.beginPass(target, {})
        list.setPipeline(expect gpu.createPipeline({shaders: {EdgeVertex, EdgeFragment, name: "test.EdgeFragment"},
                                                    cullMode: .None,
                                                    depthTest: false,
                                                    attachments: {color: .Rgba16Float, samples: 4}}))
        list.draw(3)
        list.endPass()
        discard expect submitList(gpu, ref list)
        twins.keepTexels(expect readback.readTargetTexels(target), .Rgba16Float, language == .Swag)
    }

    twins.compareRuns()
    var partial: u32
    let texels = cast([*] const Vector4, twins.swag[0].toSlice().buffer)
    for i in Size * Size
    {
        partial += texels[i].w > 0 and texels[i].w < 0.7 ? 1 : 0
    }

    Swag.require(partial > 5)
}
