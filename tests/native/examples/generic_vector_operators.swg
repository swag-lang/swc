#global private

// Real-life example: a generic 3D vector with overloaded unary and binary operators.

struct Vector3!{T}
{
    x: T
    y: T
    z: T
}

impl Vector3
{
    // Unary operators: +, -, ~
    func opUnary!{op: Swag.Operator}(const me)->Vector3!{T}
        where op == .Pos or op == .Neg or op == .BitNot
    {
        #static switch op
        {
        case .Pos:
            return {x: +me.x, y: +me.y, z: +me.z}

        case .Neg:
            return {x: -me.x, y: -me.y, z: -me.z}

        case .BitNot:
            return {x: ~me.x, y: ~me.y, z: ~me.z}

        }
    }

    // Binary operators: vector op vector
    func opBinary!{op: Swag.Operator}(const me, other: Vector3!{T})->Vector3!{T}
        where op == .Add or op == .Sub or op == .Mul or op == .Div
    {
        #static switch op
        {
        case .Add:
            return {x: me.x + other.x, y: me.y + other.y, z: me.z + other.z}

        case .Sub:
            return {x: me.x - other.x, y: me.y - other.y, z: me.z - other.z}

        case .Mul:
            return {x: me.x * other.x, y: me.y * other.y, z: me.z * other.z}

        case .Div:
            return {x: me.x / other.x, y: me.y / other.y, z: me.z / other.z}

        }
    }

    // Binary operators: vector op scalar
    #[Swag.Commutative(.Add, .Mul)]
    func opBinary!{op: Swag.Operator}(const me, scalar: T)->Vector3!{T}
        where op == .Add or op == .Sub or op == .Mul or op == .Div
    {
        #static switch op
        {
        case .Add:
            return {x: me.x + scalar, y: me.y + scalar, z: me.z + scalar}

        case .Sub:
            return {x: me.x - scalar, y: me.y - scalar, z: me.z - scalar}

        case .Mul:
            return {x: me.x * scalar, y: me.y * scalar, z: me.z * scalar}

        case .Div:
            return {x: me.x / scalar, y: me.y / scalar, z: me.z / scalar}

        }
    }

    // Binary operators that need a distinct scalar op vector order
    func opBinaryRight!{op: Swag.Operator}(const me, scalar: T)->Vector3!{T}
        where op == .Sub or op == .Div
    {
        #static switch op
        {
        case .Sub:
            return {x: scalar - me.x, y: scalar - me.y, z: scalar - me.z}

        case .Div:
            return {x: scalar / me.x, y: scalar / me.y, z: scalar / me.z}

        }
    }

    // Dot product helper
    func dot(a: Vector3!{T}, b: Vector3!{T})->T
    {
        return a.x * b.x + a.y * b.y + a.z * b.z
    }

    // Squared length helper
    func lengthSq(const me)->T
    {
        return me.x * me.x + me.y * me.y + me.z * me.z
    }
}

// ---------------------------------------------------------------------------
// Unary operator tests
// ---------------------------------------------------------------------------

// Test: unary + preserves values
#test
{
    var v: Vector3!{s32} = {x: 1, y: -2, z: 3}
    let pos = +v

    #assert(#typeof(pos) == Vector3!{s32})
    Swag.require(pos.x == 1)
    Swag.require(pos.y == -2)
    Swag.require(pos.z == 3)
}

// Test: unary - negates all components
#test
{
    var v: Vector3!{s32} = {x: 5, y: -10, z: 0}
    let neg = -v

    Swag.require(neg.x == -5)
    Swag.require(neg.y == 10)
    Swag.require(neg.z == 0)
}

// Test: unary ~ bitwise NOT
#test
{
    var v: Vector3!{u32} = {x: 0, y: 0xFFFF_FFFF, z: 0x00FF_00FF}
    let inv = ~v

    Swag.require(inv.x == 0xFFFF_FFFF)
    Swag.require(inv.y == 0)
    Swag.require(inv.z == 0xFF00_FF00)
}

