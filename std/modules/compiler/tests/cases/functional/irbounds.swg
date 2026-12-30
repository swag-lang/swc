#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Writes `for i = start; i < limit; i += step { total = total * 3 + (a < b) }` for several tests on numbers computed from
// the counter. Some of these numbers wrap, and a variable changes between two of them.
func buildBounds(b: *IrBuilder, seed: u64)
{
    const Tests:   [4] IrOp = [.LtU, .LeU, .LtS, .LeS]
    const Limits:  [6] u64  = [1, 7, 40, 0x7FFF_FFFF_FFFF_FFF0, 0xFFFF_FFFF_FFFF_FFF0, 0x8000_0000_0000_0004]
    const Factors: [6] u64  = [1, 8, 24, 1_u64 << 59, 1_u64 << 62, 0xFFFF_FFFF_FFFF_FFFF]

    var dice = IrDice{seed}
    discard b.begin("bounds", .I64, [.I64])
    let count = b.value(.I64)
    let other = b.value(.I64)
    let total = b.value(.I64)
    let loop  = b.newBlock()
    let done  = b.newBlock()
    let limit = Limits[dice.below(6)]
    let turns = 1 + dice.below(12)
    let step  = 1 + dice.below(3)
    let from  = limit > turns * step ? limit - turns * step : 0
    let start = limit < 100 and dice.chance(50) ? 0_u64 : from
    b.copy(count, b.constant(.I64, start))
    b.copy(other, dice.chance(50) ? 0 : b.constant(.I64, start))
    b.copy(total, b.constant(.I64, 0))
    b.jump(loop)
    b.enter(loop)
    var known: Array!{u32}
    known.add([count, other, b.constant(.I64, dice.below(50)), b.constant(.I64, limit)])
    for _ in 3 + dice.below(5)
    {
        let a = known[dice.below(known.count)]
        switch dice.below(4)
        {
        case 0:  known.add(b.binary(.Mul, .I64, a, b.constant(.I64, Factors[dice.below(6)])))
        case 1:  known.add(b.binary(.Shl, .I64, a, b.constant(.I64, dice.chance(70) ? dice.below(12) : dice.below(64))))
        default: known.add(b.binary(.Add, .I64, a, dice.chance(70) ? b.constant(.I64, dice.chance(80) ? dice.below(dice.chance(50) ? 3 : 2000) : 0 - #wrap dice.below(9)) : known[dice.below(known.count)]))
        }

        if dice.chance(25)
        {
            b.copy(other, known[dice.below(known.count)])
        }

        for _ in 2
        {
            let test  = b.compare(Tests[dice.below(4)], .I64, known[dice.below(known.count)], known[dice.below(known.count)])
            let shown = b.binary(.Add, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 3)), b.unary(.ExtendU, .I64, test))
            b.copy(total, shown)
        }
    }

    b.copy(count, b.binary(.Add, .I64, count, b.constant(.I64, step)))

    // The numbers come from the counter as it was.
    let after = b.compare(.LtU, .I64, known[dice.below(known.count)], count)
    b.copy(total, b.binary(.Add, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 3)), b.unary(.ExtendU, .I64, after)))
    b.branch(b.compare(limit > Swag.S64.Max or dice.chance(50) ? .LtU : .LtS, .I64, count, b.constant(.I64, limit)), loop, done)
    b.enter(done)
    b.ret(.I64, b.binary(.Add, .I64, total, count))
}

#test
{
    for seed in seedCount(1500)
    {
        var b: IrBuilder
        buildBounds(ref b, seed)
        Swag.require(verifyModule(ref b.module).isValid())
        var module = b.module
        optimizeModule(ref module, .Full)
        let plain = compileVariant(ref b.module, 0)
        let fast  = compileVariant(ref module, 0)
        for x in [0_u64, 3, 1000, 0xFFFF_FFFF_FFFF_FFFE]
        {
            Swag.require(plain.call(0, x, 0, 0, 0) == fast.call(0, x, 0, 0, 0), Format.toString("seed % input %", seed, x))
        }
    }
}

// Writes `for i in turns: start = i * 1024; end = start + 1024; total += end < start ? param : end - start`.
//
// The test goes away when the counter is small enough for the end not to wrap.
#test
{
    for isLarge in [false, true]
    {
        var b: IrBuilder
        discard b.begin("slices", .I64, [.I64])
        let count = b.value(.I64)
        let total = b.value(.I64)
        let loop  = b.newBlock()
        let done  = b.newBlock()
        b.copy(count, b.constant(.I64, 0))
        b.copy(total, b.constant(.I64, 0))
        b.jump(loop)
        b.enter(loop)
        let start = b.binary(.Mul, .I64, count, b.constant(.I64, 1024))
        let end   = b.binary(.Add, .I64, start, b.constant(.I64, 1024))
        let size  = b.value(.I64)
        b.raw(.Select, .I64, size, 0, b.binary(.Sub, .I64, end, start), b.compare(.LtU, .I64, end, start))
        b.copy(total, b.binary(.Xor, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 7)), size))
        b.copy(count, b.binary(.Add, .I64, count, b.constant(.I64, 1)))
        b.branch(b.compare(.LtU, .I64, count, b.constant(.I64, isLarge ? 1_u64 << 60 : 1 << 20)), loop, done)
        b.enter(done)
        b.ret(.I64, total)
        Swag.require(verifyModule(ref b.module).isValid())
        optimizeModule(ref b.module, .Full)
        var selects = 0
        for ref inst in b.module.functions[0].code
        {
            selects += inst.op == .Select ? 1 : 0
        }

        Swag.require(selects == (isLarge ? 1 : 0))
    }
}

