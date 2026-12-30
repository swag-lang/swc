#global internal

using Core

// Update two independent rows together. Read each element of the shared row once,
// keeping every dot product in its original order, including rounding at each step.
struct RowPairs
{
    private
    {
        code:         Array!{IrInst}
        left:         u32
        output:       u32
        sum:          u32
        store:        u32
        step:         u32
        guard:        u32
        leftStride:   u64
        outputStride: u64
    }
}

// A counter initialized just before the loop and incremented by one at the end.
struct RowCounter
{
    value: u32
    block: u32
    step:  u32
    limit: u64
}

impl RowCounter
{
    mtd find(function: *IrFunction, defs: *const Definitions, head, tail: u32, maximum: u64 = 1 << 20, start: u64 = 0, type: IrType = .I64)->bool
    {
        let end = function.blocks[tail]
        if end.count < 3
        {
            return false
        }

        let at   = end.first + end.count - 2
        let test = function.code[at]
        if not isIntegerLess(test.op) or
           test.type != type or
           test.dst != function.terminatorOf(tail).dst
        {
            return false
        }

        .limit = defs.numberOf(function, test.b, 0)
        if .limit == 0 or .limit > maximum
        {
            return false
        }

        .step = at - 1
        let copy = function.code[.step]
        if copy.op == .Copy
        {
            if end.count < 4 or copy.a != test.a or defs.writes[test.a] != 1
            {
                return false
            }

            .step -= 1
        }

        let add = function.code[.step]
        if add.op != .Add or
           add.dst != test.a or
           add.a != copy.dst or
           defs.numberOf(function, add.b, 0) != 1
        {
            return false
        }

        .block = head
        .value = add.a
        if defs.writes[.value] != 2
        {
            return false
        }

        let before = function.blocks[head - 1]
        for i in before.first until before.first + before.count - 1
        {
            let inst = function.code[i]
            if inst.op == .Copy and
               inst.dst == .value and
               defs.numberOf(function, inst.a, NoValue) == start
            {
                return true
            }
        }

        return false
    }
}

private func scaledCounter(function: *IrFunction, defs: *const Definitions, value: u32, counter: RowCounter, stride: u64)->bool
{
    let inst = defs.instructionOf(function, value)
    if inst == null or
       defs.block[value] != counter.block or
       inst.a != counter.value or
       (inst.op != .Mul and inst.op != .Shl)
    {
        return false
    }

    let factor = defs.numberOf(function, inst.b, 64)
    return inst.op == .Mul ? defs.numberOf(function, inst.b, 0) == stride : factor < 63 and 1_u64 << factor == stride
}

private func matrixPlace(function: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, address: u32, rows, columns: RowCounter, bytes: u64)->u32
{
    let cell = defs.instructionOf(function, address)
    if cell == null or cell.op != .Add or not scaledCounter(function, defs, cell.b, columns, bytes)
    {
        return NoValue
    }

    let row    = defs.instructionOf(function, cell.a)
    let stride = columns.limit * bytes
    if row == null or row.op != .Add or not scaledCounter(function, defs, row.b, rows, stride)
    {
        return NoValue
    }

    let base = defs.instructionOf(function, row.a)
    return base == null ? NoValue : KeptCode.objectAt(places, base, stride * rows.limit + 1)
}

