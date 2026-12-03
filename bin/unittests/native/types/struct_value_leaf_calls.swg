#global private

// Leaf helpers taking and returning plain scalar structs may be inlined automatically. A result
// written back over one of its own arguments must still read every field before any is written.
struct LeafValueVector { x, y, z: f64 }
struct LeafValuePair { a, b: s32 }

func leafValueSwap(v: LeafValueVector)->LeafValueVector   => {v.y, v.x, v.z}
func leafValueRotate(v: LeafValueVector)->LeafValueVector => {v.z, v.x, v.y}
func leafValueAdd(a, b: LeafValueVector)->LeafValueVector => {a.x + b.x, a.y + b.y, a.z + b.z}
func leafValueFlip(p: LeafValuePair)->LeafValuePair       => {p.b, p.a}
func leafValueSame(p: LeafValuePair)->LeafValuePair       => p
func leafValueDelta(p, q: LeafValuePair)->s32             => p.a - q.a

var leafValueGlobal: LeafValueVector = {1, 2, 3}

func leafValueReadGlobal()->f64                              => leafValueGlobal.x
func leafValueMixGlobal(v: LeafValueVector)->LeafValueVector => {v.y, leafValueReadGlobal(), v.x}

#[Swag.NoInline]
func leafValueRun()
{
    var v: LeafValueVector = {1, 2, 3}
    v = leafValueSwap(v)
    Swag.require(v.x == 2 and v.y == 1 and v.z == 3)
    v = leafValueRotate(v)
    Swag.require(v.x == 3 and v.y == 2 and v.z == 1)
    v = leafValueAdd(v, v)
    Swag.require(v.x == 6 and v.y == 4 and v.z == 2)

    var pairs: [2] LeafValuePair = [{1, 2}, {3, 4}]
    pairs[0] = leafValueFlip(pairs[0])
    Swag.require(pairs[0].a == 2 and pairs[0].b == 1)
    pairs[1] = leafValueFlip(pairs[pairs[0].b])
    Swag.require(pairs[1].a == 4 and pairs[1].b == 3)
    var index = 0
    pairs[index] = leafValueSame(pairs[index + 1])
    Swag.require(pairs[0].a == 4 and leafValueDelta(pairs[0], pairs[1]) == 0)

    leafValueGlobal = leafValueSwap(leafValueGlobal)
    Swag.require(leafValueGlobal.x == 2 and leafValueGlobal.y == 1)
    leafValueGlobal = leafValueMixGlobal(leafValueGlobal)
    Swag.require(leafValueGlobal.x == 1 and leafValueGlobal.y == 2 and leafValueGlobal.z == 2)
}

#test
{
    leafValueRun()
}
