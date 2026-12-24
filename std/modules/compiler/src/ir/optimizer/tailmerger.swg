#global public

using Core

// Makes the blocks of a function that end in the same way share their last instructions.
//
// A function that can leave early releases the same variables in each place, and the last releases of one place are
// all the ones of an earlier one.
//
// A shared instruction has only one source line: call it after the optimizer, and not when any instruction can fault or
// when a debugger shows them all. At most `workers` threads take part, or one per processor when it is zero, and the result does
// not depend on their number.
func mergeTails(module: *IrModule, workers = 0_u32)
{
    const GroupSize = 64_u64
    let groups = (module.functions.count + GroupSize - 1) / GroupSize
    Driver.forEachIndex(groups, workers, func|module|(group: u64)
    {
        var merger:   TailMerger
        var deadCode: DeadCodeEliminator
        var cfg:      CfgSimplifier
        for i in group * GroupSize until Math.min((group + 1) * GroupSize, module.functions.count)
        {
            let function = ref module.functions[i]
            if merger.run(function)
            {
                discard cfg.run(function)
                deadCode.compact(function)
            }
        }
    })
}

// Holds some instructions of a block: its first ones, or a tail that other blocks share.
private struct CodePart
{
    first: u32
    count: u32
    jump:  u32     // Part that comes next, or `NoValue` when the last instruction tells it
    next:  u32     // Part written just after this one, or `NoValue`
    block: u32     // Block that the instructions come from
    chain: u32     // Next part whose end has the same place in `heads`
}

private struct ValuePair
{
    left:  u32
    right: u32
}

private struct Tail
{
    count: u32     // Number of instructions
    cost:  u32     // About how many bytes of machine code they take
}

private const HeadCount  = 256_u32
private const SharedHome = NoValue - 1

private struct TailMerger
{
    parts:     Array!{CodePart}     // One for each block, then the tails
    homes:     Array!{u32}          // The block that names each value, `SharedHome` for several ones
    inside:    Array!{u32}          // Start of the last loop that each block is in, or `NoValue`
    lefts:     Array!{u32}          // For each value read in a tail before its definition is seen, the one of the other
    rights:    Array!{u32}          // tail, in both directions
    open:      Array!{ValuePair}
    heads:     [HeadCount] u32
    isChanged: bool
    code:      Array!{IrInst}
    blocks:    Array!{IrBlock}
    indices:   Array!{u32}     // Block that each part becomes
}

private impl TailMerger
{
    // Returns whether it changed the function, whose blocks must follow each other.
    mtd run(function: *IrFunction)->bool
    {
        const MinBlocks = 3
        if function.blocks.count < MinBlocks
        {
            return false
        }

        let count = cast(u32, function.blocks.count)
        .findHomes(function)
        .findLoops(function)
        reset(ref .lefts, function.values.count, NoValue)
        reset(ref .rights, function.values.count, NoValue)
        for ref it in .heads
        {
            deref it = NoValue
        }

        .parts.clear()
        .isChanged = false
        for ref block, i in function.blocks
        {
            .parts.add({block.first, block.count, NoValue, NoValue, cast(u32, i), NoValue})
        }

        // A block only leads to later ones, except in a loop: these have their final place when it is looked at.
        for i in reversed(count)
        {
            let last = ref function.code[.parts[i].first + .parts[i].count - 1]
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .wayOf(i, last.a)
            }

            if last.op == .Branch
            {
                last.b = .wayOf(i, last.b)
            }

            .mergePart(function, i)
        }

        if .isChanged
        {
            .rebuild(function, count)
        }

