// Prism.TemporalAntiAliasing, from `taa.comp` and `screenspace.glsl`, whose comments explain the method.
using Swag

alias F32x2  = #simd [2] f32
alias F32x3  = #simd [3] f32
alias F32x4  = #simd [4] f32
alias S32x2  = #simd [2] s32
alias U32x4  = #simd [4] u32
alias Matrix = [4] F32x4     // Columns, for column vectors

struct ScreenView
{
    viewProjection:         Matrix
    inverseViewProjection:  Matrix
    view:                   Matrix
    inverseView:            Matrix
    previousViewProjection: Matrix
    projection:             F32x4
    viewport:               F32x4
    jitter:                 F32x4
    camera:                 F32x4
    exposure:               F32x4
    samplers:               U32x4
    lens:                   F32x4
}

struct TaaPush
{
    view, color, depth, motion, history, destination: u32
    blend, clipGamma:    f32
    previousDepth:       u32
    depthTolerance:      f32
    cut, opaque:         u32
    reactive:            u32
    reactiveOut, flags:  u32
    response:            f32
    samples, samplesOut: u32
    lockDecay:           f32
}

const HistoryValid     = 1_u32
const CutTested        = 2_u32
const Reactive         = 4_u32
const PreviousReactive = 8_u32
const RestSamples      = 64.0_f32
const SimilarRatio     = 1.05_f32
const Luminance: F32x3 = [0.2126, 0.7152, 0.0722]

// ------------------------------------------------------------------------------------------------
// Functions that GLSL has

func clamp!{T}(x, low, high: T)->T => Swag.min(Swag.max(x, low), high)
func mix!{T}(a, b: T, t: f32)->T   => a + (b - a) * t

func smoothstep(low, high, x: f32)->f32
{
    let t = clamp((x - low) / (high - low), 0.0_f32, 1.0_f32)
    return t * t * (3 - 2 * t)
}

func splat(x: f32)->F32x4 => [x, x, x, x]
func pair(x: f32)->F32x2  => [x, x]

func smoothsteps(low, high: f32, x: F32x4)->F32x4
{
    let t = clamp((x - low) / (high - low), splat(0), splat(1))
    return t * t * (splat(3) - t * 2)
}

func transform(m: Matrix, v: F32x4)->F32x4 => m[3] * v.w + m[2] * v.z + m[1] * v.y + m[0] * v.x
func rotate(m: Matrix, v: F32x3)->F32x3    => m[2].xyz * v.z + m[1].xyz * v.y + m[0].xyz * v.x

// ------------------------------------------------------------------------------------------------
// The tables of Prism

func fetchTexel(texture: u32, at: S32x2)->F32x4             => Shader.fetch(Shader.texture2D(0, 0, texture), at)
func textureExtent(texture: u32)->S32x2                     => Shader.extent(Shader.texture2D(0, 0, texture))
func sampleTexture(texture, sampler: u32, uv: F32x2)->F32x4 => Shader.sampleLevel(Shader.texture2D(0, 0, texture), Shader.sampler(0, 1, sampler), uv, 0)
func gatherTexture(texture, sampler: u32, uv: F32x2)->F32x4 => Shader.gather(Shader.texture2D(0, 0, texture), Shader.sampler(0, 1, sampler), uv)

// ------------------------------------------------------------------------------------------------
// screenspace.glsl

func transparencyChange(color, opaque: F32x4)->f32
{
    let delta = Swag.abs(color.xyz - opaque.xyz) / ((color.xyz + 1) * (opaque.xyz + 1))
    return Swag.max(Swag.max(delta.x, delta.y), Swag.max(delta.z, Swag.abs(color.w - opaque.w)))
}

func toYCoCg(c: F32x4)->F32x4
{
    return [0.25 * c.x + 0.5 * c.y + 0.25 * c.z, 0.5 * c.x - 0.5 * c.z, -0.25 * c.x + 0.5 * c.y - 0.25 * c.z, c.w]
}

func fromYCoCg(c: F32x4)->F32x4 => [c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z, c.w]

