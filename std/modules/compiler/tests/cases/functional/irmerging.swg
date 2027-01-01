#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
private alias Fill = func(*u64, *u64, u64)->void

// What happens to a variable of 80 bytes that is filled, then copied.
private enum Shape
{
    // To the memory of the result.
    Returned          // Then the function ends
    ReturnedTwice     // On two paths
    OtherPath         // Another path gives something else
    ReadAfter         // The result changes, then the variable is read
    WriteAfter        // The variable changes after the copy
    WriteBefore       // The result is written before the copy, and the variable after
    Shown             // A function got the address of the variable before
    CallAfter         // It also changes the variable after the copy

    // To another variable, which changes afterward.
    Moved
    MovedInLoop     // At each turn
    GivenAfter      // A function gets the address of the target after the copy
    TargetRead      // The target is read while the variable is filled
    TargetGiven     // A function that knows the address of the target reads it then
    Carried         // A turn reads what the previous one left in the variable
}

// Tells whether the copy must stay.
private func isKept(shape: Shape)->bool
{
    switch shape
    {
    case .ReadAfter, .WriteAfter, .WriteBefore, .Shown,
         .CallAfter, .TargetRead, .TargetGiven, .Carried:
        return true

    default: return false
    }
}

private const Size  = 80_u64
private const Count = Size / 8

// Writes `keep(address, holder)`, which writes the address at `holder`, and `change(holder)`, which adds one to the
// first integer at the address that it finds there.
private func addKeepers(module: *IrModule)
{
    var keep = IrWriter.start(module, "keep", .Void, [.I64, .I64])
    keep.store(.I64, 1, 0)
    keep.emit({op: .Return, type: .Void, dst: NoValue})
    var change  = IrWriter.start(module, "change", .Void, [.I64])
    let address = change.op(.Load, .I64, 0)
    change.store(.I64, address, change.op(.Add, .I64, change.op(.Load, .I64, address), change.integer(.I64, 1)))
    change.emit({op: .Return, type: .Void, dst: NoValue})
    for ref function in module.functions
    {
        function.isKept = true
    }
}

