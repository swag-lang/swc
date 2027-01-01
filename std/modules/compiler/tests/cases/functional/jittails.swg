#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results
#global #[Swag.StrictSafety]

// Starts a recursive function: returns the block that recurses, entered, after `result` was
// returned for a first parameter of zero.
func beginRecursion(b: *IrBuilder, type: IrType, params: [..] const IrType, result: u32)->u32
{
    let index = b.begin("recursion", type, params)
    let last  = b.newBlock()
    let more  = b.newBlock()
    b.branch(b.compare(.Eq, params[0], 0, b.constant(params[0], 0)), last, more)
    b.enter(last)
    b.ret(type, result)
    b.enter(more)
    return index
}

// Calls itself last, with its parameters exchanged.
#test
{
    var b: IrBuilder
    let gcd = beginRecursion(ref b, .I64, [IrType.I64, IrType.I64], 1)
    b.ret(.I64, b.call(.Call, .I64, gcd, [b.binary(.RemU, .I64, 1, 0), 0_u32]))

    // rotate(n, x, y, z) = n ? rotate(n - 1, y, z, x) : x
    let rotate = beginRecursion(ref b, .I64, [IrType.I64, IrType.I64, IrType.I64, IrType.I64], 1)
    b.ret(.I64, b.call(.Call, .I64, rotate, [b.binary(.Sub, .I64, 0, b.constant(.I64, 1)), 2_u32, 3, 1]))
    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        Swag.require(variant.call(gcd, 1071, 462, 0, 0) == 21)
        Swag.require(variant.call(gcd, 0, 5, 0, 0) == 5)
        for n in 7_u64
        {
            let values = [70_u64, 80, 90]
            Swag.require(variant.call(rotate, n, 70, 80, 90) == values[n % 3])
        }

        // Deeper than any stack.
        Swag.require(variant.call(rotate, 10_000_000, 70, 80, 90) == 80)
        Swag.require(variant.program.trap().reason == .None)
    }
}

// Adds to the result of its last call, on either side and in a narrow type.
#test
{
    for type in [IrType.I8, IrType.I16, IrType.I32, IrType.I64]
    {
        for isLeft in 2
        {
            var b: IrBuilder
            let sum  = beginRecursion(ref b, type, [type, type], 1)
            let call = b.call(.Call, type, sum, [b.binary(.Sub, type, 0, b.constant(type, 1)), 1_u32])
            b.ret(type, isLeft ? b.binary(.Add, type, call, 0) : b.binary(.Add, type, 0, call))
            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)
                for n in [0_u64, 1, 2, 100, 127]
                {
                    let wanted = n * (n + 1) / 2 + 9
                    Swag.require(clip(type, variant.call(sum, n, 9, 0, 0)) == clip(type, wanted))
                }
            }
        }
    }
}

// Keeps the calls that are not the last thing the function does.
#test
{
    var b: IrBuilder

    // Subtracts from the result: 1 - (2 - (3 - ...)).
    let less = beginRecursion(ref b, .I64, [IrType.I64], 0)
    let call = b.call(.Call, .I64, less, [b.binary(.Sub, .I64, 0, b.constant(.I64, 1))])
    b.ret(.I64, b.binary(.Sub, .I64, 0, call))

    // Doubles the result, which is on both sides of the sum.
    let twice = beginRecursion(ref b, .I64, [IrType.I64, IrType.I64], 1)
    let half  = b.call(.Call, .I64, twice, [b.binary(.Sub, .I64, 0, b.constant(.I64, 1)), 1_u32])
    b.ret(.I64, b.binary(.Add, .I64, half, half))

    // Keeps a slot that the next call must not share.
    let slots = beginRecursion(ref b, .I64, [IrType.I64, IrType.I64], 1)
    let place = b.emit(.SlotAddress, .I64, .I64, b.slot(8, 8))
    b.store(.I64, place, 0)
    b.ret(.I64, b.call(.Call, .I64, slots, [b.binary(.Sub, .I64, 0, b.constant(.I64, 1)), place]))
    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        Swag.require(variant.call(less, 5, 0, 0, 0) == 3)
        Swag.require(variant.call(twice, 10, 3, 0, 0) == 3 << 10)
        Swag.require(variant.call(slots, 0, 77, 0, 0) == 77)
        Swag.require(variant.call(slots, 3, 77, 0, 0) != 77)
    }
}

// Returns nothing, and loops through a function without parameters.
#test
{
    var b: IrBuilder
    b.module.data.resize(8)
    let count = b.begin("count", .Void, [])
    let last  = b.newBlock()
    let more  = b.newBlock()
    let place = b.emit(.GlobalAddress, .I64, .I64)
    let next  = b.binary(.Sub, .I64, b.load(.I64, place), b.constant(.I64, 1))
    b.store(.I64, place, next)
    b.branch(b.compare(.Eq, .I64, next, b.constant(.I64, 0)), last, more)
    b.enter(last)
    b.retVoid()
    b.enter(more)
    discard b.call(.Call, .Void, count, [])
    b.retVoid()
    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        var address: *u64
        #[Swag.Trusted("The IR reserves 8 bytes for the .I64 loop counter at data offset 0")]
        {
            address = cast(*u64, variant.program.dataAddress(0))
        }
        deref address = 1_000_000
        discard variant.call(count, 0, 0, 0, 0)
        Swag.require(deref address == 0)
        Swag.require(variant.program.trap().reason == .None)
    }
}
