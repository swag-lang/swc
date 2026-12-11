#global private

// Real-life example: a generic dynamic array backed by the default runtime allocator.
// Same as dynamic_generic_array.swg but using methods instead of global functions.

const DefaultCapacity = 4_u64

struct DynArray!{T}
{
    data:     maybe [*] T
    count:    u64
    capacity: u64
}

impl DynArray
{
    func create!{T}()->DynArray!{T}
    {
        var result: DynArray!{T}
        result.capacity = DefaultCapacity
        result.data     = cast(maybe [*] T, test-alloc(DefaultCapacity * #sizeof(T)))
        return result
    }

    mtd destroy()
    {
        if .data
        {
            testFree(.data)
        }
        .data     = null
        .count    = 0
        .capacity = 0
    }

    func push(me, value: T)
    {
        if me.count == me.capacity
        {
            let newCapacity = me.capacity * 2
            me.data     = cast(maybe [*] T, testRealloc(me.data, newCapacity * #sizeof(T)))
            me.capacity = newCapacity
        }

        let data = unwrap me.data
        data[me.count] = value
        me.count       += 1
    }

    mtd pop()->T
    {
        Swag.assert(.count > 0)
        .count -= 1
        return .data![.count]
    }

    func get(me, index: u64)->T
    {
        Swag.assert(index < me.count)
        let data = unwrap me.data
        return data[index]
    }

    func set(me, index: u64, value: T)
    {
        Swag.assert(index < me.count)
        let data = unwrap me.data
        data[index] = value
    }

    mtd clear()
    {
        .count = 0
    }

    mtd last()->T
    {
        Swag.assert(.count > 0)
        return .data![.count - 1]
    }

    func contains(me, value: T)->bool
    {
        let data = unwrap me.data
        for i in me.count
        {
            if data[i] == value
            {
                return true
            }
        }

        return false
    }

    func removeAt(me, index: u64)
    {
        Swag.assert(index < me.count)
        let data = unwrap me.data
        var i    = index
        while i + 1 < me.count
        {
            data[i] = data[i + 1]
            i       += 1
        }

        me.count -= 1
    }

    func insertAt(me, index: u64, value: T)
    {
        Swag.assert(index <= me.count)
        if me.count == me.capacity
        {
            let newCapacity = me.capacity * 2
            me.data     = cast(maybe [*] T, testRealloc(me.data, newCapacity * #sizeof(T)))
            me.capacity = newCapacity
        }

        let data = unwrap me.data
        var i    = me.count
        while i > index
        {
            data[i] = data[i - 1]
            i       -= 1
        }

        data[index] = value
        me.count    += 1
    }

    mtd reverse()
    {
        if .count <= 1
        {
            return
        }
        var lo: u64 = 0
        var hi      = .count - 1
        let data    = unwrap .data
        while lo < hi
        {
            let tmp = data[lo]
            data[lo] = data[hi]
            data[hi] = tmp
            lo       += 1
            hi       -= 1
        }
    }
}

// ---------------------------------------------------------------------------
// Test: u32 - basic push, get, pop, grow
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{u32}()
    defer arr.destroy()

    Swag.require(arr.count == 0)
    Swag.require(arr.capacity == DefaultCapacity)

    arr.push(10)
    arr.push(20)
    arr.push(30)
    Swag.require(arr.count == 3)
    Swag.require(arr.get(0) == 10)
    Swag.require(arr.get(1) == 20)
    Swag.require(arr.get(2) == 30)
    Swag.require(arr.last() == 30)

    let popped = arr.pop()
    Swag.require(popped == 30)
    Swag.require(arr.count == 2)

    // Force a grow beyond initial capacity
    arr.push(40)
    arr.push(50)
    arr.push(60)
    Swag.require(arr.count == 5)
    Swag.require(arr.capacity >= 5)
    Swag.require(arr.get(4) == 60)
}

// ---------------------------------------------------------------------------
// Test: s32 - negative values, set, contains, removeAt
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{s32}()
    defer arr.destroy()

    arr.push(-5)
    arr.push(0)
    arr.push(7)
    arr.push(-3)

    Swag.require(arr.count == 4)
    Swag.require(arr.contains(-5))
    Swag.require(arr.contains(0))
    Swag.require(arr.contains(7))
    Swag.require(not arr.contains(99))

    arr.set(1, 42)
    Swag.require(arr.get(1) == 42)
    Swag.require(not arr.contains(0))

    arr.removeAt(0)
    Swag.require(arr.count == 3)
    Swag.require(arr.get(0) == 42)
    Swag.require(arr.get(1) == 7)
    Swag.require(arr.get(2) == -3)
}

// ---------------------------------------------------------------------------
// Test: f64 - floating point values
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{f64}()
    defer arr.destroy()

    arr.push(1.5)
    arr.push(2.75)
    arr.push(3.125)

    Swag.require(arr.count == 3)
    Swag.require(arr.get(0) == 1.5)
    Swag.require(arr.get(1) == 2.75)
    Swag.require(arr.get(2) == 3.125)

    let sum = arr.get(0) + arr.get(1) + arr.get(2)
    Swag.require(sum == 7.375)
}

// ---------------------------------------------------------------------------
// Test: u8 - small type, insertAt, reverse
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{u8}()
    defer arr.destroy()

    arr.push('A')
    arr.push('B')
    arr.push('D')

    arr.insertAt(2, 'C')
    Swag.require(arr.count == 4)
    Swag.require(arr.get(0) == 'A')
    Swag.require(arr.get(1) == 'B')
    Swag.require(arr.get(2) == 'C')
    Swag.require(arr.get(3) == 'D')

    arr.reverse()
    Swag.require(arr.get(0) == 'D')
    Swag.require(arr.get(1) == 'C')
    Swag.require(arr.get(2) == 'B')
    Swag.require(arr.get(3) == 'A')
}

// ---------------------------------------------------------------------------
// Test: bool - clear, re-use after clear
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{bool}()
    defer arr.destroy()

    arr.push(true)
    arr.push(false)
    arr.push(true)
    Swag.require(arr.count == 3)
    Swag.require(arr.get(0) == true)
    Swag.require(arr.get(1) == false)

    arr.clear()
    Swag.require(arr.count == 0)

    arr.push(false)
    Swag.require(arr.count == 1)
    Swag.require(arr.get(0) == false)
}

// ---------------------------------------------------------------------------
// Test: u64 - large grow, many elements
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{u64}()
    defer arr.destroy()