// Writes `run(result, memory, index)` for `shape`. The index, which only the caller knows, keeps the variables in memory.
private func buildShape(module: *IrModule, shape: Shape)
{
    addKeepers(module)
    var b = IrWriter.start(module, "run", .Void, [.I64, .I64, .I64])
    module.functions[2].hasNewResult = true
    let source = b.op(.SlotAddress, .I64, b.slot(cast(u32, Size)))
    let target = b.op(.SlotAddress, .I64, b.slot(cast(u32, Size)))
    let holder = b.op(.Add, .I64, 1, b.integer(.I64, cast(s64, Size)))
    let step   = b.op(.Mul, .I64, 2, b.integer(.I64, 8))
    let one    = b.op(.Add, .I64, source, step)
    let same   = b.op(.Add, .I64, target, step)
    let toEnd  = IrInst{op: .MemCopy, dst: NoValue, a: 0, b: source, imm: Size}
    let across = IrInst{op: .MemCopy, dst: NoValue, a: target, b: source, imm: Size}
    let finish = IrInst{op: .Return, type: .Void, dst: NoValue}
    let first  = b.op(.Load, .I64, 1)

    b.emit({op: .MemZero, dst: NoValue, a: target, imm: Size})
    if shape == .TargetGiven
    {
        discard b.call(.Call, .Void, 0, [target, holder])
    }

    if shape < .Moved
    {
        b.emit({op: .MemZero, dst: NoValue, a: source, imm: Size})
        b.store(.I64, one, first)
        if shape == .Shown or shape == .CallAfter
        {
            discard b.call(.Call, .Void, 0, [source, holder])
            discard b.call(.Call, .Void, 1, [holder])
        }

        if shape == .WriteBefore
        {
            b.store(.I64, b.op(.Add, .I64, 0, step), b.integer(.I64, 5))
            b.store(.I64, source, b.integer(.I64, 6))
        }

        if shape == .ReturnedTwice or shape == .OtherPath
        {
            let yes = b.addBlock()
            let no  = b.addBlock()
            b.branch(b.op(.LtU, .I64, first, b.integer(.I64, 50)), yes, no)
            b.begin(yes)
            b.emit(shape == .OtherPath ? {op: .MemCopy, dst: NoValue, a: 0, b: 1, imm: Size} : toEnd)
            b.emit(finish)
            b.begin(no)
            b.store(.I64, one, b.integer(.I64, 8))
        }

        b.emit(toEnd)
        switch shape
        {
        case .ReadAfter:

            // Half of it, since the whole is known from the store.
            b.store(.I64, b.op(.Add, .I64, 0, step), b.integer(.I64, 5))
            b.store(.I64, 1, b.op(.ExtendU, .I64, b.op(.Load, .I32, one)))

        case .WriteAfter:
            b.store(.I64, one, b.integer(.I64, 5))
            b.store(.I64, 1, b.op(.Load, .I64, source))

        case .CallAfter:
            discard b.call(.Call, .Void, 1, [holder])

        default:
            break
        }

        b.emit(finish)
        return
    }

    // At each turn, fill the source, copy it, then change the target and read it. The index is the number of turns less one.
    let sum  = b.value(.I64)
    let turn = b.value(.I64)
    let loop = b.addBlock()
    let done = b.addBlock()
    b.copy(sum, b.integer(.I64, 0))
    b.copy(turn, b.integer(.I64, 0))
    if shape == .Carried
    {
        b.emit({op: .MemZero, dst: NoValue, a: source, imm: Size})
    }

    b.jump(loop)
    b.begin(loop)
    if shape == .Carried
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, one)))
    }

    b.emit({op: .MemZero, dst: NoValue, a: source, imm: Size})
    if shape == .TargetRead
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, same)))
    }

    if shape == .TargetGiven
    {
        discard b.call(.Call, .Void, 1, [holder])
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, b.op(.Load, .I64, holder))))
    }

    b.store(.I64, one, b.op(.Add, .I64, turn, first))
    b.emit(across)
    b.store(.I64, target, b.op(.Add, .I64, b.op(.Load, .I64, same), b.integer(.I64, 3)))
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 3)), b.op(.Load, .I64, same)))
    b.copy(turn, b.op(.Add, .I64, turn, b.integer(.I64, 1)))
    b.branch(b.op(.LeU, .I64, turn, shape == .Moved or shape == .GivenAfter ? b.integer(.I64, 0) : 2), loop, done)
    b.begin(done)
    if shape == .GivenAfter
    {
        discard b.call(.Call, .Void, 0, [target, holder])
        discard b.call(.Call, .Void, 1, [holder])
    }

    b.emit({op: .MemCopy, dst: NoValue, a: 0, b: 1, imm: Size})
    b.store(.I64, 0, b.op(.Add, .I64, sum, b.op(.Load, .I64, target)))
    b.emit(finish)
}

// Runs `module` on known memory, and returns the memory of the result followed by the other one, without the address
// that `keep` writes.
private func runShape(module: *const IrModule, index: u64)->[Count * 2] u64
{
    var result: #returntype
    var memory: [Count + 1] u64
    for i in Count
    {
        result[i] = 1000 + i
        memory[i] = 40 + i * 20 * index
    }

    let program = expect JitProgram.compile(module)
    var run: Fill
    #[Swag.Trusted("buildShape emits run with the Fill signature and C calling convention")]
    {
        run = cast(Fill, program.address(2))
    }

    run(ref result[0], ref memory[0], index)
    for i in Count
    {
        result[Count + i] = memory[i]
    }

    return result
}

// A variable becomes the place where it is copied, unless something tells them apart.
#test
{
    for shape in Shape
    {
        var plain: IrModule
        buildShape(ref plain, shape)
        requireValid(ref plain)
        var module = plain
        optimizeModule(ref module)
        let copies = countOf(ref module, 2, .MemCopy)
        let others = shape == .OtherPath or shape >= .Moved ? 1_u64 : 0     // What comes from the other memory
        Swag.require((copies > others) == isKept(shape), Format.toString("% %", shape, copies).toString())
        for index in [0_u64, 3, 9]
        {
            Swag.require(runShape(ref module, index) == runShape(ref plain, index), Format.toString("% %", shape, index).toString())
        }
    }
}

