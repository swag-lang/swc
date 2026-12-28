#global internal

using Core

// What the schedule reads of a probe.
struct ProbeStatus
{
    current: bool     // Traced at its current grid coordinate
    state:   u32      // Such as `Shading.ProbeActive`
    updates: u32      // Updates since it became active at its current grid coordinate
    excess:  f32      // How far its last irradiance update lay beyond its noise, in multiples of it
}

// The probes that one frame updates.
struct ProbeBatch
{
    full:    Array!{u32}     // Those that trace every ray
    partial: Array!{u32}     // Those that trace their fixed rays only
    cursors: [3] u32         // First probe of each sweep for the next frame
}

impl ProbeStatus
{
    // Returns the sweep of the schedule that lists the probe, and whether it traces its fixed rays only.
    mtd const sweep()->struct { sweep: u32, fixedOnly: bool }
    {
        if not .current
        {
            return {0, false}
        }

        if .state == Shading.ProbeInactive
        {
            return {2, true}
        }

        if .updates == 0
        {
            return {0, false}
        }

        return {.excess >= Shading.ChangePriority ? 1 : 2, false}
    }
}

impl ProbeBatch
{
    mtd const requireSame(other: *const ProbeBatch)
    {
        Swag.require(.full.toSlice() == other.full.toSlice() and .partial.toSlice() == other.partial.toSlice(),
                     Format.toString("the schedule lists other probes than its rule: % and % for % and %", .full, .partial, other.full, other.partial))
        Swag.require(.cursors == other.cursors, "a sweep starts from another probe than its rule tells")
    }
}

// Returns the constants of a volume in a frame.
func probeConstants(volume: *const ProbeVolume, frame: u32 = 1)->Shading.ProbeConstants
{
    var result: #returntype
    volume.fillConstants(ref result, {}, frame)
    return result
}

// Returns the probes that a frame must update: the rule of `scheduleProbes`, one probe after the other.
//
// Three sweeps walk the probes in turn, each from its own cursor: the fresh probes, which entered the volume or never got blended there; those whose
// last update lay far beyond its noise; every other probe. The first probe that the rest of the budget or a limit excludes ends the
// schedule, and becomes the cursor of its sweep.
func expectedSchedule(volume: *const ProbeVolume, probes: [..] const ProbeStatus, cursors: [3] u32)->ProbeBatch
{
    var result: #returntype
    result.cursors = cursors
    let count  = cast(u32, probes.count)
    let limits = volume.dispatchLimits
    var left   = volume.rayBudget
    for sweep in 3
    {
        let cursor = cursors[sweep] % count
        for rank in count
        {
            let probe = (cursor + rank) % count
            let place = probes[probe].sweep()
            if place.sweep != sweep
            {
                continue
            }

            let cost = place.fixedOnly ? ProbeVolume.FixedRays : volume.raysPerProbe
            let room = place.fixedOnly ? result.partial.count < limits.partial : result.full.count < limits.full
            if cost > left or
               not room or
               result.full.count + result.partial.count >= limits.listed
            {
                result.cursors[sweep] = probe
                return result
            }

            left -= cost
            if place.fixedOnly
            {
                result.partial.add(probe)
            }
            else
            {
                result.full.add(probe)
            }
        }
    }

    return result
}

// Returns the probes that the schedule pass lists, run on the CPU device, and checks them against the rule.
func scheduleProbes(volume: *const ProbeVolume, probes: [..] const ProbeStatus, cursors: [3] u32)->ProbeBatch
{
    const Frame = 40_u32
    let count     = volume.probeCount()
    var constants = probeConstants(volume, Frame)
    var data:     Array!{Shading.U32x4}
    var schedule: Array!{Shading.U32x4}
    Swag.require(count == volume.storageCount() and count == probes.count)
    for status, slot in probes
    {
        let probe = cast(u32, slot)
        let grid  = constants.gridOf(probe) + (status.current ? 0_s32 : 1_s32)
        let key   = constants.gridKey(probe / constants.storage.w, grid)
        data.add([0, 0, 0, status.state])
        data.add([key.x, key.y, key.z, status.updates])
        data.add([1, 1, cast #bit (u32, status.excess), 0])
    }

    let lists = Shading.ProbeScheduleHeader
    schedule.resize(lists + (count + 3) / 4 + volume.raysPerProbe)
    schedule[4] = [cursors[0], cursors[1], cursors[2], 0]
    var trial: StageTrial
    trial.add(cast([1] Shading.ProbeConstants, [constants]))
    trial.add(data.toSlice())
    trial.add(schedule.toSlice())
    trial.links.add({0, cast(u32, #offsetof(Shading.ProbeConstants.schedule) / 4), 2})
    let limits = volume.dispatchLimits
    trial.run!{Shading.ProbePush}(GlobalIllumination.passShaders(.Schedule),
                                  {maxFull: limits.full, maxPartial: limits.partial, maxListed: limits.listed},
                                  func(push: *Shading.ProbePush, tables: [..] const u32)
    {
        push.volume = tables[0]
        push.data   = tables[1]
    })

    let texels = Swag.makeSlice(cast([*] const Shading.U32x4, trial.results[2].toSlice().buffer), schedule.count)
    var result = readBatch(texels, count)
    let wanted = expectedSchedule(volume, probes, cursors)
    result.requireSame(ref wanted)
    return result
}

// Returns the schedule that a buffer of `count` probes holds.
func readBatch(texels: [..] const Shading.U32x4, count: u32)->ProbeBatch
{
    var result: #returntype
    let list = cast([*] const u32, ref texels[Shading.ProbeScheduleHeader])
    for axis in 3
    {
        result.cursors[axis] = texels[4][axis]
    }

    for slot in texels[5].x
    {
        result.full.add(list[slot])
    }

    for slot in texels[5].y
    {
        result.partial.add(list[count - 1 - slot])
    }

    return result
}
