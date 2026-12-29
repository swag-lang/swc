#global internal
#global namespace Shading

// What a frame gives to the temporal anti-aliasing.
#[Swag.EnumFlags]
enum AntiAliasingFlags: u32
{
    None             = 0
    HistoryValid     = 1     // The previous image of the history holds the last frame's result.
    CutTested        = 2     // `cut` holds whether the frame is a camera cut, which drops the history.
    Reactive         = 4     // The frame has transparent draws: `opaque` and `reactiveOut` are bound.
    PreviousReactive = 8     // `reactive` holds the previous frame's mask.
}

// The push constants of the temporal anti-aliasing.
struct AntiAliasingPush
{
    view:           ConstElements!{ScreenView}     // Record of the view buffer.
    color:          Sampled               // Resolved scene color of this frame.
    depth:          Sampled               // Depth of the G-buffer.
    motion:         Sampled               // Motion of the G-buffer: current minus previous texture coordinates, previous depth, reactive mask.
    history:        Sampled               // Previous image of the history, sampled.
    destination:    Texels!{.Rgba16F}     // Current image of the history.
    blend:          f32                   // Weight of the current frame in a steady state.
    clipGamma:      f32                   // Deviations of the neighborhood the history may stay from its mean.
    previousDepth:  Sampled               // Linear depth of the previous frame.
    depthTolerance: f32                   // Relative depth difference past which a moving pixel's history is dropped.
    cut:            Sampled               // Camera cut flag of the frame, sampled, with `CutTested`.
    opaque:         Sampled               // Copy of the scene color before the transparent pass, with `Reactive`.
    reactive:       Sampled               // Previous reactive strength and signed color change, with `PreviousReactive`.
    reactiveOut:    Texels!{.Rgba8}       // Image of this frame's reactive strength and color change, with `Reactive`.
    flags:          AntiAliasingFlags
    response:       f32         // Gain from the change transparent surfaces make to the weight of the current frame.
    samples:        Sampled     // Previous count of the frames the history holds and thin-feature lock, sampled, with `HistoryValid`.
    samplesOut:     Texels!{.Rgba16F}     // Image of this frame's count and lock.
    lockDecay:      f32         // Lifetime a lock loses each frame: the inverse of the frames of the jitter sequence.
}

// Most frames the history of a pixel at rest averages: eight sequences of the jitter. A fixed weight would never settle on the
// mean of the periodic jitter, and the edges and texture detail that the phases sample differently would pulse with the
// sequence.
private const RestSamples = 64.0_f32

// Lock luminances whose ratio is under this are alike.
private const SimilarRatio = 1.05_f32

// Returns a luminance as a lock compares it, compressed so that its ratios mean alike in dark and bright light.
private func compressLuma(l: f32)->f32 => l / (1 + l)

// Returns one of the nine texels around `p`, kept inside the image.
private func neighborOf(p: S32x2, index: s32, last: S32x2)->S32x2
{
    return Swag.min(Swag.max(p + cast(S32x2, [index % 3 - 1, index / 3 - 1]), 0), last)
}

// Reports whether the two neighbors of a texel along an axis show a surface.
private func isGap(depth: Sampled, p, last, axis: S32x2)->bool
{
    return depth.fetch(Swag.max(p - axis, 0)).x < 1 and depth.fetch(Swag.min(p + axis, last)).x < 1
}

// A signed color change retains the palette that produced a stable scalar mask.
// Normalize both changes before comparing them so that the jitter of a steady
// tinted edge, which usually changes only the strength of the tint, can settle.
private func changedTint(current, previous: F32x3, coverage: f32)->f32
{
    let strength = Swag.vecReduceMax(Swag.abs(current))
    let old      = Swag.vecReduceMax(Swag.abs(previous))
    if coverage <= 0.12 or Swag.min(strength, old) <= 0.025
    {
        return 0
    }

    let delta = Swag.vecReduceMax(Swag.abs(current - previous))
    let hue   = Swag.vecReduceMax(Swag.abs(current / strength - previous / old))
    return smoothstep(0.028, 0.115, delta) * smoothstep(0.20, 0.70, hue) * smoothstep(0.12, 0.28, coverage)
}

