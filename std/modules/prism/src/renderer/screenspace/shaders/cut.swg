#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the detection of a camera cut.
struct CutPush
{
    view:           ConstElements!{ScreenView}
    depth:          Sampled            // Depth of the G-buffer.
    motion:         Sampled            // Motion of the G-buffer: current minus previous texture coordinates.
    previousDepth:  Sampled            // Linear depth of the previous frame, sampled.
    destination:    Texels!{.R32F}     // Image of the cut flag: one texel, one for a cut.
    depthTolerance: f32                // Relative depth difference past which a point misses.
}

private const CutGrid = 16_s32

// Fewest counted points that can make a cut.
private const MinimumCounted = 16_u32

private groupshared var CountedPoints: u32
private groupshared var MissedPoints:  u32

// Tells a camera cut from the depth history: whether the surfaces this frame shows are, for the most part, not the surfaces
// the previous frame showed where they reproject.
//
// One workgroup tests a grid of pixels spread over the frame. Each static surface it finds (whose motion in the G-buffer is
// the camera's alone) is reprojected into the previous frame, and the linear depth that frame stored there is compared with
// the depth the point had then. A point behind the previous camera, or whose stored depth differs by more than the tolerance,
// misses; a point that reprojects off screen is not counted, since an ordinary camera motion uncovers such points. The frame
// is a cut when more than half of the counted points miss: the temporal passes and the anti-aliasing then drop every history,
// instead of relying on the per-pixel tests and on the clipping, which keep history that happens to match.
#[Swag.Shader.Compute(16, 16)]
func detectCut(push: CutPush)
{
    let isFirst = Swag.Shader.localInvocationIndex() == 0
    if isFirst
    {
        CountedPoints = 0
        MissedPoints  = 0
    }

    Swag.Shader.workgroupBarrier()

    let view   = screenView(push.view)
    let size   = view.viewport.xy
    let local  = cast(F32x2, Swag.Shader.localInvocationId().xy)
    let p      = Swag.min(cast(S32x2, (local + 0.5) / cast(f32, CutGrid) * size), cast(S32x2, size) - 1)
    let stored = push.depth.fetch(p).x
    if stored < 1
    {
        let uv   = texelCenter(p, size)
        let clip = view.previousClip(view.worldPosition(uv, stored))
        if clip.w <= 0
        {
            countPoint(false)
        }
        else
        {
            // Motion without this frame's jitter, as the G-buffer stores it; the depth history lies on the previous frame's
            // jittered grid.
            let expected = view.previousClipDepth(clip)
            let previous = clip.xy / clip.w * 0.5 + 0.5
            let camera   = uv - view.jitter.xy * 0.5 - previous
            let motion   = push.motion.fetch(p).xyz
            let isStill  = Swag.vecLength((motion.xy - camera) * size) < 1 and
                           Swag.abs(Swag.exp2(motion.z) - expected) <= push.depthTolerance * expected
            let raster = view.previousRasterCoordinates(uv, camera, push.previousDepth)
            if isStill and Swag.vecAll(raster >= 0) and Swag.vecAll(raster < 1)
            {
                countPoint(isDepthKept(push.previousDepth, view.nearest(), raster, Swag.vecAll(Swag.abs(camera * size) < 0.5), expected, push.depthTolerance * expected))
            }
        }
    }

    Swag.Shader.workgroupBarrier()
    if isFirst
    {
        let counted = CountedPoints
        let isCut   = counted >= MinimumCounted and MissedPoints * 2 > counted
        Swag.Shader.store(push.destination.image(), [0, 0], splat4(isCut ? 1.0_f32 : 0.0_f32))
    }
}

private func countPoint(isKept: bool)
{
    discard Swag.Shader.atomicAdd(ref CountedPoints, 1)
    if not isKept
    {
        discard Swag.Shader.atomicAdd(ref MissedPoints, 1)
    }
}

// Reports whether the previous frame has a depth where it is expected.
//
// Jitter can put the nearest tap across a thin edge even when the camera is still. The footprint is tested for a motion
// smaller than a pixel only.
private func isDepthKept(depths: Sampled, sampler: SamplerSlot, at: F32x2, isSubpixel: bool, expected, tolerance: f32)->bool
{
    if isSubpixel
    {
        let near = Swag.Shader.gather(depths.texture(), sampler.sampler(), at)
        return Swag.vecAny(Swag.abs(near - expected) <= tolerance)
    }

    return Swag.abs(depths.sample(sampler, at).x - expected) <= tolerance
}
