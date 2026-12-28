#global internal
#global namespace Shading

private const ScheduleGroup = 256_u32
private const ScheduleNone  = 0xFFFFFFFF_u32
const ChangePriority        = 2.0_f32         // Excess over the noise from which the light of a probe changed.
private const FixedItem     = 0x10000_u32     // Count of a probe that traces its fixed rays only.

// A group lists at most 256 probes. A 16-bit count per list lets one inclusive scan assign both list positions and compute
// the ray cost, without counter atomics.
private groupshared var ScanCounts:   [2 * ScheduleGroup] u32
private groupshared var LeftBudget:   u32
private groupshared var FullCount:    u32
private groupshared var FixedCount:   u32
private groupshared var RejectedLane: u32
private groupshared var HasItems:     u32

// Each lane classifies up to 32 probes in the first sweep. The next sweeps start at different cursors but can reuse the same
// two-bit codes. Larger grids fall back to classifying on demand.
private const CachedProbes = ScheduleGroup * 32
private groupshared var ProbeClasses: [ScheduleGroup] U32x2

// Tells whether a displaced probe tries its place again, after streaming settles. A zero stamp belongs to a probe still
// finding its way out of geometry.
private func needsRestart(field: *const ProbeField, slot: u32)->bool
{
    let settled = cast #bit (u32, field.cascade(0).origin.w)
    if settled == 0
    {
        return false
    }

    let stamp = field.history(slot).x
    return stamp != 0 and stamp < settled and Swag.vecAny(field.offset(slot) != 0)
}

// The turn of a probe.
private struct ProbeTurn
{
    sweep:   u32      // The sweep that lists it.
    isFixed: bool     // It traces its fixed rays only.
}

