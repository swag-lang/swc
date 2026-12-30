#global #[Swag.StrictSafety]
#global private

using Swag

func countFoldValue(count: u64, value: bool)->u64
{
    var result = count
    if value
    {
        result += 1
    }

    return result
}

func appendFoldDigit(value, digit: s32)->s32 => value * 10 + digit

#test
{
    var values: [4] s32 = [1, 2, 3, 4]
    let bias = 10

    Slice.forEachMutable(values, func|bias|(it: *s32) { deref it += bias })
    Swag.require(Slice.equals(values, [11, 12, 13, 14]))

    let mapped = Slice.map(values, func(value: s32)->s32 => value / 2)
    Swag.require(mapped.count == 4)
    Swag.require(Slice.equals(mapped.toSlice(), [5, 6, 6, 7]))
}

#test
{
    Swag.require(Slice.reduce([5], func(left, right: s32)->s32 => left + right) == 5)
    Swag.require(Slice.reduce([1, 2, 3, 4], func(left, right: s32)->s32 => left + right) == 10)
    Swag.require(Slice.reduce([2, 3, 4], func(left, right: s32)->s32 => left * right) == 24)
}

#test
{
    var backing: [1] s32 = [42]
    let empty = backing[until 0]
    let seed  = 17_s32

    Swag.require(Slice.fold(empty, seed, func(accumulator, value: s32)->s32 => accumulator + value) == seed)
}

#test
{
    let values: [4] bool = [true, false, true, true]
    Swag.require(Slice.fold(values, 0_u64, ref countFoldValue) == 3)
}

#test
{
    let values: [3] s32 = [1, 2, 3]
    Swag.require(Slice.fold(values, 0_s32, ref appendFoldDigit) == 123)
}

#test
{
    var backing: [1] s32 = [42]
    let empty = backing[until 0]

    let reduceError = Swag.catchPanic(func|empty|()
    {
        discard Slice.reduce(empty, func(left, right: s32)->s32 => left + right)
    })
    Swag.require(reduceError.raised)
    Swag.require(reduceError.message() == "cannot reduce an empty slice")
    Swag.require(empty.count == 0 and backing[0] == 42)

    let minError = Swag.catchPanic(func|empty|() { discard Slice.min(empty) })
    Swag.require(minError.raised)
    Swag.require(minError.message() == "cannot get the minimum of an empty slice")
    Swag.require(empty.count == 0 and backing[0] == 42)

    let maxError = Swag.catchPanic(func|empty|() { discard Slice.max(empty) })
    Swag.require(maxError.raised)
    Swag.require(maxError.message() == "cannot get the maximum of an empty slice")
    Swag.require(empty.count == 0 and backing[0] == 42)
}

#test
{
    let values: [5] s32 = [4, -3, 9, -1, 9]
    let minValue        = Slice.min(values)
    let maxValue        = Slice.max(values)

    Swag.require(minValue.value == -3)
    Swag.require(minValue.index == 1)
    Swag.require(maxValue.value == 9)
    Swag.require(maxValue.index == 2)

    let singleMin = Slice.min([42])
    let singleMax = Slice.max([42])
    Swag.require(singleMin.value == 42 and singleMin.index == 0)
    Swag.require(singleMax.value == 42 and singleMax.index == 0)
}

struct RankedName
{
    rank: s32
    text: string
}

impl RankedName
{
    mtd const opCompare(other: RankedName)->s32 => .rank <=> other.rank
}

#test
{
    let source = String.from("czab")
    let text   = source.toString()
    let values: [2] RankedName = [{2, text[until 2]}, {1, text[2 to]}]
    let lowest  = Slice.min(values)
    let highest = Slice.max(values)
    Swag.require(lowest.value.text == "ab" and lowest.index == 1)
    Swag.require(highest.value.text == "cz" and highest.index == 0)
}

#test
{
    let values: [4] s32 = [2, 4, 6, 8]
    let empty = values[until 0]

    Swag.require(Slice.allOf(values, func(value: s32)->bool => value % 2 == 0))
    Swag.require(not Slice.allOf(values, func(value: s32)->bool => value < 8))

    Swag.require(Slice.anyOf(values, func(value: s32)->bool => value == 6))
    Swag.require(not Slice.anyOf(values, func(value: s32)->bool => value == 5))

    Swag.require(Slice.noneOf(values, func(value: s32)->bool => value < 0))
    Swag.require(not Slice.noneOf(values, func(value: s32)->bool => value == 4))

    Swag.require(Slice.allOf(empty, func(_: s32)->bool => false))
    Swag.require(not Slice.anyOf(empty, func(_: s32)->bool => true))
    Swag.require(Slice.noneOf(empty, func(_: s32)->bool => true))
}

#test
{
    var odd:    [5] s32 = [1, 2, 3, 4, 5]
    var single: [1] s32 = [9]

    Slice.reverse(odd)
    Slice.reverse(single)

    Swag.require(Slice.equals(odd, [5, 4, 3, 2, 1]))
    Swag.require(Slice.equals(single, [9]))
}

#test
{
    var values: [3] s32 = [1, 2, 3]

    Swag.require(Slice.nextPermutation(values))
    Swag.require(Slice.equals(values, [1, 3, 2]))
    Swag.require(Slice.nextPermutation(values))
    Swag.require(Slice.equals(values, [2, 1, 3]))
    Swag.require(Slice.nextPermutation(values))
    Swag.require(Slice.equals(values, [2, 3, 1]))
    Swag.require(Slice.nextPermutation(values))
    Swag.require(Slice.equals(values, [3, 1, 2]))
    Swag.require(Slice.nextPermutation(values))
    Swag.require(Slice.equals(values, [3, 2, 1]))
    Swag.require(not Slice.nextPermutation(values))
    Swag.require(Slice.equals(values, [3, 2, 1]))
}

#test
{
    var duplicates: [3] s32 = [1, 1, 2]

    Swag.require(Slice.nextPermutation(duplicates))
    Swag.require(Slice.equals(duplicates, [1, 2, 1]))
    Swag.require(Slice.nextPermutation(duplicates))
    Swag.require(Slice.equals(duplicates, [2, 1, 1]))
    Swag.require(not Slice.nextPermutation(duplicates))
    Swag.require(Slice.equals(duplicates, [2, 1, 1]))

    var backing: [1] s32 = [7]
    var empty = backing[until 0]
    Swag.require(not Slice.nextPermutation(empty))
    Swag.require(empty.count == 0 and backing[0] == 7)

    var singleton: [1] s32 = [9]
    Swag.require(not Slice.nextPermutation(singleton))
    Swag.require(singleton[0] == 9)
}
