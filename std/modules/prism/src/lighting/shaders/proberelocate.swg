#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

const BackfaceFraction = 0.25_f32
const MinFrontDistance = 0.3_f32

// Where a probe stands after its fixed rays.
struct ProbePlacement
{
    offset:  F32x3
    state:   u32
    isMoved: bool
}

// What the fixed rays of a probe found.
struct ProbeSurroundings
{
    rays:            u32     // Rays traced.
    backfaces:       u32     // Those that hit the back of a one-sided surface.
    nearestFront:    f32 = 1e30_f32     // Distance of the nearest front face, then its direction.
    nearestFrontRay: F32x3
    nearestBack:     f32 = 1e30_f32     // Distance of the nearest back face, then its direction.
    nearestBackRay:  F32x3
    farthest:        f32     // Distance of the farthest front face, then its direction, for leaving a corner.
    farthestRay:     F32x3
    contacts:        F32x3     // Sum of the normals of the surfaces that the probe touches.
    isCellNear:      bool      // A surface is in the cell of the probe: within the spacing along every axis.
}

// Returns what the fixed rays of a slot found.
private func surroundingsOf(passes: *const ProbePasses, slot: u32, spacing: f32)->ProbeSurroundings
{
    let results = passes.raysOf(slot)
    var result  = ProbeSurroundings{rays: passes.field.constants().rays.y}
    for ray in result.rays
    {
        let distance = results.light(ray).w
        if distance == 0
        {
            result.contacts   += results.surface(ray).yzw
            result.isCellNear = true
            continue
        }

        let direction = passes.field.fixedRayDirection(ray)
        if distance < 0
        {
            // Back faces were stored at a fifth of their distance.
            let back = -distance * 5
            result.backfaces += 1
            if back < result.nearestBack
            {
                result.nearestBack    = back
                result.nearestBackRay = direction
            }

            continue
        }

        if distance >= ProbeMissDistance
        {
            continue
        }

        if Swag.vecAll(Swag.abs(direction * distance) <= spacing)
        {
            result.isCellNear = true
        }

        if distance < result.nearestFront
        {
            result.nearestFront    = distance
            result.nearestFrontRay = direction
        }

        if distance > result.farthest
        {
            result.farthest    = distance
            result.farthestRay = direction
        }
    }

    return result
}

// Relocates and classifies a probe that stood at `placed`.
func placeProbe(seen: *const ProbeSurroundings, spacing: f32, placed: ProbePlacement)->ProbePlacement
{
    let isInside = cast(f32, seen.backfaces) > BackfaceFraction * cast(f32, seen.rays)
    var offset   = placed.offset
    if Swag.vecDot(seen.contacts, seen.contacts) > 0
    {
        offset += normalize(seen.contacts) * (0.1 * spacing)
    }
    else if isInside and seen.nearestBack < 1e30
    {
        offset += seen.nearestBackRay * (seen.nearestBack + 0.1 * spacing)
    }
    else if (placed.state == ProbeFresh or placed.state == ProbeInactive) and
            seen.nearestFront < MinFrontDistance * spacing and
            seen.farthest > seen.nearestFront
    {
        let step = Swag.min(MinFrontDistance * spacing - seen.nearestFront, MinFrontDistance * spacing)
        let away = seen.farthestRay - seen.nearestFrontRay
        if Swag.vecDot(away, away) > 0
        {
            offset += normalize(away) * step
        }
    }

    offset = clamp(offset, splat3(-0.45 * spacing), splat3(0.45 * spacing))
    let isMoved = Swag.vecLength(offset - placed.offset) > 0.01 * spacing

    // Rays traced before a move belong to the old origin. An inactive probe traced only fixed rays. In both cases a probe that
    // shading would read waits for a complete ray set before publishing a new atlas tile. A probe still inside geometry or far
    // from any surface after a move stays inactive: its relocation reads the fixed rays alone, so it keeps moving on those, and
    // the full rays of a pending probe would buy nothing (a probe deep in a wall steps out over several traces).
    let isKept = not isInside and seen.isCellNear
    let state  = isMoved or placed.state == ProbeInactive ? ProbePending : ProbeActive
    return {isMoved ? offset : placed.offset, isKept ? state : ProbeInactive, isMoved}
}

// Relocates and classifies the probes this frame updates, one invocation per probe, from what their fixed rays found (Majercik
// et al. 2021, and RTXGI).
//
// A probe inside geometry crosses its nearest back face, one too near a front face moves away from it, and the offset never
// leaves the probe's half cell; a probe still inside geometry, or with no surface in its cell, is inactive.
//
// It also stamps each probe with its current grid coordinate: a probe stamped at another one entered the volume since its last
// update, and starts again from zero offset and zero updates, so that the blending passes replace its maps rather than blend
// them. A probe that moved, or woke up from its fixed rays, is pending until a complete ray set at its origin. A probe that
// stays active is blended this frame: it counts the update, and keeps the frames since its previous blend, by which the blends
// scale the hysteresis.
#[Swag.Shader.Compute(32)]
func relocateProbes(push: ProbePush)
{
    let passes = probePasses(ref push, isWritten: true)
    let field  = passes.field
    let volume = field.constants()
    let listed = passes.listed()
    let slot   = Swag.Shader.globalInvocationId().x
    if slot >= listed.x + listed.y
    {
        return
    }

    let data      = writableAt!{U32x4}(push.data)
    let probe     = passes.probeOf(slot)
    let base      = probe * ProbeDataTexels
    let grid      = field.gridOf(probe)
    let isCurrent = field.isCurrent(probe, grid)
    var placement: ProbePlacement
    var blend:     U32x4
    if isCurrent
    {
        let kept = data[base]
        placement.offset = floatsOf(kept).xyz
        placement.state  = kept.w
        blend = data[base + 2]
    }

    let previousState = placement.state
    let isPlaced      = field.isPlacementCurrent(probe, grid)
    if isPlaced and previousState == ProbeInactive
    {
        return
    }

    if not isPlaced
    {
        let spacing = field.cascade(probe / field.storage().w).spacing
        let seen    = surroundingsOf(ref passes, slot, spacing)
        placement = placeProbe(ref seen, spacing, placement)
    }

    // An active probe traced every ray: it counts the update, keeps the frame of this blend and the frames since its previous one,
    // and counts its updates since the last edit of the lighting, from one at its first update after the edit.
    let isActive = placement.state == ProbeActive
    let updates  = isActive ? (previousState == ProbeActive ? data[base + 1].w + 1 : 1_u32) : 0_u32
    let rays     = volume.rays
    if isActive
    {
        let edit   = field.lightingEdit()
        let relit  = updates <= 1 or blend.x < edit ? 1_u32 : blend.w + 1
        var period = updates > 1 ? rays.w - blend.x : 0_u32
        let counts = volume.counts
        let active = counts.x * counts.y * counts.z
        if volume.storage.w != active and blend.x >= Swag.max(volume.schedule.y, edit)
        {
            // In an unchanged scene, time spent out of view must not make one new ray batch outweigh the history of a returning probe.
            period = Swag.min(period, 1 + (active * counts.w * rays.x - 1) / rays.z)
        }

        blend = [rays.w, period, blend.z, relit]
    }
    else
    {
        blend = [placement.isMoved ? 0_u32 : rays.w, 0, 0, 0]
    }

    let offset = cast #bit (U32x3, placement.offset)
    let key    = field.gridKey(probe / volume.storage.w, grid)
    data[base]     = [offset.x, offset.y, offset.z, placement.state]
    data[base + 1] = [key.x, key.y, key.z, updates]
    data[base + 2] = blend
}
