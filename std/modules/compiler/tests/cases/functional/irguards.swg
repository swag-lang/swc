#global private
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

// Each of these programs is the smallest one that a single condition of a pass keeps right.

private func start(module: *IrModule)->IrWriter => IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])

// Returns the address of a slot of `count` numbers, all different.
private func filled(b: *IrWriter, count: u32)->u32
{
    let slot = b.op(.SlotAddress, .I64, b.slot(count * 8))
    for i in count
    {
        b.store(.I64, slot, b.op(.Mul, .I64, b.op(.Or, .I64, 0, b.integer(.I64, 1)), b.integer(.I64, cast(s64, i) * 77 + 5)), cast(u64, i) * 8)
    }

    return slot
}

// Adds `value`, of 64 bits, to the hash `total`.
private func mix(b: *IrWriter, total, value: u32)
{
    b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), value))
}

private func isKept(source: IrModule)->bool
{
    var module = source
    optimizeModule(ref module, .Full)
    return verifyModule(ref source).isValid() and
           verifyModule(ref module).isValid() and
           checkModule(ref module, ref source)
}

// Gives the only function of `module` to `stmt`, with an optimizer that is ready to run one of its passes, then
// checks what the function returns.
#[Swag.Macro]
private func runAlone(module: *IrModule, stmt: #code(optimizer: *Optimizer, function: *IrFunction))
{
    var optimizer: Optimizer
    var names:     ModuleNames
    names.read(module)
    optimizer.alone.start(module, ref names, .Full)
    optimizer.plan = ref optimizer.alone
    let function = ref module.functions[0]
    let source   = deref module
    optimizer.graph.build(function)
    optimizer.graph.findLoops()
    #inject(stmt, optimizer = ref optimizer, function = function)
    Swag.require(verifyModule(module).isValid() and checkModule(module, ref source))
}

// The dividend changes between the quotient and the remainder.
#test
{
    var module: IrModule
    var b       = start(ref module)
    let value   = b.value(.I64)
    let divisor = b.op(.Or, .I64, 1, b.integer(.I64, 1))
    b.copy(value, 0)
    let quotient = b.op(.DivS, .I64, value, divisor)
    b.emit({op: .Mul, type: .I64, dst: value, a: value, b: b.integer(.I64, 7)})
    b.ret(b.op(.Xor, .I64, b.op(.Mul, .I64, quotient, b.integer(.I64, 31)), b.op(.RemS, .I64, value, divisor)))
    runAlone(ref module)
    {
        discard optimizer.divisions.run(function)
    }
}

// A store changes one byte of the element that a load already read, and that the next turn reads again. Loads
// are only carried in a loop that also carries what it stores.
#test
{
    var module: IrModule
    var b     = start(ref module)
    let row   = filled(ref b, 8)
    let other = filled(ref b, 8)
    let index = b.value(.I64)
    let total = b.value(.I64)
    let loop  = b.addBlock()
    let done  = b.addBlock()
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, 1)
    b.jump(loop)
    b.begin(loop)
    let scaled = b.op(.Shl, .I64, index, b.integer(.I64, 3))
    let place  = b.op(.Add, .I64, row, scaled)
    let near   = b.op(.Add, .I64, other, scaled)
    mix(ref b, total, b.op(.Load, .I64, near))
    b.store(.I64, near, b.op(.Xor, .I64, total, index), 8)
    mix(ref b, total, b.op(.Load, .I64, place, imm: 8))
    b.store(.I8, place, b.op(.Truncate, .I8, total), 9)
    mix(ref b, total, b.op(.Load, .I64, place))
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtS, .I64, index, b.integer(.I64, 7)), loop, done)
    b.begin(done)
    b.ret(total)
    runAlone(ref module)
    {
        discard optimizer.carrier.run(function, ref optimizer.graph, ref optimizer.indices)
    }
}

