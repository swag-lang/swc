#global private

#[Swag.NoInline]
func fillDynamic(target: [*] void, value: u8, size: u64)
{
    Swag.memset(target, value, size)
}

#[Swag.NoInline]
func copyDynamic(target: [*] void, source: [*] const void, size: u64)
{
    Swag.memcpy(target, source, size)
}

#[Swag.NoInline]
func moveDynamic(target: [*] void, source: [*] const void, size: u64)
{
    Swag.memmove(target, source, size)
}

#[Swag.NoInline]
func compareDynamic(left, right: [*] const void, size: u64)->s32
{
    return Swag.memcmp(left, right, size)
}

#test
{
    var source: [17] u8
    var target: [17] u8
    for ref value, index in source
    {
        deref value = cast(u8, (index + 1))
    }

    fillDynamic(target, 0xA5, #sizeof(target))
    for value in target
    {
        Swag.require(value == 0xA5)
    }

    copyDynamic(target, source, #sizeof(target))
    Swag.require(compareDynamic(target, source, #sizeof(target)) == 0)

    target[8] = 0
    Swag.require(compareDynamic(target, source, #sizeof(target)) < 0)
    target[8] = 0xFF
    Swag.require(compareDynamic(target, source, #sizeof(target)) > 0)
}

#test
{
    var data: [10] u8 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]
    moveDynamic(ref data[2], ref data[0], 7)
    Swag.require(data == [0, 1, 0, 1, 2, 3, 4, 5, 6, 9])

    moveDynamic(ref data[0], ref data[2], 7)
    Swag.require(data == [0, 1, 2, 3, 4, 5, 6, 5, 6, 9])

    moveDynamic(ref data[0], ref data[0], #sizeof(data))
    fillDynamic(data, 0, 0)
    copyDynamic(data, data, 0)
    moveDynamic(data, data, 0)
    Swag.require(compareDynamic(data, data, 0) == 0)
    Swag.require(data == [0, 1, 2, 3, 4, 5, 6, 5, 6, 9])
}

#test
{
    var data: [96] u8
    for ref value, index in data
    {
        deref value = cast(u8, index)
    }

    moveDynamic(ref data[8], ref data[0], 80)
    for index in 80
    {
        Swag.require(data[8 + index] == cast(u8, index))
    }

    for ref value, index in data
    {
        deref value = cast(u8, index)
    }
    moveDynamic(ref data[0], ref data[8], 80)
    for index in 80
    {
        Swag.require(data[index] == cast(u8, (index + 8)))
    }
}

// A mismatch at any position returns the difference of the first unsigned bytes,
// including short unaligned tails and the boundaries between comparison chunks.
#test
{
    var source: [96] u8
    var target: [96] u8
    for ref value, index in source
    {
        deref value = cast(u8, ((index * 37 + 11) & 0xFF))
    }

    for size in 1 to 65
    {
        let leftOffset  = size % 7 + 1
        let rightOffset = size % 5 + 3
        for changed in size
        {
            copyDynamic(ref target[leftOffset], ref source[rightOffset], size)
            target[leftOffset + changed] ^= 0x80

            let difference = cast(s32, target[leftOffset + changed]) - cast(s32, source[rightOffset + changed])
            Swag.require(compareDynamic(ref target[leftOffset], ref source[rightOffset], size) == difference)
            Swag.require(compareDynamic(ref source[rightOffset], ref target[leftOffset], size) == -difference)
        }
    }
}

// Dynamic sizes and every alignment around a vector boundary preserve guards,
// ordering, and memmove's snapshot semantics.
#test
{
    const Capacity = 160
    var source:   [Capacity] u8
    var target:   [Capacity] u8
    var expected: [Capacity] u8

    for i in Capacity
    {
        source[i] = cast(u8, ((i * 37 + 11) & 0xFF))
    }

    for size in 65
    {
        for sourceOffset in 16
        {
            let targetOffset = 16 - sourceOffset
            fillDynamic(target, 0xCD, Capacity)
            copyDynamic(ref target[targetOffset], ref source[sourceOffset], size)
            for i in Capacity
            {
                let inside = i >= targetOffset and i < targetOffset + size
                Swag.require(target[i] == (inside ? source[sourceOffset + i - targetOffset] : 0xCD))
            }

            Swag.require(compareDynamic(ref target[targetOffset], ref source[sourceOffset], size) == 0)
            if size
            {
                target[targetOffset + size - 1] ^= 0xFF
                Swag.require(compareDynamic(ref target[targetOffset], ref source[sourceOffset], size) != 0)
            }
        }
    }

    for distance in 1 to 17
    {
        for size in 65
        {
            for i in Capacity
            {
                target[i]   = cast(u8, i)
                expected[i] = cast(u8, i)
            }

            for i in size
            {
                expected[32 + distance + i] = cast(u8, (32 + i))
            }
            moveDynamic(ref target[32 + distance], ref target[32], size)
            Swag.require(compareDynamic(target, expected, Capacity) == 0)

            for i in Capacity
            {
                target[i]   = cast(u8, i)
                expected[i] = cast(u8, i)
            }
            for i in size
            {
                expected[32 + i] = cast(u8, (32 + distance + i))
            }
            moveDynamic(ref target[32], ref target[32 + distance], size)
            Swag.require(compareDynamic(target, expected, Capacity) == 0)
        }
    }
}

// Sizes past the 32-byte chunks and the 128-byte groups of the bulk loops, with overlaps shorter
// and longer than one chunk, copy every byte once and keep memmove's snapshot semantics.
#test
{
    const Capacity = 512
    const Base     = 40
    var source:   [Capacity] u8
    var target:   [Capacity] u8
    var expected: [Capacity] u8

    for i in Capacity
    {
        source[i] = cast(u8, ((i * 53 + 7) & 0xFF))
    }

    for size in [32, 33, 63, 64, 65, 127, 128, 129, 159, 160, 255, 256, 257, 300]
    {
        let count = cast(u64, size)
        fillDynamic(target, 0xCD, Capacity)
        copyDynamic(ref target[Base + 3], ref source[5], count)
        for i in Capacity
        {
            let inside = i >= Base + 3 and cast(u64, i) < Base + 3 + count
            Swag.require(target[i] == (inside ? source[i - Base - 3 + 5] : 0xCD))
        }

        // Fill and compare cross the same group boundaries: the last byte decides the order.
        fillDynamic(target, 0xCD, Capacity)
        fillDynamic(ref target[Base + 1], 0x3C, count)
        for i in Capacity
        {
            let inside = i >= Base + 1 and cast(u64, i) < Base + 1 + count
            Swag.require(target[i] == (inside ? 0x3C : 0xCD))
            expected[i] = target[i]
        }
        expected[Base + count] = 0x3D
        Swag.require(compareDynamic(ref target[Base + 1], ref expected[Base + 1], count) < 0)
        Swag.require(compareDynamic(ref expected[Base + 1], ref target[Base + 1], count) > 0)
        Swag.require(compareDynamic(ref target[Base + 1], ref expected[Base + 1], count - 1) == 0)

        for distance in [1, 7, 16, 31, 32, 33, 64, 100, 129]
        {
            let shift = cast(u64, distance)
            for i in Capacity
            {
                target[i]   = source[i]
                expected[i] = source[i]
            }
            for i in count
            {
                expected[Base + shift + i] = source[Base + i]
            }
            moveDynamic(ref target[Base + shift], ref target[Base], count)
            Swag.require(compareDynamic(target, expected, Capacity) == 0)

            for i in Capacity
            {
                target[i]   = source[i]
                expected[i] = source[i]
            }
            for i in count
            {
                expected[Base + i] = source[Base + shift + i]
            }
            moveDynamic(ref target[Base], ref target[Base + shift], count)
            Swag.require(compareDynamic(target, expected, Capacity) == 0)
        }
    }
}

// A later mismatch with the opposite ordering must not replace the first one,
// including bytes covered by both overlapping head and tail reads.
#test
{
    var left:  [80] u8
    var right: [80] u8
    for size in 2 to 33
    {
        for first in size - 1
        {
            fillDynamic(left, 0x80, #sizeof(left))
            fillDynamic(right, 0x80, #sizeof(right))
            left[3 + first]    = 0x7F
            left[3 + size - 1] = 0xFF
            Swag.require(compareDynamic(ref left[3], ref right[5], size) == -1)
            Swag.require(compareDynamic(ref right[5], ref left[3], size) == 1)
        }
    }
}
