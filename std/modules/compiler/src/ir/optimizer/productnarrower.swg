#global #[Swag.StrictSafety]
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
        #[Swag.View]
        definitions: maybe *Definitions
        uses:        Array!{u32}        // Reads of each value
        after:       Array!{IrInst}     // Products that need a separate instruction for their constant
        code:        Array!{IrInst}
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
        where ends .after
        where ends function.code
        where ends function.values
        where ends .code
    {
        .after.clear()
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
                let result = function.code[at].dst
                if .narrow(function, block, at)
                {
                    // A second truncation must not use the old counts or look up a newly made operand.
                    .uses[result] = 0
                    hasChanged    = true
                }
            }
        }

        if .after.count
        {
            .rebuild(function)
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
        if wide.op == .Add and wide.type == .I64 and inst.type == .I32
        {
            var steps: [16] u32
            var count: u32
            if .collectSum(function, block, inst.a, steps, ref count)
            {
                for step in steps[0 until count]
                {
                    function.code[step].type       = .I32
                    function.values[function.code[step].dst] = .I32
                    .uses[function.code[step].dst] = 0
                }

                inst.op = .Copy
                return true
            }
        }

        if wide.op != .Mul and wide.op != .Shl
        {
            return false
        }

        var first = .sourceOf(function, wide.a, inst.type, block, at)
        var right = wide.b
        if first == NoValue and wide.op == .Mul and not definitions.isConstant[right]
        {
            let other = .sourceOf(function, right, inst.type, block, at)
            if other != NoValue
            {
                first = inst.type == .I32 ? .narrowOffset(function, wide.a) : NoValue
                if first == NoValue
                {
                    first = other
                    right = wide.a
                }
            }
        }

        if first == NoValue
        {
            return wide.op == .Mul and
                   wide.type == .I64 and
                   inst.type == .I32 and
                   definitions.isConstant[wide.b] and
                   .narrowConstant(function, wide, inst, at)
        }

        if not definitions.isConstant[right]
        {
            if wide.op != .Mul
            {
                return false
            }

            var second = .sourceOf(function, right, inst.type, block, at)
            .resizeOperand(function, first, inst.type)
            if second == NoValue
            {
                // Capture the low bits where the product read them. Other users still get the wide value.
                second = cast(u32, function.values.count)
                function.values.add(inst.type)
                deref wide = {op: .Truncate, type: inst.type, dst: second, a: right, b: NoValue, position: wide.position}
            }
            else
            {
                .resizeOperand(function, second, inst.type)
                deref wide = {op: .Nop, dst: NoValue, a: NoValue, b: NoValue, position: wide.position}
            }

            deref inst = {op: .Mul, type: inst.type, dst: inst.dst, a: first, b: second, position: inst.position}
            return true
        }

        let bits = function.code[definitions.at[right]].imm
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

    // Every intermediate sum can use low bits if the truncation reads it alone.
    mtd collectSum(function: *const IrFunction, block, value: u32, steps: [..] u32, count: *u32)->bool
    {
        let definitions = unwrap .definitions
        let place       = definitions.at[value]
        if deref count == steps.count or
           definitions.isVariable[value] or
           place == NoValue or
           definitions.block[value] != block or
           .uses[value] != 1
        {
            return false
        }

        let inst = ref function.code[place]
        if inst.type != .I64
        {
            return false
        }

        steps[deref count] = place
        deref count        += 1
        if inst.op == .Add
        {
            return .collectSum(function, block, inst.a, steps, count) and
                   .collectSum(function, block, inst.b, steps, count)
        }

        return (inst.op == .ExtendU or inst.op == .ExtendS) and sizeOf(function.values[inst.a]) < sizeOf(.I32)
    }

    // A private factor such as a centered byte uses only the low bits of its offset.
    mtd narrowOffset(function: *IrFunction, value: u32)->u32
    {
        let defs  = unwrap .definitions
        let place = defs.homeOf(value)
        if place == NoValue or .uses[value] != 1
        {
            return NoValue
        }

        let inst = ref function.code[place]
        if inst.op != .Add or inst.type != .I64 or not defs.isConstant[inst.b]
        {
            return NoValue
        }

        let base = defs.homeOf(inst.a)
        if base == NoValue or .uses[inst.a] != 1
        {
            return NoValue
        }

        let ext = ref function.code[base]
        if (ext.op != .ExtendU and ext.op != .ExtendS) or sizeOf(function.values[ext.a]) >= sizeOf(.I32)
        {
            return NoValue
        }

        let bits   = function.code[defs.at[inst.b]].imm & maskOf(.I32)
        let offset = function.addValue(.I32)
        if not .after.count
        {
            reset(ref .after, function.code.count, IrInst{})
        }

        .after[place]           = IrInst{op: .Add, type: .I32, dst: value, a: inst.a, b: offset, position: inst.position}
        function.values[value]  = .I32
        function.values[inst.a] = .I32
        ext.type                = .I32
        deref inst              = IrInst{op: .Const, type: .I32, dst: offset, imm: bits, position: inst.position}
        .uses[value]            = 0
        return value
    }

    // The low product only needs the low bits of the original factor.
    // Read them at the original product so intervening assignments do not matter.
    mtd narrowConstant(function: *IrFunction, wide, inst: *IrInst, at: u32)->bool
    {
        let factor = function.addValue(.I32)
        let amount = function.addValue(.I32)
        let bits   = function.code[.definitions!.at[wide.b]].imm & maskOf(.I32)
        if not .after.count
        {
            reset(ref .after, function.code.count, IrInst{})
        }

        .after[at] = IrInst{op: .Mul, type: .I32, dst: inst.dst, a: factor, b: amount, position: inst.position}
        deref wide = IrInst{op: .Truncate, type: .I32, dst: factor, a: wide.a, position: wide.position}
        deref inst = IrInst{op: .Const, type: .I32, dst: amount, imm: bits, position: inst.position}
        return true
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        rewriteBlocks(function, ref .code)
        {
            for at in block.first until block.first + block.count
            {
                .code.add(function.code[at])
                if .after[at].op != .Nop
                {
                    .code.add(.after[at])
                }
            }
        }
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
        let place       = definitions.homeOf(value)
        if place == NoValue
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
