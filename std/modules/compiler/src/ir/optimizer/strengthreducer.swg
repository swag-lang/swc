#global internal

using Core

// Replaces the products of a loop counter in addresses by a second counter.
//
// The address of `cells[i, j]` has a product of `i` with the size of a row. When `i` grows by one at each
// turn, that product grows by the size of a row. It becomes a variable of its own: each instruction that
// writes the counter is followed by one that writes the product, so it is right wherever it is read. The product of the
// low 32 bits of the counter is the low half of that variable: `(x * scale) >> 8` tells which pixel to read when an
// image is scaled.
//
// Only innermost loops are looked at, and what a shift or an addition can compute stays as it is.
struct StrengthReducer
{
    private
    {
        definitions: maybe *Definitions
        isAddress:   Array!{bool}     // The value is a part of an address
        hasInner:    Array!{bool}     // The loop contains others
        products:    Array!{CounterProduct}
        firstOf:     Array!{u32}     // First item of `products` for each counter, or `NoValue`
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

private const MaxProducts   = 16_u64
private const MaxOfLoop     = 3
private const MaxOtherWrite = 3_u32

// Holds a variable that is always `counter * factor`.
private struct CounterProduct
{
    counter: u32
    factor:  u64
    loop:    u32
    value:   u32     // The variable, or `NoValue` when the counter does not suit
    steps:   u32     // Instructions of the loop that write the counter
    step:    u32     // Block of the last one
    others:  u32     // The ones outside of it
    growth:  u64
    next:    u32
}

impl StrengthReducer
{
    // Rewrites the loops, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if not graph.loops.count or not hasProduct(function, graph)
        {
            return false
        }

        .definitions = graph.describeValues(function)
        .findAddresses(function)
        .findProducts(function, graph)
        if not .products.count or not .checkCounters(function, graph)
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private func hasProduct(function: *IrFunction, graph: *const FlowGraph)->bool
{
    for ref block, i in function.blocks where graph.loopOf[i] != NoValue
    {
        for at in block.first until block.first + block.count where function.code[at].op == .Mul and
                                                                    function.code[at].type >= .I32 and
                                                                    isInteger(function.code[at].type)
        {
            return true
        }
    }

    return false
}

private impl StrengthReducer
{
    // Finds the values that the same block computes an address from, with sums, shifts and masks.
    mtd findAddresses(function: *IrFunction)
    {
        reset(ref .isAddress, function.values.count, false)
        for ref block in function.blocks
        {
            for i in block.count
            {
                let inst = ref function.code[block.first + block.count - 1 - i]
                if inst.op == .Load or inst.op == .Store
                {
                    .isAddress[inst.a] = true
                }
                else if writesValue(inst) and .isAddress[inst.dst]
                {
                    switch inst.op
                    {
                    case .Add:
                        .isAddress[inst.a] = true
                        .isAddress[inst.b] = true

                    case .ShrU, .Shl, .And, .ExtendU, .Truncate:
                        .isAddress[inst.a] = true

                    default:
                        break
                    }
                }
            }
        }
    }

    mtd findProducts(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .hasInner, graph.loops.count, false)
        for loop in graph.loops where loop.parent != NoValue
        {
            .hasInner[loop.parent] = true
        }

        .products.clear()
        reset(ref .firstOf, function.values.count, NoValue)
        for ref block, i in function.blocks
        {
            let loop = graph.loopOf[i]
            if loop == NoValue or .hasInner[loop]
            {
                continue
            }

            for at in block.first until block.first + block.count
            {
                let inst    = ref function.code[at]
                let counter = .counterOf(function, inst, cast(u32, i))
                if counter == NoValue
                {
                    continue
                }

                let factor = .factorOf(function, inst, counter)
                if factor and
                   .productOf(counter, factor, loop) == NoValue and
                   .products.count < MaxProducts
                {
                    .products.add(CounterProduct{counter: counter, factor: factor, loop: loop, value: 0, next: .firstOf[counter]})
                    .firstOf[counter] = cast(u32, .products.count - 1)
                }
            }
        }
    }

    // Returns the variable of 64 bits that `inst`, in block `block`, multiplies, or whose low half it multiplies, or
    // `NoValue`.
    mtd counterOf(function: *IrFunction, inst: *const IrInst, block: u32)->u32
    {
        if inst.op != .Mul or inst.type == .I64
        {
            return inst.op == .Mul ? inst.a : NoValue
        }

        let at = .definitions!.at[inst.a]
        if inst.type != .I32 or
           .definitions.isVariable[inst.a] or
           at == NoValue or
           .definitions.block[inst.a] != block
        {
            return NoValue
        }

        // The variable must still hold what was truncated.
        let half = function.code[at]
        if half.op != .Truncate or function.values[half.a] != .I64
        {
            return NoValue
        }

        for k in at until function.code.count
        {
            let other = ref function.code[k]
            if other == inst
            {
                return half.a
            }

            if writesValue(other) and other.dst == half.a
            {
                break
            }
        }

        return NoValue
    }

    // Returns the constant that `inst` multiplies `counter` by, or zero when this is not worth a variable.
    mtd factorOf(function: *IrFunction, inst: *const IrInst, counter: u32)->u64
    {
        if not .isAddress[inst.dst] or
           .definitions!.isVariable[inst.dst] or
           not .definitions!.isVariable[counter] or
           counter < function.paramCount
        {
            return 0
        }

        let factor  = .constantOf(function, inst.b)
        let isCheap = isPowerOfTwo(factor) or factor == 3 or factor == 5 or factor == 9
        return isCheap ? 0_u64 : factor
    }

    // Returns the constant that `value` holds, or zero.
    mtd constantOf(function: *IrFunction, value: u32)->u64
    {
        let at = .definitions!.at[value]
        return .definitions.isVariable[value] or at == NoValue or function.code[at].op != .Const ? 0_u64 : function.code[at].imm
    }

    mtd productOf(counter: u32, factor: u64, loop: u32)->u32
    {
        var it = .firstOf[counter]
        while it != NoValue and (.products[it].factor != factor or .products[it].loop != loop)
        {
            it = .products[it].next
        }

        return it
    }

    // Keeps the products whose counter only one instruction of the loop changes, by a constant.
    mtd checkCounters(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if not writesValue(inst)
                {
                    continue
                }

                var it = .firstOf[inst.dst]
                while it != NoValue
                {
                    let product = ref .products[it]
                    it = product.next
                    if graph.isInLoop(cast(u32, i), product.loop)
                    {
                        product.steps  += 1
                        product.step   = cast(u32, i)
                        product.growth = .stepOf(function, graph, inst, product.loop) * #wrap product.factor
                    }
                    else
                    {
                        product.others += 1
                    }
                }
            }
        }

        var found: bool
        var count = 0
        var last  = NoValue
        for ref product in .products
        {
            count         = product.loop == last ? count : 0
            last          = product.loop
            product.value = NoValue
            if product.steps == 1 and
               product.others <= MaxOtherWrite and
               product.growth and
               count < MaxOfLoop
            {
                product.value = function.addValue(.I64)
                count         += 1
                found         = true
            }
        }

        return found
    }

