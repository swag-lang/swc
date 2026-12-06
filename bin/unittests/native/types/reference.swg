// 

#global private
struct Vec2
{
    x: s32
    y: s32
}

struct RefIndexBuffer
{
    values: [1] s32
}

impl RefIndexBuffer
{
    mtd ref1(index: u64)->*s32 { return ref me.values[index] }
}

#test
{
    func testRead(x: *Vec2)->s32 { return x.x + x.y; }
    var v: Vec2 = Vec2{x: 8, y: 13}
    var sum     = testRead(ref v)
    Swag.require(sum == 21)
}

#test
{
    func testWrite(x: *Vec2)
    {
        x.x = x.x * 2
        x.y = x.y + 7
    }
    var v: Vec2 = Vec2{x: 9, y: 4}
    testWrite(ref v)
    Swag.require(v.x == 18)
    Swag.require(v.y == 11)
}

#test
{
    func getPtr(x: *s32)->*s32 { return x; }
    func writeThrough(p: *s32)
    {
        deref p = 42
    }
    var v: s32 = 10
    var p      = getPtr(ref v)
    Swag.require(deref p == 10)
    writeThrough(p)
    Swag.require(v == 42)
}

func writeScalarRef(target: *s32, value: s32)
{
    deref target = value
}

#test
{
    var value:    s32  = 10
    var valueRef: *s32 = ref value

    deref valueRef = 42
    Swag.require(deref valueRef == 42)
    Swag.require(value == 42)

    deref valueRef += 8
    Swag.require(deref valueRef == 50)
    Swag.require(value == 50)

    writeScalarRef(ref value, 99)
    Swag.require(deref valueRef == 99)
    Swag.require(value == 99)
}

#test
{
    func getPtr(x: *Vec2)->*Vec2 { return x; }
    func writeThrough(p: *Vec2)
    {
        p.x = -3
        p.y = 99
    }
    var v: Vec2 = Vec2{x: 1, y: 2}
    var p       = getPtr(ref v)
    writeThrough(p)
    Swag.require(v.x == -3)
    Swag.require(v.y == 99)
}

func writeVecRef(target: *Vec2, value: Vec2)
{
    deref target = value
}

#test
{
    var value:    Vec2  = Vec2{x: 1, y: 2}
    var valueRef: *Vec2 = ref value
    let other:    Vec2  = Vec2{x: 30, y: 40}

    deref valueRef = other
    Swag.require(valueRef.x == 30)
    Swag.require(valueRef.y == 40)
    Swag.require(value.x == 30)
    Swag.require(value.y == 40)

    writeVecRef(ref value, {x: -5, y: 12})
    Swag.require(valueRef.x == -5)
    Swag.require(valueRef.y == 12)
    Swag.require(value.x == -5)
    Swag.require(value.y == 12)
}

#test
{
    func choose(flag: bool, a: *Vec2, b: *Vec2)->*Vec2
    {
        if flag
        {
            return a
        }
        return b
    }
    var left:  Vec2 = Vec2{x: 100, y: 200}
    var right: Vec2 = Vec2{x: 300, y: 400}
    var p0          = choose(true, ref left, ref right)
    var p1          = choose(false, ref left, ref right)
    Swag.require(p0.x == 100)
    Swag.require(p0.y == 200)
    Swag.require(p1.x == 300)
    Swag.require(p1.y == 400)
}

#test
{
    func nextDigit(bytes: [..] const u8, index: *u64)->u8
    {
        if deref index < bytes.count
        {
            let value = bytes[deref index]
            deref index += 1
            return value
        }

        return 0_u8
    }

    let bytes = cast([..] const u8, "42")
    var index: u64
    Swag.require(nextDigit(bytes, ref index) == '4'_u8)
    Swag.require(nextDigit(bytes, ref index) == '2'_u8)
    Swag.require(index == 2_u64)
}

#test
{
    var values: RefIndexBuffer = RefIndexBuffer{values: [12]}
    var total = 1_s32
    var index = 0_s64

    let valueRef: *s32 = values.ref1(index)
    total      += deref valueRef
    deref valueRef += 5

    Swag.require(total == 13)
    Swag.require(deref valueRef == 17)
    Swag.require(values.values[0] == 17)
}