// Two blocks compute an address in the same way, then its index changes: before the sum, or in the block that
// follows.
#test
{
    for changesFirst in [true, false]
    {
        var module: IrModule
        var b       = start(ref module)
        let row     = filled(ref b, 8)
        let other   = b.op(.SlotAddress, .I64, b.slot(8))
        let index   = b.value(.I64)
        let address = b.value(.I64)
        let three   = b.integer(.I64, 3)
        let one     = b.integer(.I64, 1)
        let sides   = [b.addBlock(), b.addBlock()]
        let after   = b.addBlock()
        let read    = b.addBlock()
        let skip    = b.addBlock()
        b.copy(index, b.op(.And, .I64, 0, three))
        b.branch(b.op(.Eq, .I64, b.op(.And, .I64, 1, one), one), sides[0], sides[1])
        for side in sides
        {
            b.begin(side)
            let scaled = b.op(.Shl, .I64, index, three)
            if changesFirst
            {
                b.emit({op: .Add, type: .I64, dst: index, a: index, b: one})
            }

            b.emit({op: .Add, type: .I64, dst: address, a: row, b: scaled})
            b.store(.I64, other, side == sides[0] ? 2_u32 : 3)
            b.jump(after)
        }

        b.begin(after)
        if not changesFirst
        {
            b.emit({op: .Add, type: .I64, dst: index, a: index, b: one})
        }

        b.branch(b.op(.LtU, .I64, 2, b.integer(.I64, 50)), read, skip)
        b.begin(read)
        b.ret(b.op(.Add, .I64, b.op(.Load, .I64, address), index))
        b.begin(skip)
        b.ret(b.op(.Xor, .I64, b.op(.Load, .I64, other), index))
        runAlone(ref module)
        {
            discard optimizer.sinker.run(function, ref optimizer.graph)
        }
    }
}

// The source of the first of two copies changes before the last one is read.
#test
{
    var module: IrModule
    var b      = start(ref module)
    let first  = filled(ref b, 2)
    let second = b.op(.SlotAddress, .I64, b.slot(16))
    let third  = b.op(.SlotAddress, .I64, b.slot(16))
    let eight  = b.integer(.I64, 8)
    b.emit(IrInst{op: .MemCopy, dst: NoValue, a: second, b: first, imm: 16})
    b.emit(IrInst{op: .MemCopy, dst: NoValue, a: third, b: second, imm: 16})
    b.store(.I64, b.op(.Add, .I64, first, b.op(.And, .I64, 1, eight)), 2)
    let old = b.op(.Load, .I64, b.op(.Add, .I64, third, b.op(.And, .I64, 1, eight)))
    b.ret(b.op(.Sub, .I64, old, b.op(.Load, .I64, b.op(.Add, .I64, first, b.op(.And, .I64, 3, eight)))))
    Swag.require(isKept(module))
}

// A counter that grows twice in a turn, by two different steps.
#test
{
    var module: IrModule
    var b     = start(ref module)
    let row   = filled(ref b, 36)
    let index = b.value(.I64)
    let total = b.value(.I64)
    let loop  = b.addBlock()
    let done  = b.addBlock()
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, 1)
    b.jump(loop)
    b.begin(loop)
    b.emit({op: .Add, type: .I64, dst: index, a: index, b: b.integer(.I64, 1)})
    mix(ref b, total, b.op(.Load, .I64, b.op(.Add, .I64, row, b.op(.Mul, .I64, index, b.integer(.I64, 24)))))
    b.emit({op: .Add, type: .I64, dst: index, a: index, b: b.integer(.I64, 2)})
    b.branch(b.op(.LtS, .I64, index, b.integer(.I64, 10)), loop, done)
    b.begin(done)
    b.ret(total)
    runAlone(ref module)
    {
        discard optimizer.reducer.run(function, ref optimizer.graph)
    }
}