// A table of four records gives the next index in its second byte. The other fields are
// unrestricted, and the last record can be the only one that would fail the check.
#test
{
    enum Table
    {
        Small
        TooLarge
        Signed
        Variable
        Linked
        Unbounded
        CrossesEnd
    }

    for kind in Table
    {
        var module: IrModule
        module.data.resize(32)
        module.data[0]  = 255
        module.data[1]  = 2
        module.data[5]  = 3
        module.data[9]  = 0
        module.data[13] = kind == .TooLarge ? 4 : kind == .Signed ? 255 : 1
        module.variables.add([{0, 17, 8, kind != .Variable}, {16, 16, 8, false}])
        if kind == .Linked
        {
            module.relocations.add({offset: 0, target: 16})
        }

        var b       = IrWriter.start(ref module, "lookup", .I64, [.I64])
        let pass    = b.addBlock()
        let stop    = b.addBlock()
        let table   = b.op(.GlobalAddress, .I64)
        let index   = kind == .Unbounded ? 0_u32 : b.op(.And, .I64, 0, b.integer(.I64, 3))
        let offset  = b.op(.Shl, .I64, index, b.integer(.I64, 2))
        let address = b.op(.Add, .I64, table, offset)
        let entry   = b.op(.Load, .I8, address, imm: kind == .CrossesEnd ? 4 : 1)
        let value   = b.op(kind == .Signed ? .ExtendS : .ExtendU, .I64, entry)
        b.branch(b.op(.LtU, .I64, value, b.integer(.I64, 4)), pass, stop)
        b.begin(pass)
        b.ret(value)
        b.begin(stop)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Bounds)})
        Swag.require(verifyModule(ref module).isValid())
        markConstants(ref module)
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 0, .Trap) == (kind == .Small ? 0 : 1), Format.toString("%", kind).toString())
    }
}

// A mutable table can be bounded after its entry stores. An unknown
// pointer, an overlapping store or a synchronization can change the lookup.
#test
{
    enum Write
    {
        Fits
        Separate
        Missing
        TooLarge
        Overlap
        Indirect
        Partial
        Synchronized
        Before
        Unbounded
        Row
        LargeRow
        End
        Wrap
    }

    var prover: GuardProver
    for kind in Write
    {
        for type, shift in [IrType.I8, .I16, .I32, .I64]
        {
            var module: IrModule
            module.data.resize(96)
            let width = sizeOf(type)
            module.variables.add([{16, 4 * width + 1, 8, false}, {64, 9, 8, false}])
            var b            = IrWriter.start(ref module, "lookup", type, [.I64, .I64])
            let next         = b.addBlock()
            let pass         = b.addBlock()
            let stop         = b.addBlock()
            let table        = b.op(.GlobalAddress, .I64, imm: 16)
            let other        = b.op(.GlobalAddress, .I64, imm: 64)
            let row          = kind >= .Row
            let displacement = kind == .Wrap ? -cast(s64, width) : 2 * cast(s64, width)
            let start        = row ? b.op(.Add, .I64, table, b.integer(.I64, displacement)) : table
            let index        = kind == .Unbounded ? 0_u32 : b.op(.And, .I64, 0, b.integer(.I64, row ? 1 : 3))
            let offset       = b.op(.Shl, .I64, index, b.integer(.I64, cast(s64, shift)))
            let address      = b.op(.Add, .I64, start, offset)
            let before       = kind == .Before ? b.op(.Load, type, address) : NoValue
            for i in 4_u64 where i != 3 or kind != .Missing
            {
                let value = (kind == .TooLarge or kind == .LargeRow) and i == 3 ? 4_u64 : i
                b.store(type, table, b.op(.Const, type, imm: value), i * width)
            }

            b.jump(next)
            b.begin(next)
            switch kind
            {
            case .Separate:     b.store(type, other, b.integer(type, 4))
            case .Overlap:      b.store(type, address, b.integer(type, 4))
            case .Indirect:     b.store(type, 1, b.integer(type, 4))
            case .Partial:      b.store(.I8, table, b.integer(.I8, 4), 1)
            case .Synchronized: discard b.op(.AtomicLoad, .I64, other)
            default:            break
            }

            let entry = kind == .Before ? before : b.op(.Load, type, address, imm: kind == .End or kind == .Wrap ? width : 0)
            b.branch(b.op(.LtU, type, entry, b.integer(type, 4)), pass, stop)
            b.begin(pass)
            b.ret(entry)
            b.begin(stop)
            b.trap(.Bounds)
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
            var graph: FlowGraph
            var cfg:   CfgSimplifier
            let code = ref module.functions[0]
            graph.build(code)
            discard prover.run(code, ref graph, module.data.toSlice(), [KeptPlace{16, 4 * width + 1}, {64, 9}])
            discard cfg.run(code)
            Swag.require(verifyModule(ref module).isValid())
            let fits = kind == .Fits or kind == .Separate or kind == .Row
            Swag.require(countOf(ref module, 0, .Trap) == (fits ? 0 : 1), Format.toString("% %", kind, type).toString())
        }
    }
}

