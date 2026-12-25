#global internal

using Core

// Reads both fields between which a loop chooses, when the record that holds them is known to be there.
//
// ```text
// if key < nodes[at].key                          left  = nodes[at].left
//     at = nodes[at].left                         right = nodes[at].right
// else                                            at    = key < nodes[at].key ? left : right
//     at = nodes[at].right
// ```
//
// A search goes either way at random, and a jump that is not guessed costs more than one more read of a record that
// the loop reads anyway. This pass only moves the loads, and [[Compiler.IfConverter]] makes the choice.
//
// The record is an element of a global array, whose size is known, and the program already reads or writes another part
// of the same element.
struct LoadLifter
{
    private
    {
        places:      [..] const KeptPlace = []     // Where the values of the data are
        definitions: maybe *Definitions
        moves:       Array!{LiftedLoad}
        isMoved:     Array!{u32}     // One more than the new value that holds what each load reads, or zero
        code:        Array!{IrInst}
    }
}

// Holds a load that goes to the end of `block`.
private struct LiftedLoad
{
    block: u32
    inst:  IrInst
}

// Holds one side of a branch: what it reads, and where it goes.
private struct LiftedSide
{
    isShort: bool
    load:    u32 = NoValue
    target:  u32
}

// Tells that an address is `size * n` bytes after `start`, in an array that has room for whole elements only.
private struct ElementPlace
{
    isKnown: bool
    size:    u64     // Zero when `n` is
    start:   u64     // From the first element
    room:    u64     // Bytes of the array, and maybe one more
}

private const MaxMoves = 32_u64     // For one function

