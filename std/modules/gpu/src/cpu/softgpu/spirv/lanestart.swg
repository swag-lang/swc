#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// How a lane finds its memory at the start of an invocation.
//
// The memory of a lane holds the constants, the variables, and one slot for each result. Copying all of
// it for every pixel costs more than running a short shader, so a lane that already ran the module only
// gets back what an invocation may read before it writes it:
//
// - the variables, which are the only words that a pointer may name;
// - the values that a lane of a quad reads from the others ([[Gpu.SoftGpu.Spirv.Decoder.shareValue]]),
//   because another lane may have stopped, or taken another path, before it computed its own.
//
// A constant is never written: the accesses through a pointer stay inside the variables. A result is
// always written before it is read, since its definition dominates its uses.

// Words of the invocation memory.
struct SlotRange
{
    first: u32
    count: u32
}

// Words between two ranges that are copied with them, which costs less than another copy.
const MaxResetGap = 8_u32

impl Module
{
    // Returns whether `words` words from `slot` belong to variables of the invocation.
    #[Swag.Inline]
    mtd const holdsVariables(slot, words: u32)->bool
    {
        return slot < .variableEnds.count and cast(u64, slot) + words <= .variableEnds[slot]
    }
}

// Tracks the invocation slots that are restored when an existing lane starts again.
struct LaneLayout
{
    variables: Array!{SlotRange}     // Words that belong to invocation variables.
    shared:    Array!{SlotRange}     // Values that a lane reads from another lane.
}

impl LaneLayout
{
    // Records a variable of the invocation once its words have been reserved.
    mtd addVariable(first, count: u32)
        where ends .variables
    {
        .variables.add({first, count})
    }

    // Records the words another lane reads from this invocation.
    mtd addShared(range: SlotRange)
        where ends .shared
    {
        if range.count
        {
            .shared.add(range)
        }
    }

    // Computes what [[Gpu.SoftGpu.Spirv.Machine.start]] resets, once every slot is known.
    mtd const resolveResets(count: u32, variableEnds: *Array!{u32}, resets: *Array!{SlotRange})
        where ends variableEnds
        where ends resets
    {
        var marks: Array!{bool}
        marks.resize(count)
        for range in .variables
        {
            for i in range.count
            {
                marks[range.first + i] = true
            }
        }

        variableEnds.resize(count)
        var start = 0_u32
        while start < count
        {
            var end = start
            while end < count and marks[end]
            {
                end += 1
            }

            for slot in start until end
            {
                variableEnds[slot] = end
            }

            start = end + 1
        }

        for range in .shared
        {
            for i in range.count
            {
                marks[range.first + i] = true
            }
        }

        for slot in count where marks[slot]
        {
            if resets.count != 0
            {
                let last = resets.backPtr()
                if slot - (last.first + last.count) <= MaxResetGap
                {
                    last.count = slot + 1 - last.first
                    continue
                }
            }

            resets.add({slot, 1})
        }
    }
}

impl Machine
{
    // Gives a lane the memory of a new invocation.
    mtd resetMemory(mod: *const Module, lane: *Lane)
        where ends lane.mem
    {
        // The machine belongs to its module, so a lane of the right size already ran it.
        let count = mod.template.count
        if lane.mem.count != count
        {
            lane.mem.resize(count)
            Slice.copy(lane.mem.toSlice(), mod.template.toSlice())
            return
        }

        let memory   = lane.mem.toSlice()
        let template = mod.template.toSlice()
        for range in mod.resets
        {
            let first = cast(u64, range.first)
            let end   = first + range.count
            Slice.copy(memory[first until end], template[first until end])
        }
    }
}