private func probeTurn(field: *const ProbeField, probe: u32, grid: S32x3)->ProbeTurn
{
    if not field.isCurrent(probe, grid)
    {
        return {}
    }

    if field.state(probe) == ProbeInactive
    {
        return {2, true}
    }

    if field.stored(probe).w == 0
    {
        return {}
    }

    return {cast #bit (f32, field.history(probe).z) >= ChangePriority ? 1_u32 : 2_u32, false}
}

// Tells whether the budget and each dispatch limit hold for the whole accepted prefix of the list.
private func fitsSchedule(push: *const ProbePush, full, fixed, cost, left: u32)->bool
{
    let allFull  = FullCount + full
    let allFixed = FixedCount + fixed
    return cost <= left and
           allFull <= push.maxFull and
           allFixed <= push.maxPartial and
           allFull + allFixed <= push.maxListed
}

// Folds the rays of the last frame into the mean of their cells, then empties the cells for the rays of this frame.
private func foldSheets(field: *const ProbeField, edit, local: u32)
{
    let data  = writableAt!{U32x4}(field.data)
    let frame = field.constants().rays.w
    let start = field.sheetBase(SheetAdded)
    let means = field.sheetBase(SheetKept)
    var i     = local
    while i < SheetCells
    {
        let slot   = start + 2 * i
        let mean   = means + 2 * i
        let added  = data[slot]
        let kept   = data[mean]
        let isLive = kept.x != 0 and kept.y >= edit and frame - #wrap kept.y <= SheetIdle
        let count  = added.z >= edit ? cast(f32, Swag.min(added.y, 4096)) : 0.0_f32
        if count > 0 and (not isLive or added.x == kept.x)
        {
            let samples = isLive ? cast #bit (f32, kept.z) : 0.0_f32
            let rate    = sheetRate(cast #bit (f32, kept.w), samples, count)
            let light   = cast(F32x3, data[slot + 1].xyz) / (1024 * count)
            let blended = sheetBlend(isLive ? floatsOf(data[mean + 1]).xyz : splat3(0), samples, rate, light, count)
            let bits    = cast #bit (U32x4, blended)
            data[mean]     = [added.x, added.z, bits.w, cast #bit (u32, rate)]
            data[mean + 1] = [bits.x, bits.y, bits.z, 0]
        }
        else if isLive
        {
            writableAt!{u32}(field.data)[4 * mean + 3] = cast #bit (u32, sheetRate(cast #bit (f32, kept.w), 1, 0))
        }
        else if kept.x != 0
        {
            data[mean] = cast(U32x4, [0, 0, 0, 0])
        }

        data[slot]     = [0, 0, frame, 0]
        data[slot + 1] = cast(U32x4, [0, 0, 0, 0])
        i += ScheduleGroup
    }
}

// Lists the probes this frame updates, by priority, within the ray budget of the frame, in one workgroup:
// `Prism.ProbeVolume.scheduled` is the CPU statement of the same rule.
//
// Three sweeps walk every probe in turn. The first lists the fresh and pending probes, which entered the volume, moved or woke
// up, and wait for a complete ray set there; the second the probes whose last update lay far beyond its noise, whose light
// changed; the third every other probe. A probe that traces every ray costs the rays per probe; an inactive probe traces its
// fixed rays only and costs those. The first probe that no longer fits ends the schedule; each sweep starts from where it
// ended last, so every probe of a sweep takes its turn whatever the sweeps before it took. The pass then writes the dispatch
// arguments of the trace, the relocation and the blends: see [[ProbePush]].
#[Swag.Shader.Compute(256)]
func scheduleProbes(push: ProbePush)
{
    let field    = probePasses(ref push, isWritten: true).field
    let volume   = field.constants()
    let local    = Swag.Shader.localInvocationIndex()
    let data     = writableAt!{U32x4}(push.data)
    let schedule = writableAt!{U32x4}(volume.schedule.x)

    // The trace counts the hits it leaves to the lighting pass from an empty dispatch.
    if push.target != 0 and local == 0
    {
        writableAt!{U32x4}(push.target)[0] = [0, 1, 1, 0]
    }

    // All trace, cache, relocation and atlas dispatches consume the same directions.
    let rays   = volume.rays
    let counts = volume.counts
    let probes = counts.x * counts.y * counts.z * counts.w
    let table  = field.directionBase()
    var ray    = local
    while ray < rays.x
    {
        let isFixed = ray < rays.y
        let turned  = probeSphericalFibonacci(isFixed ? ray : ray - rays.y, isFixed ? rays.y : rays.x - rays.y)
        schedule[table + ray] = cast #bit (U32x4, cast(F32x4, [turned.x, turned.y, turned.z, 0]))
        ray += ScheduleGroup
    }

    let slots = volume.storage.w * counts.w
    let edit  = Swag.max(volume.schedule.y, field.lightingEdit())
    if slots != probes and rays.w == edit
    {
        // The active probes can respond to the edit on their next update. Cached probes outside the grid will receive no updates
        // until they are needed.
        var slot = local
        while slot < slots
        {
            let grid = field.gridOf(slot)
            if field.state(slot) != ProbeFresh and
               (not field.isInCascade(slot / volume.storage.w, grid) or
                not field.isCurrent(slot, grid) or
                needsRestart(ref field, slot))
            {
                data[slot * ProbeDataTexels] = cast(U32x4, [0, 0, 0, 0])
            }

            slot += ScheduleGroup
        }

        Swag.Shader.memoryBarrier(.Buffer)
        Swag.Shader.workgroupBarrier()
    }

    if volume.schedule.w != 0
    {
        foldSheets(ref field, edit, local)
    }

    let first = schedule[4]
    var cursors: [3] u32 = [first.x % probes, first.y % probes, first.z % probes]
    if local == 0
    {
        LeftBudget   = rays.z
        FullCount    = 0
        FixedCount   = 0
        RejectedLane = ScheduleNone
        HasItems     = 0
    }

    let isCached    = probes <= CachedProbes
    let firstCursor = cursors[0]
    var classes: U32x2
    for sweep in 3_u32
    {
        let cursor = cursors[sweep]
        var start  = 0_u32
        while start < probes
        {
            Swag.Shader.workgroupBarrier()
            if RejectedLane != ScheduleNone
            {
                break
            }

            let rank     = start + local
            let block    = start / ScheduleGroup
            var probe    = cursor + rank
            var item     = 0_u32
            var slot     = 0_u32
            var isFixed  = false
            var restarts = false
            start += ScheduleGroup
            if probe >= probes
            {
                probe -= probes
            }

            if rank < probes
            {
                var grid: S32x3
                if sweep == 0 or not isCached
                {
                    // Classify the placement once per probe before tracing its rays.
                    slot     = field.activeIndex(probe, ref grid)
                    restarts = sweep == 0 and needsRestart(ref field, slot)
                    var turn: ProbeTurn
                    if not restarts
                    {
                        turn = probeTurn(ref field, slot, grid)
                    }

                    isFixed = turn.isFixed
                    if isCached
                    {
                        let code = (isFixed ? 3_u32 : turn.sweep) << (2 * (block % 16))
                        classes |= block < 16 ? cast(U32x2, [code, 0]) : cast(U32x2, [0, code])
                    }

                    if turn.sweep == sweep
                    {
                        item = isFixed ? FixedItem : 1_u32
                    }
                }
                else
                {
                    let firstRank  = probe >= firstCursor ? probe - firstCursor : probe + probes - firstCursor
                    let firstBlock = firstRank / ScheduleGroup
                    let codes      = ProbeClasses[firstRank % ScheduleGroup]
                    let code       = ((firstBlock < 16 ? codes.x : codes.y) >> (2 * (firstBlock % 16))) & 3
                    isFixed = code == 3
                    if Swag.min(code, 2) == sweep
                    {
                        slot = field.activeIndex(probe, ref grid)
                        item = isFixed ? FixedItem : 1_u32
                    }
                }
            }

            // Fold two binary scan steps into each round. The halves alternate so one barrier separates writing a round's counts from
            // reading them in the next. Fresh and changed probes are often sparse: an empty block needs no prefix scan.
            var prefix = item
            var source = 0_u32
            ScanCounts[local] = prefix
            if sweep < 2 and item != 0
            {
                Swag.Shader.atomicOr(ref HasItems, 1)
            }

            Swag.Shader.workgroupBarrier()
            if sweep < 2 and HasItems == 0
            {
                continue
            }

            var offset = 1_u32
            while offset < ScheduleGroup
            {
                if local >= offset
                {
                    prefix += ScanCounts[source + local - offset]
                }

                if local >= 2 * offset
                {
                    prefix += ScanCounts[source + local - 2 * offset]
                }

                if local >= 3 * offset
                {
                    prefix += ScanCounts[source + local - 3 * offset]
                }

                source ^= ScheduleGroup
                ScanCounts[source + local] = prefix
                if offset < ScheduleGroup / 4
                {
                    Swag.Shader.workgroupBarrier()
                }

                offset <<= 2
            }

            let full  = prefix & 0xFFFF
            let fixed = prefix >> 16
            let cost  = full * rays.x + fixed * rays.y
            let left  = LeftBudget
            if item != 0
            {
                if fitsSchedule(ref push, full, fixed, cost, left)
                {
                    // Keep the old light until this probe has a full ray budget. All consumers will now start at the grid center.
                    if restarts
                    {
                        data[slot * ProbeDataTexels] = cast(U32x4, [0, 0, 0, 0])
                    }

                    let entry = isFixed ? probes - FixedCount - fixed : FullCount + full - 1
                    writableAt!{u32}(volume.schedule.x)[ProbeScheduleHeader * 4 + entry] = slot
                }
                else if fitsSchedule(ref push, isFixed ? full : full - 1, isFixed ? fixed - 1 : fixed, cost - (isFixed ? rays.y : rays.x), left)
                {
                    // Exactly one prefix crosses a bound. Resume at the rejected probe next frame.
                    RejectedLane = local
                }
            }

            Swag.Shader.workgroupBarrier()
            if local == 0
            {
                let accepted = Swag.min(RejectedLane, ScheduleGroup)
                let total    = accepted == 0 ? 0_u32 : ScanCounts[source + accepted - 1]
                FullCount  += total & 0xFFFF
                FixedCount += total >> 16
                LeftBudget = left - ((total & 0xFFFF) * rays.x + (total >> 16) * rays.y)
                HasItems   = 0
                if RejectedLane != ScheduleNone
                {
                    cursors[sweep] = (cursor + start - ScheduleGroup + RejectedLane) % probes
                }
            }
        }

        if sweep == 0
        {
            // The barrier at the start of the next sweep publishes the codes. A rejected probe ends all sweeps before they can read a
            // partial cache. Uncached sweeps read the state written by the first sweep.
            if isCached
            {
                ProbeClasses[local] = classes
            }
            else if volume.cascades[0].origin.w != 0
            {
                Swag.Shader.memoryBarrier(.Buffer)
            }
        }
    }

    Swag.Shader.workgroupBarrier()
    if local == 0
    {
        let full  = FullCount
        let fixed = FixedCount
        schedule[0] = [rays.x / 32, full, 1, 0]
        schedule[1] = [rays.y / 32, fixed, 1, 0]
        schedule[2] = [(full + fixed + 31) / 32, 1, 1, 0]
        schedule[3] = [full, 1, 1, 0]
        schedule[4] = [cursors[0], cursors[1], cursors[2], 0]
        schedule[5] = [full, fixed, 0, 0]
    }
}
