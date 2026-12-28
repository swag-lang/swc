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

private const MinMotionRadius = 0.5_f32
private const MotionTileSize  = 16_s32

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

private groupshared var TileMotionWinner: u32

// Finds the fastest projected shutter span in every output tile.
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
        TileMotionWinner = 0
    }

    Swag.Shader.workgroupBarrier()
    let view  = screenView(push.view)
    let first = tile * MotionTileSize + cast(S32x2, Swag.Shader.localInvocationId().xy) * 2
    var travel: F32x2
    var radius: f32
    for i in 4_s32
    {
        let cell = first + cast(S32x2, [i & 1, i / 2])
        if Swag.vecAny(cell >= push.size.xy)
        {
            continue
        }

        let candidate = shutterTravel(ref push, ref view, motionSurface(ref push, cast(F32x2, cell) + 0.5))
        let reach     = Swag.vecLength(candidate)
        if reach > radius
        {
            travel = candidate
            radius = reach
        }
    }

    let rank = rankedMotion(radius, lane)
    if rank != 0
    {
        discard Swag.Shader.atomicMax(ref TileMotionWinner, rank)
    }

    Swag.Shader.workgroupBarrier()
    if TileMotionWinner == rank and (rank != 0 or lane == 0)
    {
        Swag.Shader.store(imageAt!{.Rgba16F}(push.tiles), tile, [travel.x, travel.y, rank != 0 ? radius : 0, 0])
    }
}

private groupshared var NeighborhoodMotionWinner: u32
private groupshared var NeighborhoodMotion:       [49] F32x3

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

// Reconstructs motion from the winning local span and rejects unrelated foreground samples.
#[Swag.Shader.Compute(8, 8)]
func resolveMotion(push: MotionBlurPush)
{
    let lane  = Swag.Shader.localInvocationIndex()
    let first = cast(S32x2, Swag.Shader.workgroupId().xy) * 8
    if lane == 0
    {
        NeighborhoodMotionWinner = 0
    }

    Swag.Shader.workgroupBarrier()

    // Share a directional bound. Tiles whose motion cannot reach this group need no samples.
    let wide = push.tileRings == 3
    if lane < (wide ? 49_u32 : 25_u32)
    {
        let tileX = wide ? lane % 7 : lane % 5
        let tileY = wide ? lane / 7 : lane / 5
        let tile  = first / MotionTileSize + cast(S32x2, [tileX, tileY]) - push.tileRings
        if Swag.vecAll(tile >= 0) and Swag.vecAll(tile < (push.size.xy + MotionTileSize - 1) / MotionTileSize)
        {
            let candidate  = fetchTexel(push.tiles, tile).xyz
            let tileFirst  = tile * MotionTileSize
            let separation = cast(F32x2, Swag.max(Swag.max(tileFirst - first - 7, first - tileFirst - (MotionTileSize - 1)), 0))
            let reach      = candidate.z + 1
            if reach * reach >= Swag.vecDot(separation, separation)
            {
                let rank = rankedMotion(candidate.z, lane)
                if rank != 0
                {
                    NeighborhoodMotion[lane] = candidate
                    discard Swag.Shader.atomicMax(ref NeighborhoodMotionWinner, rank)
                }
            }
        }
    }

    Swag.Shader.workgroupBarrier()
    let cell = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    if Swag.vecAny(cell >= push.size.xy)
    {
        return
    }

    let source = Swag.min(push.color.fetch(cell), 65504)
    var result = source
    if NeighborhoodMotionWinner != 0
    {
        let view        = screenView(push.view)
        let pixel       = cast(F32x2, cell) + 0.5
        let center      = motionSurface(ref push, pixel)
        let localTravel = shutterTravel(ref push, ref view, center)
        let localRadius = Swag.vecLength(localTravel)
        let centerDepth = sceneDepth(ref view, center.stored)
        let moving      = localRadius >= MinMotionRadius
        let neighbor    = NeighborhoodMotion[NeighborhoodMotionWinner & 63]
        let guide       = moving ? localTravel : neighbor.xy
        let radius      = moving ? localRadius : neighbor.z
        let count       = clamp(cast(s32, Swag.ceil(radius * 2)), 3, 24)
        let inverse     = 1.0_f32 / cast(f32, count)
        var change: F32x4
        for i in count
        {
            let offset = guide * ((cast(f32, i) + 0.5) * (2 * inverse) - 1)
            let donor  = motionSurface(ref push, pixel + offset)
            var weight = 1.0_f32
            if moving and donor.stored < center.stored
            {
                // A moving surface can expose its background. A closer surface contributes
                // only where its own motion reaches the receiver.
                let depth = sceneDepth(ref view, donor.stored)
                let front = clamp((centerDepth - depth) / Swag.max(depth * 0.025, 0.001), 0.0_f32, 1.0_f32)
                weight = mix(1.0_f32, shutterCoverage(offset, shutterTravel(ref push, ref view, donor)), front)
            }
            else if not moving
            {
                // A stationary receiver keeps its color except where a nearer donor sweeps
                // over it. Coplanar donors can also move across the receiver.
                if donor.stored > center.stored
                {
                    weight -= clamp((sceneDepth(ref view, donor.stored) - centerDepth) / Swag.max(centerDepth * 0.025, 0.001), 0.0_f32, 1.0_f32)
                }

                if weight > 0
                {
                    weight *= shutterCoverage(offset, shutterTravel(ref push, ref view, donor))
                }
            }

            if weight > 0
            {
                let tap = Swag.min(push.color.sample(push.linearSampler, (pixel + offset) * push.mapping.xy), 65504)
                change += (tap - source) * weight
            }
        }

        // At the minimum radius, avoid a visible switch between no blur and reconstruction.
        let strength = moving ? smoothstep(MinMotionRadius, 1.25, radius) : 1
        result += change * (inverse * strength)
    }

    Swag.Shader.store(push.destination.image(), cell, result)
}
