#global internal
#global namespace X64

using Core

// Finds the counter of a loop, and up to what it goes.
//
// The loop can count apart from it, or read the next element after it: the counter is first written back in its
// usual place.
private impl Vectorizer
{
    // Makes the counter of a loop grow in place when the loop computes its next value apart:
    // `t = i + 1; ...; i = t; if t < n` becomes `...; i = i + 1; if i < n`.
    //
    // That comes from a loop that also reads the next element. The scalar loop saves a register too. The test can read
    // a number that is a constant away from it, as in `if t + 4 < n`.
    mtd restoreCounter(block: u32)
    {
        let info    = .body().blocks[block]
        let compare = ref .body().insts[.body().insts[info.end - 1].c]
        if compare.flags & (.MemA | .MemB)
        {
            return
        }

        for operand in [compare.a, (compare.flags & .ImmB) ? NoValue : compare.b] where operand != NoValue
        {
            // Only the copy and the comparison may read the next value.
            let shift = .shiftOf(operand, info.first, info.end)
            let next  = shift == NoValue ? operand : .body().insts[shift].a
            let value = .body().values[next]
            if value.defs != 1 or value.uses != 2
            {
                continue
            }

            var sum:   maybe *Inst
            var copy:  maybe *Inst
            var place: u32
            var isBad: bool
            for i in info.first until info.end
            {
                let inst = ref .body().insts[i]
                if inst.op == .Nop or inst.dst == NoValue
                {
                    continue
                }

                if inst.dst == next
                {
                    sum   = inst
                    isBad = inst.op != .Add or
                            not (inst.flags & .ImmB) or
                            (inst.flags & (.MemA | .Fused)) or
                            inst.a == next
                    if isBad
                    {
                        break
                    }
                }
                else if sum and inst.dst == sum.a
                {
                    isBad = copy != null or inst.op != .Copy or inst.a != next or inst.type != sum.type
                    copy  = inst
                    place = i
                    if isBad
                    {
                        break
                    }
                }
            }

            if isBad or not sum or not copy or compare.a == compare.b
            {
                continue
            }

            // Before the copy, the counter is one step behind.
            if shift != NoValue and (shift < place or .body().insts[shift].type != sum.type)
            {
                continue
            }

            // The counter loses no use: the comparison takes the one of the sum.
            let counter = sum.a
            copy.op    = .Add
            copy.a     = counter
            copy.imm   = sum.imm
            copy.flags = sum.flags
            sum.op     = .Nop
            sum.dst    = NoValue
            if shift != NoValue
            {
                .body().insts[shift].a = counter
            }
            else if compare.a == operand
            {
                compare.a = counter
            }
            else
            {
                compare.b = counter
            }

            .body().values[counter].uses += 1
            .body().values[next].uses    = 0
            .body().values[next].defs    = 0
            return
        }
    }

    // Returns the position of the instruction that adds a constant to another value to give `value`, which only one other
    // reads, or `NoValue`.
    mtd const shiftOf(value, first, end: u32)->u32
    {
        if .body().values[value].defs != 1 or .body().values[value].uses != 1
        {
            return NoValue
        }

        for i in first until end
        {
            let inst = ref .body().insts[i]
            if inst.op != .Nop and inst.dst == value
            {
                let isSum = inst.op == .Add and
                            (inst.flags & (.ImmB | .MemA | .Fused)) == .ImmB and
                            inst.a != value
                return isSum ? i : NoValue
            }
        }

        return NoValue
    }

    // Makes the counter of a loop grow just before the test, when only addresses read it in between:
    // `i = i + 1; x = a[i]; if i < n` becomes `x = a[i + 1]; i = i + 1; if i < n`.
    //
    // That comes from a loop that also reads the next element. Each access is then at a known place of the iteration.
    mtd delayCounter(block: u32)
    {
        let info    = .body().blocks[block]
        let test    = .body().insts[info.end - 1].c
        let compare = ref .body().insts[test]
        if compare.flags & (.MemA | .MemB)
        {
            return
        }

        for at in info.first until test
        {
            let sum = .body().insts[at]
            if sum.op != .Add or
               sum.type != .I64 or
               sum.dst != sum.a or
               (sum.flags & (.ImmB | .MemA | .Fused)) != .ImmB or
               (sum.dst != compare.a and ((compare.flags & .ImmB) or sum.dst != compare.b))
            {
                continue
            }

            let step = cast #bit(s64, sum.imm)
            var isKept: bool
            for i in at + 1 until test
            {
                isKept = isKept or not .canReadBefore(ref .body().insts[i], at, sum.dst, step)
            }

            if isKept
            {
                return
            }

            for i in at until test - 1
            {
                let inst = ref .body().insts[i]
                deref inst = .body().insts[i + 1]
                if .hasAddress(inst)
                {
                    inst.c = .body().addAddress(.addressBefore(inst.c, sum.dst, step))
                }
                else if inst.op == .Select and (inst.flags & .Fused)
                {
                    // The comparison moved too.
                    inst.c -= 1
                }
            }

            .body().insts[test - 1] = sum
            return
        }
    }

    // Returns whether operand `c` of `inst` is an address.
    mtd const hasAddress(inst: *const Inst)->bool
    {
        return inst.op == .Load or
               inst.op == .Store or
               inst.op == .SlotAddress or
               (inst.op != .Nop and inst.op != .MemCopy and (inst.flags & (.MemA | .MemB)))
    }

