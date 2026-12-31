#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[accumulateSignal]] and [[accumulateGather]].
struct TemporalPush
{
    view:                ConstElements!{ScreenView}     // Record of the view buffer.
    depth:               Sampled     // Depth of the G-buffer.
    normals:             Sampled     // Normals of the G-buffer.
    motion:              Sampled     // Motion of the G-buffer: current minus previous texture coordinates.
    current:             Sampled     // Signal of this frame, sampled.
    guide:               Sampled     // Guide of the signal's resolution.
    history:             Sampled     // Previous image of the history, sampled.
    previousDepth:       Sampled     // Linear depth of the previous frame, sampled.
    destination:         Texels!{.Rgba16F}     // Current image of the history.
    previousLength:      Sampled     // State of the previous history.
    historyLengthOutput: u32         // Image of the state of the current history, described at [[HistoryState]].
    scale:               u32         // Full-resolution texels per signal texel along each axis: 1 or 2.
    signalSize:          U32x2       // Texels of the signal.
    hitDistance:         Sampled     // Mean world-space distance to the signal's accepted hits, or zero.
    cut:                 Sampled     // Camera cut flag of the frame, sampled, with `TemporalCutTested`.
    flags:               u32         // `TemporalHistoryValid` and `TemporalCutTested`.
    blend:               f32         // Weight of the current signal in a steady state.
    depthTolerance:      f32         // Relative depth difference past which the history is dropped.
    clipGamma:           f32         // Deviations of the neighborhood the history may stay from its mean.
    probeAge:            u32         // Frames since the cascades were initialized.
    editAge:             u32         // Frames since the last edit of the lighting, the largest value while it is animated.
}

const TemporalHistoryValid = 1_u32     // The previous image holds the last frame's result.
const TemporalCutTested    = 2_u32     // `cut` holds whether the frame is a camera cut, which drops the history.

// The signals that the temporal pass accumulates.
enum TemporalSignal: u32
{
    Occlusion
    Reflections
    Diffuse
    Gather
}

// Most samples a history counts. A still view reaches it: its weight then falls below the steady blend, so that the noise of
// the signal keeps averaging out instead of settling at the level a fixed weight leaves.
const MaxHistoryLength = 64.0_f32

// Frames a gather history keeps when its light has changed.
private const GatherRestartLength = 16.0_f32

// The history cannot see by itself a change smaller than the noise of a frame, which is a fifth of the light where a small
// bright surface lights a room. The application knows when it edits the lighting: the history then counts the frames since the
// edit, or this many.
private const GatherEditLength = 8.0_f32

// The signal around the texels of a workgroup. A wider group shares the halo between the blocks of the gather, which
// reconstructs a wide neighborhood for each texel, within the 128 invocations that every device has. Broad reflections read a
// second ring.
private const TileCells       = 10 * 10
private const BroadTileCells  = 12 * 12
private const GatherTileCells = 18 * 10
private groupshared var TileValues:       [TileCells] F32x4
private groupshared var TileGuides:       [TileCells] F32x4
private groupshared var TileHits:         [TileCells] f32
private groupshared var BroadTileValues:  [BroadTileCells] F32x4
private groupshared var BroadTileGuides:  [BroadTileCells] F32x4
private groupshared var BroadTileHits:    [BroadTileCells] f32
private groupshared var TileRoughness:    [BroadTileCells] f32
private groupshared var IsTileTraced:     u32     // Whether a signal texel of the tile traces reflections.
private groupshared var GatherTileValues: [GatherTileCells] F32x4
private groupshared var GatherTileGuides: [GatherTileCells] F32x4

private func tileValues!{Signal: TemporalSignal}()->[*] F32x4
{
    if Signal == .Gather
    {
        return ref GatherTileValues[0]
    }
    else if Signal == .Reflections
    {
        return ref BroadTileValues[0]
    }
    else
    {
        return ref TileValues[0]
    }
}

private func tileGuides!{Signal: TemporalSignal}()->[*] F32x4
{
    if Signal == .Gather
    {
        return ref GatherTileGuides[0]
    }
    else if Signal == .Reflections
    {
        return ref BroadTileGuides[0]
    }
    else
    {
        return ref TileGuides[0]
    }
}

private func tileHits!{Signal: TemporalSignal}()->[*] f32
{
    if Signal == .Reflections
    {
        return ref BroadTileHits[0]
    }
    else
    {
        return ref TileHits[0]
    }
}

// Returns whether a signal is a light, which the pass measures and clips in YCoCg.
private func isLight(signal: TemporalSignal)->bool => signal != .Occlusion

// Converts a signal to the space where its neighborhood is measured, and back.
private func toSpace!{Signal: TemporalSignal}(value: F32x4)->F32x4   => isLight(Signal) ? toYCoCg(value) : value
private func fromSpace!{Signal: TemporalSignal}(value: F32x4)->F32x4 => isLight(Signal) ? fromYCoCg(value) : value

// Returns how much of the light of two hits belongs together, from their distances. A missing one does not restrict its neighbor.
func hitAgreement(center, other: f32)->f32
{
    if center <= 0 or other <= 0
    {
        return 1
    }

    return Swag.exp(-Swag.abs(center - other) / Swag.max(Swag.min(center, other) * 0.1, 0.05))
}

// Returns the nearest signal texel of a texel at `position`, in signal texels.
private func nearestCell(position: F32x2)->S32x2 => cast(S32x2, Swag.floor(position + 0.5))

// The state of a history: its length, in samples a clipping may cut, then for a visibility whether it left the box of the frame,
// for a light its noise. Reflections store a signed change in [-1, 1], or a recent reactive weight above that range.
// The gather adds its signed change and its recent motion.
private alias HistoryState = F32x4

// The history of a surface.
private struct SurfaceHistory
{
    value:   F32x4
    state:   HistoryState
    support: f32     // Share of the bilinear footprint that lies on the surface.
}