func sampleCubicHistory(history, linear: u32, uv, size: F32x2, slope: f32)->F32x4
{
    let position = uv * size
    let center   = Swag.floor(position - 0.5) + 0.5
    let f        = position - center
    let outer    = f * slope * (f - 1)
    let w0       = outer * (pair(1) - f)
    let w2       = f * (f * ((f * (slope - 2)) + (3 - 2 * slope)) + slope)
    let w3       = outer * f
    let w12      = pair(1) - outer
    let t0       = (center - 1) / size
    let t3       = (center + 2) / size
    let t12      = (center + w2 / w12) / size

    var result = sampleTexture(history, linear, [t12.x, t0.y]) * (w12.x * w0.y)
    result += sampleTexture(history, linear, [t0.x, t12.y]) * (w0.x * w12.y)
    let core = sampleTexture(history, linear, t12)
    result     += core * (w12.x * w12.y)
    result     += sampleTexture(history, linear, [t3.x, t12.y]) * (w3.x * w12.y)
    result     += sampleTexture(history, linear, [t12.x, t3.y]) * (w12.x * w3.y)
    result     /= 1 - outer.x * outer.y
    result.xyz = Swag.max(result.xyz, core.xyz * 0.65)
    return result
}

func texelCenter(p: S32x2, size: F32x2)->F32x2 => (cast(F32x2, p) + 0.5) / size
func isOrthographic(view: ScreenView)->bool    => view.lens.y != 0

func worldPosition(view: ScreenView, uv: F32x2, d: f32)->F32x3
{
    let world = transform(view.inverseViewProjection, [uv * 2 - 1, d * 2 - 1, 1])
    return world.xyz / world.w
}

func previousBackgroundCoordinates(view: ScreenView, uv: F32x2)->F32x2
{
    if view.lens.y != 0 or view.lens.w != 0
    {
        return uv - view.jitter.xy * 0.5
    }

    let ndc       = uv * 2 - 1 - view.jitter.xy
    let direction = rotate(view.inverseView, [ndc / view.projection.xy, -1])
    let clip      = transform(view.previousViewProjection, [direction, 0])
    return clip.xy / clip.w * 0.5 + 0.5
}

func previousClipDepth(view: ScreenView, clip: F32x4)->f32
{
    return view.lens.w == 0 ? clip.w : view.lens.z + (clip.z * 0.5 + 0.5) * view.lens.w
}

func previousDepth(view: ScreenView, world: F32x3)->f32
{
    return previousClipDepth(view, transform(view.previousViewProjection, [world, 1]))
}

func previousRay(view: ScreenView, uv: F32x2)->struct {base, baseline: F32x2}
{
    if not isOrthographic(view)
    {
        let base = previousBackgroundCoordinates(view, uv)
        let eye  = transform(view.previousViewProjection, [view.camera.xyz, 1])
        return {base, eye.xy * 0.5 - (base - 0.5) * eye.w}
    }

    let ndc      = uv * 2 - 1 - view.jitter.xy
    let start    = transform(view.previousViewProjection, transform(view.inverseView, [ndc / view.projection.xy, 0, 1]))
    let along    = transform(view.previousViewProjection, [-view.inverseView[2].xyz, 0])
    let rate     = along.z * 0.5 * view.lens.w
    let baseline = rate > 0 ? along.xy * 0.5 / rate : pair(0)
    return {start.xy / start.w * 0.5 + 0.5 - baseline * previousClipDepth(view, start), baseline}
}

func previousParallax(view: ScreenView, depth: f32)->f32 => isOrthographic(view) ? depth : 1 / depth

func isEyeStill(view: ScreenView)->bool
{
    let eye = transform(view.previousViewProjection, [view.camera.xyz, 1])
    if not isOrthographic(view)
    {
        return Swag.max(Swag.max(Swag.abs(eye.x), Swag.abs(eye.y)), Swag.abs(eye.w)) < 1e-5
    }

    let along = transform(view.previousViewProjection, [view.inverseView[2].xyz, 0])
    return Swag.max(Swag.max(Swag.abs(eye.x), Swag.abs(eye.y)), Swag.max(Swag.abs(along.x), Swag.abs(along.y)) * view.lens.y) < 1e-5
}

func previousRasterUV(view: ScreenView, uv, motion: F32x2, depthTexture: u32)->F32x2
{
    let previous = uv - motion + (view.jitter.zw - view.jitter.xy) * 0.5
    let edge     = depthTexture != 0 ? pair(0.5) / cast(F32x2, textureExtent(depthTexture)) : view.viewport.zw * 0.5
    let inside   = clamp(previous, edge, pair(1) - edge)
    return Swag.vecAll(Swag.abs(previous - inside) <= edge * 2) ? inside : previous
}