// Counters of 32 bits that wrap: one starts above its limit, and the step of the other one passes the last integer.
#test
{
    for startsAbove in [true, false]
    {
        var module: IrModule
        var b     = start(ref module)
        let row   = filled(ref b, 16)
        let index = b.value(.I32)
        let turns = b.value(.I64)
        let total = b.value(.I64)
        let loop  = b.addBlock()
        let next  = b.addBlock()
        let done  = b.addBlock()
        let one   = b.integer(.I64, 1)
        let three = b.integer(.I64, 3)
        let base  = b.op(.Add, .I64, row, b.integer(.I64, startsAbove ? 0_s64 : -0xFFFF_FEF0))
        let away  = b.integer(.I32, startsAbove ? 1 : -256)
        let step  = b.integer(.I32, startsAbove ? 1 : 32)
        let limit = b.integer(.I32, startsAbove ? 5 : -2)
        b.emit({op: .Const, type: .I32, dst: index, imm: startsAbove ? 0xFFFF_FFFF : 0xFFFF_FFF0})
        b.copy(turns, b.integer(.I64, 0))
        b.copy(total, 1)
        b.jump(loop)
        b.begin(loop)
        let near = b.op(.ExtendU, .I64, b.op(.Add, .I32, index, away))
        let far  = startsAbove ? b.op(.Shl, .I64, near, three) : near
        mix(ref b, total, b.op(.Load, .I64, b.op(.Add, .I64, base, far)))
        b.copy(turns, b.op(.Add, .I64, turns, one))
        b.branch(b.op(.Eq, .I64, turns, three), done, next)
        b.begin(next)
        let grown = b.op(.Add, .I32, index, step)
        b.copy(index, grown)
        b.branch(b.op(.LtU, .I32, grown, limit), loop, done)
        b.begin(done)
        b.ret(total)
        runAlone(ref module)
        {
            discard optimizer.indices.run(function, ref optimizer.graph)
        }
    }
}

// The step of a counter is computed before the loop: it only grows once.
#test
{
    var module: IrModule
    var b     = start(ref module)
    let index = b.value(.I64)
    let turns = b.value(.I64)
    let total = b.value(.I64)
    let loop  = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    let one   = b.integer(.I64, 1)
    b.emit({op: .Const, type: .I64, dst: index, imm: 0})
    let grown = b.op(.Add, .I64, index, one)
    b.copy(turns, one)
    b.copy(total, 0)
    b.jump(loop)
    b.begin(loop)
    mix(ref b, total, index)
    b.copy(turns, b.op(.Add, .I64, turns, one))
    b.branch(b.op(.Eq, .I64, turns, b.integer(.I64, 9)), done, next)
    b.begin(next)
    b.copy(index, grown)
    b.branch(b.op(.LtS, .I64, index, b.integer(.I64, 3)), loop, done)
    b.begin(done)
    b.ret(total)
    runAlone(ref module)
    {
        discard optimizer.unroller.run(function, ref optimizer.graph)
    }
}

// Two ranges of integers that one bit separates, or almost.
#test
{
    func isIn(b: *IrWriter, first, last: s64)->u32
    {
        return b.op(.And, .I8, b.op(.LeU, .I64, b.integer(.I64, first), 0), b.op(.LeU, .I64, 0, b.integer(.I64, last)))
    }

    for first in 8_s64
    {
        for size in 5_s64
        {
            for distance in [2_s64, 3, 4, 8]
            {
                var module: IrModule
                var b = start(ref module)
                b.ret(b.op(.ExtendU, .I64, b.op(.Or, .I8, isIn(ref b, first, first + size), isIn(ref b, first + distance, first + distance + size))))
                optimizeModule(ref module)
                for value in 40_u64
                {
                    var interpreter = IrInterpreter{module: ref module}
                    let near        = cast(s64, value) - first
                    let isInside    = (near >= 0 and near <= size) or (near >= distance and near <= distance + size)
                    Swag.require(interpreter.run(0, [value, 0, 0, 0]) == cast(u64, isInside))
                }
            }
        }
    }
}

