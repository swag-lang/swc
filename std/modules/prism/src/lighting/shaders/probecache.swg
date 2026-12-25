#global internal
#global namespace Shading

// Returns what a probe ray of this frame saw.
private func observedLight(push: *const ProbePush)->CacheObservation
{
    // The probes of the schedule that trace every ray come first, then those that trace their fixed rays only.
    let passes = probePasses(push)
    let field  = passes.field
    let rays   = field.constants().rays
    let listed = passes.listed()
    let at     = Swag.Gpu.globalInvocationId().x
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

    let result = passes.raysOf(slot).light(ray)
    if result.w <= 0 or result.w >= ProbeMissDistance
    {
        return {}
    }

    return {true, radianceCacheCell(field.position(probe, grid) + field.rayDirection(probe, ray) * result.w), result.xyz}
}

// Adds the radiance and hit position of the probe rays of this frame to the persistent cache.
#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func collectProbeRays(push: ProbePush)
{
    radianceCachePublish(ref probePasses(ref push).field, push.cache, observedLight(ref push))
}
