#global internal

using Core

// Computes a product with the bits that are used once nothing tests the other ones.
//
// The overflow of a 32-bit product is found by computing it with 64 bits. Without its test, `truncate(extend(a) * extend(b))`
// is `a * b`, that the passes on loops know how to read.
struct ProductNarrower
{
    private
    {
        definitions: maybe *Definitions
        uses:        Array!{u32}     // Reads of each value
    }
}

impl ProductNarrower
{
    // Rewrites products of `function`, and tells whether there were some. `graph` must be built.
    //
    // The product that was wide can give its place to an operand of the narrow one.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where ends .uses
        where ends function.values
    {
        .definitions = graph.describeValues(function)
        reset(ref .uses, function.values.count, 0)
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .uses[deref operand] += 1
            }
        }

        var hasChanged = false
        for block in graph.order
        {
            let last = function.blocks[block].first + function.blocks[block].count
            for at in function.blocks[block].first until last where function.code[at].op == .Truncate
            {
                if .narrow(function, block, at)
                {
                    // A second truncation must not use the old counts or look up a newly made operand.
                    .uses[function.code[at].dst] = 0
                    hasChanged = true
                }
            }
        }

        return hasChanged
    }
}

private impl ProductNarrower
{
    mtd narrow(function: *IrFunction, block, at: u32)->bool
    {
        let definitions = unwrap .definitions
        let inst        = ref function.code[at]
        let place       = definitions.at[inst.a]
        if definitions.isVariable[inst.a] or
           place == NoValue or
           definitions.block[inst.a] != block or
           .uses[inst.a] != 1
        {
            return false
        }

        let wide = ref function.code[place]
        if wide.op != .Mul and wide.op != .Shl
        {
            return false
        }

        let first = .sourceOf(function, wide.a, inst.type, block, at)
        if first == NoValue
        {
            return false
        }

        if not definitions.isConstant[wide.b]
        {
            if wide.op != .Mul
            {
                return false
            }

            var second = .sourceOf(function, wide.b, inst.type, block, at)
            .resizeOperand(function, first, inst.type)
            if second == NoValue
            {
                // Capture the low bits where the product read them. Other users still get the wide value.
                second = cast(u32, function.values.count)
                function.values.add(inst.type)
                deref wide = {op: .Truncate, type: inst.type, dst: second, a: wide.b, b: NoValue, position: wide.position}
            }
            else
            {
                .resizeOperand(function, second, inst.type)
                deref wide = {op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: wide.position}
            }

            deref inst = {op: .Mul, type: inst.type, dst: inst.dst, a: first, b: second, position: inst.position}
            return true
        }

        let bits = function.code[definitions.at[wide.b]].imm
        if wide.op == .Shl and bits >= sizeOf(inst.type) * 8
        {
            return false
        }

        .resizeOperand(function, first, inst.type)

        // The constant takes the place of the product, with a value of its type.
        let constant = cast(u32, function.values.count)
        function.values.add(inst.type)
        deref inst = {op: wide.op, type: inst.type, dst: inst.dst, a: first, b: constant, position: inst.position}
        deref wide = {op: .Const, type: inst.type, dst: constant, a: NoValue, b: NoValue, imm: bits & maskOf(inst.type), position: wide.position}
        return true
    }

    // A single-use extension from fewer bits can stop at the width of the product.
    mtd resizeOperand(function: *IrFunction, source: u32, type: IrType)
    {
        if function.values[source] != type
        {
            function.code[.definitions!.at[source]].type = type
            function.values[source] = type
        }
    }

    // Returns the source of the extension, the extension itself when it can be shortened, or [[Compiler.NoValue]] when it can be another one at `at`.
    mtd sourceOf(function: *const IrFunction, value: u32, type: IrType, block, at: u32)->u32
    {
        let definitions = unwrap .definitions
        let place       = definitions.at[value]
        if definitions.isVariable[value] or place == NoValue
        {
            return NoValue
        }

        let inst = ref function.code[place]
        if inst.op != .ExtendS and inst.op != .ExtendU
        {
            return NoValue
        }

        if function.values[inst.a] != type
        {
            return .uses[value] == 1 and sizeOf(function.values[inst.a]) < sizeOf(type) ? value : NoValue
        }

        if not definitions.isVariable[inst.a]
        {
            return inst.a
        }

        if definitions.block[value] != block
        {
            return NoValue
        }

        for i in place until at where writesValue(ref function.code[i]) and function.code[i].dst == inst.a
        {
            return NoValue
        }

        return inst.a
    }
}