func visibleSupport(view: ScreenView, depthTexture: u32, uv, motion: F32x2, expected, tolerance: f32)->f32
{
    let depths  = gatherTexture(depthTexture, view.samplers.x, uv).wzxy
    var visible = Swag.vecSelect(depths < expected * (1 - tolerance), splat(0), splat(1))
    if Swag.vecAll(visible == 1)
    {
        return 1
    }

    let previous   = uv - view.jitter.zw * 0.5
    let current    = previous + motion + view.jitter.xy * 0.5
    let ray        = previousRay(view, current)
    let residual   = (ray.base + ray.baseline * previousParallax(view, expected) - previous) * view.viewport.xy
    let stationary = 1 - smoothstep(0.0625, 0.5625, Swag.vecDot(residual, residual))
    let apart      = isOrthographic(view) ? depths - expected : splat(1) / Swag.max(depths, splat(1e-5)) - 1 / expected
    let separation = Swag.abs(apart) * Swag.vecLength(ray.baseline * view.viewport.xy)
    visible = Swag.max(visible, (splat(1) - smoothsteps(0.15, 0.8, separation)) * stationary)
    let place = uv * cast(F32x2, textureExtent(depthTexture)) - 0.5
    let f     = place - Swag.floor(place)
    let rows  = mix(visible.xz, visible.yw, f.x)
    return mix(rows.x, rows.y, f.y)
}

// ------------------------------------------------------------------------------------------------
// taa.comp

func compressLuma(l: f32)->f32 => l / (1 + l)