// A counted fill can supply the words of a table, even with a guard
// on the way to the store. A partial fill leaves old words visible.
#test
{
    enum Init
    {
        Fits
        Checked
        Bypass
        EarlyExit
        WrongSeed
        Short
        Stride
        Repeated
        Dynamic
        TooLarge
        Changed
        Earlier
    }

    var prover: GuardProver
    for kind in Init
    {
        for type, shift in [IrType.I8, .I16, .I32, .I64]
        {
            var module: IrModule
            module.data.resize(80)
            let width = sizeOf(type)
            module.variables.add({16, 8 * width + 1, 8, false})
            var b       = IrWriter.start(ref module, "initialize", type, [.I64, type])
            let index   = b.value(.I64)
            let head    = b.addBlock()
            let next    = b.addBlock()
            let pass    = b.addBlock()
            let stop    = b.addBlock()
            let table   = b.op(.GlobalAddress, .I64, imm: 16)
            let read    = b.op(.And, .I64, 0, b.integer(.I64, 7))
            let scale   = b.integer(.I64, cast(s64, shift))
            let address = b.op(.Add, .I64, table, b.op(.Shl, .I64, read, scale))
            let setup   = b.addBlock()
            b.jump(setup)
            b.begin(setup)
            let before = kind == .Earlier ? b.op(.Load, type, address) : NoValue
            b.copy(index, b.integer(.I64, kind == .WrongSeed ? 1 : 0))
            if kind == .Bypass
            {
                b.branch(b.op(.Eq, .I64, 0, read), head, next)
            }
            else
            {
                b.jump(head)
            }

            b.begin(head)
            if kind == .Checked or kind == .EarlyExit
            {
                let body  = b.addBlock()
                let leave = kind == .Checked ? b.addBlock() : next
                b.branch(b.op(.LtU, .I64, index, 0), body, leave)
                if kind == .Checked
                {
                    b.begin(leave)
                    b.trap(.Overflow)
                }

                b.begin(body)
            }

            let part   = kind == .Repeated ? b.op(.And, .I64, index, b.integer(.I64, 3)) : index
            let offset = b.op(.Shl, .I64, part, scale)
            let sum    = b.op(.Add, .I64, index, b.integer(.I64, kind == .TooLarge ? 2 : 1))
            let word   = type == .I64 ? sum : b.op(.Truncate, type, sum)
            b.store(type, b.op(.Add, .I64, table, offset), kind == .Dynamic ? 1_u32 : word)
            let step = b.op(.Add, .I64, index, b.integer(.I64, kind == .Stride ? 2 : 1))
            b.copy(index, step)
            b.branch(b.op(.LtU, .I64, step, b.integer(.I64, kind == .Short ? 7 : 8)), head, next)
            b.begin(next)
            if kind == .Changed
            {
                b.store(type, table, b.integer(type, 9))
            }

            let entry = kind == .Earlier ? before : b.op(.Load, type, address)
            b.branch(b.op(.LtU, type, entry, b.integer(type, 9)), pass, stop)
            b.begin(pass)
            b.ret(entry)
            b.begin(stop)
            b.trap(.Bounds)
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
            var graph: FlowGraph
            var cfg:   CfgSimplifier
            let code = ref module.functions[0]
            graph.build(code)
            discard prover.run(code, ref graph, module.data.toSlice(), [KeptPlace{16, 8 * width + 1}])
            discard cfg.run(code)
            Swag.require(verifyModule(ref module).isValid())
            let expected = kind == .Fits ? 0_u32 : 1
            Swag.require(countOf(ref module, 0, .Trap) == expected, Format.toString("% %", cast(u8, kind), cast(u8, type)).toString())
        }
    }
}

// A cleared array of words contains zero or a value from the loop
// that fills it. Both ends of the interval must include the initial zero.
#test
{
    enum Fill
    {
        Fits
        Separate
        TooLarge
        Short
        Bypass
        Partial
        Unaligned
        Misread
        Overwrite
        Indirect
        Synchronized
        Outside
        Unknown
        Zero
    }

    var prover: GuardProver
    for kind in Fill
    {
        for lower in [false, true]
        {
            var module: IrModule
            var b       = IrWriter.start(ref module, "fill", .I32, [.I64, .I64])
            let init    = b.addBlock()
            let next    = b.addBlock()
            let pass    = b.addBlock()
            let stop    = b.addBlock()
            let slot    = b.op(.SlotAddress, .I64, b.slot(32))
            let other   = b.op(.SlotAddress, .I64, b.slot(16))
            let index   = b.op(.And, .I64, 0, b.integer(.I64, 7))
            let address = b.op(.Add, .I64, slot, b.op(.Shl, .I64, index, b.integer(.I64, 2)))
            if kind == .Bypass
            {
                b.branch(b.op(.Eq, .I64, 0, 1), init, next)
            }
            else
            {
                b.jump(init)
            }

            b.begin(init)
            b.emit({op: .MemZero, dst: NoValue, a: slot, imm: kind == .Short ? 28_u64 : 32})
            let sign = lower == (kind == .Zero) ? 1_s64 : -1
            let word = b.integer(.I32, sign * (kind == .TooLarge ? 4 : 3))
            if kind == .Partial
            {
                b.store(.I8, slot, b.integer(.I8, -1), 3)
            }
            else
            {
                let value = kind == .Unknown ? b.op(.Truncate, .I32, 0) : word
                b.store(.I32, kind == .Unaligned ? slot : address, value, kind == .Unaligned ? 1_u64 : 0)
            }

            b.jump(next)
            b.begin(next)
            switch kind
            {
            case .Separate:     b.store(.I32, other, b.integer(.I32, 8))
            case .Overwrite:    b.store(.I32, slot, b.integer(.I32, 8))
            case .Indirect:     b.store(.I32, 1, b.integer(.I32, 8))
            case .Synchronized: discard b.op(.AtomicLoad, .I64, other)
            default:            break
            }

            let offset = kind == .Outside ? 4_u64 : kind == .Misread ? 1 : 0
            let entry  = b.op(.Load, .I32, address, imm: offset)
            let limit  = b.integer(.I32, kind == .Zero ? 0 : lower ? -4 : 4)
            let fits   = lower ? b.op(.LtS, .I32, limit, entry) : b.op(.LtS, .I32, entry, limit)
            b.branch(fits, pass, stop)
            b.begin(pass)
            b.ret(entry)
            b.begin(stop)
            b.trap(.Bounds)
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
            var graph: FlowGraph
            var cfg:   CfgSimplifier
            let code = ref module.functions[0]
            graph.build(code)
            discard prover.run(code, ref graph)
            discard cfg.run(code)
            Swag.require(verifyModule(ref module).isValid())
            let proven = kind == .Fits or kind == .Separate
            Swag.require(countOf(ref module, 0, .Trap) == (proven ? 0 : 1), Format.toString("% %", cast(u8, kind), lower).toString())
        }
    }
}

