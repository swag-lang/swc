#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Compares random loops with their interpretation, and requires that many of them carry an element.
#test
{
    let seeds   = seedCount(100)
    var carried = 0_u32
    for seed in seeds
    {
        Swag.require(checkCarried(seed), Format.toString("seed %", seed).toString())
        var module = buildCarriedModule(seed)
        optimizeModule(ref module, .Full)
        carried += countCarried(ref module) != 0 ? 1 : 0
    }

    Swag.require(carried > seeds / 10, Format.toString("only % loops", carried).toString())
}

// Writes one loop over the elements of type `type` at two addresses, and returns how many it carries.
private func carriedIn(type: IrType, body: func(b: *IrWriter, one: u32, other: u32))->u32
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "work", .Void, [.I64, .I64, .I64])
    let test   = b.addBlock()
    let inside = b.addBlock()
    let done   = b.addBlock()
    let at     = b.value(.I64)
    b.copy(at, b.integer(.I64, 1))
    b.jump(test)
    b.begin(test)
    b.branch(b.op(.LtU, .I64, at, 2), inside, done)
    b.begin(inside)
    let offset = b.op(.Mul, .I64, at, b.integer(.I64, sizeOf(type)))
    body(ref b, b.op(.Add, .I64, 0, offset), b.op(.Add, .I64, 1, offset))
    b.copy(at, b.op(.Add, .I64, at, b.integer(.I64, 1)))
    b.jump(test)
    b.begin(done)
    b.retVoid()
    Swag.require(verifyModule(ref module).isValid())
    optimizeModule(ref module, .Full)
    Swag.require(verifyModule(ref module).isValid())
    return countCarried(ref module)
}

private func float(b: *IrWriter, address: u32, offset: s64)->u32
{
    return b.op(.Load, .F32, address, imm: cast #bit (u64, offset))
}

#test
{
    // The sum of what comes before, and the sum of the last two.
    Swag.require(carriedIn(.F32, func(b, one, _) { b.store(.F32, one, b.op(.AddF, .F32, float(b, one, -4), float(b, one, 0))) }) == 1)
    Swag.require(carriedIn(.F32, func(b, one, _) { b.store(.F32, one, b.op(.AddF, .F32, float(b, one, -4), float(b, one, -8))) }) == 2)

    // An element that never moves.
    Swag.require(carriedIn(.F32, func(b, one, _) { b.store(.F32, 0, b.op(.AddF, .F32, float(b, 0, 0), float(b, one, 4))) }) == 1)

    // What it reads was written two turns before, will be written later, or is only half of an element.
    Swag.require(carriedIn(.F32, func(b, one, _) { b.store(.F32, one, float(b, one, -8), 0) }) == 0)
    Swag.require(carriedIn(.F32, func(b, one, _) { b.store(.F32, one, float(b, one, 4), 0) }) == 0)
    Swag.require(carriedIn(.F32, func(b, one, _) { b.store(.F32, one, float(b, one, -2), 0) }) == 0)

    // Another store, which can be anywhere, comes after the store or before the load.
    Swag.require(carriedIn(.F32, func(b, one, other)
    {
        b.store(.F32, one, b.op(.SqrtF, .F32, float(b, one, -4)))
        b.store(.F32, other, b.float32(1))
    }) == 0)
    Swag.require(carriedIn(.F32, func(b, one, other)
    {
        b.store(.F32, other, b.float32(1))
        b.store(.F32, one, b.op(.SqrtF, .F32, float(b, one, -4)))
    }) == 0)

    // Between the two, it changes nothing.
    Swag.require(carriedIn(.F32, func(b, one, other)
    {
        let before = float(b, one, -4)
        b.store(.F32, other, b.float32(1))
        b.store(.F32, one, b.op(.SqrtF, .F32, before))
    }) == 1)

    // A call or an atomic operation can write anything.
    Swag.require(carriedIn(.I32, func(b, one, other)
    {
        let before = b.op(.Load, .I32, one, imm: 0 - #wrap 4_u64)
        discard b.op(.AtomicAdd, .I32, other, before)
        b.store(.I32, one, before)
    }) == 0)

    // The loads that only read are left to the vectors.
    Swag.require(carriedIn(.F32, func(b, one, other) { b.store(.F32, other, b.op(.AddF, .F32, float(b, one, -4), float(b, one, 0))) }) == 0)
}
