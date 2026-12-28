// The output pass of Prism, from `tonemap.frag`, whose comments explain the method.
using Swag

alias F32x2 = #simd [2] f32
alias F32x3 = #simd [3] f32
alias F32x4 = #simd [4] f32
alias S32x2 = #simd [2] s32
alias S32x4 = #simd [4] s32
alias U32x4 = #simd [4] u32

struct OutputPush
{
    background:  F32x4
    options:     S32x4
    resources:   U32x4
    post, local: F32x4
    sceneTexture, sceneSampler: u32
    dither:      f32
}

func clamp!{T}(x, low, high: T)->T  => Swag.min(Swag.max(x, low), high)
func mix!{T}(a, b: T, t: f32)->T    => a + (b - a) * t
func pair(x: f32)->F32x2            => [x, x]
func integers(x, y: s32)->S32x2     => [x, y]
func within(at, size: S32x2)->S32x2 => clamp(at, integers(0, 0), size - 1)
func splat(x: f32)->F32x3           => [x, x, x]
func saturate(x: F32x3)->F32x3      => clamp(x, splat(0), splat(1))
func power(x: F32x3, y: f32)->F32x3 => Swag.pow(x, splat(y))

func toneMapPbrNeutral(given: F32x3)->F32x3
{
    const StartCompression = 0.8_f32 - 0.04
    const Desaturation     = 0.15_f32
    const D = 1.0_f32 - StartCompression
    let x      = Swag.min(given.x, Swag.min(given.y, given.z))
    let offset = x < 0.08 ? x - 6.25 * x * x : 0.04
    var color  = given - offset
    let peak   = Swag.max(color.x, Swag.max(color.y, color.z))
    if peak < StartCompression
    {
        return color
    }

    let newPeak = 1 - D * D / (peak + D - StartCompression)
    color *= newPeak / peak
    let g = 1 - 1 / (Desaturation * (peak - newPeak) + 1)
    return mix(color, splat(newPeak), g)
}

func toneMapAces(given: F32x3)->F32x3
{
    const In0:  F32x3 = [0.59719, 0.07600, 0.02840]
    const In1:  F32x3 = [0.35458, 0.90834, 0.13383]
    const In2:  F32x3 = [0.04823, 0.01566, 0.83777]
    const Out0: F32x3 = [1.60475, -0.10208, -0.00327]
    const Out1: F32x3 = [-0.53108, 1.10813, -0.07276]
    const Out2: F32x3 = [-0.07367, -0.00605, 1.07602]
    let color = In0 * given.x + In1 * given.y + In2 * given.z
    let a     = color * (color + 0.0245786) - 0.000090537
    let b     = color * (color * 0.983729 + 0.4329510) + 0.238081
    let c     = a / b
    return saturate(Out0 * c.x + Out1 * c.y + Out2 * c.z)
}

func toneMapAgx(given: F32x3, punchy: bool)->F32x3
{
    const In0:  F32x3 = [0.842479062253094, 0.0423282422610123, 0.0423756549057051]
    const In1:  F32x3 = [0.0784335999999992, 0.878468636469772, 0.0784336]
    const In2:  F32x3 = [0.0792237451477643, 0.0791661274605434, 0.879142973793104]
    const Out0: F32x3 = [1.19687900512017, -0.0528968517574562, -0.0529716355144438]
    const Out1: F32x3 = [-0.0980208811401368, 1.15190312990417, -0.0980434501171241]
    const Out2: F32x3 = [-0.0990297440797205, -0.0989611768448433, 1.15107367264116]
    const MinEv       = -12.47393_f32
    const MaxEv       = 4.026069_f32
    let color = In0 * given.x + In1 * given.y + In2 * given.z
    var x     = clamp(Swag.log2(Swag.max(color, splat(1e-10))), splat(MinEv), splat(MaxEv))
    x = (x - MinEv) / (MaxEv - MinEv)
    let x2    = x * x
    let x4    = x2 * x2
    var curve = x4 * x2 * 15.5 - x4 * x * 40.14 + x4 * 31.96 - x2 * x * 6.868 + x2 * 0.4298 + x * 0.1191 - 0.00232
    if punchy
    {
        let luma = Swag.vecDot(curve, [0.2126, 0.7152, 0.0722])
        curve = power(Swag.max(curve, splat(0)), 1.35)
        curve = splat(luma) + (curve - luma) * 1.4
    }

    return power(Swag.max(Out0 * curve.x + Out1 * curve.y + Out2 * curve.z, splat(0)), 2.2)
}

func sceneExtent(push: OutputPush)->F32x2 => cast(F32x2, Shader.extent(Shader.texture2D(0, 0, push.sceneTexture)))

func bloomAt(push: OutputPush, fragment: F32x2)->F32x3
{
    let size = cast(S32x2, push.post.yz)
    let p    = fragment * cast(F32x2, size) / sceneExtent(push) - 0.5
    let base = cast(S32x2, Swag.floor(p))
    let f    = p - cast(F32x2, base)
    let from = Shader.buffer!{F32x4}(0, 2, push.resources.x)
    var texels: [4] F32x3
    for i in 4_s32
    {
        let texel = within(base + integers(i & 1, i >> 1), size)
        texels[i] = from[push.resources.y + cast(u32, texel.y * size.x + texel.x)].xyz
    }

    return mix(mix(texels[0], texels[1], f.x), mix(texels[2], texels[3], f.x), f.y)
}

