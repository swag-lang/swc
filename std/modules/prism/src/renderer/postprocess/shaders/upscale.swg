#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Brings the lit scene color from the size of the render to that of the output.
//
// The temporal pass is a reconstruction in the manner of FSR 2 and TSR. Each texel of the output accumulates, over the frames of the
// jitter sequence, the samples of the render that land near its center, in a history of the size of the output:
//
// - It finds its place in the jittered render, and reads the nine texels around it. A separable Lanczos-2 filter of their jittered
//   positions reconstructs the current color, held within the four nearest texels so that its lobes do not ring, and the moments of
//   the texels in YCoCg bound what the history can hold.
// - The motion of the surface at its center leads to the history, read by a cubic filter of five bilinear taps. The previous depth and
//   the camera cuts drop the history of what was hidden: a moving surface whose previous depth is not its own, and one at rest that
//   the previous depth has behind a nearer surface that has moved since.
// - The history is clipped toward the mean of the neighborhood. A clipped history loses accumulated weight, so that what appears is
//   taken up at once and leaves no ghost.
// - A thin feature, a texel brighter or darker than its neighborhood that no quadrant of it matches, locks the texels of the output that
//   it is the nearest sample of, as in FSR 2. While the lock lasts, about one jitter sequence after the feature was last seen there,
//   they keep their history unclipped: a detail that the samples of most frames miss stays whole, and a line over two texels keeps
//   both instead of stepping from one to the other. A lock only keeps a history within the luminance of its feature and of the
//   neighborhood.
// - A reactive mask lowers the history where it cannot follow the scene: where the transparent draws change the neighborhood, and where
//   the G-buffer marks the surface, as a material that shows a view.
// - The current color enters with the confidence of the nearest sample, which falls with its distance from the center of the texel,
//   against the weight that the history accumulated, which fast motion lowers since it blurs a history that is sampled again and
//   again. Both enter with weights that divide by the luminance, so that a bright sample does not flicker.
//
// The accumulated weight and the lock, with its remaining lifetime and its luminance, are in a second history. The scene color holds
// linear radiance with the exposure, multiplied by its coverage, and the history follows a change of exposure by its ratio. The texels
// of the background, which have no motion in the G-buffer, move with the camera at the far plane.
//
// The spatial pass follows continuous diagonal edges within the nearest four texels. Elsewhere it filters sixteen texels with
// separable Lanczos-2 weights, held within the four nearest, on one frame.

// Encodes one weight in two UNORM channels. Their linear combination also decodes
// the bilinear interpolation of the weights across texels.
func packUpscaleWeight(weight, maximum: f32)->F32x2
{
    let code = Swag.floor(clamp(weight / maximum, 0.0_f32, 1.0_f32) * 65535 + 0.5)
    let high = Swag.floor(code / 256)
    return cast(F32x2, [high, code - high * 256]) / 255
}

func unpackUpscaleWeight(packed: F32x2, maximum: f32)->f32
{
    return (packed.x * 256 + packed.y) * (maximum / 257)
}

struct UpscalePush
{
    view:              ConstElements!{ScreenView}     // Record of the view, at the size of the render.
    color:             Sampled               // Lit scene color of the render.
    depth:             Sampled               // Depth of the G-buffer.
    motion:            Sampled               // Motion of the G-buffer, previous depth and reactive mask.
    history:           Sampled               // Previous color of the output.
    weights:           Sampled               // Previous weights and locks.
    lockLuminance:     Sampled               // Associated linear luminance of the locks.
    destination:       Texels!{.Rgba16F}     // Color that the pass writes,
    weightDestination: Texels!{.Rgba8}       // then its weights and locks.
    lockDestination:   Texels!{.R16F}        // Current luminance of the locks.
    hasHistory:        u32                   // Whether the previous images hold the last frame.
    width, height:     u32                   // Size of the output.
    clipGamma:         f32                   // Deviations of the neighborhood that the history can be from its mean.
    maxWeight:         f32                   // Most weight that the history accumulates, in frames of full confidence.
    lockDecay:         f32                   // Lifetime that a lock loses in a frame: the inverse of the frames of the jitter sequence.
    previousDepth:     Sampled               // Linear depth of the previous render, on its jittered grid.
    depthTolerance:    f32                   // Relative difference of depth past which the history is dropped.
    cut:               Sampled               // Flag of a camera cut, zero for none.
    opaque:            Sampled               // Scene before the transparent draws, zero for none.
    response:          f32                   // Gain of the reactive mask, zero for no mask.
}