// Returns the history at `uv` of a surface at linear depth `depth`.
//
// Drop bilinear taps across depth boundaries before interpolating radiance or coverage.
private func surfaceHistory(push: *const TemporalPush, view: *const ScreenView, uv: F32x2, depth: f32)->SurfaceHistory
{
    let errors    = Swag.abs(Swag.Shader.gather(push.previousDepth.texture(), view.nearest().sampler(), uv).wzxy - depth)
    let tolerance = push.depthTolerance * view.reach(depth)
    if Swag.vecAll(errors <= tolerance)
    {
        return {push.history.sample(view.linear(), uv), push.previousLength.sample(view.linear(), uv), 1}
    }

    let size     = push.previousDepth.extent()
    let position = uv * cast(F32x2, size) - 0.5
    let base     = cast(S32x2, Swag.floor(position))
    let f        = fraction(position)
    var result: SurfaceHistory
    for i in 4_s32
    {
        if errors[i] > tolerance
        {
            continue
        }

        let offset: S32x2 = [i & 1, i >> 1]
        let tent          = Swag.vecSelect(offset == 1, f, 1 - f)
        let weight        = tent.x * tent.y
        let tap           = Swag.min(Swag.max(base + offset, 0), size - 1)
        result.support += weight
        result.value   += push.history.fetch(tap) * weight
        result.state   += push.previousLength.fetch(tap) * weight
    }

    let share = 1 / Swag.max(result.support, 1e-5)
    result.value *= share
    result.state *= share
    return result
}

// The offsets of the four taps of the gather, which a quarter turn takes from one to the next.
struct GatherTaps
{
    offset:  S32x2
    tangent: S32x2     // Pixels along an entering edge, when the taps keep one pair on the receiver.
    inward:  S32x2     // Pixels of the other pair away from the edge.
    weight:  f32
}

// A new gather has no history to average out tile noise, even on a still camera.
// Retire the compact stratified pattern over the confidence ramp of historyConfidence.
func gatherWarmup(age: u32)->f32 => 1 - smoothstep(3, 14, cast(f32, age))

// Each of the nine signal texels in the reconstruction kernel samples a different
// quadrant offset. A quarter turn preserves its distance and Gaussian weight.
func stationaryGatherTaps(cell: S32x2, coverage, warmup: f32)->GatherTaps
{
    let isAxial = ((cell.x ^ cell.y) & 1) == 0
    var result  = GatherTaps{offset: [isAxial ? 0 : -12, -12], weight: (isAxial ? 1.5_f32 : 1.0_f32) * mix(1.0_f32, 0.15, smoothstep(0.25, 0.9, coverage))}
    if warmup > 0
    {
        // Reach the neighboring tiles without spreading a contact shadow as far as a pan.
        let phase: S32x2 = [cell.x % 3, cell.y % 3]
        let compact      = cast(F32x2, phase * 6 + 4)
        result.weight = mix(result.weight, 4 * Swag.exp2(-Swag.vecDot(compact, compact) / 192), warmup)
        let tap = mix(cast(F32x2, Swag.abs(result.offset)), compact, warmup)
        result.offset = cast(S32x2, tap * 0.5 + 0.5) * 2
    }

    return result
}

// Returns the taps of a signal texel that stands for the pixel around `p`, for a motion of `travel` pixels.
private func gatherTaps(push: *const TemporalPush, view: *const ScreenView, cell: S32x2, p, travel: F32x2, coverage, facing, moving: f32)->GatherTaps
{
    var result = stationaryGatherTaps(cell, coverage, gatherWarmup(push.probeAge))
    if moving <= 0
    {
        return result
    }

    // In motion spread the same four taps per texel over a wider grid.
    let phase: S32x2 = [cell.x % 3, cell.y % 3]
    let quadrant     = cast(F32x2, phase * 12 + 6)

    // Translation can carry distant taps past an occluder. Keep the wider footprint on turns and where the viewport cuts off
    // taps. At grazing angles a pixel spans more of the receiver. Limit the footprint there to avoid blending across local shadows.
    let room        = Swag.min(p, view.viewport.xy - p)
    let localRadius = mix(176.0_f32, 384, smoothstep(0.5, 0.9, facing))
    let radius      = view.isEyeStill() ? 896.0_f32 : mix(896.0_f32, localRadius, smoothstep(16, 32, Swag.min(room.x, room.y)))
    result.weight = mix(result.weight, 4 * Swag.exp2(-Swag.vecDot(quadrant, quadrant) / radius), moving)

    // Keep taps on the signal grid as the camera starts or stops.
    let tap = mix(cast(F32x2, Swag.abs(result.offset)), quadrant, moving)
    result.offset = cast(S32x2, Swag.Shader.roundEven(tap / cast(f32, push.scale))) * cast(s32, push.scale)

    // A narrow receiver entering the view can lose all four taps: two are off screen and the others land across a depth edge.
    // Keep one pair on the receiver and move the other pair inward.
    let isVertical = Swag.abs(travel.x) > Swag.abs(travel.y)
    let speed      = isVertical ? travel.x : travel.y
    let edge       = speed > 0 ? p : view.viewport.xy - p
    if (isVertical ? edge.x : edge.y) >= 16
    {
        return result
    }

    // Interleave nine distances along the edge over the 3x3 kernel. Near a corner keep the compact grid while its nearest taps can
    // reach history. Once the incoming strip is wider than that radius even a single tangent can support a narrow receiver.
    const First  = 8_s32
    const Stride = 6_s32
    if Swag.abs(speed) > 6 or (isVertical ? room.y : room.x) >= cast(f32, First + 8 * Stride)
    {
        let along  = First + Stride * (phase.x + 3 * phase.y)
        let across = speed > 0 ? 12_s32 : -12_s32
        result.tangent = isVertical ? cast(S32x2, [0, along]) : cast(S32x2, [along, 0])
        result.inward  = isVertical ? cast(S32x2, [across, 0]) : cast(S32x2, [0, across])
        result.weight  = 2
    }

    return result
}