impl RowPairs
{
    mtd run(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
        where ends .code
        where ends function.code
    {
        if function.isStrictFloat or function.blocks.count < 7 or places.count < 2
        {
            return false
        }

        for h in 1 until cast(u32, function.blocks.count) - 5
        {
            let tail = function.terminatorOf(h + 4)
            if tail.op != .Branch or tail.a != h or (tail.b >= h and tail.b <= h + 4)
            {
                continue
            }

            if .matches(function, graph, places, h)
            {
                .replace(function)
                return true
            }
        }

        return false
    }
}

private impl RowPairs
{
    mtd matches(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, h: u32)->bool
    {
        .guard = NoValue
        for i in 3_u32
        {
            let jump = function.terminatorOf(h - 1 + i)
            let back = function.terminatorOf(h + 4 - i)
            if i == 2 and jump.op == .Branch and jump.b == h + 3
            {
                .guard = function.blocks[h + 1].first + function.blocks[h + 1].count - 1
            }
            else if jump.op != .Jump
            {
                return false
            }

            if jump.a != h + i or
               back.op != .Branch or
               back.a != h + i or
               (i != 0 and back.b != h + 5 - i)
            {
                return false
            }
        }

        graph.build(function)
        graph.forgetValues()
        let defs = graph.describeValues(function)
        for i in 5_u32
        {
            if graph.predecessorsOf(h + i).count != (i < 3 or (i == 3 and .guard != NoValue) ? 2 : 1)
            {
                return false
            }
        }

        var rows, steps, columns: RowCounter
        if not rows.find(function, defs, h, h + 4) or
           rows.limit % 2 != 0 or
           not steps.find(function, defs, h + 1, h + 3) or
           not columns.find(function, defs, h + 2, h + 2)
        {
            return false
        }

        // A slice built with the row start and its end tests that the end did not
        // wrap. Both dimensions are bounded by 2^20, so this always holds.
        if .guard != NoValue
        {
            let test = defs.instructionOf(function, function.code[.guard].dst)
            if test == null or
               test.op != .LeU or
               test.type != .I64 or
               not scaledCounter(function, defs, test.a, rows, columns.limit)
            {
                return false
            }

            let end = defs.instructionOf(function, test.b)
            if end == null or
               end.op != .Add or
               end.a != test.a or
               defs.numberOf(function, end.b, 0) != columns.limit
            {
                return false
            }
        }

        .step = rows.step
        var reads    = 0
        var products = 0
        .store = NoValue
        for i in h until h + 5
        {
            let block = function.blocks[i]
            for at in block.first until block.first + block.count - 1
            {
                let inst = ref function.code[at]
                if writesValue(inst) and
                   defs.isVariable[inst.dst] and
                   inst.dst != rows.value and
                   inst.dst != steps.value and
                   inst.dst != columns.value
                {
                    return false
                }

                switch inst.op
                {
                case .Store:
                    if i != h + 2 or .store != NoValue or at + 1 != columns.step or inst.imm != 0
                    {
                        return false
                    }

                    .store = at

                case .Load:
                    reads += 1

                case .MulAddF:
                    products += 1

                case .LeU, .Add, .Mul, .Copy, .Shl, .LtS, .LtU:
                    continue

                default:
                    return false
                }
            }
        }

        if products != 1 or
           reads != 3 or
           .store == NoValue or
           not .memory(function, defs, places, rows, steps, columns, h)
        {
            return false
        }

        // Values made on the last row would now describe the row before it.
        for ref block, index in function.blocks where index < h or index > h + 4
        {
            for at in block.first until block.first + block.count
            {
                let inst    = ref function.code[at]
                var escapes = false
                visitReads(function, inst)
                {
                    let home = defs.block[deref operand]
                    if home >= h and home <= h + 4
                    {
                        escapes = true
                    }
                }

                if escapes
                {
                    return false
                }
            }
        }

        return true
    }

    mtd memory(function: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, rows, steps, columns: RowCounter, h: u32)->bool
    {
        let store = function.code[.store]
        let sum   = defs.instructionOf(function, store.b)
        if sum == null or sum.op != .MulAddF or defs.block[store.b] != h + 2
        {
            return false
        }

        let left   = defs.instructionOf(function, sum.a)
        let right  = defs.instructionOf(function, sum.b)
        let output = defs.instructionOf(function, cast(u32, sum.imm))
        if left == null or
           right == null or
           output == null or
           left.op != .Load or
           right.op != .Load or
           output.op != .Load or
           output.a != store.a or
           left.imm != 0 or
           right.imm != 0 or
           output.imm != 0 or
           defs.block[left.dst] != h + 1 or
           defs.block[right.dst] != h + 2 or
           defs.block[output.dst] != h + 2
        {
            return false
        }

        let bytes = cast(u64, sizeOf(sum.type))

        // Reusing a row of the right operand is worth a second accumulator when
        // repeated scans of the whole operand put pressure on the private cache.
        // Keep both output rows in half a 32 KiB L1, with enough vector work
        // per row to offset the extra scalar load and no partial final vector.
        let width = columns.limit * bytes
        if steps.limit * width <= 1024 * 1024 or width < 512 or width > 8192 or width % 32 != 0
        {
            return false
        }

        let a = matrixPlace(function, defs, places, left.a, rows, steps, bytes)
        let b = matrixPlace(function, defs, places, right.a, steps, columns, bytes)
        let c = matrixPlace(function, defs, places, output.a, rows, columns, bytes)
        if a == NoValue or b == NoValue or c == NoValue or a == c or b == c
        {
            return false
        }

        .left         = defs.at[left.dst]
        .output       = defs.at[output.dst]
        .sum          = defs.at[sum.dst]
        .leftStride   = steps.limit * bytes
        .outputStride = width
        return true
    }

    mtd replace(function: *IrFunction)
        where ends .code
        where ends function.code
    {
        .code.clear()
        var left = NoValue
        rewriteBlocks(function, ref .code)
        {
            for at in block.first until block.first + block.count
            {
                var inst = function.code[at]
                if at == .guard
                {
                    inst = IrInst{op: .Jump, dst: NoValue, a: inst.a, position: inst.position}
                }

                if at == .step
                {
                    inst.b = function.constant(ref .code, .I64, 2, inst.position)
                }

                .code.add(inst)
                if at == .left
                {
                    inst.imm += .leftStride
                    left     = function.compute(ref .code, inst)
                }

                if at == .store
                {
                    var load = function.code[.output]
                    load.imm += .outputStride
                    var product = function.code[.sum]
                    product.a   = left
                    product.imm = function.compute(ref .code, load)
                    inst.b      = function.compute(ref .code, product)
                    inst.imm    += .outputStride
                    .code.add(inst)
                }
            }
        }
    }
}
