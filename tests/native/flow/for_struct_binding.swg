#global private

// Struct elements never bind by copy: 'for v in collection' aliases each element
// through a const pointer, and 'for ref v in collection' through a mutable one.

var g_PostCopy = 0
var g_Drop     = 0

struct Tracked
{
    x: s32
}

impl Tracked
{
    mtd opPostCopy() { g_PostCopy += 1 }
    mtd opDrop() { g_Drop += 1 }
}

#[Swag.NoCopy]
struct Pinned
{
    x: s32
}

struct Pair
{
    a: s32
    b: s32
}

// Scalar elements bind by copy: changing the source does not change the current value.
#test
{
    var values: [3] s32 = [10, 20, 30]
    var sum = 0
    for value, index in values
    {
        #assert(#typeof(value) == s32)
        values[index] = 100
        sum += value
    }

    Swag.require(sum == 60)
}

// No copy, no lifecycle per iteration for the by-value struct binding.
#test
{
    var arr: [3] Tracked
    arr[0].x = 1
    arr[1].x = 2
    arr[2].x = 3

    g_PostCopy = 0
    g_Drop     = 0
    var sum = 0
    for v in arr
    {
        sum += v.x
    }

    Swag.require(sum == 6)
    Swag.require(g_PostCopy == 0)
    Swag.require(g_Drop == 0)
}

// The binding is typed as a const pointer.
#test
{
    var arr: [2] Pair
    for v in arr
    {
        #assert(#typeof(v) == #type *const Pair)
        break
    }
}

// Alias identity: in-place mutations of the source are visible through the binding.
#test
{
    var arr: [3] Tracked
    for v, i in arr
    {
        arr[i].x += 100
        Swag.require(v.x == arr[i].x)
    }
}

// NoCopy structs are iterable by value now (aliasing, not copying).
#test
{
    var pins: [2] Pinned
    pins[0].x = 7
    pins[1].x = 8
    var sum = 0
    for p in pins
    {
        sum += p.x
    }
    Swag.require(sum == 15)
}

// '&' binds a mutable pointer; whole-element assignment writes through.
#test
{
    var arr: [2] Pair = [Pair{1, 2}, Pair{3, 4}]
    for ref v, i in arr
    {
        deref v = Pair{cast(s32, i) + 10, cast(s32, i) + 20}
    }
    Swag.require(arr[0].a == 10 and arr[0].b == 20)
    Swag.require(arr[1].a == 11 and arr[1].b == 21)
}

// Explicit dereference enables equality with a literal or value.
#test
{
    var arr: [3] Pair = [Pair{1, 1}, Pair{2, 2}, Pair{3, 3}]
    let wanted        = Pair{2, 2}
    var hits          = 0
    for v in arr
    {
        if deref v == (Pair{2, 2})
        {
            hits += 1
        }
        if deref v == wanted
        {
            hits += 1
        }
    }
    Swag.require(hits == 2)
}

// Explicit dereference enables scalar casts through the '&' byte form.
#test
{
    var text: string = "AB"
    var sum = 0
    for ref b in text
    {
        sum += cast(s32, deref b)
    }
    Swag.require(sum == 65 + 66)
}