        return .isChanged
    }

    // Finds the only block that names each value.
    mtd findHomes(function: *IrFunction)
    {
        reset(ref .homes, function.values.count, NoValue)
        for i in function.paramCount
        {
            .homes[i] = SharedHome
        }

        for block, i in function.blocks
        {
            let index = cast(u32, i)
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                visitReads(function, inst)
                {
                    .homes[deref operand] = .homes[deref operand] == NoValue or .homes[deref operand] == index ? index : SharedHome
                }

                if writesValue(inst)
                {
                    .homes[inst.dst] = .homes[inst.dst] == NoValue or .homes[inst.dst] == index ? index : SharedHome
                }
            }
        }
    }

    // Finds the start of the last loop around each block. A loop is all the blocks between a jump back and its target.
    mtd findLoops(function: *IrFunction)
    {
        reset(ref .inside, function.blocks.count, NoValue)
        for i in cast(u32, function.blocks.count)
        {
            let last = function.terminatorOf(i)
            if last.op != .Jump and last.op != .Branch
            {
                continue
            }

            for target in [last.a, last.op == .Branch ? last.b : last.a] where target <= i
            {
                for k in target to i where .inside[k] == NoValue or .inside[k] < target
                {
                    .inside[k] = target
                }
            }
        }
    }

    // Returns where a jump of block `from` to block `target` leads, once the later blocks are merged.
    mtd const wayOf(from, target: u32)->u32
    {
        var result = target
        while result > from and .parts[result].count == 0
        {
            result = .parts[result].jump
        }

        return result
    }

    // Makes the end of a part the one of a later block, as long as there is one.
    mtd mergePart(function: *IrFunction, index: u32)
    {
        const MinCost  = 12_u32
        const MaxLooks = 64_u32

        // What comes next is known without the instruction that jumps there.
        let whole = ref .parts[index]
        let last  = ref function.code[whole.first + whole.count - 1]
        if last.op == .Jump
        {
            whole.jump  = last.a
            whole.count -= 1
        }

        for
        {
            // An empty part only jumps.
            let part = .parts[index]
            if part.count == 0
            {
                return
            }

            let head  = .headOf(function, ref part)
            var best  = Tail{0, 0}
            var found = NoValue
            var look  = .heads[head]
            for MaxLooks where look != NoValue
            {
                let other = .parts[look]
                let loop  = .inside[other.block]
                if other.jump == part.jump and
                   other.block != part.block and
                   (loop == NoValue or loop <= part.block)
                {
                    // A block that goes away as a whole needs no jump, and one that is the same makes no other one.
                    var tail   = .compare(function, ref part, ref other)
                    let isGone = tail.count == part.count
                    let isSame = tail.count == other.count
                    tail.cost += isGone ? isSame ? MinCost : MinCost / 2 : 0
                    if tail.cost >= MinCost and tail.cost > best.cost
                    {
                        best  = tail
                        found = look
                    }
                }

                look = other.chain
            }

            if found == NoValue
            {
                .parts[index].chain = .heads[head]
                .heads[head]        = index
                return
            }

            // The tail becomes a part of its own.
            let size = best.count
            if size != .parts[found].count
            {
                found = .cut(function, found, size, head)
            }

            .isChanged          = true
            .parts[index].count -= size
            .parts[index].jump  = found
        }
    }

    // Cuts the last `size` instructions of a part, and returns the part that they become.
    mtd cut(function: *IrFunction, index, size, head: u32)->u32
    {
        let added = cast(u32, .parts.count)
        var part  = .parts[index]
        part.first += part.count - size
        part.count = size
        .parts.add(part)

        // It takes the place of the whole one among the parts with the same end.
        var link = ref .heads[head]
        while deref link != index
        {
            link = ref .parts[deref link].chain
        }

        deref link = added
        let rest = ref .parts[index]
        rest.count -= size
        rest.jump  = added
        rest.next  = added
        let other = .headOf(function, rest)
        rest.chain    = .heads[other]
        .heads[other] = index
        return added
    }

    // Returns the place in `heads` of the parts that can end like `part`.
    mtd headOf(function: *const IrFunction, part: *const CodePart)->u32
    {
        func mix(hash, value: u64)->u64 => (hash ^ value) * #wrap 0x9E37_79B9_7F4A_7C15

        var hash = mix(17, part.jump)
        var end  = part.first + part.count
        if part.jump == NoValue
        {
            end -= 1
            let last = ref function.code[end]
            hash = mix(hash, cast(u64, last.op))
            if last.op == .Branch
            {
                hash = mix(mix(hash, last.a), last.b)
            }
        }

        if end > part.first
        {
            let inst = ref function.code[end - 1]
            hash = mix(mix(hash, cast(u64, inst.op)), cast(u64, inst.type))
            if inst.op == .Call
            {
                hash = mix(hash, inst.a)
            }
        }

        return cast(u32, hash >> 56) % HeadCount
    }

    // Finds the longest end that two parts of the same function can share.
    mtd compare(function: *IrFunction, left, right: *const CodePart)->Tail
    {
        var result: Tail
        var cost = 0_u32

        // The vector loops know the code between their blocks, except when it calls or returns.
        let isLast  = left.jump == NoValue and function.code[left.first + left.count - 1].op == .Return
        var isApart = isLast or .inside[left.block] == NoValue
        for i in 1 to Math.min(left.count, right.count)
        {
            let x = ref function.code[left.first + left.count - i]
            let y = ref function.code[right.first + right.count - i]
            if not .isSame(function, x, y, left.block, right.block)
            {
                break
            }

            cost    += costOf(x)
            isApart = isApart or isCall(x.op)
            if .open.isEmpty() and isApart
            {
                result = {i, cost}
            }
        }

        for pair in .open
        {
            .lefts[pair.left]   = NoValue
            .rights[pair.right] = NoValue
        }

        .open.clear()
        return result
    }

    // Tells whether two instructions do the same thing, knowing what comes after them.
    mtd isSame(function: *IrFunction, x, y: *IrInst, left, right: u32)->bool
    {
        let traits = traitsOf(x)
        if x.op != y.op or x.type != y.type or x.detail != y.detail or writesValue(x) != writesValue(y)
        {
            return false
        }

        // An instruction that can stop the program tells where.
        if canStop(x.op) and x.position != y.position
        {
            return false
        }

        // What does not name a value is the same.
        if traits & .ReadsA == .Zero and x.a != y.a or traits & (.ReadsB | .ReadsList) == .Zero and x.b != y.b or traits & .ReadsImm == .Zero and x.imm != y.imm or traits & (.Writes | .ReadsDst) == .Zero and x.dst != y.dst
        {
            return false
        }

        if writesValue(x) and not .define(function, x.dst, y.dst, left, right)
        {
            return false
        }

        if traits & .ReadsA != .Zero and not .read(function, x.a, y.a, left, right) or traits & .ReadsB != .Zero and not .read(function, x.b, y.b, left, right) or traits & .ReadsImm != .Zero and not .read(function, cast #wrap(u32, x.imm), cast #wrap(u32, y.imm), left, right) or traits & .ReadsDst != .Zero and not .read(function, x.dst, y.dst, left, right)
        {
            return false
        }

        if traits & .ReadsList != .Zero
        {
            for i in x.imm where not .read(function, function.arguments[x.b + i], function.arguments[y.b + i], left, right)
            {
                return false
            }
        }

        return true
    }

    // Meets the instructions that give the values `x` and `y` to what comes after them.
    mtd define(function: *const IrFunction, x, y, left, right: u32)->bool
    {
        if x == y
        {
            return true
        }

        if not .canPair(function, x, y, left, right)
        {
            return false
        }

        if .lefts[x] != NoValue
        {
            for ref pair, i in .open where pair.left == x
            {
                discard .open.removeAt(i)
                break
            }

            .lefts[x]  = NoValue
            .rights[y] = NoValue
        }

        return true
    }

    mtd read(function: *const IrFunction, x, y, left, right: u32)->bool
    {
        if x == y
        {
            return true
        }

        if not .canPair(function, x, y, left, right)
        {
            return false
        }

        if .lefts[x] == NoValue
        {
            .lefts[x]  = y
            .rights[y] = x
            .open.add({x, y})
        }

        return true
    }

    // Tells whether `y` can take the place of `x`, which only the block `left` names.
    mtd const canPair(function: *const IrFunction, x, y, left, right: u32)->bool
    {
        return .homes[x] == left and
               .homes[y] == right and
               function.values[x] == function.values[y] and
               (.lefts[x] == y or .lefts[x] == NoValue and .rights[y] == NoValue)
    }

    mtd rebuild(function: *IrFunction, count: u32)
    {
        reset(ref .indices, .parts.count, NoValue)
        var index = 0_u32
        for i in count
        {
            var part = i
            while part != NoValue
            {
                .indices[part] = index
                index += 1
                part  = .parts[part].next
            }
        }

        .code.clear()
        .blocks.clear()
        for i in count
        {
            var at = i
            while at != NoValue
            {
                let part  = .parts[at]
                let first = cast(u32, .code.count)
                for k in part.first until part.first + part.count
                {
                    .code.add(function.code[k])
                }

                if part.jump != NoValue
                {
                    .code.add({op: .Jump, dst: NoValue, a: .indices[part.jump], b: NoValue})
                }
                else
                {
                    let last = .code.backPtr()
                    if last.op == .Branch
                    {
                        last.a = .indices[last.a]
                        last.b = .indices[last.b]
                    }
                }

                .blocks.add({first, cast(u32, .code.count) - first})
                at = part.next
            }
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }
}

// Returns about how many bytes of machine code an instruction takes.
private func costOf(inst: *const IrInst)->u32
{
    switch inst.op
    {
    case .Nop, .Const, .SlotAddress, .GlobalAddress: return 0
    case .Call, .CallHost, .CallIndirect: return 5 + 4 * cast(u32, inst.imm)
    case .MemCopy, .MemZero: return 16
    case .Trap: return 2
    default:    return 4
    }
}
