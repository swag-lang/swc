#global private

func semaTest001()
{
    var a: maybe *s32
    if not a {}
    var b: maybe string
    if not b {}
    var c: maybe [..] s32
    if not c {}
    var d: maybe [*] bool
    if not d {}
    var e: maybe func()
    if not e {}
    var f: maybe typeinfo
    if not f {}
}

func semaTest002()
{
    var a: maybe *s32
    var b: maybe *s32
    if not a or not b {}
}

const A = ""

func semaTest003()
{
    var a: s32
    if a and a {}
}

func semaTest004()
{
    var a: maybe *s32
    var b: maybe *s32

    Swag.assert(not a or not b)

    var ax: s32
    a = ref ax
    Swag.assert(not a or not b)

    var bx: s32
    b = ref bx
    Swag.assert((not a or not b) == false)
}

func semaTest005()
{
    var a: s32

    Swag.assert((a and a) == false)
    Swag.assert(a or not a)
    Swag.assert((a or a) == false)

    a = 1
    Swag.assert(a and a)
    Swag.assert(a or not a)
    Swag.assert(a or a)
}

func semaTest006()
{
    var a: maybe *s32

    Swag.assert((a and a) == false)
    Swag.assert(a or not a)
    Swag.assert((a or a) == false)

    var ax: s32
    a = ref ax
    Swag.assert(a and a)
    Swag.assert(a or not a)
    Swag.assert(a or a)
}

func semaTest007()
{
    var s: maybe string
    Swag.assert(not s)

    s = "abc"
    Swag.assert((not s) == false)
}

// A slice answers a condition with its data pointer, so only a '?' slice asks a question.
func semaTest008()
{
    var a: [2] s32
    var s: maybe [..] s32 = a
    Swag.assert((not s) == false)

    s = null
    Swag.assert(not s)
}
