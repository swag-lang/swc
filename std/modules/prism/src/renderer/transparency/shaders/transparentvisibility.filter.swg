#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct TransparentFilterPush
{
    clipToPrevious:     Columns4x4
    source:             Sampled
    destination:        Texels!{.Rgba32F}
    previous:           u32     // Result of the previous frame, zero for none,
    previousPlacements: u32     // with the names of its placements.
    placements:         Texels!{.Rg32F}     // Zero when no frame keeps the light of another.
    depthScale:         f32
    depthOffset:        f32
    reach:              f32
    lens:               F32x4     // Near plane and depth range of an orthographic view, then those of the previous one.
}

// The rays that a receiver takes from the cells around it.
private struct VisibilitySum
{
    sum:      F32x4
    peak:     F32x4     // The brightest reflection.
    coverage: f32       // Of the emitters that the reflections find.
    total:    f32
    lowest:   f32
    highest:  f32
}

// A receiver of the previous frame.
private struct VisibilityPast
{
    sum:      F32x4
    coverage: f32
    total:    f32
}

// What a cell keeps for a receiver.
private struct VisibilityResult
{
    ambient:  F32x4     // Mean direction that is blocked, or the light of a reflection, then the visibility.
    coverage: f32
}

impl VisibilitySum
{
    mtd add(tap: F32x4, weight: f32)
    {
        let bits         = cast #bit (u32, tap.w)
        let guide        = Swag.Shader.unpackSnorm4x8(bits)
        let contribution = weight * Swag.Shader.roundEven(guide.w * 127)
        if contribution <= 0
        {
            return
        }

        let isReflected = tap.x < 0
        let visibility  = isReflected ? -1 - tap.x : tap.x
        var signal      = guide.xyz
        if isReflected
        {
            let emission = unpackTransparentEmission(bits)
            signal    = emission.xyz
            .coverage += emission.w * contribution
            .peak     = Swag.max(.peak, emission)
        }

        .sum     += cast(F32x4, [signal.x, signal.y, signal.z, visibility]) * contribution
        .total   += contribution
        .lowest  = Swag.min(.lowest, visibility)
        .highest = Swag.max(.highest, visibility)
    }

    // Adds the receiver of a neighbor that has the placement of `center`, in either of its layers, by its depth.
    mtd addNeighbor(center, first, second: F32x4, weight, reach: f32)
    {
        let isReflected = center.x < 0
        let isFirst     = first.y > 0 and first.z == center.z and (first.x < 0) == isReflected
        let isSecond    = second.y > 0 and second.z == center.z and (second.x < 0) == isReflected
        let firstGap    = isFirst ? Swag.abs(first.y - center.y) : reach
        let secondGap   = isSecond ? Swag.abs(second.y - center.y) : reach
        let tap         = firstGap <= secondGap ? first : second
        if (tap.x < 0) == isReflected
        {
            .add(tap, weight * clamp(1 - Swag.min(firstGap, secondGap) / reach, 0.0_f32, 1.0_f32))
        }
    }
}

// Returns the bits of a result. The high byte stays from 1 to 126, so that two numbers hold the depth and the light.
private func encodeVisibility(result: VisibilityResult, isReflected: bool)->f32
{
    let ambient = result.ambient
    if isReflected
    {
        let visibility = 1 + cast(u32, Swag.Shader.roundEven(125 * ambient.w))
        return -cast #bit (f32, packTransparentEmission([ambient.x, ambient.y, ambient.z, result.coverage]) | (visibility << 24))
    }

    return cast #bit (f32, Swag.Shader.packSnorm4x8([ambient.x, ambient.y, ambient.z, (1 + 125 * ambient.w) / 127]))
}

private func decodeVisibility(packed: f32)->VisibilityResult
{
    let bits       = cast #bit (u32, Swag.abs(packed))
    let visibility = (cast(f32, bits >> 24) - 1) / 125
    if packed < 0
    {
        let emission = unpackTransparentEmission(bits)
        return {[emission.x, emission.y, emission.z, visibility], emission.w}
    }

    let blocked = Swag.Shader.unpackSnorm4x8(bits)
    return {[blocked.x, blocked.y, blocked.z, visibility], 0}
}

impl TransparentFilterPush
{
    // Adds a texel of the previous frame that has the placement of a receiver.
    private mtd const addPast(past: *VisibilityPast, cell: S32x2, name, depth, tolerance: f32, isReflected: bool, weight: f32)
    {
        let names = fetchTexel(.previousPlacements, cell).xy
        if Swag.vecAll(names != name)
        {
            return
        }

        let texel    = fetchTexel(.previous, cell)
        let gaps     = Swag.abs(cast(F32x2, [texel.y, texel.w]) - depth)
        let isFirst  = names.x == name and (texel.x < 0) == isReflected
        let isSecond = names.y == name and (texel.z < 0) == isReflected
        let takesOne = isFirst and (not isSecond or gaps.x <= gaps.y)
        if (isFirst or isSecond) and (takesOne ? gaps.x : gaps.y) <= tolerance
        {
            let tap = decodeVisibility(takesOne ? texel.x : texel.z)
            past.sum      += tap.ambient * weight
            past.coverage += tap.coverage * weight
            past.total    += weight
        }
    }