// Returns the light of a texel of the gather with that of the probes around it.
//
// A single probe can supply the entire 3 by 3 upsampling kernel. Sample independent tiles before estimating its moments. Measure
// point-to-plane separation in view space so a receding floor still accepts distant taps.
private func gatherNeighborhood(push: *const TemporalPush, view: *const ScreenView, cell: S32x2, center: *const SignalGuide, value: F32x4)->F32x4
{
    if center.depth <= 0
    {
        return value
    }

    // The points of an orthographic pixel all have the same position across the view.
    let normal     = turn(view.view, center.normal)
    let texelScale = 2 * view.viewport.zw / view.projection.xy
    let pixel      = view.signalPixel(cell, push.scale, view.signalOffset(push.scale))
    let p          = cast(F32x2, pixel) + 0.5
    let across     = view.isOrthographic() ? splat2(0) : (view.opticalClip(p * view.viewport.zw) - view.jitter.xy) / view.projection.xy
    let footprint  = Swag.max(Swag.abs(texelScale.y) * view.spread(center.depth), 1e-6)
    let motion     = push.motion.fetch(pixel).xyz
    let travel     = motion.xy * view.viewport.xy
    let moving     = smoothstep(0.35, 1.8, Swag.vecLength(travel))
    let taps       = gatherTaps(push, view, cell, p, travel, value.w, Swag.abs(normal.z), moving)

    var sum        = value.xyz * value.w
    var total      = value.w
    var supportSum = 1.0_f32
    var consistent = splat3(0)
    var dimmest    = 1e30_f32
    var brightest  = 0.0_f32
    var anchors    = 0_u32
    var offset     = taps.offset
    for i in 4_u32
    {
        offset = [-offset.y, offset.x]
        var at = offset
        if Swag.vecAny(taps.tangent != 0)
        {
            at = (i < 2 ? taps.tangent : -taps.tangent) + ((i & 1) == 0 ? cast(S32x2, [0, 0]) : taps.inward)
        }

        // Full or half resolution. At half resolution all offsets are even, including edge taps,
        // so the shift is exact for negative offsets too and avoids a vector division per tap.
        let q = cell + (at >> cast(s32, push.scale - 1))
        if Swag.vecAny(q < 0) or Swag.vecAny(q >= cast(S32x2, push.signalSize))
        {
            continue
        }

        let other   = readGuide(push.guide, q)
        let away    = other.depth - center.depth
        let shift   = across * away + cast(F32x2, at) * texelScale * view.spread(other.depth)
        let plane   = Swag.abs(Swag.vecDot(normal, cast(F32x3, [shift.x, shift.y, -away]))) / footprint
        let support = smoothstep(0.8, 0.99, Swag.vecDot(center.normal, other.normal)) * (1 - smoothstep(0.25, 1, plane))
        let light   = push.current.fetch(q)
        let share   = taps.weight * support
        supportSum += share
        sum        += light.xyz * (share * light.w)
        total      += share * light.w
        if support > 0.65 and light.w > 0.75
        {
            let brightness = Swag.vecDot(light.xyz, Luminance)
            dimmest    = Swag.min(dimmest, brightness)
            brightest  = Swag.max(brightest, brightness)
            consistent += light.xyz
            anchors    += 1
        }
    }

    // Reconstruct a dark outlier only when nearby independent probes agree on the same plane. Requiring agreement retains diffuse
    // shadow boundaries.
    var light = sum / Swag.max(total, 1e-6)
    if anchors >= 3 and
       dimmest > 1e-4 and
       value.w > 0.35 and
       brightest < 1.85 * dimmest and
       Swag.vecDot(light, Luminance) < 0.85 * dimmest
    {
        let unstable = Swag.max(1 - historyConfidence(push, view, pixel, motion), 0.7 * moving)

        // Use the dim end of the agreeing neighborhood to bound the correction.
        let mean = Swag.vecDot(consistent / cast(f32, anchors), Luminance)
        light = mix(light, consistent * (dimmest / Swag.max(mean * cast(f32, anchors), 1e-6)), 0.75 * unstable)
    }

    // Leave uncovered pixels to the lighting fallback if no same-plane probe supports them.
    return [light.x, light.y, light.z, Swag.max(value.w, total / supportSum)]
}

// Returns how much the history of a pixel of the gather can be trusted, from its length.
private func historyConfidence(push: *const TemporalPush, view: *const ScreenView, pixel: S32x2, motion: F32x3)->f32
{
    if (push.flags & TemporalHistoryValid) == 0
    {
        return 0
    }

    let uv = view.previousRasterCoordinates(texelCenter(pixel, view.viewport.xy), motion.xy, push.previousDepth)
    if Swag.vecAny(uv < 0) or Swag.vecAny(uv >= 1)
    {
        return 0
    }

    let previous = cast(S32x2, uv * cast(F32x2, push.previousDepth.extent()))
    let expected = Swag.exp2(motion.z)
    if Swag.abs(push.previousDepth.fetch(previous).x - expected) >= Swag.min(push.depthTolerance, 0.02) * expected
    {
        return 0
    }

    return smoothstep(3, 14, push.previousLength.fetch(previous).x)
}

// Returns the light of a receiver that has just entered the view.
//
// A turn exposes a strip of receivers with no history. Their first packets share the noise of a tile. Borrow light from farther
// inside the previous frame only if two depths there continue the plane through the receiver. This changes the initial estimate,
// never the number of samples it owns.
private func enteringGather(push: *const TemporalPush, view: *const ScreenView, current: F32x4, previous: F32x2, motion: F32x3, speed, age: f32)->F32x4
{
    if age >= 4 or speed <= 1 or speed >= 48 or current.w <= 0
    {
        return current
    }

    // A turn exposes adjacent strips of the same plane. Sample the previous frame across a whole camera step to avoid copying one
    // probe packet at the same phase into every strip. Keep the extra half step for parallax on translation.
    let isTurning = view.isEyeStill()
    let start     = isTurning ? 1.0_f32 : 1.5_f32
    let q         = previous + start * motion.xy
    let r         = previous + (start + 1) * motion.xy
    if Swag.vecAny(Swag.min(q, r) < 0) or Swag.vecAny(Swag.max(q, r) >= 1)
    {
        return current
    }

    // In perspective reciprocal depth is affine along a projected plane. Extrapolate the two depths back to step zero.
    let z: F32x2 = [push.previousDepth.sample(view.linear(), q).x, push.previousDepth.sample(view.linear(), r).x]
    if Swag.min(z.x, z.y) <= 0
    {
        return current
    }

    let expected = Swag.exp2(motion.z)
    let relative = view.lens.w == 0 ? expected / z : z / expected
    let error    = Swag.abs(Swag.vecDot(relative - 1, cast(F32x2, [start + 1, -start])))
    let plane    = 1 - smoothstep(0.002, 0.01, error)
    let reach    = smoothstep(1, 2, speed) * (1 - smoothstep(24, 48, speed))
    var prior    = push.history.sample(view.linear(), q)
    if isTurning and plane > 0
    {
        let farther  = push.history.sample(view.linear(), r)
        let middle   = push.history.sample(view.linear(), 0.5 * (q + r))
        let coverage = Swag.min(prior.w, Swag.min(middle.w, farther.w))
        prior = mix(prior, 0.25 * (prior + farther) + 0.5 * middle, coverage)
    }

    let weight = 0.84 * plane * reach * (1 - smoothstep(1, 4, age))
    return mix(current, toYCoCg(prior), weight * Swag.min(current.w, prior.w))
}

