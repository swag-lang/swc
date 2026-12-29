#global internal
#global namespace Shading

// Returns the local radiance at a ray hit, and applies the path transmission to the result used by the probe.
private func observedLight(push: *const ProbePush)->CacheObservation
{
    // The probes of the schedule that trace every ray come first, then those that trace their fixed rays only.
    let passes = probePasses(push)
    let field  = passes.field
    let rays   = field.constants().rays
    let listed = passes.listed()
    let at     = Swag.Shader.globalInvocationId().x
    var slot   = at / rays.x
    var ray    = at % rays.x
    if at >= listed.x * rays.x
    {
        let partial = at - listed.x * rays.x
        slot = listed.x + partial / rays.y
        ray  = partial % rays.y
    }

    if slot >= listed.x + listed.y
    {
        return {}
    }

    let result = passes.raysOf(slot).light(ray)
    if push.target != 0
    {
        let flat    = passes.rayBase(slot) + ray
        let results = writableAt!{F32x4}(push.rays)
        let tint    = results[push.target + flat].xyz
        if Swag.vecAny(tint != 1)
        {
            let light = result.xyz * tint
            results[flat * 2] = [light.x, light.y, light.z, result.w]
            if ray >= rays.y
            {
                let surface = results[flat * 2 + 1]
                let direct  = surface.yzw * tint
                results[flat * 2 + 1] = [surface.x, direct.x, direct.y, direct.z]
            }
        }
    }

    let probe = passes.probeOf(slot)
    let grid  = field.gridOf(probe)
    if ray >= rays.y and field.isCurrent(probe, grid) and field.state(probe) == ProbeInactive
    {
        return {}
    }

    // Placement writes distances without shading. A shaded black hit, in contrast, contributes a sample to the mean just like a
    // bright hit.
    if ray < rays.y and not field.isPlacementCurrent(probe, grid)
    {
        return {}
    }

    if result.w <= 0 or result.w >= ProbeMissDistance
    {
        return {}
    }

    return {true, radianceCacheCell(field.position(probe, grid) + field.rayDirection(probe, ray) * result.w), result.xyz}
}

// Adds the radiance and hit position of the probe rays of this frame to the persistent cache.
#[Swag.Shader.Compute(64)]
func collectProbeRays(push: ProbePush)
{
    radianceCachePublish(ref probePasses(ref push).field, push.cache, observedLight(ref push))
}
