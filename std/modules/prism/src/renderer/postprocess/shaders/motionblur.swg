#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct MotionBlurPush
{
    size:          S32x4     // Output and render sizes.
    mapping:       F32x4     // Reciprocal output size and the offset onto the jittered G-buffer.
    halfShutter:   f32
    maxRadius:     f32
    tileRings:     s32
    view:          ConstElements!{ScreenView}
    color:         Sampled
    depth:         Sampled
    motion:        Sampled
    tiles:         u32
    destination:   Texels!{.Rgba16F}
    linearSampler: SamplerSlot
    cut:           Sampled
}

private const MinMotionRadius  = 0.5_f32
private const MotionTileSize   = 16_s32
private const MotionTapLimit   = 24_s32
private const LongMotionRadius = cast(f32, MotionTapLimit) * 0.5
private const PairedMotionTaps = 18_s32

private struct MotionSurface
{
    uv:     F32x2
    at:     S32x2
    stored: f32
}

private func motionSurface(push: *const MotionBlurPush, pixel: F32x2)->MotionSurface
{
    let uv = pixel * push.mapping.xy + push.mapping.zw
    let at = Swag.min(Swag.max(cast(S32x2, Swag.floor(uv * cast(F32x2, push.size.zw))), 0), push.size.zw - 1)
    return {uv, at, push.depth.fetch(at).x}
}

private func shutterTravel(push: *const MotionBlurPush, view: *const ScreenView, surface: MotionSurface)->F32x2
{
    var velocity: F32x2
    if surface.stored < 1
    {
        velocity = push.motion.fetch(surface.at).xy
    }
    else
    {
        velocity = surface.uv - view.jitter.xy * 0.5 - view.previousBackgroundCoordinates(surface.uv)
    }

    // Reject invalid projections and motion that spans more than a full view.
    if not (Swag.vecDot(velocity, velocity) <= 1)
    {
        velocity = [0, 0]
    }

    var travel        = velocity * cast(F32x2, push.size.xy) * push.halfShutter
    let radiusSquared = Swag.vecDot(travel, travel)
    if radiusSquared > push.maxRadius * push.maxRadius
    {
        travel *= push.maxRadius / Swag.sqrt(radiusSquared)
    }

    return travel
}

// The index breaks ties deterministically. There are fewer than 64 candidates in either pass.
private func rankedMotion(radius: f32, index: u32)->u32
{
    return radius >= MinMotionRadius ? (cast(u32, radius * 256) << 6) | index : 0
}

private groupshared var TileHorizontalWinner: u32
private groupshared var TileVerticalWinner:   u32
private groupshared var TileMotion:           [64] F32x4

// Keep one span in each of two screen-axis sectors. A faster perpendicular
// object should not erase a slower object's motion from the tile.
#[Swag.Shader.Compute(8, 8)]
func boundMotion(push: MotionBlurPush)
{
    let tile = cast(S32x2, Swag.Shader.workgroupId().xy)
    let lane = Swag.Shader.localInvocationIndex()
    if push.cut.exists() and push.cut.fetch([0, 0]).x > 0
    {
        if lane == 0
        {
            Swag.Shader.store(imageAt!{.Rgba16F}(push.tiles), tile, [0, 0, 0, 0])
        }

        return
    }

    if lane == 0
    {
        TileHorizontalWinner = 0
        TileVerticalWinner   = 0
    }

    Swag.Shader.workgroupBarrier()
    let view  = screenView(push.view)
    let first = tile * MotionTileSize + cast(S32x2, Swag.Shader.localInvocationId().xy) * 2
    var horizontal, vertical: F32x2
    var horizontalSquare, verticalSquare: f32
    for i in 4_s32
    {
        let cell = first + cast(S32x2, [i & 1, i / 2])
        if Swag.vecAny(cell >= push.size.xy)
        {
            continue
        }

        let candidate = shutterTravel(ref push, ref view, motionSurface(ref push, cast(F32x2, cell) + 0.5))
        let square    = Swag.vecDot(candidate, candidate)
        if Swag.abs(candidate.x) >= Swag.abs(candidate.y)
        {
            if square > horizontalSquare
            {
                horizontal       = candidate
                horizontalSquare = square
            }
        }
        else if square > verticalSquare
        {
            vertical       = candidate
            verticalSquare = square
        }
    }

    let horizontalRank = rankedMotion(Swag.sqrt(horizontalSquare), lane)
    let verticalRank   = rankedMotion(Swag.sqrt(verticalSquare), lane)
    if horizontalRank != 0 or verticalRank != 0
    {
        TileMotion[lane] = [horizontal.x, horizontal.y, vertical.x, vertical.y]
        if horizontalRank != 0
        {
            discard Swag.Shader.atomicMax(ref TileHorizontalWinner, horizontalRank)
        }

        if verticalRank != 0
        {
            discard Swag.Shader.atomicMax(ref TileVerticalWinner, verticalRank)
        }
    }

    Swag.Shader.workgroupBarrier()
    if lane == 0
    {
        let across = TileHorizontalWinner != 0 ? TileMotion[TileHorizontalWinner & 63].xy : [0, 0]
        let along  = TileVerticalWinner != 0 ? TileMotion[TileVerticalWinner & 63].zw : [0, 0]
        Swag.Shader.store(imageAt!{.Rgba16F}(push.tiles), tile, [across.x, across.y, along.x, along.y])
    }
}

