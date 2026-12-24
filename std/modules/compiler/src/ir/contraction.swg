using Core

// Finds the products of a function that a sum uses without rounding them first.
private struct Contraction
{
    uses:   Array!{u32}      // Reads of each value
    writes: Array!{u32}      // Definitions of each value, a parameter having one
    at:     Array!{u32}      // Index of the last definition met, `NoValue` for a parameter
    loops:  Array!{bool}     // Blocks that a loop runs again
    slots:  Array!{u32}      // Number of instructions that give the address of each stack variable
    filled: Array!{u32}      // Index of the last operation on vectors that wrote at each address, or `NoValue`
    added:  Array!{AddedInst}
}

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
        for ref block, number in function.blocks
        {
            for index in block.first until block.first + block.count
            {
                let inst = ref function.code[index]
                if (inst.op == .AddF or inst.op == .SubF) and inst.imm != RoundedFloat
                {
                    // The second operand comes first, except for a difference in a loop: `x * x - y * y + z` then waits
                    // less for `x`, that the loop often computes from itself.
                    let isLoop = .loops[number]
                    let isLeft = isLoop and inst.op == .SubF
                    let left   = inst.a
                    let right  = inst.b
                    if not .contract(function, block.first, index, isLeft ? left : right, isLeft ? right : left, isLoop)
                    {
                        discard .contract(function, block.first, index, isLeft ? right : left, isLeft ? left : right, isLoop)
                    }
                }

                if inst.op == .Vector
                {
                    if .isExactLanes(inst, .Add) or .isExactLanes(inst, .Sub)
                    {
                        let isLeft = .loops[number] and vectorOpOf(inst.detail) == .Sub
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
                    .at[inst.dst] = index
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
        reset(ref .loops, function.blocks.count, false)
        reset(ref .slots, function.slots.count, 0)
        reset(ref .filled, function.values.count, NoValue)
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
                .loops[i] = true
            }
        }
    }

    // Makes the sum at `index` compute `product`, one of its operands, without rounding it.
    mtd contract(function: *IrFunction, first, index: u32, product, other: IrValue, isLoop: bool)->bool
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
        if isLoop and .writes[other] > 1
        {
            let next = ref function.code[index + 1]
            if next.op == .Copy and next.a == sum.dst and next.dst == other
            {
                return false
            }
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

// Rounds once, instead of twice, the products of a function that only one sum uses.
//
// Everything that runs the function must do it: call this on the code that the sources give, before any pass
// copies or moves it. The interpreter, the machine code and a constant then give the same bits, wherever the
// function is copied. A total that a loop adds to keeps its two roundings: each turn then waits for an addition,
// not for the longer operation. So do the operations marked with [[Compiler.RoundedFloat]] or
// [[Compiler.RoundedLanes]], and a function with [[Compiler.IrFunction.isStrictFloat]]. Vectors follow the same
// rules, but for the total of a loop.
//
// When this adds instructions, `places` gets the place of what comes before each instruction, and of the end: one
// more than there were instructions. It is left as it is otherwise.
func contractFloats(function: *IrFunction, places: maybe *Array!{u32} = null)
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
        var pass: Contraction
        pass.run(function, places)
    }
}
