#global private

using Core

// Adds a loop on two floats, that both are used at each turn. One turn out of four also makes `calls` calls,
// or every turn does when `isHot`.
func addCallingLoop(module: *IrModule, calls: u32, isHot: bool)
{
    var b    = IrWriter.start(module, "loops", .I64, [.I64, .I64])
    let head = b.addBlock()
    let rare = b.addBlock()
    let next = b.addBlock()
    let end  = b.addBlock()
    let i    = b.value(.I64)
    let sum  = b.value(.F64)
    let step = b.op(.IntToFloatS, .F64, b.op(.And, .I64, 1, b.integer(.I64, 7)))
    let last = b.op(.And, .I64, 0, b.integer(.I64, 15))
    b.copy(sum, step)
    b.copy(i, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    for _ in isHot ? 0_u32 : 4
    {
        b.copy(sum, b.op(.AddF, .F64, b.op(.MulF, .F64, sum, step), step))
    }

    if isHot
    {
        b.jump(rare)
    }
    else
    {
        let turn = b.op(.And, .I64, i, b.integer(.I64, 3))
        b.branch(b.op(.Eq, .I64, turn, b.integer(.I64, 0)), rare, next)
    }

    b.begin(rare)
    for _ in calls
    {
        discard b.call(.Call, .I64, 0, [i])
    }

    b.jump(next)
    b.begin(next)
    b.copy(sum, b.op(.SubF, .F64, sum, step))
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, last), head, end)
    b.begin(end)
    b.ret(b.op(.BitCast, .I64, sum))
}

// A float has a register in a loop that seldom calls something. It goes to the stack before the first of
// several calls and comes back after the last one.
#test
{
    for calls in 1_u32 until 4
    {
        // One call for a few accesses costs about as much as the accesses.
        for isHot in [false, true] where not isHot or calls > 1
        {
            var module: IrModule
            var b = IrWriter.start(ref module, "work", .I64, [.I64])
            b.ret(b.op(.Mul, .I64, 0, 0))
            module.functions[0].isKept = true
            addCallingLoop(ref module, calls, isHot)
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

            var body:      X64.Body
            var allocator: X64.Allocator
            let abi = X64.abiOf(.SystemV)
            body.build(ref module, 1)
            allocator.run(ref module, 1, ref body, ref abi, ref abi)
            var stores, loads: u32
            for ref move in allocator.moves
            {
                stores += move.isStore ? 1 : 0
                loads  += move.isLoad ? 1 : 0
            }

            let saved = cast(u32, allocator.saved.count)
            Swag.require(isHot ? saved == 0 : saved == 2, Format.toString("% % %", calls, isHot, saved).toString())
            Swag.require(stores == saved and loads == saved)
            Swag.require(checkModule(ref module))
        }
    }
}

// The sum of what a call returns at each turn stays on the stack: writing it before each of the two calls of
// the loop, and reading it back, costs more than adding to it there.
#test
{
    var module: IrModule
    var b = IrWriter.start(ref module, "work", .F64, [.I64])
    b.ret(b.op(.BitCast, .F64, b.op(.Add, .I64, 0, b.integer(.I64, 0x3FF0_0000_0000_0000))))
    module.functions[0].isKept = true

    b = IrWriter.start(ref module, "total", .I64, [.I64])
    let head = b.addBlock()
    let rare = b.addBlock()
    let next = b.addBlock()
    let end  = b.addBlock()
    let i    = b.value(.I64)
    let sum  = b.value(.F64)
    b.copy(sum, b.float(0))
    b.copy(i, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    let more = b.op(.AddF, .F64, sum, b.call(.Call, .F64, 0, [i]))
    b.copy(sum, more)
    b.branch(b.op(.Eq, .I64, b.op(.And, .I64, i, b.integer(.I64, 7)), b.integer(.I64, 0)), rare, next)
    b.begin(rare)
    discard b.call(.Call, .F64, 0, [i])
    b.jump(next)
    b.begin(next)
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, b.integer(.I64, 100)), head, end)
    b.begin(end)
    b.ret(b.op(.BitCast, .I64, more))
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

    var body:      X64.Body
    var allocator: X64.Allocator
    let abi = X64.abiOf(.SystemV)
    body.build(ref module, 1)
    allocator.run(ref module, 1, ref body, ref abi, ref abi)
    Swag.require(allocator.saved.isEmpty() and allocator.moves.isEmpty())
    Swag.require(checkModule(ref module))
}

