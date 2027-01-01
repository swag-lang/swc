#global internal
#global namespace Shading

const TonemapCurveMask = 0x7F_u32
const TonemapGradeBit  = 0x80_u32

// The push constants of the output pass.
struct TonemapPush
{
    background:                         F32x4     // Display color shown where nothing was drawn.
    toneAndGrain:                       u32       // Tone curve in bits 0–6, grading in bit 7, grain strength in bits 8–15, frame phase above.
    bloomLevels:                        s32       // Total bloom weight, negative when the bloom result is at quarter resolution.
    opticalShift:                       F32x2     // Offset added to display XY in [-1, 1] to measure from the optical axis.
    bloom, bloomTexel, exposure, local: u32       // Bloom chain, first texel of the final bloom level, exposure state and local map; zero for none.
    post:                               F32x4     // Bloom intensity, negative to add the bloom, source dimensions, then two half floats for saturation.
    contrast:                           u32       // Two half floats for scene contrast, zero for standard local exposure.
    lutTexture:                         u32       // Texture table entry of the sRGB color LUT, or zero when it is off.
    lutControls:                        u32       // 24-bit normalized blend, then the LUT dimension in the high byte.
    spacing:                            f32       // Texels between two cells of the local exposure map.
    source, sampler:                    u32       // Table entries of the resolved scene color.
    shadowRange:                        f32
    grade:                              [8] u32     // Three gain and power pairs per range, then film controls, as pairs of half floats.
    effects:                            u32         // Display format in bits 0–1, dispersion in bits 2–15, vignette coefficient as float16 above.
}

private func saturate(x: F32x3)->F32x3 => clamp(x, splat3(0), splat3(1))

private func power(x: F32x3, y: f32)->F32x3 => Swag.pow(x, splat3(y))

// Khronos PBR Neutral, from the reference implementation of the Khronos 3D Commerce group.
private func toneMapPbrNeutral(linear: F32x3)->F32x3
{
    const StartCompression = 0.8_f32 - 0.04
    const Desaturation     = 0.15_f32
    const Shoulder         = 1.0_f32 - StartCompression
    let x      = Swag.min(linear.x, Swag.min(linear.y, linear.z))
    let offset = x < 0.08 ? x - 6.25 * x * x : 0.04
    var color  = linear - offset
    let peak   = Swag.max(color.x, Swag.max(color.y, color.z))
    if peak < StartCompression
    {
        return color
    }

    let newPeak = 1 - Shoulder * Shoulder / (peak + Shoulder - StartCompression)
    color *= newPeak / peak
    return mix(color, splat3(newPeak), 1 - 1 / (Desaturation * (peak - newPeak) + 1))
}

// ACES filmic curve fitted by Stephen Hill, as in the glTF Sample Viewer.
private func toneMapAces(linear: F32x3)->F32x3
{
    // sRGB to XYZ to D65-to-D60 to AP1 to RRT saturation, and back.
    const Input:  [3] F32x3 = [[0.59719, 0.07600, 0.02840], [0.35458, 0.90834, 0.13383], [0.04823, 0.01566, 0.83777]]
    const Output: [3] F32x3 = [[1.60475, -0.10208, -0.00327], [-0.53108, 1.10813, -0.07276], [-0.07367, -0.00605, 1.07602]]
    let color = Input[0] * linear.x + Input[1] * linear.y + Input[2] * linear.z
    let a     = color * (color + 0.0245786) - 0.000090537
    let b     = color * (color * 0.983729 + 0.4329510) + 0.238081
    let c     = a / b
    return saturate(Output[0] * c.x + Output[1] * c.y + Output[2] * c.z)
}

