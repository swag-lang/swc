#[Swag.NoInline]
func multiply(left, right: u64, high: *u64)->u64 => Swag.mulWide(left, right, high)

#test
{
    var high: u64
    let maxProduct = multiply(Swag.U64.Max, Swag.U64.Max, ref high)
    Swag.require(maxProduct == 1 and high == Swag.U64.Max - 1)

    let exactCarry = multiply(0x8000000000000000_u64, 2, ref high)
    Swag.require(exactCarry == 0 and high == 1)

    let lowOnly = multiply(65535, 65535, ref high)
    Swag.require(lowOnly == 4294836225 and high == 0)

    let zero = multiply(0, Swag.U64.Max, ref high)
    Swag.require(zero == 0 and high == 0)
}

#test
{
    var left = Swag.U64.Max
    let low  = Swag.mulWide(left, 3, ref left)
    Swag.require(low == Swag.U64.Max - 2 and left == 2)

    var high = 1_u64
    discard Swag.mulWide(0, 12, ref high)
    Swag.require(high == 0)
}

#[Swag.NoInline]
func multiplyAccumulate(left, right, first, second: u64, high: *u64)->u64 =>
    Swag.mulWide(left, right, first, second, high)

#test
{
    var high: u64
    let largest = multiplyAccumulate(Swag.U64.Max, Swag.U64.Max, Swag.U64.Max, Swag.U64.Max, ref high)
    Swag.require(largest == Swag.U64.Max and high == Swag.U64.Max)

    let carry = multiplyAccumulate(Swag.U64.Max, 2, 2, 5, ref high)
    Swag.require(carry == 5 and high == 2)

    let pureSum = multiplyAccumulate(0, 13, Swag.U64.Max, 1, ref high)
    Swag.require(pureSum == 0 and high == 1)

    var aliasOutput = Swag.U64.Max
    let aliasLow    = Swag.mulWide(aliasOutput, 2, aliasOutput, 3, ref aliasOutput)
    Swag.require(aliasLow == 0 and aliasOutput == 3)
}

#test
{
    // Cover each compile-time zero addend and aliasing with the high half.
    var value     = Swag.U64.Max
    var high: u64
    let firstOnly = Swag.mulWide(value, 2, 3, 0, ref high)
    Swag.require(firstOnly == 1 and high == 2)

    let secondOnly = Swag.mulWide(value, 2, 0, 3, ref high)
    Swag.require(secondOnly == 1 and high == 2)

    let product = Swag.mulWide(value, 2, 0, 0, ref high)
    Swag.require(product == Swag.U64.Max - 1 and high == 1)

    let aliased = Swag.mulWide(value, 2, 0, value, ref value)
    Swag.require(aliased == Swag.U64.Max - 2 and value == 2)
}