private func storeState!{Signal: TemporalSignal}(push: *const TemporalPush, pixel: S32x2, state: HistoryState)
{
    if Signal == .Gather
    {
        Swag.Shader.store(imageAt!{.Rgba16F}(push.historyLengthOutput), pixel, state)
    }
    else
    {
        Swag.Shader.store(imageAt!{.Rg32F}(push.historyLengthOutput), pixel, state)
    }
}

// The tile of the signal that a workgroup shares.
private struct SignalTile
{
    first: S32x2     // Signal texel of its first place.
    size:  S32x2
}

private impl SignalTile
{
    mtd const placeOf(cell: S32x2)->s32
    {
        let at = cell - .first
        return at.y * .size.x + at.x
    }
}

// Loads the share of this invocation in the tile of its workgroup and its halo.
private func loadTile!{Signal: TemporalSignal}(push: *const TemporalPush, view: *const ScreenView, tile: SignalTile, lane, lanes: u32)
{
    let values = tileValues!{Signal}()
    let guides = tileGuides!{Signal}()
    let last   = cast(S32x2, push.signalSize) - 1
    var i      = lane
    while i < cast(u32, tile.size.x * tile.size.y)
    {
        let place     = cast(s32, i)
        let at: S32x2 = [place % tile.size.x, place / tile.size.x]
        let slot      = i
        i += lanes
        let cell  = Swag.min(Swag.max(tile.first + at, 0), last)
        var value = push.current.fetch(cell)
        if Signal == .Reflections
        {
            // A negative coverage marks a surface whose reflection is not traced. It is no miss: its neighbors must not lose coverage
            // to it.
            if value.w < 0
            {
                values[slot]        = value
                guides[slot]        = splat4(0)
                BroadTileHits[slot] = 0
                TileRoughness[slot] = 1
                continue
            }

            discard Swag.Shader.atomicOr(ref IsTileTraced, 1)
        }

        // YCoCg is linear. Transform once per shared texel and reuse its first moment for both the spatial estimate and the history
        // bounds.
        let guide = readGuide(push.guide, cell)
        if Signal == .Gather
        {
            value = gatherNeighborhood(push, view, cell, ref guide, value)
        }

        values[slot] = toSpace!{Signal}(value)
        guides[slot] = [guide.depth, guide.normal.x, guide.normal.y, guide.normal.z]
        if Signal == .Reflections
        {
            TileRoughness[slot] = guide.roughness
        }

        if Signal == .Reflections or Signal == .Diffuse
        {
            tileHits!{Signal}()[slot] = push.hitDistance.fetch(cell).x
        }
    }
}

// The lobe of a reflection, in pixels.
private struct ReflectionLobe
{
    broadness: f32     // From 0, where the rays of a pixel see nearly the same point, to 1.
    width:     f32     // Diameter of the outgoing directions.
    parallax:  f32     // Motion of what it reflects.
}

// The signal around a texel, and its moments.
private struct Neighborhood
{
    mean:        F32x4
    deviation:   F32x4
    low, high:   F32x4
    total:       f32     // Weight of the texels on the same surface.
    confidence:  f32     // Their share of the kernel.
    momentTotal: f32     // Their weight in the moments.
    litTexels:   f32     // How many of them the moments come from.
    reactive:    f32     // Share of the moments from reflections of a changing texture.
}

// Reconstructs the signal at a texel, and measures its moments in the same neighborhood.
//
// `phased`, from zero to one, evens out the weights of the phases of the kernel.
private func measureNeighborhood!{Signal: TemporalSignal}(push: *const TemporalPush, tile: SignalTile, position: F32x2, surface: *const GBufferSample, depth, phased, broadness: f32)->Neighborhood
{
    const IsColor    = isLight(Signal)
    const HasHits    = Signal == .Reflections or Signal == .Diffuse
    const DepthSigma = Signal == .Reflections ? 0.02_f32 : 0.05_f32
    let values    = tileValues!{Signal}()
    let guides    = tileGuides!{Signal}()
    let nearest   = nearestCell(position)
    var centerHit = 0.0_f32
    if HasHits
    {
        let place = tile.placeOf(nearest)
        centerHit = Swag.abs(tileHits!{Signal}()[place])
        if push.scale > 1
        {
            // At a silhouette the nearest half-resolution ray can belong to the other surface. Its distance would suppress even the
            // hits on this receiver.
            let center = guides[place]
            if geometricSimilarity(depth, surface.normal, center.x, center.yzw, DepthSigma) < 0.5
            {
                centerHit = 0
            }
        }
    }

    var result       = Neighborhood{low: splat4(1e30), high: splat4(-1e30)}
    var m1, m2: F32x4
    var spatialTotal = 0.0_f32
    var squares      = 0.0_f32
    var changing     = 0.0_f32
    let radius       = Signal == .Reflections and broadness != 0 ? 2_s32 : 1_s32

    // A clamped halo lane aliases the border. Count each real observation once, including phases where the nearest signal cell is
    // off the grid.
    let firstTap = Swag.max(-nearest, -radius)
    let lastTap  = Swag.min(cast(S32x2, push.signalSize) - 1 - nearest, radius)
    for y in firstTap.y to lastTap.y
    {
        for x in firstTap.x to lastTap.x
        {
            let cell: S32x2 = nearest + cast(S32x2, [x, y])
            let place       = tile.placeOf(cell)
            let value       = values[place]
            if Signal == .Reflections
            {
                if value.w < 0
                {
                    continue
                }
            }

            // A diffuse receiver of the gather integrates every distance. The plane and normal tests already reject a different receiver.
            let tapHit = HasHits ? tileHits!{Signal}()[place] : 0.0_f32
            var distanceWeight = HasHits ? hitAgreement(centerHit, Swag.abs(tapHit)) : 1.0_f32
            let delta = cast(F32x2, cell) - position
            var spatial: f32
            if Signal == .Reflections
            {
                // Reconstruct the lobe on a newly visible surface before it has history. A rough reflection can legitimately include both
                // nearby and distant hits.
                let tent = Swag.max(1 - Swag.abs(delta), 0.0_f32)
                spatial  = tent.x * tent.y + 0.01
                if radius > 1
                {
                    spatial        = Swag.max(Swag.abs(x), Swag.abs(y)) > 1 ? 0.0_f32 : spatial
                    spatial        = mix(spatial, Swag.exp(-0.25 * Swag.vecDot(delta, delta)), broadness)
                    distanceWeight = mix(distanceWeight, 1, broadness)
                }

                // Coplanar parts of a patterned surface can reflect very different lobes.
                let ratio = (Swag.min(surface.roughness, TileRoughness[place]) + 0.02) / (Swag.max(surface.roughness, TileRoughness[place]) + 0.02)
                spatial *= ratio * ratio
            }
            else
            {
                spatial = Swag.exp(-0.5 * Swag.vecDot(delta, delta))
                if Signal == .Gather
                {
                    spatial = mix(spatial, 1, phased)
                }
            }

            // Rejected surfaces must not widen the visibility or coverage bounds.
            spatialTotal += spatial
            let other      = guides[place]
            let similarity = geometricSimilarity(depth, surface.normal, other.x, other.yzw, DepthSigma)
            if other.x <= 0 or similarity < 1e-3
            {
                continue
            }

            // Every compatible ray counts toward coverage. Only its conditional radiance and variance use the hit-distance weight.
            let weight = spatial * similarity
            let moment = IsColor ? weight * value.w * distanceWeight : weight
            m1 += value * cast(F32x4, [moment, moment, moment, weight])
            m2 += value * value * moment
            if Signal == .Reflections
            {
                changing += tapHit < 0 ? moment : 0.0_f32
            }

            result.momentTotal += moment
            result.total       += weight
            result.low         = Swag.min(result.low, value)
            result.high        = Swag.max(result.high, value)
            squares            += moment * moment
        }
    }

    let moments = Swag.max(result.momentTotal, 1e-12)
    result.confidence = clamp(result.total / Swag.max(spatialTotal, 1e-4), 0.1, 1)
    result.mean       = m1 / moments
    result.mean.w     = m1.w / Swag.max(result.total, 1e-12)
    result.deviation  = Swag.sqrt(Swag.max(m2 / moments - result.mean * result.mean, 0.0_f32))
    result.litTexels  = result.momentTotal * result.momentTotal / Swag.max(squares, 1e-12)
    result.reactive   = changing / Swag.max(result.momentTotal, 1e-6)
    return result
}