    // Returns address `index` as it is written before `counter` grows by `step`.
    mtd const addressBefore(index, counter: u32, step: s64)->Address
    {
        var address = .body().addresses[index]
        if address.kind == .Value and address.base == counter
        {
            address.disp += step
        }

        if address.index == counter
        {
            address.disp += step << address.scale
        }

        return address
    }

    // Returns whether `inst` can come before the instruction at `at`, which makes `counter` grow by `step`.
    mtd const canReadBefore(inst: *const Inst, at, counter: u32, step: s64)->bool
    {
        if inst.op == .Nop and not (inst.flags & .Vector)
        {
            return true
        }

        // The uses below leave out what a call or a vector reads.
        if inst.dst == counter or inst.op == .MemCopy or inst.op == .Nop or isCall(inst.op)
        {
            return false
        }

        // The comparison is an instruction too.
        if inst.op == .Select and (inst.flags & .Fused)
        {
            return inst.a != counter and inst.b != counter and inst.c > at
        }

        var uses: UseList
        .body().collectUses(inst, ref uses)
        var count = 0_u32
        for i in uses.count
        {
            count += uses.items[i] == counter ? 1 : 0
        }

        if not .hasAddress(inst)
        {
            return count == 0
        }

        // Only the address can change.
        let address = .addressBefore(inst.c, counter, step)
        let known   = (address.kind == .Value and address.base == counter ? 1_u32 : 0) + (address.index == counter ? 1 : 0)
        return count == known and fits32(address.disp)
    }

    // Returns whether `copy`, at `at`, gives an induction value its next value, computed before with
    // `step`: `t = i + 1; ...; i = t`.
    mtd isNext(copy: *const Inst, at: u32, step: *u64)->bool
    {
        if not .isFlat or .body().values[copy.a].defs != 1 or not .facts[copy.a].defs
        {
            return false
        }

        for i in .first until at
        {
            let sum = ref .body().insts[i]
            if sum.op == .Add and sum.dst == copy.a
            {
                deref step   = sum.imm
                .next        = copy.a
                .nextCounter = copy.dst
                return (sum.flags & .ImmB) and not (sum.flags & .MemA) and sum.a == copy.dst
            }
        }

        return false
    }

    // Finds what the loop counts, and up to what.
    mtd findCount()->bool
    {
        let last    = ref .body().insts[.end - 1]
        let compare = ref .body().insts[last.c]
        if compare.flags & (.MemA | .MemB)
        {
            return false
        }

        let hasImm    = (compare.flags & .ImmB) == .ImmB
        let isSwapped = (compare.flags & .Swapped) == .Swapped
        let isSecond  = not hasImm and .counterOf(compare.b, last.c) != NoValue
        .counter  = .counterOf(isSecond ? compare.b : compare.a, last.c)
        .limit    = hasImm ? NoValue : isSecond ? compare.a : compare.b
        .limitImm = compare.imm
        .type     = compare.type
        if .counter == NoValue or (.limit != NoValue and .facts[.limit].defs)
        {
            return false
        }

        // Read the condition as what holds when the loop goes on. A counter that goes down is the greater one.
        .isDown = .facts[.counter].step < 0
        let isFirst    = (isSecond == isSwapped) != .isDown
        let isPositive = (last.a == .block) != ((last.flags & .Invert) == .Invert)
        .isRanged = true
        switch compare.op
        {
        case .LtS, .LtU:
            .isSigned    = compare.op == .LtS
            .isInclusive = not isFirst
            if isFirst != isPositive
            {
                return false
            }

        case .LeS, .LeU:
            .isSigned    = compare.op == .LeS
            .isInclusive = isFirst
            if isFirst != isPositive
            {
                return false
            }

        case .Eq, .Ne:
            .isSigned    = false
            .isRanged    = false
            .isInclusive = false
            if (compare.op == .Ne) != isPositive
            {
                return false
            }

        default:
            return false
        }

        // Past the greatest integer, or the least one, the counter would start again. The vector loop tests a limit that
        // goes down, which is seldom a constant.
        if .isInclusive and not .isDown
        {
            let greatest = zeroExtend(.type, Swag.U64.Max) >> (.isSigned ? 1_u32 : 0)
            return .limit == NoValue and zeroExtend(.type, .limitImm) != greatest
        }

        return true
    }

    // Returns the counter that `value` is at position `at`, or `NoValue`. It can be a constant away from it.
    mtd counterOf(value, at: u32)->u32
    {
        let counter = value == .next and .next != NoValue ? .nextCounter : value
        if .isCounter(counter, at)
        {
            return counter
        }

        let index = .facts[value].defs == 1 ? .shiftOf(value, .first, at) : NoValue
        if index == NoValue
        {
            return NoValue
        }

        let sum    = ref .body().insts[index]
        let isNext = sum.a == .next and .next != NoValue
        let base   = isNext ? .nextCounter : sum.a
        if not .isCounter(base, at) or .body().values[base].type != sum.type
        {
            return NoValue
        }

        // Before the counter grows, it is one step behind what the test should read.
        .shifted = value
        .shift   = isNext or .facts[base].grows <= index ? sum.imm : sum.imm - #wrap cast #bit(u64, .facts[base].step)
        return base
    }

    // Returns whether `value` grows by one, or goes down by one, before position `at`.
    mtd isCounter(value, at: u32)->bool
    {
        let fact = ref .facts[value]
        return fact.grows and (fact.step == 1 or fact.step == -1) and fact.grows <= at
    }
}
