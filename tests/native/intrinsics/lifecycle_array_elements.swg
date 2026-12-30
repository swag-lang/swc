#global private

// An explicit count covers whole pointees. When the pointee is a fixed array, every element of every
// counted array takes part in the operation, and nothing past them does.

const Untouched = 7_u32

var g_Drops: u64

struct Tracked
{
    value:  u32 = 5
    copies: u32
    moves:  u32
}

impl Tracked
{
    mtd opDrop()
    {
        g_Drops += 1
    }

    mtd opPostCopy()
    {
        .copies += 1
    }

    mtd opPostMove()
    {
        .moves += 1
    }
}

#[Swag.NoInline]
func initCounted(values: [*] [33] u32, count: u64)
{
    Swag.init(values, count)
}

#[Swag.NoInline]
func fillCounted(values: [*] [3] u32, count: u64)
{
    Swag.init(values, count)(9)
}

#[Swag.NoInline]
func initNested(values: [*] [2] ([3] u8), count: u64)
{
    Swag.init(values, count)
}

#test
{
    for count in 4_u64
    {
        var storage: [33 * 4] u32
        for i in 33 * 4
        {
            storage[i] = Untouched
        }

        initCounted(cast([*] [33] u32, ref storage[0]), count)
        for value, i in storage
        {
            Swag.require(value == (i < count * 33 ? 0 : Untouched))
        }
    }
}

#test
{
    var storage: [33 * 3] u32
    for i in 33 * 3
    {
        storage[i] = Untouched
    }

    Swag.init(cast([*] [33] u32, ref storage[0]), 2)
    for value, i in storage
    {
        Swag.require(value == (i < 66 ? 0 : Untouched))
    }
}

#test
{
    var storage: [12] u32
    fillCounted(cast([*] [3] u32, ref storage[0]), 3)
    for value, i in storage
    {
        Swag.require(value == (i < 9 ? 9 : 0))
    }

    Swag.init(cast([*] [3] u32, ref storage[0]), 2)(4)
    for value, i in storage
    {
        Swag.require(value == (i < 6 ? 4 : i < 9 ? 9 : 0))
    }
}

#test
{
    var storage: [24] u8
    for i in 24
    {
        storage[i] = 1
    }

    initNested(cast([*] [2] ([3] u8), ref storage[0]), 3)
    for value, i in storage
    {
        Swag.require(value == (i < 18 ? 0 : 1))
    }
}

// The address of an array written in the call counts the elements of that array.
#test
{
    var values = [1, 2, 3, 4]
    Swag.init(ref values, 2)
    Swag.require(values[0] == 0 and values[1] == 0 and values[2] == 3 and values[3] == 4)
}

#test
{
    var storage: [8] Tracked
    let arrays = cast([*] [2] Tracked, ref storage[0])

    Swag.postCopy(arrays, 3)
    Swag.postMove(arrays, 2)
    for ref value, i in storage
    {
        Swag.require(value.copies == (i < 6 ? 1 : 0))
        Swag.require(value.moves == (i < 4 ? 1 : 0))
    }

    g_Drops = 0
    Swag.drop(arrays, 3)
    Swag.require(g_Drops == 6)

    Swag.init(arrays, 3)
    for ref value in storage
    {
        Swag.require(value.value == 5 and value.copies == 0)
    }
}

// What a function counts does not depend on how its caller wrote the pointer, even once inlined.
#[Swag.Inline]
func initArrays!{T}(values: [*] T, count: u64)
{
    Swag.init(values, count)
}

#test
{
    var values: [2] ([3] u32)
    for i in 2
    {
        for j in 3
        {
            values[i][j] = Untouched
        }
    }

    initArrays!{#type [3] u32}(ref values[0], 2)
    for i in 2
    {
        for j in 3
        {
            Swag.require(values[i][j] == 0)
        }
    }

    var single = [1_u32, 2, 3]
    initArrays!{#type [3] u32}(ref single, 1)
    Swag.require(single[0] == 0 and single[1] == 0 and single[2] == 0)
}
