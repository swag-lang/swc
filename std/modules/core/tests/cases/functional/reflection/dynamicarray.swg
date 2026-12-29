#global private

using Swag

var ReflectionDynamicArrayDropCount: u32

struct ReflectionDynamicArrayDropProbe
{
    value: s32
}

impl ReflectionDynamicArrayDropProbe
{
    mtd opDrop()
    {
        ReflectionDynamicArrayDropCount += 1
    }
}

#test
{
    ReflectionDynamicArrayDropCount = 0
    var values: Array!{ReflectionDynamicArrayDropProbe}

    let first = cast(*ReflectionDynamicArrayDropProbe,
                     Reflection.appendDynamicArrayElement(ref values, #typeof(ReflectionDynamicArrayDropProbe)))
    first.value = 10
    let second = cast(*ReflectionDynamicArrayDropProbe,
                      Reflection.appendDynamicArrayElement(ref values, #typeof(ReflectionDynamicArrayDropProbe)))
    second.value = 20
    let capacity = values.capacity

    Reflection.clearDynamicArray(ref values, #typeof(ReflectionDynamicArrayDropProbe))
    Swag.require(values.count == 0)
    Swag.require(values.capacity == capacity)
    Swag.require(ReflectionDynamicArrayDropCount == 2)

    let reused = cast(*ReflectionDynamicArrayDropProbe,
                      Reflection.appendDynamicArrayElement(ref values, #typeof(ReflectionDynamicArrayDropProbe)))
    Swag.require(reused.value == 0)
    Reflection.clearDynamicArray(ref values, #typeof(ReflectionDynamicArrayDropProbe))
    Swag.require(ReflectionDynamicArrayDropCount == 3)
}

#test
{
    var values: [3] s32 = [10, 20, 30]
    Reflection.swapRuntimeValues(ref values[0], #typeof(s32), 0, 2)
    Swag.require(values == [30, 20, 10])

    Reflection.swapRuntimeValues(ref values[0], #typeof(s32), 1, 1)
    Swag.require(values == [30, 20, 10])
}

// 200 bytes, aligned on 8: a size that is not a power of two.
struct ReflectionDynamicArrayWideElement
{
    values: [25] u64
}

// Arrays grown through reflection, as deserialization does, take their buffers from the pages of
// the allocator like any other array, not from a reservation of their own per buffer.
#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()
    let allocatorView: IAllocator = ref allocator

    var arrays: [16] Array!{ReflectionDynamicArrayWideElement}
    for index in 16
    {
        arrays[index].allocator = allocatorView
        let element = cast(*ReflectionDynamicArrayWideElement,
                           Reflection.appendDynamicArrayElement(ref arrays[index], #typeof(ReflectionDynamicArrayWideElement)))
        element.values[24] = 7
        Reflection.reserveDynamicArray(ref arrays[index], #typeof(ReflectionDynamicArrayWideElement), 3)
        Swag.require(arrays[index][0].values[24] == 7)
    }

    let stats = allocator.stats()
    Swag.require(stats.countAlloc == 16)
    Swag.require(stats.countPage != 0)

    for index in 16
    {
        arrays[index] = {}
    }
}

// Holds its own address, as a value with inline storage does.
struct ReflectionDynamicArraySelfReference
{
    self: maybe *ReflectionDynamicArraySelfReference
}

impl ReflectionDynamicArraySelfReference
{
    mtd opPostMove()
    {
        .self = me
    }
}

// Reserving storage relocates the elements like any other growth, and fixes up the addresses they hold.
#test
{
    var values: Array!{ReflectionDynamicArraySelfReference}
    for _ in 3
    {
        let value = cast(*ReflectionDynamicArraySelfReference,
                         Reflection.appendDynamicArrayElement(ref values, #typeof(ReflectionDynamicArraySelfReference)))
        value.self = value
    }

    for capacity in [100_u64, 10_000, 1_000_000]
    {
        Reflection.reserveDynamicArray(ref values, #typeof(ReflectionDynamicArraySelfReference), capacity)
        Swag.require(values.capacity >= capacity)
        for ref value in values
        {
            Swag.require(value.self == value)
        }
    }
}