// A second array can hold twice the words of the first one. Reading
// the second to fill the first instead makes the result grow on each turn.
#test
{
    enum Scale
    {
        Fits
        Outside
        Cycle
    }

    var prover: GuardProver
    for kind in Scale
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "scale", .I32, [.I64])
        let fill   = b.addBlock()
        let next   = b.addBlock()
        let pass   = b.addBlock()
        let stop   = b.addBlock()
        let first  = b.op(.SlotAddress, .I64, b.slot(32))
        let second = b.op(.SlotAddress, .I64, b.slot(32))
        let index  = b.op(.And, .I64, 0, b.integer(.I64, 7))
        let offset = b.op(.Shl, .I64, index, b.integer(.I64, 2))
        let source = b.op(.Add, .I64, first, offset)
        let target = b.op(.Add, .I64, second, offset)
        b.emit({op: .MemZero, dst: NoValue, a: first, imm: 32})
        b.emit({op: .MemZero, dst: NoValue, a: second, imm: 32})
        b.jump(fill)
        b.begin(fill)
        let value = kind == .Cycle ? b.op(.Sub, .I32, b.op(.Load, .I32, target), b.integer(.I32, 1)) : b.integer(.I32, kind == .Outside ? -4 : -3)
        b.store(.I32, source, value)
        let word = b.op(.Load, .I32, source)
        b.store(.I32, target, b.op(.Shl, .I32, word, b.integer(.I32, 1)))
        if kind == .Cycle
        {
            b.branch(b.op(.LtS, .I32, b.integer(.I32, -5), word), fill, next)
        }
        else
        {
            b.jump(next)
        }

        b.begin(next)
        let entry = b.op(.Load, .I32, target)
        b.branch(b.op(.LtS, .I32, b.integer(.I32, -7), entry), pass, stop)
        b.begin(pass)
        b.ret(entry)
        b.begin(stop)
        b.trap(.Bounds)
        Swag.require(verifyModule(ref module).isValid())
        var graph: FlowGraph
        var cfg:   CfgSimplifier
        let code = ref module.functions[0]
        graph.build(code)
        discard prover.run(code, ref graph)
        discard cfg.run(code)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 0, .Trap) == (kind == .Fits ? 0 : 1))
    }
}

// Shifting the last negative value that still fits keeps its sign.
// One step farther away from zero wraps, on either side of the range.
#test
{
    var prover: GuardProver
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        for negative in [false, true]
        {
            for wraps in [false, true]
            {
                var module: IrModule
                var b      = IrWriter.start(ref module, "shift", type, [type])
                let pass   = b.addBlock()
                let stop   = b.addBlock()
                let zero   = b.integer(type, 0)
                let end    = Swag.S64.Max >> cast(u32, 65 - 8 * sizeOf(type))
                let bound  = end + (wraps ? 1_s64 : 0)
                let edge   = b.integer(type, negative ? -bound - 1 : bound)
                let other  = b.integer(type, negative ? -1_s64 : 1)
                let value  = b.op(.Select, type, edge, other, imm: b.op(.Eq, type, 0, zero))
                let scaled = b.op(.Shl, type, value, b.integer(type, 1))
                let fits   = negative ? b.op(.LtS, type, scaled, zero) : b.op(.LtS, type, zero, scaled)
                b.branch(fits, pass, stop)
                b.begin(pass)
                b.ret(scaled)
                b.begin(stop)
                b.trap(.Bounds)
                Swag.require(verifyModule(ref module).isValid())
                var graph: FlowGraph
                var cfg:   CfgSimplifier
                let code = ref module.functions[0]
                graph.build(code)
                discard prover.run(code, ref graph)
                discard cfg.run(code)
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(countOf(ref module, 0, .Trap) == (wraps ? 1 : 0), Format.toString("% % %", cast(u8, type), negative, wraps).toString())
            }
        }
    }
}

// Negating a value clamped to [-15, 0] gives an index below sixteen. Extending either end
// can fail, and the smallest signed input stays negative when negated.
#test
{
    enum Range
    {
        Fits
        TooLow
        TooHigh
        Minimum
    }

    for kind in Range
    {
        var module: IrModule
        var b       = IrWriter.start(ref module, "negative", .I64, [.I64])
        let pass    = b.addBlock()
        let stop    = b.addBlock()
        let lower   = b.integer(.I64, kind == .TooLow ? -16 : -15)
        let upper   = b.integer(.I64, kind == .TooHigh ? 1 : 0)
        let hi      = b.op(.Select, .I64, upper, 0, imm: b.op(.LtS, .I64, upper, 0))
        let clamped = kind == .Minimum ? hi : b.op(.Select, .I64, lower, hi, imm: b.op(.LtS, .I64, 0, lower))
        let index   = b.op(.Neg, .I64, clamped)
        let fits    = kind == .Minimum ? b.op(.LeS, .I64, upper, index) : b.op(.LtU, .I64, index, b.integer(.I64, 16))
        b.branch(fits, pass, stop)
        b.begin(pass)
        b.ret(index)
        b.begin(stop)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Bounds)})
        Swag.require(verifyModule(ref module).isValid())
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 0, .Trap) == (kind == .Fits ? 0 : 1), Format.toString("%", kind).toString())
    }
}

