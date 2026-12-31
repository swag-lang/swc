#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Elements = 1500_u32     // The counters choose one of them

// Writes functions with a loop inside another, that several turns of the outer one can share.
struct NestWriter
{
    b:      IrBuilder
    dice:   IrDice
    type:   IrType
    arrays: [3] u32     // Addresses that can be apart, close or the same
    outer:  u32
    inner:  u32
    totals: [2] u32
}

impl NestWriter
{
    // Returns the address of an element that the counters choose, or only the inner one when `isShared`.
    mtd address(isShared = false)->u32
    {
        const Strides: [4] u64 = [0, 1, 16, 34]
        const Steps:   [4] u64 = [0, 1, 1, 2]
        var at = .b.binary(.Mul, .I64, .outer, .b.constant(.I64, isShared ? 0 : Strides[.dice.below(4)]))
        at = .b.binary(.Add, .I64, at, .b.binary(.Mul, .I64, .inner, .b.constant(.I64, Steps[.dice.below(4)])))
        at = .b.binary(.Shl, .I64, at, .b.constant(.I64, X64.sizeLog2(.type)))
        return .b.binary(.Add, .I64, .arrays[.dice.below(3)], at)
    }

    mtd offset()->u64 => cast(u64, .dice.below(6) ? 0_u32 : .dice.below(20)) << X64.sizeLog2(.type)

    mtd add(a, b: u32)->u32      => .b.binary(isFloat(.type) ? .AddF : .Add, .type, a, b)
    mtd multiply(a, b: u32)->u32 => .b.binary(isFloat(.type) ? .MulF : .Mul, .type, a, b)

    mtd load()->u32 => .b.load(.type, .address(), .offset())

    mtd statement(before: u32)
    {
        switch .dice.below(4)
        {
        case 0, 1:
            let total = .totals[.dice.below(2)]
            .b.copy(total, .add(total, .multiply(.load(), .dice.below(2) ? .load() : before)))

        case 2:
            let place  = .address(isShared: .dice.below(4) != 0)
            let offset = .offset()
            let old    = .b.load(.type, place, offset)
            .b.store(.type, place, .add(old, .multiply(.load(), before)), offset)

        default:
            .b.store(.type, .address(), .add(.totals[.dice.below(2)], .load()), .offset())
        }
    }

    // Starts a loop of `count` turns, and returns its first block and the one that follows it.
    mtd start(counter: u32, first: u64)->struct {head: u32, done: u32}
    {
        let head = .b.newBlock()
        let done = .b.newBlock()
        .b.copy(counter, .b.constant(.I64, first))
        .b.jump(head)
        .b.enter(head)
        return {head, done}
    }

    mtd end(counter: u32, step, limit: u64, head, done: u32)
    {
        .b.copy(counter, .b.binary(.Add, .I64, counter, .b.constant(.I64, step)))
        .b.branch(.b.compare(.dice.below(2) ? .LtU : .LtS, .I64, counter, .b.constant(.I64, limit)), head, done)
        .b.enter(done)
    }

