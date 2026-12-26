#global internal
#global namespace Semantic

using Core

// Variables that only receive constants, as a flag that says whether a value left the function. A branch on one goes to one side only when a
// single value can come there: `return result` after `isDone = true` does not run the block of `defer` that closes `result`.

// Holds the flags of one function.
struct MemoryFlags
{
    private
    {
        numberOf: Array!{u32}     // By value: the number of the flag, or `NoValue`
        falses:   Array!{u64}     // By block: the flags that can be false at its start
        trues:    Array!{u64}
        waiting:  Array!{u32}
        dead:     Array!{u8}     // By block: the side of its branch that is never taken, from 1, or zero
    }
}

impl MemoryFlags
{
    // Returns the side of the branch at the end of a block that is never taken: 1, 2, or zero.
    mtd const deadSide(block: u64)->u8 => block < .dead.count ? .dead[block] : 0_u8

    // Finds the flags of a function and the branches that they decide. Returns the work done.
    mtd read(code: *const IrFunction, writes: *const Array!{u32})->u64
    {
        const MaxFlags = 64_u32
        .dead.clear()
        var count: u32
        for ref block in code.blocks where block.count != 0
        {
            let last = ref code.code[block.first + block.count - 1]
            if last.op == .Branch and writes[last.dst] > 1
            {
                count = 1
                break
            }
        }

        if count == 0
        {
            return code.blocks.count
        }

        // A value with one write only, by a constant, is the constant itself.
        const IsConst = 0x80000000_u32
        count = 0
        reset(ref .numberOf, code.values.count, NoValue)
        for ref inst in code.code where inst.op == .Const and writes[inst.dst] == 1
        {
            .numberOf[inst.dst] = IsConst | (inst.imm != 0 ? 1_u32 : 0)
        }

        for ref block in code.blocks where block.count != 0
        {
            let last = ref code.code[block.first + block.count - 1]
            if last.op == .Branch and
               writes[last.dst] > 1 and
               .numberOf[last.dst] == NoValue and
               count < MaxFlags
            {
                .numberOf[last.dst] = count
                count += 1
            }
        }

        // Another write makes it any value.
        var others: u64
        for ref inst in code.code where inst.op != .Branch and inst.dst < .numberOf.count and .numberOf[inst.dst] < MaxFlags
        {
            if inst.op != .Copy or
               inst.a >= .numberOf.count or
               .numberOf[inst.a] == NoValue or
               .numberOf[inst.a] < MaxFlags
            {
                others |= 1_u64 << .numberOf[inst.dst]
            }
        }

        reset(ref .falses, code.blocks.count, 0_u64)
        reset(ref .trues, code.blocks.count, 0_u64)
        reset(ref .dead, code.blocks.count, 0_u8)
        .falses[0] = Swag.U64.Max
        .trues[0]  = Swag.U64.Max
        .waiting.clear()
        .waiting.add(0)
        var steps = code.code.count
        while not .waiting.isEmpty()
        {
            let b     = .waiting.popBack()
            let block = ref code.blocks[b]
            var low   = .falses[b] | others
            var high  = .trues[b] | others
            steps += block.count + 1
            if block.count == 0
            {
                continue
            }

            for i in block.first until block.first + block.count
            {
                let inst = ref code.code[i]
                if inst.op != .Copy or
                   .numberOf[inst.dst] >= MaxFlags or
                   others >> .numberOf[inst.dst] & 1 != 0
                {
                    continue
                }

                let bit  = 1_u64 << .numberOf[inst.dst]
                let isOn = .numberOf[inst.a] & 1 != 0
                low  = isOn ? low & ~bit : low | bit
                high = isOn ? high | bit : high & ~bit
            }

            let last = ref code.code[block.first + block.count - 1]
            let flag = last.op == .Branch and last.a != last.b and .numberOf[last.dst] < MaxFlags ? 1_u64 << .numberOf[last.dst] : 0_u64
            let next = successorsOf(last)
            .dead[b] = flag == 0 ? 0_u8 : high & flag == 0 ? 1 : low & flag == 0 ? 2 : 0
            if next.first != NoValue and .dead[b] != 1
            {
                .reach(next.first, low & ~flag, high)
            }

            if next.second != NoValue and .dead[b] != 2
            {
                .reach(next.second, low, high & ~flag)
            }
        }

        return steps
    }

    private mtd reach(block: u32, low, high: u64)
    {
        // The first way in is told by the flags, which each have a value.
        if (low & ~.falses[block]) | (high & ~.trues[block])
        {
            .falses[block] |= low
            .trues[block]  |= high
            .waiting.add(block)
        }
    }
}