// Returns the weights of the four taps of a Lanczos-2 filter.
//
// The taps share a factor of sin(Pi f), which the normalization takes out. The sines of half the frequency differ by quarter turns. The
// middle is a mirror, which keeps the argument small, and so exact, near both ends.
private func spatialWeights(place: f32)->F32x4
{
    let f = Swag.min(place, 1 - place)
    if f <= 0
    {
        return place < 0.5 ? cast(F32x4, [0, 1, 0, 0]) : [0, 0, 1, 0]
    }

    let angle   = 0.5 * Pi * f
    let s       = Swag.sin(angle)
    let c       = Swag.cos(angle)
    let distances: F32x4 = [1 + f, f, 1 - f, 2 - f]
    let raw     = cast(F32x4, [-c, s, c, -s]) / (distances * distances)
    let weights = raw / Swag.vecReduceAdd(raw)
    return place < 0.5 ? weights : weights.wzyx
}

private func spatialContrast(a, b: F32x4)->f32 => Swag.vecReduceMax(Swag.abs(a - b))

// Brings one frame to the size of the output.
#[Swag.Shader.Compute(8, 8)]
func upscaleFrame(push: UpscalePush)
{
    let id = Swag.Shader.globalInvocationId().xy
    let size: U32x2 = [push.width, push.height]
    if Swag.vecAny(id >= size)
    {
        return
    }

    let color    = push.color
    let p        = cast(S32x2, id)
    let output   = push.destination.image()
    let source   = color.extent()
    let last     = source - 1
    let position = (cast(F32x2, p) + 0.5) / cast(F32x2, size) * cast(F32x2, source) - 0.5
    let base     = cast(S32x2, Swag.floor(position))
    let x: S32x4 = clamp(base.x + cast(S32x4, [-1, 0, 1, 2]), splat4s(0), splat4s(last.x))
    let y: S32x4 = clamp(base.y + cast(S32x4, [-1, 0, 1, 2]), splat4s(0), splat4s(last.y))
    let a        = color.fetch([x.y, y.y])
    let b        = color.fetch([x.z, y.y])
    let c        = color.fetch([x.y, y.z])
    let d        = color.fetch([x.z, y.z])
    let low      = Swag.min(Swag.min(a, b), Swag.min(c, d))
    let high     = Swag.max(Swag.max(a, b), Swag.max(c, d))
    if Swag.vecAll(low == high)
    {
        // The other taps cannot change a texel whose bounds meet.
        Swag.Shader.store(output, p, low)
        return
    }

    let part   = position - Swag.floor(position)
    let ad     = spatialContrast(a, d)
    let bc     = spatialContrast(b, c)
    let across = Swag.max(ad, bc)
    if across > 1e-4 and Swag.min(ad, bc) < across * 0.22
    {
        // Orient the cell so its closer colors lie on the a-d diagonal. A
        // continuation on each side distinguishes an edge from a bright dot.
        let mirror = ad > bc
        let xx     = mirror ? x.wzyx : x
        let bSide  = mirror ? a : b
        let cSide  = mirror ? d : c
        let above  = Swag.min(spatialContrast(bSide, color.fetch([xx.y, y.x])), spatialContrast(bSide, color.fetch([xx.w, y.z])))
        let below  = Swag.min(spatialContrast(cSide, color.fetch([xx.x, y.y])), spatialContrast(cSide, color.fetch([xx.z, y.w])))
        if Swag.max(above, below) < across * 0.30
        {
            let u        = mirror ? 1 - part.x : part.x
            let v        = part.y
            let first    = mirror ? b : a
            let end      = mirror ? c : d
            let diagonal = first * (1 - Swag.max(u, v)) + end * Swag.min(u, v)
            let sides    = bSide * Swag.max(u - v, 0) + cSide * Swag.max(v - u, 0)
            Swag.Shader.store(output, p, diagonal + sides)
            return
        }
    }

    let wx   = spatialWeights(part.x)
    let wy   = spatialWeights(part.y)
    var sum  = (color.fetch([x.x, y.x]) * wx.x + color.fetch([x.y, y.x]) * wx.y + color.fetch([x.z, y.x]) * wx.z + color.fetch([x.w, y.x]) * wx.w) * wy.x
    sum += (color.fetch([x.x, y.y]) * wx.x + a * wx.y + b * wx.z + color.fetch([x.w, y.y]) * wx.w) * wy.y
    sum += (color.fetch([x.x, y.z]) * wx.x + c * wx.y + d * wx.z + color.fetch([x.w, y.z]) * wx.w) * wy.z
    sum += (color.fetch([x.x, y.w]) * wx.x + color.fetch([x.y, y.w]) * wx.y + color.fetch([x.z, y.w]) * wx.z + color.fetch([x.w, y.w]) * wx.w) * wy.w
    Swag.Shader.store(output, p, clamp(sum, low, high))
}

private func splat4s(x: s32)->S32x4 => [x, x, x, x]

// Returns a luminance as a lock compares it, compressed so that its ratios mean alike in dark and bright light.
private func compressLuma(l: f32)->f32 => l / (1 + l)

// Luminances of locks whose ratio is under this are alike.
private const SimilarRatio = 1.05_f32

