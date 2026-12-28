#global private

struct A {}
func titi(_: *A) {}

func tata(_: A) {}
func semaTest001()
{
    var a: A
    tata(ref a)
}

func semaTest002()
{
    var a: A
    var b: *A = ref a
    discard b
    var c: *const A = ref a
    discard c
    var d: *const A = ref a
    discard d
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

func semaTest003()
{
    let holder:   ConstAddrHolder       = ConstAddrHolder{value: ConstAddrValue{x: 123}}
    var valueRef: *const ConstAddrValue = ref holder.value
    let result = readConstAddr(ref holder.value)

    #assert(#typeof(valueRef) == *const ConstAddrValue)
    #assert(#typeof(result) == s32)
}

func inspectConstScalar(value: s32)
{
    let ptr = ref value
    #assert(#typeof(ptr) == *s32)
}

func sumConstAnon(value: struct { x: s32, y: s32 })->s32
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

struct RefIndexBuffer
{
    values: [1] s32
}

impl RefIndexBuffer
{
    mtd ref1(index: u64)->*s32 { return ref me.values[index] }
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

func semaTest004()
{
    var value: s32 = 41
    inspectConstScalar(value)
}

func semaTest005()
{
    let tupleValue = {x: 1, y: 2}
    let pairValue  = RefPair{x: 3, y: 4}
    let tupleSum   = sumConstAnon(tupleValue)
    let pairSum    = sumConstPair(ref pairValue)

    #assert(#typeof(tupleSum) == s32)
    #assert(#typeof(pairSum) == s32)
}

func semaTest006()
{
    var value:    f32        = 1.5
    let valueRef: *const f32 = ref value
    let copied               = cast(f32, deref valueRef)
    let sum                  = deref valueRef + 2.5_f32

    #assert(#typeof(copied) == f32)
    #assert(#typeof(sum) == f32)
}

func semaTest007()
{
    var value: f32 = 1.5
    let sum        = addRefValue(ref value, 2.5_f32)

    #assert(#typeof(sum) == f32)
}

func semaTest008()
{
    var value: f32 = 1.5
    let temp       = dampRefValue(ref value, 2.0_f32, 3.0_f32, 0.5_f32)

    #assert(#typeof(temp) == f32)
}

func semaTest009()
{
    var box: RefFloatBox = RefFloatBox{value: 1.5}
    let sum  = addRefValue(ref box.value, 2.5_f32)
    let temp = dampRefValue(ref box.value, 2.0_f32, 3.0_f32, 0.5_f32)

    #assert(#typeof(sum) == f32)
    #assert(#typeof(temp) == f32)
}

func semaTest010()
{
    var value: f32 = 1.5
    let temp       = dampRefValueWithLiterals(4.0_f32, 1.0_f32, ref value, 0.5_f32, 0.25_f32)

    #assert(#typeof(temp) == f32)
}

func semaTest011()
{
    var grid:     [2, 3] u32
    var valueRef: *u32 = ref grid[1, 2]
    deref valueRef += 1_u32

    #assert(#typeof(valueRef) == #type *u32)
}

func semaTest012()
{
    var freq: [8, 26] u32
    let text: string = "abc"

    for c, i in text
    {
        var valueRef: *u32 = ref freq[i, c - 'a']
        deref valueRef += 1_u32
    }
}

func semaTest013()
{
    var values: RefIndexBuffer = RefIndexBuffer{values: [12]}
    var total = 1_s32
    var index = 0_s64

    let valueRef: *s32 = values.ref1(index)
    total += deref valueRef
    deref valueRef += 5

    #assert(#typeof(valueRef) == #type *s32)
    #assert(#typeof(total) == s32)
}
