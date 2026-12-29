#global internal
#global namespace X64

using Core

// Reads the memory around an index that was just moved from the new index.
//
// ```text
// old = at; at = old + 1; c = text[old]     // c = text[at - 1]
// ```
//
// The old index then ends where the new one starts, and both can have the same register. The displacement of an address
// costs nothing.
struct IndexStepper
{
    private
    {
        target: maybe *Body
        steps:  Array!{IndexStep}
        stepOf: Array!{u32}     // Step of each old index, plus one
    }
}

// Tells that `old` is always `next` less `count` once instruction `at` ran.
private struct IndexStep
{
    old, next: u32
    count:     s64
    block:     u32
    at:        u32
    uses:      u32     // Places that can read the new index instead
}

private const MaxStep     = 4096_s64
private const MaxDistance = 32_u32     // Between a copy of the old index and the sum

impl IndexStepper
{
    // Changes the addresses of `body`, whose operations are final.
    mtd run(body: *Body)
        where .target keeps body
        where ends .stepOf
        where ends .steps
        where ends body.addresses
    {
        .target = body
        .steps.clear()
        for i in cast(u32, body.blocks.count)
        {
            let block = body.blocks[i]
            for at in block.first until block.end where .isStep(ref body.insts[at])
            {
                .addSteps(i, at)
            }
        }

        if .steps.isEmpty()
        {
            return
        }

        .stepOf.clear()
        .stepOf.resize(body.values.count)
        for step, i in .steps where step.old != NoValue
        {
            .stepOf[step.old] = cast(u32, i) + 1
        }

        // An old index goes away when every read after the sum can change.
        .visitAll(false)
        for ref step in .steps where step.old != NoValue
        {
            if step.uses + .usesBefore(step) != body.values[step.old].uses
            {
                .stepOf[step.old] = 0
            }
        }

        .visitAll(true)
        for ref step in .steps
        {
            .changeBlock(body.insts[step.at], step.at + 1, body.blocks[step.block].end)
        }
    }
}

private impl IndexStepper
{
    #[Swag.Inline]
    mtd const body()->*Body => unwrap .target