// A history once the neighborhood of the frame has bounded it.
private struct RectifiedHistory
{
    value:       F32x4
    persistence: f32     // Share of its samples that it keeps.
    noise:       f32     // Mean distance of the history to the light of the frames.
    outside:     f32     // Whether a visibility left the box of the frame.
}

// Bounds the history by the neighborhood of the frame, so that it cannot keep what the scene no longer shows.
private func rectifyHistory!{Signal: TemporalSignal}(push: *const TemporalPush, value: F32x4, state: HistoryState, around: *const Neighborhood, speed, clipWeight: f32)->RectifiedHistory
{
    if not isLight(Signal)
    {
        // A visibility history leaves the box of one still frame for one frame before it is clamped: a half-resolution neighborhood
        // whose few directions all miss a nearby occluder is noise that seldom repeats in the next frame, while a moved occluder stays
        // outside and is followed one frame later.
        let spread    = around.deviation * push.clipGamma
        let clamped   = clamp(value, Swag.min(around.low, around.mean - spread), Swag.max(around.high, around.mean + spread))
        let isOutside = Swag.vecAny(Swag.abs(clamped - value) > 0.02)
        let isKept    = isOutside and state.y < 0.5 and speed < 0.5

        // Some phases of a reduced grid find only a few compatible samples on a thin contact. That small footprint can
        // blend into a depth-validated history, but should not snap it to the bounds of those samples.
        let support = push.scale > 1 ? smoothstep(0.15, 0.65, around.confidence) : 1.0_f32
        return {isKept ? value : mix(value, clamped, support), 1, 0, isOutside ? 1.0_f32 : 0.0_f32}
    }

    // The deviation of a neighborhood whose light comes from one or two texels, as where most rays of a dim crevice miss, measures
    // nothing of the noise of the signal: it is near zero, and would clip every history back to the noisy current light. Only a
    // neighborhood of enough lit texels bounds the history.
    var result  = RectifiedHistory{value: value, persistence: 1, noise: state.y}
    let bounded = clipWeight * smoothstep(1.5, 4, around.litTexels)
    if bounded <= 0 or around.momentTotal <= 0.05 or value.w <= 1e-4
    {
        return result
    }

    // Rectify the light without resetting the coverage estimate. An empty neighborhood is a set of misses, so its contribution
    // decays by blending.
    //
    // The noise is the mean distance of the history to the frame's light, over about eight frames, in luminance; for a normal noise
    // the deviation is a quarter larger. The clipping of a still texel of a diffuse light also allows it: the rays of neighboring
    // texels are reused by each other in the resolve, so the deviation of one frame's neighborhood measures less than the noise of
    // the frame.
    let away  = value.xyz / value.w - around.mean.xyz
    let still = Signal != .Reflections and speed < 0.5 ? state.y * 1.25 : 0.0_f32
    let units = Swag.abs(away / Swag.max(Swag.max(around.deviation.xyz, still) * push.clipGamma, 1e-4))
    let worst = Swag.max(units.x, Swag.max(units.y, units.z))
    result.noise = mix(state.y, Swag.abs(away.x), 0.125)
    if worst > 1
    {
        // The confidence of a clipped history persists: it keeps only the share of its samples the clipping left, and the next frames
        // follow the signal.
        let clipped = mix(value.xyz, (around.mean.xyz + away / worst) * value.w, bounded)
        result.value       = [clipped.x, clipped.y, clipped.z, value.w]
        result.persistence = mix(1.0_f32, 1 / worst, bounded)
    }

    return result
}

// Returns the samples that a history of `previous` ones counts with this frame, once the clipping left it the share `persistence` of them.
func historyLength(previous, persistence: f32)->f32 => Swag.min(Swag.max(previous, 0) * persistence + 1, MaxHistoryLength)

// Returns the least weight of this frame: that of one of `length` samples, but no less than `steady`.
//
// `confidence` is the part of the samples of this frame that its neighborhood trusts.
func frameWeight(steady, length, confidence: f32)->f32 => Swag.max(steady, 1 / (length * confidence))

// What a pass keeps for the next frame.
private struct TemporalResult
{
    value: F32x4
    state: HistoryState
}