// Test: double negation is identity
#test
{
    var v: Vector3!{s64} = {x: 42, y: -99, z: 0}
    let dn = -(-v)

    Swag.require(dn.x == 42)
    Swag.require(dn.y == -99)
    Swag.require(dn.z == 0)
}

// Test: double bitwise NOT is identity
#test
{
    var v: Vector3!{u64} = {x: 0xCAFE, y: 0xBABE, z: 0xDEAD}
    let di = ~(~v)

    Swag.require(di.x == 0xCAFE_u64)
    Swag.require(di.y == 0xBABE_u64)
    Swag.require(di.z == 0xDEAD_u64)
}

// ---------------------------------------------------------------------------
// Binary operator tests: vector op vector
// ---------------------------------------------------------------------------

// Test: vector + vector with s32
#test
{
    var a: Vector3!{s32} = {x: 1, y: 2, z: 3}
    var b: Vector3!{s32} = {x: 10, y: 20, z: 30}
    let sum = a + b

    #assert(#typeof(sum) == Vector3!{s32})
    Swag.require(sum.x == 11)
    Swag.require(sum.y == 22)
    Swag.require(sum.z == 33)
}

// Test: vector - vector with negative results
#test
{
    var a: Vector3!{s32} = {x: 3, y: 5, z: 1}
    var b: Vector3!{s32} = {x: 10, y: 5, z: 8}
    let diff = a - b

    Swag.require(diff.x == -7)
    Swag.require(diff.y == 0)
    Swag.require(diff.z == -7)
}

// Test: vector * vector component-wise
#test
{
    var a: Vector3!{u32} = {x: 2, y: 3, z: 4}
    var b: Vector3!{u32} = {x: 5, y: 6, z: 7}
    let prod = a * b

    Swag.require(prod.x == 10)
    Swag.require(prod.y == 18)
    Swag.require(prod.z == 28)
}

// Test: vector / vector
#test
{
    var a: Vector3!{u64} = {x: 100, y: 200, z: 300}
    var b: Vector3!{u64} = {x: 10, y: 20, z: 30}
    let quot = a / b

    Swag.require(quot.x == 10_u64)
    Swag.require(quot.y == 10_u64)
    Swag.require(quot.z == 10_u64)
}

// ---------------------------------------------------------------------------
// Binary operator tests: vector op scalar
// ---------------------------------------------------------------------------

// Test: vector * scalar (uniform scale)
#test
{
    var v: Vector3!{s32} = {x: 1, y: -2, z: 3}
    let scaled = v * 3_s32

    Swag.require(scaled.x == 3)
    Swag.require(scaled.y == -6)
    Swag.require(scaled.z == 9)
}

// Test: vector + scalar (offset all components)
#test
{
    var v: Vector3!{s32} = {x: -5, y: 0, z: 5}
    let result = v + 10_s32

    Swag.require(result.x == 5)
    Swag.require(result.y == 10)
    Swag.require(result.z == 15)
}

// Test: vector / scalar
#test
{
    var v: Vector3!{u64} = {x: 100, y: 200, z: 300}
    let result = v / 10_u64

    Swag.require(result.x == 10_u64)
    Swag.require(result.y == 20_u64)
    Swag.require(result.z == 30_u64)
}

// Test: vector - scalar with underflow into negatives
#test
{
    var v: Vector3!{s32} = {x: 2, y: 5, z: 0}
    let result = v - 3_s32

    Swag.require(result.x == -1)
    Swag.require(result.y == 2)
    Swag.require(result.z == -3)
}

// Test: scalar * vector (commutative right-hand fallback)
#test
{
    var v: Vector3!{s32} = {x: 1, y: -2, z: 3}
    let scaled = 3_s32 * v

    Swag.require(scaled.x == 3)
    Swag.require(scaled.y == -6)
    Swag.require(scaled.z == 9)
}