// Resolves the sub-pixel jitter of the projection over frames, after lighting and before post-processing (Karis 2014, with the
// variance clipping of Salvi 2016).
//
// Each texel uses its own surface motion and reads the history there with a cubic filter of five bilinear taps. The history
// is clipped toward the mean of the current neighborhood, in YCoCg and coverage, within `clipGamma` deviations and its
// bounding box, so that what the scene no longer shows cannot ghost; then the current raster samples accumulate in their
// pixel at rest to preserve subpixel detail, with luminance weighting on moving pixels to reduce flicker. A still pixel keeps
// the running mean of the frames its history holds, counted in a second history, up to eight jitter sequences; a moving one
// the steady `blend`. A thin feature, a texel brighter or darker than its neighborhood that no quadrant of it matches, locks
// its texel as the temporal upscaler and FSR 2 do: for about one jitter sequence after it was last seen there, the texel keeps
// its history unclipped, so that a line or a glint the samples of most frames miss stays whole; the second history also keeps
// the lock, its remaining lifetime and its luminance. The scene color holds pre-exposed linear radiance premultiplied by its
// coverage; the history follows a change of exposure by its ratio. Background texels, which the G-buffer gives no motion, move
// with the camera at the far plane. A camera cut, which [[detectCut]] tells from the depth history, drops the history, which
// the clipping alone keeps where it happens to fall within the new neighborhood.
//
// Transparent surfaces have no motion of their own and no depth in the G-buffer: their pixels follow the opaque surface behind
// them, so that a moving transparent surface would leave a trail where the clipping box is wide. A frame with transparent
// draws compares the scene color with a copy taken before the transparent pass ([[copyOpaque]]): the change of the mean color
// of the three by three neighborhood, in tone-mapped color, times `response`, is the reactive mask of the pixel. The change of
// the mean, not the largest change of a texel, leaves out the refracted edges seen through a still glass, which differ from
// the opaque texel behind them by what the jitter shows of them and would otherwise make the mask flicker as if the glass
// moved. This is the automatic reactive mask of FidelityFX Super Resolution 2, which the pass keeps for the next frame. The
// larger of the mask now and the mask the previous frame left at the reprojected place raises the weight of the current frame
// toward one, where the transparent surface is and where it was, as far as it moves: with the pixel, or across it as the two
// masks differ. The signed, jitter-centered color change also discounts history where the tint changes at steady coverage.
// A still pane over a still scene keeps its history so that what shows through it converges. The G-buffer pass marks surfaces
// such as opaque view materials in the motion's fourth channel and raises the current weight there.
#[Swag.Shader.Compute(8, 8)]
func antiAlias(push: AntiAliasingPush)
{
    let p      = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let view   = screenView(push.view)
    let size   = view.viewport.xy
    let texels = cast(S32x2, size)
    if Swag.vecAny(p >= texels)
    {
        return
    }

    let last     = texels - 1
    let uv       = texelCenter(p, size)
    let output   = push.destination.image()
    let counts   = push.samplesOut.image()
    let isMasked = (push.flags & .Reactive) != .None
    let isCut    = (push.flags & .CutTested) != .None and push.cut.fetch([0, 0]).x > 0.5
    let isValid  = (push.flags & .HistoryValid) != .None and not isCut
    var current: F32x4
    if not isValid
    {
        // Without history the jitter-corrected sample is final. Transparent draws still need to publish their mask for the next
        // frame.
        current = push.color.sample(view.linear(), uv + view.jitter.xy * 0.5)
        if not isMasked
        {
            Swag.Shader.store(output, p, current)
            Swag.Shader.store(counts, p, [1, 0, 0, 0])
            return
        }
    }

    // The current neighborhood: its moments in YCoCg and coverage, and its bounds.
    let centerDepth = push.depth.fetch(p).x
    var m1, m2:      F32x4
    var low         = splat4(1e30)
    var high        = splat4(-1e30)
    var colorSum:    F32x4
    var centeredSum: F32x3
    var lumas:       [9] f32

    // Move the chroma estimate with the jitter correction. Keep the original
    // box average for the scalar mask that detects moving coverage.
    let alignment = clamp(view.jitter.xy * size * 0.75, splat2(-0.75), splat2(0.75))
    let wx: F32x3 = [1 - alignment.x, 1, 1 + alignment.x]
    let wy: F32x3 = [1 - alignment.y, 1, 1 + alignment.y]
    for i in 9_s32
    {
        let color = push.color.fetch(neighborOf(p, i, last))
        if i == 4 and isValid
        {
            current = color
        }

        let value = toYCoCg(color)
        colorSum += color
        if isMasked
        {
            centeredSum += color.xyz * (wx[i % 3] * wy[i / 3])
        }

        lumas[i] = Swag.vecDot(color.xyz, Luminance)
        m1       += value
        m2       += value * value
        low      = Swag.min(low, value)
        high     = Swag.max(high, value)
    }

    // A thin feature, a texel brighter or darker than its neighborhood that no quadrant of it matches, as a line or a glint
    // thinner than a texel, which the samples of most frames of the jitter sequence miss: a ridge has no dissimilar brighter
    // neighbor, or no dissimilar darker one, and each of its four quadrants holds a dissimilar neighbor (the locks of FSR 2).
    let nucleus       = compressLuma(lumas[4])
    let compressedLow = (nucleus + 1e-3) / SimilarRatio - 1e-3
    let compressedTop = (nucleus + 1e-3) * SimilarRatio - 1e-3
    let alikeLow      = compressedLow / (1 - compressedLow)
    let alikeHigh     = compressedTop < 1 ? compressedTop / (1 - compressedTop) : 1e30_f32

    // Upper left, upper right, lower right, lower left.
    let sides:   F32x4 = [lumas[3], lumas[5], lumas[5], lumas[3]]
    let edges:   F32x4 = [lumas[1], lumas[1], lumas[7], lumas[7]]
    let corners: F32x4 = [lumas[0], lumas[2], lumas[8], lumas[6]]
    let lows           = Swag.min(sides, Swag.min(edges, corners))
    let highs          = Swag.max(sides, Swag.max(edges, corners))
    let lumaLow        = Swag.min(lumas[4], Swag.vecReduceMin(lows))
    let lumaHigh       = Swag.max(lumas[4], Swag.vecReduceMax(highs))
    let isThin         = (lumaLow > alikeLow and Swag.vecAll(highs >= alikeHigh)) or (lumaHigh < alikeHigh and Swag.vecAll(lows <= alikeLow))

    var motion:        F32x2
    var expectedDepth: f32
    var surfaceReactive = 0.0_f32
    if centerDepth < 1
    {
        let motionDepth = push.motion.fetch(p)
        motion          = motionDepth.xy
        expectedDepth   = Swag.exp2(motionDepth.z)
        surfaceReactive = motionDepth.w
    }
    else
    {
        // The background moves with the camera: reproject its direction, without this frame's jitter, and its point on the far
        // plane for the depth it had.
        motion        = uv - view.jitter.xy * 0.5 - view.previousBackgroundCoordinates(uv)
        expectedDepth = view.previousDepth(view.worldPosition(uv, 1))
    }

    // At rest every raster sample already lies inside this pixel's footprint. Reconstructing it at the center would also mix in
    // the adjacent pixels before the temporal average.
    let movement  = motion * size
    let travelled = Swag.vecLength(movement)
    let moving    = smoothstep(0, 1, travelled)

    // Both the jitter correction and the reprojected history resample a moving edge. Steepen the cubic only where opposite
    // neighbors agree on a slope. Isolated highlights, flat neighborhoods and still pixels keep Catmull-Rom.
    let gradient: F32x2 = [lumas[5] - lumas[3], lumas[7] - lumas[1]]
    let diagonal: F32x2 = [lumas[8] - lumas[0], lumas[6] - lumas[2]]
    let across:   F32x2 = [diagonal.x - diagonal.y, diagonal.x + diagonal.y]

    // A contrast floor relative to the local illumination keeps noise in nearly uniform shadow from looking like a well-defined
    // edge.
    let span     = lumaHigh - lumaLow
    let contrast = smoothstep(0.08, 0.28, span / Swag.max(lumaHigh, 1e-5))
    let detail   = moving * contrast * clamp(Swag.vecDot(gradient, across) / Swag.max(span * span, 1e-10), 0.0_f32, 1.0_f32)

    // In motion the current color is read at the unjittered center with a cubic filter, bounded by the neighborhood so that its
    // lobes do not ring: a bilinear read would average up to four texels and soften every frame the history then keeps.
    if isValid and moving > 0
    {
        let sharp = sampleCubicHistory(push.color, view.linear(), uv + view.jitter.xy * 0.5, size, 0.5 + 0.45 * detail)
        let bound = Swag.max(fromYCoCg(clamp(toYCoCg(sharp), low, high)), 0.0_f32)
        current = mix(current, bound, moving)
    }

    var result  = current
    var samples = 1.0_f32

    // A thin feature locks its texel for about one jitter sequence after it was last seen there: the texel keeps its history
    // unclipped meanwhile, so that a detail the samples of most frames miss stays whole instead of following the jitter.
    var lifetime = isThin ? 1.0_f32 : 0.0_f32
    var lockedAt = lumas[4]

    // The reactive mask: how much the transparent draws change the neighborhood, so that the pixels of a transparent surface
    // that leaves their color unchanged follow it as well.
    var reactive = 0.0_f32
    var tint: F32x3
    if isMasked
    {
        var opaqueSum:      F32x4
        var centeredOpaque: F32x3
        for i in 9_s32
        {
            let color = push.opaque.fetch(neighborOf(p, i, last))
            opaqueSum      += color
            centeredOpaque += color.xyz * (wx[i % 3] * wy[i / 3])
        }

        let color  = centeredSum / 9
        let opaque = centeredOpaque / 9
        tint     = (color - opaque) / ((1 + color) * (1 + opaque))
        reactive = clamp(transparencyChange(colorSum / 9, opaqueSum / 9) * push.response, 0.0_f32, 1.0_f32)
        Swag.Shader.store(push.reactiveOut.image(), p, withAlpha(tint * 0.5 + 0.5, reactive).wxyz)
    }

    // The resolved color history stays on the unjittered grid. Depth, written by the G-buffer, still lives on the previous
    // frame's jittered raster grid.
    let previous        = uv - motion
    let previousDepthUv = view.previousRasterCoordinates(uv, motion, push.previousDepth)

    // At a stationary silhouette, jitter intentionally samples both surfaces. A full depth rejection there would replace the
    // accumulated edge with a new raw sample.
    let isReprojected = Swag.vecAny(Swag.abs(movement) > 0.25)
    var isStillGap    = false
    var visible       = 0.0_f32
    if isValid and
       expectedDepth > 0 and
       Swag.vecAll(previous >= 0) and
       Swag.vecAll(previous < 1) and
       Swag.vecAll(previousDepthUv >= 0) and
       Swag.vecAll(previousDepthUv < 1)
    {
        if isReprojected
        {
            visible = view.visibleSupport(push.previousDepth, previousDepthUv, motion, expectedDepth, push.depthTolerance)
        }
        else if contrast == 0 or not view.isUncovered(push.depth, push.previousDepth, push.motion, p, previousDepthUv, centerDepth, expectedDepth, push.depthTolerance)
        {
            visible = 1
        }
    }

    if visible > 0.1
    {
        let mean         = m1 / 9
        let previousSize = push.history.extent()
        let isSameTexel  = Swag.vecAll(motion == 0) and Swag.vecAll(previousSize == texels)
        var history: F32x4
        if isSameTexel
        {
            history = push.history.fetch(p)
        }
        else
        {
            history = sampleCubicHistory(push.history, view.linear(), previous, cast(F32x2, previousSize), 0.5 + 0.25 * detail * visible)
        }

        let exposure = view.exposure.z
        history = Swag.max(history, 0.0_f32) * cast(F32x4, [exposure, exposure, exposure, 1])

        // A change in the scalar mask tracks moving coverage, and a change in tint can free the history of a stationary display.
        let settling = smoothstep(0, 0.25, travelled)
        var previousMask: F32x4
        if (push.flags & .PreviousReactive) != .None
        {
            previousMask = isSameTexel ? push.reactive.fetch(p) : push.reactive.sample(view.linear(), previous)
        }

        let wasShown = previousMask.x
        let most     = Swag.max(reactive, wasShown)

        // Check the previous mask toward the point the new jitter sampled.
        let phase = Swag.vecSelect(view.jitter.zw >= view.jitter.xy, splat2(0.5), splat2(-0.5)) / size
        var reject: f32
        if isMasked
        {
            reject = transparencyHistoryRejection!{0_u32, false}(reactive, wasShown, settling, push.reactive, view.nearest(), previous, phase)
            let exposureShift = Swag.abs(exposure - 1)
            if travelled < 0.16 and exposureShift < 0.07
            {
                let tintRejection = changedTint(tint, previousMask.yzw * 2 - 1, Swag.min(reactive, wasShown))
                let stable        = (1 - smoothstep(0.03, 0.16, travelled)) * (1 - smoothstep(0.015, 0.07, exposureShift))
                reject = Swag.max(reject, tintRejection * stable)
            }
        }
        else if wasShown > 0
        {
            // The last transparent draw left. As its history drops away, use
            // the jitter-corrected color that starts a fresh history.
            reject = smoothstep(0, 0.35, wasShown)
            let fresh = push.color.sample(view.linear(), uv + view.jitter.xy * 0.5)
            current = mix(current, fresh, reject)
        }

        let shown = Swag.max(Swag.max(surfaceReactive, reject), 1 - smoothstep(0.1, 0.65, visible))

        // The lock moves with the surface, and its luminance, linear, with the exposure. A frame whose neighborhood does not hold
        // that luminance shortens it twice as fast, so that a feature that moved away or whose light changed releases its texel
        // within half a jitter sequence. A lock keeps only a history as bright or as dark as its feature and the neighborhood, not one
        // that shows what the feature passed by.
        let place        = Swag.min(Swag.max(cast(S32x2, previous * cast(F32x2, previousSize)), 0), previousSize - 1)
        let previousLock = push.samples.fetch(place)
        let lockedLuma   = previousLock.z * exposure
        let compressed   = compressLuma(lockedLuma)
        let isHeld       = compressed * SimilarRatio + 1e-3 >= compressLuma(lumaLow) and compressed <= compressLuma(lumaHigh) * SimilarRatio + 1e-3

        // A sky sample has no parallax. Check the eye before keeping an opening's history, since a translating camera can move the
        // opening even if its sky color stays still.
        var isGapKept     = false
        let isPreviousGap = previousLock.w != 0 and previousLock.y > 0
        let isSkyRidge    = isThin and centerDepth >= 1
        if (isSkyRidge or isPreviousGap) and Swag.vecAll(Swag.abs(movement) < 0.01)
        {
            if view.isEyeStill()
            {
                isGapKept = isPreviousGap
                if isSkyRidge
                {
                    isStillGap = isGap(push.depth, p, last, [1, 0]) or isGap(push.depth, p, last, [0, 1])
                }
            }
        }

        // An opening between opaque samples can disappear for the rest of the jitter cycle. On a still view, retain that coverage
        // for a full cycle, even if all current taps miss it.
        if not isThin or (isGapKept and not isStillGap)
        {
            lifetime   = Swag.max(previousLock.y - push.lockDecay * (isHeld or isGapKept ? 1.0_f32 : 2.0_f32), 0)
            lockedAt   = lockedLuma
            isStillGap = isGapKept
        }

        // A transparent surface, here now or in the previous frame, can change what the feature is without the mask telling it moved,
        // at its dilated edge: no lock there, where the clipping keeps the history to what shows now.
        lifetime *= (1 - shown) * (1 - smoothstep(0, 0.05, most))
        var lock = isReprojected and not isHeld ? 0.0_f32 : isStillGap and lifetime > 0 ? 1.0_f32 : clamp(lifetime * 4, 0.0_f32, 1.0_f32)

        // A newly detected ridge must not lock stale lighting into a stationary pixel. Only a live lock from the previous frame can
        // vouch for a feature the current jitter phase missed. An expired lock still has a stored luminance.
        let historyLight = Swag.vecDot(history.xyz, Luminance)
        let historyLuma  = compressLuma(historyLight)
        let support      = previousLock.y > 0 ? compressed : nucleus
        if historyLuma > Swag.max(compressLuma(lumaHigh), support) * SimilarRatio + 1e-3 or
           historyLuma * SimilarRatio + 1e-3 < Swag.min(compressLuma(lumaLow), support)
        {
            lock = 0
        }

        // Clip toward the mean, within the deviations and the bounds of the neighborhood. At rest the jitter samples different
        // fractions of the same visible surfaces. Keep their full color range there. Tighten the box as the footprint moves into a new
        // pixel and the previous mixture of colors can leave a trail.
        let spread    = Swag.sqrt(Swag.max(m2 / 9 - mean * mean, 0.0_f32)) * mix(1.0_f32, 1.5_f32, visible)
        let least     = 0.08 * spread.x
        let deviation = cast(F32x4, [spread.x, Swag.max(spread.y, least), Swag.max(spread.z, least), spread.w]) * push.clipGamma
        let boxLow    = mix(low, Swag.max(low, mean - deviation), moving)
        let boxHigh   = mix(high, Swag.min(high, mean + deviation), moving)
        let center    = (boxLow + boxHigh) * 0.5
        let extent    = Swag.max((boxHigh - boxLow) * 0.5, 1e-5_f32)
        let offset    = toYCoCg(history) - center
        let units     = Swag.abs(offset / extent)
        let worst     = Swag.max(units.x, Swag.max(units.y, units.z))
        var clipped   = worst > 1 ? center + offset / worst : center + offset
        clipped.w = clamp(history.w, boxLow.w, boxHigh.w)

        // A locked texel keeps its history as it was.
        history = mix(Swag.max(fromYCoCg(clipped), 0.0_f32), history, lock)

        // The frames the history holds, of which a clipped history keeps the share the clipping left, so that its lowered confidence
        // persists over the next frames.
        let previousSamples = Swag.max(push.samples.sample(view.linear(), previous).x, 1)
        samples = Swag.min(previousSamples / Swag.max(mix(worst, 1.0_f32, lock), 1) + 1, RestSamples)

        // Keep bright subpixel coverage proportional to its radiance at rest. On moving pixels luminance weighting limits flicker as
        // the reprojected samples cross a pixel footprint. At rest the history is the running mean of the frames it holds, which
        // converges on the mean of the jitter sequence; in motion the steady weight keeps it responsive. Each frame resamples a moving
        // history, which blurs it: it keeps less as the motion grows, as the temporal upscaler does, so that a moving texture stays
        // sharp. A flat patch has no edge to catch up with. Keep more of its valid history while moving, without slowing disocclusions
        // or reactive draws.
        let motionBlend = Swag.min(push.blend * (1 + 0.125 * travelled * contrast), 0.5)
        let steady      = Swag.max(1 / samples, mix(1 / RestSamples, motionBlend, settling))
        let blend       = mix(steady, 1.0_f32, shown)
        samples = Swag.min(samples, 1 / blend)
        let currentWeight = blend * (1 + moving * Swag.vecDot(history.xyz, Luminance))
        let historyWeight = (1 - blend) * (1 + moving * Swag.vecDot(current.xyz, Luminance))
        result = mix(current, history, historyWeight / (currentWeight + historyWeight))
    }

    Swag.Shader.store(output, p, result)
    Swag.Shader.store(counts, p, [samples, lifetime, lockedAt, isStillGap and lifetime > 0 ? 1.0_f32 : 0.0_f32])
}