// Blends the gathered light with its history.
private func blendGather(push: *const TemporalPush, current, history: F32x4, state: HistoryState, around: *const Neighborhood, rectified: *const RectifiedHistory, speed: f32)->TemporalResult
{
    let previousLength = Swag.max(state.x, 0)
    let edits          = Swag.max(GatherEditLength, cast(f32, Swag.min(push.editAge, 65535)) + 1)
    var length         = Swag.min(historyLength(previousLength, rectified.persistence), edits)
    let moving         = smoothstep(0, 1, speed)
    let still          = 1 - moving
    let steady         = mix(1 / MaxHistoryLength, 0.65 * push.blend, moving)

    // Diffuse radiance follows the surface even during a fast pan. Only shorten its accepted history when the current rays also see
    // a change in coverage. Newly visible surfaces already start with a single sample in the depth test.
    let coverageChange = Swag.max(around.low.w - history.w, history.w - around.high.w)
    let motionBlend    = Swag.min(speed * 0.08, Swag.max(coverageChange, 0))
    var alpha          = clamp(Swag.max(frameWeight(steady, length, around.confidence), motionBlend), 0, 1)

    // The first estimates use cold world probes. Discount them while those probes settle, then accumulate the stable lighting. New
    // receivers in an established volume already see converged indirect light. Do not restart the cold-volume ramp after a pan.
    let warming = (1 - smoothstep(16, 32, length)) * (1 - smoothstep(24, 48, cast(f32, push.probeAge)))

    // Preserve a longer history on noisy stationary surfaces. Give coherent changes outside both the spatial and temporal noise
    // bands more weight, without weakening disocclusion rejection.
    let scaleY   = Swag.max(Swag.abs(around.mean.x), 1e-4)
    let noise    = smoothstep(0.01, 0.18, rectified.noise / scaleY)
    let residual = Swag.abs(current.x * history.w - history.x * current.w)
    let band     = Swag.max(rectified.noise + around.deviation.x, 0.03 * scaleY)
    let change   = smoothstep(3, 6, residual / Swag.max(band * current.w * history.w, 1e-6))

    // Follow the warming probe volume quickly on quiet receivers. Keep averaging where the current gather is noisy.
    alpha = Swag.max(alpha, mix(0.25_f32, 0.10, noise) * warming * still)
    alpha = mix(alpha, alpha * 0.45, still * (0.45 + 0.55 * noise) * smoothstep(32, 48, length))
    alpha = Swag.max(alpha, 0.025 * change * still * (1 - noise))

    // Compare conditional radiance, not premultiplied energy: a change in probe coverage alone is not a change of lighting. Repeated
    // deviations on the same side of the history reinforce one another.
    let validLight  = smoothstep(0.05, 0.2, Swag.min(current.w, history.w))
    let delta       = around.mean.x - history.x / Swag.max(history.w, 1e-4)
    let motionTrace = Swag.max(moving, state.w * 0.94)
    let uncertainty = Swag.max(mix(0.55_f32, 1, motionTrace) * Swag.max(state.y, around.deviation.x), 0.06 * scaleY)
    let evidence    = clamp(delta / uncertainty, -1, 1) * validLight * smoothstep(0.1, 0.5, around.confidence)

    // Keep a short local response after motion stops. On a static surface require stronger evidence to avoid chasing ray noise, on a
    // noisy receiver as much as on a quiet one: the frames must lie on the same side of the history sixteen times in a row or so,
    // which the noise of the rays does once in thousands of frames. Use evidence from earlier frames only. Giving a bright outlier
    // extra weight in its own frame biases the accumulated result.
    let before    = Swag.abs(state.z)
    let threshold = mix(0.97_f32, 0.70, motionTrace)
    let fast      = smoothstep(threshold, Swag.min(threshold + 0.3, 1), before)
    let recent    = smoothstep(0.05, 0.5, motionTrace)
    let stable    = 1 - smoothstep(0.2, 0.5, before)

    // After a pan, average the uncertain receivers while coherent changes use a shorter effective sample count.
    alpha *= 1 - stable * mix(0.30_f32, 0.52, moving) * smoothstep(20, 40, previousLength)

    // A reprojected, stable receiver can retain its samples after a pan. Only shorten the history for a consistent change.
    let refresh = (0.01 + 0.12 * smoothstep(0.25, 0.65, before)) * recent * still

    // A change that persists restarts the average at a few frames. The history then goes on as the mean of the frames that follow: a
    // short burst toward the frame's light would keep the noise of those few frames as a stain for as long as the history lasts.
    let restart = fast * validLight * around.confidence
    length = mix(length, Swag.min(length, GatherRestartLength), restart)
    alpha  = Swag.max(alpha, Swag.max(refresh * validLight * around.confidence, restart / GatherRestartLength))
    return {mix(history, current, alpha), [length, rectified.noise, mix(state.z, evidence, 0.20), motionTrace]}
}

// A reactive reflection uses its history to follow the changing source. Keep that evidence in the second channel
// until it fades, then resume tracking the signed discrepancy that adapts an ordinary reflection's history.
private func reflectionState(reactive, signal: f32)->f32 => reactive > 0.04 ? 1 + 2 * reactive : signal

// Blends the light of the reflections with its history.
private func blendReflections(push: *const TemporalPush, current, history: F32x4, state: HistoryState, around: *const Neighborhood, rectified: *const RectifiedHistory, lobe: ReflectionLobe, speed: f32)->TemporalResult
{
    // A change of viewing direction smaller than the specular lobe leaves much of the same reflected light on this surface. Keep
    // those accepted samples. Follow a change in the fraction of the lobe the screen can supply.
    let travel      = lobe.parallax / (12.5 + lobe.width)
    let travel2     = travel * travel
    var motionBlend = mix(travel, travel2 / (1 + travel2), lobe.broadness)
    motionBlend = Swag.max(motionBlend, smoothstep(0.5, 5, speed) * Swag.abs(current.w - history.w))

    // The broad lobe hides small changes from a single-frame clip. Track the signed discrepancy instead. Consistent changes move the
    // average, while bright and dark ray noise cancel out.
    var length = historyLength(state.x, rectified.persistence)
    let delta  = current.x * history.w - history.x * current.w
    let spread = Swag.max(around.deviation.x, 0.1 * Swag.abs(around.mean.x))
    let signal = clamp(delta / Swag.max(spread * history.w * current.w, 1e-5), -1, 1)
    let rate   = mix(0.16_f32, 0.25, smoothstep(0.5, 2, lobe.parallax))
    let previousReactive = Swag.max(state.y - 1, 0) * 0.5
    let previousSignal   = state.y > 1 ? 0.0_f32 : state.y
    let change = smoothstep(0.35, 0.75, Swag.abs(previousSignal)) * lobe.broadness
    length = mix(length, Swag.min(length, 4), change)

    // A display's luminance marks its reflection. When it turns black, the marker vanishes too. Let the recent marker
    // release this history when the current samples agree that the lobe is darker.
    var reactive = smoothstep(0, 0.5, around.reactive)
    if previousReactive > 0.04 and lobe.broadness > 0 and delta < 0
    {
        let loss    = (-delta - 2 * around.deviation.x * history.w * current.w) / Swag.max(history.x * current.w, 1e-4)
        let release = lobe.broadness * smoothstep(0.04, 0.35, previousReactive) * smoothstep(0.35, 0.85, loss)
        reactive = Swag.max(reactive, release)
    }

    length      = mix(length, 1, reactive)
    motionBlend = Swag.max(motionBlend, reactive)
    let recent  = Swag.max(around.reactive, previousReactive * 0.75)

    // A pixel of parallax can move a mirror image completely, but scarcely changes a broad lobe. Use the same projected width as the
    // clipping and travel tests instead of restarting the moving blend at one pixel on every advancing frame.
    let moving     = mix(smoothstep(0, 1, speed), smoothstep(0, Swag.max(1, 0.25 * lobe.width), lobe.parallax), lobe.broadness)
    let confidence = mix(around.confidence, 1, lobe.broadness)
    let steady     = mix(1 / MaxHistoryLength, push.blend, moving)
    let alpha      = clamp(Swag.max(frameWeight(steady, length, confidence), motionBlend), 0, 1)
    return {mix(history, current, alpha), [length, reflectionState(recent, mix(previousSignal, signal, rate)), 0, 0]}
}