private groupshared var NeighborhoodHorizontalWinner: u32
private groupshared var NeighborhoodVerticalWinner:   u32
private groupshared var NeighborhoodMotion:           [49] F32x4

// The sweep cannot reach a group beyond the tile plus the travel and filter support.
private func reachableMotion(travel, separation: F32x2, lane: u32)->u32
{
    let square = Swag.vecDot(travel, travel)
    if square < MinMotionRadius * MinMotionRadius or Swag.vecAny(Swag.abs(travel) + 2 < separation)
    {
        return 0
    }

    let radius = Swag.sqrt(square)
    let reach  = radius + 1
    return reach * reach >= Swag.vecDot(separation, separation) ? rankedMotion(radius, lane) : 0
}

// Coverage of the receiving pixel by the moving donor's swept line segment.
private func shutterCoverage(offset, travel: F32x2)->f32
{
    let radius = Swag.vecLength(travel)
    let axis   = travel / Swag.max(radius, MinMotionRadius)
    let along  = Swag.vecDot(offset, axis)
    let across = Swag.abs(Swag.vecDot(offset, [-axis.y, axis.x]))
    return clamp(radius - Swag.abs(along) + 0.5, 0.0_f32, 1.0_f32) *
           (1 - smoothstep(0.5, 1.75, across)) *
           clamp(radius - MinMotionRadius, 0.0_f32, 1.0_f32)
}

private func sceneDepth(view: *const ScreenView, stored: f32)->f32
{
    return stored < 1 ? view.linearDepth(stored) : 1e9
}