// A squared byte difference is in [0, 65025]. The two factors must be
// identical, and a square too wide for its result can still turn negative.
#test
{
    enum Square
    {
        Fits
        Short
        Different
        Wraps
    }

    for kind in Square
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "square", .I32, [.I8, .I8, .I16])
        let pass   = b.addBlock()
        let stop   = b.addBlock()
        let first  = b.op(.ExtendU, .I32, kind == .Wraps ? 2 : 0)
        let second = b.op(.ExtendU, .I32, 1)
        let d      = b.op(.Sub, .I32, first, second)
        let other  = kind == .Different ? b.op(.Sub, .I32, d, b.integer(.I32, 2)) : d
        let value  = b.op(.Mul, .I32, d, other)
        let limit  = b.integer(.I32, kind == .Short ? 65025 : 65026)
        let fits   = kind == .Wraps ? b.op(.LeS, .I32, b.integer(.I32, 0), value) : b.op(.LtU, .I32, value, limit)
        b.branch(fits, pass, stop)
        b.begin(pass)
        b.ret(value)
        b.begin(stop)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Bounds)})
        Swag.require(verifyModule(ref module).isValid())
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 0, .Trap) == (kind == .Fits ? 0 : 1), Format.toString("%", kind).toString())
    }
}

// A signed divisor on either side of zero limits the magnitude of the
// quotient. An interval crossing zero can include both 1 and -1.
#test
{
    enum Divide
    {
        Positive
        Negative
        Minimum
        Narrow
        Smaller
        Crosses
        Wider
        Unbounded
    }

    var prover: GuardProver
    for kind in Divide
    {
        for type in [IrType.I8, .I16, .I32, .I64]
        {
            for lower in [false, true]
            {
                var module: IrModule
                var b        = IrWriter.start(ref module, "quotient", type, [type, type])
                let pass     = b.addBlock()
                let stop     = b.addBlock()
                let bits     = cast(u32, sizeOf(type) * 8)
                let delta    = b.op(.And, type, 1, b.integer(type, 7))
                var dividend = 0_u32
                var divisor  = 1_u32
                var bound    = 1_s64 << (bits - 5)
                switch kind
                {
                case .Positive, .Smaller:
                    divisor = b.op(.Add, type, b.integer(type, kind == .Smaller ? 8 : 16), delta)

                case .Negative:
                    divisor = b.op(.Sub, type, b.integer(type, -16), delta)

                case .Minimum:
                    let minimum = Swag.S64.Min >> (64 - bits)
                    divisor = b.op(.Add, type, b.integer(type, minimum), delta)
                    bound   = 1

                case .Crosses:
                    divisor = b.op(.Sub, type, delta, b.integer(type, 3))

                case .Narrow, .Wider:
                    let input = b.op(.And, type, 0, b.integer(type, 31))
                    dividend = b.op(.Sub, type, input, b.integer(type, kind == .Narrow ? 16 : 17))
                    bound    = 16

                default:
                    break
                }

                let quotient = b.op(.DivS, type, dividend, divisor)
                let limit    = b.integer(type, lower ? -bound - 1 : bound + 1)
                let test     = lower ? b.op(.LtS, type, limit, quotient) : b.op(.LtS, type, quotient, limit)
                b.branch(test, pass, stop)
                b.begin(pass)
                b.ret(quotient)
                b.begin(stop)
                b.trap(.Bounds)
                Swag.require(verifyModule(ref module).isValid())
                var graph: FlowGraph
                var cfg:   CfgSimplifier
                let code = ref module.functions[0]
                graph.build(code)
                discard prover.run(code, ref graph)
                discard cfg.run(code)
                Swag.require(verifyModule(ref module).isValid())
                let expected = kind <= .Narrow ? 0_u32 : 1
                Swag.require(countOf(ref module, 0, .Trap) == expected, Format.toString("% % %", cast(u8, kind), bits, lower).toString())
            }
        }
    }
}

// A quotient times the same divisor fits unless the signed division wrapped.
// A guard on a different pair or a product with another factor cannot justify it.
#test
{
    enum Rounding
    {
        Signed
        Unsigned
        WrongGuard
        WrongFactor
        Narrow
        Wrapped
    }

    for kind in Rounding
    {
        var module: IrModule
        var b    = IrWriter.start(ref module, "round", .I32, [.I32, .I32, .I32])
        let pass = b.addBlock()
        let stop = b.addBlock()
        if kind != .Unsigned and kind != .Wrapped
        {
            let divide = b.addBlock()
            let skip   = b.addBlock()
            let first  = b.op(.Eq, .I32, 0, b.integer(.I32, -2147483648))
            let second = b.op(.Eq, .I32, kind == .WrongGuard ? 2 : 1, b.integer(.I32, -1))
            b.branch(b.op(.And, .I8, first, second), skip, divide)
            b.begin(skip)
            b.ret(0)
            b.begin(divide)
        }

        let extend   = kind == .Unsigned ? IrOp.ExtendU : IrOp.ExtendS
        let quotient = b.op(kind == .Unsigned ? .DivU : .DivS, .I32, 0, 1)
        let factor   = b.op(extend, .I64, kind == .WrongFactor ? 2 : 1)
        let product  = b.op(.Mul, .I64, factor, b.op(extend, .I64, quotient))
        let low      = b.op(.Truncate, kind == .Narrow ? .I16 : .I32, product)
        b.branch(b.op(.Ne, .I64, product, b.op(extend, .I64, low)), stop, pass)
        b.begin(pass)
        b.ret(kind == .Narrow ? b.op(extend, .I32, low) : low)
        b.begin(stop)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Overflow)})
        Swag.require(verifyModule(ref module).isValid())
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        let fits = kind == .Signed or kind == .Unsigned
        Swag.require(countOf(ref module, 0, .Trap) == (fits ? 0 : 1), Format.toString("%", kind).toString())
    }
}

