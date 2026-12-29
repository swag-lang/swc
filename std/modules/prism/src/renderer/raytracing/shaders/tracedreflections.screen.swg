#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[traceScreenReflections]].
struct ReflectionScreenPush
{
    view:          ConstElements!{ScreenView}
    parameters:    ConstElements!{ReflectionParameters}
    depth:         Sampled
    normals:       Sampled
    hzb:           Sampled
    lit:           Sampled
    previousDepth: Sampled
    motion:        Sampled
    cut:           Sampled
    rays:          Texels!{.Rgba32F}
    radiance:      Texels!{.Rgba16F}
    misses:        u32
    finalize:      u32
}

private groupshared var MissCount: u32
private groupshared var MissBase:  u32

// Follows a ray in the depth hierarchy, and stores its light where the previous frame shows it.
//
// An occluded or invalid history sample leaves the ray for scene traversal.
private func traceScreenReflection(push: *const ReflectionScreenPush, parameters: *const ReflectionParameters, view: *const ScreenView, cell: S32x2, position, normal, direction: F32x3, depth, screenShare: f32)->bool
{
    let reach  = view.reach(depth)
    let origin = position + normal * (0.002 * reach)
    let ray    = view.projectRay(origin, direction, Swag.min(parameters.distance, parameters.screenDistance))
    let levels = cast(s32, Swag.Shader.levelCount(push.hzb.texture()))
    let hit    = traceHierarchicalDepth(view, {push.hzb, push.depth, push.normals, levels}, ray, direction, parameters.screenThickness, cast(s32, parameters.iterations))
    if not hit.hit or hit.storedDepth >= 1
    {
        return false
    }

    let point = view.worldPosition(hit.position.xy, hit.storedDepth)
    if Swag.vecDot(point - position, normal) <= 0.001 * reach
    {
        return false
    }

    // The depth walk allows a thickness behind each texel. At a silhouette it
    // can find an unrelated surface well off the ray. Fade to scene traversal
    // once the reconstructed hit is more than a projected pixel off the ray.
    let offRay      = Swag.vecCross(point - origin, direction)
    let hitDepth    = view.linearDepth(hit.storedDepth)
    let pixelWidth  = 2 * view.spread(hitDepth) * view.viewport.w / Swag.abs(view.projection.y)
    let pixelSquare = pixelWidth * pixelWidth
    let raySupport  = 1 - smoothstep(pixelSquare, 4 * pixelSquare, Swag.vecDot(offRay, offRay))
    if raySupport <= 0
    {
        return false
    }

    let motion = push.motion.fetch(hit.texel)
    let uv     = view.previousRasterCoordinates(hit.position.xy, motion.xy, push.previousDepth)
    if Swag.vecAny(uv < 0) or Swag.vecAny(uv >= 1)
    {
        return false
    }

    let expected = Swag.exp2(motion.z)
    if expected <= 0
    {
        return false
    }

    let confidence = specularHistoryConfidence(view.towardCamera(point), direction, hit.roughness, hit.metallic) *
                     reflectionHistoryCoverage(hit.position.xy, uv) * screenShare * raySupport
    if sampleNoise(cell, cast(u32, view.camera.w), 8).x >= confidence
    {
        return false
    }

    // The lit copy carries the luminance of view textures through the bilinear footprint. A changing display cannot reuse a long
    // history.
    let history = screenHitHistory!{true}(view, push.lit, push.previousDepth, uv, expected, 0.005, 0)
    if history.light.w <= 0
    {
        return false
    }

    let lit        = cast(F32x4, [history.light.x, history.light.y, history.light.z, history.changing]) / history.light.w
    let light      = Swag.min(lit.xyz / Swag.max(view.exposure.y, 1e-8), ReflectionHalfMax)
    let isChanging = motion.w > 0 or lit.w > 0.2 * Swag.vecDot(lit.xyz, Luminance)
    Swag.Shader.store(push.rays.image(), cell, [point.x, point.y, point.z, 1])
    Swag.Shader.store(push.radiance.image(), cell, [light.x, light.y, light.z, isChanging ? 0.0_f32 : 1.0_f32])
    return true
}

// Draws each GGX ray once, tests the screen and compacts unresolved rays for scene traversal.
#[Swag.Shader.Compute(8, 8)]
func traceScreenReflections(push: ReflectionScreenPush)
{
    if Swag.Shader.localInvocationIndex() == 0
    {
        MissCount = 0
    }

    Swag.Shader.workgroupBarrier()
    let parameters = reflectionParameters(push.parameters)
    let at         = Swag.Shader.globalInvocationId().xy
    let cell       = cast(S32x2, at)
    var isMiss     = false
    var direction: F32x3
    if Swag.vecAll(at < parameters.raySize)
    {
        let view         = screenView(push.view)
        let p            = view.signalPixel(cell, parameters.scale, view.signalOffset(parameters.scale))
        let d            = push.depth.fetch(p).x
        let surface      = readGBuffer(push.normals, p)
        let hasWorldRay  = surface.roughness <= parameters.maxRoughness
        let screenShare = parameters.screenShare(surface.roughness)
        let hasScreenRay = push.lit.exists() and screenShare > 0
        var isAccepted   = false
        if d < 1 and (hasWorldRay or hasScreenRay)
        {
            let position = view.worldPosition(texelCenter(p, view.viewport.xy), d)
            let v        = normalize(view.towardCamera(position))
            let n        = surface.normal
            direction = sampleReflectionDirection(ref surface, v, TracedMinAlpha, cell, cast(u32, view.camera.w), 7)
            let isAbove = Swag.vecDot(direction, n) > 0
            isMiss = isAbove and hasWorldRay
            if isAbove and hasScreenRay
            {
                if push.cut.fetch([0, 0]).x <= 0.5
                {
                    isAccepted = traceScreenReflection(ref push, ref parameters, ref view, cell, position, n, direction, view.linearDepth(d), screenShare)
                }

                isMiss = hasWorldRay and not isAccepted
            }
        }

        if not isAccepted and not isMiss
        {
            Swag.Shader.store(push.rays.image(), cell, [0, 0, 0, -1])
            Swag.Shader.store(push.radiance.image(), cell, splat4(0))
        }
    }

    var slot = 0_u32
    if isMiss
    {
        slot = Swag.Shader.atomicAdd(ref MissCount, 1)
    }

    Swag.Shader.workgroupBarrier()
    if Swag.Shader.localInvocationIndex() == 0 and MissCount != 0
    {
        MissBase = reserveReflectionMisses(push.misses, MissCount, push.finalize)
    }

    Swag.Shader.workgroupBarrier()
    if isMiss
    {
        let cells = writableAt!{u32}(push.misses) + ReflectionMissOffset
        cells[MissBase + slot] = at.y * parameters.raySize.x + at.x
        Swag.Shader.store(push.rays.image(), cell, [direction.x, direction.y, direction.z, 0])
    }
}
