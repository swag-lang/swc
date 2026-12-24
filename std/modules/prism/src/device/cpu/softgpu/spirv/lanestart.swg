#global namespace SoftGpu.Spirv

using Swag, Core

// How a lane finds its memory at the start of an invocation.
//
// The memory of a lane holds the constants, the variables, and one slot for each result. Copying all of
// it for every pixel costs more than running a short shader, so a lane that already ran the module only
// gets back what an invocation may read before it writes it:
//
// - the variables, which are the only words that a pointer may name;
// - the values that a lane of a quad reads from the others ([[Prism.SoftGpu.Spirv.Decoder.shareValue]]),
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
        return slot < .variableEnds.count and cast(u64, slot) + words <= .variableEnds.storage()[slot]
    }
}

impl Decoder
{
    // Reserves the words of a variable of the invocation and returns the first one.
    mtd allocVariable(words: u32)->u32
        where ends .variableSlots
        where ends any Module.template
    {
        let slot = .alloc(words)
        .variableSlots.add({slot, words})
        return slot
    }

    // Records that the lanes of a group read `words` words from `slot` in the memory of each other.
    mtd shareValue(slot, words: u32)
        where ends .sharedSlots
    {
        .sharedSlots.add({slot, words})
    }

    // Computes what [[Prism.SoftGpu.Spirv.Machine.start]] resets, once every slot is known.
    mtd resolveResets()
        where ends any Module.resets
        where ends any Module.variableEnds
    {
        let count = cast(u32, .mod.template.count)
        var marks: Array!{bool}
        marks.resize(count)
        for range in .variableSlots
        {
            for i in range.count
            {
                marks[range.first + i] = true
            }
        }

        .mod.variableEnds.resize(count)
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
                .mod.variableEnds[slot] = end
            }

            start = end + 1
        }

        for range in .sharedSlots
        {
            for i in range.count
            {
                marks[range.first + i] = true
            }
        }

        let resets = ref .mod.resets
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
    #[Swag.Safety(.All, false)]
    mtd resetMemory(mod: *const Module, lane: *Lane)
        where ends lane.mem
    {
        // The machine belongs to its module, so a lane of the right size already ran it.
        let count = mod.template.count
        if lane.mem.count != count
        {
            lane.mem.resize(count)
            Memory.copy(lane.mem.storage(), mod.template.storage(), count * 4)
            return
        }

        let mem  = lane.mem.storage()
        let from = mod.template.storage()
        for range in mod.resets
        {
            Memory.copy(mem + range.first, from + range.first, cast(u64, range.count) * 4)
        }
    }
}
