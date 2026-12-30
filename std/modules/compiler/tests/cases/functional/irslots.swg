#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Returns how many bytes of the frame the stack variables of function `index` take after they share places.
private func sizeAfter(module: *IrModule, index = 0_u64)->u64
{
    shareSlots(module, 1)
    let state = verifyModule(module)
    Swag.require(state.isValid(), state.message.toString())
    return countSlotBytes(module, index)
}

private func countSlotBytes(module: *const IrModule, index = 0_u64)->u64
{
    var size = 0_u64
    for slot in module.functions[index].slots
    {
        size += slot.size
    }

    return size
}

// Writes `value` in a new stack variable. Returns its address.
private func addVariable(b: *IrWriter, value: u32, size = 8_u32)->u32
{
    let address = b.op(.SlotAddress, .I64, b.slot(size))
    b.store(.I64, address, value)
    return address
}

// Adds a function that gives what its parameter points to, plus one, after it writes `written` there.
private func addAccess(module: *IrModule, isWritten: bool)->u32
{
    var b     = IrWriter.start(module, "access", .I64, [.I64])
    let value = b.op(.Load, .I64, 0)
    if isWritten
    {
        b.store(.I64, 0, b.integer(.I64, 5))
    }

    b.ret(b.op(.Add, .I64, value, b.integer(.I64, 1)))
    b.function().isKept = true
    return b.index
}

private func requireResult(module: *const IrModule, a: u64, expected: u64) { requireResult(module, [a, 0], expected) }

private func requireResult(module: *const IrModule, arguments: [2] u64, expected: u64)
{
    var interpreter: Interpreter
    requireLoaded(ref interpreter, module)
    let result = interpreter.call(0, arguments)
    Swag.require(result.status == .Finished and result.value == expected)
}

// Two variables that never hold something at the same time are in one place, which is large enough for both.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let first = b.op(.Load, .I64, addVariable(ref b, 0))
    let next  = addVariable(ref b, b.op(.Add, .I64, first, b.integer(.I64, 2)), 24)
    b.ret(b.op(.Load, .I64, next))
    Swag.require(sizeAfter(ref module) == 24)
    requireResult(ref module, 40, 42)
}

// A variable that is read after the other one is written stays apart.
#test
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let first  = addVariable(ref b, 0)
    let second = addVariable(ref b, b.integer(.I64, 2))
    b.ret(b.op(.Sub, .I64, b.op(.Load, .I64, first), b.op(.Load, .I64, second)))
    Swag.require(sizeAfter(ref module) == 16)
    requireResult(ref module, 40, 38)
}

// Two variables whose addresses are compared stay apart, even when nothing reads them any more.
#test
{
    for op in [IrOp.Eq, .Ne, .LtU]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "main", .I8, [.I64, .I64])
        let first  = addVariable(ref b, 0)
        let second = addVariable(ref b, 1)
        b.ret(b.op(op, .I64, first, second))
        Swag.require(sizeAfter(ref module) == 16)
    }
}

// Half of a variable is not all of it: what the other half holds is still needed.
#test
{
    for isWhole in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
        let first = addVariable(ref b, 0, 16)
        b.store(.I64, first, 0, 8)
        let half   = b.op(.Load, .I64, first)
        let second = addVariable(ref b, half)
        let kept   = b.op(.Load, .I64, second)
        b.store(.I64, first, kept)
        if isWhole
        {
            b.store(.I64, first, kept, 8)
        }

        b.ret(b.op(.Load, .I64, first, imm: 8))
        Swag.require(sizeAfter(ref module) == (isWhole ? 16_u64 : 24_u64))
        requireResult(ref module, 7, 7)
    }
}

// A function that only reads or writes what it receives keeps nothing, but one that stores the address or returns it can.
#test
{
    for kind in 4
    {
        var module: IrModule
        module.data.resize(16)
        var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
        let first = addVariable(ref b, 0)
        let value = b.call(.Call, .I64, 1, [first])
        let other = addVariable(ref b, b.integer(.I64, 9))
        b.ret(b.op(.Add, .I64, value, b.op(.Load, .I64, other)))
        if kind < 2
        {
            discard addAccess(ref module, kind == 1)
        }
        else
        {
            var c = IrWriter.start(ref module, "keep", .I64, [.I64])
            if kind == 2
            {
                c.store(.I64, c.op(.GlobalAddress, .I64, imm: 8), 0)
                c.ret(c.integer(.I64, 0))
            }
            else
            {
                c.ret(c.op(.Add, .I64, 0, c.integer(.I64, 1)))
            }
        }

        Swag.require(sizeAfter(ref module) == (kind < 2 ? 8_u64 : 16_u64))
        if kind < 2
        {
            requireResult(ref module, 40, 50)
        }
    }
}

