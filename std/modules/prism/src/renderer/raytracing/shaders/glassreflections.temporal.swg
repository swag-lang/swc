#global internal
#global namespace Shading

// The push constants of [[accumulateGlassReflections]].
struct GlassHistoryPush
{
    samples:            u32
    motion:             u32
    previous:           u32
    previousPlacements: u32
    destination:        u32
    placements:         u32
    origin:             u32     // Packed corner of the grid in its image, x in the low half.
    previousOrigin:     u32
    checkTarget:        u32
    cut:                u32
}

// Bits of a placement that name its pane. The others name the target of its reflection.
const PaneBits = 0xFF_FFFF_u32

private func gridOrigin(packed: u32)->S32x2 => [cast(s32, packed & 0xFFFF), cast(s32, packed >> 16)]

// Returns the light of a glossy sample and what it covers.
private func glossySignal(value: F32x4)->F32x4 => value.x < 0 ? splat4(0) : [value.x, value.y, value.z, 1]

private func bitsOf(value: f32)->u32 => cast #bit (u32, value)

// Returns the accumulated light of a glossy sample.
private func glassHistory(push: *const GlassHistoryPush, cell, size: S32x2, motion, current: F32x4, depth: f32)->F32x4
{
    if push.previous == 0 or motion.w <= 0 or Swag.vecDot(motion.xy, motion.xy) > 64
    {
        return current
    }

    if push.cut != 0 and fetchTexel(push.cut, [0, 0]).x > 0.5
    {
        return current
    }

    let pane         = bitsOf(motion.w)
    let position     = cast(F32x2, cell + gridOrigin(push.origin) - gridOrigin(push.previousOrigin)) + motion.xy
    let previousSize = textureExtent(push.previous)
    let base         = cast(S32x2, Swag.floor(position))
    let part         = fraction(position)
    let expected     = decodeGuideDepth(motion.z)
    let mask         = push.checkTarget != 0 ? 0xFFFF_FFFF_u32 : PaneBits
    var sum: F32x4
    var support      = 0.0_f32
    for corner in 4_s32
    {
        let offset: S32x2 = [corner & 1, corner >> 1]
        let tap = base + offset
        if Swag.vecAny(tap < 0) or Swag.vecAny(tap >= previousSize)
        {
            continue
        }

        if ((bitsOf(fetchTexel(push.previousPlacements, tap).x) ^ pane) & mask) != 0
        {
            continue
        }

        let old   = fetchTexel(push.previous, tap)
        let guide = Swag.Gpu.unpackHalf2x16(bitsOf(old.w))
        if old.w >= 0 or Swag.abs(decodeGuideDepth(guide.x) - expected) > 0.03 * expected
        {
            continue
        }

        let shares = Swag.vecSelect(offset == 1, part, 1 - part)
        let weight = shares.x * shares.y
        sum     += cast(F32x4, [old.x, old.y, old.z, -1 - guide.y]) * weight
        support += weight
    }

    if support <= 0
    {
        return current
    }

    // Clip the premultiplied signal against the current footprint. An empty footprint must lose its old radiance, including after a
    // reflected target is no longer visible.
    var low  = current
    var high = current
    for i in 9_s32
    {
        let tap = Swag.min(Swag.max(cell + cast(S32x2, [i % 3 - 1, i / 3 - 1]), 0), size - 1)
        if ((bitsOf(fetchTexel(push.motion, tap).w) ^ pane) & PaneBits) != 0
        {
            continue
        }

        let neighbor = fetchTexel(push.samples, tap)
        if neighbor.w >= 0
        {
            continue
        }

        let other = decodeGuideDepth(-neighbor.w)
        if Swag.abs(other - depth) > 0.02 * depth
        {
            // Inverse depth is affine on a plane. Accept a steep slope only if the opposite sample confirms it, never across a fold of the
            // same pane.
            let opposite = 2 * cell - tap
            if Swag.vecAny(opposite < 0) or Swag.vecAny(opposite >= size)
            {
                continue
            }

            if ((bitsOf(fetchTexel(push.motion, opposite).w) ^ pane) & PaneBits) != 0
            {
                continue
            }

            let back = -fetchTexel(push.samples, opposite).w
            if back <= 0 or Swag.abs(depth / other + depth / decodeGuideDepth(back) - 2) > 0.004
            {
                continue
            }
        }

        let value = glossySignal(neighbor)
        low  = Swag.min(low, value)
        high = Swag.max(high, value)
    }

    return mix(current, clamp(sum / support, low, high), 0.72 * support)
}

// Accumulates the glossy reflections of the panes of glass over the frames.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func accumulateGlassReflections(push: GlassHistoryPush)
{
    let cell = cast(S32x2, Swag.Gpu.globalInvocationId().xy)
    let size = textureExtent(push.samples)
    if Swag.vecAny(cell >= size)
    {
        return
    }

    var value  = fetchTexel(push.samples, cell)
    let motion = fetchTexel(push.motion, cell)
    if value.w < 0
    {
        // The negative upper half tags glossy samples and keeps even zero coverage in a normal float. RGB stays premultiplied so the
        // missing share can take the fallback.
        let signal = glassHistory(ref push, cell, size, motion, glossySignal(value), decodeGuideDepth(-value.w))
        let guide  = Swag.Gpu.packHalf2x16([-value.w, -1 - signal.w])
        value = [signal.x, signal.y, signal.z, cast #bit (f32, guide)]
    }

    Swag.Gpu.store(imageAt!{.Rgba32F}(push.destination), cell, value)
    Swag.Gpu.store(imageAt!{.R32F}(push.placements), cell, splat4(motion.w))
}
