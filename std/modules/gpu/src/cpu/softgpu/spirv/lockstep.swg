#global namespace SoftGpu.Spirv

using Swag, Core

// How the lanes of a run execute instructions together.
//
// An instruction costs much less for several lanes than several times for one, so the lanes of a quad,
// or those of consecutive invocations of a workgroup, advance as one group. A branch that sends them
// to different places splits the group. Each part then runs up to the merge block of the branch, where
// the lanes wait for each other and form one group again. Those that leave the function first wait
// where its caller goes on.
//
// A place where lanes wait holds an `Ins.Meet` instead of its instruction for that time, so nothing
// else has to compare its position with it. A module runs one entry point at a time, so nobody else
// reads its code meanwhile.
//
// The invocations may run in any order between two points that synchronize them, because a program has
// no data race, except that the result of an atomic can tell which one came first. Such a result does not
// depend on how the lanes are grouped: `Ins.InOrder` precedes each atomic, and stops a lane that runs
// with others. When none of them can go further, each runs from there alone, in the order of the
// invocations.

// The most lanes that run an instruction together.
const GroupSize = 4_u32

// Lanes that run together, or that will, by position in `Machine.lanes`.
struct LaneGroup
{
    count: u32
    index: [GroupSize] u32
}

impl LaneGroup
{
    mtd add(lane: u32)
    {
        .index[.count] = lane
        .count         += 1
    }

    mtd join(lanes: LaneGroup)
    {
        for i in lanes.count
        {
            .add(lanes.index[i])
        }
    }
}

impl Decoder
{
    // Emits where the paths that leave the block being decoded meet again.
    mtd emitMerge()
        where ends .patches
        where ends any Module.code
    {
        if .mergeStack.isEmpty()
        {
            .emit(NoValue)
            return
        }

        .patches.add({cast(u32, .mod.code.count), .mergeStack.back()})
        .emit(0)
    }
}

impl Machine
{
    // Runs every lane until it ends or waits at an instruction that needs the other lanes.
    mtd advance(mod: *const Module, bindings: IBindings)
    {
        var first = 0_u32
        while first < .laneCount
        {
            let end = Math.min(first + GroupSize, .laneCount)
            .unordered = mod.atomics and end - first > 1
            .runLanes(mod, bindings, .ready(first, end))
            if .unordered
            {
                .unordered = false
                for i in first until end
                {
                    .runLanes(mod, bindings, .ready(i, i + 1))
                }
            }

            first = end
        }
    }

    // Returns the lanes from `first` to `end` excluded that can go on.
    mtd const ready(first, end: u32)->LaneGroup
    {
        var result: LaneGroup
        for i in first until end
        {
            let lane = ref .lanes[i]
            if not lane.done and not lane.blocked
            {
                result.add(i)
            }
        }

        return result
    }

    // Runs lanes that may stand at different places until each ends, waits at an instruction that needs
    // other lanes, must go on alone, or reaches an `Ins.Meet` that the caller placed.
    mtd runLanes(mod: *const Module, bindings: IBindings, lanes: LaneGroup)
    {
        let code = mod.code.storage()
        var left = lanes
        while left.count > 0
        {
            let group = .takeGroup(ref left)
            if not .exec(mod, bindings, ref group)
            {
                continue
            }

            let merge = .meeting
            if merge == NoValue
            {
                left.join(group)
                continue
            }

            // The first branch that splits the lanes of a call also makes them meet where it returns.
            let lead = ref .lanes[group.index[0]]
            let back = lead.sp > 0 ? lead.retPc[lead.sp - 1] : NoValue
            if back == NoValue or code[back] == cast(u32, Ins.Meet)
            {
                left.join(.runUntil(mod, bindings, group, merge))
                continue
            }

            let saved = code[back]
            code[back] = cast(u32, Ins.Meet)
            .runLanes(mod, bindings, .runUntil(mod, bindings, group, merge))
            code[back] = saved
            left.join(.standing(group, back))
        }
    }

    // Runs lanes until each ends, waits, or stands at the position `place`. Returns those that stand
    // there, or none when the caller already makes lanes meet at that place.
    mtd runUntil(mod: *const Module, bindings: IBindings, lanes: LaneGroup, place: u32)->LaneGroup
    {
        let code  = mod.code.storage()
        let saved = code[place]
        code[place] = cast(u32, Ins.Meet)
        .runLanes(mod, bindings, lanes)
        code[place] = saved
        return saved == cast(u32, Ins.Meet) ? {} : .standing(lanes, place)
    }

    // Returns the lanes that stand at the position `place`, ready to run.
    mtd const standing(lanes: LaneGroup, place: u32)->LaneGroup
    {
        var result: LaneGroup
        for i in lanes.count
        {
            let lane = ref .lanes[lanes.index[i]]
            if lane.pc == place and not lane.done and not lane.blocked
            {
                result.add(lanes.index[i])
            }
        }

        return result
    }

    // Takes out of `lanes` the first one and those that stand at the same instruction, in the same call.
    mtd const takeGroup(lanes: *LaneGroup)->LaneGroup
    {
        let first = ref .lanes[lanes.index[0]]
        let all   = deref lanes
        var result: LaneGroup
        deref lanes = {}
        for i in all.count
        {
            let lane = ref .lanes[all.index[i]]
            if samePlace(lane, first)
            {
                result.add(all.index[i])
            }
            else
            {
                lanes.add(all.index[i])
            }
        }

        return result
    }
}

// Returns whether two lanes stand at the same instruction, in the same call.
func samePlace(a, b: *const Lane)->bool
{
    if a.pc != b.pc or a.sp != b.sp
    {
        return false
    }

    for i in a.sp
    {
        if a.retPc[i] != b.retPc[i]
        {
            return false
        }
    }

    return true
}