// Once a shutter stratum exceeds one pixel, offset its tap inside the stratum
// instead of repeating the same phase across the image. A lateral pair uses
// complementary phases from the same spatial hash.
private func shutterPhase(pixel, guide: F32x2, strength: f32)->f32
{
    if strength <= 0
    {
        return 0
    }

    let cell = cast(U32x2, pixel)
    let quad = cell >> 1
    let noise = unitOf(mixBits(quad.x ^ (quad.y * #wrap 0x9E3779B9_u32)))
    let lane = (Swag.abs(guide.x) >= Swag.abs(guide.y) ? cell.y : cell.x) & 1
    return ((noise + cast(f32, lane)) * 0.5 - 0.5) * strength
}

private func integrateMotion(push: *const MotionBlurPush, view: *const ScreenView, pixel: F32x2, center: MotionSurface, source: F32x4, guide: F32x2, phaseShare: f32, count: s32, moving: bool)->F32x4
{
    let centerDepth = sceneDepth(view, center.stored)
    let inverse     = 1.0_f32 / cast(f32, count)
    let phase       = shutterPhase(pixel, guide, phaseShare)
    var change: F32x4
    for i in count
    {
        let offset = guide * ((cast(f32, i) + 0.5 + phase) * (2 * inverse) - 1)
        let donor  = motionSurface(push, pixel + offset)
        var weight = 1.0_f32
        if moving and donor.stored < center.stored
        {
            // A moving surface can expose its background. A closer surface contributes
            // only where its own motion reaches the receiver.
            let depth = sceneDepth(view, donor.stored)
            let front = clamp((centerDepth - depth) / Swag.max(depth * 0.025, 0.001), 0.0_f32, 1.0_f32)
            weight = mix(1.0_f32, shutterCoverage(offset, shutterTravel(push, view, donor)), front)
        }
        else if not moving
        {
            // A stationary receiver keeps its color except where a nearer donor sweeps
            // over it. Coplanar donors can also move across the receiver.
            if donor.stored > center.stored
            {
                weight -= clamp((sceneDepth(view, donor.stored) - centerDepth) / Swag.max(centerDepth * 0.025, 0.001), 0.0_f32, 1.0_f32)
            }

            if weight > 0
            {
                weight *= shutterCoverage(offset, shutterTravel(push, view, donor))
            }
        }

        if weight > 0
        {
            let tap = Swag.min(push.color.sample(push.linearSampler, (pixel + offset) * push.mapping.xy), 65504)
            change += (tap - source) * weight
        }
    }

    return change * inverse
}

private struct ShutterDonor
{
    offset:     F32x2
    stored:     f32
    weight:     f32
    stationary: bool
}

private func timeDonor(push: *const MotionBlurPush, view: *const ScreenView, pixel, guide: F32x2, time: f32)->ShutterDonor
{
    let offset  = guide * time
    let donor   = motionSurface(push, pixel + offset)
    let travel  = shutterTravel(push, view, donor)
    let outside = offset - travel * time
    let still   = Swag.vecDot(travel, travel) < MinMotionRadius * MinMotionRadius
    let weight  = still ? 0.0_f32 : 1 - smoothstep(0.25, 2.25, Swag.vecDot(outside, outside))
    return {offset, donor.stored, weight, still}
}

private func shutterColor(push: *const MotionBlurPush, pixel: F32x2)->F32x4
{
    return Swag.min(push.color.sample(push.linearSampler, pixel * push.mapping.xy), 65504)
}

// Both spans sample the same shutter time, so depth can decide which swept
// surface is visible where the two paths cross. Keep at most two guided taps
// per instant. A moving receiver can use a revealed background between them.
private func crossingMotion(push: *const MotionBlurPush, view: *const ScreenView, pixel, first, second: F32x2, center: MotionSurface, source: F32x4, count: s32, moving: bool)->F32x4
{
    let inverse = 1.0_f32 / cast(f32, count)
    let depth   = sceneDepth(view, center.stored)
    let width   = Swag.max(depth * 0.025, 0.001)
    var result: F32x4
    for i in count
    {
        let time = (cast(f32, i) + 0.5) * (2 * inverse) - 1
        var a    = timeDonor(push, view, pixel, first, time)
        var b    = timeDonor(push, view, pixel, second, time)
        if a.stored < b.stored
        {
            let farther = b
            b = a
            a = farther
        }

        var color = source
        if moving
        {
            if a.weight < 1 and b.weight < 1
            {
                if b.stationary and b.stored >= center.stored
                {
                    color = shutterColor(push, pixel + b.offset)
                }
                else if a.stationary and a.stored >= center.stored
                {
                    color = shutterColor(push, pixel + a.offset)
                }
                else
                {
                    let gap = timeDonor(push, view, pixel, first + second, time)
                    if gap.stationary and gap.stored >= center.stored
                    {
                        color = shutterColor(push, pixel + gap.offset)
                    }
                }
            }
        }
        else
        {
            a.weight *= 1 - clamp((sceneDepth(view, a.stored) - depth) / width, 0.0_f32, 1.0_f32)
            b.weight *= 1 - clamp((sceneDepth(view, b.stored) - depth) / width, 0.0_f32, 1.0_f32)
        }

        if a.weight > 0 and b.weight < 1
        {
            color = mix(color, shutterColor(push, pixel + a.offset), a.weight)
        }

        if b.weight > 0
        {
            color = mix(color, shutterColor(push, pixel + b.offset), b.weight)
        }

        result += color
    }

    return result * inverse
}

private struct MotionEstimate
{
    color:      F32x4
    guide:      F32x2
    depth:      f32
    phaseShare: f32
}

private func sharesLongShutter(push: *const MotionBlurPush, view: *const ScreenView, cell: S32x2, source: F32x4,
                              center: MotionSurface, guide: F32x2)->bool
{
    let horizontal = Swag.abs(guide.x) >= Swag.abs(guide.y)
    let other      = horizontal ? cast(S32x2, [cell.x, cell.y ^ 1]) : cast(S32x2, [cell.x ^ 1, cell.y])
    if Swag.vecAny(other >= push.size.xy) or Swag.vecAny(source != Swag.min(push.color.fetch(other), 65504))
    {
        return false
    }

    let partner = motionSurface(push, cast(F32x2, other) + 0.5)
    return center.stored == partner.stored and Swag.vecAll(guide == shutterTravel(push, view, partner))
}

private func motionEstimate(push: *const MotionBlurPush, cell: S32x2, source: F32x4, horizontalRank, verticalRank: u32)->MotionEstimate
{
    let view        = screenView(push.view)
    let pixel       = cast(F32x2, cell) + 0.5
    let center      = motionSurface(push, pixel)
    let localTravel = shutterTravel(push, ref view, center)
    let localRadius = Swag.vecLength(localTravel)
    let moving      = localRadius >= MinMotionRadius
    var guide       = localTravel
    var radius      = localRadius
    if not moving
    {
        guide = horizontalRank >= verticalRank ? NeighborhoodMotion[horizontalRank & 63].xy
                : NeighborhoodMotion[verticalRank & 63].zw
        radius = Swag.vecLength(guide)
    }

    if horizontalRank != 0 and verticalRank != 0 and radius > 1.25
    {
        let alongX = moving ? Swag.abs(guide.x) >= Swag.abs(guide.y) : horizontalRank >= verticalRank
        let second = alongX ? NeighborhoodMotion[verticalRank & 63].zw
                     : NeighborhoodMotion[horizontalRank & 63].xy
        let secondSize = Swag.vecLength(second)
        if secondSize > 1.25 and Swag.abs(Swag.vecDot(guide, second)) < 0.85 * radius * secondSize
        {
            let steps = clamp(cast(s32, Swag.ceil(Swag.max(radius, secondSize))), 3, 12)
            let mixed = crossingMotion(push, ref view, pixel, guide, second, center, source, steps, moving)
            return {mixed}
        }
    }

    var count = clamp(cast(s32, Swag.ceil(radius * 2)), 3, MotionTapLimit)
    // At long travel, a compatible moving pair covers each stratum twice.
    // Keep the full budget when a receiver has to reconstruct on its own.
    if moving and radius >= 2 * LongMotionRadius and center.stored < 1 and sharesLongShutter(push, ref view, cell, source, center, guide)
    {
        count = PairedMotionTaps
    }

    let phaseShare = clamp(radius / LongMotionRadius - 1, 0.0_f32, 1.0_f32)
    let change     = integrateMotion(push, ref view, pixel, center, source, guide, phaseShare, count, moving)

    // At the minimum radius, avoid a visible switch between no blur and reconstruction.
    let strength = moving ? smoothstep(MinMotionRadius, 1.25, radius) : 1
    return {source + change * strength, guide, center.stored, phaseShare}
}

private const ShutterColorChanged = 0x80000000_u32
private groupshared var LongShutterSignature: [64] U32x4
private groupshared var LongShutterColor:     [64] F32x4

// Reconstruct from the local span and admit a second direction where the two
// are distinct enough to cross. Keep the guided tap budget for the two paths.
#[Swag.Shader.Compute(8, 8)]
func resolveMotion(push: MotionBlurPush)
{
    let lane  = Swag.Shader.localInvocationIndex()
    let first = cast(S32x2, Swag.Shader.workgroupId().xy) * 8
    if lane == 0
    {
        NeighborhoodHorizontalWinner = 0
        NeighborhoodVerticalWinner   = 0
    }

    Swag.Shader.workgroupBarrier()

    let wide = push.tileRings == 3
    if lane < (wide ? 49_u32 : 25_u32)
    {
        let tileX = wide ? lane % 7 : lane % 5
        let tileY = wide ? lane / 7 : lane / 5
        let tile  = first / MotionTileSize + cast(S32x2, [tileX, tileY]) - push.tileRings
        if Swag.vecAll(tile >= 0) and Swag.vecAll(tile < (push.size.xy + MotionTileSize - 1) / MotionTileSize)
        {
            let spans      = fetchTexel(push.tiles, tile)
            let tileFirst  = tile * MotionTileSize
            let separation = cast(F32x2, Swag.max(Swag.max(tileFirst - first - 7, first - tileFirst - (MotionTileSize - 1)), 0))
            let horizontal = reachableMotion(spans.xy, separation, lane)
            let vertical   = reachableMotion(spans.zw, separation, lane)
            if horizontal != 0 or vertical != 0
            {
                NeighborhoodMotion[lane] = spans
                if horizontal != 0
                {
                    discard Swag.Shader.atomicMax(ref NeighborhoodHorizontalWinner, horizontal)
                }

                if vertical != 0
                {
                    discard Swag.Shader.atomicMax(ref NeighborhoodVerticalWinner, vertical)
                }
            }
        }
    }

    Swag.Shader.workgroupBarrier()
    let cell = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let inside         = Swag.vecAll(cell < push.size.xy)
    let horizontalRank = NeighborhoodHorizontalWinner
    let verticalRank   = NeighborhoodVerticalWinner
    let longest        = Swag.max(horizontalRank, verticalRank) >> 6
    let longGroup      = longest > cast(u32, LongMotionRadius * 256)
    var estimate: MotionEstimate
    var source: F32x4
    if inside
    {
        source = Swag.min(push.color.fetch(cell), 65504)
        estimate = {source}
        if longest != 0
        {
            estimate = motionEstimate(ref push, cell, source, horizontalRank, verticalRank)
        }
    }

    if longGroup
    {
        // All lanes publish, including lanes past the edge of a partial workgroup.
        var signature: U32x4
        var horizontal, changed: bool
        if estimate.phaseShare > 0
        {
            let guide  = estimate.guide
            horizontal = Swag.abs(guide.x) >= Swag.abs(guide.y)
            changed    = Swag.vecAny(estimate.color != source)
            let depth  = (cast(u32, estimate.depth * 262144) << 1) | cast(u32, horizontal)
            // Match source texels at the precision of the HDR buffer. The high bit
            // of the depth key indicates whether a changed estimate was written.
            signature = [Swag.Shader.packHalf2x16(guide), depth, Swag.Shader.packHalf2x16(source.xy), Swag.Shader.packHalf2x16(source.zw)]
            if changed
            {
                signature.y |= ShutterColorChanged
                LongShutterColor[lane] = estimate.color
            }
        }

        LongShutterSignature[lane] = signature
        Swag.Shader.workgroupBarrier()
        if estimate.phaseShare > 0
        {
            // Combine the phases only along the lateral pair and on a compatible
            // receiver. Crossing paths return a zero phase share.
            let other = lane ^ (horizontal ? 8 : 1)
            var paired = LongShutterSignature[other]
            let pairedChanged = (paired.y & ShutterColorChanged) != 0
            signature.y &= ~ShutterColorChanged
            paired.y    &= ~ShutterColorChanged
            if (changed or pairedChanged) and Swag.vecAll(signature == paired)
            {
                let color = pairedChanged ? LongShutterColor[other] : source
                estimate.color = mix(estimate.color, color, estimate.phaseShare * 0.5)
            }
        }
    }

    if inside
    {
        Swag.Shader.store(push.destination.image(), cell, estimate.color)
    }
}