// The functions that call each other keep what one of them keeps.
#test
{
    for isKept in [false, true]
    {
        var module: IrModule
        module.data.resize(16)
        var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
        let first = addVariable(ref b, 0)
        let value = b.call(.Call, .I64, 1, [first])
        let other = addVariable(ref b, b.integer(.I64, 9))
        b.ret(b.op(.Add, .I64, value, b.op(.Load, .I64, other)))
        for i in 2_u32
        {
            var c   = IrWriter.start(ref module, i == 0 ? "even" : "odd", .I64, [.I64])
            let yes = c.addBlock()
            let no  = c.addBlock()
            let old = c.op(.Load, .I64, 0)
            c.branch(c.op(.Eq, .I64, old, c.integer(.I64, 0)), yes, no)
            c.begin(yes)
            if isKept and i == 1
            {
                c.store(.I64, c.op(.GlobalAddress, .I64, imm: 8), 0)
            }

            c.ret(old)
            c.begin(no)
            c.store(.I64, 0, c.op(.Sub, .I64, old, c.integer(.I64, 1)))
            c.ret(c.call(.Call, .I64, 2 - i, [0]))
        }

        Swag.require(sizeAfter(ref module) == (isKept ? 16_u64 : 8_u64))
        requireResult(ref module, 5, 9)
    }
}

// An address in memory leads to its variable for as long as the function runs, and a choice between two addresses to both.
#test
{
    for isChosen in [false, true]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
        let first  = addVariable(ref b, 0)
        let second = isChosen ? addVariable(ref b, 1) : NoValue
        let holder = addVariable(ref b, isChosen ? b.op(.Select, .I64, first, second, b.op(.Eq, .I64, 0, 1)) : first)
        let direct = isChosen ? b.op(.Select, .I64, first, second, b.op(.Eq, .I64, 0, 1)) : b.op(.Load, .I64, holder)
        let other  = addVariable(ref b, b.integer(.I64, 100))
        let value  = b.op(.Load, .I64, other)
        b.ret(b.op(.Add, .I64, b.op(.Load, .I64, direct), value))
        shareSlots(ref module, 1)
        requireResult(ref module, 7, isChosen ? 100 : 107)
    }
}

// What a turn of a loop leaves for the next one is not lost.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let total = addVariable(ref b, b.integer(.I64, 0))
    let i     = b.value(.I64)
    b.copy(i, b.integer(.I64, 0))
    let loop = b.addBlock()
    let end  = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let turn = addVariable(ref b, b.op(.Add, .I64, b.op(.Load, .I64, total), i))
    b.store(.I64, total, b.op(.Load, .I64, turn))
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, 0), loop, end)
    b.begin(end)
    b.ret(b.op(.Load, .I64, total))

    // `total` is dead between its last read and its write, so one place is enough.
    Swag.require(sizeAfter(ref module) == 8)
    requireResult(ref module, 5, 10)
}

// Random programs do the same thing.
#test
{
    for seed in 400_u64
    {
        for level in [OptimizationLevel.None, .Fast, .Full]
        {
            Swag.require(checkRandomModule(seed, level, true), Format.toString("seed %", seed).toString())
        }
    }
}