    // Tells whether `inst` adds a small constant to an integer that can index memory.
    func isStep(inst: *const Inst)->bool
    {
        return inst.op == .Add and
               inst.type == .I64 and
               inst.form == .None and
               inst.flags == .ImmB and
               inst.dst != NoValue and
               inst.dst != inst.a and
               inst.imm != 0 and
               Math.abs(cast #bit(s64, inst.imm)) <= MaxStep
    }

    // Records the sum at `at`, and what the block copied its operand to.
    mtd addSteps(block, at: u32)
    {
        let body  = .body()
        let inst  = body.insts[at]
        let first = body.blocks[block].first
        var step  = IndexStep{old: NoValue, next: inst.dst, count: cast #bit(s64, inst.imm), block: block, at: at}
        if body.values[inst.dst].defs == 1
        {
            var i = at
            for _ in MaxDistance where i > first
            {
                i -= 1
                let def = ref body.insts[i]
                if def.dst == inst.a and def.dst != NoValue
                {
                    // Every read of a value with one definition comes after it.
                    step.old = body.values[inst.a].defs == 1 ? inst.a : NoValue
                    break
                }

                if def.op == .Copy and def.a == inst.a and body.values[def.dst].defs == 1
                {
                    step.old = def.dst
                    break
                }
            }
        }

        .steps.add(step)
    }

    // Counts the reads of an old index until its sum, in the same block.
    mtd usesBefore(step: *const IndexStep)->u32
    {
        var count = 0_u32
        for i in .body().blocks[step.block].first until step.at + 1
        {
            count += .readsOf(ref .body().insts[i], step.old)
        }

        return count
    }

    // Counts how many times `inst` reads `value`.
    mtd readsOf(inst: *const Inst, value: u32)->u32
    {
        var uses:  UseList
        var count: u32
        .body().collectUses(inst, ref uses)
        for i in uses.count where uses.items[i] == value
        {
            count += 1
        }

        return count
    }

    // Visits the reads of the old indices in the whole function, to count or to change the ones that can be.
    mtd visitAll(isChange: bool)
    {
        let body = .body()
        for ref block, k in body.blocks
        {
            for i in block.first until block.end
            {
                let inst = ref body.insts[i]
                for place in .placesOf(inst) where .canMove(place)
                {
                    let address = body.addresses[deref unwrap place]
                    for value, side in [address.base, address.index]
                    {
                        let step = .stepAt(value, cast(u32, k), i)
                        if step and isChange
                        {
                            .change(place, side == 1, step)
                        }
                        else if step
                        {
                            step.uses += 1
                        }
                    }
                }

                // Another sum starts from the new index as well.
                if isStep(inst)
                {
                    let step = .stepAt(inst.a, cast(u32, k), i)
                    let sum  = step ? cast #bit(s64, inst.imm) - step.count : 0
                    if step and sum != 0 and isChange
                    {
                        body.values[inst.a].uses    -= 1
                        body.values[step.next].uses += 1
                        inst.a                      = step.next
                        inst.imm                    = cast #bit(u64, sum)
                    }
                    else if step and sum != 0
                    {
                        step.uses += 1
                    }
                }
            }
        }
    }

    // Returns the step whose new index instruction `at` of `block` can read in place of `value`.
    mtd stepAt(value, block, at: u32)->maybe *IndexStep
    {
        if value == NoValue or not .stepOf[value]
        {
            return null
        }

        let step = ref .steps[.stepOf[value] - 1]
        return step.block != block or at > step.at ? step : null
    }

    // Returns where `inst` names the addresses that it uses when it runs.
    mtd placesOf(inst: *Inst)->[2] maybe *u32
    {
        if inst.flags & .Fused
        {
            return [null, null]
        }

        switch inst.op
        {
        case .Load, .Store, .MemZero: return [ref inst.c, null]
        case .MemCopy, .MemEqual:     return usesTwoAddresses(inst) ? [ref inst.a, ref inst.c] : [null, null]
        case .Nop, .Call, .CallHost:  return [null, null]
        default:                      return [inst.flags & (.MemA | .MemB) ? ref inst.c : null, null]
        }
    }

    // Tells whether the address at `place` can have another displacement. The one of a variable tells which one it is.
    mtd canMove(place: maybe *u32)->bool
    {
        const MaxDisp = 1_s64 << 30
        if place == null
        {
            return false
        }

        let address = ref .body().addresses[deref place]
        return address.kind == .Value and Math.abs(address.disp) < MaxDisp
    }

    // Makes the address at `place` start from the new index.
    mtd change(place: *u32, isIndex: bool, step: *const IndexStep)
    {
        let body    = .body()
        var address = body.addresses[deref place]
        address.disp -= isIndex ? step.count << address.scale : step.count
        if isIndex
        {
            address.index = step.next
        }
        else
        {
            address.base = step.next
        }

        body.values[step.old].uses  -= 1
        body.values[step.next].uses += 1
        deref place = body.addAddress(address)
    }

    // Changes the addresses that read the operand of `sum` after it, when no other instruction does before `end`.
    mtd changeBlock(sum: Inst, first, end: u32)
    {
        let body = .body()
        if not isStep(ref sum)
        {
            return
        }

        var last, reads: u32
        for i in first until end
        {
            let inst  = ref body.insts[i]
            let count = .readsOf(inst, sum.a)
            var found = 0_u32
            for place in .placesOf(inst) where count and .canMove(place)
            {
                let address = ref body.addresses[deref unwrap place]
                found += address.base == sum.a ? 1 : 0
                found += address.index == sum.a ? 1 : 0
            }

            if found != count
            {
                return
            }

            last  = count ? i + 1 : last
            reads += .readsOf(inst, sum.dst)
            if inst.dst != NoValue and (inst.dst == sum.a or inst.dst == sum.dst)
            {
                break
            }
        }

        // The new index must already be in use there.
        for i in first until last
        {
            reads -= .readsOf(ref body.insts[i], sum.dst)
        }

        if not last or (not reads and body.values[sum.dst].defs == 1 and .isLocal(sum.dst, first, end))
        {
            return
        }

        let step = IndexStep{old: sum.a, next: sum.dst, count: cast #bit(s64, sum.imm)}
        for i in first until last
        {
            for place in .placesOf(ref body.insts[i]) where .canMove(place)
            {
                let address = body.addresses[deref unwrap place]
                if address.base == sum.a
                {
                    .change(place, false, ref step)
                }

                if address.index == sum.a
                {
                    .change(place, true, ref step)
                }
            }
        }
    }

    // Tells whether all the reads of `value` are from `first` to `end`.
    mtd isLocal(value, first, end: u32)->bool
    {
        var count = 0_u32
        for i in first until end
        {
            count += .readsOf(ref .body().insts[i], value)
        }

        return count == .body().values[value].uses
    }
}