func encodeSrgb(linear: F32x3)->F32x3
{
    let low  = linear * 12.92
    let high = power(linear, 1.0 / 2.4) * 1.055 - 0.055
    return Swag.vecSelect(linear >= splat(0.0031308), high, low)
}

func decodeSrgb(encoded: F32x3)->F32x3
{
    let low  = encoded / 12.92
    let high = power((encoded + 0.055) / 1.055, 2.4)
    return Swag.vecSelect(encoded >= splat(0.04045), high, low)
}

func localCell(push: OutputPush, at: S32x2)->F32x4
{
    let size = push.options.zw
    let cell = within(at, size)
    return Shader.buffer!{F32x4}(0, 2, push.resources.w)[cast(u32, cell.y * size.x + cell.x)]
}

func exposureState(push: OutputPush)->F32x4 => Shader.buffer!{F32x4}(0, 2, push.resources.z)[0]

func localLuminance(push: OutputPush, fragment: F32x2, pixelLog: f32)->f32
{
    let source             = fragment * push.local.yz / sceneExtent(push)
    let middle             = Swag.floor(push.local.w * 0.5) + 0.5
    let first:   F32x2     = [middle, middle]
    let base               = cast(S32x2, Swag.floor((source - first) / push.local.w))
    let lower              = first + cast(F32x2, base) * push.local.w
    let upper              = Swag.min(lower + push.local.w, push.local.yz - 0.5)
    let f                  = clamp((source - lower) / Swag.max(upper - lower, pair(1)), pair(0), pair(1))
    let cells:   [4] F32x4 = [localCell(push, base), localCell(push, base + integers(1, 0)), localCell(push, base + integers(0, 1)), localCell(push, base + integers(1, 1))]
    let spatial: [4] f32   = [(1 - f.x) * (1 - f.y), f.x * (1 - f.y), (1 - f.x) * f.y, f.x * f.y]
    var sum                = 0.0_f32
    var total              = 0.0_f32
    for i in 4
    {
        let edge   = Swag.exp2(-Swag.abs(cells[i].x - pixelLog) * 2)
        let weight = spatial[i] * edge
        sum   += cells[i].y * weight
        total += weight
    }

    return total > 1e-30 ? sum / total : exposureState(push).z
}

func toneMap(push: OutputPush, color: F32x3)->F32x3
{
    let mapper = push.options.x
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

func displayDither(x, y: u32)->f32
{
    var h = (x * #wrap 1597334677) ^ (y * #wrap 3812015801)
    h = h * #wrap 747796405 + #wrap 2891336453
    h = ((h >> ((h >> 28) + 4)) ^ h) * #wrap 277803737
    h ^= h >> 22
    return (cast(f32, h & 0xFFFF) + cast(f32, h >> 16)) / 65535.0 - 1
}

func withAlpha(color: F32x3, alpha: f32)->F32x4 => [color.x, color.y, color.z, alpha]

#[Swag.Shader.Fragment]
func tonemap(push: OutputPush)->F32x4
{
    let at      = Shader.fragmentPosition()
    let scene   = Shader.fetch(Shader.texture2D(0, 0, push.sceneTexture), cast(S32x2, at.xy))
    let covered = clamp(scene.w, 0.0_f32, 1.0_f32)
    let scale   = push.resources.z != 0 ? exposureState(push).y : 1.0_f32
    var glow    = splat(0)
    var behind  = push.background.xyz
    if push.resources.x != 0
    {
        glow = bloomAt(push, at.xy) / cast(f32, push.options.y) * push.post.x
        if covered < 1
        {
            behind = encodeSrgb(saturate(decodeSrgb(behind) + toneMap(push, glow * scale)))
        }
    }

    if covered == 0
    {
        return withAlpha(behind, push.background.w)
    }

    var color      = Swag.max(scene.xyz / Swag.max(scene.w, 1e-6), splat(0))
    var localScale = 1.0_f32
    if push.resources.w != 0 and push.local.x > 0
    {
        let luminance = Swag.vecDot(color, [0.2126, 0.7152, 0.0722])
        let pixelLog  = Swag.log2(Swag.max(luminance, 1e-6))
        let localLog  = localLuminance(push, at.xy, pixelLog)
        let globalLog = exposureState(push).z
        localScale = Swag.exp2(clamp(globalLog - localLog, -2.0_f32, 2.0_f32) * push.local.x)
    }

    if push.resources.x != 0
    {
        color = color * (1 - push.post.x) + glow
    }

    let display = encodeSrgb(saturate(toneMap(push, color * scale * localScale)))
    let shown   = mix(behind, display, covered) + displayDither(cast(u32, at.x), cast(u32, at.y)) * push.dither
    return withAlpha(saturate(shown), mix(push.background.w, 1.0_f32, covered))
}