impl LoadLifter
{
    // Changes `function`, and tells whether it did. `graph` must know the loops.
    mtd run(function: *IrFunction, places: [..] const KeptPlace, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where .places keeps places
        where ends .code
        where ends .isMoved
        where ends .moves
        where ends function.values
        where function.code keeps me
        where .code keeps function
    {
        if places.count == 0 or graph.loops.isEmpty()
        {
            return false
        }

        .places      = places
        .definitions = graph.describeValues(function)
        .moves.clear()
        for block in graph.order where graph.loopOf[block] != NoValue and .moves.count < MaxMoves
        {
            .lift(function, graph, block)
        }

        if .moves.isEmpty()
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl LoadLifter
{
    // Moves the loads of the two sides of the branch of `block` before it, when they only choose a value.
    mtd lift(function: *IrFunction, graph: *const FlowGraph, block: u32)
    {
        let last = function.terminatorOf(block)
        if last.op != .Branch or last.a == last.b or not .isBalanced(function, last.dst)
        {
            return
        }

        let yes      = .sideOf(function, graph, block, last.a)
        let no       = .sideOf(function, graph, block, last.b)
        let isChoice = yes.isShort and no.isShort and yes.target == no.target or yes.isShort and yes.target == last.b or no.isShort and no.target == last.a
        if not isChoice
        {
            return
        }

        let isBoth = yes.isShort and no.isShort and yes.target == no.target
        let left   = isBoth or yes.target == last.b ? yes.load : NoValue
        let right  = isBoth or no.target == last.a ? no.load : NoValue
        if left == NoValue and right == NoValue or left != NoValue and not .isThere(function, left, block) or right != NoValue and not .isThere(function, right, block)
        {
            return
        }

        for at in [left, right] where at != NoValue
        {
            .isMoved.resize(function.code.count)
            var load = function.code[at]
            load.dst     = function.addValue(load.type)
            .isMoved[at] = load.dst + 1
            .moves.add(LiftedLoad{block, load})
        }
    }

    // Tells whether nothing shows which way the branch on `condition` goes most of the time: an equality is rare.
    mtd isBalanced(function: *IrFunction, condition: u32)->bool
    {
        let at = .definitions!.isVariable[condition] ? NoValue : .definitions.at[condition]
        return at != NoValue and function.code[at].op != .Eq and function.code[at].op != .Ne
    }

    // Describes `side`, which only comes after `block`. It is short when it only reads one place, and gives this value or
    // another one to one variable.
    mtd sideOf(function: *IrFunction, graph: *const FlowGraph, block, side: u32)->LiftedSide
    {
        const MaxSize = 5_u32

        let range = function.blocks[side]
        let last  = function.terminatorOf(side)
        var result: LiftedSide
        if side == block or
           last.op != .Jump or
           range.count > MaxSize or
           graph.predecessorsOf(side).count != 1 or
           graph.loopOf[side] != graph.loopOf[block]
        {
            return result
        }

        result.target = last.a
        var variable = NoValue
        for at in range.first until range.first + range.count - 1
        {
            let inst = ref function.code[at]
            switch inst.op
            {
            case .Nop:
                continue

            case .Load:
                if result.load != NoValue or not isInteger(inst.type)
                {
                    return result
                }

                result.load = at

            case .Copy, .Const:
                break

            default:
                return result
            }

            if .definitions!.isVariable[inst.dst]
            {
                if variable != NoValue
                {
                    return result
                }

                variable = inst.dst
            }
        }

        result.isShort = true
        return result
    }

    // Tells whether the element that the load at `at` reads is there at the end of `block`.
    mtd isThere(function: *IrFunction, at, block: u32)->bool
    {
        const MaxWriters = 4_u32

        let load  = function.code[at]
        let value = load.a
        if not .definitions!.isVariable[value]
        {
            let home = .definitions.at[value]
            let size = home == NoValue ? 0 : .placeOf(function, ref function.code[home]).size
            return size != 0 and
                   (.isUsed(function, home, .definitions.block[value], ref load, size) or
                    .isUsed(function, home, block, ref load, size))
        }

        if value < function.paramCount
        {
            return false
        }

        var writers: [MaxWriters] u32
        var blocks:  [MaxWriters] u32
        var count = 0_u32
        var size  = 0_u64
        for ref range, i in function.blocks
        {
            for home in range.first until range.first + range.count
            {
                let inst = ref function.code[home]
                if not writesValue(inst) or inst.dst != value
                {
                    continue
                }

                let place = .placeOf(function, inst)
                if count == MaxWriters or not place.isKnown
                {
                    return false
                }

                writers[count] = home
                blocks[count]  = cast(u32, i)
                count          += 1
                size           = Math.max(size, place.size)
            }
        }

        // Whichever of these instructions gives the address, such an access is after it or in the block of the branch.
        for i in count
        {
            if size == 0 or
               not .isUsed(function, writers[i], blocks[i], ref load, size) and
               not .isUsed(function, writers[i], block, ref load, size)
            {
                return false
            }
        }

        return count != 0
    }

    // Tells whether `block` reads or writes the element of `size` bytes that `load` reads, where the instruction at
    // `home` gives its address.
    mtd isUsed(function: *IrFunction, home, block: u32, load: *const IrInst, size: u64)->bool
    {
        // One byte more in the array belongs to nothing.
        let place = .placeOf(function, ref function.code[home])
        if not place.isKnown or place.size != 0 and place.size != size or place.room % size > 1
        {
            return false
        }

        let range   = function.blocks[block]
        let isAfter = home >= range.first and home < range.first + range.count
        for at in (isAfter ? home + 1 : range.first) until range.first + range.count
        {
            let inst = ref function.code[at]
            if (inst.op == .Load or inst.op == .Store) and
               inst.a == load.a and
               isSameElement(place.start, size, inst, load)
            {
                return true
            }

            if writesValue(inst) and inst.dst == load.a
            {
                return false
            }
        }

        return false
    }

    // Describes the address that `inst` gives: that of a global array, and the size of an element times something.
    mtd placeOf(function: *IrFunction, address: *const IrInst)->ElementPlace
    {
        const MaxSize = 1024_u64

        let from = address.op == .Copy ? .homeOf(address.a) : NoValue
        let inst = from == NoValue ? address : ref function.code[from]
        if inst.op == .GlobalAddress
        {
            return .placeAt(inst.imm)
        }

        if inst.op != .Add
        {
            return {}
        }

        for isSwapped in 2
        {
            let base = .homeOf(isSwapped ? inst.b : inst.a)
            let step = .homeOf(isSwapped ? inst.a : inst.b)
            if base == NoValue or step == NoValue or function.code[base].op != .GlobalAddress
            {
                continue
            }

            let product = ref function.code[step]
            let factor  = product.op == .Mul or product.op == .Shl ? .homeOf(product.b) : NoValue
            if factor == NoValue or function.code[factor].op != .Const
            {
                continue
            }

            let bits  = function.code[factor].imm
            var place = .placeAt(function.code[base].imm)
            place.size = product.op == .Mul ? bits : bits < 16 ? 1_u64 << cast(u32, bits) : 0
            return place.size > 1 and place.size <= MaxSize ? place : ElementPlace{}
        }

        return {}
    }

    // Returns the only instruction that writes `value`, or `NoValue`.
    mtd homeOf(value: u32)->u32 => .definitions!.isVariable[value] ? NoValue : .definitions.at[value]

    // Describes the address `offset` of the data.
    mtd placeAt(offset: u64)->ElementPlace
    {
        let at = KeptCode.findPlace(.places, offset)
        if at == NoValue
        {
            return {}
        }

        let it = ref .places[at]
        return ElementPlace{true, 0, offset - it.offset, it.size}
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                if .isMoved[at]
                {
                    .code.add(IrInst{.Copy, inst.type, inst.dst, .isMoved[at] - 1, NoValue, inst.position})
                    continue
                }

                if at == block.first + block.count - 1
                {
                    for ref move in .moves where move.block == i
                    {
                        .code.add(move.inst)
                    }
                }

                .code.add(inst)
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        .isMoved.clear()
        swap(ref function.code, ref .code)
    }
}

// Tells whether `known` and `load`, from the same address, are in one element. One byte could be the one after the array.
private func isSameElement(start, size: u64, known, load: *const IrInst)->bool
{
    const MaxOffset = 1_u64 << 20

    let one = start + known.imm
    let two = start + load.imm
    return known.imm < MaxOffset and
           load.imm < MaxOffset and
           sizeOf(known.type) > 1 and
           one / size == two / size and
           one % size + sizeOf(known.type) <= size and
           two % size + sizeOf(load.type) <= size
}
