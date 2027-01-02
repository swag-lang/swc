#global private

var gCastPtr: maybe *u32
var gCastX64: u64
func toto(ptr: *u32) { gCastPtr = ptr }
#test
{
    var ptr: *u64 = ref gCastX64
    toto(cast(*u32, ptr))
    Swag.require(gCastPtr == cast(*u32, ptr))
}

#test
{
    struct A
    {
        v: s32
    }

    var x: A
    var r: *A = ref x
    var p: *A = r
    #assert(#typeof(p) == *A)
    Swag.require(#typeof(p) == *A)
}

#test
{
    struct A
    {
        v: s32
    }

    var x: A
    var r: *const A = ref x
    var p: *const A = r
    Swag.require(#typeof(p) == *const A)
}

#test
{
    struct A
    {
        v: s32
    }

    var x: A
    var r: *const A = ref x
    Swag.require(#typeof(r) == *const A)
}
