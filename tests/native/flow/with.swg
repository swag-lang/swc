#global private

namespace NativeWithNs
{
    func bias(v: s32)->s32
    {
        return v + 10
    }
}

enum NativeWithColor
{
    Red,
    Blue
}

struct NativeWithPoint
{
    x: s32
    y: s32
}

struct NativeWithHolder
{
    ptr: maybe *NativeWithPoint
}

struct NativeWithWrapper
{
    holder: NativeWithHolder
}

struct NativeWithShadow
{
    value: s16
}

struct NativeWithOwner
{
    value: s32
}

struct NativeWithMemberOwner
{
    point: NativeWithPoint
}

impl NativeWithPoint
{
    mtd add(v: s32)
    {
        me.x += v
        me.y += v * 2
    }

    mtd sum()->s32
    {
        return me.x + me.y
    }
}

impl NativeWithOwner
{
    mtd applyShadow()->s32
    {
        var shadow: NativeWithShadow
        with shadow
        {
            me.value = 4
            .value   = 9
        }

        return me.value * 100 + shadow.value
    }
}

impl NativeWithMemberOwner
{
    mtd applyMemberScope()->s32
    {
        with me.point
        {
            .x += 5
            .y += 7
        }

        return me.point.x * 100 + me.point.y
    }
}

func nativeWithMakePoint(x, y: s32)->NativeWithPoint
{
    var result: NativeWithPoint
    result.x = x
    result.y = y
    return result
}

func nativeWithColorScore(c: NativeWithColor)->s32
{
    if c == .Red
    {
        return 3
    }
    return 7
}

func nativeWithValueAndPointer()->s32
{
    var point = nativeWithMakePoint(1, 2)
    with point
    {
        .add(3)
    }

    var ptr = ref point
    with ptr
    {
        .x += 5
        .y += 7
    }

    return point.sum()
}

func nativeWithAssignmentsAndScopes()->s32
{
    var point = nativeWithMakePoint(2, 4)
    var ptr:    maybe *NativeWithPoint
    var holder: NativeWithHolder
    var total = 0

    with ptr = ref point
    {
        .x += 1
        .y += 2
    }

    with holder.ptr = ref point
    {
        .x += 1
        .y += 2
    }

    using NativeWithColor
    let a = Red
    let b = Blue
    total += nativeWithColorScore(a)
    total += nativeWithColorScore(.Blue)
    if b == Blue
    {
        total += 1
    }

    total += NativeWithNs.bias(2)
    total += NativeWithNs.bias(0)

    return point.x + point.y + total
}

func nativeWithAssignedValueTarget()->s32
{
    var point: NativeWithPoint
    with point = nativeWithMakePoint(10, 20)
    {
        .x += 1
        .y += 2
    }

    return point.x * 100 + point.y
}

func nativeWithAnonymous()->s32
{
    with var pair: struct { a, b: s32 }
    {
        .a = 8
        .b = 13
    }

    return pair.a * 100 + pair.b
}

func nativeWithRetval()->struct { a, b: s32 }
{
    with var result: #returntype
    {
        .a = 21
        .b = 34
    }

    return result
}

func nativeWithRetvalUndefined()->struct { a, b: s32 }
{
    with var result: #returntype
    {
        .a = 55
        .b = 89
    }

    return result
}

func nativeWithLocalInit()->s32
{
    with var pair = nativeWithRetval()
    {
        .a += 1
        .b += 2
    }

    return pair.a * 100 + pair.b
}

func nativeWithLetPointer()->s32
{
    var point    = nativeWithMakePoint(10, 20)
    with let ptr = ref point
    {
        .x += 3
        .y += 4
    }

    return ptr.x * 100 + ptr.y
}

func nativeWithNestedMemberTarget()->s32
{
    var point = nativeWithMakePoint(4, 5)
    var wrapper: NativeWithWrapper
    var total = 0
    wrapper.holder.ptr = ref point

    with wrapper.holder
    {
        with .ptr
        {
            .x    += 1
            total += .x + .y
        }

        with .ptr
        {
            .y    += 2
            total += .x + .y
            .x    += 3
        }
    }

    return total * 100 + point.x + point.y
}

func nativeWithMeDisambiguation()->s32
{
    var owner: NativeWithOwner
    return owner.applyShadow()
}

#test
{
    Swag.require(nativeWithValueAndPointer() == 24)
}

#test
{
    Swag.require(nativeWithAssignmentsAndScopes() == 45)
}

#test
{
    Swag.require(nativeWithAssignedValueTarget() == 1122)
}

#test
{
    Swag.require(nativeWithAnonymous() == 813)
}

#test
{
    Swag.require(nativeWithLocalInit() == 2236)
}

#test
{
    Swag.require(nativeWithLetPointer() == 1324)
}

#test
{
    Swag.require(nativeWithNestedMemberTarget() == 2215)
}

#test
{
    Swag.require(nativeWithMeDisambiguation() == 409)
}

#test
{
    let pair = nativeWithRetval()
    Swag.require(pair.a == 21)
    Swag.require(pair.b == 34)
}

#test
{
    let pair = nativeWithRetvalUndefined()
    Swag.require(pair.a == 55)
    Swag.require(pair.b == 89)
}

#test
{
    var owner: NativeWithMemberOwner
    owner.point = nativeWithMakePoint(10, 20)
    Swag.require(owner.applyMemberScope() == 1527)
}