struct A {}
var gRefTitiCalls: s32
var gRefTataCalls: s32
func titi(_: *A) { gRefTitiCalls += 1 }
#test
{
    var a: A
    gRefTitiCalls = 0
    titi(ref a)
    Swag.require(gRefTitiCalls == 1)
}

func tata(_: A) { gRefTataCalls += 1 }
#test
{
    var a: A
    gRefTataCalls = 0
    tata(a)
    Swag.require(gRefTataCalls == 1)
}

struct ConstAddrValue
{
    x: s32
}

struct ConstAddrHolder
{
    value: ConstAddrValue
}

func readConstAddr(value: ConstAddrValue)->s32 { return value.x }

#test
{
    let holder:   ConstAddrHolder       = ConstAddrHolder{value: ConstAddrValue{x: 123}}
    var valueRef: *const ConstAddrValue = ref holder.value

    Swag.require(valueRef.x == 123)
    Swag.require(readConstAddr(ref holder.value) == 123)
}

func inspectConstScalar(value: s32, expected: s32)
{
    let ptr = ref value
    #assert(#typeof(ptr) == *s32)
    Swag.assert(value == expected)
    Swag.assert(deref ptr == expected)
}

func sumConstAnon(value: { x: s32, y: s32 })->s32
{
    return value.x + value.y
}

struct RefPair
{
    x: s32
    y: s32
}

struct RefFloatBox
{
    value: f32
}

func sumConstPair(value: *const RefPair)->s32 { return value.x + value.y }
func addRefValue!{T}(value: *T, rhs: T)->T { return deref value + rhs }
func dampRefValue!{T}(currentVelocity: *T, omega, clampedChange, deltaTime: T)->T
{
    let temp = (deref currentVelocity + omega * clampedChange) * deltaTime
    return temp
}

func dampRefValueWithLiterals!{T}(current, target: T, currentVelocity: *T, smoothTime, deltaTime: T)->T
{
    let omega  = 2.0 / smoothTime
    let change = current - target
    let temp   = (deref currentVelocity + omega * change) * deltaTime
    return temp
}

#test
{
    var value: s32 = 41
    inspectConstScalar(value, 41)
}

#test
{
    let tupleValue = {x: 1, y: 2}
    let pairValue  = RefPair{x: 3, y: 4}
    Swag.require(sumConstAnon(tupleValue) == 3)
    Swag.require(sumConstPair(ref pairValue) == 7)
}

#test
{
    var value:    f32        = 1.5
    let valueRef: *const f32 = ref value
    let copied               = cast(f32, deref valueRef)
    let sum                  = deref valueRef + 2.5_f32

    #assert(#typeof(copied) == f32)
    #assert(#typeof(sum) == f32)

    Swag.require(copied == 1.5_f32)
    Swag.require(sum == 4.0_f32)
}

#test
{
    var value: f32 = 1.5
    let sum        = addRefValue(ref value, 2.5_f32)

    #assert(#typeof(sum) == f32)
    Swag.require(sum == 4.0_f32)
}

#test
{
    var value: f32 = 1.5
    let temp       = dampRefValue(ref value, 2.0_f32, 3.0_f32, 0.5_f32)

    #assert(#typeof(temp) == f32)
    Swag.require(temp == 3.75_f32)
}

#test
{
    var box: RefFloatBox = RefFloatBox{value: 1.5}
    let sum  = addRefValue(ref box.value, 2.5_f32)
    let temp = dampRefValue(ref box.value, 2.0_f32, 3.0_f32, 0.5_f32)

    #assert(#typeof(sum) == f32)
    #assert(#typeof(temp) == f32)
    Swag.require(sum == 4.0_f32)
    Swag.require(temp == 3.75_f32)
}

#test
{
    var value: f32 = 1.5
    let temp       = dampRefValueWithLiterals(4.0_f32, 1.0_f32, ref value, 0.5_f32, 0.25_f32)

    #assert(#typeof(temp) == f32)
    Swag.require(temp == 3.375_f32)
}

#test
{
    var grid:     [2, 3] u32
    var valueRef: *u32 = ref grid[1, 2]

    deref valueRef += 1_u32
    Swag.require(grid[1, 2] == 1_u32)

    deref valueRef = 7_u32
    Swag.require(grid[1, 2] == 7_u32)
}