// Writes the exchange of two structures of `size` bytes in `first`, and returns its first word less the one of the other.
private func addExchange(module: *IrModule, size: u32, access: u32)
{
    var b      = IrWriter.start(module, "main", .I64, [.I64, .I64])
    let first  = addVariable(ref b, 0, 32)
    let second = addVariable(ref b, 1, 32)
    for i in 1_u64 until 4
    {
        b.store(.I64, first, b.op(.Mul, .I64, 0, b.integer(.I64, cast(s64, i) * 7)), i * 8)
        b.store(.I64, second, b.op(.Mul, .I64, 1, b.integer(.I64, cast(s64, i) * 13)), i * 8)
    }

    let slot = b.slot(size, 16)
    var kept = b.op(.SlotAddress, .I64, slot)
    let copy = func|ref b, size|(target, source: u32) { b.emit(IrInst{op: .MemCopy, dst: NoValue, a: target, b: source, imm: size}) }
    copy(kept, first)
    if access == 1
    {
        // One field of the variable is written.
        b.store(.I32, kept, b.op(.Truncate, .I32, 1))
    }
    else if access == 2
    {
        // Only a part of it is copied.
        b.emit(IrInst{op: .MemCopy, dst: NoValue, a: kept, b: second, imm: size / 2})
    }
    else if access == 4
    {
        // The entire copy goes through another private slot and crosses a block boundary.
        let other = b.op(.SlotAddress, .I64, b.slot(size, 16))
        copy(other, kept)
        kept = other
        let next = b.addBlock()
        b.jump(next)
        b.begin(next)
    }

    var sum = b.integer(.I64, 0)
    if access >= 5
    {
        // A read at the start of the carried word can use its low bits.
        // Another offset still needs the original storage.
        let type = access == 5 ? IrType.I8 : .I32
        let key  = b.op(.Load, type, kept, imm: access == 7 ? 1 : 0)
        sum = b.op(.ExtendU, .I64, key)
    }

    copy(first, second)
    copy(second, access == 3 ? b.op(.SlotAddress, .I64, slot) : kept)
    for i in 4_u64
    {
        let part = b.op(.Sub, .I64, b.op(.Load, .I64, first, imm: i * 8), b.op(.Mul, .I64, b.op(.Load, .I64, second, imm: i * 8), b.integer(.I64, 3)))
        sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), part)
    }

    b.ret(sum)
}

// What only goes from one place to another needs no stack variable, when it fits in a few registers.
#test
{
    for size in [4_u32, 7, 8, 12, 16, 20, 24, 28, 32]
    {
        for access in 8_u32 where access != 7 or size > 4
        {
            var module: IrModule
            addExchange(ref module, size, access)
            Swag.require(verifyModule(ref module).isValid())
            var source = module
            carryCopies(ref module, 1)
            Swag.require(verifyModule(ref module).isValid())
            let prefix    = (access == 5 or access == 6) and size < 16
            let isCarried = size % 4 == 0 and (access == 0 or access == 3 or access == 4 or prefix)
            let bytes     = access == 4 ? 2 * size : size
            Swag.require(countSlotBytes(ref module) == 64 + (isCarried ? 0_u64 : bytes), Format.toString("size % access %", size, access).toString())
            for value in [0_u64, 1, 0x1234_5678_9ABC_DEF0]
            {
                var interpreter: Interpreter
                requireLoaded(ref interpreter, ref source)
                let wanted = interpreter.call(0, [value, value * #wrap 77 + #wrap 5])
                requireResult(ref module, [value, value * #wrap 77 + #wrap 5], wanted.value)
            }
        }
    }
}

// An unaligned record can go straight from a load to its destination.
// The first field still describes the old record when its address or
// its contents change before the copy.
private func addReadAndCopy(module: *IrModule, type: IrType, change: u32)
{
    var b      = IrWriter.start(module, "copy", .I64, [.I64, .I64, .I64, .I64])
    let memory = b.op(.SlotAddress, .I64, b.slot(32, 8))
    let source = b.value(.I64)
    let target = b.op(.Add, .I64, memory, b.integer(.I64, 17))
    b.copy(source, b.op(.Add, .I64, memory, b.integer(.I64, 1)))
    b.store(.I64, memory, 0, 1)
    b.store(.I64, memory, 1, 9)
    b.store(.I64, target, 2)
    let shift = b.integer(type, 8)
    var key   = b.op(.Load, type, source)
    if change == 1
    {
        b.store(.I64, memory, 3, 1)
    }
    else if change == 2
    {
        b.copy(source, b.op(.Add, .I64, memory, b.integer(.I64, 9)))
    }
    else if change == 3
    {
        key = b.op(.ShrU, type, key, shift)
    }

    b.emit(IrInst{op: .MemCopy, dst: NoValue, a: target, b: source, imm: 2 * sizeOf(type)})
    let next = b.addBlock()
    b.jump(next)
    b.begin(next)
    b.ret(b.op(.Xor, .I64, b.op(.ExtendU, .I64, key), b.op(.Load, .I64, target)))
}

#test
{
    for type in [IrType.I8, .I16, .I32]
    {
        for change in 4_u32 where change != 3 or type != .I8
        {
            var source: IrModule
            addReadAndCopy(ref source, type, change)
            var module = source
            carryCopies(ref module, 1)
            Swag.require(verifyModule(ref module).isValid())
            var kept = false
            for inst in module.functions[0].code where inst.op == .MemCopy
            {
                kept = true
            }

            Swag.require(kept == (change != 0))
            Swag.require(checkModule(ref module, ref source))
        }
    }
}