// AgX of Troy Sobotka with its default look, in the minimal form of Benjamin Wrensch: an inset into a wider gamut, a log2 encoding from
// -12.47 to +4.03 stops around middle gray, a sixth degree fit of the AgX sigmoid, then the outset and the 2.2 display decoding, so the
// result is linear display light like the other curves. Bright saturated colors desaturate toward white as film does, instead of
// skewing in hue.
private func toneMapAgx(linear: F32x3, isPunchy: bool)->F32x3
{
    const Inset: [3] F32x3 = [
        [0.842479062253094, 0.0423282422610123, 0.0423756549057051],
        [0.0784335999999992, 0.878468636469772, 0.0784336],
        [0.0792237451477643, 0.0791661274605434, 0.879142973793104]]
    const Outset: [3] F32x3 = [
        [1.19687900512017, -0.0528968517574562, -0.0529716355144438],
        [-0.0980208811401368, 1.15190312990417, -0.0980434501171241],
        [-0.0990297440797205, -0.0989611768448433, 1.15107367264116]]
    const MinEv = -12.47393_f32
    const MaxEv = 4.026069_f32
    let color = Inset[0] * linear.x + Inset[1] * linear.y + Inset[2] * linear.z
    let stops = clamp(Swag.log2(Swag.max(color, splat3(1e-10))), splat3(MinEv), splat3(MaxEv))
    let x     = (stops - MinEv) / (MaxEv - MinEv)
    let x2    = x * x
    let x4    = x2 * x2
    var curve = x4 * x2 * 15.5 - x4 * x * 40.14 + x4 * 31.96 - x2 * x * 6.868 + x2 * 0.4298 + x * 0.1191 - 0.00232

    // The Punchy look of Blender's AgX: an ASC CDL power of 1.35 and saturation of 1.4 on the encoded curve, around its Rec. 709
    // luminance.
    if isPunchy
    {
        let luma = Swag.vecDot(curve, Luminance)
        curve = power(Swag.max(curve, splat3(0)), 1.35)
        curve = (curve - luma) * 1.4 + luma
    }

    return power(Swag.max(Outset[0] * curve.x + Outset[1] * curve.y + Outset[2] * curve.z, splat3(0)), 2.2)
}

// Bilinear sample of the final bloom level at the center of the fragment.
private func bloomAt(push: *const TonemapPush, fragment, outputSize: F32x2)->F32x3
{
    let source = cast(S32x2, push.post.yz)
    let size   = push.bloomLevels < 0 ? source / 2 : source
    let place  = fragment * cast(F32x2, size) / outputSize - 0.5
    let base  = cast(S32x2, Swag.floor(place))
    let part  = place - cast(F32x2, base)
    let chain = bufferAt!{F32x4}(push.bloom)
    var texels: [4] F32x3
    for i in 4_s32
    {
        let texel = clamp(base + cast(S32x2, [i & 1, i >> 1]), cast(S32x2, [0, 0]), size - 1)
        texels[i] = chain[push.bloomTexel + cast(u32, texel.y * size.x + texel.x)].xyz
    }

    return mix(mix(texels[0], texels[1], part.x), mix(texels[2], texels[3], part.x), part.y)
}

private func localCell(push: *const TonemapPush, at, size: S32x2)->F32x4
{
    let cell = clamp(at, cast(S32x2, [0, 0]), size - 1)
    return bufferAt!{F32x4}(push.local)[cast(u32, cell.y * size.x + cell.x)]
}

// Reconstructs local adaptation at this pixel without blending across a strong luminance edge.
private func localLuminance(push: *const TonemapPush, fragment, outputSize: F32x2, pixelLog, globalLog: f32)->f32
{
    // A partial last cell samples the last texel instead of its nominal center.
    let metered = push.post.yz
    let grid    = cast(S32x2, Swag.ceil(metered / push.spacing))
    let source  = fragment * metered / outputSize
    let first  = splat2(Swag.floor(push.spacing * 0.5) + 0.5)
    let base   = cast(S32x2, Swag.floor((source - first) / push.spacing))
    let lower  = first + cast(F32x2, base) * push.spacing
    let upper  = Swag.min(lower + push.spacing, metered - 0.5)
    let f      = clamp((source - lower) / Swag.max(upper - lower, splat2(1)), splat2(0), splat2(1))
    var sum, total: f32
    for i in 4_s32
    {
        let corner: S32x2 = [i & 1, i >> 1]
        let cell          = localCell(push, base + corner, grid)
        let spatial       = (corner.x != 0 ? f.x : 1 - f.x) * (corner.y != 0 ? f.y : 1 - f.y)
        let difference    = cell.x - pixelLog
        let weight        = spatial * Swag.exp2(-2 * difference * difference)
        sum   += cell.y * weight
        total += weight
    }

    // The local correction fades to the global meter when the grid has little support for this luminance.
    return globalLog + (sum - globalLog * total) / Swag.max(total, 0.0625)
}