// The address of a variable, read back from memory, is no constant.
#test
{
    var module: IrModule
    var callee = IrWriter.start(ref module, "isValid", .I64, [.I64, .I64])
    let target = callee.op(.SlotAddress, .I64, callee.slot(8))
    let places = callee.op(.SlotAddress, .I64, callee.slot(16))
    let eight  = callee.integer(.I64, 8)
    callee.store(.I64, callee.op(.Add, .I64, places, callee.op(.And, .I64, 0, eight)), target)
    let found = callee.op(.Load, .I64, callee.op(.Add, .I64, places, callee.op(.And, .I64, 1, eight)))
    callee.ret(callee.op(.ExtendU, .I64, callee.op(.Ne, .I64, found, callee.integer(.I64, 0))))
    var b     = start(ref module)
    let given = b.integer(.I64, 8)
    b.ret(b.call(.Call, .I64, 0, [given, given]))
    Swag.require(isKept(module))
}

// A side that changes the condition itself.
#test
{
    var module: IrModule
    var b     = start(ref module)
    let test  = b.value(.I8)
    let value = b.value(.I64)
    let yes   = b.addBlock()
    let done  = b.addBlock()
    b.emit({op: .Ne, type: .I64, dst: test, a: 0, b: b.integer(.I64, 0)})
    b.copy(value, 1)
    b.branch(test, yes, done)
    b.begin(yes)
    b.emit({op: .Const, type: .I8, dst: test, imm: 0})
    b.copy(value, 2)
    b.jump(done)
    b.begin(done)
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, value, b.integer(.I64, 3)), b.op(.ExtendU, .I64, test)))
    runAlone(ref module)
    {
        discard optimizer.ifs.run(function, ref optimizer.graph)
    }
}

// `p != null and p.x ? a : b` reads nothing when the address is null.
#test
{
    var module: IrModule
    var b     = start(ref module)
    let value = b.value(.I64)
    let inner = b.addBlock()
    let yes   = b.addBlock()
    let no    = b.addBlock()
    let done  = b.addBlock()
    b.branch(b.op(.Ne, .I64, 0, b.integer(.I64, 0)), inner, no)
    b.begin(inner)
    b.branch(b.op(.Load, .I8, 0), yes, no)
    b.begin(yes)
    b.copy(value, 1)
    b.jump(done)
    b.begin(no)
    b.copy(value, 2)
    b.jump(done)
    b.begin(done)
    b.ret(value)
    optimizeModule(ref module)
    let main = ref module.functions[0]
    for ref inst in rangeOf(ref main.code, 0, main.blocks[0].count)
    {
        Swag.require(inst.op != .Load)
    }

    Swag.require(countOf(ref module, 0, .Load) == 1)
}

// The only float that lives across the calls also changes in the loop between them.
#test
{
    var module: IrModule
    var other = IrWriter.start(ref module, "other", .Void)
    other.ret(NoValue)
    other.function().isKept = true
    var b     = start(ref module)
    let value = b.value(.F64)
    let index = b.value(.I64)
    let loop  = b.addBlock()
    let done  = b.addBlock()
    b.emit({op: .IntToFloatS, type: .F64, dst: value, a: 0})
    b.copy(index, b.integer(.I64, 0))
    discard b.call(.Call, .Void, 0, [])
    b.jump(loop)
    b.begin(loop)
    b.emit({op: .MulF, type: .F64, dst: value, a: value, b: b.float(0.5)})
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtS, .I64, index, b.op(.And, .I64, 1, b.integer(.I64, 7))), loop, done)
    b.begin(done)
    discard b.call(.Call, .Void, 0, [])
    b.ret(b.op(.FloatToIntS, .I64, value))
    Swag.require(isKept(module))
}