    for i in 100_u64
    {
        arr.push(i * i)
    }

    Swag.require(arr.count == 100)
    Swag.require(arr.capacity >= 100)
    Swag.require(arr.get(0) == 0)
    Swag.require(arr.get(1) == 1)
    Swag.require(arr.get(10) == 100)
    Swag.require(arr.get(99) == 9801)

    // Pop half
    for 50
    {
        discard arr.pop()
    }
    Swag.require(arr.count == 50)
    Swag.require(arr.last() == 49 * 49)
}

// ---------------------------------------------------------------------------
// Test: s64 - insertAt at boundaries
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{s64}()
    defer arr.destroy()

    // Insert at index 0 on empty array
    arr.insertAt(0, 100)
    Swag.require(arr.count == 1)
    Swag.require(arr.get(0) == 100)

    // Insert at end
    arr.insertAt(1, 300)
    Swag.require(arr.count == 2)
    Swag.require(arr.get(1) == 300)

    // Insert in the middle
    arr.insertAt(1, 200)
    Swag.require(arr.count == 3)
    Swag.require(arr.get(0) == 100)
    Swag.require(arr.get(1) == 200)
    Swag.require(arr.get(2) == 300)
}

// ---------------------------------------------------------------------------
// Test: f32 - reverse on odd and even counts
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{f32}()
    defer arr.destroy()

    // Odd count
    arr.push(1.0)
    arr.push(2.0)
    arr.push(3.0)
    arr.reverse()
    Swag.require(arr.get(0) == 3.0)
    Swag.require(arr.get(1) == 2.0)
    Swag.require(arr.get(2) == 1.0)

    arr.clear()

    // Even count
    arr.push(10.0)
    arr.push(20.0)
    arr.push(30.0)
    arr.push(40.0)
    arr.reverse()
    Swag.require(arr.get(0) == 40.0)
    Swag.require(arr.get(1) == 30.0)
    Swag.require(arr.get(2) == 20.0)
    Swag.require(arr.get(3) == 10.0)
}

// ---------------------------------------------------------------------------
// Test: u16 - removeAt edge cases
// ---------------------------------------------------------------------------

#test
{
    var arr = DynArray.create!{u16}()
    defer arr.destroy()

    arr.push(100)
    arr.push(200)
    arr.push(300)
    arr.push(400)
    arr.push(500)

    // Remove last element
    arr.removeAt(4)
    Swag.require(arr.count == 4)
    Swag.require(arr.last() == 400)

    // Remove first element
    arr.removeAt(0)
    Swag.require(arr.count == 3)
    Swag.require(arr.get(0) == 200)

    // Remove middle element
    arr.removeAt(1)
    Swag.require(arr.count == 2)
    Swag.require(arr.get(0) == 200)
    Swag.require(arr.get(1) == 400)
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
    var arr = DynArray.create!{Point}()
    defer arr.destroy()

    arr.push({x: 1, y: 2})
    arr.push({x: 3, y: 4})
    arr.push({x: 5, y: 6})

    Swag.require(arr.count == 3)
    Swag.require(arr.get(0).x == 1)
    Swag.require(arr.get(0).y == 2)
    Swag.require(arr.get(1).x == 3)
    Swag.require(arr.get(2).y == 6)

    arr.set(1, {x: 10, y: 20})
    Swag.require(arr.get(1).x == 10)
    Swag.require(arr.get(1).y == 20)

    arr.reverse()
    Swag.require(arr.get(0).x == 5)
    Swag.require(arr.get(2).x == 1)
}