// Joins two tangent curves in log exposure space at a linear segment. Anchors the toe at 18 percent gray and reserves 4 percent white
// headroom.
private func filmResponse(rgb: F32x3, slope, toe, shoulder: f32)->F32x3
{
    let low    = clamp(1 - toe, 0.18_f32, 1.0_f32)
    let high   = clamp(shoulder, 0.18_f32, 1.0_f32)
    let width  = 1.04 - high
    let gray   = 0.18 / low - 1
    let pivot  = low * 0.5 * Swag.log((1 + gray) / (1 - gray))
    let x      = Swag.log2(Swag.max(rgb, splat3(1e-20)) / 0.18) * (slope * 0.30102999566) + (low + pivot)
    let dark   = (Swag.tanh(Swag.min(x / low - 1, splat3(0))) + 1) * low + Swag.max(x - low, splat3(0))
    let bright = Swag.tanh(Swag.max((x - high) / width, splat3(0))) * width + high + Swag.min(x - high, splat3(0))
    if high >= low
    {
        return Swag.vecSelect(x >= splat3(low), bright, dark)
    }

    return dark + (bright - dark) * smoothstep(high, low, x)
}

private func gradeSaturation(color: F32x3, saturation: f32)->F32x3
{
    if saturation == 1
    {
        return color
    }
    return Swag.max(splat3(0), color + (color - Swag.vecDot(color, Luminance)) * (saturation - 1))
}

