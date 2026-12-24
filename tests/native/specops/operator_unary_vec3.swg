#global private

// ============================================================================
// Generic 3-component vector with +, -, ~ unary ops
// ============================================================================

struct IntUnaryVec3!{T}
{
    x: T
    y: T
    z: T
}

impl IntUnaryVec3
{
    func opUnary!{op: Swag.Operator}(const me)->IntUnaryVec3!{T}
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
}

// Test: unary + on IntUnaryVec3_u64
#test
{
    var value: IntUnaryVec3!{u64} = {x: 1, y: 2, z: 3}
    let pos = +value

    Swag.require(pos.x == 1)
    Swag.require(pos.y == 2)
    Swag.require(pos.z == 3)
}

// Test: unary - and ~ on IntUnaryVec3_s64
#test
{
    var value: IntUnaryVec3!{s64} = {x: 1, y: -2, z: 3}
    let neg = -value
    let inv = ~value

    Swag.require(neg.x == -1)
    Swag.require(neg.y == 2)
    Swag.require(neg.z == -3)
    Swag.require(inv.x == -2)
    Swag.require(inv.y == 1)
    Swag.require(inv.z == -4)
}

// Test: IntUnaryVec3_s32 with all zeros
#test
{
    var value: IntUnaryVec3!{s32} = {x: 0, y: 0, z: 0}
    let neg = -value
    let inv = ~value

    Swag.require(neg.x == 0)
    Swag.require(neg.y == 0)
    Swag.require(neg.z == 0)
    Swag.require(inv.x == -1)
    Swag.require(inv.y == -1)
    Swag.require(inv.z == -1)
}

// Test: IntUnaryVec3_u32 with unary +
#test
{
    var value: IntUnaryVec3!{u32} = {x: 100, y: 200, z: 300}
    let pos = +value

    #assert(#typeof(pos) == IntUnaryVec3!{u32})
    Swag.require(pos.x == 100)
    Swag.require(pos.y == 200)
    Swag.require(pos.z == 300)
}

// Test: IntUnaryVec3_u32 bitwise NOT
#test
{
    var value: IntUnaryVec3!{u32} = {x: 0, y: 0xFFFF_FFFF, z: 0x0000_00FF}
    let inv = ~value

    Swag.require(inv.x == 0xFFFF_FFFF)
    Swag.require(inv.y == 0)
    Swag.require(inv.z == 0xFFFF_FF00)
}

// Test: IntUnaryVec3_s16
#test
{
    var value: IntUnaryVec3!{s16} = {x: 10, y: -20, z: 30}
    let neg = -value

    #assert(#typeof(neg) == IntUnaryVec3!{s16})
    Swag.require(neg.x == -10)
    Swag.require(neg.y == 20)
    Swag.require(neg.z == -30)
}

// Test: IntUnaryVec3_u8 bitwise NOT
#test
{
    var value: IntUnaryVec3!{u8} = {x: 0x0F, y: 0xF0, z: 0xAA}
    let inv = ~value

    #assert(#typeof(inv) == IntUnaryVec3!{u8})
    Swag.require(inv.x == 0xF0)
    Swag.require(inv.y == 0x0F)
    Swag.require(inv.z == 0x55)
}

// Test: double negation on IntUnaryVec3_s32
#test
{
    var value: IntUnaryVec3!{s32} = {x: 1, y: -2, z: 3}
    let double_neg = -(-value)

    Swag.require(double_neg.x == 1)
    Swag.require(double_neg.y == -2)
    Swag.require(double_neg.z == 3)
}

// Test: double bitwise NOT on IntUnaryVec3_u64 (identity)
#test
{
    var value: IntUnaryVec3!{u64} = {x: 0xCAFE, y: 0xBABE, z: 0xDEAD}
    let double_inv = ~(~value)

    Swag.require(double_inv.x == 0xCAFE_u64)
    Swag.require(double_inv.y == 0xBABE_u64)
    Swag.require(double_inv.z == 0xDEAD_u64)
}

// Test: IntUnaryVec3_s64 unary - with mixed positive/negative/zero
#test
{
    var value: IntUnaryVec3!{s64} = {x: 1000, y: 0, z: -1000}
    let neg = -value

    Swag.require(neg.x == -1000)
    Swag.require(neg.y == 0)
    Swag.require(neg.z == 1000)
}
