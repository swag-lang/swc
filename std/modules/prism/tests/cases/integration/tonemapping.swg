#global private

using Core, Core.Math

// Khronos PBR Neutral, as its reference implementation computes it.
func pbrNeutral(color: Vector3)->Vector3
{
    let startCompression: f32 = 0.8 - 0.04
    let desaturation:     f32 = 0.15

    let x      = Math.min(color.x, Math.min(color.y, color.z))
    let offset = x < 0.08 ? x - 6.25 * x * x : 0.04
    var result = color - Vector3{offset, offset, offset}

    let peak = Math.max(result.x, Math.max(result.y, result.z))
    if peak < startCompression
    {
        return result
    }

    let d       = 1 - startCompression
    let newPeak = 1 - d * d / (peak + d - startCompression)
    result = result * (newPeak / peak)

    let g = 1 - 1 / (desaturation * (peak - newPeak) + 1)
    return result * (1 - g) + Vector3{newPeak, newPeak, newPeak} * g
}

// The ACES fit of Stephen Hill, with its matrices written row by row.
func aces(color: Vector3)->Vector3
{
    func fit(x: f32)->f32 => (x * (x + 0.0245786) - 0.000090537) / (x * (0.983729 * x + 0.4329510) + 0.238081)

    let v = Vector3{0.59719 * color.x + 0.35458 * color.y + 0.04823 * color.z,
                    0.07600 * color.x + 0.90834 * color.y + 0.01566 * color.z,
                    0.02840 * color.x + 0.13383 * color.y + 0.83777 * color.z}
    let f = Vector3{fit(v.x), fit(v.y), fit(v.z)}
    return {Math.clamp(1.60475 * f.x - 0.53108 * f.y - 0.07367 * f.z, 0, 1),
            Math.clamp(-0.10208 * f.x + 1.10813 * f.y - 0.00605 * f.z, 0, 1),
            Math.clamp(-0.00327 * f.x - 0.07276 * f.y + 1.07602 * f.z, 0, 1)}
}

// AgX with its default look as Benjamin Wrensch's minimal implementation computes it, with its
// matrices written row by row.
func agx(color: Vector3, punchy = false)->Vector3
{
    const MinEv: f32 = -12.47393
    const MaxEv: f32 = 4.026069

    func curve(value: f32)->f32
    {
        let x  = (Math.clamp(Math.log2(Math.max(value, 1e-10)), MinEv, MaxEv) - MinEv) / (MaxEv - MinEv)
        let x2 = x * x
        let x4 = x2 * x2
        return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232
    }

    func display(value: f32)->f32    => Math.pow(Math.max(value, 0), 2.2)
    func look(value, luma: f32)->f32 => luma + 1.4 * (Math.pow(Math.max(value, 0), 1.35) - luma)

    var v = Vector3{curve(0.842479062253094 * color.x + 0.0784335999999992 * color.y + 0.0792237451477643 * color.z),
                    curve(0.0423282422610123 * color.x + 0.878468636469772 * color.y + 0.0791661274605434 * color.z),
                    curve(0.0423756549057051 * color.x + 0.0784336 * color.y + 0.879142973793104 * color.z)}

    // Blender's Punchy look: an ASC CDL power of 1.35, then a saturation of 1.4 around the
    // luminance of the encoded value before the power.
    if punchy
    {
        let luma = 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
        v = {look(v.x, luma), look(v.y, luma), look(v.z, luma)}
    }

    return {display(1.19687900512017 * v.x - 0.0980208811401368 * v.y - 0.0990297440797205 * v.z),
            display(-0.0528968517574562 * v.x + 1.15190312990417 * v.y - 0.0989611768448433 * v.z),
            display(-0.0529716355144438 * v.x - 0.0980434501171241 * v.y + 1.15107367264116 * v.z)}
}

// Returns the 8-bit sRGB code of the linear value `x`.
func encode(x: f32)->s32
{
    let clamped = Math.clamp(x, 0, 1)
    let encoded = clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * Math.pow(clamped, 1 / 2.4) - 0.055
    return cast(s32, encoded * 255 + 0.5)
}