// Returns the weights of a Lanczos-2 filter at t - 1, t and t + 1, where `t` is at most half a texel.
private func lanczosWeights(t: f32)->F32x3
{
    // Against the center, the outer taps are q / (t - 1)^2 and -q / (t + 1)^2, with q = t^2 cot(Pi t / 2). This fits t cot(Pi t / 2)
    // within 1e-6, zero included.
    let u     = t * t
    let q     = t * (0.63661989 - u * (0.52361613 + u * (0.08575208 + u * 0.02277747)))
    let above = (t + 1) * (t + 1)
    let below = (t - 1) * (t - 1)
    let weights: F32x3 = [q * above, above * below, -q * below]
    return weights / Swag.vecReduceAdd(weights)
}

// Returns the weights of a filter where a pan brings what no previous frame has seen.
//
// A bright or dark ridge would come and go there as the jitter crosses it. A quadratic B-spline takes the mean of the part of the ridge
// that is not resolved, along its narrow axis. An edge that only rises or falls keeps the whole Lanczos filter.
private func enteringWeights(t: f32, luma, kernel: F32x3)->F32x3
{
    let before      = luma.y - luma.x
    let after       = luma.y - luma.z
    let ridge       = Swag.max(0, Swag.max(Swag.min(before, after), Swag.min(-before, -after)))
    let contrast    = ridge / Swag.max(Swag.max(luma.x, luma.z), Swag.max(luma.y, 1e-4))
    let soft: F32x3 = [0.5 * (0.5 + t) * (0.5 + t), 0.75 - t * t, 0.5 * (0.5 - t) * (0.5 - t)]
    return mix(kernel, soft, smoothstep(0.08, 0.6, contrast))
}

// Three texels of a row of the render.
private struct ColorRow
{
    left, middle, right: F32x4
}

private impl ColorRow
{
    mtd const filtered(weights: F32x3)->F32x4 => .left * weights.x + .middle * weights.y + .right * weights.z
    mtd const lumas()->F32x3 => [Swag.vecDot(.left.xyz, Luminance), Swag.vecDot(.middle.xyz, Luminance), Swag.vecDot(.right.xyz, Luminance)]
}

// What the nine texels around a texel of the output bound.
private struct Neighborhood
{
    m1, m2:            F32x4     // Sums of the colors in YCoCg and of their squares.
    low, high:         F32x4
    nearLow, nearHigh: F32x4     // Of the four texels around the center.
    change:            f32       // Largest change that the transparent draws made.
    opaqueSum:         F32x3     // Jitter-centered sum of the opaque backdrop.
}

private impl Neighborhood
{
    mtd add(push: *const UpscalePush, start, last: S32x2, offset: F32x2, wx: F32x3, wy: f32)->ColorRow
    {
        let l   = clampTexel(start - cast(S32x2, [1, 0]), last)
        let m   = clampTexel(start, last)
        let r   = clampTexel(start + cast(S32x2, [1, 0]), last)
        let row = ColorRow{push.color.fetch(l), push.color.fetch(m), push.color.fetch(r)}
        if push.opaque.exists()
        {
            let left   = push.opaque.fetch(l)
            let middle = push.opaque.fetch(m)
            let right  = push.opaque.fetch(r)
            let a      = transparencyChange(row.left, left)
            let b      = transparencyChange(row.middle, middle)
            let c      = transparencyChange(row.right, right)
            .change    = Swag.max(.change, Swag.max(a, Swag.max(b, c)))
            .opaqueSum += (left.xyz * wx.x + middle.xyz * wx.y + right.xyz * wx.z) * wy
        }

        if Swag.abs(offset.y) < 1
        {
            let beside = offset.x > 0 ? row.left : offset.x < 0 ? row.right : row.middle
            .nearLow  = Swag.min(.nearLow, Swag.min(row.middle, beside))
            .nearHigh = Swag.max(.nearHigh, Swag.max(row.middle, beside))
        }

        let a = toYCoCg(row.left)
        let b = toYCoCg(row.middle)
        let c = toYCoCg(row.right)
        .m1   += a + b + c
        .m2   += a * a + b * b + c * c
        .low  = Swag.min(.low, Swag.min(a, Swag.min(b, c)))
        .high = Swag.max(.high, Swag.max(a, Swag.max(b, c)))
        return row
    }
}

private func clampTexel(p, last: S32x2)->S32x2 => Swag.min(Swag.max(p, 0), last)

private func largest(v: F32x4)->f32  => Swag.max(Swag.max(v.x, v.y), Swag.max(v.z, v.w))
private func smallest(v: F32x4)->f32 => Swag.min(Swag.min(v.x, v.y), Swag.min(v.z, v.w))

// The luminances around a texel.
private struct LumaBounds
{
    low, high: f32
    isThin:    bool     // The texel is on a feature that is thinner than the neighborhood.
}