// Both ways of a branch lead to the same block, which does not learn the condition.
#test
{
    var module: IrModule
    var b    = start(ref module)
    let next = b.addBlock()
    let test = b.op(.Ne, .I64, 0, b.integer(.I64, 0))
    b.branch(test, next, next)
    b.begin(next)
    b.ret(b.op(.ExtendU, .I64, test))
    runAlone(ref module)
    {
        optimizer.numberValues(ref module, function)
    }
}

// An operation that becomes one of a single operand forgets the other one, which can be the number of a value
// that is gone.
#test
{
    for way in 3
    {
        var module: IrModule
        var b     = start(ref module)
        let ones  = b.integer(.I64, -1)
        let value = way == 0 ? b.op(.Sub, .I64, b.integer(.I64, 0), 0) : b.op(way == 1 ? .Xor : .Mul, .I64, 0, ones)
        b.ret(value)
        optimizeModule(ref module, .Full)
        let inst = module.functions[0].code[0]
        Swag.require(inst.op == (way == 1 ? .Not : .Neg) and inst.b == NoValue)
    }
}

// The divisor ends with more zeros than the dividend has bits.
#test
{
    for zeros in 7 to 12
    {
        for op in [IrOp.DivU, .RemU]
        {
            var module: IrModule
            var b     = start(ref module)
            let small = b.op(.ExtendU, .I32, b.op(.Truncate, .I8, 0))
            b.ret(b.op(.ExtendU, .I64, b.op(op, .I32, small, b.integer(.I32, 3 << zeros))))
            Swag.require(isKept(module) and checkModule(ref module))
        }
    }
}

// Returns `value / 9` or `value % 9`, where the program is said to only read the result of a value of `width` bits.
private func dividedAs(b: *IrWriter, op: IrOp, value, width: u32)->u32
{
    let result = b.op(op, .I64, value, b.integer(.I64, 9))
    b.module.functions[b.index].code.backPtr().detail = width
    return result
}

// A division that comes earlier than in the source is wrong for the numbers that it was not for: another one that is right
// for all of them stays.
#test
{
    var module: IrModule
    var b     = start(ref module)
    let small = b.addBlock()
    let large = b.addBlock()
    let early = dividedAs(ref b, .DivU, 0, 4)
    b.branch(b.op(.LtU, .I64, 0, b.integer(.I64, 16)), small, large)
    b.begin(small)
    b.ret(early)
    b.begin(large)
    b.ret(dividedAs(ref b, .DivU, 0, 0))
    Swag.require(isKept(#move module))
}

// Half of what is never negative, or its rest, needs nothing for the sign.
#test
{
    for isPositive in [false, true]
    {
        var module: IrModule
        var b     = start(ref module)
        let value = isPositive ? b.op(.ShrU, .I64, 0, b.integer(.I64, 1)) : 0_u32
        let whole = b.op(.DivS, .I64, value, b.integer(.I64, 4))
        let rest  = b.op(.RemS, .I64, value, b.integer(.I64, 8))
        b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, whole, b.integer(.I64, 31)), rest))
        var source = module
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source))

        // `value >> 2` and `value & 7` are enough.
        Swag.require(countOf(ref module, 0, .ShrU) == (isPositive ? 1_u32 : 2) and countOf(ref module, 0, .Sub) == (isPositive ? 0_u32 : 1))
    }
}

// The rest of a division is only positive when the dividend is.
#test
{
    for isPositive in [false, true]
    {
        var module: IrModule
        var b        = start(ref module)
        let value    = isPositive ? b.op(.ShrU, .I64, 0, b.integer(.I64, 1)) : 0_u32
        let nine     = b.integer(.I64, 9)
        let quotient = b.op(.DivS, .I64, value, nine)
        let rest     = b.op(.DivS, .I64, b.op(.RemS, .I64, value, nine), b.integer(.I64, 3))
        b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, quotient, b.integer(.I64, 31)), rest))
        var source = module
        optimizeModule(ref module, .Full)
        let signed = countOf(ref module, 0, .DivS) + countOf(ref module, 0, .RemS)
        Swag.require(checkModule(ref module, ref source) and signed == (isPositive ? 0_u32 : 2), Format.toString("% signed divisions", signed).toString())
    }
}

