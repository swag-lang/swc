#global private

using Core

enum Callee
{
    Reads        // It reads what its first parameter points to
    Computes     // It only compares it
    Writes
    Keeps     // It writes the address where the second parameter points to
}

// Writes a function that receives the address of a variable, then one that calls it between a store and a load.
func writeCaller(callee: Callee)->IrModule
{
    var module: IrModule
    var used = IrWriter.start(ref module, "used", .I64, [.I64, .I64])
    module.functions[used.index].isKept = true
    switch callee
    {
    case .Reads:
        used.store(.I64, 1, used.integer(.I64, 5))
        used.ret(used.op(.Load, .I64, 0))

    case .Computes:
        used.store(.I64, 1, used.integer(.I64, 5))
        used.ret(used.op(.ExtendU, .I64, used.op(.Eq, .I64, 0, 1)))

    case .Writes:
        used.store(.I64, 0, used.op(.Load, .I64, 1))
        used.ret(used.integer(.I64, 3))

    case .Keeps:
        used.store(.I64, 1, 0)
        used.ret(used.integer(.I64, 3))
    }

    var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let own   = b.op(.SlotAddress, .I64, b.slot(8))
    let other = b.op(.SlotAddress, .I64, b.slot(8))
    b.store(.I64, own, 0)
    b.store(.I64, other, 1)
    let result = b.call(.Call, .I64, used.index, [own, other])
    if callee == .Keeps
    {
        b.store(.I64, b.op(.Load, .I64, other), b.integer(.I64, 11))
    }

    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 100)), b.op(.Load, .I64, own)))
    return module
}

// A call that does not keep the address of a variable, nor writes there, leaves what the variable holds.
#test
{
    for callee in Callee
    {
        let source = writeCaller(callee)
        Swag.require(verifyModule(ref source).isValid(), verifyModule(ref source).message)
        var module = source
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

        const Loads:  [4] u32 = [0, 0, 1, 2]
        const Stores: [4] u32 = [1, 0, 2, 3]
        let main = 1_u32
        Swag.require(countOf(ref module, main, .Load) == Loads[cast(u32, callee)], Format.toString("%", callee).toString())
        Swag.require(countOf(ref module, main, .Store) == Stores[cast(u32, callee)], Format.toString("%", callee).toString())
        Swag.require(runOnce(ref module, main, [7, 9]).value == runOnce(ref source, main, [7, 9]).value)
    }
}

// What a function reads in memory that it cleared is a zero, except where it wrote since. Nothing is written in a
// variable that nothing reads.
#test
{
    for isFar in [false, true]
    {
        var source: IrModule
        var fill = IrWriter.start(ref source, "fill", .Void, [.I64])
        fill.store(.I64, 0, fill.integer(.I64, 5))
        fill.emit({op: .Return, type: .Void, dst: NoValue})
        source.functions[0].isKept = true

        // The second index, which only the caller knows, keeps the variables in memory.
        var b      = IrWriter.start(ref source, "main", .I64, [.I64, .I64])
        let own    = b.op(.SlotAddress, .I64, b.slot(64))
        let unread = b.op(.SlotAddress, .I64, b.slot(64))
        b.emit({op: .MemZero, dst: NoValue, a: own, imm: 64})
        b.emit({op: .MemCopy, dst: NoValue, a: unread, b: own, imm: 64})
        b.store(.I64, b.op(.Add, .I64, unread, 1), 0)
        discard b.call(.Call, .Void, 0, [unread])
        b.store(.I32, b.op(.Add, .I64, own, b.integer(.I64, isFar ? 32 : 20)), b.integer(.I32, 9))
        var sum = b.op(.Load, .I64, b.op(.Add, .I64, own, 1))
        for offset in [8, 16, 24]
        {
            let part = b.op(.Load, .I64, b.op(.Add, .I64, own, b.integer(.I64, offset)))
            sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 7)), part)
        }

        b.ret(sum)
        Swag.require(verifyModule(ref source).isValid(), verifyModule(ref source).message)
        var module = source
        optimizeModule(ref module)
        Swag.require(countOf(ref module, 1, .Load) == (isFar ? 1 : 2))
        Swag.require(countOf(ref module, 1, .Store) == 1 and
                     countOf(ref module, 1, .MemCopy) == 0 and
                     countOf(ref module, 1, .MemZero) == 1)
        for index in [0_u64, 16, 20, 32, 56]
        {
            Swag.require(runOnce(ref module, 1, [3, index]).value == runOnce(ref source, 1, [3, index]).value)
        }
    }
}

// What clears a variable stays only on the paths where something reads it afterward.
#test
{
    for isLoop in [false, true]
    {
        var source: IrModule
        var show = IrWriter.start(ref source, "show", .I64, [.I64])
        show.ret(show.op(.Load, .I64, 0))
        source.functions[0].isKept = true

        var b    = IrWriter.start(ref source, "main", .I64, [.I64])
        let own  = b.op(.SlotAddress, .I64, b.slot(8))
        let turn = b.value(.I64)
        let loop = b.addBlock()
        let yes  = b.addBlock()
        let no   = b.addBlock()
        b.copy(turn, 0)
        b.emit({op: .MemZero, dst: NoValue, a: own, imm: 8})
        b.jump(loop)
        b.begin(loop)
        b.store(.I64, own, turn)
        let shown = b.call(.Call, .I64, 0, [own])
        b.emit({op: .MemZero, dst: NoValue, a: own, imm: 8})
        b.copy(turn, b.op(.Sub, .I64, turn, b.integer(.I64, 1)))
        b.branch(b.op(.LtS, .I64, turn, b.integer(.I64, 1)), yes, isLoop ? loop : no)
        b.begin(yes)
        b.ret(b.op(.Add, .I64, shown, b.integer(.I64, 7)))
        b.begin(no)
        b.ret(b.call(.Call, .I64, 0, [own]))

        Swag.require(verifyModule(ref source).isValid(), verifyModule(ref source).message)
        var module = source
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(countOf(ref module, 1, .MemZero) == (isLoop ? 0 : 1))
        for turns in [0_u64, 1, 2, 5]
        {
            Swag.require(runOnce(ref module, 1, [turns]).value == runOnce(ref source, 1, [turns]).value)
        }
    }
}
