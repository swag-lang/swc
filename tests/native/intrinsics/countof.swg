#global private     //

// ============================================================
// Compile-time — enums
// ============================================================

enum Color { R, G, B }
#assert(Color.count == 3)
#assert(Color.count != 2)

enum Direction { N, S, E, W }
#assert(Direction.count == 4)

enum Single { Only }
#assert(Single.count == 1)

struct CountedRuntime
{
    count: u64
}

struct ZeroSized {}

enum RefCountKind
{
    A
    B
    C
    D
}

#[Swag.Strict]
alias CountOfStrictU32    = u32

#[Swag.Strict]
alias CountOfStrictSlice  = [..] u8

#[Swag.Strict]
alias CountOfStrictString = string

struct RefCountedRuntime
{
    count: u64
}

impl CountedRuntime
{
    mtd opCount() => me.count
}

impl RefCountedRuntime
{
    mtd opCount() => me.count
}

// ============================================================
// Compile-time — string literals
// ============================================================

#assert(("ABCDE").count == 5)
#assert(("").count == 0)
#assert(("X").count == 1)

const StrConst = "XYZ"
#assert(StrConst.count == 3)

const EmptyConst = ""
#assert(EmptyConst.count == 0)

// ============================================================
// Compile-time — integer passthrough
// ============================================================

#test
{
    const a = (3).count
    const b = (0).count
    const c = (100).count
    const d = (3_s8).count
    const e = (4_s32).count
    const f = (5_s64).count
    #assert(a == 3)
    #assert(b == 0)
    #assert(c == 100)
    #assert(#typeof(d) == s8)
    #assert(#typeof(e) == s32)
    #assert(#typeof(f) == s64)
    #assert(d == 3_s8)
    #assert(e == 4_s32)
    #assert(f == 5_s64)
    Swag.require(a == 3)
    Swag.require(b == 0)
    Swag.require(c == 100)
    Swag.require(d == 3_s8)
    Swag.require(e == 4_s32)
    Swag.require(f == 5_s64)
}

#test
{
    var runtime = cast(CountOfStrictU32, 7_u32)
    const constant = cast(CountOfStrictU32, 5_u32).count
    let value = runtime.count

    #assert(#typeof(constant) == CountOfStrictU32)
    #assert(#typeof(value) == CountOfStrictU32)
    Swag.require(constant == cast(CountOfStrictU32, 5_u32))
    Swag.require(value == cast(CountOfStrictU32, 7_u32))
}

// ============================================================
// Runtime — string and cstring
// ============================================================

namespace NS {}

#test
{
    var a: maybe string
    var b = a.count
    #assert(#typeof(b) == u64)

    var cs: maybe cstring
    var csc = cs.count
    #assert(#typeof(csc) == u64)

    Swag.require(b == 0)
    Swag.require(csc == 0)
}

#test
{
    var a: string = "hello"
    Swag.require(a.count == 5)

    var b: string = ""
    Swag.require(b.count == 0)

    var c: string = "X"
    Swag.require(c.count == 1)
}

#test
{
    var text = cast(CountOfStrictString, "hello")
    Swag.require(text.count == 5)

    var data: [3] u8 = [1, 2, 3]
    var slice        = cast(CountOfStrictSlice, data)
    Swag.require(slice.count == 3)
}

// ============================================================
// Compile-time — fixed arrays
// ============================================================

#test
{
    var c: [4, 10] s32
    const d = c.count
    #assert(d == 40)
    Swag.require(d == 40)
}

#test
{
    var a: [2, 3, 4] u8
    const b = a.count
    #assert(b == 24)
    Swag.require(b == 24)
}

#test
{
    var a: [7] bool
    const b = a.count
    #assert(b == 7)
    Swag.require(b == 7)
}

#test
{
    var a: [1] u64
    const b = a.count
    #assert(b == 1)
    Swag.require(b == 1)
}

#test
{
    let value0 = CountedRuntime{count: 7}
    let value1 = CountedRuntime{count: 0}
    const c0 = value0.count
    const c1 = value1.count
    #assert(c0 == 7)
    #assert(c1 == 0)
    Swag.require(c0 == 7)
    Swag.require(c1 == 0)
}

#test
{
    var values: [3] ZeroSized
    let slice = cast([..] ZeroSized, values)
    let count = slice.count
    #assert(#typeof(count) == u64)
    Swag.require(count == 3)
}

// ============================================================
// Runtime — slices
// ============================================================

