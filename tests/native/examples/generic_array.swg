#global private

// Real-life example: a generic dynamic array backed by the default runtime allocator.

const DefaultCapacity = 4_u64

struct DynArray!{T}
{
    data:     maybe [*] T
    count:    u64
    capacity: u64
}

func create!{T}()->DynArray!{T}
{
    var result: DynArray!{T}
    result.capacity = DefaultCapacity
    result.data     = cast(maybe [*] T, testAlloc(DefaultCapacity * #sizeof(T)))
    return result
}

func destroy!{T}(arr: *DynArray!{T})
{
    if arr.data
    {
        testFree(arr.data)
    }
    arr.data     = null
    arr.count    = 0
    arr.capacity = 0
}

func push!{T}(arr: *DynArray!{T}, value: T)
{
    if arr.count == arr.capacity
    {
        let newCapacity = arr.capacity * 2
        arr.data     = cast(maybe [*] T, testRealloc(arr.data, newCapacity * #sizeof(T)))
        arr.capacity = newCapacity
    }

    let data = unwrap arr.data
    data[arr.count] = value
    arr.count       += 1
}

func pop!{T}(arr: *DynArray!{T})->T
{
    Swag.assert(arr.count > 0)
    arr.count -= 1
    let data = unwrap arr.data
    return data[arr.count]
}

func get!{T}(arr: *DynArray!{T}, index: u64)->T
{
    Swag.assert(index < arr.count)
    let data = unwrap arr.data
    return data[index]
}

func set!{T}(arr: *DynArray!{T}, index: u64, value: T)
{
    Swag.assert(index < arr.count)
    let data = unwrap arr.data
    data[index] = value
}

func clear!{T}(arr: *DynArray!{T})
{
    arr.count = 0
}

func last!{T}(arr: *DynArray!{T})->T
{
    Swag.assert(arr.count > 0)
    let data = unwrap arr.data
    return data[arr.count - 1]
}

func contains!{T}(arr: *DynArray!{T}, value: T)->bool
{
    let data = unwrap arr.data
    for i in arr.count
    {
        if data[i] == value
        {
            return true
        }
    }

    return false
}

func removeAt!{T}(arr: *DynArray!{T}, index: u64)
{
    Swag.assert(index < arr.count)
    let data = unwrap arr.data
    var i    = index
    while i + 1 < arr.count
    {
        data[i] = data[i + 1]
        i       += 1
    }

    arr.count -= 1
}

func insertAt!{T}(arr: *DynArray!{T}, index: u64, value: T)
{
    Swag.assert(index <= arr.count)
    if arr.count == arr.capacity
    {
        let newCapacity = arr.capacity * 2
        arr.data     = cast(maybe [*] T, testRealloc(arr.data, newCapacity * #sizeof(T)))
        arr.capacity = newCapacity
    }

    let data = unwrap arr.data
    var i    = arr.count
    while i > index
    {
        data[i] = data[i - 1]
        i       -= 1
    }

    data[index] = value
    arr.count   += 1
}

func reverse!{T}(arr: *DynArray!{T})
{
    if arr.count <= 1
    {
        return
    }
    var lo: u64 = 0
    var hi      = arr.count - 1
    let data    = unwrap arr.data
    while lo < hi
    {
        let tmp = data[lo]
        data[lo] = data[hi]
        data[hi] = tmp
        lo       += 1
        hi       -= 1
    }
}

// ---------------------------------------------------------------------------
// Test: u32 - basic push, get, pop, grow
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{u32}()
    defer destroy!{u32}(ref arr)

    Swag.require(arr.count == 0)
    Swag.require(arr.capacity == DefaultCapacity)

    push!{u32}(ref arr, 10)
    push!{u32}(ref arr, 20)
    push!{u32}(ref arr, 30)
    Swag.require(arr.count == 3)
    Swag.require(get!{u32}(ref arr, 0) == 10)
    Swag.require(get!{u32}(ref arr, 1) == 20)
    Swag.require(get!{u32}(ref arr, 2) == 30)
    Swag.require(last!{u32}(ref arr) == 30)

    let popped = pop!{u32}(ref arr)
    Swag.require(popped == 30)
    Swag.require(arr.count == 2)

    // Force a grow beyond initial capacity
    push!{u32}(ref arr, 40)
    push!{u32}(ref arr, 50)
    push!{u32}(ref arr, 60)
    Swag.require(arr.count == 5)
    Swag.require(arr.capacity >= 5)
    Swag.require(get!{u32}(ref arr, 4) == 60)
}

// ---------------------------------------------------------------------------
// Test: s32 - negative values, set, contains, removeAt
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{s32}()
    defer destroy!{s32}(ref arr)

    push!{s32}(ref arr, -5)
    push!{s32}(ref arr, 0)
    push!{s32}(ref arr, 7)
    push!{s32}(ref arr, -3)

    Swag.require(arr.count == 4)
    Swag.require(contains!{s32}(ref arr, -5))
    Swag.require(contains!{s32}(ref arr, 0))
    Swag.require(contains!{s32}(ref arr, 7))
    Swag.require(not contains!{s32}(ref arr, 99))

    set!{s32}(ref arr, 1, 42)
    Swag.require(get!{s32}(ref arr, 1) == 42)
    Swag.require(not contains!{s32}(ref arr, 0))

    removeAt!{s32}(ref arr, 0)
    Swag.require(arr.count == 3)
    Swag.require(get!{s32}(ref arr, 0) == 42)
    Swag.require(get!{s32}(ref arr, 1) == 7)
    Swag.require(get!{s32}(ref arr, 2) == -3)
}

// ---------------------------------------------------------------------------
// Test: f64 - floating point values
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{f64}()
    defer destroy!{f64}(ref arr)

    push!{f64}(ref arr, 1.5)
    push!{f64}(ref arr, 2.75)
    push!{f64}(ref arr, 3.125)

    Swag.require(arr.count == 3)
    Swag.require(get!{f64}(ref arr, 0) == 1.5)
    Swag.require(get!{f64}(ref arr, 1) == 2.75)
    Swag.require(get!{f64}(ref arr, 2) == 3.125)

    let sum = get!{f64}(ref arr, 0) + get!{f64}(ref arr, 1) + get!{f64}(ref arr, 2)
    Swag.require(sum == 7.375)
}

// ---------------------------------------------------------------------------
// Test: u8 - small type, insertAt, reverse
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{u8}()
    defer destroy!{u8}(ref arr)

    push!{u8}(ref arr, 'A')
    push!{u8}(ref arr, 'B')
    push!{u8}(ref arr, 'D')

    insertAt!{u8}(ref arr, 2, 'C')
    Swag.require(arr.count == 4)
    Swag.require(get!{u8}(ref arr, 0) == 'A')
    Swag.require(get!{u8}(ref arr, 1) == 'B')
    Swag.require(get!{u8}(ref arr, 2) == 'C')
    Swag.require(get!{u8}(ref arr, 3) == 'D')

    reverse!{u8}(ref arr)
    Swag.require(get!{u8}(ref arr, 0) == 'D')
    Swag.require(get!{u8}(ref arr, 1) == 'C')
    Swag.require(get!{u8}(ref arr, 2) == 'B')
    Swag.require(get!{u8}(ref arr, 3) == 'A')
}

// ---------------------------------------------------------------------------
// Test: bool - clear, re-use after clear
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{bool}()
    defer destroy!{bool}(ref arr)

    push!{bool}(ref arr, true)
    push!{bool}(ref arr, false)
    push!{bool}(ref arr, true)
    Swag.require(arr.count == 3)
    Swag.require(get!{bool}(ref arr, 0) == true)
    Swag.require(get!{bool}(ref arr, 1) == false)

    clear!{bool}(ref arr)
    Swag.require(arr.count == 0)

    push!{bool}(ref arr, false)
    Swag.require(arr.count == 1)
    Swag.require(get!{bool}(ref arr, 0) == false)
}

// ---------------------------------------------------------------------------
// Test: u64 - large grow, many elements
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{u64}()
    defer destroy!{u64}(ref arr)

    for i in 100_u64
    {
        push!{u64}(ref arr, i * i)
    }

    Swag.require(arr.count == 100)
    Swag.require(arr.capacity >= 100)
    Swag.require(get!{u64}(ref arr, 0) == 0)
    Swag.require(get!{u64}(ref arr, 1) == 1)
    Swag.require(get!{u64}(ref arr, 10) == 100)
    Swag.require(get!{u64}(ref arr, 99) == 9801)

    // Pop half
    for _ in 50
    {
        discard pop!{u64}(ref arr)
    }
    Swag.require(arr.count == 50)
    Swag.require(last!{u64}(ref arr) == 49 * 49)
}