    // Returns the constant that `inst` adds to the counter it writes, or zero.
    mtd stepOf(function: *IrFunction, graph: *const FlowGraph, inst: *const IrInst, loop: u32)->u64
    {
        var sum = inst
        if inst.op == .Copy
        {
            // The sum can have a name, as long as the same turn computes it.
            let at = .definitions!.at[inst.a]
            if .definitions.isVariable[inst.a] or
               at == NoValue or
               not graph.isInLoop(.definitions.block[inst.a], loop)
            {
                return 0
            }

            sum = ref function.code[at]
        }

        return sum.op == .Add and sum.a == inst.dst ? .constantOf(function, sum.b) : 0_u64
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        .blocks.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst    = function.code[at]
                let product = .replacementOf(function, ref function.code[at], cast(u32, i))
                if product != NoValue
                {
                    .code.add(IrInst{op: inst.type == .I64 ? .Copy : .Truncate, type: inst.type, dst: inst.dst, a: product, position: inst.position})
                    continue
                }

                .code.add(inst)
                if writesValue(ref inst) and inst.dst < .firstOf.count
                {
                    .follow(function, ref inst, cast(u32, i))
                }
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Returns the variable that holds the product `inst` computes, or `NoValue`.
    //
    // It is right everywhere, so another loop that has the same product reads it too.
    mtd replacementOf(function: *IrFunction, inst: *const IrInst, block: u32)->u32
    {
        let counter = .counterOf(function, inst, block)
        if counter == NoValue or .firstOf[counter] == NoValue
        {
            return NoValue
        }

        let factor = .constantOf(function, inst.b)
        var it     = .firstOf[counter]
        while it != NoValue
        {
            if .products[it].value != NoValue and .products[it].factor == factor
            {
                return .products[it].value
            }

            it = .products[it].next
        }

        return NoValue
    }

    // Writes the products of the counter that `inst` has written.
    mtd follow(function: *IrFunction, inst: *const IrInst, block: u32)
    {
        var it = .firstOf[inst.dst]
        while it != NoValue
        {
            let product = .products[it]
            it = product.next
            if product.value == NoValue
            {
                continue
            }

            let isStep = product.step == block
            let factor = function.addValue(.I64)
            .code.add(IrInst{op: .Const, type: .I64, dst: factor, imm: isStep ? product.growth : product.factor, position: inst.position})
            .code.add(IrInst{op: isStep ? .Add : .Mul, type: .I64, dst: product.value, a: isStep ? product.value : inst.dst, b: factor, position: inst.position})
        }
    }
}
