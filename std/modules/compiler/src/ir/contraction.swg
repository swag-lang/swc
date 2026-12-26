using Core

// Finds the products of a function that a sum uses without rounding them first.
private struct Contraction
{
    isForDevice: bool                 // A fusion is never slower than an addition there
    uses:        Array!{u32}          // Reads of each value
    writes:      Array!{u32}          // Definitions of each value, a parameter having one
    at:          Array!{u32}          // Index of the last definition met, `NoValue` for a parameter
    loops:       Array!{LoopSpan}     // Smallest loop around each block
    slots:       Array!{u32}          // Number of instructions that give the address of each stack variable
    filled:      Array!{u32}          // Index of the last operation on vectors that wrote at each address, or `NoValue`
    ready:       Array!{u32}          // Cycles from the start of its block to each value, about
    isSlow:      Array!{bool}         // A square root or a quotient waits for this value
    isNext:      Array!{bool}         // The next turn of a loop waits for this value
    isTurn:      Array!{bool}         // This value waits for the turn before
    added:       Array!{AddedInst}
}

// The blocks of a loop.
private struct LoopSpan
{
    first: u32
    last:  u32
    isSet: bool
}

private const ProductCycles = 4_u32
private const SumCycles     = 3_u32
private const MaxShortTurns = 8     // Turns of a loop that the optimizer copies one after the other
private const MaxStep       = 1_u64 << 16     // What such a loop adds to its counter

// An instruction to put after the one at `index`.
private struct AddedInst
{
    index: u32
    inst:  IrInst
}

private impl Contraction
{
    mtd run(function: *IrFunction, places: maybe *Array!{u32})
    {
        .count(function)
        if not .isForDevice
        {
            .followFloats(function)
        }

        for ref block, number in function.blocks
        {
            for index in block.first until block.first + block.count
            {
                let inst = ref function.code[index]
                if (inst.op == .AddF or inst.op == .SubF) and inst.imm != RoundedFloat
                {
                    // The second operand comes first, except for a difference in a loop: `x * x - y * y + z` then waits
                    // less for `x`, that the loop often computes from itself.
                    let isLoop = .loops[number].isSet
                    let isLeft = isLoop and inst.op == .SubF
                    let left   = inst.a
                    let right  = inst.b
                    if not .contract(function, block.first, index, isLeft ? left : right, isLeft ? right : left, .loops[number])
                    {
                        discard .contract(function, block.first, index, isLeft ? right : left, isLeft ? left : right, .loops[number])
                    }
                }

                if inst.op == .Vector
                {
                    if .isExactLanes(inst, .Add) or .isExactLanes(inst, .Sub)
                    {
                        let isLeft = .loops[number].isSet and vectorOpOf(inst.detail) == .Sub
                        let left   = inst.b
                        let right  = cast(u32, inst.imm)
                        if not .contractLanes(function, block.first, index, isLeft ? left : right, isLeft ? right : left)
                        {
                            discard .contractLanes(function, block.first, index, isLeft ? right : left, isLeft ? left : right)
                        }
                    }

                    .filled[inst.a] = index
                }

                if writesValue(inst)
                {
                    .at[inst.dst]    = index
                    .ready[inst.dst] = .readyAfter(function, block.first, inst)
                    if isArithmetic(inst)
                    {
                        visitReads(function, inst)
                        {
                            .isTurn[inst.dst] = .isTurn[inst.dst] or .waitsForTurn(deref operand, .loops[number])
                        }
                    }
                }
            }
        }

        .insert(function, places)
    }

    mtd count(function: *IrFunction)
    {
        reset(ref .uses, function.values.count, 0)
        reset(ref .writes, function.values.count, 0)
        reset(ref .at, function.values.count, NoValue)
        reset(ref .loops, function.blocks.count, LoopSpan{})
        reset(ref .slots, function.slots.count, 0)
        reset(ref .filled, function.values.count, NoValue)
        reset(ref .ready, function.values.count, 0)
        reset(ref .isSlow, function.values.count, false)
        reset(ref .isNext, function.values.count, false)
        reset(ref .isTurn, function.values.count, false)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .uses[deref operand] += 1
            }

            if writesValue(inst)
            {
                .writes[inst.dst] += 1
            }