// A rounded choice of a sum or a difference stays between the
// bounds of the two branches and zero. Only its own divisor works.
#test
{
    enum Choice
    {
        Fits
        WrongFactor
        Larger
        Smaller
        Unknown
    }

    var prover: GuardProver
    for kind in Choice
    {
        for lower in [false, true]
        {
            var module: IrModule
            var b      = IrWriter.start(ref module, "roundChoice", .I32, [.I32, .I32, .I32])
            let plus   = b.addBlock()
            let minus  = b.addBlock()
            let guard  = b.addBlock()
            let skip   = b.addBlock()
            let divide = b.addBlock()
            let pass   = b.addBlock()
            let stop   = b.addBlock()
            let value  = b.value(.I32)
            let zero   = b.integer(.I32, 0)
            let ten    = b.integer(.I32, 10)
            b.branch(b.op(.Eq, .I32, 0, zero), plus, minus)
            b.begin(plus)
            let added = kind == .Unknown ? 2_u32 : b.integer(.I32, kind == .Larger ? 2 : 1)
            b.copy(value, b.op(.Add, .I32, ten, added))
            b.jump(guard)
            b.begin(minus)
            b.copy(value, b.op(.Sub, .I32, b.integer(.I32, kind == .Smaller ? -2 : -1), ten))
            b.jump(guard)
            b.begin(guard)
            let first  = b.op(.Eq, .I32, value, b.integer(.I32, -2147483648))
            let second = b.op(.Eq, .I32, 1, b.integer(.I32, -1))
            b.branch(b.op(.And, .I8, first, second), skip, divide)
            b.begin(skip)
            b.ret(zero)
            b.begin(divide)
            let quotient = b.op(.DivS, .I32, value, 1)
            let result   = b.op(.Mul, .I32, kind == .WrongFactor ? 2 : 1, quotient)
            let limit    = b.integer(.I32, lower ? -12 : 12)
            b.branch(lower ? b.op(.LtS, .I32, limit, result) : b.op(.LtS, .I32, result, limit), pass, stop)
            b.begin(pass)
            b.ret(result)
            b.begin(stop)
            b.trap(.Bounds)
            Swag.require(verifyModule(ref module).isValid())
            var graph: FlowGraph
            var cfg:   CfgSimplifier
            let code = ref module.functions[0]
            graph.build(code)
            discard prover.run(code, ref graph)
            discard cfg.run(code)
            Swag.require(verifyModule(ref module).isValid())
            let fits = kind == .Fits or (lower ? kind == .Larger : kind == .Smaller)
            Swag.require(countOf(ref module, 0, .Trap) == (fits ? 0 : 1), Format.toString("% %", cast(u8, kind), lower).toString())
        }
    }
}

// A weighted sum of bytes divided by the total remains a byte. Use the same input
// for the two weights, without a subtraction that wraps or division by a smaller value.
#test
{
    enum Mix
    {
        Divide
        Shift
        Alpha
        SignedWeight
        NegativeWeight
        DifferentWeight
        Underflow
        TooSmall
        TooMuch
    }

    for kind in Mix
    {
        var module:       IrModule
        var b    = IrWriter.start(ref module, "mix", .I64, [.I8, .I8, .I8, .I8, .I32])
        let pass = b.addBlock()
        let stop = b.addBlock()
        var weight, rest: u32
        if kind == .SignedWeight
        {
            let part = b.op(.And, .I32, 4, b.integer(.I32, 255))
            weight = b.op(.ExtendS, .I64, part)
            rest   = b.op(.ExtendS, .I64, b.op(.Sub, .I32, b.integer(.I32, 255), part))
        }
        else
        {
            weight = kind == .NegativeWeight ? b.op(.ExtendS, .I64, 0) : b.op(.ExtendU, .I64, 0)
            let other = b.op(.ExtendU, .I64, kind == .DifferentWeight ? 3 : 0)
            let total = b.integer(.I64, kind == .Underflow ? 254 : 255)
            rest = b.op(.Sub, .I64, total, other)
        }

        let first   = b.op(.Mul, .I64, weight, b.op(.ExtendU, .I64, 1))
        let last    = b.op(.Mul, .I64, b.op(.ExtendU, .I64, 2), rest)
        let divisor = b.integer(.I64, kind == .TooSmall ? 254 : 255)
        var value: u32
        if kind == .Alpha or kind == .TooSmall
        {
            value = b.op(.Add, .I64, b.op(.DivU, .I64, last, divisor), weight)
        }
        else
        {
            let bias = b.integer(.I64, kind == .TooMuch ? 511 : 127)
            let sum  = b.op(.Add, .I64, b.op(.Add, .I64, first, last), bias)
            value = kind == .Shift or kind == .TooMuch ? b.op(.ShrU, .I64, sum, b.integer(.I64, 8)) : b.op(.DivU, .I64, sum, divisor)
        }

        b.branch(b.op(.LtU, .I64, value, b.integer(.I64, 256)), pass, stop)
        b.begin(pass)
        b.ret(value)
        b.begin(stop)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Overflow)})
        Swag.require(verifyModule(ref module).isValid())
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        let fits = kind == .Divide or kind == .Shift or kind == .Alpha or kind == .SignedWeight
        Swag.require(countOf(ref module, 0, .Trap) == (fits ? 0 : 1), Format.toString("%", kind).toString())
    }
}