    mtd write(seed: u64)
    {
        const Types:     [6] IrType = [.F32, .F64, .F32, .F64, .I32, .I64]
        const Distances: [6] u32    = [0, 1, 700, 1500, 1500, 1600]
        .dice = IrDice{seed}
        .type = Types[.dice.below(6)]
        discard .b.begin("jams", .I64, [.I64, .I64, .I64, .I64])

        // The arrays are parts of one variable, or variables of their own.
        let size = cast(u32, 1) << X64.sizeLog2(.type)
        let slot = .b.slot((Elements + 3200) * 8)
        for i in 3_u32
        {
            let isAlone  = .dice.below(3) == 0
            let distance = isAlone ? 0 : Distances[.dice.below(6)] * i * size
            .arrays[i] = .b.emit(.SlotAddress, .I64, .I64, isAlone ? .b.slot((Elements + 3200) * 8) : slot, NoValue, distance)
        }

        for array in .arrays
        {
            let i    = .b.value(.I64)
            let loop = .start(i, 0)

            // Without a zero, no operation gives something that is not a number.
            let mixed  = .b.binary(.And, .I64, .b.binary(.Xor, .I64, i, 0), .b.constant(.I64, 254))
            let number = .b.binary(.Or, .I64, mixed, .b.constant(.I64, 1))
            let value  = .type == .I64 ? number : .b.emit(isFloat(.type) ? .IntToFloatS : .Truncate, .type, .type, number)
            .b.store(.type, .b.binary(.Add, .I64, array, .b.binary(.Mul, .I64, i, .b.constant(.I64, size))), value, 0)
            .end(i, 1, Elements, loop.head, loop.done)
        }

        .outer = .b.value(.I64)
        .inner = .b.value(.I64)
        for i in 2
        {
            .totals[i] = .b.value(.type)
            .b.copy(.totals[i], .b.load(.type, .arrays[0], i * 8))
        }

        let first = .dice.below(3) ? 0_u64 : .dice.below(5)
        let step  = .dice.below(4) ? 1_u64 : 2
        let outer = .start(.outer, first)
        let scale = .load0()
        for i in 2 where .dice.below(16)
        {
            .b.copy(.totals[i], .dice.below(2) ? scale : .b.load(.type, .arrays[1], 24))
        }

        let inner = .start(.inner, 0)
        for _ in 1 + .dice.below(3) / 2
        {
            .statement(scale)
        }

        .end(.inner, 1, 17 + .dice.below(16), inner.head, inner.done)
        if .dice.below(3)
        {
            // Each turn gives its total.
            let place = .b.binary(.Add, .I64, .arrays[.dice.below(3)], .b.binary(.Mul, .I64, .outer, .b.constant(.I64, cast(u64, size) * (1 + .dice.below(2)))))
            .b.store(.type, place, .dice.below(2) ? .totals[0] : .add(.totals[0], .totals[1]), .offset())
        }

        .end(.outer, step, first + step * (9 + .dice.below(8)), outer.head, outer.done)
        var result = .outer
        for array in .arrays
        {
            let i   = .b.value(.I64)
            let sum = .b.value(.I64)
            .b.copy(sum, result)
            let loop  = .start(i, 0)
            let value = .b.load(size == 4 ? .I32 : .I64, .b.binary(.Add, .I64, array, .b.binary(.Mul, .I64, i, .b.constant(.I64, size))), 0)
            let wide  = size == 4 ? .b.emit(.ExtendU, .I64, .I64, value) : value
            .b.copy(sum, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, sum, .b.constant(.I64, 31)), wide))
            .end(i, 1, Elements, loop.head, loop.done)
            result = sum
        }

        .b.ret(.I64, result)
    }

    // Returns a number that depends on the outer loop, or not.
    mtd load0()->u32
    {
        let place = .b.binary(.Add, .I64, .arrays[.dice.below(3)], .b.binary(.Mul, .I64, .outer, .b.constant(.I64, 8 * cast(u64, .dice.below(3)))))
        return .b.load(.type, place, .offset())
    }
}