// Test: scalar - vector keeps operand order
#test
{
    var v: Vector3!{s32} = {x: 1, y: 2, z: 3}
    let result = 10_s32 - v

    Swag.require(result.x == 9)
    Swag.require(result.y == 8)
    Swag.require(result.z == 7)
}

// ---------------------------------------------------------------------------
// Chaining and combined operations
// ---------------------------------------------------------------------------

// Test: chaining binary ops
#test
{
    var a: Vector3!{s32} = {x: 1, y: 2, z: 3}
    var b: Vector3!{s32} = {x: 4, y: 5, z: 6}
    var c: Vector3!{s32} = {x: 10, y: 10, z: 10}
    let result = a + b - c

    Swag.require(result.x == -5)
    Swag.require(result.y == -3)
    Swag.require(result.z == -1)
}

// Test: negation then addition
#test
{
    var a: Vector3!{s32} = {x: 1, y: 2, z: 3}
    var b: Vector3!{s32} = {x: 1, y: 2, z: 3}
    let result = (-a) + b

    Swag.require(result.x == 0)
    Swag.require(result.y == 0)
    Swag.require(result.z == 0)
}

// Test: scale then subtract
#test
{
    var a: Vector3!{s32} = {x: 3, y: 6, z: 9}
    var b: Vector3!{s32} = {x: 1, y: 2, z: 3}
    let result = a - b * 2_s32

    Swag.require(result.x == 1)
    Swag.require(result.y == 2)
    Swag.require(result.z == 3)
}

// ---------------------------------------------------------------------------
// Dot product and length
// ---------------------------------------------------------------------------

// Test: dot product of orthogonal vectors is zero
#test
{
    var a: Vector3!{s32} = {x: 1, y: 0, z: 0}
    var b: Vector3!{s32} = {x: 0, y: 1, z: 0}
    let d = Vector3!{s32}.dot(ref a, ref b)

    Swag.require(d == 0)
}

// Test: dot product of parallel vectors
#test
{
    var a: Vector3!{s32} = {x: 2, y: 3, z: 4}
    var b: Vector3!{s32} = {x: 2, y: 3, z: 4}
    let d = Vector3!{s32}.dot(ref a, ref b)

    // 4 + 9 + 16 = 29
    Swag.require(d == 29)
}

// Test: squared length
#test
{
    var v: Vector3!{s32} = {x: 3, y: 4, z: 0}
    let lsq = v.lengthSq()

    // 9 + 16 + 0 = 25
    Swag.require(lsq == 25)
}

// ---------------------------------------------------------------------------
// Multiple type instantiations
// ---------------------------------------------------------------------------

// Test: Vector3 with u8
#test
{
    var a: Vector3!{u8} = {x: 10, y: 20, z: 30}
    var b: Vector3!{u8} = {x: 1, y: 2, z: 3}
    let sum             = a + b
    let diff            = a - b

    #assert(#typeof(sum) == Vector3!{u8})
    Swag.require(sum.x == 11)
    Swag.require(sum.y == 22)
    Swag.require(sum.z == 33)
    Swag.require(diff.x == 9)
    Swag.require(diff.y == 18)
    Swag.require(diff.z == 27)
}

// Test: Vector3 with s16
#test
{
    var v: Vector3!{s16} = {x: 100, y: -200, z: 300}
    let neg = -v

    #assert(#typeof(neg) == Vector3!{s16})
    Swag.require(neg.x == -100)
    Swag.require(neg.y == 200)
    Swag.require(neg.z == -300)
}

// Test: Vector3 with u64 scalar multiply
#test
{
    var v: Vector3!{u64} = {x: 1, y: 2, z: 3}
    let result = v * 1000_u64

    Swag.require(result.x == 1000_u64)
    Swag.require(result.y == 2000_u64)
    Swag.require(result.z == 3000_u64)
}