// Blends an occlusion or a diffuse light with its history.
private func blendSignal!{Signal: TemporalSignal}(push: *const TemporalPush, current, history: F32x4, state: HistoryState, around: *const Neighborhood, rectified: *const RectifiedHistory, speed: f32)->TemporalResult
{
    // Screen radiance can change as a hit enters or leaves the view. Follow it during motion and accumulate longer once the view
    // settles. Occlusion belongs to the receiver. A camera pan alone does not expose a new surface after a successful depth test.
    //
    // Diffuse radiance follows the surface even during a fast pan. Only shorten its accepted history when the current rays also see
    // a change in coverage. Newly visible surfaces already start with a single sample in the depth test.
    let coverageChange = Swag.max(around.low.w - history.w, history.w - around.high.w)
    let motionBlend    = isLight(Signal) ? Swag.min(speed * 0.08, Swag.max(coverageChange, 0)) : smoothstep(0, 2, speed) * coverageChange
    let length         = historyLength(state.x, rectified.persistence)
    let steady         = mix(1 / MaxHistoryLength, push.blend, smoothstep(0, 1, speed))
    let alpha          = clamp(Swag.max(frameWeight(steady, length, around.confidence), motionBlend), 0, 1)
    return {mix(history, current, alpha), [length, isLight(Signal) ? rectified.noise : rectified.outside, 0, 0]}
}

// Returns the lobe of the reflections of a surface at a pixel.
private func reflectionLobe(push: *const TemporalPush, view: *const ScreenView, uv, motion: F32x2, roughness: f32)->ReflectionLobe
{
    // Rays across a mirror pixel see nearly the same point. Once the GGX lobe spans the kernel, its neighbors are samples of a
    // distribution of hit points.
    let size   = view.viewport.xy
    let pixels = roughness * roughness * Swag.abs(view.projection.y) * size.y * 0.5
    let scale  = cast(f32, push.scale)

    // A turn in place moves the receiver across the raster without changing its view direction. Only parallax moves the reflected
    // lobe. Keep raster motion for coverage changes as hits enter or leave the screen.
    //
    // The pixels project the GGX half-vector radius. A tilt of that vector turns the reflected ray through twice the angle. Compare
    // parallax to the full diameter of the outgoing directions.
    let rotation = uv - 0.5 * view.jitter.xy - view.previousBackgroundCoordinates(uv)
    return {smoothstep(scale, 3 * scale, pixels), 4 * pixels, Swag.vecLength((motion - rotation) * size)}
}