// A 16-bit sum takes 257 unsigned bytes or 256 signed bytes, including -128.
// One more addition, a different starting value or testing the old counter can overflow.
#test
{
    enum Addition
    {
        Fits
        Extra
        Seed
        OldIndex
        Stride
        LastInGroup
        ExtraGroup
        WrapStep
        WrapOffset
        WrapFirst
        StartsBelow
        StartsAtMax
        Offset
        Earlier
        Narrow
        Unknown
        Capped
        Late
        Reset
        ResetLimit
        ResetUnknown
        Grid
        ExtraRow
        Wider
        Changed
        EarlierRow
        TooMany
    }

    for isSigned in [false, true]
    {
        for kind in Addition
        {
            var module: IrModule
            var b      = IrWriter.start(ref module, "sum", .I16, [.I64, .I64])
            let index  = b.value(.I64)
            let sum    = b.value(.I16)
            let loop   = b.addBlock()
            let next   = b.addBlock()
            let stop   = b.addBlock()
            let done   = b.addBlock()
            let nested = kind >= .Grid
            let resets = kind >= .Reset and kind <= .ResetUnknown
            let turns  = nested ? 16_s64 : (isSigned or resets ? 256_s64 : 257) + (kind == .Extra ? 1 : 0)
            let seed   = resets ? 15_s64 : kind == .Seed ? (isSigned ? -1_s64 : 1) : 0
            var first  = 0_s64
            switch kind
            {
            case .WrapFirst:   first = Swag.S64.Max - 3
            case .WrapStep:    first = Swag.S64.Max - 4
            case .WrapOffset:  first = Swag.S64.Max - 6
            case .StartsBelow: first = -1
            case .StartsAtMax: first = Swag.S64.Max
            case .Offset:      first = 3
            case .Earlier:     first = 2
            default:           break
            }

            // Sixteen rows of sixteen bytes fit. The outer loop carries
            // the last total of each row to the start of the next one.
            let outer    = nested ? b.addBlock() : NoValue
            let afterRow = nested ? b.addBlock() : done
            let row      = nested ? b.value(.I64) : NoValue
            b.copy(sum, b.integer(.I16, seed))
            if nested
            {
                b.copy(row, b.integer(.I64, 0))
                b.jump(outer)
                b.begin(outer)
            }

            b.copy(index, b.integer(.I64, first))
            b.jump(loop)
            b.begin(loop)
            let item  = b.op(.Load, .I8, b.op(.Add, .I64, 0, index))
            let part  = b.op(isSigned ? .ExtendS : .ExtendU, .I16, item)
            let total = b.op(.Add, .I16, sum, part)
            if isSigned
            {
                let signs = b.op(.And, .I16, b.op(.Xor, .I16, total, sum), b.op(.Xor, .I16, total, part))
                b.branch(b.op(.LtS, .I16, signs, b.integer(.I16, 0)), stop, next)
            }
            else
            {
                b.branch(b.op(.LtU, .I16, total, sum), stop, next)
            }

            b.begin(next)
            b.copy(sum, total)
            if resets
            {
                // Starting again at 15 can only shorten the sum. A reset
                // to the limit can overflow on the very next addition.
                let restart = b.addBlock()
                let join    = b.addBlock()
                b.branch(b.op(.Eq, .I8, item, b.integer(.I8, 0)), restart, join)
                b.begin(restart)
                let value = kind == .ResetLimit ? (isSigned ? -32768_s64 : 65535) : seed
                b.copy(sum, kind == .ResetUnknown ? b.op(.Truncate, .I16, 1) : b.integer(.I16, value))
                b.jump(join)
                b.begin(join)
            }

            var limit = b.integer(.I64, turns)
            switch kind
            {
            case .Offset, .Earlier:
                limit = b.integer(.I64, turns + 3)

            case .Narrow:
                limit = b.op(.And, .I64, 1, b.integer(.I64, 255))

            case .Unknown:
                limit = 1

            case .Capped, .Late:

                // The sum has already changed before this test.
                let cap  = b.integer(.I64, kind == .Capped ? turns - 1 : turns)
                let more = b.addBlock()
                b.branch(b.op(.LtU, .I64, index, cap), more, done)
                b.begin(more)
                limit = 1

            default:
                break
            }

            let groups = kind >= .Stride and kind <= .WrapFirst
            let grown  = b.op(.Add, .I64, index, b.integer(.I64, groups ? 3 : 1))
            var tested = kind == .OldIndex ? index : grown
            if groups
            {
                limit = b.integer(.I64, turns * 3)
                if kind != .Stride and kind != .WrapStep
                {
                    tested = b.op(.Add, .I64, grown, b.integer(.I64, 2))
                    limit  = b.integer(.I64, turns * 3 + (kind == .ExtraGroup ? 3 : 2))
                }

                if kind == .WrapStep or kind == .WrapOffset
                {
                    limit = b.integer(.I64, Swag.S64.Max)
                }
            }

            let again = b.op(.LtS, .I64, tested, limit)
            b.copy(index, grown)
            b.branch(again, loop, afterRow)
            if nested
            {
                b.begin(afterRow)
                if kind == .Changed
                {
                    b.copy(sum, b.op(.Add, .I16, sum, b.integer(.I16, isSigned ? -255 : 255)))
                }

                var rows = b.integer(.I64, 16)
                switch kind
                {
                case .ExtraRow: rows = b.integer(.I64, 17)
                case .Wider:    rows = 1
                case .TooMany:  rows = b.integer(.I64, 1_s64 << 62)
                default:        break
                }

                let y    = b.op(.Add, .I64, row, b.integer(.I64, 1))
                let test = b.op(.LtU, .I64, kind == .EarlierRow ? row : y, rows)
                b.copy(row, y)
                b.branch(test, outer, done)
            }

            b.begin(stop)
            b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Overflow)})
            b.begin(done)
            b.ret(sum)
            Swag.require(verifyModule(ref module).isValid())
            var graph:  FlowGraph
            var prover: GuardProver
            var cfg:    CfgSimplifier
            let code = ref module.functions[0]
            graph.build(code)
            discard prover.run(code, ref graph)
            discard cfg.run(code)
            Swag.require(verifyModule(ref module).isValid())
            let fits = kind == .Fits or
                       kind == .Stride or
                       kind == .LastInGroup or
                       kind == .Offset or
                       kind == .Narrow or
                       kind == .Capped or
                       kind == .Grid or
                       kind == .Reset
            Swag.require(countOf(ref module, 0, .Trap) == (fits ? 0 : 1), Format.toString("% %", kind, isSigned).toString())
        }
    }
}

