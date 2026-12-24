#global private

// 'deref expr' is the postfix spelling of the dereference: it opens the pointed storage as
// a read/write place and composes left-to-right with member and index access.
// 'deref (cast(*T, expr))' reinterprets the pointed storage as a T.

func semaTest001()
{
    var value = 1_s32
    var p     = ref value
    #assert(#typeof(deref p) == s32)
}

func semaTest002()
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var p = ref st
    #assert(#typeof(deref p) == AA)
    #assert(#typeof((deref p).x) == s32)
}

func semaTest003()
{
    var value: s32
    var p  = ref value
    var pp = ref p
    #assert(#typeof(deref pp) == *s32)
    #assert(#typeof(deref deref pp) == s32)
}

func semaTest004()
{
    var grid: [2, 3] s32
    var p = ref grid
    #assert(#typeof(deref p) == #type [2, 3] s32)
    #assert(#typeof((deref p)[0]) == #type [3] s32)
    #assert(#typeof((deref p)[0, 0]) == s32)
}

func semaTest005()
{
    var value = 0_u32
    var p     = ref value
    #assert(#typeof(deref cast(*const s32, p)) == s32)
    #assert(#typeof(deref cast(*const u8, p)) == u8)
}

func semaTest006()
{
    var value = 1_s32
    #assert(#typeof(deref (ref value)) == s32)
}