// What a mask takes away is what the opposite mask keeps, for any mask.
#test
{
    for mask in [-8_s64, 7, 1, 0x5555]
    {
        for isSwapped in [false, true]
        {
            var module: IrModule
            var b      = start(ref module)
            let kept   = b.op(.And, .I64, 0, b.integer(.I64, mask))
            let result = isSwapped ? b.op(.Sub, .I64, kept, 0) : b.op(.Sub, .I64, 0, kept)
            b.ret(result)
            var source = module
            optimizeModule(ref module, .Full)
            Swag.require(checkModule(ref module, ref source))
            Swag.require(countOf(ref module, 0, .Sub) == (isSwapped ? 1_u32 : 0))
        }
    }
}

// Writes `table[index + added]` and `table[index]` for an index of 32 bits, below `limit` when the test is there, and at
// least zero when `isPositive`. Without them, the index wraps for some inputs.
private func addIndices(module: *IrModule, added: s64, isTested, isPositive: bool)
{
    var b      = start(module)
    let index  = b.op(.Truncate, .I32, 0)
    let inside = b.addBlock()
    let out    = b.addBlock()
    let test   = b.op(.LtS, .I32, index, b.op(.Truncate, .I32, 1))
    b.branch(isTested ? test : b.op(.Ne, .I32, index, b.integer(.I32, 77)), inside, out)
    b.begin(out)
    b.ret(b.integer(.I64, 3))
    b.begin(inside)
    if isPositive
    {
        let next = b.addBlock()
        b.branch(b.op(.LeS, .I32, b.integer(.I32, 0), index), next, out)
        b.begin(next)
    }

    let sum    = b.op(.Add, .I32, index, b.integer(.I32, added))
    let first  = b.op(.ExtendS, .I64, sum)
    let second = b.op(.ExtendS, .I64, index)
    b.ret(b.op(.Xor, .I64, b.op(.Mul, .I64, first, b.integer(.I64, 31)), second))
}

// A constant is added after the extension only when the sum of 32 bits cannot wrap.
#test
{
    for added in [1_s64, 2, -1]
    {
        for isTested in [false, true]
        {
            for isPositive in [false, true]
            {
                var module: IrModule
                addIndices(ref module, added, isTested, isPositive)
                Swag.require(verifyModule(ref module).isValid())
                var source = module
                optimizeModule(ref module, .Full)
                for x in [0_u64, 1, 5, 0x7FFF_FFFE, 0x7FFF_FFFF, 0x8000_0000, 0x8000_0001, 0xFFFF_FFFF]
                {
                    for y in [0_u64, 6, 0x7FFF_FFFF, 0x8000_0000]
                    {
                        var interpreter: Interpreter
                        requireLoaded(ref interpreter, ref source)
                        let wanted = interpreter.call(0, [x, y, 0, 0]).value
                        requireLoaded(ref interpreter, ref module)
                        Swag.require(interpreter.call(0, [x, y, 0, 0]).value == wanted)
                    }
                }

                // `index < limit` leaves room for one, and `index >= 0` for a decrease.
                var narrow: u32
                for ref inst in module.functions[0].code where inst.op == .Add and inst.type == .I32
                {
                    narrow += 1
                }

                let isExact = added == 1 ? isTested : added < 0 and isPositive
                Swag.require((narrow == 0) == isExact and checkModule(ref module, ref source), Format.toString("% % %", added, isTested, isPositive).toString())
                Swag.require(countOf(ref module, 0, .ExtendS) == 0 or not isPositive or not isExact)
            }
        }
    }
}