#[Swag.Shader.Compute(8, y: 8)]
func taa(push: TaaPush)
{
    let p    = cast(S32x2, Shader.globalInvocationId().xy)
    let view = Shader.readBuffer!{ScreenView}(0, 2, push.view)[0]
    let size = view.viewport.xy
    if Swag.vecAny(p >= cast(S32x2, size))
    {
        return
    }

    let destination = Shader.image2D(0, 3, push.destination, .Rgba16F)
    let samplesOut  = Shader.image2D(0, 3, push.samplesOut, .Rgba16F)
    let last        = cast(S32x2, size) - 1
    let uv          = texelCenter(p, size)
    var current: F32x4
    let masked      = push.flags & Reactive != 0
    let cut         = push.flags & CutTested != 0 and fetchTexel(push.cut, [0, 0]).x > 0.5
    let valid       = push.flags & HistoryValid != 0 and not cut
    if not valid
    {
        current = sampleTexture(push.color, view.samplers.y, uv + view.jitter.xy * 0.5)
        if not masked
        {
            Shader.store(destination, p, current)
            Shader.store(samplesOut, p, [1, 0, 0, 0])
            return
        }
    }

    var m1, m2: F32x4
    var low         = splat(1e30)
    var high        = splat(-1e30)
    let centerDepth = fetchTexel(push.depth, p).x
    var colorSum, opaqueSum: F32x4
    var lumas:  [9] f32
    for y in 3_s32
    {
        for x in 3_s32
        {
            let q     = clamp(p + cast(S32x2, [x - 1, y - 1]), cast(S32x2, [0, 0]), last)
            let color = fetchTexel(push.color, q)
            if x == 1 and y == 1 and valid
            {
                current = color
            }

            let value = toYCoCg(color)
            if masked
            {
                colorSum  += color
                opaqueSum += fetchTexel(push.opaque, q)
            }

            lumas[y * 3 + x] = Swag.vecDot(color.xyz, Luminance)
            m1   += value
            m2   += value * value
            low  = Swag.min(low, value)
            high = Swag.max(high, value)
        }
    }

    let nucleus   = compressLuma(lumas[4])
    var alikeLow  = (nucleus + 1e-3) / SimilarRatio - 1e-3
    var alikeHigh = (nucleus + 1e-3) * SimilarRatio - 1e-3
    alikeLow  /= 1 - alikeLow
    alikeHigh = alikeHigh < 1 ? alikeHigh / (1 - alikeHigh) : 1e30
    let sides:   F32x4 = [lumas[3], lumas[5], lumas[5], lumas[3]]
    let edges:   F32x4 = [lumas[1], lumas[1], lumas[7], lumas[7]]
    let corners: F32x4 = [lumas[0], lumas[2], lumas[8], lumas[6]]
    let lows           = Swag.min(sides, Swag.min(edges, corners))
    let highs          = Swag.max(sides, Swag.max(edges, corners))
    let lumaLow        = Swag.min(lumas[4], Swag.min(Swag.min(lows.x, lows.y), Swag.min(lows.z, lows.w)))
    let lumaHigh       = Swag.max(lumas[4], Swag.max(Swag.max(highs.x, highs.y), Swag.max(highs.z, highs.w)))
    let thin           = lumaLow > alikeLow and Swag.vecAll(highs >= alikeHigh) or lumaHigh < alikeHigh and Swag.vecAll(lows <= alikeLow)

    var motion: F32x2
    var expectedDepth, surfaceReactive: f32
    if centerDepth < 1
    {
        let motionDepth = fetchTexel(push.motion, p)
        motion          = motionDepth.xy
        expectedDepth   = Swag.exp2(motionDepth.z)
        surfaceReactive = motionDepth.w
    }
    else
    {
        let world = worldPosition(view, uv, 1)
        motion        = uv - view.jitter.xy * 0.5 - previousBackgroundCoordinates(view, uv)
        expectedDepth = previousDepth(view, world)
    }

    let moving          = smoothstep(0, 1, Swag.vecLength(motion * size))
    let gradient: F32x2 = [lumas[5] - lumas[3], lumas[7] - lumas[1]]
    let diagonal: F32x2 = [lumas[8] - lumas[0], lumas[6] - lumas[2]]
    let across:   F32x2 = [diagonal.x - diagonal.y, diagonal.x + diagonal.y]
    let span            = lumaHigh - lumaLow
    let contrast        = smoothstep(0.08, 0.28, span / Swag.max(lumaHigh, 1e-5))
    let detail          = moving * contrast * clamp(Swag.vecDot(gradient, across) / Swag.max(span * span, 1e-10), 0.0_f32, 1.0_f32)
    if valid and moving > 0
    {
        var sharp = sampleCubicHistory(push.color, view.samplers.y, uv + view.jitter.xy * 0.5, size, 0.5 + 0.45 * detail)
        sharp   = Swag.max(fromYCoCg(clamp(toYCoCg(sharp), low, high)), splat(0))
        current = mix(current, sharp, moving)
    }

    var result   = current
    var samples  = 1.0_f32
    let locks    = thin
    var lifetime = locks ? 1.0_f32 : 0
    var lockedAt = lumas[4]

    let change   = masked ? transparencyChange(colorSum / 9, opaqueSum / 9) : 0.0_f32
    let reactive = clamp(change * push.response, 0.0_f32, 1.0_f32)
    if masked
    {
        Shader.store(Shader.image2D(0, 3, push.reactiveOut, .R32F), p, splat(reactive))
    }

    let previous        = uv - motion
    let previousDepthUV = previousRasterUV(view, uv, motion, push.previousDepth)
    let reprojected     = Swag.vecAny(Swag.abs(motion * size) > 0.25)
    var stillGap        = false
    var visible: f32
    if valid and
       expectedDepth > 0 and
       Swag.vecAll(previous >= 0) and
       Swag.vecAll(previous < 1) and
       Swag.vecAll(previousDepthUV >= 0) and
       Swag.vecAll(previousDepthUV < 1)
    {
        visible = reprojected ? visibleSupport(view, push.previousDepth, previousDepthUV, motion, expectedDepth, push.depthTolerance) : 1
    }

    if visible > 0.1
    {
        let mean           = m1 / 9
        var deviation      = Swag.sqrt(Swag.max(m2 / 9 - mean * mean, splat(0)))
        let previousSize   = textureExtent(push.history)
        let sameTexel      = Swag.vecAll(motion == 0) and Swag.vecAll(previousSize == cast(S32x2, size))
        var history: F32x4 = sameTexel
                             ? fetchTexel(push.history, p)
                             : sampleCubicHistory(push.history, view.samplers.y, previous, cast(F32x2, previousSize), 0.5 + 0.25 * detail * visible)
        history     = Swag.max(history, splat(0))
        history.xyz *= view.exposure.z

        let settling = smoothstep(0, 0.25, Swag.vecLength(motion * size))
        let wasShown = push.flags & PreviousReactive != 0 ? sampleTexture(push.reactive, view.samplers.y, previous).x : 0.0_f32
        let away     = Swag.abs(reactive - wasShown)
        let moved    = Swag.max(settling, smoothstep(0.15, 0.4, away) * smoothstep(0.25, 0.6, away / Swag.max(Swag.max(reactive, wasShown), 1e-3)))
        var shown    = Swag.max(surfaceReactive, Swag.max(reactive, wasShown) * moved)
        shown = Swag.max(shown, 1 - smoothstep(0.1, 0.65, visible))

        let previousLock = fetchTexel(push.samples, clamp(cast(S32x2, previous * cast(F32x2, previousSize)), cast(S32x2, [0, 0]), previousSize - 1))
        let lockedLuma   = previousLock.z * view.exposure.z
        let compressed   = compressLuma(lockedLuma)
        let holds        = compressed * SimilarRatio + 1e-3 >= compressLuma(lumaLow) and compressed <= compressLuma(lumaHigh) * SimilarRatio + 1e-3
        var keepGap      = false
        let previousGap  = previousLock.w != 0 and previousLock.y > 0
        let skyRidge     = locks and centerDepth >= 1
        if (skyRidge or previousGap) and
           Swag.vecAll(Swag.abs(motion * size) < 0.01) and
           isEyeStill(view)
        {
            keepGap = previousGap
            if skyRidge
            {
                let left:  S32x2 = [Swag.max(p.x - 1, 0), p.y]
                let right: S32x2 = [Swag.min(p.x + 1, last.x), p.y]
                let above: S32x2 = [p.x, Swag.max(p.y - 1, 0)]
                let below: S32x2 = [p.x, Swag.min(p.y + 1, last.y)]
                stillGap = fetchTexel(push.depth, left).x < 1 and fetchTexel(push.depth, right).x < 1 or fetchTexel(push.depth, above).x < 1 and fetchTexel(push.depth, below).x < 1
            }
        }

        if not locks or keepGap and not stillGap
        {
            lifetime = Swag.max(previousLock.y - push.lockDecay * (holds or keepGap ? 1.0_f32 : 2), 0)
            lockedAt = lockedLuma
            stillGap = keepGap
        }

        lifetime *= (1 - shown) * (1 - smoothstep(0, 0.05, Swag.max(reactive, wasShown)))
        var lock        = reprojected and not holds ? 0.0_f32 : (stillGap and lifetime > 0 ? 1.0_f32 : clamp(lifetime * 4, 0.0_f32, 1.0_f32))
        let historyLuma = compressLuma(Swag.vecDot(history.xyz, Luminance))
        let support     = previousLock.y > 0 ? compressed : nucleus
        if historyLuma > Swag.max(compressLuma(lumaHigh), support) * SimilarRatio + 1e-3 or
           historyLuma * SimilarRatio + 1e-3 < Swag.min(compressLuma(lumaLow), support)
        {
            lock = 0
        }

        deviation    *= mix(1.0_f32, 1.5_f32, visible)
        deviation.yz = Swag.max(deviation.yz, pair(0.08 * deviation.x))
        let boxLow         = mix(low, Swag.max(low, mean - deviation * push.clipGamma), moving)
        let boxHigh        = mix(high, Swag.min(high, mean + deviation * push.clipGamma), moving)
        let center         = (boxLow + boxHigh) * 0.5
        let reach          = Swag.max((boxHigh - boxLow) * 0.5, splat(1e-5))
        let offset         = toYCoCg(history) - center
        let units          = Swag.abs(offset / reach)
        var worst          = Swag.max(units.x, Swag.max(units.y, units.z))
        var clipped: F32x4 = worst > 1 ? center + offset / worst : center + offset
        clipped.w = clamp(history.w, boxLow.w, boxHigh.w)
        history   = mix(Swag.max(fromYCoCg(clipped), splat(0)), history, lock)
        worst     = mix(worst, 1.0_f32, lock)

        let previousSamples = Swag.max(sampleTexture(push.samples, view.samplers.y, previous).x, 1)
        samples = Swag.min(previousSamples / Swag.max(worst, 1) + 1, RestSamples)
        let travelled   = Swag.vecLength(motion * size)
        let motionBlend = Swag.min(push.blend * (1 + 0.125 * travelled * contrast), 0.5)
        let steady      = Swag.max(1 / samples, mix(1 / RestSamples, motionBlend, settling))
        let blend       = mix(steady, 1.0_f32, shown)
        samples = Swag.min(samples, 1 / blend)
        let currentWeight = blend * (1 + moving * Swag.vecDot(history.xyz, Luminance))
        let historyWeight = (1 - blend) * (1 + moving * Swag.vecDot(current.xyz, Luminance))
        result = mix(current, history, historyWeight / (currentWeight + historyWeight))
    }

    Shader.store(destination, p, result)
    Shader.store(samplesOut, p, [samples, lifetime, lockedAt, stillGap and lifetime > 0 ? 1.0_f32 : 0])
}