// Runs the loops as they are written, and once optimized.
#test
{
    for seed in seedCount(200)
    {
        var writer: NestWriter
        writer.write(seed)
        let source = ref writer.b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        var module = deref source
        optimizeModule(ref module, .Full)
        if not checkModule(ref module, source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }
}

// Writes `for j { total = 0; for k { total += a[k] * b[j * 32 + k] }; c[j] = total }`, or stores each total in `a`.
func buildProducts(b: *IrBuilder, isShared: bool)
{
    const Row = 32_u64
    discard b.begin("products", .I64, [.I64, .I64, .I64, .I64])
    let slot  = b.slot(8 * 2048)
    let left  = b.emit(.SlotAddress, .I64, .I64, slot, NoValue, 0)
    let right = b.emit(.SlotAddress, .I64, .I64, slot, NoValue, 8 * Row)
    let sums  = isShared ? left : b.emit(.SlotAddress, .I64, .I64, slot, NoValue, 8 * Row * 33)
    b.raw(.MemZero, .Void, NoValue, left, NoValue, 8 * 2048)
    let j     = b.value(.I64)
    let k     = b.value(.I64)
    let total = b.value(.F64)
    let next  = b.newBlock()
    let loop  = b.newBlock()
    let after = b.newBlock()
    let done  = b.newBlock()
    b.copy(j, b.constant(.I64, 0))
    b.jump(next)
    b.enter(next)
    b.copy(total, b.float64(0))
    b.copy(k, b.constant(.I64, 0))
    let row = b.binary(.Mul, .I64, j, b.constant(.I64, Row))
    b.jump(loop)
    b.enter(loop)
    let one   = b.load(.F64, b.binary(.Add, .I64, left, b.binary(.Shl, .I64, k, b.constant(.I64, 3))))
    let place = b.binary(.Shl, .I64, b.binary(.Add, .I64, row, k), b.constant(.I64, 3))
    let two   = b.load(.F64, b.binary(.Add, .I64, right, place))
    b.copy(total, b.binary(.AddF, .F64, total, b.binary(.MulF, .F64, one, two)))
    b.copy(k, b.binary(.Add, .I64, k, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, k, b.constant(.I64, Row)), loop, after)
    b.enter(after)
    b.store(.F64, b.binary(.Add, .I64, sums, b.binary(.Shl, .I64, j, b.constant(.I64, 3))), total)
    b.copy(j, b.binary(.Add, .I64, j, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, j, b.constant(.I64, Row)), next, done)
    b.enter(done)
    b.ret(.I64, b.load(.I64, sums))
}

// Four totals are added at once, unless a turn reads what another one stores.
#test
{
    for isShared in [false, true]
    {
        var b: IrBuilder
        buildProducts(ref b, isShared)
        Swag.require(checkModule(ref b.module))
        optimizeModule(ref b.module, .Full)
        var sums = 0_u32
        for inst in b.module.functions[0].code where inst.op == .AddF
        {
            sums += 1
        }

        Swag.require(sums == (isShared ? 1_u32 : 4))
    }
}

// Two exits stop the inner loop. Each new total includes the previous one so the result
// depends on the order of the turns, including any turns left after a group of four.
#test
{
    enum Stop
    {
        First
        Last
        Limit
        Partial
        Unordered
        Carries
        StartsLate
        Writes
        Escapes
        ReadsTest
        TestsFirst
    }

    for stop in Stop
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "twoExits", .I64, [.I64, .I64, .I64, .I64])
        let zero  = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let limit = b.integer(.I64, 24)
        let turns = b.integer(.I64, 11)
        let scale = b.integer(.I64, 31)
        let lane  = b.integer(.I64, stop == .First ? 0 : 3)
        let start = b.float(0)
        let step  = b.float(1)
        let max   = b.float(30)
        let min   = b.float(stop == .Unordered ? Swag.F64.NaN : 1)
        let slot  = b.op(.SlotAddress, .I64, b.slot(8))
        let index = b.value(.I64)
        let total = b.value(.I64)
        let count = b.value(.I64)
        let state = b.value(.F64)
        let head  = b.addBlock()
        let inner = b.addBlock()
        let test  = b.addBlock()
        let tail  = b.addBlock()
        let done  = b.addBlock()
        b.copy(index, zero)
        b.copy(total, zero)
        b.jump(head)
        b.begin(head)
        let hit       = b.op(.Eq, .I64, stop == .Carries ? total : index, lane)
        let threshold = stop == .Partial ? b.op(.IntToFloatS, .F64, index) : b.op(.Select, .F64, stop == .Limit ? max : min, max, imm: hit)
        b.copy(state, start)
        b.copy(count, stop == .StartsLate ? index : zero)
        b.jump(inner)
        b.begin(inner)
        if stop == .Writes
        {
            b.store(.I64, slot, count)
        }

        b.copy(state, b.op(.AddF, .F64, state, step))
        b.emit({op: .Add, type: .I64, dst: count, a: count, b: one})
        b.branch(b.op(.LtS, .I64, count, limit), test, tail)
        b.begin(test)
        b.branch(b.op(stop == .Partial ? .LeF : .LtF, .F64, state, threshold), inner, tail)
        b.begin(tail)
        let result = stop == .Partial ? b.op(.BitCast, .I64, state) : count
        b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, scale), result))
        let early = stop == .TestsFirst ? b.op(.LtS, .I64, index, turns) : NoValue
        b.emit({op: .Add, type: .I64, dst: index, a: index, b: one})
        let more = early == NoValue ? b.op(.LtS, .I64, index, turns) : early
        b.branch(more, head, done)
        b.begin(done)
        let final = stop == .ReadsTest ? b.op(.ExtendU, .I64, more) : total
        b.ret(stop == .Escapes ? count : final)
        let source   = module
        let function = ref module.functions[0]
        var graph:   FlowGraph
        var indices: IndexSimplifier
        var jammer:  LoopJammer
        graph.build(function)
        graph.findLoops()
        Swag.require(jammer.run(function, ref graph, ref indices) == (stop <= .Unordered), Format.toString("%", stop).toString())
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module, ref source), Format.toString("%", stop).toString())
    }
}