// A function that keeps many values over its calls restores their registers in one place, whatever its number of
// returns, when they are rare. One that runs often does it on its own, which spares a jump.
#test
{
    const Kept = 6_u32
    for isRare in [false, true]
    {
        var rows: Array!{u64}
        for exits in [2_u32, 3, 6]
        {
            var module: IrModule
            var b = IrWriter.start(ref module, "work", .I64, [.I64])
            b.ret(b.op(.Mul, .I64, 0, 0))
            module.functions[0].isKept = true

            b = IrWriter.start(ref module, "exits", .I64, [.I64, .I64])
            var values: [Kept] u32
            for i in Kept
            {
                values[i] = b.call(.Call, .I64, 0, [b.op(.Add, .I64, 0, b.integer(.I64, i))])
            }

            for i in isRare ? 5_u32 : 0
            {
                let other = b.addBlock()
                let next  = b.addBlock()
                b.branch(b.op(.LtU, .I64, values[i], b.integer(.I64, 1000 + i)), next, other)
                b.begin(other)
                b.trap(.Unreachable)
                b.begin(next)
            }

            for exit in exits
            {
                let leave = b.addBlock()
                let next  = b.addBlock()
                b.branch(b.op(.Eq, .I64, b.op(.And, .I64, 1, b.integer(.I64, 7)), b.integer(.I64, exit)), leave, next)
                b.begin(leave)
                var result = b.call(.Call, .I64, 0, [b.integer(.I64, exit)])
                for value in values
                {
                    result = b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 31)), value)
                }

                b.ret(result)
                b.begin(next)
            }

            b.trap(.Unreachable)
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
            Swag.require(checkModule(ref module), Format.toString("% returns", exits).toString())

            var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
            emitter.begin()
            emitter.emit(1)
            rows.add(emitter.map.frames.count)
        }

        Swag.require(rows[0] >= Kept and (rows[1] == rows[0]) == isRare and (rows[2] == rows[0]) == isRare, Format.toString("% % %", rows[0], rows[1], rows[2]).toString())
    }
}

// Values that live across a call made once in a while leave the registers that survive it: saving them there costs less than
// saving these registers at each run. A call made each time keeps them.
#test
{
    for isRare in [true, false]
    {
        var module: IrModule
        var w = IrWriter.start(ref module, "work", .I64, [.I64])
        w.ret(w.op(.Mul, .I64, 0, 0))
        module.functions[0].isKept = true

        var b    = IrWriter.start(ref module, "guarded", .I64, [.I64, .I64, .I64, .I64])
        let rare = b.addBlock()
        let end  = b.addBlock()
        let sum  = b.value(.I64)
        b.copy(sum, 3)
        if isRare
        {
            b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 100)), rare, end)
        }
        else
        {
            b.jump(rare)
        }

        b.begin(rare)
        b.copy(sum, b.call(.Call, .I64, 0, [2]))
        b.jump(end)
        b.begin(end)
        b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, b.op(.Xor, .I64, 0, sum), 1), 0))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

        var body:      X64.Body
        var allocator: X64.Allocator
        let abi = X64.abiOf(.SystemV)
        body.build(ref module, 1)
        allocator.run(ref module, 1, ref body, ref abi, ref abi)
        Swag.require((allocator.used & abi.calleeSaved == 0) == isRare)
        Swag.require(allocator.saved.isEmpty() == not isRare)
        Swag.require(checkModule(ref module))
    }
}

// A single integer across a call can use the push that aligns the stack on System V.
#test
{
    var module: IrModule
    var b = IrWriter.start(ref module, "work", .I64, [.I64])
    b.ret(b.op(.Mul, .I64, 0, 0))
    module.functions[0].isKept = true

    b = IrWriter.start(ref module, "plus", .I64, [.I64, .I64, .I64, .I64])
    let square = b.call(.Call, .I64, 0, [0])
    b.ret(b.op(.Add, .I64, square, 1))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(checkModule(ref module))

    for kind in [X64.AbiKind.SystemV, X64.AbiKind.Windows]
    {
        var body:      X64.Body
        var allocator: X64.Allocator
        let abi = X64.abiOf(kind)
        body.build(ref module, 1)
        allocator.run(ref module, 1, ref body, ref abi, ref abi)
        Swag.require(allocator.spillCount == (kind == .SystemV ? 0 : 1))
        Swag.require(Math.countOnes(allocator.used & abi.calleeSaved) == (kind == .SystemV ? 1 : 0))
    }
}

private func keyOfCaller(module: *const IrModule)->u64
{
    var names:  X64.PieceNames
    var pieces: X64.KeptPieces
    let emitter = X64.Emitter{module: module, abi: X64.abiOf(.SystemV)}
    names.start(module)
    return pieces.keyOf(ref emitter, 1, ref names)
}

// A direct call can leave a sum in a register. Give the callee enough live values to need that register itself.
#test
{
    var module: IrModule
    var b = IrWriter.start(ref module, "sum", .F64, [.I64])
    var terms: [14] u32
    for ref term, i in terms
    {
        deref term = b.op(.IntToFloatS, .F64, b.op(.Add, .I64, 0, b.integer(.I64, i)))
    }

    var total = terms[0]
    for i in 1 until terms.count
    {
        total = b.op(.AddF, .F64, total, terms[i])
    }

    b.ret(total)
    module.functions[0].isKept  = true
    module.functions[0].isLocal = true
    b = IrWriter.start(ref module, "more", .I64, [.I64, .I64, .I64, .I64])
    let held = b.op(.IntToFloatS, .F64, 1)
    let more = b.call(.Call, .F64, 0, [0])
    b.ret(b.op(.BitCast, .I64, b.op(.AddF, .F64, held, more)))
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(checkModule(ref module))

    let local = keyOfCaller(ref module)
    module.functions[0].isLocal = false
    Swag.require(keyOfCaller(ref module) != local)
    module.functions[0].isLocal = true
    for isSplit in [false, true]
    {
        for isReplaced in [false, true]
        {
            module.functions[0].isReplaced = isReplaced
            var body:      X64.Body
            var allocator: X64.Allocator
            var abi = X64.abiOf(.SystemV)
            abi.isSplit = isSplit
            body.build(ref module, 1)
            allocator.run(ref module, 1, ref body, ref abi, ref abi)
            Swag.require(allocator.spillCount == (isSplit or isReplaced ? 1 : 0))
        }
    }
}