// A ridge has no other brighter neighbor, or no other darker one, and each of its four quadrants has a neighbor that is not like it.
private func lumaBounds(top, middle, bottom: F32x3)->LumaBounds
{
    // Compare the linear luminances with the two thresholds out of their compression: each tap then only needs its luminance.
    let nucleus   = compressLuma(middle.y)
    var alikeLow  = (nucleus + 1e-3) / SimilarRatio - 1e-3
    var alikeHigh = (nucleus + 1e-3) * SimilarRatio - 1e-3
    alikeLow  /= 1 - alikeLow
    alikeHigh = alikeHigh < 1 ? alikeHigh / (1 - alikeHigh) : 1e30

    // Upper left, upper right, lower right, lower left.
    let sides:   F32x4 = [middle.x, middle.z, middle.z, middle.x]
    let edges:   F32x4 = [top.y, top.y, bottom.y, bottom.y]
    let corners: F32x4 = [top.x, top.z, bottom.z, bottom.x]
    let lows           = Swag.min(sides, Swag.min(edges, corners))
    let highs          = Swag.max(sides, Swag.max(edges, corners))
    let low            = Swag.min(middle.y, smallest(lows))
    let high           = Swag.max(middle.y, largest(highs))
    let isThin         = (low > alikeLow and Swag.vecAll(highs >= alikeHigh)) or (high < alikeHigh and Swag.vecAll(lows <= alikeLow))
    return {low, high, isThin}
}

// What a texel of the output was in the previous frame.
private struct UpscaleMotion
{
    motion:     F32x2
    depth:      f32       // Of the surface, then.
    mask:       f32       // Reactive mask of the surface.
    previous:   F32x2     // Its place in the previous output.
    stationary: f32       // Whether the point stands still in the world,
    isMoving:   bool      // on the screen,
    isRotating: bool      // and moves there because the camera turns.
}

impl UpscalePush
{
    // Returns the motion of the texel at `uv`, whose place in the jittered render is `jittered`.
    private mtd const motionOf(view: *const ScreenView, texel: S32x2, depth: f32, uv, jittered: F32x2)->UpscaleMotion
    {
        // Move the sky with the camera even beside a moving outline. With the motion of the nearest surface, a whole strip of sky would
        // start again at each step of the jitter, along fences and leaves.
        var result: UpscaleMotion
        if depth < 1
        {
            let stored = .motion.fetch(texel)
            result.motion = stored.xy
            result.depth  = Swag.exp2(stored.z)
            result.mask   = stored.w
        }
        else
        {
            // The sky has no end. Its previous depth is the clear value even when the point of the far plane would turn behind it.
            result.motion = uv - view.previousBackgroundCoordinates(jittered)
            result.depth  = view.exposure.w
        }

        let size = view.viewport.xy
        result.previous = uv - result.motion
        result.isMoving = Swag.vecAny(Swag.abs(result.motion * size) > 0.25)
        if not result.isMoving
        {
            return result
        }

        // Test the motion at the sample of the render that has it: in a fast turn, the center of the texel can move otherwise even on
        // the same surface. A tolerance for the eye in the world would also depend on how far the camera is from the origin.
        let sample   = texelCenter(texel, size)
        let ray      = view.previousRay(sample)
        let parallax = ray.baseline * view.previousParallax(Swag.max(result.depth, 1e-5))
        let residual = (ray.base + parallax - (sample - 0.5 * view.jitter.xy - result.motion)) * size
        result.stationary = 1 - smoothstep(0.0625, 0.5625, Swag.vecDot(residual, residual))
        if not view.isOrthographic() and
           result.stationary == 1 and
           Swag.abs(view.previousClip(view.camera.xyz).w) < 1e-4 * result.depth and
           Swag.vecAll(Swag.abs(parallax * cast(F32x2, [cast(f32, .width), cast(f32, .height)])) < 0.125)
        {
            result.isRotating = true
            result.previous   = view.previousBackgroundCoordinates(jittered) + parallax
        }

        return result
    }

    // Returns how much of the surface of a texel the previous frame saw.
    private mtd const supportOf(view: *const ScreenView, m: *const UpscaleMotion, center: S32x2, depth: f32, depthUv: F32x2)->f32
    {
        if Swag.vecAny(m.previous < 0) or Swag.vecAny(m.previous >= 1)
        {
            return 0
        }

        // A camera that turns keeps the places of the layers at rest, but a nearer surface that moves can still uncover this one. Test
        // the texels around the place of the center: one visible tap keeps a gap thinner than a pixel over the steps of the jitter.
        if m.isRotating or (m.isMoving and depth >= 1)
        {
            let half      = 0.5 / cast(F32x2, .previousDepth.extent())
            let raster    = clamp(m.previous + 0.5 * view.jitter.zw, half, 1 - half)
            let depths    = Swag.Shader.gather(.previousDepth.texture(), view.nearest().sampler(), raster)
            let tolerance = depth >= 1 ? 1e-6_f32 : .depthTolerance
            return Swag.vecAny(depths >= m.depth * (1 - tolerance)) ? 1.0_f32 : 0.0_f32
        }

        if Swag.vecAny(depthUv < 0) or Swag.vecAny(depthUv >= 1)
        {
            return 0
        }

        if m.isMoving
        {
            return view.visibleSupport(.previousDepth, depthUv, m.motion, m.depth, .depthTolerance)
        }

        return view.isUncovered(.depth, .previousDepth, .motion, center, depthUv, depth, m.depth, .depthTolerance) ? 0.0_f32 : 1.0_f32
    }
}

