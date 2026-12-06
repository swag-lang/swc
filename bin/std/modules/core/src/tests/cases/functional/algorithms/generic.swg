#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#test
{
    var left  = 10
    var right = -4
    Core.swap(ref left, ref right)
    Swag.require(left == -4)
    Swag.require(right == 10)

    var first:  String = "alpha"
    var second: String = "beta"
    Core.swap(ref first, ref second)
    Swag.require(first == "beta")
    Swag.require(second == "alpha")
}

#test
{
    var low  = 9
    var high = -3
    Core.orderMinMax(ref low, ref high)
    Swag.require(low == -3)
    Swag.require(high == 9)

    var sameLeft  = 4
    var sameRight = 4
    Core.orderMinMax(ref sameLeft, ref sameRight)
    Swag.require(sameLeft == 4)
    Swag.require(sameRight == 4)

    var alreadyLow  = -5
    var alreadyHigh = 12
    Core.orderMinMax(ref alreadyLow, ref alreadyHigh)
    Swag.require(alreadyLow == -5 and alreadyHigh == 12)
}

#test
{
    var high = -1
    var low  = 12
    Core.orderMaxMin(ref high, ref low)
    Swag.require(high == 12)
    Swag.require(low == -1)

    var sameLeft  = 7
    var sameRight = 7
    Core.orderMaxMin(ref sameLeft, ref sameRight)
    Swag.require(sameLeft == 7)
    Swag.require(sameRight == 7)

    var alreadyHigh = 15
    var alreadyLow  = -2
    Core.orderMaxMin(ref alreadyHigh, ref alreadyLow)
    Swag.require(alreadyHigh == 15 and alreadyLow == -2)
}