    // Returns the light of a receiver with that of the previous frames.
    private mtd const withPast(ndc: F32x2, previousSize: S32x2, receiver: F32x4, now: *const VisibilitySum)->VisibilityResult
    {
        const Blend = 0.125_f32
        let isReflected = receiver.x < 0
        var result      = VisibilityResult{[0, 0, 0, 1], now.coverage / Swag.max(now.total, 1e-6)}
        if now.total > 0
        {
            result.ambient = now.sum / now.total
        }

        if not .placements.exists()
        {
            if not isReflected
            {
                result.ambient = [0, 0, 0, result.ambient.w]
            }

            return result
        }

        if .previous != 0 and receiver.y > 0 and receiver.z > 0
        {
            let depth  = receiver.y
            let spread = .lens.y == 0 ? depth : 1.0_f32
            let old    = transform(.clipToPrevious, [ndc.x * spread, ndc.y * spread, .depthScale * depth + .depthOffset, spread])
            if old.w > 0 and Swag.vecAll(Swag.abs(old.xy) <= old.w)
            {
                let oldDepth = .lens.w == 0 ? old.w : .lens.z + (old.z * 0.5 + 0.5) * .lens.w
                let place    = (0.5 * (old.xy / old.w) + 0.5) * cast(F32x2, previousSize) - 0.5
                let base     = Swag.floor(place)
                let part     = place - base
                let corner   = cast(S32x2, base)
                var past: VisibilityPast
                for i in 4_s32
                {
                    let offset: S32x2 = [i & 1, i >> 1]
                    let near          = clamp(corner + offset, cast(S32x2, [0, 0]), previousSize - 1)
                    let weight        = (offset.x != 0 ? part.x : 1 - part.x) * (offset.y != 0 ? part.y : 1 - part.y)
                    .addPast(ref past, near, receiver.z, oldDepth, Swag.min(.reach, 0.02 * oldDepth), isReflected, weight)
                }

                if past.total > 0
                {
                    var history  = past.sum / past.total
                    var coverage = past.coverage / past.total
                    let share    = 1 - (1 - Blend) * past.total
                    if now.total > 0
                    {
                        let visibility = clamp(history.w, now.lowest, now.highest)
                        var light      = history.xyz
                        if isReflected
                        {
                            // An emitter that has left must not stay in the reflection of a neighbor.
                            light    = Swag.min(light, now.peak.xyz)
                            coverage = Swag.min(coverage, now.peak.w)
                        }
                        else
                        {
                            light *= Swag.min(1, (1 - visibility) / Swag.max(1 - history.w, 1e-4))
                        }

                        history = [light.x, light.y, light.z, visibility]
                    }

                    var mixed = mix(history, result.ambient, share)
                    if isReflected
                    {
                        // Follow a new hit at once when the footprint agrees on its light. One hit alone comes in with the usual
                        // weight, and does not flash.
                        let weight = coverage == 0 ? Swag.max(share, result.coverage) : share
                        let light  = mix(history.xyz, result.ambient.xyz, weight)
                        mixed = [light.x, light.y, light.z, mixed.w]
                        result.coverage = mix(coverage, result.coverage, weight)
                    }

                    result.ambient = mixed
                    return result
                }
            }
        }

        // The direction starts from the mean of an open hemisphere until there is a past.
        if not isReflected
        {
            result.ambient *= cast(F32x4, [Blend, Blend, Blend, 1])
        }

        return result
    }
}

// Averages the visibility of each receiver over the cells around it and over the frames.
#[Swag.Shader.Compute(8, 8)]
func filterTransparentVisibility(push: TransparentFilterPush)
{
    let source      = push.source.texture()
    let cell        = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let extent      = Swag.Shader.extent(source, 0)
    let size: S32x2 = [extent.x / 2, extent.y]
    if Swag.vecAny(cell >= size)
    {
        return
    }

    let layer: S32x2 = [size.x, 0]
    let front        = Swag.Shader.fetch(source, cell, 0)
    let rear         = Swag.Shader.fetch(source, cell + layer, 0)
    var frontSum     = VisibilitySum{lowest: 1}
    var rearSum      = VisibilitySum{lowest: 1}
    frontSum.add(front, 4)
    rearSum.add(rear, 4)
    if front.y > 0
    {
        for y in -1_s32 to 1
        {
            for x in -1_s32 to 1
            {
                let near = cell + cast(S32x2, [x, y])
                if x == 0 and y == 0 or Swag.vecAny(near < 0) or Swag.vecAny(near >= size)
                {
                    continue
                }

                let first  = Swag.Shader.fetch(source, near, 0)
                let second = Swag.Shader.fetch(source, near + layer, 0)
                let weight = x == 0 or y == 0 ? 2.0_f32 : 1.0_f32
                frontSum.addNeighbor(front, first, second, weight, push.reach)
                if rear.y > 0
                {
                    rearSum.addNeighbor(rear, first, second, weight, push.reach)
                }
            }
        }
    }

    let ndc          = 2 * (cast(F32x2, cell) + 0.5) / cast(F32x2, size) - 1
    let previous     = Sampled{push.previous}
    let previousSize = previous.exists() ? previous.extent() : size
    let frontResult  = push.withPast(ndc, previousSize, front, ref frontSum)
    let rearResult   = push.withPast(ndc, previousSize, rear, ref rearSum)
    Swag.Shader.store(push.destination.image(), cell, [encodeVisibility(frontResult, front.x < 0), front.y, encodeVisibility(rearResult, rear.x < 0), rear.y])
    if push.placements.exists()
    {
        Swag.Shader.store(push.placements.image(), cell, [front.z, rear.z, 0, 0])
    }
}