#test
{
    var buf: [5] s32 = [10, 20, 30, 40, 50]
    let sl = Swag.makeSlice(ref buf[0], 3)
    Swag.require(sl.count == 3)

    let sl2 = Swag.makeSlice(ref buf[0], 5)
    Swag.require(sl2.count == 5)

    let sl3 = Swag.makeSlice(ref buf[0], 0)
    Swag.require(sl3.count == 0)
}

func countStringRef(value: *string)->u64
{
    return (deref value).count
}

func countCStringRef(value: *cstring)->u64
{
    return (deref value).count
}

func countSliceRef(value: [..] u8)->u64
{
    return value.count
}

func countUnsignedRef(value: *u32)->u32
{
    return (deref value).count
}

func countSignedRef(value: *s32)->s32
{
    return (deref value).count
}

func countEnumRef(value: *RefCountKind)->u64
{
    return (deref value).count
}

func countSpecOpRef(value: RefCountedRuntime)->u64
{
    return value.count
}

func loopStringRef(value: string)->u64
{
    var count: u64 = 0
    for _ in value
    {
        count += 1
    }
    return count
}

func loopCStringRef(value: *cstring)->u64
{
    var count: u64 = 0
    for _ in deref value
    {
        count += 1
    }
    return count
}

func loopSliceRef(value: [..] u8)->u64
{
    var count: u64 = 0
    for _ in value
    {
        count += 1
    }
    return count
}

func loopUnsignedRef(value: *u32)->u32
{
    var count: u32 = 0
    for _ in deref value
    {
        count += 1
    }
    return count
}

func loopSignedRef(value: *s32)->s32
{
    var count: s32 = 0
    for _ in deref value
    {
        count += 1
    }
    return count
}

#test
{
    var text = "hello"
    var textRef: *string = ref text
    Swag.require((deref textRef).count == 5)
    Swag.require(countStringRef(textRef) == 5)
    Swag.require(loopStringRef(deref textRef) == 5)
}

#test
{
    var data:    [5] u8   = ['a'_u8, 'b'_u8, 'c'_u8, 'd'_u8, 0]
    var cstr:    cstring  = cast(cstring, ref data[0])
    var cstrRef: *cstring = ref cstr
    Swag.require((deref cstrRef).count == 4)
    Swag.require(countCStringRef(cstrRef) == 4)
    Swag.require(loopCStringRef(cstrRef) == 4)
}

#test
{
    var array:    [2, 3] u8
    var arrayRef: *[2, 3] u8 = ref array
    Swag.require((deref arrayRef).count == 6)

    var flat:     [6] u8 = [1, 2, 3, 4, 5, 6]
    let slice = cast([..] u8, flat)
    var sliceRef: *const ([..] u8) = ref slice
    Swag.require((deref sliceRef).count == 6)
    Swag.require(countSliceRef(deref sliceRef) == 6)
    Swag.require(loopSliceRef(deref sliceRef) == 6)
}

#test
{
    var number:    u32  = 7
    var numberRef: *u32 = ref number
    Swag.require(#typeof((deref numberRef).count) == u32)
    Swag.require((deref numberRef).count == 7)
    Swag.require(countUnsignedRef(numberRef) == 7)
    Swag.require(loopUnsignedRef(numberRef) == 7)
}

#test
{
    var number:    s32  = 7
    var numberRef: *s32 = ref number
    Swag.require(#typeof((deref numberRef).count) == s32)
    Swag.require((deref numberRef).count == 7)
    Swag.require(countSignedRef(numberRef) == 7)
    Swag.require(loopSignedRef(numberRef) == 7)
}

#test
{
    var kind = RefCountKind.C
    var kindRef: *RefCountKind = ref kind
    Swag.require((deref kindRef).count == 4)
    Swag.require(countEnumRef(kindRef) == 4)

    let counted = RefCountedRuntime{count: 11}
    let countedRef: *const RefCountedRuntime = ref counted
    Swag.require((deref countedRef).count == 11)
    Swag.require(countSpecOpRef(countedRef) == 11)
}

// A '.count' that resolves 'opCount' lowers to a call, and a truthiness context wraps
// that node in an implicit cast. Code generation must keep resolving the wrapped node to
// its cast: losing the link left the enclosing 'if' with no condition to branch on.
#[Swag.NoInline]
func countedRuntimeIsNotEmpty(value: CountedRuntime)->s32
{
    var result = 0_s32
    if value.count
    {
        result = 1
    }
    return result
}

#test
{
    var filled: CountedRuntime
    filled.count = 7
    var empty: CountedRuntime
    empty.count = 0

    Swag.require(countedRuntimeIsNotEmpty(filled) == 1)
    Swag.require(countedRuntimeIsNotEmpty(empty) == 0)
}
