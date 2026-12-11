#global private

alias WideWords = #simd [8] u32

#[Swag.NoInline]
func exactlyUpdated(left, right: WideWords, index, value: u32, expected: WideWords)->bool
{
    var computed = left + right
    computed[index & 7] = value
    return Swag.vecReduceAnd(computed == expected) == 0xffffffff
}

#[Swag.NoInline]
func exactlyGuarded(left, right: WideWords, index, value: u32, expected: WideWords)->bool
{
    if index >= 8
    {
        return false
    }

    var computed = left + right
    computed[index] = value
    return Swag.vecReduceAnd(computed == expected) == 0xffffffff
}

#[Swag.NoInline]
func overlappingUpdate(left, right: WideWords, index, value: u32, expected: WideWords)->bool
{
    var computed = left + right
    computed[index & 7] = value
    let observed = computed[3]
    return Swag.vecReduceAnd(computed == expected) == 0xffffffff and observed == expected[3]
}

#[Swag.NoInline]
func replaceFirst(vector: *WideWords, value: u32)
{
    (deref vector)[0] = value
}

#[Swag.NoInline]
func escapedUpdate(left, right: WideWords, index, value: u32, expected: WideWords)->bool
{
    var computed = left + right
    computed[index & 7] = value
    replaceFirst(ref computed, 314)
    return Swag.vecReduceAnd(computed == expected) == 0xffffffff
}

#test
{
    var left:  WideWords = [1, 2, 3, 4, 5, 6, 7, 8]
    var right: WideWords = [11, 12, 13, 14, 15, 16, 17, 18]
    const Value = 0x81234567_u32
    for lane in 8
    {
        let index = cast(u32, lane)
        var expected: WideWords = [12, 14, 16, 18, 20, 22, 24, 26]
        expected[index] = Value
        Swag.require(exactlyUpdated(left, right, index, Value, expected))
        Swag.require(exactlyUpdated(left, right, index | 0x80000000, Value, expected))
        Swag.require(exactlyGuarded(left, right, index, Value, expected))
        Swag.require(overlappingUpdate(left, right, index, Value, expected))
        expected[0] = 314
        Swag.require(escapedUpdate(left, right, index, Value, expected))
    }
    Swag.require(not exactlyGuarded(left, right, 8, Value, left))
    Swag.require(not exactlyGuarded(left, right, 0xffffffff, Value, left))
}
