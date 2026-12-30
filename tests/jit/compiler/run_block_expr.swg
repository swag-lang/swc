#global private

const ScalarValue = #run
{
    let base = 20
    return (base + 1) * 2
}

const PowerOfTwo: [4] s32 = #run
{
    var arr: [4] s32
    for i in arr.count
    {
        arr[i] = 1 << cast(u32, i)
    }
    return arr
}

#[Swag.NoInline]
func runReadPowerOfTwo(index: u64)->s32 => PowerOfTwo[index]

const DeducePowerOfTwo = #run
{
    return [1, 2, 3, 4]
}

struct AnyPair
{
    item:  any
    other: any
}

const PersistentAnyPair: AnyPair = #run
{
    var pair: AnyPair
    pair.item  = "abc"
    pair.other = "def"
    return pair
}

const PersistentAnyArray: [2] any = #run
{
    return [cast(any, "first"), cast(any, "second")]
}

#assert(#typeof(ScalarValue) == s32)
#assert(ScalarValue == 42)
#assert(#typeof(PowerOfTwo) == #type [4] s32)
#assert(PowerOfTwo[0] == 1)
#assert(PowerOfTwo[1] == 2)
#assert(PowerOfTwo[2] == 4)
#assert(PowerOfTwo[3] == 8)
#assert(#typeof(DeducePowerOfTwo) == #type [4] s32)
#assert(DeducePowerOfTwo[0] == 1)
#assert(DeducePowerOfTwo[3] == 4)
#assert(assume cast(string, PersistentAnyPair.item) == "abc")
#assert(assume cast(string, PersistentAnyPair.other) == "def")
#assert(assume cast(string, PersistentAnyArray[0]) == "first")
#assert(assume cast(string, PersistentAnyArray[1]) == "second")

#test
{
    Swag.require(runReadPowerOfTwo(2) == 4)
    let value = #run
    {
        var pair: AnyPair
        pair.item  = "abc"
        pair.other = "def"
        return pair
    }

    let values = #run
    {
        return [cast(any, "first"), cast(any, "second")]
    }

    Swag.require(assume cast(string, value.item) == "abc")
    Swag.require(assume cast(string, value.other) == "def")
    Swag.require(assume cast(string, values[0]) == "first")
    Swag.require(assume cast(string, values[1]) == "second")
}