// A pass that clears its scene color to one value.
struct FillPass
{
    resource: GraphResource
    color:    Vector4
}

impl IRenderPass for FillPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.resource), .color)
        commands.endPass()
    }
}

// The output pass maps a uniform HDR scene color with each tone mapper as the reference formulas
// do, encodes it as sRGB, and shows the background where nothing covers the scene color.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let display  = expect gpu.createTarget({width: 4, height: 4})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)

    // Draws the scene color `color` through the output pass and returns the displayed pixel.
    func show(graph: *RenderGraph, gpu: IDevice, renderer: *const Renderer, display: TargetHandle, color: Vector4, mapper: ToneMapper, effects = 0_u32)->Pixel.Color
    {
        graph.begin()
        let scene  = graph.createTarget("scene", {width: 4, height: 4, format: .Rgba16Float, sampled: true}, descriptors: true)
        let shown  = graph.importTarget("display", display)
        var fill   = FillPass{scene, color}
        var output = ToneMapPass{pipeline: renderer.toneMapPipeline, sceneColor: scene, display: shown, sampler: renderer.clampEntry.index}

        // Use exact display codes so the check does not depend on how the GPU rounds 127.5.
        output.background = {64.0 / 255.0, 128.0 / 255.0, 191.0 / 255.0, 1}
        output.constants.toneAndGrain = packToneAndGrain(mapper)
        output.constants.effects = effects
        graph.write(graph.addPass("fill"), scene)
        let mapped = graph.addPass("output")
        graph.read(mapped, scene)
        graph.write(mapped, shown)

        let recorders: [2] IRenderPass = [ref fill, ref output]
        expect graph.execute(gpu, recorders)
        let image = expect Prism.readTarget(gpu, display)
        return image.pixelColor(1, 1)
    }

    // Requires each channel of `actual` within two codes of the encoded `expected`.
    func requireShown(actual: Pixel.Color, expected: Vector3)
    {
        Swag.require(Math.abs(cast(s32, actual.r) - encode(expected.x)) <= 2)
        Swag.require(Math.abs(cast(s32, actual.g) - encode(expected.y)) <= 2)
        Swag.require(Math.abs(cast(s32, actual.b) - encode(expected.z)) <= 2)
    }

    let colors: [4] Vector3 = [{0.02, 0.03, 0.05}, {0.2, 0.5, 0.7}, {1.5, 0.8, 0.3}, {6, 3, 0.5}]
    for color in colors
    {
        let hdr = Vector4{color.x, color.y, color.z, 1}
        requireShown(show(ref graph, gpu, ref renderer, display, hdr, .PbrNeutral), pbrNeutral(color))
        requireShown(show(ref graph, gpu, ref renderer, display, hdr, .Aces), aces(color))
        requireShown(show(ref graph, gpu, ref renderer, display, hdr, .Clamp), color)
        requireShown(show(ref graph, gpu, ref renderer, display, hdr, .Agx), agx(color))
        requireShown(show(ref graph, gpu, ref renderer, display, hdr, .AgxPunchy), agx(color, true))
    }

    // The Punchy look deepens a dark gray and strengthens the hue of a colored pixel.
    let dark = Vector4{0.05, 0.05, 0.05, 1}
    Swag.require(show(ref graph, gpu, ref renderer, display, dark, .AgxPunchy).r < show(ref graph, gpu, ref renderer, display, dark, .Agx).r)
    let red    = Vector4{0.4, 0.08, 0.04, 1}
    let plain  = show(ref graph, gpu, ref renderer, display, red, .Agx)
    let punchy = show(ref graph, gpu, ref renderer, display, red, .AgxPunchy)
    Swag.require(cast(s32, punchy.r) - cast(s32, punchy.g) > cast(s32, plain.r) - cast(s32, plain.g))

    // A gray ramp of one stop per step, from far below middle gray to well above white, maps
    // through AgX as the reference does and never decreases: shadows lift, and white is reached
    // only past the top of its 16.5-stop range.
    var previous = -1
    for stop in -8 to 3
    {
        let gray  = Math.exp2(cast(f32, stop))
        let shown = show(ref graph, gpu, ref renderer, display, {gray, gray, gray, 1}, .Agx)
        requireShown(shown, agx({gray, gray, gray}))
        Swag.require(cast(s32, shown.r) >= previous)
        previous = shown.r
    }

    Swag.require(previous < 255)

    // Nothing covers the scene color: the background shows as given.
    let empty = show(ref graph, gpu, ref renderer, display, {0, 0, 0, 0}, .PbrNeutral)
    Swag.require(empty.r == 64 and empty.g == 128 and empty.b == 191)

    // The device applies its own sRGB transfer on this attachment. The clear
    // and tone-mapped colors should have the same encoded values as above.
    let srgb = expect gpu.createTarget({width: 4, height: 4, format: .Rgba8Srgb})
    defer gpu.destroyTarget(srgb)
    let effects = displayEffects(.Rgba8Srgb, 0)
    let shaded = show(ref graph, gpu, ref renderer, srgb, {0.02, 0.15, 0.43, 1}, .Clamp, effects)
    requireShown(shaded, {0.02, 0.15, 0.43})
    let clear = show(ref graph, gpu, ref renderer, srgb, {}, .Clamp, effects)
    Swag.require(clear.r == empty.r and clear.g == empty.g and clear.b == empty.b)
}

