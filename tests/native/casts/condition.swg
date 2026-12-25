#global private

#test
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
    Swag.require(not a)
    Swag.require(not b)
    Swag.require(not c)
    Swag.require(not d)
    Swag.require(not e)
    Swag.require(not f)
}

#test
{
    var a: maybe *s32
    var b: maybe *s32
    if not a or not b {}
    Swag.require(not a or not b)
}

#test
{
    var a: s32
    if a and a {}
    Swag.require((a and a) == false)
}

#test
{
    var a: maybe *s32
    var b: maybe *s32

    Swag.require(not a or not b)

    var ax: s32
    a = ref ax
    Swag.require(not a or not b)

    var bx: s32
    b = ref bx
    Swag.require((not a or not b) == false)
}

#test
{
    var a: s32

    Swag.require((a and a) == false)
    Swag.require(a or not a)
    Swag.require((a or a) == false)

    a = 1
    Swag.require(a and a)
    Swag.require(a or not a)
    Swag.require(a or a)
}

#test
{
    var a: maybe *s32

    Swag.require((a and a) == false)
    Swag.require(a or not a)
    Swag.require((a or a) == false)

    var ax: s32
    a = ref ax
    Swag.require(a and a)
    Swag.require(a or not a)
    Swag.require(a or a)
}

#test
{
    var s: maybe string
    Swag.require(not s)

    s = "abc"
    Swag.require((not s) == false)
}

// A slice answers a condition with its data pointer, so only a '?' slice asks a question.
#test
{
    var a: [2] s32
    var s: maybe [..] s32 = a
    Swag.require((not s) == false)

    s = null
    Swag.require(not s)
}