// A complete fill gives every word the range of a dynamic expression.
// An incomplete fill, another writer or a wider expression keeps the guard.
#test
{
    enum Fill
    {
        Complete
        Partial
        Repeated
        Changed
        Wider
        Unaligned
        Outside
        EntryStore
    }

    var prover: GuardProver
    for kind in Fill
    {
        const Count = 128
        const Size  = Count * 4 + 1
        var module: IrModule
        module.data.resize(16 + Size)
        module.variables.add({16, Size, 8, false})
        var b       = IrWriter.start(ref module, "fill", .I32, [.I64, .I32])
        let index   = b.value(.I32)
        let head    = b.addBlock()
        let next    = b.addBlock()
        let pass    = b.addBlock()
        let stop    = b.addBlock()
        let table   = b.op(.GlobalAddress, .I64, imm: 16)
        let scale   = b.integer(.I64, 2)
        let read    = b.op(.And, .I64, 0, b.integer(.I64, kind == .Outside ? 255 : 127))
        let address = b.op(.Add, .I64, table, b.op(.Shl, .I64, read, scale))
        if kind == .EntryStore
        {
            b.store(.I32, table, b.integer(.I32, 99), 400)
        }

        b.copy(index, b.integer(.I32, 0))
        b.jump(head)
        b.begin(head)
        let part   = kind == .Repeated ? b.op(.And, .I32, index, b.integer(.I32, 63)) : index
        let offset = b.op(.Shl, .I64, b.op(.ExtendS, .I64, part), scale)
        let word   = b.op(.And, .I32, 1, b.integer(.I32, kind == .Wider ? 63 : 31))
        b.store(.I32, b.op(.Add, .I64, table, offset), word)
        let step = b.op(.Add, .I32, index, b.integer(.I32, 1))
        b.copy(index, step)
        b.branch(b.op(.LtS, .I32, step, b.integer(.I32, kind == .Partial ? Count - 1 : Count)), head, next)
        b.begin(next)
        if kind == .Changed
        {
            b.store(.I32, table, b.integer(.I32, 99))
        }

        let entry = b.op(.Load, .I32, address, imm: kind == .Unaligned ? 1 : 0)
        b.branch(b.op(.LtS, .I32, entry, b.integer(.I32, 32)), pass, stop)
        b.begin(pass)
        b.ret(entry)
        b.begin(stop)
        b.trap(.Bounds)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        var graph: FlowGraph
        var cfg:   CfgSimplifier
        let code = ref module.functions[0]
        graph.build(code)
        discard prover.run(code, ref graph, module.data.toSlice(), [KeptPlace{16, Size}])
        discard cfg.run(code)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 0, .Trap) == (kind == .Complete ? 0_u32 : 1), Format.toString("%", cast(u8, kind)).toString())
    }
}

// Each of four planes contains four rows of sixteen bytes. Work before or after a row may leave
// the total untouched, but an extra plane or an extra update can make the sum overflow.
#test
{
    enum Shape
    {
        Fits
        Extra
        Changed
        Huge
    }

    for shape in Shape
    {
        for signed in [false, true]
        {
            var module: IrModule
            var b      = IrWriter.start(ref module, "volume", .I16, [.I8])
            let plane  = b.addBlock()
            let row    = b.addBlock()
            let start  = b.addBlock()
            let cell   = b.addBlock()
            let next   = b.addBlock()
            let finish = b.addBlock()
            let line   = b.addBlock()
            let layer  = b.addBlock()
            let stop   = b.addBlock()
            let done   = b.addBlock()
            let x      = b.value(.I64)
            let y      = b.value(.I64)
            let z      = b.value(.I64)
            let sum    = b.value(.I16)
            let one    = b.integer(.I64, 1)
            let planes = b.integer(.I64, shape == .Extra ? 5_s64 : shape == .Huge ? 1_s64 << 62 : 4_s64)
            b.copy(sum, b.integer(.I16, 0))
            b.copy(z, b.integer(.I64, 0))
            b.jump(plane)
            b.begin(plane)
            b.copy(y, b.integer(.I64, 0))
            b.jump(row)
            b.begin(row)
            b.jump(start)
            b.begin(start)
            b.copy(x, b.integer(.I64, 0))
            b.jump(cell)
            b.begin(cell)
            let part  = b.op(signed ? .ExtendS : .ExtendU, .I16, 0)
            let total = b.op(.Add, .I16, sum, part)
            if signed
            {
                let signs = b.op(.And, .I16, b.op(.Xor, .I16, total, sum), b.op(.Xor, .I16, total, part))
                b.branch(b.op(.LtS, .I16, signs, b.integer(.I16, 0)), stop, next)
            }
            else
            {
                b.branch(b.op(.LtU, .I16, total, sum), stop, next)
            }

            b.begin(next)
            b.copy(sum, total)
            b.copy(x, b.op(.Add, .I64, x, one))
            b.branch(b.op(.LtU, .I64, x, b.integer(.I64, 16)), cell, finish)
            b.begin(finish)
            if shape == .Changed
            {
                b.copy(sum, b.op(.Add, .I16, sum, b.integer(.I16, signed ? -128 : 255)))
            }

            b.jump(line)
            b.begin(line)
            b.copy(y, b.op(.Add, .I64, y, one))
            b.branch(b.op(.LtU, .I64, y, b.integer(.I64, 4)), row, layer)
            b.begin(layer)
            b.copy(z, b.op(.Add, .I64, z, one))
            b.branch(b.op(.LtU, .I64, z, planes), plane, done)
            b.begin(stop)
            b.trap(.Overflow)
            b.begin(done)
            b.ret(sum)
            Swag.require(verifyModule(ref module).isValid())
            var graph:  FlowGraph
            var prover: GuardProver
            var cfg:    CfgSimplifier
            let code = ref module.functions[0]
            graph.build(code)
            discard prover.run(code, ref graph)
            discard cfg.run(code)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countOf(ref module, 0, .Trap) == (shape == .Fits ? 0 : 1), Format.toString("% %", shape, signed).toString())
        }
    }
}