private func toneMap(push: *const TonemapPush, linear: F32x3)->F32x3
{
    let mapper = push.toneAndGrain & TonemapCurveMask
    var color = linear
    if (push.toneAndGrain & TonemapGradeBit) != 0
    {
        let r = Swag.Shader.unpackHalf2x16(push.grade[0])
        let g = Swag.Shader.unpackHalf2x16(push.grade[1])
        let b = Swag.Shader.unpackHalf2x16(push.grade[2])
        let powers: F32x3 = [r.y, g.y, b.y]
        if Swag.vecAny(powers != splat3(1))
        {
            color = Swag.pow(color, powers)
        }

        color *= cast(F32x3, [r.x, g.x, b.x])
        let saturation = Swag.Shader.unpackHalf2x16(cast #bit (u32, push.post.w))
        if push.shadowRange > 0
        {
            let dr      = Swag.Shader.unpackHalf2x16(push.grade[3])
            let dg      = Swag.Shader.unpackHalf2x16(push.grade[4])
            let db      = Swag.Shader.unpackHalf2x16(push.grade[5])
            let shadows = Swag.pow(linear, cast(F32x3, [dr.y, dg.y, db.y])) * cast(F32x3, [dr.x, dg.x, db.x])
            color = mix(gradeSaturation(shadows, saturation.y), color, smoothstep(0, push.shadowRange, Swag.vecDot(linear, Luminance)))
        }

        color = gradeSaturation(color, saturation.x)

        let film = Swag.Shader.unpackHalf2x16(push.grade[6])
        if mapper == 0 and film.x > 0
        {
            return filmResponse(color, film.x, film.y, Swag.Shader.unpackHalf2x16(push.grade[7]).x)
        }
    }

    if mapper == 1
    {
        return toneMapAces(color)
    }

    if mapper == 2
    {
        return color
    }

    if mapper >= 3
    {
        return toneMapAgx(color, mapper == 4)
    }

    return toneMapPbrNeutral(color)
}

private func displayNoise(p: U32x2, phase: u32)->u32
{
    var h = (p.x * #wrap 1597334677) ^ (p.y * #wrap 3812015801) ^ (phase * #wrap 1013904223)
    h = h * #wrap 747796405 + #wrap 2891336453
    h = ((h >> ((h >> 28) + 4)) ^ h) * #wrap 277803737
    return h ^ (h >> 22)
}

// Triangular noise from -1 to 1. The fixed phase spreads display quantization without flicker,
// and the grain uses a separate phase for each frame.
private func triangularNoise(p: U32x2, phase: u32)->f32
{
    let h = displayNoise(p, phase)
    return (cast(f32, h & 0xFFFF) + cast(f32, h >> 16)) / 65535 - 1
}

private func displayStep(format: u32)->f32
{
    return format == 2 ? 1.0_f32 / 1023 : (format != 0 ? 1.0_f32 / 255 : 0)
}

// An sRGB attachment applies the display transfer when it stores linear light.
private func attachmentColor(display: F32x3, format: u32)->F32x3
{
    if format == 3
    {
        return decodeSrgb(display)
    }

    return display
}

// Carries the clear color's linear light across the output triangle.
struct OutputVertex
{
    #[Swag.Shader.Position]
    position: F32x4
    #[Swag.Shader.Flat(0)]
    backgroundLight: F32x3
}

// The clear color is uniform, so decode it once per vertex.
#[Swag.Shader.Vertex]
func coverOutput(push: TonemapPush)->OutputVertex
{
    return {screenCorner(0).position, decodeSrgb(push.background.xyz)}
}

// Turns the resolved scene color into what the display shows: exposure, bloom, grading, tone curve, sRGB encoding and dither.
#[Swag.Shader.Fragment]
func presentScene(vertex: OutputVertex, given: TonemapPush)->F32x4
{
    let push         = ref given
    let place        = Swag.Shader.fragmentPosition().xy
    let outputSize   = cast(F32x2, Swag.Shader.extent(textureAt(push.source)))
    let scene        = fetchTexel(push.source, cast(S32x2, place))
    let covered      = clamp(scene.w, 0.0_f32, 1.0_f32)
    var transmission = 1.0_f32
    if push.effects > 0xFFFF and (covered > 0 or push.bloom != 0)
    {
        // cos^4 falloff of an ideal lens. Measure radius in sensor pixels for any aspect ratio.
        let vignette      = Swag.Shader.unpackHalf2x16(push.effects).y
        let p             = place * 2 - outputSize + push.opticalShift * outputSize
        let radiusSquared = Swag.vecDot(p, p) / Swag.vecDot(outputSize, outputSize)
        let cosSquared    = 1 / (1 + vignette * radiusSquared)
        transmission = cosSquared * cosSquared
    }

    let scale       = push.exposure != 0 ? bufferAt!{F32x4}(push.exposure)[0].y : 1.0_f32
    let blendLinear = covered > 0 and covered < 1 and push.background.w == 1
    var glow: F32x3
    var backgroundLight = vertex.backgroundLight
    var behind = push.background.xyz
    if push.bloom != 0
    {
        glow = bloomAt(push, place, outputSize) / Swag.abs(cast(f32, push.bloomLevels)) * Swag.abs(push.post.x)
        if covered < 1
        {
            backgroundLight = saturate(backgroundLight + toneMap(push, glow * scale * transmission))
            if not blendLinear
            {
                behind = encodeSrgb(backgroundLight)
            }
        }
    }

    let format = push.effects & 3
    let dither = displayStep(format)
    if covered == 0
    {
        if push.bloom == 0
        {
            return withAlpha(format == 3 ? vertex.backgroundLight : behind, push.background.w)
        }

        // The glow reaches the clear color outside the scene. Choose the code
        // here so different attachment rounding rules keep the same mean.
        if dither > 0 and push.background.w > 0 and Swag.vecAny(glow > 0)
        {
            let bits  = displayNoise(cast(U32x2, place), 0)
            let noise = cast(f32, bits & 0xFFFF) * (1.0 / 65536.0)
            behind = saturate(Swag.floor(behind / dither + noise) * dither)
        }

        return withAlpha(attachmentColor(behind, format), push.background.w)
    }

    // The global meter remains the reference for local corrections; the map only changes the scene's exposure around it, before the
    // tone curve.
    var color      = Swag.max(scene.xyz / Swag.max(scene.w, 1e-6), splat3(0))
    var localScale = 1.0_f32
    var hasLocalGlow: bool
    if push.local != 0
    {
        let pixelLog  = Swag.log2(Swag.max(Swag.vecDot(color, Luminance), 1e-6))
        let metered   = bufferAt!{F32x4}(push.exposure)[0]
        let globalLog = metered.z
        let localLog  = localLuminance(push, place, outputSize, pixelLog, globalLog)
        let amounts   = Swag.Shader.unpackHalf2x16(push.contrast)
        let detail    = Swag.Shader.unpackHalf2x16(push.grade[7]).y
        hasLocalGlow  = detail > 0
        if hasLocalGlow
        {
            // The camera may have reached its EV limit. Center the local correction on middle gray even when the histogram has not. The
            // compensation moves this gray with the picture.
            let base  = localLog + metered.w - Swag.log2(0.18_f32)
            let slope = base < 0 ? amounts.x : amounts.y
            localScale = Swag.exp2(base * (slope - 1) + (pixelLog - localLog) * (detail - 1))
        }
        else
        {
            localScale = Swag.exp2(clamp(globalLog - localLog, -2.0_f32, 2.0_f32) * amounts.x)
        }
    }

    let dispersion = (push.effects & 0xFFFF) >> 2
    if dispersion != 0
    {
        let uv      = place / outputSize
        let texture = textureAt(push.source)
        let sampler = samplerAt(push.sampler)
        // Opposite magnification changes about the optical center give the red and blue positions.
        let shift = (uv * 2 - 1 + push.opticalShift) * (cast(f32, dispersion) * (1.0 / 256.0) / Swag.sqrt(Swag.vecDot(outputSize, outputSize)))
        let red   = Swag.Shader.sampleLevel(texture, sampler, uv - shift, 0)
        let blue  = Swag.Shader.sampleLevel(texture, sampler, uv + shift, 0)
        // A shifted sample can see through the scene. Fill its uncovered portion with the native channel.
        color.x = Swag.max(0, red.x + color.x * (1 - clamp(red.w, 0.0_f32, 1.0_f32)))
        color.z = Swag.max(0, blue.z + color.z * (1 - clamp(blue.w, 0.0_f32, 1.0_f32)))
    }

    // Bloom replaces a share of the frame by the average of its blurred levels, or adds to it. A detailed local exposure is already in
    // the bloom.
    if push.bloom != 0
    {
        color *= 1 - Swag.max(push.post.x, 0)
        if hasLocalGlow
        {
            color      = color * localScale + glow
            localScale = 1
        }
        else
        {
            color += glow
        }
    }

    let grainAmount = (push.toneAndGrain >> 8) & 255
    let displayEffects = push.lutTexture != 0 or grainAmount != 0
    var linear = saturate(toneMap(push, color * scale * localScale * transmission))
    // Coverage mixes light even when the clear color was given in display coordinates.
    if blendLinear and not displayEffects
    {
        linear = mix(backgroundLight, linear, covered)
    }

    var display = encodeSrgb(linear)
    if push.lutTexture != 0
    {
        let cube   = Swag.Shader.texture3D(TableSet, TextureTable, push.lutTexture)
        let texel  = 1.0_f32 / cast(f32, push.lutControls >> 24)
        let weight = cast(f32, push.lutControls & 0xFFFFFF) * (1.0_f32 / 16777215.0)
        // The unit interval addresses the first and last texel centers.
        let uvw = display * (1 - texel) + texel * 0.5
        let look = Swag.Shader.sampleLevel(cube, samplerAt(push.sampler), uvw, 0).xyz
        display = mix(display, saturate(look), weight)
    }

    let pixel = cast(U32x2, place)
    if grainAmount != 0
    {
        // Keep the grain strongest in the midtones and fade it to zero at black and white.
        let luma      = Swag.vecDot(display, Luminance)
        let amplitude = luma * (1 - luma) * (cast(f32, grainAmount) * (0.32 / 255.0))
        let phase     = (push.toneAndGrain >> 16) + 65536
        display = saturate(display + triangularNoise(pixel, phase) * amplitude)
    }

    if blendLinear and displayEffects
    {
        display = encodeSrgb(mix(backgroundLight, decodeSrgb(display), covered))
    }
    else if covered < 1 and not blendLinear
    {
        display = mix(behind, display, covered)
    }

    display += triangularNoise(pixel, 0) * dither
    return withAlpha(attachmentColor(saturate(display), format), mix(push.background.w, 1.0_f32, covered))
}
