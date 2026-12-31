#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Returns the number of instructions of each kind that write memory in the last function.
private func writesOf(module: *const IrModule)->[2] u32
{
    let body = bodyOf(module, cast(u32, module.functions.count - 1))
    var result: [2] u32
    for ref inst in body.insts
    {
        result[0] += inst.op == .Store ? 1_u32 : 0
        result[1] += inst.op == .MemZero ? 1_u32 : 0
    }

    return result
}

// Fields that receive zero next to each other are cleared at once, in any order and around another field.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "fields", .I64, [.I64, .I64, .I64, .I64])
    let slot = b.slot(48)
    b.emit(IrInst{op: .MemZero, dst: NoValue, a: b.op(.SlotAddress, .I64, slot), b: NoValue, imm: 48})
    let place = b.op(.SlotAddress, .I64, slot)
    let zero  = b.integer(.I64, 0)
    b.store(.I64, place, 0, 40)
    b.store(.I64, place, zero, 16)
    b.store(.I32, place, b.integer(.I32, 0), 4)
    b.store(.I64, place, 1, 24)
    b.store(.I32, place, b.integer(.I32, 0))
    b.store(.I64, place, zero, 8)
    b.ret(b.op(.Load, .I64, b.op(.Add, .I64, place, b.op(.And, .I64, 2, b.integer(.I64, 40)))))
    Swag.require(verifyModule(ref module).isValid())
    let writes = writesOf(ref module)
    Swag.require(writes == [2, 2], Format.toString("% %", writes[0], writes[1]).toString())
    Swag.require(checkModule(ref module))
}

// A load, a store of the same bytes and a change of the address keep the order of the stores.
#test
{
    for kind in 4_u32
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "order", .I64, [.I64, .I64, .I64, .I64])
        let slot  = b.slot(64)
        let place = b.value(.I64)
        let seen  = b.value(.I64)
        let zero  = b.integer(.I64, 0)
        b.copy(place, b.op(.SlotAddress, .I64, slot))
        b.copy(seen, 1)
        for i in 8_u64
        {
            b.store(.I64, place, 0, i * 8)
        }

        b.store(.I64, place, zero, 8)
        switch kind
        {
        case 0:  b.copy(seen, b.op(.Load, .I64, place, imm: 16))
        case 1:  b.store(.I32, place, b.op(.Truncate, .I32, 1), 12)
        case 2:  b.copy(place, b.op(.Add, .I64, place, b.integer(.I64, 8)))
        default: b.copy(seen, b.op(.DivU, .I64, 2, 3))
        }

        b.store(.I64, place, zero, 16)
        b.store(.I64, place, zero, 24)
        for i in 6_u64
        {
            b.copy(seen, b.op(.Add, .I64, b.op(.Mul, .I64, seen, b.integer(.I64, 31)), b.op(.Load, .I64, place, imm: i * 8)))
        }

        b.ret(seen)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module), Format.toString("kind %", kind).toString())
    }
}