// Accumulates a noisy screen-space signal over frames, at full resolution.
//
// The current signal uses a 3x3 neighborhood, expanded to 5x5 for broad reflections. Each texel is weighted by a spatial kernel
// times its closeness in depth, normal and, for traced signals, hit distance to the texel. The guide of the signal's resolution
// holds its depth and normal: the kernel is the bilinear tent for the reflections, so that a texel reads its four nearest signal
// texels, with a small floor that lets a matching texel further away stand in where the nearest ones lie on another surface; for
// the others it is a Gaussian of one signal texel, the edge-aware blur of the signal fused into its accumulation. The texel's
// previous coordinates come from the motion of the G-buffer; the history there is kept when the linear depth the previous frame
// stored at that place matches the depth the point had then, and when the frame is not a camera cut (`cut.swg`), and rectified:
// clamped to the box of the current neighborhood (per channel) once a still visibility has left it two frames in a row, or
// clipped toward its mean within a few deviations (in YCoCg for colors), so that it cannot keep what the scene no longer shows; a
// color neighborhood lit by too few texels to measure the noise of the signal leaves it as it is. The blend then keeps most of
// the history, by the samples it has accumulated: a clipped color history keeps only the share of its samples the clipping left,
// so that its lowered confidence persists over the next frames. Occlusion stores a bent normal and visibility. Color history
// stores radiance times coverage, so a missed ray lowers coverage without darkening the light of the rays that hit.
private func accumulate!{Signal: TemporalSignal, GroupWidth: s32}(push: *const TemporalPush)
{
    const GroupHeight = 8_s32
    const IsColor     = isLight(Signal)

    // Reserve a second ring for broad reflection lobes at either sampling rate. Half resolution may round the last pixel into the
    // next signal cell.
    const Radius       = Signal == .Reflections ? 2_s32 : 1_s32
    const Group: S32x2 = [GroupWidth, GroupHeight]
    let p      = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let view   = screenView(push.view)
    let size   = view.viewport.xy
    let scale  = push.scale
    let offset = view.signalOffset(scale)
    let first  = cast(S32x2, Swag.Shader.workgroupId().xy) * Group
    var tile   = SignalTile{nearestCell(cast(F32x2, first - offset) / cast(f32, scale)) - Radius, (scale == 1 ? Group : Group / 2 + 1) + 2 * Radius}
    var position = cast(F32x2, p - offset) / cast(f32, scale)
    if Signal == .Occlusion and scale == FractionalSignalScale
    {
        let grid = view.fractionalSignalGrid(push.signalSize)
        let low  = nearestCell((cast(F32x2, first) - grid.offset) / grid.step)
        let high = nearestCell((cast(F32x2, first + Group - 1) - grid.offset) / grid.step)
        tile     = {low - Radius, high - low + 1 + 2 * Radius}
        position = (cast(F32x2, p) - grid.offset) / grid.step
    }
    let local  = Swag.Shader.localInvocationId()
    let lane   = local.y * cast(u32, GroupWidth) + local.x
    if Signal == .Reflections
    {
        if lane == 0
        {
            IsTileTraced = 0
        }

        Swag.Shader.workgroupBarrier()
    }

    loadTile!{Signal}(push, ref view, tile, lane, cast(u32, GroupWidth * GroupHeight))
    Swag.Shader.workgroupBarrier()
    if Swag.vecAny(p >= cast(S32x2, size))
    {
        return
    }

    let destination = push.destination.image()
    let stored      = push.depth.fetch(p).x
    if stored >= 1 or (Signal == .Reflections and IsTileTraced == 0)
    {
        Swag.Shader.store(destination, p, [0, 0, 0, IsColor ? 0.0_f32 : 1.0_f32])
        storeState!{Signal}(push, p, splat4(0))
        return
    }

    let depth   = view.linearDepth(stored)
    let surface = readGBuffer(push.normals, p)
    let motion  = push.motion.fetch(p).xyz
    let speed   = Swag.vecLength(motion.xy * size)
    let uv      = texelCenter(p, size)
    var clip    = 1.0_f32
    var phased  = 0.0_f32
    var lobe: ReflectionLobe
    if Signal == .Gather
    {
        // Nearby texels often share the same rays. Their spread underestimates the true variance, particularly on a flat wall during a
        // pan. Give the nine strata equal weight during warmup or motion to avoid imprinting the sampling pattern.
        clip   = 0.005
        phased = mix(gatherWarmup(push.probeAge), 1.0_f32, smoothstep(0.35, 1.8, speed))
    }

    if Signal == .Reflections
    {
        lobe = reflectionLobe(push, ref view, uv, motion.xy, surface.roughness)
        clip = Swag.max(1 - lobe.broadness, smoothstep(0.5, 3 + lobe.width, lobe.parallax))
    }

    let around  = measureNeighborhood!{Signal}(push, tile, position, ref surface, depth, phased, lobe.broadness)
    var current = around.mean
    if IsColor
    {
        current = [current.x * current.w, current.y * current.w, current.z * current.w, current.w]
    }

    // A subpixel receiver may have no sample this frame. Keep a depth-validated history in that case, or leave the fallback lighting
    // fully visible.
    let isSampled = around.total > 0
    if not isSampled and not IsColor
    {
        current = [surface.normal.x, surface.normal.y, surface.normal.z, 1]
    }

    // Reproject and test the history.
    let previous = view.previousRasterCoordinates(uv, motion.xy, push.previousDepth)
    let isCut    = (push.flags & TemporalCutTested) != 0 and push.cut.fetch([0, 0]).x > 0.5
    let isValid  = (push.flags & TemporalHistoryValid) != 0 and not isCut
    var length   = isSampled ? 1.0_f32 : 0.0_f32
    if Signal == .Gather
    {
        if isValid
        {
            // Count only the visible fraction of the first frame. A full sample here leaves a stripe at every step of the camera.
            let age = framesInsideView(uv, motion.xy)
            length  *= smoothstep(0, 1, age)
            current = enteringGather(push, ref view, current, previous, motion, speed, age)
        }
    }

    let initialSignal = Signal == .Reflections ? reflectionState(around.reactive, 0) : 0.0_f32
    var result = TemporalResult{current, [length, initialSignal, 0, 0]}
    if isValid and Swag.vecAll(previous >= 0) and Swag.vecAll(previous < 1)
    {
        var history = surfaceHistory(push, ref view, previous, Swag.exp2(motion.z))
        var trust   = 1.0_f32
        if Signal == .Reflections
        {
            // At the rejection threshold the surviving fraction must start with zero influence. Bound n/(n+1) by the footprint
            // confidence.
            //
            // SSR sees last frame's lit scene. Limit the old contribution for several frames after a light edit, including that one-frame
            // delay.
            trust = smoothstep(0.25, 1, history.support)
            history.state.x = Swag.min(history.state.x, trust / Swag.max(1 - trust, 1e-5))
            if push.editAge < 8
            {
                history.state.x = Swag.min(history.state.x, 2)
            }
        }

        if history.support >= 0.25
        {
            var value = toSpace!{Signal}(history.value)
            if not isSampled
            {
                result = {value * trust, [Swag.max(history.state.x, 0), 0, 0, 0]}
            }
            else
            {
                if Signal == .Reflections
                {
                    // Coverage can vanish entirely near the edge of a moving view. Clipping the conditional color alone would keep reflecting a
                    // hit that has left.
                    if speed > 0.5 and value.w > 1e-4
                    {
                        let coverage = mix(value.w, clamp(value.w, around.low.w, around.high.w), smoothstep(0.5, 3, speed))
                        value *= coverage / value.w
                    }
                }

                let rectified = rectifyHistory!{Signal}(push, value, history.state, ref around, speed, clip)
                if Signal == .Gather
                {
                    result = blendGather(push, current, rectified.value, history.state, ref around, ref rectified, speed)
                }
                else if Signal == .Reflections
                {
                    result = blendReflections(push, current, rectified.value, history.state, ref around, ref rectified, lobe, speed)
                }
                else
                {
                    result = blendSignal!{Signal}(push, current, rectified.value, history.state, ref around, ref rectified, speed)
                }
            }
        }
    }

    var value = fromSpace!{Signal}(result.value)
    if IsColor
    {
        let light = Swag.min(Swag.max(value.xyz, 0.0_f32), 65504.0_f32)
        value = [light.x, light.y, light.z, value.w]
    }

    Swag.Shader.store(destination, p, value)
    storeState!{Signal}(push, p, result.state)
}

// Accumulates an occlusion, or the light of screen-space rays.
#[Swag.Shader.Compute(8, 8)]
func accumulateSignal!{Signal: TemporalSignal}(push: TemporalPush)
{
    accumulate!{Signal, 8}(ref push)
}

// Accumulates the light of the final gather.
#[Swag.Shader.Compute(16, 8)]
func accumulateGather(push: TemporalPush)
{
    accumulate!{.Gather, 16}(ref push)
}