// ---------------------------------------------------------------------------
// Test: s64 - insertAt at boundaries
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{s64}()
    defer destroy!{s64}(ref arr)

    // Insert at index 0 on empty array
    insertAt!{s64}(ref arr, 0, 100)
    Swag.require(arr.count == 1)
    Swag.require(get!{s64}(ref arr, 0) == 100)

    // Insert at end
    insertAt!{s64}(ref arr, 1, 300)
    Swag.require(arr.count == 2)
    Swag.require(get!{s64}(ref arr, 1) == 300)

    // Insert in the middle
    insertAt!{s64}(ref arr, 1, 200)
    Swag.require(arr.count == 3)
    Swag.require(get!{s64}(ref arr, 0) == 100)
    Swag.require(get!{s64}(ref arr, 1) == 200)
    Swag.require(get!{s64}(ref arr, 2) == 300)
}

// ---------------------------------------------------------------------------
// Test: f32 - reverse on odd and even counts
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{f32}()
    defer destroy!{f32}(ref arr)

    // Odd count
    push!{f32}(ref arr, 1.0)
    push!{f32}(ref arr, 2.0)
    push!{f32}(ref arr, 3.0)
    reverse!{f32}(ref arr)
    Swag.require(get!{f32}(ref arr, 0) == 3.0)
    Swag.require(get!{f32}(ref arr, 1) == 2.0)
    Swag.require(get!{f32}(ref arr, 2) == 1.0)

    clear!{f32}(ref arr)

    // Even count
    push!{f32}(ref arr, 10.0)
    push!{f32}(ref arr, 20.0)
    push!{f32}(ref arr, 30.0)
    push!{f32}(ref arr, 40.0)
    reverse!{f32}(ref arr)
    Swag.require(get!{f32}(ref arr, 0) == 40.0)
    Swag.require(get!{f32}(ref arr, 1) == 30.0)
    Swag.require(get!{f32}(ref arr, 2) == 20.0)
    Swag.require(get!{f32}(ref arr, 3) == 10.0)
}