            if inst.op == .SlotAddress
            {
                .slots[inst.a] += 1
            }
        }

        // The blocks are in the order of the source: a jump back goes to the start of a loop.
        for ref block, number in function.blocks where block.count != 0
        {
            let last  = ref function.code[block.first + block.count - 1]
            var start = cast(u32, number) + 1
            if last.op == .Jump or last.op == .Branch
            {
                start = Swag.min(start, last.a)
                if last.op == .Branch
                {
                    start = Swag.min(start, last.b)
                }
            }

            for i in start until cast(u32, number) + 1
            {
                let span = ref .loops[i]
                if not span.isSet or cast(u32, number) - start < span.last - span.first
                {
                    deref span = {start, cast(u32, number), true}
                }
            }
        }
    }

    // Finds what waits for each float: a square root or a quotient, or the next turn of a loop.
    mtd followFloats(function: *IrFunction)
    {
        var number = function.blocks.count
        while number > 0
        {
            number -= 1
            let block = function.blocks[number]
            var index = block.first + block.count
            while index > block.first
            {
                index -= 1
                let inst = ref function.code[index]
                if not isArithmetic(inst)
                {
                    continue
                }

                // Only the sums just before: what comes earlier can be the work of many numbers at once.
                let isLong = inst.op == .SqrtF or inst.op == .DivF or inst.op != .MulF and .isSlow[inst.dst]
                let isNext = inst.op == .Copy and .writes[inst.dst] > 1 and .loops[number].isSet
                visitReads(function, inst)
                {
                    .isSlow[deref operand] = .isSlow[deref operand] or isLong
                    .isNext[deref operand] = .isNext[deref operand] or isNext or .isNext[inst.dst]
                }
            }
        }
    }

    // Makes the sum at `index` compute `product`, one of its operands, without rounding it.
    mtd contract(function: *IrFunction, first, index: u32, product, other: IrValue, loop: LoopSpan)->bool
    {
        // The value may have gone through a constant that has a name.
        var value = product
        var place = NoValue
        while true
        {
            place = .at[value]
            if .uses[value] != 1 or .writes[value] != 1 or place == NoValue or place < first
            {
                return false
            }

            if function.code[place].op != .Copy
            {
                break
            }

            value = function.code[place].a
        }

        let factor = ref function.code[place]
        let sum    = ref function.code[index]
        if factor.op != .MulF or
           factor.imm == RoundedFloat or
           not .isKept(factor.a, place) or
           not .isKept(factor.b, place)
        {
            return false
        }

        // A total that a loop adds to keeps its two roundings: each turn waits for the one before.
        if loop.isSet and .writes[other] > 1
        {
            let next = ref function.code[index + 1]
            if next.op == .Copy and
               next.a == sum.dst and
               next.dst == other and
               not .isShortTotal(function, other, loop)
            {
                return false
            }
        }

        // A sum of several products is a chain, and an addition that gets its products early takes less time than a fusion.
        // It matters where something waits for the chain: elsewhere, a fusion leaves more room for the other work.
        let start  = Math.max(.readyOf(first, factor.a), .readyOf(first, factor.b))
        let isTurn = .isNext[sum.dst] and .waitsForTurn(other, loop)
        let isLate = .readyOf(first, other) >= start + ProductCycles
        if isLate and (isTurn or .isSlow[sum.dst])
        {
            return false
        }

        var scale  = factor.a
        var addend = other
        if sum.op == .SubF and product == sum.a
        {
            // `a * b - c` is `a * b + -c`.
            addend = function.addValue(sum.type)
            .add(index - 1, IrInst{op: .NegF, type: sum.type, dst: addend, a: other, position: sum.position})
        }
        else if sum.op == .SubF
        {
            // `c - a * b` is `-a * b + c`, and the opposite of a float is exact.
            factor.op = .NegF
            scale     = factor.dst
        }

        sum.a   = scale
        sum.b   = factor.b
        sum.imm = addend
        sum.op  = .MulAddF
        if factor.op == .NegF
        {
            factor.b = 0
        }
        else
        {
            deref factor = IrInst{op: .Nop, dst: NoValue, position: factor.position}
        }

        // The names of the product mean nothing now.
        value = product
        while .at[value] != place
        {
            let copy = ref function.code[.at[value]]
            value      = copy.a
            deref copy = IrInst{op: .Nop, dst: NoValue, position: copy.position}
        }

        return true
    }

    // Tells whether `value` comes from the turn of `loop` before this one.
    mtd waitsForTurn(value: IrValue, loop: LoopSpan)->bool =>
        value < .isTurn.count and (.isTurn[value] or .writes[value] > 1 and loop.isSet)

    mtd readyOf(first: u32, value: IrValue)->u32
    {
        // The opposite that a fusion made has no place in the tables.
        let isKnown = value < .at.count and .at[value] != NoValue and .at[value] >= first
        return isKnown ? .ready[value] : 0
    }

    // Returns the number of cycles from the start of the block to the result of `inst`.
    mtd readyAfter(function: *IrFunction, first: u32, inst: *IrInst)->u32
    {
        var start = 0_u32
        visitReads(function, inst)
        {
            start = Math.max(start, .readyOf(first, deref operand))
        }

        switch inst.op
        {
        case .Nop, .Copy:     return start
        case .MulF, .MulAddF: return start + ProductCycles
        case .AddF, .SubF:    return start + SumCycles
        case .DivF, .SqrtF:   return start + ProductCycles * 3
        case .Load:           return start + ProductCycles + 1
        default:              return start + 1
        }
    }

    // Tells whether `loop` makes a few turns, always as many, and adds to a `total` that starts just before it, as the
    // product of two small matrices does. The turns then follow one another, and the next total waits for none of them.
    mtd isShortTotal(function: *IrFunction, total: IrValue, loop: LoopSpan)->bool
    {
        let start = .at[total]
        if .writes[total] != 2 or start == NoValue or loop.first == 0
        {
            return false
        }

        var block = loop.first
        while function.blocks[block].first > start
        {
            block -= 1
        }

        let around = .loops[block]
        let before = .loops[loop.first - 1]
        if block >= loop.first or
           around.isSet != before.isSet or
           (around.isSet and around.first != before.first)
        {
            return false
        }

        // The loop starts with `counter < limit`.
        let header = function.blocks[loop.first]
        let last   = header.first + header.count - 1
        if header.count < 2 or function.code[last].op != .Branch
        {
            return false
        }

        let test = ref function.code[last - 1]
        if test.dst != function.code[last].dst or
           (test.op != .LtS and test.op != .LtU) or
           .writes[test.a] != 2
        {
            return false
        }

        // It adds the same constant at each turn, in one place.
        var step = 0_u64
        for ref span in function.blocks.toSlice()[loop.first until loop.last + 1]
        {
            for i in span.first until span.first + span.count
            {
                let inst = ref function.code[i]
                if inst.op == .Copy and inst.dst == test.a and i != span.first
                {
                    let sum = ref function.code[i - 1]
                    for at in span.first until i - 1 where sum.op == .Add and sum.dst == inst.a and sum.a == test.a
                    {
                        let found = ref function.code[at]
                        step = found.op == .Const and found.dst == sum.b and .writes[sum.b] == 1 ? found.imm : step
                    }
                }
            }
        }

        let first = .at[test.a]
        if step == 0 or step > MaxStep or first == NoValue or function.code[first].op != .Copy
        {
            return false
        }

        let from  = .constantOf(function, function.code[first].a)
        let limit = .constantOf(function, test.b)
        return from != null and
               limit != null and
               from.imm + step < limit.imm and
               limit.imm <= Swag.S32.Max and
               (limit.imm - from.imm - 1) / step < MaxShortTurns
    }

    // Returns the constant that `value` always is, or null.
    mtd constantOf(function: *IrFunction, value: IrValue)->maybe *IrInst
    {
        if .writes[value] != 1 or .at[value] == NoValue or function.code[.at[value]].op != .Const
        {
            return null
        }

        return ref function.code[.at[value]]
    }

    // Tells whether `inst` is operation `op` on vectors of floats, and has no mark.
    mtd isExactLanes(inst: *const IrInst, op: IrVector)->bool =>
        vectorOpOf(inst.detail) == op and
        (inst.type == .F32 or inst.type == .F64) and
        selectorOf(inst.detail) != RoundedLanes

    // Tells whether only the instructions that name `address` reach what it points to, a stack variable.
    mtd isAlone(function: *const IrFunction, address: IrValue)->bool
    {
        if .writes[address] != 1 or .at[address] == NoValue
        {
            return false
        }

        let inst = ref function.code[.at[address]]
        return inst.op == .SlotAddress and .slots[inst.a] == 1
    }

    // Does the same for vectors. `product` and `other` are the addresses of the operands of the sum.
    mtd contractLanes(function: *IrFunction, first, index: u32, product, other: IrValue)->bool
    {
        // The product is written, then the sum reads it, and nothing else does.
        let place = .filled[product]
        if .uses[product] != 2 or place == NoValue or place < first or not .isAlone(function, product)
        {
            return false
        }

        let factor = deref ref function.code[place]
        let sum    = deref ref function.code[index]
        let isWide = isWideVector(sum.detail)
        if not .isExactLanes(ref factor, .Mul) or
           factor.type != sum.type or
           isWideVector(factor.detail) != isWide
        {
            return false
        }

        // The variable of the product now holds a factor, which the operation replaces by the sum.
        let size  = cast(u64, isWide ? 32 : 16)
        var scale = cast(u32, factor.imm)
        function.code[place] = IrInst{op: .MemCopy, dst: NoValue, a: product, b: factor.b, position: factor.position, imm: size, detail: 1}
        if .isWritten(function, scale, place + 1, index)
        {
            let copied = function.addValue(.I64)
            .add(place, IrInst{op: .SlotAddress, type: .I64, dst: copied, a: function.addSlot(cast(u32, size), 16), position: factor.position})
            .add(place, IrInst{op: .MemCopy, dst: NoValue, a: copied, b: scale, position: factor.position, imm: size, detail: 1})
            scale = copied
        }

        let selector = vectorOpOf(sum.detail) == .Add ? 0_u8 : product == sum.b ? NegatedAddend : NegatedProduct
        function.code[index] = IrInst{op: .Vector, type: sum.type, dst: NoValue, a: product, b: scale, position: sum.position, imm: other, detail: vectorDetail(.MulAdd, isWide, selector)}
        .add(index, IrInst{op: .MemCopy, dst: NoValue, a: sum.a, b: product, position: sum.position, imm: size, detail: 1})
        return true
    }

    // Tells whether an instruction from `first` to `last`, the last one excluded, can write at `address`.
    mtd isWritten(function: *const IrFunction, address: IrValue, first, last: u32)->bool
    {
        for i in first until last
        {
            let inst    = ref function.code[i]
            let isOther = (inst.op == .Vector or inst.op == .MemCopy) and
                          inst.a != address and
                          .isAlone(function, inst.a)
            if not isOther and (traitsOf(inst.op) & .Effect)
            {
                return true
            }
        }

        return false
    }

    // Asks for `inst` after the instruction at `index` and those that already come after it.
    mtd add(index: u32, inst: IrInst)
    {
        .added.add({index, inst})
        var i = .added.count - 1
        while i != 0 and .added[i - 1].index > index
        {
            .added[i] = .added[i - 1]
            i         -= 1
        }

        .added[i] = {index, inst}
    }

    // Puts the new instructions in the code, and tells in `places` where each one goes.
    mtd insert(function: *IrFunction, places: maybe *Array!{u32})
    {
        if .added.isEmpty()
        {
            return
        }

        let code = #move function.code
        if places
        {
            reset(ref deref places, code.count + 1, 0)
        }

        var next = 0_u64
        for ref block in function.blocks
        {
            let first = block.first
            let last  = first + block.count
            block.first = cast(u32, function.code.count)
            for index in first until last
            {
                function.code.add(code[index])
                if places
                {
                    places[index + 1] = cast(u32, function.code.count)
                }

                while next < .added.count and .added[next].index == index
                {
                    function.code.add(.added[next].inst)
                    next += 1
                }
            }

            block.count = cast(u32, function.code.count) - block.first
        }
    }

    // Returns whether nothing wrote `value` after the instruction at `place`.
    mtd isKept(value: IrValue, place: u32)->bool => .at[value] == NoValue or .at[value] <= place
}