// Compare the current tint with nearby resolved history over a similar footprint.
// On a stationary backdrop, the current opaque color also estimates the previous one.
private func changedUpscaleTint(push: *const UpscalePush, view: *const ScreenView, opaque, tint: F32x3, previous: F32x2, coverage: f32)->f32
{
    let reach = 0.75 * view.viewport.zw
    let a     = push.history.sample(view.linear(), previous - reach).xyz
    let b     = push.history.sample(view.linear(), previous + cast(F32x2, [reach.x, -reach.y])).xyz
    let c     = push.history.sample(view.linear(), previous + cast(F32x2, [-reach.x, reach.y])).xyz
    let d     = push.history.sample(view.linear(), previous + reach).xyz
    let old   = (a + b + c + d) * (0.25 * view.exposure.z)
    return transparencyTintRejection(tint, transparentTint(old, opaque), coverage)
}

// Brings a frame to the size of the output with the samples of the frames before.
#[Swag.Shader.Compute(8, 8)]
func upscaleTemporal(push: UpscalePush)
{
    let id = Swag.Shader.globalInvocationId().xy
    let wide: U32x2 = [push.width, push.height]
    if Swag.vecAny(id >= wide)
    {
        return
    }

    // The projection moved the render by half the jitter in texture units.
    let p        = cast(S32x2, id)
    let output   = cast(F32x2, wide)
    let view     = screenView(push.view)
    let size     = view.viewport.xy
    let last     = cast(S32x2, size) - 1
    let uv       = (cast(F32x2, p) + 0.5) / output
    let jittered = uv + view.jitter.xy * 0.5
    let position = jittered * size
    let base     = Swag.floor(position)
    let center   = cast(S32x2, base)
    let offset   = base + 0.5 - position

    var wx, wy: F32x3
    if push.opaque.exists()
    {
        // Center the tint estimate over the output texel between render samples.
        let alignment = 1.5 * offset
        wx = [1 + alignment.x, 1, 1 - alignment.x]
        wy = [1 + alignment.y, 1, 1 - alignment.y]
    }

    var n = Neighborhood{low: splat4(1e30), high: splat4(-1e30), nearLow: splat4(1e30), nearHigh: splat4(-1e30)}
    let rows: [3] ColorRow = [
        n.add(ref push, center - cast(S32x2, [0, 1]), last, offset - cast(F32x2, [0, 1]), wx, wy.x),
        n.add(ref push, center, last, offset, wx, wy.y),
        n.add(ref push, center + cast(S32x2, [0, 1]), last, offset + cast(F32x2, [0, 1]), wx, wy.z)]
    let top    = rows[0].lumas()
    let middle = rows[1].lumas()
    let bottom = rows[2].lumas()
    let lumas  = lumaBounds(top, middle, bottom)
    let isEven = Swag.vecAll(n.nearLow == n.nearHigh)

    let texel = clampTexel(center, last)
    let depth = push.depth.fetch(texel).x
    let m     = push.motionOf(ref view, texel, depth, uv, jittered)

    // At the eightfold pixel ratio the jitter cycle stops growing. During a turn below that
    // render scale, widen confidence progressively so a few centered samples cannot dominate.
    let cappedSize   = output * 0.35355339     // sqrt(1 / 8)
    let samplingSize = m.isRotating ? size + 2 * Swag.max(cappedSize - size, 0) : size
    let away         = offset * output / samplingSize
    var confidence   = Swag.exp(-7 * Swag.vecDot(away, away))

    let reactive   = Swag.max(clamp(n.change * push.response, 0.0_f32, 1.0_f32), m.mask)
    let depthUv    = view.previousRasterCoordinates(texelCenter(texel, size), m.motion, push.previousDepth)
    let isCut      = push.cut.exists() and push.cut.fetch([0, 0]).x > 0.5
    var isValid    = push.hasHistory != 0 and not isCut and m.depth > 0

    // A translated eye uncovers sky even when the background direction has
    // zero motion. A sky gradient can carry a foreground lock just as a flat
    // clear color can. Reconstruct the uncovered background from this frame.
    if depth >= 1 and (m.isMoving or not view.isEyeStill())
    {
        isValid = false
    }

    // The gaps of a canopy show new samples just as the side where a pan enters does. Both start with a spatial reconstruction.
    let support = isValid ? push.supportOf(ref view, ref m, center, depth, depthUv) : 0.0_f32
    let isFresh = isValid and m.isMoving and support <= 0.1

    // The sample of a thin feature locks each texel that it is the nearest sample of, so that one lock spans a thin line.
    var history: F32x4
    var accumulated = 0.0_f32
    var keep        = 0.0_f32
    var trust       = 0.0_f32
    var weight      = confidence
    var lifetime    = lumas.isThin ? 1.0_f32 : 0.0_f32
    var lockedAt    = middle.y
    if support > 0.1
    {
        // The lock moves with the surface, and its linear luminance with the exposure. A frame whose neighborhood does not have that
        // luminance shortens it twice as fast: the samples of many frames miss a feature finer than a texel, but one that has moved
        // away, or whose light has changed, frees its texels within half a sequence. Move the confidence with the color, so that the
        // length of the history does not jump at each half pixel. The neighbors weigh by their remaining lifetime.
        let lock       = push.weights.sample(view.linear(), m.previous)
        var locked: f32
        if lock.y > 0
        {
            let lockLuma = push.lockLuminance.sample(view.linear(), m.previous).x
            locked = lockLuma * 16 * view.exposure.z / Swag.max(lock.y, 1e-5)
        }

        var compressed = compressLuma(locked)
        let lowLuma    = compressLuma(lumas.low)
        let highLuma   = compressLuma(lumas.high)
        let isHeld     = compressed * SimilarRatio + 1e-3 >= lowLuma and compressed <= highLuma * SimilarRatio + 1e-3
        if not lumas.isThin
        {
            lifetime = Swag.max(lock.y - push.lockDecay * (isHeld ? 1.0_f32 : 2.0_f32), 0)
            lockedAt = locked
        }

        // The scalar mask in the weights tracks movement and changes in coverage.
        // On a still backdrop, even a stable mask can cover a new palette.
        let speed         = Swag.vecLength(m.motion * size)
        let settling      = smoothstep(0.0, 0.25, speed)
        var reject        = transparencyHistoryRejection!{3_u32, true}(reactive, lock.w, settling, push.weights, view.nearest(), m.previous, 0.5 / output)
        let coverage      = Swag.min(reactive, lock.w)
        let exposureShift = Swag.abs(view.exposure.z - 1)
        if coverage > 0.12 and
           speed < 0.16 and
           exposureShift < 0.07 and
           push.opaque.exists() and
           view.isEyeStill()
        {
            let sum    = rows[0].filtered(wx) * wy.x + rows[1].filtered(wx) + rows[2].filtered(wx) * wy.z
            let opaque = n.opaqueSum / 9
            let tint   = transparentTint(sum.xyz / 9, opaque)
            let box    = transparentTint(fromYCoCg(n.m1 / 9).xyz, opaque)
            let chroma = tint - splat3(Swag.vecReduceAdd(tint) / 3)
            let boxHue = box - splat3(Swag.vecReduceAdd(box) / 3)

            // Near the sampling limit, shifting the kernel can invent a tint that
            // the full raster footprint does not support. Keep the history there.
            let agreement = Swag.vecDot(chroma, boxHue) / Swag.max(Swag.vecDot(chroma, chroma), 1e-4)
            let resolved  = smoothstep(0.35, 0.85, agreement)
            if resolved > 0
            {
                let change = changedUpscaleTint(ref push, ref view, opaque, tint, m.previous, coverage)
                let stable = (1 - smoothstep(0.03, 0.16, speed)) * (1 - smoothstep(0.015, 0.07, exposureShift))

                // A strong tint reversal can outweigh the offset from the jittered sample.
                let evidence = Swag.max(smoothstep(0.08, 0.47, confidence), smoothstep(0.45, 0.86, change))
                reject = Swag.max(reject, smoothstep(0.02, 0.72, change) * stable * evidence * resolved)
            }
        }

        keep = 1 - Swag.max(m.mask, reject)

        // Free the pixels that are really uncovered, and keep part of the evidence where the jitter only moved an edge.
        keep     *= smoothstep(0.1, 0.5, support)
        lifetime *= keep
        var held = clamp(lifetime * 4, 0.0_f32, 1.0_f32)
        if m.isMoving
        {
            // The same ray can miss a narrow feature in the jittered raster during a turn. Fade a missed lock
            // quickly so it does not persist without new evidence.
            held = isHeld ? smoothstep(0.12, 0.55, lifetime) : m.isRotating ? smoothstep(0.65, 0.92, lifetime) : 0.0_f32
        }

        // A turn reprojects the same history over many frames. Limit cubic overshoot as the turn gets faster.
        // Detail locks control which history survives the blend.
        let pace      = Swag.vecLength(m.motion * output)
        let fast      = smoothstep(4.0, 16.0, pace)
        let contrast  = (lumas.high - lumas.low) / Swag.max(lumas.high, 1e-4)
        let sharpness = (m.isRotating ? 0.61_f32 - 0.045 * fast : 0.61_f32) + 0.09 * m.stationary * keep * smoothstep(0.5, 0.9, contrast)
        history = Swag.vecAll(m.motion == 0) ? push.history.fetch(p) : sampleCubicHistory(push.history, view.linear(), m.previous, output, sharpness)
        history = Swag.max(history, 0)
        let exposed = history.xyz * view.exposure.z
        history = [exposed.x, exposed.y, exposed.z, Swag.min(history.w, 1)]

        // A lock only keeps a history as bright or as dark as its feature and the neighborhood. In motion, another history shows what the
        // feature passed by. At rest, it shows a light that has settled since, which a texel far from every sample would keep for ever.
        let shown = compressLuma(Swag.vecDot(history.xyz, Luminance))
        if lock.y <= 0
        {
            compressed = compressLuma(middle.y)
        }

        if shown > Swag.max(highLuma, compressed) * SimilarRatio + 1e-3 or
           shown * SimilarRatio + 1e-3 < Swag.min(lowLuma, compressed)
        {
            held = 0
        }

        // In motion, the jittered sample can miss the center by a whole pixel. Give the reconstructed color a least weight, so that the
        // next centered sample cannot replace an old history at once.
        let travel = smoothstep(0.0, 1.0, speed)
        confidence = mix(confidence, Swag.max(confidence, 0.15), travel)
        let centered      = confidence
        var detail        = 0.0_f32
        var balance       = 0.0_f32
        var stableSurface = m.stationary * keep * support * fast * fast

        // In a turn in place, a receiver at rest keeps the direction that it is seen from. Let the light that enters settle over the
        // first samples, without clipping it to each noisy step.
        var entering = 0.0_f32
        if m.isRotating
        {
            entering = keep * (1 - smoothstep(0.0, 6.0, framesInsideView(m.previous, m.motion))) * smoothstep(3.0, 12.0, pace)
        }

        // Clip toward the mean, within the deviations and the bounds of the neighborhood. A history far outside shows what the scene no
        // longer does, and loses its weight.
        var boxLow  = n.low
        var boxHigh = n.high
        if travel > 0
        {
            // Keep an edge that moves over the steps of the jitter: a narrow interval of color must not pull the luminance to the mean.
            let mean      = n.m1 / 9
            let deviation = Swag.sqrt(Swag.max(n.m2 / 9 - mean * mean, 0))
            let extent    = deviation * (push.clipGamma * mix(1.0_f32, 1.5_f32, support))
            boxLow  = mix(n.low, Swag.max(n.low, mean - extent), travel)
            boxHigh = mix(n.high, Swag.min(n.high, mean + extent), travel)

            // On a surface that is followed, allow a small error for the eye even when the nine taps share a channel: one noisy value
            // would drop the whole history in the dark. Fine outlines alternate between two sets of taps, so keep part of their contrast.
            // A whole patch can share one noisy estimate of the light, whose spread then says less than the change between the frames:
            // allow it on a followed receiver, less and less toward the edges.
            let bright = Swag.max(mean.x, 0)
            var slack  = travel * keep * (0.018 * Swag.sqrt(bright) + Swag.min(0.12 * deviation.x, 0.06 * bright))
            let smooth = 1 - smoothstep(0.10, 0.40, deviation.x / Swag.max(mean.x, 1e-4))
            stableSurface *= smooth

            // Between a flat patch and an outline of high contrast, the center sample has the texture that a reconstruction blurs.
            detail = m.stationary * keep * support * travel * (4 * smooth * (1 - smooth))
            if not m.isRotating
            {
                balance = travel * m.stationary * keep * smooth * (1 - fast)
            }

            slack += stableSurface * (0.075 * bright + 0.25 * deviation.x)
            slack += entering * (0.27 * bright + 0.38 * deviation.x)
            let margin: F32x4 = [slack, 0.5 * slack, 0.5 * slack, 0]
            boxLow  -= margin
            boxHigh += margin
        }

        let heart    = (boxLow + boxHigh) * 0.5
        let extent   = Swag.max((boxHigh - boxLow) * 0.5, 1e-5)
        let shift    = toYCoCg(history) - heart
        let units    = Swag.abs(shift / extent)
        let farthest = Swag.max(units.x, Swag.max(units.y, units.z))
        let clipped  = farthest > 1 ? heart + shift / farthest : heart + shift

        // Keep the detail of the luminance when only the color is out of range. A large change of color still frees the weight below.
        let level   = mix(clipped.x, clamp(heart.x + shift.x, boxLow.x, boxHigh.x), travel * keep)
        let bounded = fromYCoCg([level, clipped.y, clipped.z, clamp(history.w, boxLow.w, boxHigh.w)])
        history = mix(Swag.max(bounded, 0), history, held)

        // The color is already clipped apart in motion. Do not lose all the samples of the luminance because its interval was narrow.
        let penalty = mix(farthest, Swag.max(units.x, Swag.sqrt(farthest)), travel * keep)
        let worst   = mix(penalty, 1.0_f32, held)

        // Fast motion samples the history again at each frame, which blurs it: it keeps less. A turn alone keeps the same samples even at
        // high speed: keep enough steps for a rail thinner than a pixel. The outlines of a translation add an error of parallax each
        // time. A surface at rest whose depth agrees still has good samples when the eye moves forward, but not an outline that leaves
        // nor an object that moves.
        let decay    = m.isRotating ? 0.125_f32 : 2.5_f32
        let tracked  = m.isRotating ? keep : Swag.max(held, m.stationary * keep * support * fast)
        let capacity = Swag.max(push.maxWeight / (1 + pace * decay), m.isRotating ? 4.0_f32 : 0.5 + tracked)
        let historyWeight = unpackUpscaleWeight(lock.xz, push.maxWeight)
        accumulated = Swag.min(historyWeight / (1 + Swag.max(worst - 1, 0)), capacity)

        // Once a pixel at rest has enough history, accumulate the jittered samples themselves: a filter of each would blur the detail that
        // they bring. In motion, keep the detail of the samples near the center, and reconstruct the others.
        trust = keep * mix(1.0_f32, smoothstep(0.25, 0.95, confidence), travel) * Swag.min(accumulated * 4, 1)

        // One centered step can outweigh the six before it: limit its part in a pan, and on thin features whose luminance still matches.
        // Such a sample still has the noise of the light: discount it after the detail is reconstructed, and let the light of later
        // steps replace the first estimate at the border. In a translation, neighbors can alternate between a centered sample and one
        // that moved: on smooth surfaces at rest, give the steps the same weight. On a texture, prefer the steps at the center.
        confidence = mix(confidence, Swag.min(confidence, 0.42), tracked * fast)
        confidence *= 1 - 0.62 * stableSurface * (1 - entering)
        confidence = mix(confidence, 0.45_f32, balance)
        confidence = mix(confidence, Swag.max(0.035, centered), detail)
        weight     = Swag.min(keep * accumulated + confidence, capacity)
    }

    // Reconstruct only where the history leaves a part to the filter. The nearest sample is also exact when the four taps agree.
    var current = rows[1].middle
    if trust < 1 and not isEven
    {
        var x = lanczosWeights(offset.x)
        var y = lanczosWeights(offset.y)
        if isFresh
        {
            x = enteringWeights(offset.x, middle, x)
            y = enteringWeights(offset.y, [top.y, middle.y, bottom.y], y)
        }

        let sum = rows[0].filtered(x) * y.x + rows[1].filtered(x) * y.y + rows[2].filtered(x) * y.z
        current = mix(clamp(sum, n.nearLow, n.nearHigh), current, trust)
    }

    // The first reconstruction covers the center even when its nearest sample was far away. With a weight near zero, the next step of the
    // jitter would replace the whole strip that enters.
    if isFresh
    {
        // In a turn, the next samples have little weight on a surface that is followed: give the first reconstruction as much, or one
        // noisy estimate of the light would stay for the whole pan. Fade the first sample in across the strip, as the diffuse history
        // does. What is uncovered inside of the image keeps its full weight.
        weight   = m.isRotating ? 0.10 * (1 - reactive) : Swag.max(weight, 0.75 * (1 - reactive))
        weight   *= smoothstep(0.0, 1.0, framesInsideView(uv, m.motion))
        lifetime = 0
    }

    var result = current
    if accumulated > 0
    {
        // Multiply the two weights by each other's luminance before their sum is normalized. A sample without history must keep its color
        // even when its confidence is low.
        let currentWeight = confidence * (1 + Swag.vecDot(history.xyz, Luminance))
        let historyWeight = accumulated * (1 + Swag.vecDot(current.xyz, Luminance))
        result = mix(current, history, keep * historyWeight / Swag.max(currentWeight + historyWeight, 1e-30))
    }

    let packedWeight = packUpscaleWeight(weight, push.maxWeight)

    // Use the same quantized lifetime to store and reconstruct the associated luminance.
    let storedLifetime = Swag.floor(lifetime * 255 + 0.5) / 255
    let packed = storedLifetime > 0 ? Swag.min(storedLifetime * (lockedAt / 16), 65504) : 0.0_f32
    Swag.Shader.store(push.destination.image(), p, Swag.min(result, 65504))
    Swag.Shader.store(push.weightDestination.image(), p, [packedWeight.x, storedLifetime, packedWeight.y, reactive])
    Swag.Shader.store(push.lockDestination.image(), p, [packed, 0, 0, 0])
}
