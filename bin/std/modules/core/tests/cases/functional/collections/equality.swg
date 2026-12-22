#global private

using Swag

struct EqualityNode
{
    name:     String
    children: Array!{EqualityNode}
}

func names(values: [..] const string)->Array!{String}
{
    var result: #returntype
    for value in values
    {
        result.add(String.from(value))
    }

    return result
}

// Arrays compare their elements, not their storage.
#test
{
    var a, b: Array!{s32}
    Swag.require(a == b)
    b.reserve(100)
    Swag.require(a == b)
    a.add([1, 2, 3])
    Swag.require(a != b)
    b.add([1, 2, 3])
    Swag.require(a == b)
    b[2] = 4
    Swag.require(a != b)
    b.resize(2)
    Swag.require(a != b)
}

// Each element compares as its own type does.
#test
{
    Swag.require(names(["ab", "cd"]) == names(["ab", "cd"]))
    Swag.require(names(["ab", "cd"]) != names(["cd", "ab"]))

    var zero, negative, nan: Array!{f32}
    zero.add(0.0)
    negative.add(-0.0)
    nan.add(Swag.F32.NaN)
    Swag.require(zero == negative and nan != nan)

    var a, b: Array!{Array!{String}}
    a.add(names(["x"]))
    b.add(names(["x"]))
    Swag.require(a == b)
    b[0].add(String.from("y"))
    Swag.require(a != b)
}

// A struct that holds arrays compares through them, itself included.
#test
{
    func tree(leaf: string)->EqualityNode
    {
        var child  = EqualityNode{name: String.from(leaf)}
        var result = EqualityNode{name: String.from("root")}
        result.children.add(#move child)
        return result
    }

    Swag.require(tree("a") == tree("a") and tree("a") != tree("b"))
}

// Elements that left a static array no longer count.
#test
{
    var a, b: StaticArray!{s32, 4}
    a.add(1)
    b.add(1)
    b.add(2)
    Swag.require(a != b)
    discard b.popBack()
    Swag.require(a == b)
}

// Queues and lists compare their elements in order, however they were filled.
#test
{
    var a, b: Deque!{s32}
    a.pushBack(1)
    a.pushBack(2)
    b.pushFront(2)
    b.pushFront(1)
    Swag.require(a == b)
    b.pushBack(3)
    Swag.require(a != b)

    var c, d: List!{String}
    c.addBack(String.from("x"))
    d.addBack(String.from("x"))
    Swag.require(c == d)
    d.addBack(String.from("y"))
    Swag.require(c != d)
}

// Hashed collections compare their content, whatever the order and the capacity.
#test
{
    var a, b: HashSet!{s32}
    a.add(1)
    a.add(2)
    b.reserve(256)
    b.add(2)
    b.add(1)
    Swag.require(a == b)
    b.remove(1)
    b.add(3)
    Swag.require(a != b)

    var c, d: HashTable!{String, s32}
    c.add(String.from("x"), 1)
    d.add(String.from("x"), 1)
    Swag.require(c == d)
    d[String.from("x")] = 2
    Swag.require(c != d)
}

#test
{
    var a = OrderedSet!{s32}.create(func(x, y: *const s32)->s32 => deref x <=> deref y)
    var b = OrderedSet!{s32}.create(func(x, y: *const s32)->s32 => deref x <=> deref y)
    a.add(1)
    a.add(2)
    b.add(2)
    b.add(1)
    Swag.require(a == b)

    var c = OrderedMap!{s32, String}.create(func(x, y: *const s32)->s32 => deref x <=> deref y)
    var d = OrderedMap!{s32, String}.create(func(x, y: *const s32)->s32 => deref x <=> deref y)
    c.add(1, String.from("x"))
    d.add(1, String.from("x"))
    Swag.require(c == d)
    d[1] = String.from("y")
    Swag.require(c != d)
}

// Whole SIMD vectors answer one value, although '==' between two vectors answers one mask per lane.
#test
{
    let one: Simd.F32x4 = [1, 2, 3, 4]
    let two: Simd.F32x4 = [1, 2, 3, 5]

    var a, b: Array!{Simd.F32x4}
    a.add(one)
    b.add(one)
    Swag.require(a == b)
    b[0] = two
    Swag.require(a != b)

    var c, d: Deque!{Simd.F32x4}
    c.pushBack(one)
    d.pushBack(two)
    Swag.require(c != d)

    var e, f: List!{Simd.F32x4}
    e.addBack(one)
    f.addBack(one)
    Swag.require(e == f)

    var g, h: HashTable!{s32, Simd.F32x4}
    g.add(1, one)
    h.add(1, two)
    Swag.require(g != h)
}