// Two adjacent runs read one common table. The returned number includes the two runs of
// each pair, the pairs left after the last group, and the untouched ends of the table.
#test
{
    enum Layout
    {
        Separate
        Aliased
        WideField
        Moved
        Late
    }

    for layout in Layout
    {
        for size in [1_s64, 3, 7, 8, 9] where layout == .Separate or size == 3
        {
            var module: IrModule
            module.data.resize(1024)
            for ref byte, i in module.data
            {
                deref byte = cast(u8, i % 251)
            }

            var b     = IrWriter.start(ref module, "rows", .I64, [.I64, .I64, .I64, .I64])
            let zero  = b.integer(.I64, 0)
            let one   = b.integer(.I64, 1)
            let shift = b.integer(.I64, 3)
            let n     = b.integer(.I64, 64)
            let m     = b.integer(.I64, 24)
            let width = b.value(.I64)
            let row   = b.value(.I64)
            let index = b.value(.I64)
            let table = b.op(.GlobalAddress, .I64, imm: 16)
            let data  = b.op(.GlobalAddress, .I64, imm: layout == .Aliased ? 200 : 208)
            let ready = b.addBlock()
            let head  = b.addBlock()
            let inner = b.addBlock()
            let tail  = b.addBlock()
            let done  = b.addBlock()
            b.copy(width, b.integer(.I64, size))
            b.jump(ready)
            b.begin(ready)
            let scale  = b.op(.DivU, .I64, m, width)
            let second = b.op(.Add, .I64, data, b.op(.Shl, .I64, layout == .Moved ? one : width, shift))
            let stride = b.op(.Shl, .I64, width, one)
            if layout == .Late
            {
                b.copy(width, one)
            }

            b.copy(row, zero)
            b.jump(head)
            b.begin(head)
            b.copy(index, zero)
            let offset = b.op(.Shl, .I64, row, shift)
            let left   = b.op(.Add, .I64, data, offset)
            let right  = b.op(.Add, .I64, second, offset)
            b.jump(inner)
            b.begin(inner)
            let scaled   = b.op(.Mul, .I64, index, scale)
            let place    = b.op(.Add, .I64, table, b.op(.Shl, .I64, scaled, shift))
            let value    = b.op(.Load, .I64, place)
            let distance = b.op(.Shl, .I64, index, shift)
            b.store(.I64, b.op(.Add, .I64, left, distance), b.op(.Xor, .I64, value, row))
            b.store(.I64, b.op(.Add, .I64, right, distance), b.op(.Add, .I64, value, row), layout == .WideField ? 1 : 0)
            let next = b.op(.Add, .I64, index, one)
            b.copy(index, next)
            b.branch(b.op(.LtS, .I64, next, width), inner, tail)
            b.begin(tail)
            let after = b.op(.Add, .I64, row, stride)
            b.copy(row, after)
            b.branch(b.op(.LtS, .I64, after, n), head, done)
            b.begin(done)
            var sum    = row
            let factor = b.integer(.I64, 31)
            for i in 82_u64
            {
                sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, factor), b.op(.Load, .I64, data, imm: i * 8))
            }

            b.ret(sum)
            let source   = module
            let function = ref module.functions[0]
            var graph:   FlowGraph
            var indices: IndexSimplifier
            var jammer:  LoopJammer
            graph.build(function)
            graph.findLoops()
            Swag.require(jammer.run(function, ref graph, ref indices) == (layout == .Separate), Format.toString("% %", layout, size).toString())
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
            if layout == .Separate
            {
                Swag.require(checkModule(ref module, ref source), Format.toString("width %", size).toString())
            }
        }
    }
}