// Tells whether `inst` computes a float from others.
private func isArithmetic(inst: *const IrInst)->bool
{
    switch inst.op
    {
    case .AddF, .SubF, .MulF, .DivF, .MulAddF, .SqrtF, .NegF: return true
    case .Copy: return inst.type == .F32 or inst.type == .F64
    default:    return false
    }
}

// Rounds once, instead of twice, the products of a function that only one sum uses.
//
// Everything that runs the function must do it: call this on the code that the sources give, before any pass
// copies or moves it. The interpreter, the machine code and a constant then give the same bits, wherever the
// function is copied. A total that a loop adds to keeps its two roundings: each turn then waits for an addition,
// not for the longer operation. A loop that starts a new total and always makes a few turns does not wait.
// So does a sum of products that a square root, a quotient or the next turn of a loop waits for, unless `isForDevice`:
// an addition takes less time than a fusion when its products are there before the rest.
// The operations marked with [[Compiler.RoundedFloat]] or [[Compiler.RoundedLanes]] keep their roundings too, as a
// function with [[Compiler.IrFunction.isStrictFloat]] does. Vectors follow the same rules, but for the total of a loop.
//
// When this adds instructions, `places` gets the place of what comes before each instruction, and of the end: one
// more than there were instructions. It is left as it is otherwise.
func contractFloats(function: *IrFunction, places: maybe *Array!{u32} = null, isForDevice = false)
    where ends function.slots
    where ends function.values
    where ends places
{
    var hasProduct = false
    for ref inst in function.code
    {
        hasProduct = hasProduct or inst.op == .MulF or inst.op == .Vector
    }

    if hasProduct and not function.isStrictFloat
    {
        var pass = Contraction{isForDevice: isForDevice}
        pass.run(function, places)
    }
}
