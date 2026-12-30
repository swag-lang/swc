#global private     //

const A: [5] s32 = [1_s32, 2, 3, 4, 5]
#assert(#typeof(A) == #type [5] s32)

const A1: [5] s32 = [1, 2, 3, 4, 5]
#assert(#typeof(A1) == #type [5] s32)

const Af: [2] f64 = [1.0_f64, 2.0]
#assert(#typeof(Af) == #type [2] f64)

const A2 = [1, true, 3]
#assert(A2[0] == 1)
#assert(A2[1] == true)
#assert(A2[2] == 3)

#test
{
    var x = 1
    var B: [3] s32 = [x, 2, 3]
    #assert(#typeof(B) == #type [3] s32)

    var C: [3] s32 = [x, 2, 3]
    #assert(#typeof(C) == #type [3] s32)

    var D: [2] f32 = [1.0_f32, cast(f32, 2)]
    #assert(#typeof(D) == #type [2] f32)
    #assert(#typeof(D[0]) == f32)
    #assert(#typeof(D[1]) == f32)
    Swag.require(B[0] == 1)
    Swag.require(C[2] == 3)
    Swag.require(D[1] == 2.0)
}

const G: [2] f32 = [1.0, 2]
#assert(#typeof(G) == #type [2] f32)
#assert(#typeof(G[0]) == f32)
#assert(#typeof(G[1]) == f32)
#assert(G[0] == 1.0)
#assert(G[1] == 2.0)

const G1: [3] [1] f32 = [[1.0], [2.0], [3.0]]
#assert(#typeof(G1) == #type [3] [1] f32)
#assert(#typeof(G1[0]) == #type [1] f32)
#assert(#typeof(G1[0][0]) == f32)
#assert(G1[2][0] == 3.0)

const I: [2] s32 = [1, cast(s32, 2.2)]
#assert(#typeof(I) == #type [2] s32)
#assert(#typeof(I[0]) == s32)
#assert(#typeof(I[1]) == s32)
#assert(I[1] == 2)

#test
{
    const K: [4] s32 = [10, 20, 30, 40]
    #assert(#typeof(K) == #type [4] s32)
    Swag.require(K[3] == 40)
}

#test
{
    const M: [2] [2] s32 = [[1, 2], [3, 4]]
    #assert(#typeof(M) == #type [2] [2] s32)
    #assert(M[1][0] == 3)
    Swag.require(M[0][1] == 2)
}

#test
{
    func next(value: s32)->s32 => [value, value + 1][1]

    Swag.require(next(41) == 42)
    Swag.require([[1, 2], [3, 4]][1][0] == 3)
}

const AB:  [2] u32 = [1, 2]
const AB1: [?] u32 = [1, 2]
#assert(#typeof(AB1) == #type [2] u32)

const AB2: [?] u32 = [[1], [2]]
#assert(#typeof(AB2) == #type [2] [1] u32)

// Aggregate array literal concretization.
#test
{
    var a = [10, 20, 30]
    #assert(#typeof(a) == #type [3] s32)
    Swag.require(a[0] == 10)
    Swag.require(a[2] == 30)
}

#test
{
    var a = [1_f64, 2, 3]
    #assert(#typeof(a) == #type [3] f64)
    Swag.require(a[2] == 3.0)
}

#test
{
    var a = [[1, 2], [3, 4]]
    #assert(#typeof(a) == #type [2][2] s32)
    Swag.require(a[0][0] == 1)
    Swag.require(a[1][1] == 4)
    #assert(a.count == 2)
}

// Single value initialization.
#test
{
    var a: [40] s32 = 7
    Swag.require(a[0] == 7)
    Swag.require(a[39] == 7)
}

#test
{
    var a: [2, 2] bool = true
    Swag.require(a[0, 0] == true)
    Swag.require(a[1, 1] == true)
}

#test
{
    var a: [3] string = "hi"
    Swag.require(a[0] == "hi")
    Swag.require(a[2] == "hi")
}

#test
{
    var a: [2, 3] f32 = 1.5
    Swag.require(a[0, 0] == 1.5)
    Swag.require(a[1, 2] == 1.5)
}

private
{
    const HexFill = 0xF0
}

#test
{
    const a: [2] u8 = [HexFill, HexFill]
    Swag.require(a[0] == 0xF0_u8)
    Swag.require(a[1] == 0xF0_u8)
}

#test
{
    const a: [3] u8 = HexFill
    Swag.require(a[0] == 0xF0_u8)
    Swag.require(a[2] == 0xF0_u8)
}

#test
{
    const a = [{x: 1, y: 2}, {x: 3, y: 4}]
    Swag.require(a[0].x == 1)
    Swag.require(a[0].y == 2)
    Swag.require(a[1].x == 3)
    Swag.require(a[1].y == 4)
}

// An element written as a bare number has no width of its own, and it takes one from the elements
// that do. A zero-sized element is not a harmless one: the aggregate layout skips it, so every
// element after it moves up and the literal reaches memory with fewer values than it lists.
#test
{
    var a = 111_s16
    var b = 222_s16

    #assert(#sizeof([a, b, 0_s16, a]) == 8)
    #assert(#sizeof([a, b, 0, a]) == 8)

    let v = cast(#simd [8] s16, [a, b, 0, a, b, 0, a, b])
    Swag.require(v[0] == 111)
    Swag.require(v[1] == 222)
    Swag.require(v[2] == 0)
    Swag.require(v[3] == 111)
    Swag.require(v[4] == 222)
    Swag.require(v[5] == 0)
    Swag.require(v[6] == 111)
    Swag.require(v[7] == 222)
}
