#global private

struct AA
{
    x: s32
    y: maybe *BB
}

struct BB
{
    x: s32
    y: maybe any
    z: maybe *void
}

struct CC { a: maybe *CC }
#assert(#sizeof(CC) == 8)

struct LL { p: maybe *LLEnum }
enum LLEnum { LLEnum_A = #sizeof(LL) }

const NC: s32 = 42
enum NonCyclicEnum
{
    NCE_A = NC,
    NCE_B = NC + 1
}
#assert(NonCyclicEnum.NCE_A == 42)
#assert(NonCyclicEnum.NCE_B == 43)

func semaTest001()
{
    struct AA
    {
        x: s32
    }

    var st: AA
    let x = st.x
    discard x
}

func semaTest002()
{
    var a: AA
    var b: BB
    a.x = 1
    b.x = 2
    a.y = ref b
    b.y = null
    b.z = null
    Swag.assert(a.y.x == 2)
}

func semaTest003()
{
    var c: CC
    c.a = ref c
    Swag.assert(c.a == ref c)
}

func semaTest004()
{
    var ll: LL
    ll.p = null
    Swag.assert(ll.p == null)
}

func semaTest005()
{
    var e: NonCyclicEnum = .NCE_B
    Swag.assert(e == NonCyclicEnum.NCE_B)
}

struct Empty {}
const A0: Empty = {}