// A conditional expression computes its destination in each arm. The address itself may have several definitions.
#test
{
    enum Arm { Same, Different, Parameter, LaterWrite, Exposed }
    for arm in Arm
    {
        var plain: IrModule
        addKeepers(ref plain)
        var b = IrWriter.start(ref plain, "choose", .Void, [.I64, .I64, .I64])
        plain.functions[2].hasNewResult = true
        let first = b.slot(cast(u32, Size))
        let other = arm == .Different ? b.slot(cast(u32, Size)) : first
        let value = b.value(.I64)
        let yes   = b.addBlock()
        let no    = b.addBlock()
        let done  = b.addBlock()
        b.branch(b.op(.Eq, .I64, 2, b.integer(.I64, 0)), yes, no)
        b.begin(yes)
        b.emit({op: .SlotAddress, type: .I64, dst: value, a: first})
        b.emit({op: .MemCopy, dst: NoValue, a: value, b: 1, imm: Size})
        b.jump(done)
        b.begin(no)
        if arm == .Parameter
        {
            b.copy(value, 1)
        }
        else
        {
            b.emit({op: .SlotAddress, type: .I64, dst: value, a: other})
        }

        b.emit({op: .MemZero, dst: NoValue, a: value, imm: Size})
        b.jump(done)
        b.begin(done)
        if arm == .Exposed
        {
            discard b.call(.Call, .Void, 0, [value, b.op(.Add, .I64, 1, b.integer(.I64, cast(s64, Size)))])
        }

        b.emit({op: .MemCopy, dst: NoValue, a: 0, b: value, imm: Size})
        if arm == .LaterWrite
        {
            b.store(.I64, value, b.integer(.I64, 11))
            b.store(.I64, 1, b.op(.Load, .I64, value))
        }

        b.emit({op: .Return, dst: NoValue})
        Swag.require(verifyModule(ref plain).isValid())
        var module = plain
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 2, .MemCopy) == (arm == .Same ? 1 : 2), printModule(ref module).toString())
        for index in [0_u64, 1]
        {
            Swag.require(runShape(ref module, index) == runShape(ref plain, index))
        }
    }
}

// A call can fill the result before the choice of returning it or clearing it. A read at the join needs its own slot.
#test
{
    for readsAgain in [false, true]
    {
        var plain: IrModule
        addKeepers(ref plain)
        var b = IrWriter.start(ref plain, "choose", .Void, [.I64, .I64, .I64])
        plain.functions[2].hasNewResult = true
        let made   = b.op(.SlotAddress, .I64, b.slot(cast(u32, Size)))
        let slot   = b.slot(cast(u32, Size))
        let result = b.value(.I64)
        let yes    = b.addBlock()
        let no     = b.addBlock()
        let done   = b.addBlock()
        discard b.call(.Call, .Void, 3, [made, 1])
        b.branch(b.op(.Eq, .I64, 2, b.integer(.I64, 0)), yes, no)
        b.begin(yes)
        b.emit({op: .SlotAddress, type: .I64, dst: result, a: slot})
        b.emit({op: .MemCopy, dst: NoValue, a: result, b: made, imm: Size})
        b.jump(done)
        b.begin(no)
        b.emit({op: .SlotAddress, type: .I64, dst: result, a: slot})
        b.emit({op: .MemZero, dst: NoValue, a: result, imm: Size})
        b.jump(done)
        b.begin(done)
        b.emit({op: .MemCopy, dst: NoValue, a: 0, b: result, imm: Size})
        if readsAgain
        {
            b.store(.I64, 1, b.op(.Load, .I64, made))
        }

        b.emit({op: .Return, dst: NoValue})
        b = IrWriter.start(ref plain, "make", .Void, [.I64, .I64])
        plain.functions[3].isKept       = true
        plain.functions[3].hasNewResult = true
        b.emit({op: .MemCopy, dst: NoValue, a: 0, b: 1, imm: Size})
        b.emit({op: .Return, dst: NoValue})
        Swag.require(verifyModule(ref plain).isValid())
        var module = plain
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 2, .MemCopy) == (readsAgain ? 1 : 0), printModule(ref module).toString())
        for index in [0_u64, 1]
        {
            Swag.require(runShape(ref module, index) == runShape(ref plain, index))
        }
    }
}
