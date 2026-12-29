#global private

enum A { R, G, B }
#assert(A.count == 3)
#assert(A.count != 2)

#assert(("ABCDE").count == 5)
const B = "XYZ"
#assert(B.count == 3)

struct CountedBySpecOp {}

struct ZeroSized {}

enum RefCountKind
{
    A
    B
    C
    D
}

struct RefCountedBySpecOp
{
    count: u64
}

impl CountedBySpecOp
{
    mtd opCount() => 9_u64
}

impl RefCountedBySpecOp
{
    mtd opCount() => me.count
}

#assert((CountedBySpecOp{}).count == 9)

const ZERO_SIZED_VALUES: [3] ZeroSized        = [{}, {}, {}]
const ZERO_SIZED_SLICE:  [..] const ZeroSized = cast([..] const ZeroSized, ZERO_SIZED_VALUES)
#assert(ZERO_SIZED_SLICE.count == 3)

namespace NS {}

func semaTest001()
{
    var a: maybe string
    var b = a.count
    #assert(#typeof(b) == u64)

    var cs: maybe cstring
    var csc = cs.count
    #assert(#typeof(csc) == u64)

    var c: [4, 10] s32
    const d = c.count
    #assert(d == 40)
}

func semaTest002()
{
    var a: [2, 3, 4] u8
    const b = a.count
    #assert(b == 24)
}

func semaTest003()
{
    var a: [7] bool
    const b = a.count
    #assert(b == 7)
}

func semaTest004()
{
    let value = CountedBySpecOp{}
    const count = value.count
    #assert(#typeof(count) == u64)
    #assert(count == 9)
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

func countEnumRef(value: *RefCountKind)->u64
{
    return (deref value).count
}

func countSpecOpRef(value: RefCountedBySpecOp)->u64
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

func semaTest005()
{
    var text = "hello"
    var textRef: *string = ref text
    #assert(#typeof((deref textRef).count) == u64)
    #assert(#typeof(countStringRef(textRef)) == u64)
    #assert(#typeof(loopStringRef(deref textRef)) == u64)

    var cstrData: [4] u8   = ['a'_u8, 'b'_u8, 'c'_u8, 0]
    var cstr:     cstring  = cast(cstring, ref cstrData[0])
    var cstrRef:  *cstring = ref cstr
    #assert(#typeof((deref cstrRef).count) == u64)
    #assert(#typeof(countCStringRef(cstrRef)) == u64)
    #assert(#typeof(loopCStringRef(cstrRef)) == u64)

    var array:    [2, 3] u8
    var arrayRef: *[2, 3] u8 = ref array
    #assert((deref arrayRef).count == 6)

    var flat:     [6] u8
    let slice = cast([..] u8, flat)
    var sliceRef: *const ([..] u8) = ref slice
    #assert(#typeof((deref sliceRef).count) == u64)
    #assert(#typeof(countSliceRef(deref sliceRef)) == u64)
    #assert(#typeof(loopSliceRef(deref sliceRef)) == u64)

    var number:    u32  = 4
    var numberRef: *u32 = ref number
    #assert(#typeof((deref numberRef).count) == u32)
    #assert(#typeof(countUnsignedRef(numberRef)) == u32)
    #assert(#typeof(loopUnsignedRef(numberRef)) == u32)

    var kind = RefCountKind.B
    var kindRef: *RefCountKind = ref kind
    #assert((deref kindRef).count == 4)
    #assert(#typeof(countEnumRef(kindRef)) == u64)

    let spec = RefCountedBySpecOp{count: 11}
    let specRef: *const RefCountedBySpecOp = ref spec
    #assert((deref specRef).count == 11)
    #assert(#typeof(countSpecOpRef(deref specRef)) == u64)
}