// ---------------------------------------------------------------------------
// Test: u16 - removeAt edge cases
// ---------------------------------------------------------------------------

#test
{
    var arr = create!{u16}()
    defer destroy!{u16}(ref arr)

    push!{u16}(ref arr, 100)
    push!{u16}(ref arr, 200)
    push!{u16}(ref arr, 300)
    push!{u16}(ref arr, 400)
    push!{u16}(ref arr, 500)

    // Remove last element
    removeAt!{u16}(ref arr, 4)
    Swag.require(arr.count == 4)
    Swag.require(last!{u16}(ref arr) == 400)

    // Remove first element
    removeAt!{u16}(ref arr, 0)
    Swag.require(arr.count == 3)
    Swag.require(get!{u16}(ref arr, 0) == 200)

    // Remove middle element
    removeAt!{u16}(ref arr, 1)
    Swag.require(arr.count == 2)
    Swag.require(get!{u16}(ref arr, 0) == 200)
    Swag.require(get!{u16}(ref arr, 1) == 400)
}

// ---------------------------------------------------------------------------
// Test: struct type - DynArray of a custom struct
// ---------------------------------------------------------------------------

struct Point
{
    x: s32
    y: s32
}

#test
{
    var arr = create!{Point}()
    defer destroy!{Point}(ref arr)

    push!{Point}(ref arr, {x: 1, y: 2})
    push!{Point}(ref arr, {x: 3, y: 4})
    push!{Point}(ref arr, {x: 5, y: 6})

    Swag.require(arr.count == 3)
    Swag.require(get!{Point}(ref arr, 0).x == 1)
    Swag.require(get!{Point}(ref arr, 0).y == 2)
    Swag.require(get!{Point}(ref arr, 1).x == 3)
    Swag.require(get!{Point}(ref arr, 2).y == 6)

    set!{Point}(ref arr, 1, {x: 10, y: 20})
    Swag.require(get!{Point}(ref arr, 1).x == 10)
    Swag.require(get!{Point}(ref arr, 1).y == 20)

    reverse!{Point}(ref arr)
    Swag.require(get!{Point}(ref arr, 0).x == 5)
    Swag.require(get!{Point}(ref arr, 2).x == 1)
}