// The glow falls on the background even when no scene sample covers it. A small positive
// coverage still mixes the exposed foreground into that background in display space.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageBuffers
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let display  = expect gpu.createTarget({width: 4, height: 4, format: .Rgba32Float})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)

    let background = Vector4{0.25, 0.5, 0.75, 0.5}
    let glow       = Vector4{0.25, 0.125, 0.0625, 0}
    let pixels     = Swag.makeSlice(cast([*] const u8, ref glow), #sizeof(Vector4))
    let buffer     = expect gpu.createBuffer(BufferDesc{size: #sizeof(Vector4), usage: .Storage}, pixels)
    defer gpu.destroyBuffer(buffer)
    let glowEntry = expect gpu.createBufferDescriptor(buffer, 0, 0)
    defer gpu.destroyDescriptor(glowEntry)

    func decode(value: f32)->f32        => Math.pow((value + 0.055) / 1.055, 2.4)
    func encodeDisplay(value: f32)->f32 => 1.055 * Math.pow(value, 1 / 2.4) - 0.055

    let backgroundRgb      = [background.x, background.y, background.z]
    let glowRgb            = [glow.x, glow.y, glow.z]
    let amounts:   [2] f32 = [0, 0.125]
    let coverages: [4] f32 = [0, 0.001, 0.5, 1]
    for amount in amounts
    {
        for coverage in coverages
        {
            graph.begin()
            let scene  = graph.createTarget("scene", {width: 4, height: 4, format: .Rgba16Float, sampled: true}, descriptors: true)
            let shown  = graph.importTarget("display", display)
            var fill   = FillPass{scene, {coverage, coverage, coverage, coverage}}
            var output = ToneMapPass{pipeline: renderer.toneMapPipeline, sceneColor: scene, display: shown, sampler: renderer.clampEntry.index}
            output.background = background
            output.constants.toneAndGrain = packToneAndGrain(.Clamp)
            graph.write(graph.addPass("fill"), scene)
            let mapped = graph.addPass("output")
            graph.read(mapped, scene)
            graph.write(mapped, shown)
            if amount > 0
            {
                output.constants.bloom       = glowEntry.index
                output.constants.bloomLevels = 1
                output.constants.post        = [amount, 1, 1, 0]
                graph.read(mapped, graph.importBuffer("constant glow", buffer))
            }

            let recorders: [2] IRenderPass = [ref fill, ref output]
            expect graph.execute(gpu, recorders)
            let readback = expect gpu.readTargetTexels(display)
            let texels   = readback.bytes.toSlice()
            Swag.require(texels.count == 16 * #sizeof(Vector4))
            var actual: Vector4
            Memory.copy(ref actual, texels.buffer, #sizeof(Vector4))
            let actualRgb = [actual.x, actual.y, actual.z]
            for channel in 3
            {
                let halo       = glowRgb[channel] * amount
                let behind     = amount > 0 ? encodeDisplay(decode(backgroundRgb[channel]) + halo) : backgroundRgb[channel]
                let foreground = encodeDisplay(1 - amount + halo)
                let expected   = behind * (1 - coverage) + foreground * coverage
                Swag.require(Math.abs(actualRgb[channel] - expected) < 0.00002)
            }

            Swag.require(Math.abs(actual.w - (background.w * (1 - coverage) + coverage)) < 0.000002)
        }
    }
}


// A fractional display code of bloom on an empty background is shared between
// neighboring integer codes. Floating targets keep the original light level.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not gpu.features().storageBuffers
    {
        reportSkippedCase()
        return
    }

    const Size = 32_u32
    var renderer = expect Renderer.create(gpu, {quality: .Reference, brdfTableSize: 8, brdfTableSamples: 4})
    var graph: RenderGraph
    defer graph.release(gpu)
    let glow = Vector4{5.25, 5.25, 5.25, 0}
    let bytes = Swag.makeSlice(cast([*] const u8, ref glow), #sizeof(Vector4))
    let buffer = expect gpu.createBuffer({size: #sizeof(Vector4), usage: .Storage}, bytes)
    defer gpu.destroyBuffer(buffer)
    let entry = expect gpu.createBufferDescriptor(buffer, 0, 0)
    defer gpu.destroyDescriptor(entry)

    let formats: [3] TextureFormat = [.Rgba8, .Rgb10A2, .Rgba32Float]
    for format in formats
    {
        let display = expect gpu.createTarget({width: Size, height: Size, format: format})
        defer gpu.destroyTarget(display)
        let codes = format == .Rgb10A2 ? 1023.0_f32 : 255.0_f32
        for alpha in [0.0_f32, 1]
        {
            for lit in [false, true]
            {
                graph.begin()
                let source = graph.createTarget("empty scene", {width: Size, height: Size, format: .Rgba16Float, sampled: true}, descriptors: true)
                let shown = graph.importTarget("display", display)
                var fill = FillPass{source, {}}
                var output = ToneMapPass{pipeline: renderer.toneMapPipeline, sceneColor: source, display: shown, sampler: renderer.clampEntry.index}
                output.background = {0, 0, 0, alpha}
                output.constants.toneAndGrain = packToneAndGrain(.Clamp)
                output.constants.effects = displayEffects(format, 0)
                graph.write(graph.addPass("fill"), source)
                let mapped = graph.addPass("output")
                graph.read(mapped, source)
                graph.write(mapped, shown)
                if lit
                {
                    output.constants.bloom = entry.index
                    output.constants.bloomLevels = 1
                    output.constants.post = [1 / (12.92 * codes), 1, 1, 0]
                    graph.read(mapped, graph.importBuffer("constant glow", buffer))
                }

                let recorders: [2] IRenderPass = [ref fill, ref output]
                expect graph.execute(gpu, recorders)
                let read = expect gpu.readTargetTexels(display)
                var sum: f32
                for texel in Size * Size
                {
                    let rgba = Gpu.readTexel(read.format, read.bytes.storage(), texel)
                    let code = rgba[0] * codes
                    Swag.require(rgba[3] == alpha)
                    if not lit
                    {
                        Swag.require(code == 0)
                    }
                    else if format == .Rgba32Float
                    {
                        Swag.require(Math.abs(code - 5.25) < 0.0001)
                    }
                    else if alpha == 0
                    {
                        Swag.require(Math.abs(code - 5) < 0.0001)
                    }
                    else
                    {
                        Swag.require(code >= 4.9999 and code <= 6.0001, Format.toString("uncovered bloom writes display code % in %", code, format))
                    }

                    sum += code
                }

                if lit and alpha == 1
                {
                    let mean = sum / (Size * Size)
                    Swag.require(Math.abs(mean - 5.25) < 0.06, Format.toString("uncovered bloom has mean display code %", mean))
                }
            }
        }
    }

    Swag.require(device.stats().stateMismatches == 0)
}
